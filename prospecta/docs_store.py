"""Versioned context document store backed by reverse deltas (Migration 0023).

Design:
  * HEAD reads (`doc_get` without `rev`, or `rev == head_rev`) are O(1) directly from
    `documents` + `doc_heads` without replaying any deltas.
  * Historical reads (`rev < head_rev`) walk backwards from HEAD (`head_rev - 1` down to
    `rev`), applying each revision's stored reverse delta (`reverse_delta`) in order and
    verifying the final reconstructed text against `content_sha256` (raising
    `RevisionIntegrityError` on mismatch).
  * Writes (`doc_put`) serialize per `(bank_id, source)` via `pg_advisory_xact_lock`,
    enforce optimistic concurrency control (`expected_rev` CAS, raising
    `RevisionConflictError` on mismatch), store the new full text in `documents`
    (with `versioned = TRUE`), update `doc_heads`, and record the reverse delta on the
    previous HEAD revision (`rev = head_rev - 1`) plus the new HEAD revision row
    (`rev = head_rev`, `reverse_delta = ""`).
  * Reverse-delta helpers (`compute_reverse_delta`, `apply_reverse_delta`) are implemented
    in Lean 4.35 (`ProspectaSpec.FFI.DocsChunker`) and invoked via `libprospecta_core` FFI
    (`prospecta._core_ffi`), using exact line-level opcodes encoded as JSON so arbitrary
    UTF-8 text (including empty strings, trailing/no-trailing newlines, and multi-line
    edits) round-trips losslessly and deterministically.
"""
from __future__ import annotations

import datetime
import hashlib
import json
from dataclasses import dataclass
from typing import Any


def _load_core_ffi():
    try:
        from prospecta import _core_ffi
        return _core_ffi
    except ModuleNotFoundError:
        import importlib.util
        from pathlib import Path

        mod_path = Path(__file__).resolve().with_name("_core_ffi.py")
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod


_core_ffi = _load_core_ffi()


def _docs_chunker_lib():
    lib = _core_ffi.load_core_library(auto_build=True, verify_abi=True)
    _core_ffi.init_lean_module(lib, "initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker")
    return lib


class DocStoreError(Exception):
    """Base error for versioned document store operations."""


class DocumentNotFoundError(DocStoreError):
    """Raised when a requested `(bank_id, source)` or `rev` does not exist."""

    def __init__(self, bank_id: str, source: str, rev: int | None = None) -> None:
        self.bank_id = bank_id
        self.source = source
        self.rev = rev
        msg = f"Document not found: bank_id={bank_id!r}, source={source!r}"
        if rev is not None:
            msg += f", rev={rev}"
        super().__init__(msg)


class RevisionConflictError(DocStoreError):
    """Raised when `doc_put(..., expected_rev=...)` observes a different current HEAD rev."""

    def __init__(self, bank_id: str, source: str, *, expected_rev: int, actual_rev: int) -> None:
        self.bank_id = bank_id
        self.source = source
        self.expected_rev = expected_rev
        self.actual_rev = actual_rev
        super().__init__(
            f"Revision conflict for bank_id={bank_id!r}, source={source!r}: "
            f"expected_rev={expected_rev}, actual_rev={actual_rev}"
        )


class RevisionIntegrityError(DocStoreError):
    """Raised when reconstructed revision text fails `content_sha256` verification."""

    def __init__(
        self,
        bank_id: str,
        source: str,
        rev: int,
        *,
        expected_sha256: str,
        actual_sha256: str,
    ) -> None:
        self.bank_id = bank_id
        self.source = source
        self.rev = rev
        self.expected_sha256 = expected_sha256
        self.actual_sha256 = actual_sha256
        super().__init__(
            f"Integrity check failed reconstructing bank_id={bank_id!r}, source={source!r} "
            f"rev={rev}: expected sha256={expected_sha256}, got {actual_sha256}"
        )


@dataclass(frozen=True)
class DocRecord:
    bank_id: str
    source: str
    document_id: str
    rev: int
    head_rev: int
    content: str
    content_hash: str
    size_bytes: int
    metadata: dict[str, Any]
    tags: list[str]
    created_at: str | None
    updated_at: str | None
    versioned: bool = True
    total_lines: int | None = None
    line_offset: int = 1
    lines_returned: int | None = None
    truncated: bool = False


@dataclass(frozen=True)
class DocHeadSummary:
    bank_id: str
    source: str
    document_id: str
    head_rev: int
    content_hash: str
    size_bytes: int
    metadata: dict[str, Any]
    tags: list[str]
    created_at: str | None
    updated_at: str | None


@dataclass(frozen=True)
class DocRevisionEntry:
    bank_id: str
    source: str
    rev: int
    document_id: str
    content_sha256: str
    size_bytes: int
    author: str | None
    message: str | None
    metadata: dict[str, Any]
    created_at: str | None


@dataclass(frozen=True)
class DocPutResult:
    bank_id: str
    source: str
    document_id: str
    rev: int
    content_hash: str
    size_bytes: int
    status: str  # "created" | "updated" | "unchanged"
    versioned: bool = True


def sha256_text(text: str) -> str:
    """Return lowercase hex SHA-256 of UTF-8 encoded `text`."""
    if not isinstance(text, str):
        raise TypeError(f"text must be str, got {type(text).__name__}")
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def _iso_ts(val: Any) -> str | None:
    if val is None:
        return None
    if isinstance(val, datetime.datetime):
        return val.isoformat()
    return str(val)


def _norm_meta(val: Any) -> dict[str, Any]:
    if val is None:
        return {}
    if isinstance(val, str):
        return json.loads(val)
    return dict(val)


def compute_reverse_delta(new_text: str, old_text: str) -> str:
    """Compute a lossless JSON reverse delta transforming `new_text` -> `old_text` via Lean FFI."""
    if not isinstance(new_text, str) or not isinstance(old_text, str):
        raise TypeError("new_text and old_text must be str")
    lib = _docs_chunker_lib()
    return _core_ffi.call_lean_str(
        lib, "prospecta_lean_doc_compute_reverse_delta", new_text, old_text
    )


def apply_reverse_delta(current_text: str, reverse_delta: str) -> str:
    """Apply a JSON reverse delta produced by `compute_reverse_delta` to `current_text` via Lean FFI."""
    if not isinstance(current_text, str):
        raise TypeError(f"current_text must be str, got {type(current_text).__name__}")
    if not reverse_delta:
        return current_text
    if not isinstance(reverse_delta, str):
        raise TypeError(f"reverse_delta must be str, got {type(reverse_delta).__name__}")

    lib = _docs_chunker_lib()
    raw = _core_ffi.call_lean_str(
        lib, "prospecta_lean_doc_apply_reverse_delta", current_text, reverse_delta
    )
    resp = json.loads(raw)
    if not resp.get("ok"):
        raise ValueError(resp.get("error") or "Unsupported reverse_delta format")
    return resp["text"]


def _validate_source(source: str) -> str:
    if not isinstance(source, str) or not source.strip():
        raise ValueError("source must be a non-empty string")
    return source


def doc_put(
    conn,
    *,
    bank_id: str,
    source: str,
    content: str,
    expected_rev: int | None = None,
    metadata: dict[str, Any] | None = None,
    tags: list[str] | None = None,
    author: str | None = None,
    message: str | None = None,
) -> DocPutResult:
    """Create or update a versioned context document at `(bank_id, source)`.

    CAS semantics when `expected_rev` is provided:
      * If the document does not exist yet: `expected_rev` must be `None` or `0`;
        any other value raises `RevisionConflictError(..., actual_rev=0)`.
      * If the document exists at `head_rev`: `expected_rev` (when not `None`) must
        equal `head_rev`, otherwise `RevisionConflictError` is raised.

    If the document already exists and `content_hash`, `metadata`, and `tags` are
    unchanged, returns `status="unchanged"` without bumping `head_rev`.
    """
    source = _validate_source(source)
    if not isinstance(content, str):
        raise TypeError(f"content must be str, got {type(content).__name__}")
    if expected_rev is not None and (not isinstance(expected_rev, int) or expected_rev < 0):
        raise ValueError(f"expected_rev must be a non-negative int or None, got {expected_rev!r}")

    content_hash = sha256_text(content)
    size_bytes = len(content.encode("utf-8"))
    meta_dict = dict(metadata or {})
    meta_json = json.dumps(meta_dict)
    tags_list = list(tags or [])

    with conn.cursor() as cur:
        cur.execute(
            "SELECT pg_advisory_xact_lock(hashtextextended(%s, 0))",
            (f"doc_put:{bank_id}:{source}",),
        )
        cur.execute(
            """
            SELECT h.document_id, h.head_rev, h.content_hash, h.metadata, h.tags, d.original_text
            FROM doc_heads h
            JOIN documents d ON d.id = h.document_id
            WHERE h.bank_id = %(bank_id)s AND h.source = %(source)s
            """,
            {"bank_id": bank_id, "source": source},
        )
        row = cur.fetchone()

        if row is None:
            if expected_rev is not None and expected_rev != 0:
                raise RevisionConflictError(
                    bank_id, source, expected_rev=expected_rev, actual_rev=0
                )
            cur.execute(
                """
                INSERT INTO documents
                    (bank_id, source, original_text, content_hash, tags, document_metadata, versioned)
                VALUES (%(bank_id)s, %(source)s, %(original_text)s, %(content_hash)s,
                        %(tags)s, %(metadata)s::jsonb, TRUE)
                RETURNING id
                """,
                {
                    "bank_id": bank_id,
                    "source": source,
                    "original_text": content,
                    "content_hash": content_hash,
                    "tags": tags_list,
                    "metadata": meta_json,
                },
            )
            doc_id = str(cur.fetchone()[0])
            cur.execute(
                """
                INSERT INTO doc_heads
                    (bank_id, source, document_id, head_rev, content_hash, size_bytes, metadata, tags)
                VALUES (%(bank_id)s, %(source)s, %(doc_id)s::uuid, 1, %(content_hash)s,
                        %(size_bytes)s, %(metadata)s::jsonb, %(tags)s)
                """,
                {
                    "bank_id": bank_id,
                    "source": source,
                    "doc_id": doc_id,
                    "content_hash": content_hash,
                    "size_bytes": size_bytes,
                    "metadata": meta_json,
                    "tags": tags_list,
                },
            )
            cur.execute(
                """
                INSERT INTO document_revisions
                    (bank_id, source, rev, document_id, content_sha256, size_bytes,
                     reverse_delta, author, message, metadata)
                VALUES (%(bank_id)s, %(source)s, 1, %(doc_id)s::uuid, %(content_sha256)s,
                        %(size_bytes)s, '', %(author)s, %(message)s, %(metadata)s::jsonb)
                """,
                {
                    "bank_id": bank_id,
                    "source": source,
                    "doc_id": doc_id,
                    "content_sha256": content_hash,
                    "size_bytes": size_bytes,
                    "author": author,
                    "message": message,
                    "metadata": meta_json,
                },
            )
            return DocPutResult(
                bank_id=bank_id,
                source=source,
                document_id=doc_id,
                rev=1,
                content_hash=content_hash,
                size_bytes=size_bytes,
                status="created",
                versioned=True,
            )

        doc_id_raw, head_rev, prev_hash, prev_meta_raw, prev_tags_raw, prev_text = row
        doc_id = str(doc_id_raw)
        if expected_rev is not None and expected_rev != head_rev:
            raise RevisionConflictError(
                bank_id, source, expected_rev=expected_rev, actual_rev=head_rev
            )

        # A delta against corrupt bytes makes the old revision unrecoverable.
        actual_sha = sha256_text(prev_text)
        if prev_hash != actual_sha:
            raise RevisionIntegrityError(
                bank_id, source, head_rev, expected_sha256=prev_hash, actual_sha256=actual_sha
            )
        prev_meta = _norm_meta(prev_meta_raw)
        prev_tags = list(prev_tags_raw or [])
        if prev_hash == content_hash and prev_meta == meta_dict and prev_tags == tags_list:
            return DocPutResult(
                bank_id=bank_id,
                source=source,
                document_id=doc_id,
                rev=head_rev,
                content_hash=content_hash,
                size_bytes=size_bytes,
                status="unchanged",
                versioned=True,
            )

        new_rev = head_rev + 1
        rev_delta = compute_reverse_delta(content, prev_text)

        cur.execute(
            """
            UPDATE document_revisions
            SET reverse_delta = %(reverse_delta)s
            WHERE bank_id = %(bank_id)s AND source = %(source)s AND rev = %(prev_rev)s
            """,
            {
                "bank_id": bank_id,
                "source": source,
                "prev_rev": head_rev,
                "reverse_delta": rev_delta,
            },
        )
        cur.execute(
            """
            UPDATE documents
            SET original_text = %(original_text)s,
                content_hash = %(content_hash)s,
                tags = %(tags)s,
                document_metadata = %(metadata)s::jsonb,
                versioned = TRUE,
                updated_at = now()
            WHERE id = %(doc_id)s::uuid
            """,
            {
                "doc_id": doc_id,
                "original_text": content,
                "content_hash": content_hash,
                "tags": tags_list,
                "metadata": meta_json,
            },
        )
        cur.execute(
            """
            UPDATE doc_heads
            SET head_rev = %(head_rev)s,
                content_hash = %(content_hash)s,
                size_bytes = %(size_bytes)s,
                metadata = %(metadata)s::jsonb,
                tags = %(tags)s,
                updated_at = now()
            WHERE bank_id = %(bank_id)s AND source = %(source)s
            """,
            {
                "bank_id": bank_id,
                "source": source,
                "head_rev": new_rev,
                "content_hash": content_hash,
                "size_bytes": size_bytes,
                "metadata": meta_json,
                "tags": tags_list,
            },
        )
        cur.execute(
            """
            INSERT INTO document_revisions
                (bank_id, source, rev, document_id, content_sha256, size_bytes,
                 reverse_delta, author, message, metadata)
            VALUES (%(bank_id)s, %(source)s, %(rev)s, %(doc_id)s::uuid, %(content_sha256)s,
                    %(size_bytes)s, '', %(author)s, %(message)s, %(metadata)s::jsonb)
            """,
            {
                "bank_id": bank_id,
                "source": source,
                "rev": new_rev,
                "doc_id": doc_id,
                "content_sha256": content_hash,
                "size_bytes": size_bytes,
                "author": author,
                "message": message,
                "metadata": meta_json,
            },
        )
        return DocPutResult(
            bank_id=bank_id,
            source=source,
            document_id=doc_id,
            rev=new_rev,
            content_hash=content_hash,
            size_bytes=size_bytes,
            status="updated",
            versioned=True,
        )


def slice_doc_lines(
    text: str,
    *,
    offset: int | None = None,
    limit: int | None = None,
) -> dict[str, Any]:
    """Slice `text` by 1-indexed line `offset` (default 1) and optional `limit` via Lean FFI."""
    if offset is not None and (isinstance(offset, bool) or not isinstance(offset, int) or offset < 1):
        raise ValueError(f"offset must be >= 1 or None, got {offset!r}")
    if limit is not None and (isinstance(limit, bool) or not isinstance(limit, int) or limit < 1):
        raise ValueError(f"limit must be >= 1 or None, got {limit!r}")
    req: dict[str, Any] = {"text": text}
    if offset is not None:
        req["offset"] = offset
    if limit is not None:
        req["limit"] = limit
    lib = _docs_chunker_lib()
    raw = _core_ffi.call_lean_str(lib, "prospecta_lean_doc_slice_lines", json.dumps(req))
    resp = json.loads(raw)
    if not resp.get("ok"):
        raise ValueError(resp.get("error", "slice_doc_lines failed"))
    return resp


def doc_get(
    conn,
    *,
    bank_id: str,
    source: str,
    rev: int | None = None,
    offset: int | None = None,
    limit: int | None = None,
) -> DocRecord:
    """Read a versioned context document (full text or 1-indexed line slice).

    * `rev is None` (or `rev == head_rev`): O(1) read directly from `doc_heads` + `documents`.
    * `1 <= rev < head_rev`: walks backwards from `head_rev - 1` down to `rev` applying
      reverse deltas and verifies `sha256_text(reconstructed) == content_sha256`.
    * `offset` (1-indexed line number, >= 1) and `limit` (>= 1): optional line-range slicing
      delegated to Lean `sliceDocLines` via `libprospecta_core` after full-document SHA-256
      verification.
    """
    source = _validate_source(source)
    if rev is not None and (not isinstance(rev, int) or rev < 1):
        raise ValueError(f"rev must be >= 1 or None, got {rev!r}")
    if offset is not None and (isinstance(offset, bool) or not isinstance(offset, int) or offset < 1):
        raise ValueError(f"offset must be >= 1 or None, got {offset!r}")
    if limit is not None and (isinstance(limit, bool) or not isinstance(limit, int) or limit < 1):
        raise ValueError(f"limit must be >= 1 or None, got {limit!r}")

    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT h.document_id, h.head_rev, h.content_hash, h.size_bytes,
                   h.metadata, h.tags, h.created_at, h.updated_at,
                   d.original_text, d.versioned
            FROM doc_heads h
            JOIN documents d ON d.id = h.document_id
            WHERE h.bank_id = %(bank_id)s AND h.source = %(source)s
            """,
            {"bank_id": bank_id, "source": source},
        )
        head_row = cur.fetchone()
        if head_row is None:
            raise DocumentNotFoundError(bank_id, source, rev=rev)

        (
            doc_id_raw,
            head_rev,
            head_hash,
            head_size,
            head_meta_raw,
            head_tags_raw,
            created_at,
            updated_at,
            head_text,
            versioned,
        ) = head_row
        doc_id = str(doc_id_raw)
        head_meta = _norm_meta(head_meta_raw)
        head_tags = list(head_tags_raw or [])

        if rev is None or rev == head_rev:
            actual_sha = sha256_text(head_text)
            if actual_sha != head_hash:
                raise RevisionIntegrityError(
                    bank_id, source, head_rev, expected_sha256=head_hash, actual_sha256=actual_sha
                )
            sliced = slice_doc_lines(head_text, offset=offset, limit=limit)
            return DocRecord(
                bank_id=bank_id,
                source=source,
                document_id=doc_id,
                rev=head_rev,
                head_rev=head_rev,
                content=sliced["content"],
                content_hash=head_hash,
                size_bytes=head_size,
                metadata=head_meta,
                tags=head_tags,
                created_at=_iso_ts(created_at),
                updated_at=_iso_ts(updated_at),
                versioned=bool(versioned),
                total_lines=sliced["total_lines"],
                line_offset=sliced["line_offset"],
                lines_returned=sliced["lines_returned"],
                truncated=bool(sliced["truncated"]),
            )

        if rev > head_rev:
            raise DocumentNotFoundError(bank_id, source, rev=rev)

        cur.execute(
            """
            SELECT rev, content_sha256, size_bytes, reverse_delta, metadata, created_at
            FROM document_revisions
            WHERE bank_id = %(bank_id)s AND source = %(source)s
              AND rev >= %(target_rev)s AND rev < %(head_rev)s
            ORDER BY rev DESC
            """,
            {"bank_id": bank_id, "source": source, "target_rev": rev, "head_rev": head_rev},
        )
        rev_rows = cur.fetchall()

    expected_revs = list(range(head_rev - 1, rev - 1, -1))
    if [r[0] for r in rev_rows] != expected_revs:
        raise DocumentNotFoundError(bank_id, source, rev=rev)

    text = head_text
    target_sha = ""
    target_size = 0
    target_meta: dict[str, Any] = {}
    target_created_at: Any = None

    for r_rev, r_sha, r_size, r_delta, r_meta, r_created in rev_rows:
        text = apply_reverse_delta(text, r_delta)
        if r_rev == rev:
            target_sha = r_sha
            target_size = r_size
            target_meta = _norm_meta(r_meta)
            target_created_at = r_created

    actual_sha = sha256_text(text)
    if actual_sha != target_sha:
        raise RevisionIntegrityError(
            bank_id, source, rev, expected_sha256=target_sha, actual_sha256=actual_sha
        )

    sliced = slice_doc_lines(text, offset=offset, limit=limit)
    return DocRecord(
        bank_id=bank_id,
        source=source,
        document_id=doc_id,
        rev=rev,
        head_rev=head_rev,
        content=sliced["content"],
        content_hash=target_sha,
        size_bytes=target_size,
        metadata=target_meta,
        tags=head_tags,
        created_at=_iso_ts(target_created_at),
        updated_at=_iso_ts(updated_at),
        versioned=bool(versioned),
        total_lines=sliced["total_lines"],
        line_offset=sliced["line_offset"],
        lines_returned=sliced["lines_returned"],
        truncated=bool(sliced["truncated"]),
    )


def doc_list(
    conn,
    *,
    bank_id: str,
    prefix: str | None = None,
    limit: int = 100,
    offset: int = 0,
) -> list[DocHeadSummary]:
    """List versioned context document heads in `bank_id`, optionally filtered by `source` prefix."""
    if limit < 1:
        raise ValueError(f"limit must be >= 1, got {limit}")
    if offset < 0:
        raise ValueError(f"offset must be >= 0, got {offset}")

    with conn.cursor() as cur:
        if prefix:
            like_pattern = prefix.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
            cur.execute(
                """
                SELECT bank_id, source, document_id, head_rev, content_hash,
                       size_bytes, metadata, tags, created_at, updated_at
                FROM doc_heads
                WHERE bank_id = %(bank_id)s AND source LIKE %(prefix)s ESCAPE '\'
                ORDER BY source ASC
                LIMIT %(limit)s OFFSET %(offset)s
                """,
                {"bank_id": bank_id, "prefix": like_pattern, "limit": limit, "offset": offset},
            )
        else:
            cur.execute(
                """
                SELECT bank_id, source, document_id, head_rev, content_hash,
                       size_bytes, metadata, tags, created_at, updated_at
                FROM doc_heads
                WHERE bank_id = %(bank_id)s
                ORDER BY source ASC
                LIMIT %(limit)s OFFSET %(offset)s
                """,
                {"bank_id": bank_id, "limit": limit, "offset": offset},
            )
        rows = cur.fetchall()

    return [
        DocHeadSummary(
            bank_id=r[0],
            source=r[1],
            document_id=str(r[2]),
            head_rev=r[3],
            content_hash=r[4],
            size_bytes=r[5],
            metadata=_norm_meta(r[6]),
            tags=list(r[7] or []),
            created_at=_iso_ts(r[8]),
            updated_at=_iso_ts(r[9]),
        )
        for r in rows
    ]


def doc_history(
    conn,
    *,
    bank_id: str,
    source: str,
    limit: int = 50,
    offset: int = 0,
) -> list[DocRevisionEntry]:
    """Return revision history entries for `(bank_id, source)` ordered newest-first."""
    source = _validate_source(source)
    if limit < 1:
        raise ValueError(f"limit must be >= 1, got {limit}")
    if offset < 0:
        raise ValueError(f"offset must be >= 0, got {offset}")

    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT bank_id, source, rev, document_id, content_sha256,
                   size_bytes, author, message, metadata, created_at
            FROM document_revisions
            WHERE bank_id = %(bank_id)s AND source = %(source)s
            ORDER BY rev DESC
            LIMIT %(limit)s OFFSET %(offset)s
            """,
            {"bank_id": bank_id, "source": source, "limit": limit, "offset": offset},
        )
        rows = cur.fetchall()

    if not rows and offset == 0:
        raise DocumentNotFoundError(bank_id, source)

    return [
        DocRevisionEntry(
            bank_id=r[0],
            source=r[1],
            rev=r[2],
            document_id=str(r[3]),
            content_sha256=r[4],
            size_bytes=r[5],
            author=r[6],
            message=r[7],
            metadata=_norm_meta(r[8]),
            created_at=_iso_ts(r[9]),
        )
        for r in rows
    ]
