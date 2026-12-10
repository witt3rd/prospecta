"""`prospecta sync-docs PATH` — one-way sync of local docs into versioned docs_store."""
from __future__ import annotations

import json
import os
import sys
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any, Sequence

from prospecta._ignore import should_ignore
from prospecta.db.queries import validate_bank_id
from prospecta.db.schema import resolve_schema, scoped_url
from prospecta.docs_store import DocStoreError, doc_list, doc_put, sha256_text

DEFAULT_EXTENSIONS: frozenset[str] = frozenset({".md", ".markdown", ".txt", ".rst"})


@dataclass(frozen=True)
class SyncDocItem:
    source: str
    path: str
    status: str  # "created" | "updated" | "unchanged" | "would_create" | "would_update" | "skipped" | "error"
    rev: int | None = None
    content_hash: str | None = None
    size_bytes: int | None = None
    error: str | None = None


@dataclass(frozen=True)
class SyncDocsReport:
    bank_id: str
    root: str
    dry_run: bool
    files_scanned: int
    created: int
    updated: int
    unchanged: int
    skipped: int
    errors: int
    items: tuple[SyncDocItem, ...] = ()

    def to_dict(self) -> dict[str, Any]:
        return {
            "bank_id": self.bank_id,
            "root": self.root,
            "dry_run": self.dry_run,
            "files_scanned": self.files_scanned,
            "created": self.created,
            "updated": self.updated,
            "unchanged": self.unchanged,
            "skipped": self.skipped,
            "errors": self.errors,
            "items": [asdict(item) for item in self.items],
        }


def parse_extensions(raw: str | Sequence[str] | None) -> frozenset[str] | None:
    """Parse comma-separated extensions (e.g. '.md,.txt' or 'md,txt').

    Returns None when '*' or 'all' is requested (match all UTF-8 text files).
    """
    if raw is None:
        return DEFAULT_EXTENSIONS
    tokens: list[str] = []
    if isinstance(raw, str):
        tokens = [t.strip() for t in raw.split(",") if t.strip()]
    else:
        for entry in raw:
            tokens.extend(t.strip() for t in str(entry).split(",") if t.strip())
    if not tokens:
        return DEFAULT_EXTENSIONS
    lowered = {t.lower() for t in tokens}
    if "*" in lowered or "all" in lowered:
        return None
    normalized: set[str] = set()
    for t in lowered:
        normalized.add(t if t.startswith(".") else f".{t}")
    return frozenset(normalized)


def _normalize_prefix(source_prefix: str | None) -> str | None:
    if source_prefix is None:
        return None
    cleaned = source_prefix.strip().strip("/")
    return cleaned or None


def _compute_source(file_path: Path, root: Path, source_prefix: str | None) -> tuple[str, str]:
    """Return `(source, rel_posix)` for `file_path` under `root`."""
    if root.is_dir():
        rel = file_path.relative_to(root).as_posix()
    else:
        rel = file_path.name
    prefix = _normalize_prefix(source_prefix)
    source = f"{prefix}/{rel}" if prefix else rel
    return source, rel


def collect_doc_files(
    root: Path,
    *,
    extensions: frozenset[str] | None = DEFAULT_EXTENSIONS,
) -> list[Path]:
    """Collect candidate doc files under `root` in deterministic sorted order."""
    if not root.exists():
        raise FileNotFoundError(f"Path does not exist: {root}")
    if root.is_file():
        return [root]
    if not root.is_dir():
        raise ValueError(f"Path is neither a file nor a directory: {root}")

    files: list[Path] = []
    for path in sorted(root.rglob("*")):
        if not path.is_file():
            continue
        if should_ignore(path, root):
            continue
        if extensions is not None and path.suffix.lower() not in extensions:
            continue
        files.append(path)
    return files


def _read_utf8_text(path: Path) -> str | None:
    """Read `path` as UTF-8 text, returning None if binary (NUL bytes) or non-UTF-8."""
    raw = path.read_bytes()
    if b"\x00" in raw:
        return None
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        return None


def _load_existing_heads(conn, *, bank_id: str, prefix: str | None) -> dict[str, tuple[str, dict[str, Any], list[str]]]:
    """Load existing doc heads keyed by source for dry-run diffing."""
    heads: dict[str, tuple[str, dict[str, Any], list[str]]] = {}
    offset = 0
    page_size = 500
    while True:
        batch = doc_list(conn, bank_id=bank_id, prefix=prefix, limit=page_size, offset=offset)
        for h in batch:
            heads[h.source] = (h.content_hash, dict(h.metadata), list(h.tags))
        if len(batch) < page_size:
            break
        offset += page_size
    return heads


def sync_docs(
    conn,
    path: Path | str,
    *,
    bank_id: str,
    source_prefix: str | None = None,
    extensions: frozenset[str] | None = DEFAULT_EXTENSIONS,
    tags: list[str] | None = None,
    author: str | None = None,
    message: str | None = None,
    dry_run: bool = False,
) -> SyncDocsReport:
    """One-way sync of local documentation files into versioned `docs_store`."""
    validate_bank_id(bank_id)
    root = Path(path)
    candidates = collect_doc_files(root, extensions=extensions)
    norm_prefix = _normalize_prefix(source_prefix)
    tags_list = list(tags or [])

    existing_heads: dict[str, tuple[str, dict[str, Any], list[str]]] = {}
    if dry_run:
        list_prefix = f"{norm_prefix}/" if norm_prefix and root.is_dir() else norm_prefix
        existing_heads = _load_existing_heads(conn, bank_id=bank_id, prefix=list_prefix)

    items: list[SyncDocItem] = []
    created = 0
    updated = 0
    unchanged = 0
    skipped = 0
    errors = 0

    for file_path in candidates:
        source, rel_posix = _compute_source(file_path, root, norm_prefix)
        try:
            content = _read_utf8_text(file_path)
        except OSError as e:
            errors += 1
            items.append(
                SyncDocItem(
                    source=source,
                    path=str(file_path),
                    status="error",
                    error=str(e),
                )
            )
            continue

        if content is None:
            skipped += 1
            items.append(
                SyncDocItem(
                    source=source,
                    path=str(file_path),
                    status="skipped",
                )
            )
            continue

        meta = {"relative_path": rel_posix}
        content_hash = sha256_text(content)
        size_bytes = len(content.encode("utf-8"))

        if dry_run:
            prev = existing_heads.get(source)
            if prev is None:
                created += 1
                status = "would_create"
            elif prev[0] == content_hash and prev[1] == meta and prev[2] == tags_list:
                unchanged += 1
                status = "unchanged"
            else:
                updated += 1
                status = "would_update"
            items.append(
                SyncDocItem(
                    source=source,
                    path=str(file_path),
                    status=status,
                    content_hash=content_hash,
                    size_bytes=size_bytes,
                )
            )
            continue

        try:
            res = doc_put(
                conn,
                bank_id=bank_id,
                source=source,
                content=content,
                metadata=meta,
                tags=tags_list,
                author=author,
                message=message,
            )
        except DocStoreError as e:
            errors += 1
            items.append(
                SyncDocItem(
                    source=source,
                    path=str(file_path),
                    status="error",
                    error=str(e),
                )
            )
            continue

        if res.status == "created":
            created += 1
        elif res.status == "updated":
            updated += 1
        else:
            unchanged += 1

        items.append(
            SyncDocItem(
                source=source,
                path=str(file_path),
                status=res.status,
                rev=res.rev,
                content_hash=res.content_hash,
                size_bytes=res.size_bytes,
            )
        )

    return SyncDocsReport(
        bank_id=bank_id,
        root=str(root),
        dry_run=dry_run,
        files_scanned=len(candidates),
        created=created,
        updated=updated,
        unchanged=unchanged,
        skipped=skipped,
        errors=errors,
        items=tuple(items),
    )


def _open_conn(database_url: str):
    import psycopg

    schema = resolve_schema()
    return psycopg.connect(scoped_url(database_url, schema), connect_timeout=10)


def _print_report(report: SyncDocsReport) -> None:
    mode = "dry-run" if report.dry_run else "sync"
    print(
        f"sync-docs [{mode}] bank={report.bank_id} root={report.root} "
        f"scanned={report.files_scanned} created={report.created} "
        f"updated={report.updated} unchanged={report.unchanged} "
        f"skipped={report.skipped} errors={report.errors}"
    )
    for item in report.items:
        rev_part = f" rev={item.rev}" if item.rev is not None else ""
        err_part = f" error={item.error}" if item.error else ""
        print(f"  [{item.status}] {item.source}{rev_part}{err_part}")


def cmd_sync_docs(args) -> int:
    if not args.database_url:
        print("error: --database-url or DATABASE_URL env var required", file=sys.stderr)
        return 2

    bank_id = getattr(args, "bank", None)
    if bank_id is None:
        bank_id = os.environ.get("PROSPECTA_BANK", "prospecta")

    try:
        validate_bank_id(bank_id)
        extensions = parse_extensions(getattr(args, "ext", None))
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 4

    raw_tags = getattr(args, "tags", None)
    tags = [t.strip() for t in raw_tags.split(",") if t.strip()] if raw_tags else None
    dry_run = bool(getattr(args, "dry_run", False))
    source_prefix = getattr(args, "source_prefix", None)
    author = getattr(args, "author", None)
    message = getattr(args, "message", None)

    try:
        with _open_conn(args.database_url) as conn:
            report = sync_docs(
                conn,
                args.path,
                bank_id=bank_id,
                source_prefix=source_prefix,
                extensions=extensions,
                tags=tags,
                author=author,
                message=message,
                dry_run=dry_run,
            )
            if not dry_run:
                conn.commit()
    except FileNotFoundError as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 4
    except Exception as e:
        print(f"error: sync-docs failed: {e}", file=sys.stderr)
        return 2

    if getattr(args, "json", False):
        print(json.dumps(report.to_dict(), indent=2))
    else:
        _print_report(report)

    return 2 if report.errors > 0 else 0
