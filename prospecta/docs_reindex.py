"""Configurable memory_items re-indexing for versioned context documents.

Supports three modes:
  - "sync": chunk + embed + replace `memory_items` inline in the caller's transaction.
  - "async": schedule chunk + embed + replace `memory_items` on a bounded background
    executor after the document write commits, coalescing superseded revisions.
  - "none": skip `memory_items` re-indexing (versioned store write only).

Reuses the chunking + embedding pipeline (`chunk_paragraphs`, `_body_and_offset`,
`delete_memory_items_for_document`, `upsert_memory_items`) with zero LLM calls.
"""
from __future__ import annotations

import ctypes
import json
import logging
import os
import threading
from concurrent.futures import Future, ThreadPoolExecutor, wait as wait_futures
from dataclasses import dataclass
from typing import TYPE_CHECKING, Any, Literal

from prospecta._chunker import chunk_paragraphs
from prospecta._core_ffi import load_core_library
from prospecta._retain import CHUNK_MAX_CHARS, CHUNK_OVERLAP_CHARS, _body_and_offset
from prospecta._types import EmbedCallable
from prospecta.db.queries import delete_memory_items_for_document, upsert_memory_items

if TYPE_CHECKING:
    from prospecta.memory import Memory

logger = logging.getLogger(__name__)

ReindexMode = Literal["sync", "async", "none"]
VALID_REINDEX_MODES: tuple[ReindexMode, ...] = ("sync", "async", "none")
DEFAULT_REINDEX_MODE: ReindexMode = "sync"
ENV_REINDEX_MODE = "PROSPECTA_DOCS_REINDEX_MODE"

_INITIALIZED_LIBS: set[int] = set()
_LEAN_STR_SIZE_OFFSET = ctypes.sizeof(ctypes.c_size_t)
_LEAN_STR_DATA_OFFSET = ctypes.sizeof(ctypes.c_size_t) * 4


def _filters_ignore_lib() -> ctypes.CDLL:
    lib = load_core_library(auto_build=True, verify_abi=True)
    key = id(lib)
    if key not in _INITIALIZED_LIBS:
        lib.lean_mk_string_from_bytes.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        lib.lean_mk_string_from_bytes.restype = ctypes.c_void_p

        lib.lean_dec_ref_cold.argtypes = [ctypes.c_void_p]
        lib.lean_dec_ref_cold.restype = None

        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore.argtypes = [ctypes.c_uint8]
        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore.restype = ctypes.c_void_p

        res = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore(1)
        if not res:
            raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore returned NULL")
        tag = ctypes.c_uint8.from_address(res + 7).value
        lib.lean_dec_ref_cold(res)
        if tag != 0:
            raise RuntimeError(f"initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore failed (tag={tag})")

        lib.prospecta_lean_resolve_reindex_mode.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_resolve_reindex_mode.restype = ctypes.c_void_p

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
        raise RuntimeError("Lean FiltersIgnore FFI returned NULL string object")
    try:
        size = ctypes.c_size_t.from_address(obj + _LEAN_STR_SIZE_OFFSET).value
        raw = ctypes.string_at(obj + _LEAN_STR_DATA_OFFSET, size - 1)
        return raw.decode("utf-8")
    finally:
        lib.lean_dec_ref_cold(obj)


def resolve_reindex_mode(mode: str | None = None) -> ReindexMode:
    """Resolve and validate a docs re-index mode (`sync` | `async` | `none`).

    When `mode` is `None`, reads `PROSPECTA_DOCS_REINDEX_MODE` (default `"sync"`).
    Raises `ValueError` for unknown modes.

    Implemented in Lean 4.35 (`ProspectaSpec.FFI.FiltersIgnore.leanResolveReindexMode`)
    and invoked via `libprospecta_core` FFI.
    """
    if mode is not None and not isinstance(mode, str):
        raise ValueError(
            f"Invalid reindex mode {mode!r}; expected one of {VALID_REINDEX_MODES}"
        )
    env_mode = os.environ.get(ENV_REINDEX_MODE) if mode is None else None
    lib = _filters_ignore_lib()
    payload = json.dumps({"mode": mode, "env_mode": env_mode})
    out_obj = lib.prospecta_lean_resolve_reindex_mode(_mk_lean_str(lib, payload))
    resp = json.loads(_read_and_dec_lean_str(lib, out_obj))
    if not resp.get("ok"):
        raise ValueError(
            resp.get("error") or f"Invalid reindex mode {mode!r}; expected one of {VALID_REINDEX_MODES}"
        )
    return resp["mode"]  # type: ignore[return-value]


@dataclass(frozen=True)
class ReindexResult:
    """Outcome of a single document chunk re-index operation."""

    bank_id: str
    source: str
    document_id: str
    rev: int
    status: str  # "indexed" | "skipped" | "failed"
    items_count: int = 0
    error: str | None = None


def build_chunk_items(
    *,
    content: str,
    embed: EmbedCallable,
    tags: list[str] | None = None,
    metadata: dict[str, Any] | None = None,
    update_mode: str = "append",
) -> list[dict[str, Any]]:
    """Chunk `content` and embed each chunk into `memory_items` row dicts."""
    if not isinstance(content, str):
        raise TypeError(f"content must be str, got {type(content).__name__}")
    body, body_off = _body_and_offset(content)
    chunks = chunk_paragraphs(body, CHUNK_MAX_CHARS, CHUNK_OVERLAP_CHARS)
    vectors = embed([c.content for c in chunks]) if chunks else []
    if len(vectors) != len(chunks):
        raise RuntimeError(
            f"embed() returned {len(vectors)} vectors for {len(chunks)} chunks"
        )
    extra_metadata = dict(metadata or {})
    tags_list = list(tags or [])
    return [
        {
            "content": c.content,
            "original_chunk": c.content,
            "embedding": list(vec),
            "metadata": {**extra_metadata},
            "tags": tags_list,
            "update_mode": update_mode,
            "llm_generated": False,
            "kind": "chunk",
            "ordinal": c.ordinal,
            "char_start": c.char_start + body_off,
            "char_end": c.char_end + body_off,
        }
        for c, vec in zip(chunks, vectors)
    ]


def reindex_document_chunks_on_conn(
    conn,
    *,
    embed: EmbedCallable,
    bank_id: str,
    document_id: str,
    content: str,
    tags: list[str] | None = None,
    metadata: dict[str, Any] | None = None,
    update_mode: str = "append",
) -> int:
    """Replace `memory_items` for `document_id` on an open connection (caller commits)."""
    items = build_chunk_items(
        content=content,
        embed=embed,
        tags=tags,
        metadata=metadata,
        update_mode=update_mode,
    )
    delete_memory_items_for_document(conn, document_id=document_id)
    upsert_memory_items(
        conn,
        bank_id=bank_id,
        document_id=document_id,
        items=items,
    )
    return len(items)


def reindex_document_chunks(
    memory: "Memory",
    *,
    bank_id: str,
    document_id: str,
    content: str,
    tags: list[str] | None = None,
    metadata: dict[str, Any] | None = None,
    update_mode: str = "append",
) -> int:
    """Re-index `memory_items` for `document_id` using `memory._pool` and `memory._embed`."""
    if memory._embed is None:
        raise RuntimeError(
            "re-indexing requires an `embed` callable; construct Memory(embed=...)"
        )
    with memory._pool.connection() as conn:
        try:
            count = reindex_document_chunks_on_conn(
                conn,
                embed=memory._embed,
                bank_id=bank_id,
                document_id=document_id,
                content=content,
                tags=tags,
                metadata=metadata,
                update_mode=update_mode,
            )
            conn.commit()
            return count
        except Exception:
            conn.rollback()
            raise


class DocsReindexer:
    """Bounded background re-indexer for `async` mode with per-document coalescing."""

    def __init__(self, memory: "Memory", *, max_workers: int = 2) -> None:
        if max_workers < 1:
            raise ValueError(f"max_workers must be >= 1, got {max_workers}")
        self._memory = memory
        self._max_workers = int(max_workers)
        self._lock = threading.Lock()
        self._executor: ThreadPoolExecutor | None = None
        self._pending: set[Future[ReindexResult]] = set()
        self._latest_rev: dict[tuple[str, str], int] = {}
        self._doc_locks: dict[tuple[str, str], threading.Lock] = {}
        self._closed = False
        self._stats: dict[str, int] = {
            "submitted": 0,
            "completed": 0,
            "skipped": 0,
            "failed": 0,
        }

    @property
    def pending_count(self) -> int:
        with self._lock:
            return len(self._pending)

    def stats(self) -> dict[str, int]:
        with self._lock:
            return {**self._stats, "pending": len(self._pending)}

    def submit(
        self,
        *,
        bank_id: str,
        source: str,
        document_id: str,
        rev: int,
        content: str,
        tags: list[str] | None = None,
        metadata: dict[str, Any] | None = None,
        update_mode: str = "append",
    ) -> Future[ReindexResult]:
        """Schedule background re-indexing for `(bank_id, source)` at `rev`."""
        with self._lock:
            if self._closed:
                raise RuntimeError("DocsReindexer is shut down")
            if self._executor is None:
                self._executor = ThreadPoolExecutor(
                    max_workers=self._max_workers,
                    thread_name_prefix="prospecta-docs-reindex",
                )
            key = (bank_id, source)
            prev_rev = self._latest_rev.get(key, 0)
            if rev > prev_rev:
                self._latest_rev[key] = rev
            self._stats["submitted"] += 1
            fut = self._executor.submit(
                self._run_one,
                bank_id=bank_id,
                source=source,
                document_id=document_id,
                rev=rev,
                content=content,
                tags=list(tags or []),
                metadata=dict(metadata or {}),
                update_mode=update_mode,
            )
            self._pending.add(fut)
            fut.add_done_callback(self._on_done)
            return fut

    def _on_done(self, fut: Future[ReindexResult]) -> None:
        with self._lock:
            self._pending.discard(fut)

    def _run_one(
        self,
        *,
        bank_id: str,
        source: str,
        document_id: str,
        rev: int,
        content: str,
        tags: list[str],
        metadata: dict[str, Any],
        update_mode: str,
    ) -> ReindexResult:
        key = (bank_id, source)
        with self._lock:
            doc_lock = self._doc_locks.setdefault(key, threading.Lock())
        with doc_lock:
            with self._lock:
                latest = self._latest_rev.get(key, rev)
                if rev < latest:
                    self._stats["skipped"] += 1
                    return ReindexResult(
                        bank_id=bank_id,
                        source=source,
                        document_id=document_id,
                        rev=rev,
                        status="skipped",
                    )
            try:
                count = reindex_document_chunks(
                    self._memory,
                    bank_id=bank_id,
                    document_id=document_id,
                    content=content,
                    tags=tags,
                    metadata=metadata,
                    update_mode=update_mode,
                )
                with self._lock:
                    self._stats["completed"] += 1
                return ReindexResult(
                    bank_id=bank_id,
                    source=source,
                    document_id=document_id,
                    rev=rev,
                    status="indexed",
                    items_count=count,
                )
            except Exception as exc:
                logger.exception(
                    "async docs reindex failed for bank_id=%r source=%r rev=%s",
                    bank_id,
                    source,
                    rev,
                )
                with self._lock:
                    self._stats["failed"] += 1
                return ReindexResult(
                    bank_id=bank_id,
                    source=source,
                    document_id=document_id,
                    rev=rev,
                    status="failed",
                    error=f"{type(exc).__name__}: {exc}",
                )

    def flush(self, *, timeout: float | None = None) -> list[ReindexResult]:
        """Wait for currently pending re-index futures and return their results."""
        with self._lock:
            futures = list(self._pending)
        if not futures:
            return []
        done, not_done = wait_futures(futures, timeout=timeout)
        if not_done:
            raise TimeoutError(
                f"{len(not_done)} docs reindex task(s) did not finish within {timeout}s"
            )
        return [f.result() for f in done]

    def shutdown(self, *, wait: bool = True) -> None:
        """Shut down the background executor (idempotent)."""
        with self._lock:
            self._closed = True
            executor = self._executor
            self._executor = None
        if executor is not None:
            executor.shutdown(wait=wait)
