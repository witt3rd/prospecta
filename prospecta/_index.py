"""Internal index module — directory walk, parse, chunk, embed, write, and search.

A file is written as kind='chunk' items (content == original_chunk == the chunk text), with no model
call. search() is Mode 2A: Stage 1 (the bank's hybrid_chunk channel) then Stage 2.

Public Memory methods (index_directory, index_single_file, search, remove_documents) delegate here.
"""
from __future__ import annotations

import dataclasses
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, Iterator, Protocol

from prospecta._engine import invoke
from prospecta.cited import document_citations, match_kind
from prospecta._scorecut import check_depth, resolve_depth
from prospecta.stages import StageDeps, read_recall_config, run_stages
from prospecta.channels import QueryPlan, RecallState, read_channel_config, run_channels
from prospecta._ignore import should_ignore, clear_ignore_cache
from prospecta._types import IndexStats, RecalledMemory
if TYPE_CHECKING:
    from prospecta.memory import Memory



# ---------------------------------------------------------------------------
# ParserPlugin Protocol (a caller-supplied parser for a source format; see prospecta/_parser.py)
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class ParsedDocument:
    original_text: str
    metadata: dict | None = None
    tags: list[str] | None = None


class ParserPlugin(Protocol):
    file_patterns: list[str]

    def parse(self, path: Path) -> Iterator[ParsedDocument]: ...


# ---------------------------------------------------------------------------
# Dispatch
# ---------------------------------------------------------------------------

def _file_matches(path: Path, patterns: list[str]) -> bool:
    import fnmatch
    name = path.name
    return any(fnmatch.fnmatch(name, p) for p in patterns)


def _select_parser(path: Path, parsers: list[ParserPlugin]) -> ParserPlugin | None:
    for p in parsers:
        if _file_matches(path, getattr(p, "file_patterns", [])):
            return p
    return None


def _crawl(root: Path) -> Iterator[Path]:
    if root.is_file():
        yield root
        return
    for p in sorted(root.rglob("*")):
        if not p.is_symlink() and p.is_file() and not should_ignore(p, root):
            yield p


# ---------------------------------------------------------------------------
# index_directory
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class SingleFileIndexResult:
    """Outcome of indexing a single file. P7 single write path.

    status:
      - "new":       a brand-new document was inserted.
      - "replaced":  a prior document for the same source was replaced
                     (or its source bookkeeping updated for same-hash).
      - "unchanged": the same file (same hash) was already indexed; no-op.
      - "skipped":   no parser matched, parser produced no docs, etc.
      - "error":     a recoverable error fired (e.g. parser exception).
    """

    status: str  # one of: new | replaced | unchanged | skipped | error
    document_ids: tuple[str, ...] = ()
    items_added: int = 0
    error: str | None = None


def index_single_file(
    memory: "Memory",
    path: str | Path,
    *,
    source_prefix: str | None = None,
    root: Path | None = None,
    parsers: list[ParserPlugin] | None = None,
    chunk_size: int = 1000,
    chunk_overlap: int = 200,
) -> SingleFileIndexResult:
    """Index ONE file. Same write semantics as index_directory's per-file body.

    P7: this is the single write path for filesystem-derived indexing. Both
    index_directory (loop) and the sweeper (drift detection) call this.

    `root` supplies ignore patterns and the relative source string when
    `source_prefix` is supplied. When `root` is None, `source_prefix` falls
    back to file basename.
    """
    if memory._embed is None:
        raise RuntimeError(
            "Memory.index_single_file requires an `embed` callable; "
            "construct Memory(embed=...)"
        )
    file_path = Path(path)
    try:
        if file_path.is_symlink():
            return SingleFileIndexResult(status='skipped')
        parser = _select_parser(file_path, list(parsers or []))
        if root is not None and root.is_dir():
            if should_ignore(file_path, root):
                return SingleFileIndexResult(status='skipped')
            relative = str(file_path.relative_to(root)) if file_path.is_relative_to(root) else str(file_path)
        else:
            relative = file_path.name
        request = dict(path=str(file_path), relative=relative, source_prefix=source_prefix,
                       chunk_size=chunk_size, chunk_overlap=chunk_overlap)
        selected = invoke(memory, 'files.select', dict(request, plugin=parser is not None), ())
        if not selected['selected']:
            return SingleFileIndexResult(status='skipped')
        raw = file_path.read_bytes()
        if parser is None:
            request['content'] = raw.decode('utf-8')
        else:
            request['documents'] = [dataclasses.asdict(doc) for doc in parser.parse(file_path)]
            # A plugin receives a path rather than the snapshot. Never bind its
            # output to a different file version observed during parsing.
            if raw != file_path.read_bytes():
                raise RuntimeError('file changed during parsing')
            request['bytes_hex'] = raw.hex()
    except UnicodeDecodeError:
        return SingleFileIndexResult(status='skipped')
    except Exception as exc:
        return SingleFileIndexResult(status='error', error=repr(exc))
    try:
        result = invoke(memory, 'files.index', request, ())
    except Exception as exc:
        return SingleFileIndexResult(status='error', error=str(exc))
    return SingleFileIndexResult(result['status'], tuple(result['document_ids']), result['items_added'])


def index_directory(
    memory: "Memory",
    path: str | Path,
    *,
    source_prefix: str | None = None,
    parsers: list[ParserPlugin] | None = None,
    chunk_size: int = 1000,
    chunk_overlap: int = 200,
) -> IndexStats:
    """Walk a directory; delegate per-file write to index_single_file (P7)."""
    if memory._embed is None:
        raise RuntimeError(
            "Memory.index_directory requires an `embed` callable; "
            "construct Memory(embed=...)"
        )
    root = Path(path)

    clear_ignore_cache()
    outcomes = []
    for file_path in _crawl(root):
        result = index_single_file(
            memory,
            file_path,
            source_prefix=source_prefix,
            root=root,
            parsers=parsers,
            chunk_size=chunk_size,
            chunk_overlap=chunk_overlap,
        )
        outcomes.append({'status': result.status, 'items_added': result.items_added})
    return IndexStats(**invoke(memory, 'files.summary', {'files': outcomes}, ()))


def remove_documents(memory: "Memory", sources: list[str]) -> int:
    return invoke(memory, 'notes.remove', {'sources': sources}, ())['removed']


# ---------------------------------------------------------------------------
# search
# ---------------------------------------------------------------------------

def search(memory: "Memory", text: str, **kwargs) -> list[RecalledMemory]:
    """Hits for `text`, each carrying its citation fields (created_on, kind); see _search."""
    results = _search(memory, text, **kwargs)
    if not results:
        return results
    with memory._pool.connection() as conn:
        cited = document_citations(conn, sorted({r.document_id for r in results}))
        conn.rollback()
    return [dataclasses.replace(
        r, created_on=cited.get(r.document_id, (None, None))[0],
        kind=cited.get(r.document_id, (None, None))[1],
        relevance_score=r.score if r.relevance_score is None else r.relevance_score)
        for r in results]


def _search(
    memory: "Memory",
    text: str,
    *,
    limit: int = 10,
    metadata_filter: dict | None = None,
    rrf_k: int = 60,
    _trace: list | None = None,
    depth: str | None = None,
    date_from=None,
    date_to=None,
    excluded_sources: list[str] | None = None,
    include_superseded: bool = False,
    reranker_model: str | None = None,
    decision_model: str | None = None,
) -> list[RecalledMemory]:
    """Stage 1 (the bank's hybrid_chunk channel: an unset or empty channel_config is its defaults)
    then Stage 2. `date_from` / `date_to` (the note's date, inclusive), `excluded_sources` (the
    anti-echo list of documents.source values), and `include_superseded` (bool, default False:
    exclude notes superseded by another note unless opted in) are Stage 1 filters.
    `reranker_model` / `decision_model` override, for this call, the Memory's, the bank's
    recall_config and the environment's choice of the stage 2 / Jev model."""
    check_depth(depth)
    if memory._embed is None:
        raise RuntimeError(
            "Memory.search requires an `embed` callable; construct Memory(embed=...)"
        )
    bank_id = memory._default_bank_id
    with memory._pool.connection() as conn:
        channel_config = read_channel_config(conn, bank_id)
        conn.rollback()
    return _search_channels(
        memory, text, bank_id, channel_config, limit=limit,
        metadata_filter=metadata_filter, rrf_k=rrf_k, trace=_trace,
        depth=depth,
        stage1_filters={"date_from": date_from, "date_to": date_to,
                        "excluded_sources": excluded_sources,
                        "include_superseded": bool(include_superseded)},
        reranker_model=reranker_model, decision_model=decision_model,
    )


def _search_channels(
    memory: "Memory", text: str, bank_id: str, config: list[dict],
    *, limit: int, metadata_filter: dict | None, rrf_k: int, trace: list | None,
    recall_cfg: dict | None = None, depth: str | None = None,
    stage1_filters: dict | None = None, reranker_model: str | None = None,
    decision_model: str | None = None,
) -> list[RecalledMemory]:
    """Recall through the bank's channel (banks.channel_config, resolved by read_channel_config).
    `recall_cfg` overrides the bank's stage config ({} = no stages); None reads it."""
    plan = QueryPlan(text=text)
    with memory._pool.connection() as conn:
        state = RecallState(
            conn=conn, bank_id=bank_id, embed=memory._embed,
            metadata_filter=metadata_filter, **(stage1_filters or {}),
        )
        if recall_cfg is None:
            recall_cfg = read_recall_config(conn, bank_id)
        fused, tr = run_channels(state, plan, config, k=rrf_k)
        if recall_cfg:
            fused, st = run_stages(
                state, text, fused, recall_cfg,
                StageDeps(jev=memory._jev,
                          rerank_transport=memory._rerank_transport,
                          reranker_model=reranker_model or memory._reranker_model,
                          decision_model=decision_model or memory._decision_model),
                depth=depth,
            )
            tr.update(rerank=st["rerank"], calls=st["calls"],
                      fallback_reason=st.get("fallback_reason"),
                      accounting={k: st[k] for k in
                                  ("n_llm_calls", "tokens_in", "tokens_out", "cost_usd")})
        tr["depth"] = resolve_depth(depth, recall_cfg)
    if trace is not None:
        trace.append(tr)
    return recalled_from_fused(
        fused[:limit], bank_id, state.channel_lists, [c["name"] for c in tr["channels"]], recall_cfg)


def recalled_from_fused(fused, bank_id: str, channel_lists: dict, channel_names: list[str],
                        recall_cfg: dict | None) -> list[RecalledMemory]:
    """The fused documents as RecalledMemory, in order. `channel_lists` is what the channel
    returned (the hybrid_chunk chunk carries the snippet that belongs with its own text);
    `channel_names` are the channels that ran; `recall_cfg` says whether stages ran (scores
    gain rerank) and whether the cross-encoder graded (relevance_score)."""
    hybrid = {c.document_id: c for c in channel_lists.get("hybrid_chunk", [])}
    rerank_cfg = (recall_cfg or {}).get("rerank") or {}
    cross_encoder = rerank_cfg.get("enabled") and rerank_cfg.get("stage") == "cross_encoder"
    out = []
    for f in fused:
        h = hybrid.get(f.document_id)   # the Stage 1 chunk: its snippet belongs with its own text
        b = h or f.best
        d = h.detail if h else {}
        scores = {n: 0.0 for n in channel_names}
        if recall_cfg:
            scores.update(rerank=0.0)
        scores.update({n: float(v) for n, v in f.scores.items()})
        scores["rrf"] = float(f.score)
        out.append(RecalledMemory(
            content=b.detail.get("content") or b.evidence or "",
            original_chunk=b.evidence or "",
            source=f.source,
            score=float(f.score),
            scores=scores,
            metadata=b.detail.get("metadata") or {},
            bank_id=bank_id,
            document_id=f.document_id,
            match_kind=match_kind(
                exact=d.get("exact_rank") is not None,
                lexical=d.get("stem_rank") is not None,
                semantic=d.get("sem_rank") is not None,
                date=d.get("date_rank") is not None),
            relevance_score=float(f.scores["rerank"]) if cross_encoder and "rerank" in f.scores
            else float(f.score),
            exact_snippet=d.get("exact_snippet"),
            item_id=b.item_id,
        ))
    return out
