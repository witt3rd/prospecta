"""Small HTTP service around Memory + SourceIndexer (stdlib only).

    python -m prospecta.service            # reads the environment, see below

Endpoints (JSON):
    GET  /healthz
    Every JSON body may carry "bank" (and a GET its ?bank=): the bank the call is about. Absent
    means the process's default bank (PROSPECTA_BANK), so a host that never sends it sees no
    change. An unknown bank is 404 (a /retain with "create": true creates it); a bank whose
    embedding dimension differs from the service's embedder is 409. One connection pool serves
    every bank.
    POST /retain    {"content", "source", "bank"?, "metadata"?: {"created_on", "project", "person",
                     "kind"}, "tags"?: [...], "create"?: true}
                                          -> {"document_id", "status": "created" | "replaced" |
                                             "unchanged"}. `source` is the idempotency key: the
                                             same source with new content replaces the old note
                                             ("replaced"), the same content again changes nothing
                                             ("unchanged"), the same content under another source
                                             is 409. Nothing is truncated; /retain has no body cap.
    POST /lookup    {"questions": [...], "limit": 10, "bank"?, "kind"?, "project"?, "person"?,
                     "audience_key"?,
                     "allowed_audience_keys"?, "allowed_projects"?, "explain"?: true,
                     "date_from"?, "date_to"?, "excluded_sources"?, "include_superseded"?: false,
                     "reranker_model"?, "decision_model"?}
                                          -> ranked results per question, each with its citation
                                             fields (created_on, match_kind, exact_snippet,
                                             relevance_score); a standalone note (from /retain)
                                             comes back as kind "chunk" with source, document_id
                                             and content; with explain, also
                                             channels_run / channels_failed per question and
                                             channels (rank, score, weight) per hit
                    {"task": {"title", "ask", "done"?, "project"?}, "limit": 10, ...}
                                          -> the task brief's recall: {"task": {"queries": [...],
                                             "context": "<cited block>", "results": [...]}}
    POST /index     {"kind", "record_id"}  or  {"kind", "reindex": true, "concurrency"?}
    POST /remove    {"kind", "record_id"}
    POST /reconcile {"references": [{"kind","record_id"} | {"kind","project","title"}], "concurrency"?}
    GET  /coverage?kind=&project=&bank=
    GET  /banks/profile?bank=             -> {"bank_id", "profile", "profile_config",
                                             "effective_profile_config"}
    POST /banks/profile {"bank" | "bank_id"?, "profile"?, "profile_config"?}
    POST /feedback  {"document_id", "signal", "bank"?, "context"?}
                                          -> {"status": "ok", "accounting": {...}}
    GET  /accounting?bank=&limit=         -> {"status": "ok", "accounting": {...}}
    POST /lung-memory/1                   the adapter for lung's `lung-memory/1` wire (the Lean spec
                                          lung/spec/LungSpec/MemoryWire.lean, PART B): the request is
                                          {"op": "recall", "task", "banks": [...]},
                                          {"op": "search", "query", "banks": [...]},
                                          {"op": "retain", "bank", "text", "source"} or
                                          {"op": "delete_bank", "bank"} (only lung-scratch-*); the
                                          replies are exactly what lung's decoder reads, HTTP 200
                                          for every well-formed request (a failure is status
                                          "unavailable" with a reason; a bank that does not exist is
                                          reason "scope" with a detail), 400 for one that parses as
                                          none of the four. See docs/source-contract.md.

Environment: DATABASE_URL, PROSPECTA_SCHEMA (shared-database mode),
PROSPECTA_SOURCE_SCHEMA / PROSPECTA_SOURCE_VIEWS (the source contract),
PROSPECTA_INDEX_CONCURRENCY (worker threads for reconcile/reindex, default 8, max 32),
PROSPECTA_DB_POOL_MAX (the one shared connection pool, default 10),
PROSPECTA_DB_POOL_IDLE_SECONDS (close an idle connection after this, default 60),
PROSPECTA_REQUEST_TIMEOUT (seconds a request waits for a connection, default 30),
PROSPECTA_ZDR_ATTESTED (exactly "1": the operator asserts the deployment's OpenRouter key is
zero-data-retention; /lung-memory/1 then says "attested", else "unattested"; Prospecta does not
enforce it),
PROSPECTA_BANK (default "prospecta"), PROSPECTA_SERVICE_HOST (127.0.0.1),
PROSPECTA_SERVICE_PORT (8080), PROSPECTA_SERVICE_TOKEN (bearer token; required
to bind a non-loopback address), plus the usual embedder/LLM settings.
"""
from __future__ import annotations

import copy
import datetime
import hashlib
import hmac
import json
import logging
import os
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

import psycopg

from prospecta._index import _delete_prior_docs_at_source_diff_hash
from prospecta._types import DocumentSourceConflictError
from prospecta.bank_defaults import DEFAULT_BANK_PROFILE, effective_profile_config, validate_bank_profile
from prospecta.memory import BankConfigConflict
from prospecta.db.pool import PoolTimeout
import uuid

from prospecta.db.queries import (KIND_INDEX_KINDS, LEXICAL_INDEX_COLUMNS, LIST_BANKS,
                                  RECALL_FEEDBACK_SIGNALS, SELECT_BANK, hnsw_kind_index_name,
                                  lexical_kind_index_name, recall_accounting_summary,
                                  record_recall_feedback, validate_bank_id)
from prospecta.docs_store import (
    DocumentNotFoundError,
    RevisionConflictError,
    RevisionIntegrityError,
    doc_get as store_doc_get,
    doc_history as store_doc_history,
    doc_list as store_doc_list,
    doc_put as store_doc_put,
)
from prospecta.dream import (DEFAULT_COSINE_THRESHOLD, DEFAULT_JACCARD_THRESHOLD,
                             DEFAULT_PROMOTE_USED_MIN, DEFAULT_SCAN_LIMIT)
from prospecta.source import MAX_INDEX_CONCURRENCY, SourceConfig, SourceContractError, SourceIndexer

logger = logging.getLogger("prospecta.service")
MAX_BODY = 1 << 20          # every route but /retain: a note is never refused for its size
RETAIN_METADATA_KEYS = ("created_on", "project", "person", "kind")
MAX_LIMIT = 100
LUNG_PATH = "/lung-memory/1"
LUNG_SCRATCH_PREFIX = "lung-scratch-"      # the only banks delete_bank may remove
LUNG_SEARCH_LIMIT = 10      # the same default as /lookup's `limit`


class ApiError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status, self.message = status, message


def _explain_query(trace: dict, ranked: list[dict]) -> dict:
    """Additive explain fields for one question: channels_run, channels_failed
    (failed or skipped, each with a reason) and, on every ranked hit, `channels`
    (name, rank, raw score, weight applied). Mutates `ranked` to add `channels`."""
    weights = {c["name"]: c["weight"] for c in trace["channels"]}
    by_doc: dict[str, dict[str, tuple[int, float]]] = {}
    for c in trace["candidates"]:
        cur = by_doc.setdefault(c["document_id"], {})
        if c["channel"] not in cur or c["rank"] < cur[c["channel"]][0]:
            cur[c["channel"]] = (c["rank"], c["score"])
    for r in ranked:
        found = by_doc.get(r["_doc"], {})
        r["channels"] = [{"channel": n, "rank": found[n][0], "score": float(found[n][1]),
                          "weight": weights[n]}
                         for n in (c["name"] for c in trace["channels"]) if n in found]
    failed = [{"channel": c["name"], "reason": f"failed: {c['error']}"}
              for c in trace["channels"] if c["error"]]
    failed += [{"channel": s["name"], "reason": f"skipped: {s['reason']}"}
               for s in trace.get("skipped", [])]
    return {"channels_run": [c["name"] for c in trace["channels"] if not c["error"]],
            "channels_failed": failed}


class _LungUnavailable(Exception):
    """A lung-memory/1 call that cannot be answered; `reason` is one word of the wire's table."""

    def __init__(self, reason: str, detail: str | None = None):
        super().__init__(reason)
        self.reason = reason
        self.detail = detail


def zdr_attested_from_env() -> bool:
    """Whether the operator declares the deployment zero-data-retention: PROSPECTA_ZDR_ATTESTED=1, only."""
    return os.environ.get("PROSPECTA_ZDR_ATTESTED") == "1"


class Service:
    """The service logic, separate from HTTP so it can be tested directly."""

    def __init__(self, memory, indexer: SourceIndexer | None, *, zdr_attested: bool = False):
        self.memory = memory        # the default bank's Memory; its pool serves every bank
        self.indexer = indexer
        self.zdr_attested = zdr_attested    # the operator's claim, said back on /lung-memory/1
        self._dim: int | None = None

    def _embedding_dim(self) -> int:
        if self._dim is None:
            self._dim = _embedding_dim(self.memory)
        return self._dim

    def _bank(self, body: dict, *, create: bool = False, embeds: bool = True):
        """The Memory for this call's bank: the default's when `bank` is absent (or names it),
        else a view of it on that bank, sharing the one connection pool and the embedder.
        An unknown bank is 404 unless `create`; one built for another embedding dimension is 409."""
        name = body.get("bank")
        if name is None or name == self.memory.default_bank_id:
            return self.memory
        if not isinstance(name, str) or not name:
            raise ApiError(400, "bank must be a non-empty string")
        try:
            validate_bank_id(name)
        except ValueError as e:
            raise ApiError(400, str(e)) from None
        mem = copy.copy(self.memory)
        mem._default_bank_id = name
        mem._shadow_bank_id = None      # shadow reads belong to the default bank's migration
        mem._shadow_embed = None
        with mem._pool.connection() as conn:
            with conn.cursor() as cur:
                cur.execute(SELECT_BANK, {"bank_id": name})
                row = cur.fetchone()
            conn.rollback()
        if row is None:
            if not create:
                raise ApiError(404, f"no such bank: {name}")
            if mem._embed is None:
                raise ApiError(503, "no embedder available to create a bank")
            try:
                mem.create_bank(name, embedding_dim=self._embedding_dim())
            except BankConfigConflict as e:
                raise ApiError(409, str(e)) from None
        elif embeds and mem._embed is not None and row[1] != self._embedding_dim():
            raise ApiError(409, f"bank {name} has embedding_dim {row[1]}; the service's embedder "
                                f"makes {self._embedding_dim()}")
        return mem

    def _indexer_for(self, mem) -> SourceIndexer:
        ix = self._need_indexer()
        if mem is self.memory:
            return ix
        return SourceIndexer(mem, ix.config, ix.concurrency)

    def _need_indexer(self) -> SourceIndexer:
        if self.indexer is None:
            raise ApiError(409, "no source configured (set PROSPECTA_SOURCE_SCHEMA)")
        return self.indexer

    @staticmethod
    def _recall_options(body: dict) -> dict:
        """The per-call Stage 1 filters and model overrides a lookup may carry."""
        opts: dict = {}
        for key in ("date_from", "date_to"):
            v = body.get(key)
            if v is None:
                continue
            try:
                opts[key] = datetime.date.fromisoformat(v)
            except (TypeError, ValueError):
                raise ApiError(400, f"{key} must be a YYYY-MM-DD date") from None
        ex = body.get("excluded_sources")
        if ex is not None:
            if not isinstance(ex, list) or not all(isinstance(x, str) for x in ex):
                raise ApiError(400, "excluded_sources must be a list of strings")
            opts["excluded_sources"] = ex
        if "include_superseded" in body:
            inc = body["include_superseded"]
            if not isinstance(inc, bool):
                raise ApiError(400, "include_superseded must be true or false")
            opts["include_superseded"] = inc
        for key in ("reranker_model", "decision_model"):
            v = body.get(key)
            if v is not None:
                if not isinstance(v, str) or not v:
                    raise ApiError(400, f"{key} must be a non-empty string")
                opts[key] = v
        return opts

    def _lookup_task(self, body: dict, memory) -> dict:
        task = body["task"]
        if not isinstance(task, dict) or not all(
                isinstance(task.get(k), str) and task[k].strip() for k in ("title", "ask")):
            raise ApiError(400, "task needs a title and an ask (non-empty strings)")
        for k in ("done", "project"):
            if task.get(k) is not None and not isinstance(task[k], str):
                raise ApiError(400, f"task.{k} must be a string")
        if "limit" in body:
            raise ApiError(400, "limit does not apply to a task: its block is sized by relevance "
                                "(max_tokens is the safety valve)")
        max_tokens = body.get("max_tokens", 0)
        if not isinstance(max_tokens, int) or isinstance(max_tokens, bool) or max_tokens < 0:
            raise ApiError(400, "max_tokens must be an integer >= 0 (0: no valve)")
        try:
            got = memory.recall_for_task(
                title=task["title"], ask=task["ask"], done=task.get("done"),
                project=task.get("project"), max_tokens=max_tokens, **self._recall_options(body))
        except PermissionError as e:
            raise ApiError(403, str(e)) from None
        except ValueError as e:
            raise ApiError(400, str(e)) from None
        return {"task": {"queries": got.queries, "context": got.block,
                         "searches": [{"query": s.query, "terms": list(s.terms),
                                       "date_from": s.date_from, "date_to": s.date_to}
                                      for s in got.searches],
                         "results": [_cited_hit(h) for h in got.items],
                         "fallbacks": got.fallbacks, "error": got.error}}

    @staticmethod
    def _recall_allowed_error_message(
        bank_id: str,
        profile: str,
        effective: dict,
        *,
        action: str = "queried",
    ) -> str | None:
        """Return a refusal reason when effective_profile_config['recall_allowed'] is false, else None."""
        if effective.get("recall_allowed", True):
            return None
        if profile == "staging":
            return f"staging bank cannot be {action} for recall: {bank_id}"
        return f"{profile} bank cannot be {action} for recall (recall_allowed=false): {bank_id}"

    def _enforce_lookup_recall_allowed(self, memory) -> None:
        """Refuse POST /lookup when the target bank's effective profile config sets recall_allowed=false."""
        bank_id = getattr(memory, "_default_bank_id", None) or getattr(memory, "default_bank_id", None)
        if not bank_id:
            return
        try:
            info = self._read_bank_profile_info(bank_id, memory=memory)
        except ApiError as e:
            if e.status == 404:
                return
            raise
        profile = info.get("profile") or DEFAULT_BANK_PROFILE
        effective = info.get("effective_profile_config")
        if not isinstance(effective, dict):
            cfg = info.get("profile_config") if isinstance(info.get("profile_config"), dict) else {}
            effective = effective_profile_config(profile, cfg)
        reason = self._recall_allowed_error_message(bank_id, profile, effective, action="queried")
        if reason is not None:
            raise ApiError(403, reason)

    def lookup(self, body: dict) -> dict:
        memory = self._bank(body)
        self._enforce_lookup_recall_allowed(memory)
        if body.get("task") is not None:
            return self._lookup_task(body, memory)
        qs = body.get("questions")
        if not isinstance(qs, list) or not qs or not all(isinstance(q, str) and q.strip() for q in qs):
            raise ApiError(400, "questions must be a non-empty list of strings")
        if len(qs) > 50:
            raise ApiError(400, "at most 50 questions per call")
        limit = body.get("limit", 10)
        if not isinstance(limit, int) or isinstance(limit, bool) or not 1 <= limit <= MAX_LIMIT:
            raise ApiError(400, f"limit must be an integer 1..{MAX_LIMIT}")
        flt = {k: body[k] for k in ("kind", "project", "person", "audience_key")
               if body.get(k) is not None}
        if not all(isinstance(v, str) for v in flt.values()):
            raise ApiError(400, "filters must be strings")
        allow = {}
        for field, key in (("allowed_audience_keys", "audience_key"), ("allowed_projects", "project")):
            v = body.get(field)
            if v is None:
                continue
            if not isinstance(v, list) or not all(isinstance(x, str) for x in v):
                raise ApiError(400, f"{field} must be a list of strings")
            allow[key] = v          # [] allows nothing; "" allows records with no value
        if allow:
            flt["_allow"] = allow
        explain = body.get("explain", False)
        if not isinstance(explain, bool):
            raise ApiError(400, "explain must be true or false")
        options = self._recall_options(body)
        out = []
        for q in qs:
            traces: list[dict] = []
            try:
                hits = memory.recall([q], limit=limit * 3, metadata_filter=flt or None,
                                          **options, **({"_trace": traces} if explain else {}))
            except PermissionError as e:
                raise ApiError(403, str(e)) from None
            except ValueError as e:     # e.g. a depth that is neither standard nor deep
                raise ApiError(400, str(e)) from None
            best: dict[tuple, dict] = {}
            for h in hits:
                md = h.metadata or {}
                if "record_id" not in md or "kind" not in md:
                    # a standalone note (from /retain): no host holds its text, so it comes back
                    # whole, as its best chunk, under its source and document id
                    key = ("chunk", h.document_id)
                    if key not in best or h.score > best[key]["score"]:
                        best[key] = {"kind": "chunk", "record_id": None, "revision": None,
                                     "source": h.source, "document_id": h.document_id,
                                     "content": h.original_chunk, "score": float(h.score),
                                     "created_on": h.created_on, "match_kind": h.match_kind,
                                     "exact_snippet": h.exact_snippet,
                                     "relevance_score": h.relevance_score}
                        if explain:
                            best[key]["_doc"] = h.document_id
                    continue
                key = (md["kind"], md["record_id"], md.get("revision"))
                if key not in best or h.score > best[key]["score"]:
                    best[key] = {"kind": md["kind"], "record_id": md["record_id"],
                                 "revision": md.get("revision"), "score": float(h.score),
                                 "created_on": h.created_on, "match_kind": h.match_kind,
                                 "exact_snippet": h.exact_snippet,
                                 "relevance_score": h.relevance_score}
                    if explain:
                        best[key]["_doc"] = h.document_id
            ranked = sorted(best.values(), key=lambda r: -r["score"])[:limit]
            entry = {"question": q}
            if explain:
                entry.update(_explain_query(traces[0], ranked) if traces
                             else {"channels_run": [], "channels_failed": []})
                for r in ranked:
                    r.pop("_doc")
            entry["results"] = ranked
            out.append(entry)
        return {"results": out}

    @staticmethod
    def _concurrency(body: dict) -> int | None:
        c = body.get("concurrency")
        if c is None:
            return None
        if not isinstance(c, int) or isinstance(c, bool) or not 1 <= c <= MAX_INDEX_CONCURRENCY:
            raise ApiError(400, f"concurrency must be an integer 1..{MAX_INDEX_CONCURRENCY}")
        return c

    def index(self, body: dict) -> dict:
        ix = self._indexer_for(self._bank(body))
        kind = _str(body, "kind")
        if body.get("reindex"):
            return ix.reindex_kind(kind, self._concurrency(body))
        return ix.index_record(kind, _str(body, "record_id")).as_dict()

    def remove(self, body: dict) -> dict:
        ix = self._indexer_for(self._bank(body, embeds=False))
        return ix.remove_record(_str(body, "kind"), _str(body, "record_id")).as_dict()

    def reconcile(self, body: dict) -> dict:
        ix = self._indexer_for(self._bank(body))
        refs = body.get("references")
        if not isinstance(refs, list) or not refs or not all(isinstance(r, dict) for r in refs):
            raise ApiError(400, "references must be a non-empty list of objects")
        return ix.reconcile(refs, self._concurrency(body))

    def coverage(self, kind: str | None, project: str | None, bank: str | None = None) -> dict:
        ix = self._indexer_for(self._bank({"bank": bank}, embeds=False))
        return {"coverage": [c.as_dict() for c in ix.coverage(kind, project)]}

    def feedback(self, body: dict) -> dict:
        """Record one recall/verification feedback event and return updated note accounting.

        Body: {"document_id", "signal", "bank"?, "context"?}
        """
        document_id = _str(body, "document_id")
        try:
            doc_uuid = str(uuid.UUID(document_id))
        except ValueError:
            raise ApiError(400, f"invalid document_id: {document_id}") from None
        signal = _str(body, "signal")
        if signal not in RECALL_FEEDBACK_SIGNALS:
            raise ApiError(
                400,
                f"invalid signal {signal!r}; expected one of {', '.join(RECALL_FEEDBACK_SIGNALS)}",
            )
        context = body.get("context")
        if context is not None and not isinstance(context, dict):
            raise ApiError(400, "context must be a JSON object")

        mem = self._bank(body, embeds=False)
        try:
            accounting = self._record_feedback_for_bank(
                mem,
                bank_id=mem.default_bank_id,
                document_id=doc_uuid,
                signal=signal,
                context=context or {},
            )
        except LookupError:
            raise ApiError(404, f"no such document: {doc_uuid}") from None
        except ValueError as e:
            raise ApiError(400, str(e)) from None
        return {"status": "ok", "accounting": accounting}

    def accounting(self, bank: str | None = None, limit: int = 50) -> dict:
        """Return aggregate recall accounting totals and evidence-gated review candidates."""
        if isinstance(limit, bool) or not isinstance(limit, int) or not 1 <= limit <= 500:
            raise ApiError(400, "limit must be an integer 1..500")
        if bank is not None:
            mem = self._bank({"bank": bank}, embeds=False)
            banks: list[str] | None = [mem.default_bank_id]
        else:
            mem = self.memory
            banks = None
        try:
            summary = self._read_recall_accounting(mem, banks=banks, limit=limit)
        except ValueError as e:
            raise ApiError(400, str(e)) from None
        return {"status": "ok", "accounting": summary}

    def dream(self, body: dict) -> dict:
        """Offline dreaming/consolidation pass (dry-run by default).

        Body: {"bank"?, "target_bank"?, "dry_run"?: true, "cosine_threshold"?,
               "jaccard_threshold"?, "promote_used_min"?: 1, "limit"?,
               "include_superseded"?: false, "include_harmful"?: true,
               "as_of_date"?: "YYYY-MM-DD"}
        """
        mem = self._bank(body, embeds=False)
        dry_run = body.get("dry_run", True)
        if not isinstance(dry_run, bool):
            raise ApiError(400, "dry_run must be true or false")
        include_superseded = body.get("include_superseded", False)
        if not isinstance(include_superseded, bool):
            raise ApiError(400, "include_superseded must be true or false")
        include_harmful = body.get("include_harmful", True)
        if not isinstance(include_harmful, bool):
            raise ApiError(400, "include_harmful must be true or false")
        target_bank = body.get("target_bank")
        if target_bank is not None:
            if not isinstance(target_bank, str) or not target_bank:
                raise ApiError(400, "target_bank must be a non-empty string")
            try:
                validate_bank_id(target_bank)
            except ValueError as e:
                raise ApiError(400, str(e)) from None
        cosine_threshold = body.get("cosine_threshold", DEFAULT_COSINE_THRESHOLD)
        if (
            isinstance(cosine_threshold, bool)
            or not isinstance(cosine_threshold, (int, float))
            or not (0.0 < float(cosine_threshold) <= 1.0)
        ):
            raise ApiError(400, "cosine_threshold must be a number in (0, 1]")
        jaccard_threshold = body.get("jaccard_threshold", DEFAULT_JACCARD_THRESHOLD)
        if (
            isinstance(jaccard_threshold, bool)
            or not isinstance(jaccard_threshold, (int, float))
            or not (0.0 < float(jaccard_threshold) <= 1.0)
        ):
            raise ApiError(400, "jaccard_threshold must be a number in (0, 1]")
        promote_used_min = body.get("promote_used_min", DEFAULT_PROMOTE_USED_MIN)
        if (
            isinstance(promote_used_min, bool)
            or not isinstance(promote_used_min, int)
            or promote_used_min < 1
        ):
            raise ApiError(400, "promote_used_min must be an integer >= 1")
        limit = body.get("limit", DEFAULT_SCAN_LIMIT)
        if isinstance(limit, bool) or not isinstance(limit, int) or limit < 1 or limit > 5000:
            raise ApiError(400, "limit must be an integer 1..5000")
        as_of_date_raw = body.get("as_of_date")
        as_of_date: datetime.date | None = None
        if as_of_date_raw is not None:
            if not isinstance(as_of_date_raw, str):
                raise ApiError(400, "as_of_date must be a YYYY-MM-DD date")
            try:
                as_of_date = datetime.date.fromisoformat(as_of_date_raw)
            except ValueError:
                raise ApiError(400, "as_of_date must be a YYYY-MM-DD date") from None

        try:
            report = mem.dream(
                bank_id=mem.default_bank_id,
                target_bank_id=target_bank,
                dry_run=dry_run,
                cosine_threshold=float(cosine_threshold),
                jaccard_threshold=float(jaccard_threshold),
                promote_used_min=promote_used_min,
                limit=limit,
                include_superseded=include_superseded,
                include_harmful=include_harmful,
                as_of_date=as_of_date,
            )
        except PermissionError as e:
            raise ApiError(403, str(e)) from None
        except ValueError as e:
            msg = str(e)
            if "no such" in msg.lower():
                raise ApiError(404, msg) from None
            raise ApiError(400, msg) from None
        except RuntimeError as e:
            raise ApiError(503, str(e)) from None
        return report.to_dict()

    @staticmethod
    def _bank_dict(row) -> dict:
        bank_id, embedding_dim, embedding_model_id, mission, retain_mission, created_at, updated_at, profile, profile_config = row
        return {
            "bank_id": bank_id,
            "embedding_dim": embedding_dim,
            "embedding_model_id": embedding_model_id,
            "mission": mission,
            "retain_mission": retain_mission,
            "profile": profile,
            "profile_config": profile_config if profile_config is not None else {},
            "created_at": created_at.isoformat() if created_at is not None else None,
            "updated_at": updated_at.isoformat() if updated_at is not None else None,
        }

    def _read_bank_dict(self, bank_id: str) -> dict:
        """Read and serialize one bank row via `SELECT_BANK` (raises ApiError(404) if missing)."""
        with self.memory._pool.connection() as conn:
            with conn.cursor() as cur:
                cur.execute(SELECT_BANK, {"bank_id": bank_id})
                row = cur.fetchone()
            conn.rollback()
        if row is None:
            raise ApiError(404, f"no such bank: {bank_id}")
        return self._bank_dict(row)

    def list_banks(self) -> dict:
        with self.memory._pool.connection() as conn:
            with conn.cursor() as cur:
                cur.execute(LIST_BANKS)
                rows = cur.fetchall()
            conn.rollback()
        return {"banks": [self._bank_dict(r) for r in rows]}

    def create_bank(self, body: dict) -> dict:
        bank_id = _str(body, "bank_id")
        try:
            validate_bank_id(bank_id)
        except ValueError as e:
            raise ApiError(400, str(e)) from None
        profile = body.get("profile", DEFAULT_BANK_PROFILE)
        if not isinstance(profile, str):
            raise ApiError(400, "profile must be a string")
        try:
            validate_bank_profile(profile)
        except ValueError as e:
            raise ApiError(400, str(e)) from None
        profile_config = body.get("profile_config")
        if profile_config is not None and not isinstance(profile_config, dict):
            raise ApiError(400, "profile_config must be a JSON object")
        embedding_dim = body.get("embedding_dim")
        if embedding_dim is None:
            if self.memory._embed is None:
                raise ApiError(503, "no embedder available to determine embedding_dim")
            embedding_dim = self._embedding_dim()
        elif not isinstance(embedding_dim, int) or isinstance(embedding_dim, bool) or embedding_dim <= 0:
            raise ApiError(400, "embedding_dim must be a positive integer")
        for opt in ("embedding_model_id", "mission", "retain_mission"):
            v = body.get(opt)
            if v is not None and not isinstance(v, str):
                raise ApiError(400, f"{opt} must be a string")
        try:
            self.memory.create_bank(
                bank_id,
                embedding_dim=embedding_dim,
                embedding_model_id=body.get("embedding_model_id"),
                mission=body.get("mission"),
                retain_mission=body.get("retain_mission"),
                profile=profile,
                profile_config=profile_config,
            )
        except BankConfigConflict as e:
            raise ApiError(409, str(e)) from None
        except ValueError as e:
            raise ApiError(400, str(e)) from None
        return {"bank": self._read_bank_dict(bank_id)}

    def _read_bank_profile_info(self, bank_id: str, *, memory=None) -> dict:
        """Read a bank's profile info via `Memory.bank_profile`, or `SELECT_BANK` fallback."""
        mem = self.memory if memory is None else memory
        bank_profile_fn = getattr(mem, "bank_profile", None)
        if callable(bank_profile_fn):
            try:
                return bank_profile_fn(bank_id)
            except ValueError as e:
                msg = str(e)
                if msg.startswith("No such bank:"):
                    raise ApiError(404, f"no such bank: {bank_id}") from None
                raise ApiError(400, msg) from None

        with mem._pool.connection() as conn:
            with conn.cursor() as cur:
                cur.execute(SELECT_BANK, {"bank_id": bank_id})
                row = cur.fetchone()
            conn.rollback()
        if row is None:
            raise ApiError(404, f"no such bank: {bank_id}")
        profile = row[7] if len(row) > 7 and row[7] is not None else DEFAULT_BANK_PROFILE
        stored_config = dict(row[8]) if len(row) > 8 and isinstance(row[8], dict) else {}
        return {
            "bank_id": row[0],
            "profile": profile,
            "profile_config": stored_config,
            "effective_profile_config": effective_profile_config(profile, stored_config),
        }

    def get_bank_profile(self, bank: str | None = None) -> dict:
        """Return a bank's `profile`, stored `profile_config`, and `effective_profile_config`.

        When `bank` is omitted (`None`), defaults to `self.memory.default_bank_id`.
        Delegates to `Memory.bank_profile(...)` (with a `SELECT_BANK` fallback if a
        minimal test double lacks `bank_profile`).
        """
        if bank is None:
            target = self.memory.default_bank_id
        else:
            if not isinstance(bank, str) or not bank:
                raise ApiError(400, "bank must be a non-empty string")
            try:
                validate_bank_id(bank)
            except ValueError as e:
                raise ApiError(400, str(e)) from None
            target = bank

        return self._read_bank_profile_info(target)

    def set_bank_profile(self, body: dict) -> dict:
        """Update a bank's `profile` and/or `profile_config` via `Memory.set_profile_config`.

        Body: {"bank" | "bank_id"?, "profile"?, "profile_config"?}
        At least one of `profile` or `profile_config` must be provided. If neither `bank` nor
        `bank_id` is given, defaults to `self.memory.default_bank_id`.
        """
        if "bank_id" in body and "bank" in body and body["bank_id"] != body["bank"]:
            raise ApiError(400, "bank and bank_id cannot differ")
        raw_bank = body.get("bank_id") if "bank_id" in body else body.get("bank")
        if raw_bank is None:
            bank_id = self.memory.default_bank_id
        else:
            if not isinstance(raw_bank, str) or not raw_bank:
                raise ApiError(400, "bank must be a non-empty string")
            try:
                validate_bank_id(raw_bank)
            except ValueError as e:
                raise ApiError(400, str(e)) from None
            bank_id = raw_bank

        has_profile = "profile" in body and body["profile"] is not None
        has_config = "profile_config" in body and body["profile_config"] is not None
        if not has_profile and not has_config:
            raise ApiError(400, "profile or profile_config is required")

        profile: str | None = None
        if has_profile:
            profile = body["profile"]
            if not isinstance(profile, str):
                raise ApiError(400, "profile must be a string")
            try:
                validate_bank_profile(profile)
            except ValueError as e:
                raise ApiError(400, str(e)) from None

        if has_config:
            profile_config = body["profile_config"]
            if not isinstance(profile_config, dict):
                raise ApiError(400, "profile_config must be a JSON object")
        else:
            profile_config = None

        if has_config:
            effective_cfg = profile_config
        else:
            info = self._read_bank_profile_info(bank_id)
            stored = info.get("profile_config")
            effective_cfg = dict(stored) if isinstance(stored, dict) else {}
        try:
            self.memory.set_profile_config(effective_cfg, bank_id=bank_id, profile=profile)
        except ValueError as e:
            msg = str(e)
            if msg.startswith("No such bank:"):
                raise ApiError(404, f"no such bank: {bank_id}") from None
            raise ApiError(400, msg) from None

        return {"bank": self._read_bank_dict(bank_id)}

    def retain(self, body: dict) -> dict:
        """Save a standalone note, keyed by `source` (see the module docstring)."""
        content, source = body.get("content"), body.get("source")
        if not isinstance(content, str) or not content.strip():
            raise ApiError(400, "content is required (non-empty string)")
        if not isinstance(source, str) or not source:
            raise ApiError(400, "source is required (non-empty string): it is the note's key")
        meta = body.get("metadata")
        if meta is None:
            meta = {}
        if not isinstance(meta, dict) or set(meta) - set(RETAIN_METADATA_KEYS):
            raise ApiError(400, f"metadata must be an object with only {', '.join(RETAIN_METADATA_KEYS)}")
        for k, v in meta.items():
            if not isinstance(v, str) or not v:
                raise ApiError(400, f"metadata.{k} must be a non-empty string")
        if "created_on" in meta:
            try:
                datetime.date.fromisoformat(meta["created_on"])
            except ValueError:
                raise ApiError(400, "metadata.created_on must be a YYYY-MM-DD date") from None
        tags = body.get("tags", [])
        if not isinstance(tags, list) or not all(isinstance(t, str) for t in tags):
            raise ApiError(400, "tags must be a list of strings")
        create = body.get("create", False)
        if not isinstance(create, bool):
            raise ApiError(400, "create must be true or false")
        mem = self._bank(body, create=create)
        if mem._embed is None:
            raise ApiError(503, "no embedder available; configure PROSPECTA_EMBEDDER")
        bank = mem.default_bank_id
        digest = hashlib.sha256(content.encode("utf-8")).hexdigest()
        with mem._pool.connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SELECT id, content_hash, tags, document_metadata FROM documents "
                            "WHERE bank_id = %s AND source = %s", (bank, source))
                prior = cur.fetchall()
            conn.rollback()
        same = [r for r in prior if r[1] == digest]
        if same:
            _, _, have_tags, have_meta = same[0]
            if list(have_tags or []) == tags and all(
                    (have_meta or {}).get(k) == v for k, v in meta.items()):
                return {"document_id": str(same[0][0]), "status": "unchanged"}
        try:
            doc_id = mem.retain(content, source=source, tags=tags, metadata=meta)
        except DocumentSourceConflictError as e:
            raise ApiError(409, f"the same content is already stored under source "
                                f"{e.existing_source!r}") from None
        dropped = 0
        if any(r[1] != digest for r in prior):
            with mem._pool.connection() as conn:     # the old text under this key goes away
                dropped = _delete_prior_docs_at_source_diff_hash(
                    conn, bank_id=bank, source=source, keep_doc_id=doc_id)
                conn.commit()
        return {"document_id": doc_id,
                "status": "replaced" if prior or dropped else "created"}


    # ------------------------------------------------------------------
    # POST /lung-memory/1: lung's wire over the calls above (docs/source-contract.md)
    # ------------------------------------------------------------------

    def lung_unavailable(self, reason: str, detail: str | None = None) -> dict:
        """`detail` is an extra field for humans; lung's decoder reads status, reason and retention only."""
        out = {"status": "unavailable", "reason": reason}
        if detail is not None:
            out["detail"] = detail
        out["retention"] = self._lung_retention()
        return out

    def _lung_retention(self) -> str:
        return "attested" if self.zdr_attested else "unattested"

    @staticmethod
    def lung_parse(body: dict) -> tuple:
        """The request as the Lean `Request.ofJson` reads it, or ApiError(400): an op of recall
        (task, banks), search (query, banks), retain (bank, text, source; bank and source non-empty),
        delete_bank (bank, non-empty), record_feedback (bank, document_id, signal, context?),
        accounting (banks? / bank?), doc_get (bank, source, rev?), doc_put (bank, source, content,
        expected_rev?, metadata?, tags?, author?, message?), doc_list (bank, prefix?, limit?, offset?),
        or doc_history (bank, source, limit?, offset?). Other fields are ignored."""
        def strs(v):
            return isinstance(v, list) and all(isinstance(x, str) for x in v)
        def is_int(v):
            return isinstance(v, int) and not isinstance(v, bool)
        op = body.get("op")
        if op in ("recall", "search"):
            key = "task" if op == "recall" else "query"
            if isinstance(body.get(key), str) and strs(body.get("banks")):
                return op, body[key], body["banks"]
        elif op == "delete_bank":
            if isinstance(body.get("bank"), str) and body["bank"]:
                return op, body["bank"]
        elif op == "retain":
            bank, text, source = body.get("bank"), body.get("text"), body.get("source")
            if all(isinstance(x, str) for x in (bank, text, source)) and bank and source:
                return op, bank, text, source
        elif op == "record_feedback":
            bank, doc_id, signal = body.get("bank"), body.get("document_id"), body.get("signal")
            ctx = body.get("context")
            if (
                all(isinstance(x, str) and x for x in (bank, doc_id, signal))
                and (ctx is None or isinstance(ctx, dict))
            ):
                return op, bank, doc_id, signal, ctx or {}
        elif op == "accounting":
            bank = body.get("bank")
            banks = body.get("banks")
            limit = body.get("limit", 50)
            valid_limit = is_int(limit) and 1 <= limit <= 500
            if valid_limit:
                if banks is not None:
                    if strs(banks):
                        return op, banks, limit
                elif bank is None or (isinstance(bank, str) and bank):
                    return op, ([bank] if bank is not None else None), limit
        elif op == "doc_get":
            bank = body.get("bank")
            lung_wire = "path" in body and "source" not in body
            source = body.get("source") if "source" in body else body.get("path")
            rev = body.get("rev") if "rev" in body else body.get("version")
            if (
                isinstance(bank, str) and bank
                and isinstance(source, str) and source
                and (rev is None or (is_int(rev) and rev >= 1))
            ):
                return op, bank, source, rev, lung_wire
        elif op == "doc_put":
            bank = body.get("bank")
            lung_wire = "path" in body and "source" not in body
            source = body.get("source") if "source" in body else body.get("path")
            content = body.get("content") if "content" in body else body.get("text")
            expected_rev = body.get("expected_rev") if "expected_rev" in body else body.get("expected_version")
            metadata = body.get("metadata")
            tags = body.get("tags")
            author = body.get("author")
            message = body.get("message") if "message" in body else body.get("reason")
            if (
                isinstance(bank, str) and bank
                and isinstance(source, str) and source
                and isinstance(content, str)
                and (expected_rev is None or (is_int(expected_rev) and expected_rev >= 0))
                and (metadata is None or isinstance(metadata, dict))
                and (tags is None or strs(tags))
                and (author is None or isinstance(author, str))
                and (message is None or isinstance(message, str))
            ):
                return op, bank, source, content, expected_rev, metadata, tags, author, message, lung_wire
        elif op == "doc_list":
            bank = body.get("bank")
            prefix = body.get("prefix")
            limit = body.get("limit", 100)
            offset = body.get("offset", 0)
            if (
                isinstance(bank, str) and bank
                and (prefix is None or isinstance(prefix, str))
                and is_int(limit) and 1 <= limit <= 500
                and is_int(offset) and offset >= 0
            ):
                return op, bank, prefix, limit, offset
        elif op == "doc_history":
            bank = body.get("bank")
            lung_wire = "path" in body and "source" not in body
            source = body.get("source") if "source" in body else body.get("path")
            limit = body.get("limit", 50)
            offset = body.get("offset", 0)
            if (
                isinstance(bank, str) and bank
                and isinstance(source, str) and source
                and is_int(limit) and 1 <= limit <= 500
                and is_int(offset) and offset >= 0
            ):
                return op, bank, source, limit, offset, lung_wire
        raise ApiError(400, "not a lung-memory/1 request")

    def lung_memory(self, body: dict) -> dict:
        """One lung-memory/1 call: the reply as lung's decoder reads it. Raises ApiError(400) only for
        a request that is none of the supported ops; every other outcome, a failure included, is a reply."""
        req = self.lung_parse(body)
        try:
            if req[0] == "retain":
                return self._lung_retain(*req[1:])
            if req[0] == "delete_bank":
                return self._lung_delete_bank(req[1])
            if req[0] == "record_feedback":
                return self._lung_record_feedback(*req[1:])
            if req[0] == "accounting":
                return self._lung_accounting(*req[1:])
            if req[0] == "doc_get":
                return self._lung_doc_get(*req[1:])
            if req[0] == "doc_put":
                return self._lung_doc_put(*req[1:])
            if req[0] == "doc_list":
                return self._lung_doc_list(*req[1:])
            if req[0] == "doc_history":
                return self._lung_doc_history(*req[1:])
            # one unknown bank (or a bank whose profile policy forbids recall) fails the request, before anything runs
            self._lung_need_banks(req[2], require_recall_allowed=(req[0] == "recall"))
            considered: list[tuple[str, str]] = []
            if req[0] == "recall":
                records = self._lung_records(
                    req[2],
                    lambda mem, ids: self._lung_task_hits(mem, req[1], considered_ids=ids),
                    considered_out=considered,
                )
            else:
                records = self._lung_records(
                    req[2],
                    lambda mem, ids: self._lung_search_hits(mem, req[1], considered_ids=ids),
                    considered_out=considered,
                )
            recalled = [(r["bank"], r["id"]) for r in records]
            self._record_lung_accounting(req[0], considered=considered, recalled=recalled)
        except _LungUnavailable as e:
            return self.lung_unavailable(e.reason, e.detail)
        except PoolTimeout:
            return self.lung_unavailable("timeout")
        except Exception:
            logger.exception("lung-memory/1 call failed")
            return self.lung_unavailable("provider")
        return {"status": "ok", "records": records, "retention": self._lung_retention()}

    @staticmethod
    def _lung_task_hits(mem, task: str, *, considered_ids: list[str] | None = None) -> list:
        """Mode 1 for a task: the writer's searches over the bank, merged (a blank task finds nothing)."""
        got = mem.expand_and_recall(task, kind="task")
        if got.error:
            logger.warning("lung-memory/1 recall failed: %s", got.error)
            raise _LungUnavailable("provider")
        if got.deadline_hit:
            raise _LungUnavailable("timeout")
        if considered_ids is not None:
            for item in got.items:
                if item.document_id:
                    considered_ids.append(str(item.document_id))
                for cid in item.collapsed_ids or ():
                    if cid:
                        considered_ids.append(str(cid))
        return got.items

    @staticmethod
    def _lung_search_hits(mem, query: str, *, considered_ids: list[str] | None = None) -> list:
        """The questions recall of /lookup for one query: best chunk per note, best first."""
        if not query.strip():
            return []
        hits = mem.recall([query], limit=LUNG_SEARCH_LIMIT * 3)
        best: dict[str, object] = {}
        for h in hits:
            if h.document_id and considered_ids is not None:
                considered_ids.append(str(h.document_id))
            if h.document_id not in best or h.score > best[h.document_id].score:
                best[h.document_id] = h
        return sorted(best.values(), key=lambda h: -h.score)[:LUNG_SEARCH_LIMIT]

    def _lung_records(
        self,
        banks: list[str],
        fetch,
        *,
        considered_out: list[tuple[str, str]] | None = None,
    ) -> list[dict]:
        """`fetch(memory, considered_ids)` over each named bank (once each), as records. A bank that does not exist
        is refused earlier (_lung_need_banks). A record needs an id, a source and a date: a hit without one is dropped, never
        defaulted. Ids are distinct. Every record's bank is the name the request used."""
        records: list[dict] = []
        seen: set[str] = set()
        seen_considered: set[tuple[str, str]] = set()
        dropped = 0
        for name in dict.fromkeys(banks):
            try:
                mem = self._bank({"bank": name})
            except ApiError as e:
                if e.status in (400, 404):      # gone since the check, or never a bank name
                    raise _LungUnavailable("scope", f"unknown bank: {name}") from None
                raise _LungUnavailable("provider") from None
            bank_considered: list[str] = []
            try:
                try:
                    hits = fetch(mem, bank_considered)
                except TypeError:
                    hits = fetch(mem)
            except PermissionError as e:
                raise _LungUnavailable("scope", str(e)) from None
            for doc_id in bank_considered:
                key = (name, str(doc_id))
                if doc_id and key not in seen_considered:
                    seen_considered.add(key)
                    if considered_out is not None:
                        considered_out.append(key)
            for h in hits:
                doc_id, source, day = str(h.document_id or ""), h.source, h.created_on
                if not (doc_id and source and day):
                    dropped += 1
                    continue
                if doc_id in seen:
                    continue
                seen.add(doc_id)
                records.append({"bank": name, "id": doc_id, "text": h.original_chunk,
                                "source": source, "date": str(day)})
        if dropped:
            logger.warning("lung-memory/1: %d hit(s) without an id, source or date left out", dropped)
        return records

    def _record_lung_accounting(
        self,
        op: str,
        *,
        considered: list[tuple[str, str]],
        recalled: list[tuple[str, str]],
    ) -> None:
        """Best-effort emission of `considered` and `recalled` feedback signals for /lung-memory/1.
        Never raises into the caller (P7, P22)."""
        if not considered and not recalled:
            return
        events: list[tuple[str, str, str]] = []
        for bank_id, doc_id in dict.fromkeys(considered):
            events.append((bank_id, doc_id, "considered"))
        for bank_id, doc_id in dict.fromkeys(recalled):
            events.append((bank_id, doc_id, "recalled"))
        ctx = {"op": op, "source": "lung-memory/1"}
        record_feedback_fn = getattr(self.memory, "record_feedback", None)
        try:
            if callable(record_feedback_fn):
                for bank_id, doc_id, signal in events:
                    try:
                        uuid.UUID(doc_id)
                    except ValueError:
                        continue
                    record_feedback_fn(
                        doc_id,
                        signal,
                        bank_id=bank_id,
                        context=ctx,
                    )
            else:
                with self.memory._pool.connection() as conn:
                    for bank_id, doc_id, signal in events:
                        try:
                            uuid.UUID(doc_id)
                        except ValueError:
                            continue
                        record_recall_feedback(
                            conn,
                            bank_id=bank_id,
                            document_id=doc_id,
                            signal=signal,
                            context=ctx,
                        )
                    conn.commit()
        except Exception:
            logger.warning("lung-memory/1: failed to record recall accounting", exc_info=True)

    def _lung_retain(self, bank: str, text: str, source: str) -> dict:
        """/retain with `create`: the note keyed by `source` in `bank`, the bank made on first use (the
        one op that makes a bank; lung's wire has no retain without create, so no unknown-bank error)."""
        try:
            validate_bank_id(bank)
        except ValueError:
            return self.lung_unavailable("malformed")
        if not text.strip():
            return self.lung_unavailable("malformed")
        try:
            out = self.retain({"content": text, "source": source, "bank": bank, "create": True})
        except ApiError as e:
            logger.warning("lung-memory/1 retain refused: %s %s", e.status, e.message)
            return self.lung_unavailable("malformed" if e.status == 400 else "provider")
        return {"status": "retained", "id": out["document_id"], "retention": self._lung_retention()}


    def _lung_existing_banks(self, names: list[str]) -> dict[str, tuple[str, dict]]:
        with self.memory._pool.connection() as conn:
            with conn.cursor() as cur:
                cur.execute(
                    "SELECT bank_id, profile, profile_config FROM banks WHERE bank_id = ANY(%s)",
                    (list(names),),
                )
                found = {r[0]: (r[1], r[2] if isinstance(r[2], dict) else {}) for r in cur.fetchall()}
            conn.rollback()
        return found

    def _lung_need_banks(
        self,
        banks: list[str],
        *,
        allow_staging: bool = True,
        require_recall_allowed: bool | None = None,
    ) -> None:
        """Every named bank must exist (and when recall policy is checked, its
        `effective_profile_config(profile, profile_config)['recall_allowed']` must be True),
        else the whole request is `unavailable scope` naming the first offender
        (in request order). A name that is no valid bank id cannot exist."""
        check_recall = (not allow_staging) if require_recall_allowed is None else bool(require_recall_allowed)
        names = [b for b in dict.fromkeys(banks)]
        found = self._lung_existing_banks(names) if names else {}
        for b in names:
            if b not in found:
                raise _LungUnavailable("scope", f"unknown bank: {b}")
            if check_recall:
                profile, cfg = found[b]
                effective = effective_profile_config(profile, cfg)
                detail = self._recall_allowed_error_message(b, profile, effective, action="attached")
                if detail is not None:
                    raise _LungUnavailable("scope", detail)

    def _lung_delete_bank(self, bank: str) -> dict:
        """Remove a scratch bank: its per-bank partial indexes, then in ONE transaction its documents
        (and, by the schema's ON DELETE CASCADE, its items, links, entities, events and refs) and the
        bank row. The library has no bank removal, so the cascade does the work. Only an exact name
        starting `lung-scratch-` is allowed; the counts are taken before the delete."""
        if not bank.startswith(LUNG_SCRATCH_PREFIX):
            return self.lung_unavailable(
                "scope", f"delete_bank is only allowed for {LUNG_SCRATCH_PREFIX}* banks")
        try:
            validate_bank_id(bank)
        except ValueError:
            raise _LungUnavailable("scope", f"unknown bank: {bank}") from None
        self._lung_need_banks([bank])
        pool = self.memory._pool
        # DROP INDEX CONCURRENTLY cannot run in a transaction (and a plain one would lock every
        # bank's reads of memory_items); done first, a failure leaves the bank whole and retryable.
        index_names = [hnsw_kind_index_name(bank, k) for k in KIND_INDEX_KINDS]
        index_names += [lexical_kind_index_name(stem, bank, k)
                        for k in KIND_INDEX_KINDS for stem, _ in LEXICAL_INDEX_COLUMNS]
        with psycopg.connect(self.memory._database_url, autocommit=True) as conn:
            for name in index_names:
                conn.execute(f'DROP INDEX CONCURRENTLY IF EXISTS "{name}"')
        with pool.connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SELECT count(*) FROM documents WHERE bank_id = %s", (bank,))
                documents = cur.fetchone()[0]
                cur.execute("DELETE FROM documents WHERE bank_id = %s", (bank,))
                cur.execute("DELETE FROM banks WHERE bank_id = %s", (bank,))
                if cur.rowcount == 0:       # removed by someone else since the check
                    conn.rollback()
                    raise _LungUnavailable("scope", f"unknown bank: {bank}")
            conn.commit()
        logger.info("lung-memory/1: deleted bank %s (%d documents)", bank, documents)
        return {"status": "deleted", "bank": bank, "documents": documents,
                "retention": self._lung_retention()}



    @staticmethod
    def _record_feedback_for_bank(
        mem,
        *,
        bank_id: str,
        document_id: str,
        signal: str,
        context: dict,
    ) -> dict:
        """Record one feedback event via Memory.record_feedback, or raw SQL for minimal fakes.

        Raises LookupError when the target document does not exist in `bank_id`.
        """
        record_feedback_fn = getattr(mem, "record_feedback", None)
        if callable(record_feedback_fn):
            try:
                return record_feedback_fn(
                    document_id,
                    signal,
                    bank_id=bank_id,
                    context=context,
                )
            except ValueError as e:
                if str(e).startswith("No such document"):
                    raise LookupError(f"no such document: {document_id}") from None
                raise
        with mem._pool.connection() as conn:
            with conn.cursor() as cur:
                cur.execute(
                    "SELECT 1 FROM documents WHERE bank_id = %s AND id = %s::uuid",
                    (bank_id, document_id),
                )
                if cur.fetchone() is None:
                    conn.rollback()
                    raise LookupError(f"no such document: {document_id}")
            accounting = record_recall_feedback(
                conn,
                bank_id=bank_id,
                document_id=document_id,
                signal=signal,
                context=context,
            )
            conn.commit()
            return accounting

    @staticmethod
    def _merge_lung_accounting_summaries(per_bank: list[dict], limit: int) -> dict:
        merged_candidates = []
        for s in per_bank:
            merged_candidates.extend(s["review_candidates"])
        merged_candidates.sort(
            key=lambda c: (-c["harmful"], -c["recalled"], c["bank_id"], c["document_id"])
        )
        return {
            "notes_tracked": sum(s["notes_tracked"] for s in per_bank),
            "considered": sum(s["considered"] for s in per_bank),
            "recalled": sum(s["recalled"] for s in per_bank),
            "used": sum(s["used"] for s in per_bank),
            "harmful": sum(s["harmful"] for s in per_bank),
            "by_status": {
                k: sum(s["by_status"][k] for s in per_bank)
                for k in ("unverified", "verified", "harmful", "superseded")
            },
            "review_candidates": merged_candidates[:limit],
        }

    @classmethod
    def _read_recall_accounting(cls, mem, *, banks: list[str] | None, limit: int) -> dict:
        """Read recall accounting via Memory.recall_accounting, or raw SQL for minimal fakes."""
        recall_accounting_fn = getattr(mem, "recall_accounting", None)
        if callable(recall_accounting_fn):
            if banks is None:
                return recall_accounting_fn(bank_id=None, review_limit=limit, all_banks=True)
            if len(banks) == 1:
                return recall_accounting_fn(bank_id=banks[0], review_limit=limit, all_banks=False)
            per_bank = [
                recall_accounting_fn(bank_id=b, review_limit=limit, all_banks=False)
                for b in dict.fromkeys(banks)
            ]
            return cls._merge_lung_accounting_summaries(per_bank, limit)
        with mem._pool.connection() as conn:
            try:
                if banks is None:
                    return recall_accounting_summary(conn, bank_id=None, review_limit=limit)
                if len(banks) == 1:
                    return recall_accounting_summary(conn, bank_id=banks[0], review_limit=limit)
                per_bank = [
                    recall_accounting_summary(conn, bank_id=b, review_limit=limit)
                    for b in dict.fromkeys(banks)
                ]
                return cls._merge_lung_accounting_summaries(per_bank, limit)
            finally:
                conn.rollback()

    def _lung_record_feedback(self, bank: str, document_id: str, signal: str, context: dict) -> dict:
        try:
            validate_bank_id(bank)
        except ValueError:
            raise _LungUnavailable("scope", f"unknown bank: {bank}") from None
        try:
            doc_uuid = str(uuid.UUID(document_id))
        except ValueError:
            return self.lung_unavailable("malformed", f"invalid document_id: {document_id}")
        if signal not in RECALL_FEEDBACK_SIGNALS:
            return self.lung_unavailable("malformed", f"invalid signal: {signal}")
        self._lung_need_banks([bank])
        try:
            accounting = self._record_feedback_for_bank(
                self.memory,
                bank_id=bank,
                document_id=doc_uuid,
                signal=signal,
                context=context,
            )
        except LookupError:
            return self.lung_unavailable("scope", f"unknown document: {doc_uuid}")
        except ValueError as e:
            return self.lung_unavailable("malformed", str(e))
        return {
            "status": "ok",
            "accounting": accounting,
            "retention": self._lung_retention(),
        }

    def _lung_accounting(self, banks: list[str] | None, limit: int) -> dict:
        if banks is not None:
            for b in banks:
                try:
                    validate_bank_id(b)
                except ValueError:
                    raise _LungUnavailable("scope", f"unknown bank: {b}") from None
            self._lung_need_banks(banks)
        try:
            summary = self._read_recall_accounting(self.memory, banks=banks, limit=limit)
        except ValueError as e:
            return self.lung_unavailable("malformed", str(e))
        return {
            "status": "ok",
            "accounting": summary,
            "retention": self._lung_retention(),
        }

    def _lung_validate_bank(self, bank: str) -> None:
        try:
            validate_bank_id(bank)
        except ValueError:
            raise _LungUnavailable("scope", f"unknown bank: {bank}") from None
        self._lung_need_banks([bank])

    def _lung_doc_get(self, bank: str, source: str, rev: int | None, lung_wire: bool = False) -> dict:
        self._lung_validate_bank(bank)
        if not source.strip():
            return self.lung_unavailable("malformed", "source must be a non-empty string")
        doc_get_fn = getattr(self.memory, "doc_get", None)
        try:
            if callable(doc_get_fn):
                rec = doc_get_fn(source=source, rev=rev, bank_id=bank)
            else:
                with self.memory._pool.connection() as conn:
                    try:
                        rec = store_doc_get(conn, bank_id=bank, source=source, rev=rev)
                    finally:
                        conn.rollback()
        except DocumentNotFoundError as e:
            if lung_wire:
                return {"status": "not_found", "retention": self._lung_retention()}
            return self.lung_unavailable("scope", str(e))
        except RevisionIntegrityError as e:
            return self.lung_unavailable("provider", str(e))
        except ValueError as e:
            return self.lung_unavailable("malformed", str(e))
        return {
            "status": "ok",
            "doc": {
                "bank_id": rec.bank_id,
                "bank": rec.bank_id,
                "source": rec.source,
                "path": rec.source,
                "document_id": rec.document_id,
                "rev": rec.rev,
                "version": rec.rev,
                "head_rev": rec.head_rev,
                "content": rec.content,
                "content_hash": rec.content_hash,
                "size_bytes": rec.size_bytes,
                "metadata": rec.metadata,
                "tags": rec.tags,
                "created_at": rec.created_at,
                "updated_at": rec.updated_at or rec.created_at,
                "versioned": rec.versioned,
            },
            "retention": self._lung_retention(),
        }

    def _lung_doc_put(
        self,
        bank: str,
        source: str,
        content: str,
        expected_rev: int | None,
        metadata: dict | None,
        tags: list[str] | None,
        author: str | None,
        message: str | None,
        lung_wire: bool = False,
    ) -> dict:
        self._lung_validate_bank(bank)
        if not source.strip():
            return self.lung_unavailable("malformed", "source must be a non-empty string")
        doc_put_fn = getattr(self.memory, "doc_put", None)
        try:
            if callable(doc_put_fn):
                res = doc_put_fn(
                    source=source,
                    content=content,
                    expected_rev=expected_rev,
                    metadata=metadata,
                    tags=tags,
                    author=author,
                    message=message,
                    bank_id=bank,
                )
            else:
                with self.memory._pool.connection() as conn:
                    try:
                        res = store_doc_put(
                            conn,
                            bank_id=bank,
                            source=source,
                            content=content,
                            expected_rev=expected_rev,
                            metadata=metadata,
                            tags=tags,
                            author=author,
                            message=message,
                        )
                        conn.commit()
                    except Exception:
                        conn.rollback()
                        raise
        except RevisionConflictError as e:
            if lung_wire:
                return {
                    "status": "unavailable",
                    "reason": "conflict",
                    "detail": str(e),
                    "bank_id": e.bank_id,
                    "bank": e.bank_id,
                    "source": e.source,
                    "path": e.source,
                    "expected_rev": e.expected_rev,
                    "actual_rev": e.actual_rev,
                    "retention": self._lung_retention(),
                }
            return {
                "status": "conflict",
                "bank_id": e.bank_id,
                "source": e.source,
                "expected_rev": e.expected_rev,
                "actual_rev": e.actual_rev,
                "detail": str(e),
                "retention": self._lung_retention(),
            }
        except (ValueError, TypeError) as e:
            return self.lung_unavailable("malformed", str(e))
        from datetime import datetime, timezone
        now_iso = datetime.now(timezone.utc).isoformat()
        return {
            "status": "ok",
            "doc": {
                "bank": res.bank_id,
                "path": res.source,
                "version": res.rev,
                "updated_at": now_iso,
                **({"author": author} if author else {}),
            },
            "result": {
                "bank_id": res.bank_id,
                "source": res.source,
                "document_id": res.document_id,
                "rev": res.rev,
                "content_hash": res.content_hash,
                "size_bytes": res.size_bytes,
                "status": res.status,
                "versioned": res.versioned,
            },
            "retention": self._lung_retention(),
        }

    def _lung_doc_list(
        self,
        bank: str,
        prefix: str | None,
        limit: int,
        offset: int,
    ) -> dict:
        self._lung_validate_bank(bank)
        doc_list_fn = getattr(self.memory, "doc_list", None)
        try:
            if callable(doc_list_fn):
                heads = doc_list_fn(prefix=prefix, limit=limit, offset=offset, bank_id=bank)
            else:
                with self.memory._pool.connection() as conn:
                    try:
                        heads = store_doc_list(
                            conn, bank_id=bank, prefix=prefix, limit=limit, offset=offset
                        )
                    finally:
                        conn.rollback()
        except ValueError as e:
            return self.lung_unavailable("malformed", str(e))
        return {
            "status": "ok",
            "docs": [
                {
                    "bank_id": h.bank_id,
                    "bank": h.bank_id,
                    "source": h.source,
                    "path": h.source,
                    "document_id": h.document_id,
                    "head_rev": h.head_rev,
                    "version": h.head_rev,
                    "content_hash": h.content_hash,
                    "size_bytes": h.size_bytes,
                    "metadata": h.metadata,
                    "tags": h.tags,
                    "created_at": h.created_at,
                    "updated_at": h.updated_at,
                }
                for h in heads
            ],
            "retention": self._lung_retention(),
        }

    def _lung_doc_history(
        self,
        bank: str,
        source: str,
        limit: int,
        offset: int,
        lung_wire: bool = False,
    ) -> dict:
        self._lung_validate_bank(bank)
        if not source.strip():
            return self.lung_unavailable("malformed", "source must be a non-empty string")
        doc_history_fn = getattr(self.memory, "doc_history", None)
        try:
            if callable(doc_history_fn):
                entries = doc_history_fn(source=source, limit=limit, offset=offset, bank_id=bank)
            else:
                with self.memory._pool.connection() as conn:
                    try:
                        entries = store_doc_history(
                            conn, bank_id=bank, source=source, limit=limit, offset=offset
                        )
                    finally:
                        conn.rollback()
        except DocumentNotFoundError as e:
            return self.lung_unavailable("scope", str(e))
        except ValueError as e:
            return self.lung_unavailable("malformed", str(e))
        _ = lung_wire
        return {
            "status": "ok",
            "versions": [
                {
                    "version": e.rev,
                    "updated_at": e.created_at,
                    **({"author": e.author} if e.author else {}),
                    **({"reason": e.message} if e.message else {}),
                }
                for e in entries
            ],
            "history": [
                {
                    "bank_id": e.bank_id,
                    "source": e.source,
                    "rev": e.rev,
                    "document_id": e.document_id,
                    "content_sha256": e.content_sha256,
                    "size_bytes": e.size_bytes,
                    "author": e.author,
                    "message": e.message,
                    "metadata": e.metadata,
                    "created_at": e.created_at,
                }
                for e in entries
            ],
            "retention": self._lung_retention(),
        }

def _embedding_dim(memory) -> int:
    """The dimension a bank made by this service has: PROSPECTA_EMBEDDING_DIM, else what the embedder makes."""
    dim = os.environ.get("PROSPECTA_EMBEDDING_DIM")
    return int(dim) if dim else len(memory._embed(["probe"])[0])


def _cited_hit(h) -> dict:
    """One recalled note as a lookup result: where and when it is from, why it matched."""
    md = h.metadata or {}
    return {"source": h.source, "created_on": h.created_on, "kind": md.get("kind") or h.kind,
            "record_id": md.get("record_id"), "revision": md.get("revision"),
            "project": md.get("project"), "match_kind": h.match_kind,
            "exact_snippet": h.exact_snippet, "relevance_score": h.relevance_score,
            "found_by": list(h.found_by) if h.found_by else None}


def _str(body: dict, key: str) -> str:
    v = body.get(key)
    if not isinstance(v, str) or not v:
        raise ApiError(400, f"{key} is required (string)")
    return v


def make_handler(service: Service, token: str | None):
    class Handler(BaseHTTPRequestHandler):
        server_version = "prospecta"

        def log_message(self, fmt, *args):
            logger.info("%s %s", self.address_string(), fmt % args)

        def _send(self, status: int, payload: dict):
            data = json.dumps(payload).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def _authorized(self) -> bool:
            if not token:
                return True
            got = self.headers.get("Authorization", "")
            return hmac.compare_digest(got.encode(), f"Bearer {token}".encode())

        def _handle(self, method: str):
            parts = urlsplit(self.path)
            try:
                if parts.path == "/healthz" and method == "GET":
                    return self._send(200, {"status": "ok"})
                if not self._authorized():
                    raise ApiError(401, "unauthorized")
                body: dict = {}
                if method == "POST":
                    n = int(self.headers.get("Content-Length") or 0)
                    if n > MAX_BODY and parts.path not in ("/retain", LUNG_PATH):
                        raise ApiError(413, "body too large")
                    try:
                        body = json.loads(self.rfile.read(n) or b"{}")
                    except ValueError:
                        raise ApiError(400, "body must be JSON") from None
                    if not isinstance(body, dict):
                        raise ApiError(400, "body must be a JSON object")
                route = (method, parts.path)
                if route == ("POST", "/lookup"):
                    return self._send(200, service.lookup(body))
                if route == ("POST", "/retain"):
                    return self._send(200, service.retain(body))
                if route == ("POST", LUNG_PATH):
                    return self._send(200, service.lung_memory(body))
                if route == ("POST", "/index"):
                    return self._send(200, service.index(body))
                if route == ("POST", "/remove"):
                    return self._send(200, service.remove(body))
                if route == ("POST", "/reconcile"):
                    return self._send(200, service.reconcile(body))
                if route == ("GET", "/banks"):
                    return self._send(200, service.list_banks())
                if route == ("POST", "/banks"):
                    return self._send(200, service.create_bank(body))
                if route == ("GET", "/banks/profile"):
                    q = parse_qs(parts.query, keep_blank_values=True)
                    raw_bank = q.get("bank", [None])[0]
                    return self._send(200, service.get_bank_profile(raw_bank))
                if route == ("POST", "/banks/profile"):
                    return self._send(200, service.set_bank_profile(body))
                if route == ("POST", "/dream"):
                    return self._send(200, service.dream(body))
                if route == ("GET", "/coverage"):
                    q = parse_qs(parts.query, keep_blank_values=True)
                    return self._send(200, service.coverage(
                        (q.get("kind") or [None])[0], (q.get("project") or [None])[0],
                        (q.get("bank") or [None])[0]))
                if route == ("POST", "/feedback"):
                    return self._send(200, service.feedback(body))
                if route == ("GET", "/accounting"):
                    q = parse_qs(parts.query, keep_blank_values=True)
                    raw_limit = (q.get("limit") or [None])[0]
                    if raw_limit is None:
                        limit = 50
                    else:
                        try:
                            limit = int(raw_limit)
                        except ValueError:
                            raise ApiError(400, "limit must be an integer 1..500") from None
                    return self._send(200, service.accounting(
                        (q.get("bank") or [None])[0], limit=limit))
                raise ApiError(404, "not found")
            except ApiError as e:
                if parts.path == LUNG_PATH and e.status == 400:     # lung reads one shape, always
                    return self._send(400, service.lung_unavailable("malformed"))
                self._send(e.status, {"error": e.message})
            except PoolTimeout as e:
                logger.warning("request waited too long for a database connection: %s", e)
                self._send(503, {"error": "database busy, try again"})
            except Exception:
                logger.exception("request failed")
                self._send(500, {"error": "internal error"})

        def do_GET(self):
            self._handle("GET")

        def do_POST(self):
            self._handle("POST")

    return Handler


class Server(ThreadingHTTPServer):
    """One thread per request; none of them keeps a database connection (they
    borrow from the shared pool). A deep accept backlog so a burst of clients
    queues in the kernel instead of being reset."""
    request_queue_size = 512
    daemon_threads = True


def build_service() -> tuple[Service, str | None]:
    """Construct Memory (migrated, bank ensured) and the source indexer from env."""
    from types import SimpleNamespace

    from prospecta.cli import _common
    from prospecta.db.migrate import run_migrations

    url = os.environ.get("DATABASE_URL")
    if not url:
        raise SystemExit("DATABASE_URL is required")
    bank = os.environ.get("PROSPECTA_BANK", "prospecta")
    run_migrations(url)          # shared mode: creates/checks the schema, nothing outside it
    memory = _common.make_memory(SimpleNamespace(database_url=url, bank=bank))
    if memory._embed is None:
        raise SystemExit("no embedder available; configure PROSPECTA_EMBEDDER")
    memory.create_bank(bank, embedding_dim=_embedding_dim(memory))
    cfg = SourceConfig.from_env()
    indexer = None
    if cfg is not None:
        indexer = SourceIndexer(memory, cfg)
        try:
            indexer.check_contract()
        except SourceContractError as e:
            raise SystemExit(f"source contract check failed: {e}") from e
    return Service(memory, indexer, zdr_attested=zdr_attested_from_env()), os.environ.get("PROSPECTA_SERVICE_TOKEN") or None


def _find_native_serve_bin() -> str | None:
    import shutil
    env_bin = os.environ.get("PROSPECTA_SERVE_BIN")
    if env_bin and os.path.isfile(env_bin) and os.access(env_bin, os.X_OK):
        return env_bin
    found = shutil.which("prospecta-serve")
    if found:
        return found
    local_bin = os.path.abspath(
        os.path.join(os.path.dirname(__file__), "..", "native", "build", "prospecta-serve")
    )
    if os.path.isfile(local_bin) and os.access(local_bin, os.X_OK):
        return local_bin
    return None


def main() -> int:
    if os.environ.get("PROSPECTA_LEGACY_PYTHON_SERVER", "0") != "1":
        native_bin = _find_native_serve_bin()
        if native_bin:
            os.execv(native_bin, [native_bin, *sys.argv[1:]])
    logging.basicConfig(level=logging.INFO)
    host = os.environ.get("PROSPECTA_SERVICE_HOST", "127.0.0.1")
    port = int(os.environ.get("PROSPECTA_SERVICE_PORT", "8080"))
    service, token = build_service()
    if host not in ("127.0.0.1", "localhost", "::1") and not token:
        print("refusing to listen on a non-loopback address without PROSPECTA_SERVICE_TOKEN",
              file=sys.stderr)
        return 2
    srv = Server((host, port), make_handler(service, token))
    logger.info("prospecta service on %s:%s", host, port)
    try:
        srv.serve_forever()
    finally:
        srv.server_close()
        service.memory.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
