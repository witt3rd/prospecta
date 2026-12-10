"""`prospecta eval`: score a bank's recall on a questions file, ablate its
Stage 2 (the rerank), and report cost and latency per stage, so a stage
earns its place (hybrid retrieval design 8.7 / 8.10).

questions.md format (one block per question; text before the first `##` is
ignored). The project's `### Qnnn` blocks with `class:` / `question:` / `gold:`
lines are also accepted (see docs/eval.md):

    ## Q001 | multinote
    What did Kelly say about the trip, and where did we stay?
    gold: kelly-trip.md, hotel.md
    gold2: kelly-trip.md
    answer: She said it was too expensive; we stayed at the Harbour Inn.

`## <id>` is required, ` | <class>` optional. `gold:` lists the note names
(documents.source; folder and `.md` are ignored when matching) that answer the
question; `gold2:` is an optional second, independently made gold. `answer:` is
optional and only used by the answer-correct judge. Every other line is the
question text.

Metrics, per gold: hit@1, hit@10, MRR (over the whole ranked pool), cover@10
(share of the gold notes inside the top 10). The ablation turns Stage 2 off; the
stage "earns" its place when that costs hit@10, hit@1 or MRR 0.03 or more on
either gold, or cover@10 0.03 or more on questions with two or more gold notes.
"""
from __future__ import annotations

import copy
import ctypes
import json
import sys
import time
from dataclasses import dataclass, field
from fractions import Fraction
from pathlib import Path
from typing import Any

from prospecta._template import render_prompt
from prospecta.stages import parse_json_object, read_recall_config

MARGIN = 0.03
TOP = 10
METRICS = ("hit1", "hit10", "mrr", "cover10")


def _load_core_ffi():
    try:
        from prospecta._core_ffi import load_core_library
        return load_core_library
    except ModuleNotFoundError:
        import importlib.util

        mod_path = Path(__file__).resolve().with_name("_core_ffi.py")
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.load_core_library


load_core_library = _load_core_ffi()

_INITIALIZED_LIBS: set[int] = set()
_LEAN_STR_SIZE_OFFSET = ctypes.sizeof(ctypes.c_size_t)
_LEAN_STR_DATA_OFFSET = ctypes.sizeof(ctypes.c_size_t) * 4


def _eval_lib() -> ctypes.CDLL:
    lib = load_core_library(auto_build=True, verify_abi=True)
    key = id(lib)
    if key not in _INITIALIZED_LIBS:
        lib.lean_mk_string_from_bytes.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        lib.lean_mk_string_from_bytes.restype = ctypes.c_void_p

        lib.lean_dec_ref_cold.argtypes = [ctypes.c_void_p]
        lib.lean_dec_ref_cold.restype = None

        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Eval.argtypes = [ctypes.c_uint8]
        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Eval.restype = ctypes.c_void_p

        res = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Eval(1)
        if not res:
            raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_Eval returned NULL")
        tag = ctypes.c_uint8.from_address(res + 7).value
        lib.lean_dec_ref_cold(res)
        if tag != 0:
            raise RuntimeError(f"initialize_ProspectaSpec_ProspectaSpec_FFI_Eval failed (tag={tag})")

        for sym in (
            "prospecta_lean_eval_norm_note_name",
            "prospecta_lean_eval_score_ranking",
            "prospecta_lean_eval_abstention_counts",
            "prospecta_lean_eval_summarize",
            "prospecta_lean_eval_parse_questions",
            "prospecta_lean_eval_ablation_verdict",
        ):
            fn = getattr(lib, sym)
            fn.argtypes = [ctypes.c_void_p]
            fn.restype = ctypes.c_void_p

        _INITIALIZED_LIBS.add(key)
    return lib


def _mk_lean_str(lib: ctypes.CDLL, value: str) -> int:
    raw = value.encode("utf-8")
    ptr = lib.lean_mk_string_from_bytes(raw, len(raw))
    if not ptr:
        raise RuntimeError("lean_mk_string_from_bytes returned NULL")
    return int(ptr)


def _read_and_dec_lean_str(lib: ctypes.CDLL, obj_ptr: int) -> str:
    if not obj_ptr:
        raise RuntimeError("Lean Eval FFI returned NULL string object")
    try:
        size = ctypes.c_size_t.from_address(obj_ptr + _LEAN_STR_SIZE_OFFSET).value
        return ctypes.string_at(obj_ptr + _LEAN_STR_DATA_OFFSET, size - 1).decode("utf-8")
    finally:
        lib.lean_dec_ref_cold(obj_ptr)


def _call_eval_str(sym: str, arg: str) -> dict[str, Any]:
    lib = _eval_lib()
    fn = getattr(lib, sym)
    out_obj = fn(_mk_lean_str(lib, arg))
    return json.loads(_read_and_dec_lean_str(lib, out_obj))


def _call_eval_json(sym: str, payload: dict[str, Any]) -> dict[str, Any]:
    resp = _call_eval_str(sym, json.dumps(payload))
    if not resp.get("ok"):
        raise ValueError(resp.get("error") or f"{sym} failed")
    return resp


def _rat(value: float | int | Fraction) -> dict[str, int]:
    f = Fraction(value).limit_denominator(10_000_000)
    return {"num": int(f.numerator), "den": int(f.denominator)}


def _rat_float(r: dict[str, Any]) -> float:
    return int(r["num"]) / int(r["den"])


def _encode_metric_score(sc: dict[str, Any]) -> dict[str, Any]:
    return {
        "hit1": _rat(sc["hit1"]),
        "hit10": _rat(sc["hit10"]),
        "mrr": _rat(sc["mrr"]),
        "cover10": _rat(sc["cover10"]),
        "first_rank": sc.get("first_rank"),
    }


def _encode_metric_summary(ms: dict[str, Any]) -> dict[str, Any]:
    return {
        "hit1": _rat(ms["hit1"]),
        "hit10": _rat(ms["hit10"]),
        "mrr": _rat(ms["mrr"]),
        "cover10": _rat(ms["cover10"]),
        "n": int(ms["n"]),
    }


def _decode_metric_summary(ms: dict[str, Any]) -> dict[str, Any]:
    return {m: _rat_float(ms[m]) for m in METRICS} | {"n": int(ms["n"])}


@dataclass(frozen=True)
class Question:
    id: str
    text: str
    gold: list[str]
    gold2: list[str] = field(default_factory=list)
    cls: str = ""
    answer: str | None = None


def _norm(name: str) -> str:
    resp = _call_eval_str("prospecta_lean_eval_norm_note_name", name)
    if not resp.get("ok"):
        raise ValueError(resp.get("error") or "prospecta_lean_eval_norm_note_name failed")
    return str(resp["norm"])


def parse_questions(text: str) -> list[Question]:
    resp = _call_eval_str("prospecta_lean_eval_parse_questions", text)
    if not resp.get("ok"):
        raise ValueError(resp.get("error") or "parse_questions failed")
    return [
        Question(
            id=q["id"],
            text=q["text"],
            gold=list(q["gold"]),
            gold2=list(q["gold2"]),
            cls=q["cls"],
            answer=q["answer"],
        )
        for q in resp["questions"]
    ]


def load_questions(path: str | Path) -> list[Question]:
    return parse_questions(Path(path).read_text(encoding="utf-8"))


# ---------------------------------------------------------------- scoring

def score_ranking(ranked: list[str], gold: list[str]) -> dict:
    """Metrics for one question and one gold; `ranked` are note names, best first."""
    resp = _call_eval_json("prospecta_lean_eval_score_ranking", {"ranked": ranked, "gold": gold})
    return {
        "hit1": _rat_float(resp["hit1"]),
        "hit10": _rat_float(resp["hit10"]),
        "mrr": _rat_float(resp["mrr"]),
        "cover10": _rat_float(resp["cover10"]),
        "first_rank": resp["first_rank"],
    }


def abstention_counts(rows: list[dict]) -> dict:
    """How often the library abstained (found nothing / said "not in memory") and how
    often that was wrong. Each row: `abstained` (bool) and `has_gold` (True: a gold
    note exists, so abstaining is a false abstain; False: nothing to find, so it is
    right; None: no ground truth, unjudged). The two numbers always come together;
    `false_abstain` is None only when no row has ground truth; with ground truth
    and no abstention it is 0."""
    norm_rows = [
        {
            "abstained": bool(r.get("abstained")),
            "has_gold": None if r.get("has_gold") is None else bool(r.get("has_gold")),
        }
        for r in rows
    ]
    resp = _call_eval_json("prospecta_lean_eval_abstention_counts", {"rows": norm_rows})
    return {
        "abstained": int(resp["abstained"]),
        "false_abstain": resp["false_abstain"],
        "ground_truth": int(resp["ground_truth"]),
    }


def format_abstention(c: dict) -> str:
    fa = "n/a" if c["false_abstain"] is None else str(c["false_abstain"])
    return f"abstained {c['abstained']}, false abstain {fa} (of {c['ground_truth']} questions with ground truth)"


def summarize(per_question: list[dict]) -> dict:
    """Aggregate per-question score rows ({gold, gold2?, n_gold, cls}) into means."""
    rows = [
        {
            "gold": _encode_metric_score(q["gold"]),
            "gold2": _encode_metric_score(q["gold2"]) if q.get("gold2") else None,
            "n_gold": int(q["n_gold"]),
            "cls": q.get("cls") or "",
            "abstained": bool(q.get("abstained")),
            "has_gold": None if q.get("has_gold") is None else bool(q.get("has_gold")),
        }
        for q in per_question
    ]
    resp = _call_eval_json("prospecta_lean_eval_summarize", {"per_question": rows})
    return {
        "n": int(resp["n"]),
        "abstention": resp["abstention"],
        "gold": _decode_metric_summary(resp["gold"]),
        "gold2": _decode_metric_summary(resp["gold2"]),
        "multinote_cover10": None if resp["multinote_cover10"] is None else _rat_float(resp["multinote_cover10"]),
        "by_class": {c: _decode_metric_summary(ms) for c, ms in resp["by_class"].items()},
    }


# ----------------------------------------------------------------- variants

def ablation_variants(channel_config: list[dict], recall_cfg: dict) -> list[dict]:
    """The runs to compare with the full config: Stage 2 (the rerank) off, when it is enabled.
    (`hybrid_chunk` is the one channel: without it nothing is retrieved.)"""
    variants: list[dict] = []
    if (recall_cfg.get("rerank") or {}).get("enabled"):
        st = copy.deepcopy(recall_cfg)
        st["rerank"]["enabled"] = False
        variants.append({"name": "-rerank", "kind": "stage_off", "target": "rerank",
                         "channels": channel_config, "stages": st})
    return variants


def verdict(full: dict, variant: dict, kind: str = "stage_off") -> dict:
    """Does the ablation cost at least MARGIN?"""
    payload = {
        "margin": _rat(MARGIN),
        "full": {
            "gold": _encode_metric_summary(full["gold"]),
            "gold2": _encode_metric_summary(full["gold2"]) if full.get("gold2") else None,
            "multinote_cover10": None if full.get("multinote_cover10") is None else _rat(full["multinote_cover10"]),
        },
        "variant": {
            "gold": _encode_metric_summary(variant["gold"]),
            "gold2": _encode_metric_summary(variant["gold2"]) if variant.get("gold2") else None,
            "multinote_cover10": None if variant.get("multinote_cover10") is None else _rat(variant["multinote_cover10"]),
        },
    }
    resp = _call_eval_json("prospecta_lean_eval_ablation_verdict", payload)
    return {
        "deltas": {k: _rat_float(v) for k, v in resp["deltas"].items()},
        "earns": bool(resp["earns"]),
        "because": list(resp["because"]),
    }


# ------------------------------------------------------------------ running

def _calls_by_stage(calls: list[dict]) -> dict:
    out: dict[str, dict] = {}
    for c in calls:
        s = out.setdefault(c["purpose"], {"n": 0, "latency_ms": 0, "cost_usd": 0.0,
                                           "tokens_in": 0, "tokens_out": 0})
        s["n"] += 1
        s["latency_ms"] += int(c.get("duration_ms") or 0)
        s["cost_usd"] += float(c.get("cost_usd") or 0.0)
        s["tokens_in"] += int(c.get("tokens_in") or 0)
        s["tokens_out"] += int(c.get("tokens_out") or 0)
    return out


def retrieve(memory, query: str, channel_config: list[dict], recall_cfg: dict,
             *, pool: int | None = None, rrf_k: int = 60, depth: str | None = None) -> tuple[list[str], dict]:
    """One recall under an explicit config (nothing is written to the bank).
    Returns (note names best first, {stage: {n, latency_ms, cost_usd, ...}})."""
    from prospecta._index import _search_channels
    len_all = sys.maxsize   # the whole score-selected pool is scored; a count only if asked
    stages: dict[str, dict] = {}
    t0 = time.monotonic()
    trace: list = []
    # the production path: Stage 1, then the rerank stage
    recalled = _search_channels(
        memory, query, memory.default_bank_id, channel_config, limit=len_all if pool is None else pool,
        metadata_filter=None, rrf_k=rrf_k, trace=trace, recall_cfg=recall_cfg or {},
        depth=depth)
    tr = trace[0]
    for c in tr["channels"]:
        stages[f"channel:{c['name']}"] = {
            "n": c["n"], "latency_ms": c["latency_ms"], "cost_usd": c["cost_usd"],
            "error": c["error"]}
    stages.update({f"stage:{k}": v for k, v in _calls_by_stage(tr.get("calls") or []).items()})
    if tr.get("fallback_reason"):
        stages["stage:fallback"] = {"n": 1, "reason": tr["fallback_reason"]}
    stages["total"] = {"latency_ms": int((time.monotonic() - t0) * 1000)}
    return [r.source for r in recalled], stages


def _add_stages(total: dict, one: dict) -> None:
    for name, s in one.items():
        t = total.setdefault(name, {"n": 0, "latency_ms": 0, "cost_usd": 0.0, "calls": 0})
        t["calls"] += 1
        t["n"] += s.get("n") or 0
        t["latency_ms"] += s.get("latency_ms") or 0
        t["cost_usd"] += s.get("cost_usd") or 0.0
        if s.get("error") or s.get("reason"):
            t["errors"] = t.get("errors", 0) + 1
            t.setdefault("last_error", str(s.get("error") or s.get("reason")))


def run_variant(memory, questions: list[Question], channel_config: list[dict],
                recall_cfg: dict, *, pool: int | None = None,
                depth: str | None = None) -> dict:
    per_q: list[dict] = []
    stages: dict[str, dict] = {}
    for q in questions:
        ranked, st = retrieve(memory, q.text, channel_config, recall_cfg, pool=pool, depth=depth)
        _add_stages(stages, st)
        row = {"id": q.id, "cls": q.cls, "n_gold": len(q.gold),
               "gold": score_ranking(ranked, q.gold), "top": ranked[:TOP],
               "abstained": not ranked, "has_gold": bool(q.gold) if q.gold else None}
        if q.gold2:
            row["gold2"] = score_ranking(ranked, q.gold2)
        per_q.append(row)
    n = max(len(questions), 1)
    for s in stages.values():
        s["mean_latency_ms"] = s["latency_ms"] / n
    return {"summary": summarize(per_q), "stages": stages, "questions": per_q}


def judge_answer(llm, question: str, expected: str, answer: str) -> tuple[bool, dict]:
    prompt = render_prompt("judge-answer", {
        "question": question, "expected": expected, "answer": answer})
    t0 = time.monotonic()
    out = llm([{"role": "user", "content": prompt}], json_mode=True)
    call = {"cost_usd": 0.0, "tokens_in": 0, "tokens_out": 0}
    if not isinstance(out, str):
        call.update(cost_usd=out.cost_usd or 0.0, tokens_in=out.tokens_in or 0,
                    tokens_out=out.tokens_out or 0)
        out = out.text
    call["latency_ms"] = int((time.monotonic() - t0) * 1000)
    return bool(parse_json_object(out).get("correct")), call


def run_synthesis(memory, questions: list[Question], *, judge: bool = False) -> dict:
    """`ask` (Mode 2B) on every question; with `judge`, answer-correct against `answer:`
    (questions without one are not judged)."""
    rows, correct, judged = [], 0, 0
    cost = {"judge_cost_usd": 0.0}
    lat = {"ask_ms": 0, "judge_ms": 0}
    for q in questions:
        t0 = time.monotonic()
        res = memory.ask(q.text)
        ms = int((time.monotonic() - t0) * 1000)
        lat["ask_ms"] += ms
        cited = [c["source"] for c in res.citations if c.get("known")]
        row = {"id": q.id, "synthesis": res.answer, "latency_ms": ms,
               "citations": cited,
               "unknown_citations": [str(c.get("n")) for c in res.citations if not c.get("known")],
               "cited_gold": bool({_norm(c) for c in cited} & {_norm(g) for g in q.gold})}
        if judge and q.answer:
            ok, call = judge_answer(memory._synth_llm or memory._llm, q.text, q.answer,
                                    res.answer)
            row["correct"] = ok
            judged += 1
            correct += ok
            cost["judge_cost_usd"] += call["cost_usd"]
            lat["judge_ms"] += call["latency_ms"]
        row["abstained"] = row["synthesis"].strip().lower().startswith("not in memory")
        row["has_gold"] = True if q.gold else None
        rows.append(row)
    n = max(len(rows), 1)
    return {
        "n": len(rows), "judged": judged, "answer_correct": correct,
        "synthesis_llm": "synth_llm" if memory._synth_llm else "general llm",
        "answer_correct_rate": (correct / judged) if judged else None,
        "cited_gold_rate": sum(r["cited_gold"] for r in rows) / n,
        "not_in_memory": sum(r["synthesis"].strip().lower().startswith("not in memory")
                             for r in rows),
        "false_abstain": abstention_counts(rows)["false_abstain"],
        **cost, **lat, "mean_ask_ms": lat["ask_ms"] / n,
        "questions": rows,
    }


def run_eval(memory, questions: list[Question], *, ablate: bool = False,
             synth: bool = False, judge: bool = False, pool: int | None = None,
             depth: str | None = None) -> dict:
    """Score the bank as configured; optionally ablate Stage 2 and `ask`. `depth` ('standard' |
    'deep'; None = the bank's recall_config.depth, else standard) sets the rerank
    pool cut; the report records the depth used."""
    from prospecta._scorecut import check_depth, pool_min_rel, resolve_depth
    check_depth(depth)
    with memory._pool.connection() as conn:
        from prospecta.channels import read_channel_config
        channel_config = read_channel_config(conn, memory.default_bank_id)
        recall_cfg = read_recall_config(conn, memory.default_bank_id)
    report: dict = {
        "bank": memory.default_bank_id, "n_questions": len(questions),
        "channel_config": channel_config, "recall_config": recall_cfg,
        "margin": MARGIN,
        "depth": resolve_depth(depth, recall_cfg),
        "rerank_min_rel": pool_min_rel(depth, recall_cfg),
    }
    full = run_variant(memory, questions, channel_config, recall_cfg, pool=pool, depth=depth)
    report["full"] = full
    if ablate:
        report["ablations"] = []
        for v in ablation_variants(channel_config, recall_cfg):
            res = run_variant(memory, questions, v["channels"], v["stages"], pool=pool, depth=depth)
            vd = verdict(full["summary"], res["summary"], v["kind"])
            report["ablations"].append({
                "name": v["name"], "kind": v["kind"], "target": v["target"],
                "summary": res["summary"], "stages": res["stages"], **vd})
    if synth:
        report["synthesis"] = run_synthesis(memory, questions, judge=judge)
    return report


# ------------------------------------------------------------------- report

def _fmt(s: dict) -> str:
    g, g2 = s["gold"], s["gold2"]
    out = (f"hit@1 {g['hit1']:.2f}  hit@10 {g['hit10']:.2f}  MRR {g['mrr']:.2f}  "
           f"cover@10 {g['cover10']:.2f}")
    if g2["n"]:
        out += (f"  | gold2 hit@1 {g2['hit1']:.2f}  hit@10 {g2['hit10']:.2f}  "
                f"MRR {g2['mrr']:.2f}")
    return out


def format_report(r: dict) -> str:
    L = [f"bank {r['bank']}: {r['n_questions']} questions"]
    for name, s in r["full"]["stages"].items():
        if name.startswith("channel:") and s.get("errors"):
            L.append(f"CHANNEL ERROR {name[8:]} x{s['errors']}: {s['last_error']}")
    L.append(f"cut: rerank pool >= {r.get('rerank_min_rel')} x best fused score "
             f"(depth: {r.get('depth', 'standard')})")
    L.append(f"full: {_fmt(r['full']['summary'])}")
    if r["full"]["summary"].get("abstention"):
        L.append("retrieval: " + format_abstention(r["full"]["summary"]["abstention"]))
    for c, s in r["full"]["summary"]["by_class"].items():
        L.append(f"  {c} (n={s['n']}): hit@1 {s['hit1']:.2f}  hit@10 {s['hit10']:.2f}  "
                 f"cover@10 {s['cover10']:.2f}")
    L.append("stages (mean per question):")
    for name, s in r["full"]["stages"].items():
        L.append(f"  {name:<28} {s['mean_latency_ms']:8.1f} ms  ${s['cost_usd'] / max(r['n_questions'], 1):.5f}"
                 + (f"  ERROR x{s['errors']}: {s['last_error']}" if s.get("errors") else ""))
    if r.get("ablations"):
        L.append(f"ablations (a stage earns its place when removing it costs >= {r['margin']}):")
        for a in r["ablations"]:
            tag = "EARNS" if a["earns"] else "does not earn"
            L.append(f"  {a['name']:<18} {_fmt(a['summary'])}  -> {tag}"
                     + (f" ({', '.join(a['because'])})" if a["because"] else ""))
    if r.get("synthesis"):
        s = r["synthesis"]
        L.append(f"ask: {s['n']} answered, cited a gold note {s['cited_gold_rate']:.2f}, "
                 f"'not in memory' {s['not_in_memory']} (false abstain "
                 f"{'n/a' if s['false_abstain'] is None else s['false_abstain']}), mean {s['mean_ask_ms']:.0f} ms "
                 f"({s['synthesis_llm']})")
        if s["judged"]:
            L.append(f"  answer-correct {s['answer_correct']}/{s['judged']} "
                     f"({s['answer_correct_rate']:.2f}), judge ${s['judge_cost_usd']:.4f}")
    return "\n".join(L)


def report_json(r: dict) -> str:
    return json.dumps(r, indent=2, default=str)
