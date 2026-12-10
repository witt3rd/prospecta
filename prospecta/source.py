"""Index records IN PLACE from views a host application provides.

Prospecta knows nothing about the host: it only reads a view contract (see
docs/source-contract.md) from a configured schema. It never copies record text
into a store of record. What it keeps are derived items (chunks, anticipated
embeddings) plus one reference row per record
(source_refs: kind, record id, revision, filter columns; no text).

All operations are idempotent and keyed by (kind, record_id, revision).
"""
from __future__ import annotations

import ctypes
import hashlib
import json
import logging
import os
import queue
import threading
from dataclasses import dataclass, field

from prospecta._chunker import chunk_paragraphs
from prospecta._core_ffi import load_core_library
from prospecta._retain import CHUNK_MAX_CHARS, CHUNK_OVERLAP_CHARS
from prospecta.db.queries import _vec_literal, delete_memory_items_for_document

logger = logging.getLogger(__name__)

MAX_INDEX_CONCURRENCY = 32
DEFAULT_INDEX_CONCURRENCY = 8

_INITIALIZED_LIBS: set[int] = set()
_LEAN_STR_SIZE_OFFSET = ctypes.sizeof(ctypes.c_size_t)
_LEAN_STR_DATA_OFFSET = ctypes.sizeof(ctypes.c_size_t) * 4


def _source_contract_lib() -> ctypes.CDLL:
    lib = load_core_library(auto_build=True, verify_abi=True)
    key = id(lib)
    if key not in _INITIALIZED_LIBS:
        lib.lean_mk_string_from_bytes.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        lib.lean_mk_string_from_bytes.restype = ctypes.c_void_p

        lib.lean_dec_ref_cold.argtypes = [ctypes.c_void_p]
        lib.lean_dec_ref_cold.restype = None

        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_SourceContract.argtypes = [ctypes.c_uint8]
        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_SourceContract.restype = ctypes.c_void_p

        res = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_SourceContract(1)
        if not res:
            raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_SourceContract returned NULL")
        tag = ctypes.c_uint8.from_address(res + 7).value
        lib.lean_dec_ref_cold(res)
        if tag != 0:
            raise RuntimeError(f"initialize_ProspectaSpec_ProspectaSpec_FFI_SourceContract failed (tag={tag})")

        lib.prospecta_lean_source_clamp_concurrency.argtypes = [ctypes.c_int64]
        lib.prospecta_lean_source_clamp_concurrency.restype = ctypes.c_uint32

        lib.prospecta_lean_source_is_valid_ident.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_source_is_valid_ident.restype = ctypes.c_uint8

        lib.prospecta_lean_source_validate_config.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_source_validate_config.restype = ctypes.c_void_p

        lib.prospecta_lean_source_config_from_env.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_source_config_from_env.restype = ctypes.c_void_p

        lib.prospecta_lean_source_document_record_id.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        lib.prospecta_lean_source_document_record_id.restype = ctypes.c_void_p

        lib.prospecta_lean_source_ref_metadata.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_source_ref_metadata.restype = ctypes.c_void_p

        lib.prospecta_lean_source_tally_coverage.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_source_tally_coverage.restype = ctypes.c_void_p

        _INITIALIZED_LIBS.add(key)
    return lib


def _mk_lean_str(lib: ctypes.CDLL, value: str) -> ctypes.c_void_p:
    raw = value.encode("utf-8")
    ptr = lib.lean_mk_string_from_bytes(raw, len(raw))
    if not ptr:
        raise RuntimeError("lean_mk_string_from_bytes returned NULL")
    return ptr


def _read_and_dec_lean_str(lib: ctypes.CDLL, obj: ctypes.c_void_p) -> str:
    if not obj:
        raise RuntimeError("Lean SourceContract FFI returned NULL string object")
    try:
        size = ctypes.c_size_t.from_address(obj + _LEAN_STR_SIZE_OFFSET).value
        raw = ctypes.string_at(obj + _LEAN_STR_DATA_OFFSET, size - 1)
        return raw.decode("utf-8")
    finally:
        lib.lean_dec_ref_cold(obj)


def _clamp_concurrency(n: int) -> int:
    lib = _source_contract_lib()
    return int(lib.prospecta_lean_source_clamp_concurrency(int(n)))


def default_concurrency() -> int:
    """PROSPECTA_INDEX_CONCURRENCY (default 8), clamped to 1..32."""
    raw = os.environ.get("PROSPECTA_INDEX_CONCURRENCY")
    try:
        n = int(raw) if raw else DEFAULT_INDEX_CONCURRENCY
    except ValueError:
        n = DEFAULT_INDEX_CONCURRENCY
    return _clamp_concurrency(n)


# The fixed columns every source view must provide, with the Postgres type
# family each is read as (the view may use any castable type, e.g. uuid ids).
SOURCE_COLUMNS = (
    "kind", "record_id", "revision", "title", "text",
    "person", "project", "created_date", "audience_key", "deleted_at",
)
DEFAULT_VIEWS = ("records",)


class SourceContractError(RuntimeError):
    """A configured source view is missing or lacks contract columns."""


def _ident(name: str, what: str) -> str:
    lib = _source_contract_lib()
    if not lib.prospecta_lean_source_is_valid_ident(_mk_lean_str(lib, name or "")):
        raise SourceContractError(f"invalid {what} {name!r}")
    return name


@dataclass(frozen=True)
class SourceConfig:
    schema: str
    views: tuple[str, ...] = DEFAULT_VIEWS

    def __post_init__(self):
        lib = _source_contract_lib()
        payload = json.dumps({"schema": self.schema or "", "views": list(self.views)})
        resp = json.loads(_read_and_dec_lean_str(
            lib, lib.prospecta_lean_source_validate_config(_mk_lean_str(lib, payload))))
        if not resp.get("ok"):
            raise SourceContractError(resp.get("error") or f"invalid source config {self.schema!r}")

    @classmethod
    def from_env(cls) -> "SourceConfig | None":
        """PROSPECTA_SOURCE_SCHEMA (+ PROSPECTA_SOURCE_VIEWS, comma list)."""
        lib = _source_contract_lib()
        schema_raw = os.environ.get("PROSPECTA_SOURCE_SCHEMA")
        views_raw = os.environ.get("PROSPECTA_SOURCE_VIEWS")
        views_list = views_raw.split(",") if views_raw is not None else []
        payload = json.dumps({"schema": schema_raw, "views": views_list})
        resp = json.loads(_read_and_dec_lean_str(
            lib, lib.prospecta_lean_source_config_from_env(_mk_lean_str(lib, payload))))
        if not resp.get("ok"):
            raise SourceContractError(resp.get("error") or "invalid source config")
        cfg = resp.get("config")
        if cfg is None:
            return None
        return cls(cfg["schema"], tuple(cfg["views"]))

    def union_sql(self, where: str = "") -> str:
        cols = ("kind::text AS kind, record_id::text AS record_id, revision::text AS revision, "
                "title::text AS title, text::text AS text, person::text AS person, "
                "project::text AS project, created_date::date AS created_date, "
                "audience_key::text AS audience_key, deleted_at::timestamptz AS deleted_at")
        parts = [f'SELECT {cols} FROM "{self.schema}"."{v}" {where}' for v in self.views]
        return " UNION ALL ".join(parts)


@dataclass
class IndexResult:
    kind: str
    record_id: str
    status: str            # indexed | unchanged | removed | absent
    revision: str | None = None
    items: int = 0

    def as_dict(self) -> dict:
        return {"kind": self.kind, "record_id": self.record_id, "status": self.status,
                "revision": self.revision, "items": self.items}


@dataclass
class Coverage:
    """host views vs derived items, for one kind (and optionally one project)."""
    kind: str
    project: str | None
    live: int = 0                         # records the views show as not deleted
    indexed: int = 0                      # of those, current in Prospecta
    missing: list[dict] = field(default_factory=list)   # {record_id, revision}
    stale: list[dict] = field(default_factory=list)     # {record_id, revision, indexed_revision}
    orphaned: list[dict] = field(default_factory=list)  # derived, but gone/deleted in the view

    def as_dict(self) -> dict:
        return {"kind": self.kind, "project": self.project, "live": self.live,
                "indexed": self.indexed, "missing": self.missing, "stale": self.stale,
                "orphaned": self.orphaned}


class SourceIndexer:
    """Index/remove/coverage over the host views, writing into a Memory's bank."""

    def __init__(self, memory, config: SourceConfig, concurrency: int | None = None):
        """A record is indexed as chunk items only, with no model call."""
        self._m = memory
        self.config = config
        self.concurrency = default_concurrency() if concurrency is None else concurrency

    def _workers(self, concurrency: int | None) -> int:
        n = self.concurrency if concurrency is None else concurrency
        return _clamp_concurrency(int(n))

    def _map(self, fn, items: list, concurrency: int | None) -> list:
        """fn(item) for every item, in order, on up to `concurrency` worker
        threads. fn must not raise (callers catch per item). Workers create no
        connections of their own: each borrows from the Memory's shared pool for
        the length of one item, and their number is capped by that pool's size.
        Excess items wait in a queue; none is dropped."""
        n = min(self._workers(concurrency), len(items), self._m._pool.max_size)
        if n <= 1:
            return [fn(i) for i in items]
        todo: queue.SimpleQueue = queue.SimpleQueue()
        for idx, item in enumerate(items):
            todo.put((idx, item))
        out: list = [None] * len(items)
        crashed: list[BaseException] = []

        def work():
            try:
                while True:
                    try:
                        idx, item = todo.get_nowait()
                    except queue.Empty:
                        return
                    out[idx] = fn(item)
            except BaseException as e:  # a bug in fn: stop this worker, report it
                crashed.append(e)

        threads = [threading.Thread(target=work, name=f"prospecta-index-{i}", daemon=True)
                   for i in range(n)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        if crashed:
            raise crashed[0]
        return out

    # -- contract ---------------------------------------------------------
    def check_contract(self) -> None:
        """Raise SourceContractError unless every view exists with all columns
        and is readable by this role."""
        with self._m._pool.connection() as conn:
            for v in self.config.views:
                rows = conn.execute(
                    "SELECT a.attname FROM pg_attribute a "
                    "WHERE a.attrelid = to_regclass(%s) AND a.attnum > 0 AND NOT a.attisdropped",
                    (f'"{self.config.schema}"."{v}"',)).fetchall()
                have = {r[0] for r in rows}
                if not have:
                    raise SourceContractError(
                        f"source view {self.config.schema}.{v} does not exist")
                missing = [c for c in SOURCE_COLUMNS if c not in have]
                if missing:
                    raise SourceContractError(
                        f"source view {self.config.schema}.{v} lacks columns: {', '.join(missing)}")
                try:
                    conn.execute(f'SELECT 1 FROM "{self.config.schema}"."{v}" LIMIT 0')
                except Exception as e:
                    conn.rollback()
                    raise SourceContractError(
                        f"source view {self.config.schema}.{v} is not readable: {e}") from e
            conn.rollback()

    # -- reading the view -------------------------------------------------
    def _fetch(self, conn, kind: str, record_id: str) -> dict | None:
        sql = (f"SELECT * FROM ({self.config.union_sql()}) s "
               "WHERE kind = %s AND record_id = %s LIMIT 1")
        cur = conn.execute(sql, (kind, record_id))
        row = cur.fetchone()
        return dict(zip(SOURCE_COLUMNS, row)) if row else None

    # -- index one --------------------------------------------------------
    def index_record(self, kind: str, record_id: str) -> IndexResult:
        return self._sync(kind, record_id, lambda conn: self._fetch(conn, kind, record_id))

    def _sync(self, kind: str, record_id: str, load) -> IndexResult:
        """Bring one reference in line with the view; `load(conn)` returns the
        record to index, or None when there is none."""
        m = self._m
        bank = m._default_bank_id
        with m._pool.connection() as conn:
            conn.execute("SELECT pg_advisory_xact_lock(hashtextextended(%s, 0))",
                         (f"source:{bank}:{kind}:{record_id}",))
            try:
                rec = load(conn)
            except Exception:
                conn.rollback()
                raise
            ref = conn.execute(
                "SELECT revision, document_id FROM source_refs "
                "WHERE bank_id = %s AND kind = %s AND record_id = %s",
                (bank, kind, record_id)).fetchone()
            if rec is None or rec["deleted_at"] is not None:
                if ref is None:
                    conn.commit()
                    return IndexResult(kind, record_id, "absent")
                self._retire(conn, ref[1])
                conn.commit()
                return IndexResult(kind, record_id, "removed", ref[0])
            revision = rec["revision"]
            if ref is not None and ref[0] == revision:
                conn.commit()
                return IndexResult(kind, record_id, "unchanged", revision)
            if m._embed is None:
                raise RuntimeError("indexing requires an `embed` callable")
            if ref is not None:
                self._retire(conn, ref[1])
            items = self._build_items(rec)
            self._write(conn, bank, rec, items)
            conn.commit()
        return IndexResult(kind, record_id, "indexed", revision, len(items))

    # -- document scope / reconcile ----------------------------------------
    def _fetch_document(self, conn, kind: str, project: str, title: str) -> dict | None:
        """Every live row of `kind` in `project` with `title`, as one record.
        Its text is the rows' texts in (created_date, record_id) order; its
        revision is a hash of the rows' (record_id, revision) pairs, so any
        piece added, removed or changed moves it. None when no live row remains."""
        sql = (f"SELECT * FROM ({self.config.union_sql()}) s WHERE kind = %s "
               "AND project IS NOT DISTINCT FROM %s AND title IS NOT DISTINCT FROM %s "
               "AND deleted_at IS NULL")
        rows = [dict(zip(SOURCE_COLUMNS, r)) for r in conn.execute(sql, (kind, project, title))]
        if not rows:
            return None
        rows.sort(key=lambda r: (r["created_date"] is None, r["created_date"], r["record_id"]))
        if len({r["audience_key"] or "" for r in rows}) > 1:
            raise ValueError("pieces of one document have different audience keys")
        people = {r["person"] for r in rows}
        dates = [r["created_date"] for r in rows if r["created_date"]]
        rev = hashlib.sha256(json.dumps([[r["record_id"], r["revision"]] for r in rows]).encode()).hexdigest()
        return {"kind": kind, "record_id": document_record_id(project, title), "revision": rev,
                "title": title, "text": "\n\n".join((r["text"] or "").strip() for r in rows),
                "person": people.pop() if len(people) == 1 else None, "project": project,
                "created_date": min(dates) if dates else None,
                "audience_key": rows[0]["audience_key"], "deleted_at": None}

    def reconcile(self, refs: list[dict], concurrency: int | None = None) -> dict:
        """Re-read the views for each reference ({kind, record_id} or
        {kind, project, title}) and index, leave or retire it. Idempotent.
        References run on up to `concurrency` worker threads; the result is the
        same as running them one by one (unreadable keeps the request order)."""
        def one(ref):
            try:
                kind = ref.get("kind") if isinstance(ref, dict) else None
                if not isinstance(kind, str) or not kind:
                    raise ValueError("kind is required (string)")
                if isinstance(ref.get("record_id"), str) and ref["record_id"]:
                    return self.index_record(kind, ref["record_id"]).status, None
                if isinstance(ref.get("project"), str) and isinstance(ref.get("title"), str):
                    project, title = ref["project"], ref["title"]
                    res = self._sync(kind, document_record_id(project, title),
                                     lambda conn: self._fetch_document(conn, kind, project, title))
                    return res.status, None
                raise ValueError("reference needs record_id, or project and title")
            except Exception as e:
                logger.warning("reconcile: cannot read %r: %s", ref, e)
                return None, {"reference": ref, "error": str(e)}

        counts = {"indexed": 0, "unchanged": 0, "removed": 0, "absent": 0}
        unreadable: list[dict] = []
        for status, err in self._map(one, list(refs), concurrency):
            if err is not None:
                unreadable.append(err)
            else:
                counts[status] += 1
        return {**counts, "unreadable": unreadable}

    def _build_items(self, rec: dict) -> list[dict]:
        m = self._m
        title = (rec["title"] or "").strip()
        text = rec["text"] or ""
        body = f"{title}\n\n{text}".strip() if title else text.strip()
        meta = ref_metadata(rec)
        items: list[dict] = []
        chunks = chunk_paragraphs(body, CHUNK_MAX_CHARS, CHUNK_OVERLAP_CHARS) if body else []
        texts = [c.content for c in chunks]
        vecs = m._embed(texts) if texts else []
        if len(vecs) != len(texts):
            raise RuntimeError(f"embed() returned {len(vecs)} vectors for {len(texts)} inputs")
        for c, vec in zip(chunks, vecs):
            items.append({"content": c.content, "original_chunk": c.content, "embedding": vec,
                          "metadata": meta, "llm_generated": False, "kind": "chunk",
                          "ordinal": c.ordinal, "char_start": c.char_start, "char_end": c.char_end})
        return items

    def _write(self, conn, bank: str, rec: dict, items: list[dict]) -> str:
        meta = ref_metadata(rec)
        chash = hashlib.sha256(
            f"{rec['kind']}\x00{rec['record_id']}\x00{rec['revision']}".encode()).hexdigest()
        doc_id = str(conn.execute(
            "INSERT INTO documents (bank_id, source, original_text, content_hash, "
            "document_metadata, created_on, person, source_kind) "
            "VALUES (%s, %s, '', %s, %s::jsonb, %s, %s, %s) RETURNING id",
            (bank, f"{rec['kind']}:{rec['record_id']}", chash, json.dumps(meta),
             rec["created_date"], rec["person"], rec["kind"])).fetchone()[0])
        for it in items:
            conn.execute(
                "INSERT INTO memory_items (bank_id, document_id, content, original_chunk, "
                "embedding, metadata, llm_generated, kind, ordinal, char_start, char_end) "
                "VALUES (%s, %s, %s, %s, %s::vector, %s::jsonb, %s, %s, %s, %s, %s)",
                (bank, doc_id, it["content"], it["original_chunk"], _vec_literal(it["embedding"]),
                 json.dumps(it["metadata"]), it["llm_generated"], it["kind"],
                 it.get("ordinal"), it.get("char_start"), it.get("char_end")))
        conn.execute(
            "INSERT INTO source_refs (bank_id, kind, record_id, revision, document_id, "
            "person, project, created_date, audience_key) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s)",
            (bank, rec["kind"], rec["record_id"], rec["revision"], doc_id,
             rec["person"], rec["project"], rec["created_date"], rec["audience_key"]))
        return doc_id

    @staticmethod
    def _retire(conn, document_id) -> None:
        """Drop every derived item of a record (the ref row cascades)."""
        delete_memory_items_for_document(conn, document_id=str(document_id))
        conn.execute("DELETE FROM documents WHERE id = %s", (document_id,))

    # -- remove / reindex -------------------------------------------------
    def remove_record(self, kind: str, record_id: str) -> IndexResult:
        """Retire a record's derived items now, whatever the view says."""
        bank = self._m._default_bank_id
        with self._m._pool.connection() as conn:
            conn.execute("SELECT pg_advisory_xact_lock(hashtextextended(%s, 0))",
                         (f"source:{bank}:{kind}:{record_id}",))
            ref = conn.execute(
                "SELECT revision, document_id FROM source_refs "
                "WHERE bank_id = %s AND kind = %s AND record_id = %s",
                (bank, kind, record_id)).fetchone()
            if ref is not None:
                self._retire(conn, ref[1])
            conn.commit()
        return IndexResult(kind, record_id, "removed" if ref else "absent",
                           ref[0] if ref else None)

    def reindex_kind(self, kind: str, concurrency: int | None = None) -> dict:
        """Index every record of `kind` the views show, retire the ones that are
        deleted or gone. Idempotent: current records are left untouched."""
        bank = self._m._default_bank_id
        with self._m._pool.connection() as conn:
            seen = [r[0] for r in conn.execute(
                f"SELECT record_id FROM ({self.config.union_sql()}) s WHERE kind = %s", (kind,))]
            known = [r[0] for r in conn.execute(
                "SELECT record_id FROM source_refs WHERE bank_id = %s AND kind = %s", (bank, kind))]
            conn.rollback()
        counts: dict[str, int] = {"indexed": 0, "unchanged": 0, "removed": 0, "absent": 0}
        for status in self._map(lambda rid: self.index_record(kind, rid).status,
                                sorted(set(seen) | set(known)), concurrency):
            counts[status] += 1
        return {"kind": kind, **counts}

    def _document_state(self, kind: str, record_id: str) -> dict | None:
        """For a document-scope record id, the record built from its live rows
        now; None if the id is not document-scope or no live row remains."""
        if not record_id.startswith("doc:"):
            return None
        try:
            project, title = json.loads(record_id[4:])
            with self._m._pool.connection() as conn:
                try:
                    return self._fetch_document(conn, kind, project, title)
                finally:
                    conn.rollback()
        except Exception as e:
            logger.warning("coverage: cannot read document %s: %s", record_id, e)
            return None

    # -- coverage ---------------------------------------------------------
    def coverage(self, kind: str | None = None, project: str | None = None) -> list[Coverage]:
        """One Coverage per (kind, project): the host's live records against the
        derived items, naming exactly which references are missing or stale."""
        bank = self._m._default_bank_id
        with self._m._pool.connection() as conn:
            where, params = [], []
            if kind:
                where.append("kind = %s"); params.append(kind)
            if project:
                where.append("project = %s"); params.append(project)
            w = ("WHERE " + " AND ".join(where)) if where else ""
            host = conn.execute(
                "SELECT kind, project, record_id, revision, deleted_at FROM "
                f"({self.config.union_sql()}) s {w}", params).fetchall()
            rw, rp = ["bank_id = %s"], [bank]
            if kind:
                rw.append("kind = %s"); rp.append(kind)
            if project:
                rw.append("project = %s"); rp.append(project)
            refs = conn.execute(
                "SELECT kind, project, record_id, revision FROM source_refs WHERE "
                + " AND ".join(rw), rp).fetchall()
            conn.rollback()
        derived = {(k, rid): (rev, p) for k, p, rid, rev in refs}
        buckets: dict[tuple[str, str | None], dict] = {}

        def bucket(k: str, p: str | None) -> dict:
            return buckets.setdefault((k, p), {
                "host_entries": [],
                "unmatched_derived": [],
                "host_rev": {},
                "have_rev": {},
                "doc_rev": {},
            })

        host_keys = set()
        for k, p, rid, rev, deleted in sorted(host, key=lambda r: (r[0], r[1] or "", r[2])):
            host_keys.add((k, rid))
            b = bucket(k, p)
            have = derived.get((k, rid))
            have_rev = have[0] if have is not None else None
            b["host_entries"].append({
                "kind": k,
                "project": p,
                "record_id": rid,
                "revision": rev,
                "deleted": deleted is not None,
                "have_rev": have_rev,
            })
            b["host_rev"][rid] = rev
            if have_rev is not None:
                b["have_rev"][rid] = have_rev
        for (k, rid), (have, p) in sorted(derived.items()):
            if (k, rid) in host_keys:
                continue
            doc = self._document_state(k, rid)
            doc_rev = doc["revision"] if doc is not None else None
            b = bucket(k, p)
            b["unmatched_derived"].append({
                "record_id": rid,
                "have_rev": have,
                "doc_rev": doc_rev,
            })
            b["have_rev"][rid] = have
            if doc_rev is not None:
                b["doc_rev"][rid] = doc_rev
        if kind and not any(k == kind for k, _ in buckets):
            bucket(kind, project)

        lib = _source_contract_lib()
        out: list[Coverage] = []
        for (k, p), b in sorted(buckets.items(), key=lambda item: (item[0][0], item[0][1] or "")):
            payload = json.dumps({
                "kind": k,
                "project": p,
                "host_entries": b["host_entries"],
                "unmatched_derived": b["unmatched_derived"],
            })
            resp = json.loads(_read_and_dec_lean_str(
                lib, lib.prospecta_lean_source_tally_coverage(_mk_lean_str(lib, payload))))
            if not resp.get("ok"):
                raise RuntimeError(resp.get("error") or "tally_coverage failed")
            cov_data = resp["coverage"]
            missing = [{"record_id": rid, "revision": b["host_rev"][rid]}
                       for rid in cov_data["missing"]]
            stale = [{
                "record_id": rid,
                "revision": b["doc_rev"][rid] if rid in b["doc_rev"] else b["host_rev"][rid],
                "indexed_revision": b["have_rev"][rid],
            } for rid in cov_data["stale"]]
            orphaned = [{"record_id": rid, "indexed_revision": b["have_rev"][rid]}
                        for rid in cov_data["orphaned"]]
            out.append(Coverage(
                kind=cov_data["kind"],
                project=cov_data["project"],
                live=cov_data["live"],
                indexed=cov_data["indexed"],
                missing=missing,
                stale=stale,
                orphaned=orphaned,
            ))
        return out


def document_record_id(project: str, title: str) -> str:
    """The record id under which a (project, title) document is kept."""
    lib = _source_contract_lib()
    resp = json.loads(_read_and_dec_lean_str(
        lib,
        lib.prospecta_lean_source_document_record_id(
            _mk_lean_str(lib, project),
            _mk_lean_str(lib, title),
        ),
    ))
    if not resp.get("ok"):
        raise RuntimeError(resp.get("error") or "document_record_id failed")
    return resp["record_id"]


def ref_metadata(rec: dict) -> dict:
    """Metadata stamped on every derived item (and used for lookup filters)."""
    lib = _source_contract_lib()
    created = rec.get("created_date")
    created_str = created.isoformat() if hasattr(created, "isoformat") else (created or None)
    payload = json.dumps({
        "kind": rec["kind"],
        "record_id": rec["record_id"],
        "revision": rec["revision"],
        "person": rec.get("person"),
        "project": rec.get("project"),
        "audience_key": rec.get("audience_key"),
        "created_date": created_str,
    })
    resp = json.loads(_read_and_dec_lean_str(
        lib, lib.prospecta_lean_source_ref_metadata(_mk_lean_str(lib, payload))))
    if not resp.get("ok"):
        raise RuntimeError(resp.get("error") or "ref_metadata failed")
    return resp["metadata"]
