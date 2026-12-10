"""Mode 1 of docs/postgres-hybrid.md, the pure parts: automatic recall by query expansion.

A prompt (a chat message, or a task brief) is expanded by the query-writer model into N
structured searches (`SearchSpec`: a `query` for the semantic and stemmed retrievers and the
reranker, `terms` copied verbatim from the prompt for the exact retriever, and a period), the
searches run through Stage 1 and Stage 2 (prospecta/_expand_run.py), and their records merge into
one cited block. This module holds what needs no database: the writer's prompt and its defensive
parsing, the filter that keeps the writer's terms to names and identifiers, the verbatim-terms guard,
the stage 0 gate's default (Jev `needs_memory`) and the normalisation of an injected decision
callable, the exact retriever's query, the merge of the searches' records (near-copies collapse by
wording and by meaning) and the settings' resolution."""
from __future__ import annotations

import ctypes
import dataclasses
import json
import logging
import math
import os
import re
from datetime import date
from fractions import Fraction
from typing import Any, Callable, Mapping, Sequence

from prospecta._common_words import COMMON_WORDS
from prospecta._template import render_prompt
from prospecta._types import GateDecision, RecalledMemory, SearchSpec, TaskBrief
from prospecta.stages import NEAR_COPY_COSINE, NEAR_COPY_JACCARD

DEFAULT_QUERY_WRITER_MODEL = "openrouter/deepseek/deepseek-v4.1-flash-1017"
DEFAULT_MAX_SEARCHES = 20          # the hard maximum: a bad model output cannot explode the fan-out
DEFAULT_MAX_CONCURRENCY = 8        # Stage 1 searches at once (and never more than the pool has)
DEFAULT_DEADLINE_S = 7.0           # everything (gate, writer, searches, reranks) inside this
NEEDS_MEMORY_THRESHOLD = 0.5       # the plugin's contract: a noul at or above this is "yes"
FALLBACK_MIN_REL = 0.5             # no stage 2 for a search: its Stage 1 candidates scoring >= this x its best stay
WRITER_SHARE = 0.5                 # the writer's budget, as a share of the deadline
GATE_SHARE = 0.3                   # the gate's budget, as a share of the deadline
SEARCH_RESERVE = 0.25              # the searches always keep this share of the deadline after the writer
MIN_DATE = date(1990, 1, 1)        # a period the writer names must lie between this and a year ahead
TERM_MAX_CHARS = 200
VECTORS_TIMEOUT_S = 2.0            # reading the survivors' chunk vectors for the meaning collapse (one primary-key read)

logger = logging.getLogger("prospecta.expand")
_SPACES = re.compile(r"\s+")


def _load_core_ffi():
    try:
        from prospecta._core_ffi import load_core_library
        return load_core_library
    except ModuleNotFoundError:
        import importlib.util
        from pathlib import Path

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


def _expand_lib() -> ctypes.CDLL:
    lib = load_core_library(auto_build=True, verify_abi=True)
    key = id(lib)
    if key not in _INITIALIZED_LIBS:
        lib.lean_mk_string_from_bytes.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        lib.lean_mk_string_from_bytes.restype = ctypes.c_void_p

        lib.lean_dec_ref_cold.argtypes = [ctypes.c_void_p]
        lib.lean_dec_ref_cold.restype = None

        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Expand.argtypes = [ctypes.c_uint8]
        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Expand.restype = ctypes.c_void_p

        res = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_Expand(1)
        if not res:
            raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_Expand returned NULL")
        tag = ctypes.c_uint8.from_address(res + 7).value
        lib.lean_dec_ref_cold(res)
        if tag != 0:
            raise RuntimeError(f"initialize_ProspectaSpec_ProspectaSpec_FFI_Expand failed (tag={tag})")

        for sym in (
            "prospecta_lean_expand_clean_window",
            "prospecta_lean_expand_norm_term",
            "prospecta_lean_expand_guard_terms",
            "prospecta_lean_expand_normalize_decision",
            "prospecta_lean_expand_merge_records",
        ):
            fn = getattr(lib, sym)
            fn.argtypes = [ctypes.c_void_p]
            fn.restype = ctypes.c_void_p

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
        raise RuntimeError("Lean Expand FFI returned NULL string object")
    try:
        size = ctypes.c_size_t.from_address(obj + _LEAN_STR_SIZE_OFFSET).value
        raw = ctypes.string_at(obj + _LEAN_STR_DATA_OFFSET, size - 1)
        return raw.decode("utf-8")
    finally:
        lib.lean_dec_ref_cold(obj)


def _call_expand_json(fn_name: str, payload: dict[str, Any]) -> dict[str, Any]:
    lib = _expand_lib()
    fn = getattr(lib, fn_name)
    out_obj = fn(_mk_lean_str(lib, json.dumps(payload)))
    return json.loads(_read_and_dec_lean_str(lib, out_obj))


def _to_exact_rat(value: float | int) -> dict[str, int]:
    f = Fraction(value).limit_denominator(10_000_000)
    return {"num": int(f.numerator), "den": int(f.denominator)}


# ------------------------------------------------------------------ settings

def resolve_query_writer_model(call: str | None = None, bank: str | None = None) -> str:
    """The query-writer model: per-call, else the bank's recall_config.models.query_writer_model,
    else PROSPECTA_QUERY_WRITER_MODEL, else the default."""
    return (call or bank or os.environ.get("PROSPECTA_QUERY_WRITER_MODEL")
            or DEFAULT_QUERY_WRITER_MODEL)


def scope_first(items: list, project: str | None) -> list:
    """The notes of the task's own project first, then those without a project, then
    other projects' notes; each group keeps its relevance order."""
    if not project:
        return list(items)

    def group(item) -> int:
        p = (item.metadata or {}).get("project")
        return 0 if p == project else (1 if not p else 2)
    return sorted(items, key=group)


# ------------------------------------------------------------------ the writer's prompt

def brief_text(brief: TaskBrief) -> str:
    """The task brief as the writer reads it: title, project, ask, done criteria."""
    lines = [f"Title: {brief.title}"]
    if brief.project:
        lines.append(f"Project: {brief.project}")
    lines.append(f"Ask: {brief.ask}")
    if brief.done:
        lines.append(f"Done when: {brief.done}")
    return "\n".join(lines)


def count_words(text: str) -> int:
    return len(text.split())


def suggest_searches(kind: str, words: int, max_searches: int) -> int:
    """How many searches the prompt's size calls for (the writer is told this number, and the
    scaling rule): about 3 for a short chat message, more for a longer one, 8 and up for a task
    brief, never more than the hard maximum."""
    if kind == "task":
        target = max(8, min(20, words // 15))
    elif words <= 30:
        target = 3
    elif words <= 80:
        target = 5
    elif words <= 200:
        target = 8
    else:
        target = 12
    return max(1, min(target, max_searches))


def render_writer_prompt(text: str, *, kind: str, agent_last: str | None, max_searches: int,
                         today: date) -> str:
    """The writer's prompt (prompts/expand-searches.md): the rule for what a search is, its
    structured shape, the scaling rule and the maximum, then the prompt itself."""
    words = count_words(text)
    return render_prompt("expand-searches", {
        "kind": kind, "prompt": text, "agent_last": (agent_last or "").strip() or None,
        "max_searches": max_searches, "words": words, "today": today.isoformat(),
        "target": suggest_searches(kind, words, max_searches)})


# ------------------------------------------------------------------ parsing the writer's reply

def _clean_text(v: Any) -> str:
    return _SPACES.sub(" ", v).strip() if isinstance(v, str) else ""


def clean_window(date_from: Any, date_to: Any, today: date) -> tuple[str | None, str | None]:
    """A period the writer named, as ISO dates, or (None, None): each date real, between
    MIN_DATE and a year ahead, and from <= to (a window that fails any of that is no window:
    a wrong window would hide the notes, a missing one only widens the search).

    Implemented in Lean 4.35 (`ProspectaSpec.FFI.Expand.leanExpandCleanWindow`)."""
    resp = _call_expand_json(
        "prospecta_lean_expand_clean_window",
        {
            "date_from": date_from if isinstance(date_from, str) else None,
            "date_to": date_to if isinstance(date_to, str) else None,
            "today": today.isoformat(),
        },
    )
    if not resp.get("ok"):
        raise RuntimeError(resp.get("error") or "prospecta_lean_expand_clean_window failed")
    return resp.get("date_from"), resp.get("date_to")


def _terms_of(v: Any) -> tuple[str, ...]:
    raw = [v] if isinstance(v, str) else (v if isinstance(v, list) else [])
    out: list[str] = []
    seen: set[str] = set()
    for t in raw:
        t = _clean_text(t)
        if t and len(t) <= TERM_MAX_CHARS and _norm(t) not in seen:
            seen.add(_norm(t))
            out.append(t)
    return tuple(out)


def _entries_of(text: str) -> list | None:
    """The writer's list of searches in its reply: the first JSON value in `text` that is an
    object with a `searches` (or `queries`) list, or a list of objects / strings itself."""
    dec = json.JSONDecoder()
    pos = 0
    while (m := re.search(r"[{\[]", text[pos:])) is not None:
        i = pos + m.start()
        try:
            v, _ = dec.raw_decode(text, i)
        except ValueError:
            pos = i + 1
            continue
        if isinstance(v, dict):
            for key in ("searches", "queries"):
                if isinstance(v.get(key), list):
                    return v[key]
        elif isinstance(v, list) and any(isinstance(x, (dict, str)) for x in v):
            return v
        pos = i + 1
    return None


@dataclasses.dataclass
class ParsedReply:
    """What parse_writer_reply made of the writer's reply: its searches (terms already filtered),
    `why` (None, or why the reply gave no search at all), the terms the filter dropped as common
    words, and how many searches it dropped for holding nothing else (no query, no term left).
    `searches` empty with `why` None means the writer wrote searches and every one was dropped."""

    searches: list[SearchSpec]
    why: str | None
    dropped_terms: list[str] = dataclasses.field(default_factory=list)
    dropped_searches: int = 0


def parse_writer_reply(raw: str, today: date, prompt: "str | TermContext | None" = None) -> ParsedReply:
    """The writer's reply as searches. Defensive: prose and code fences around the JSON are
    tolerated, a bare array stands for {"searches": [...]}, an entry that is a plain string is a
    query, an entry without a query takes its terms as the query, an entry with neither is skipped,
    dates the writer got wrong are dropped (clean_window), duplicates are dropped. The reply is
    never trusted for its size: the caller applies the maximum.

    With `prompt` (the text the writer expanded) the terms are FILTERED as well (`keep_term`): a term
    that is a plain English word, and was not quoted in the prompt, is dropped; a search left with
    neither query nor terms is dropped."""
    entries = _entries_of(raw) if isinstance(raw, str) else None
    if entries is None:
        has_json = isinstance(raw, str) and re.search(r"[{\[]", raw) is not None
        return ParsedReply([], "the reply's JSON has no 'searches' list" if has_json
                           else "the reply is not usable JSON")
    ctx = None if prompt is None else (prompt if isinstance(prompt, TermContext) else term_context(prompt))
    specs: list[SearchSpec] = []
    seen: set[tuple] = set()
    dropped: list[str] = []
    dropped_searches = 0
    for e in entries:
        if isinstance(e, str):
            e = {"query": e}
        if not isinstance(e, dict):
            continue
        asked = _terms_of(e.get("terms"))
        terms = asked if ctx is None else tuple(t for t in asked if keep_term(t, ctx))
        dropped.extend(t for t in asked if t not in terms)
        query = _clean_text(e.get("query")) or " ".join(t.strip('"') for t in terms)
        if not query:
            dropped_searches += 1 if asked and not terms else 0
            continue
        df, dt = clean_window(e.get("date_from"), e.get("date_to"), today)
        key = (query.lower(), tuple(_norm(t) for t in terms), df, dt)
        if key in seen:
            continue
        seen.add(key)
        specs.append(SearchSpec(query=query, terms=terms, date_from=df, date_to=dt))
    why = None if specs or dropped_searches else "the reply holds no usable search"
    return ParsedReply(specs, why, dropped, dropped_searches)


def parse_searches(raw: str, today: date) -> tuple[list[SearchSpec], str | None]:
    """(the searches, None) from the writer's reply, or ([], why not): parse_writer_reply without
    the term filter."""
    parsed = parse_writer_reply(raw, today)
    return parsed.searches, parsed.why


# ------------------------------------------------------------------ plain words

_APOSTROPHE_TAIL = {"s", "t", "ll", "re", "ve", "d", "m"}
_SUFFIXES = (("ies", "y"), ("es", ""), ("s", ""), ("ed", ""), ("ed", "e"), ("d", ""), ("ing", ""),
             ("ing", "e"), ("ly", ""), ("er", ""), ("ers", ""), ("ness", ""), ("ment", ""), ("ments", ""))


def is_plain_word(token: str) -> bool:
    """True for a plain English word (any case): a word of the embedded list of common words
    (prospecta/_common_words.py), or its plural, past, -ing, -ly or agent form, or a contraction of
    one. Names, identifiers, versions, paths, words with digits or underscores, and words the list
    does not hold (rarer words, product names, jargon) are not plain."""
    w = token.lower().replace("\u2019", "'")
    if "'" in w:
        head, *tail = w.split("'")
        if not tail or any(t not in _APOSTROPHE_TAIL for t in tail):
            return False
        w = head[:-1] if head.endswith("n") and tail == ["t"] and head[:-1] in COMMON_WORDS else head
    if not w or not w.isascii() or not w.isalpha():
        return False
    if w in COMMON_WORDS:
        return True
    return any(w.endswith(suf) and len(w) - len(suf) >= 3 and w[:-len(suf)] + rep in COMMON_WORDS
               for suf, rep in _SUFFIXES)


# ------------------------------------------------------------------ the verbatim-terms guard and the term filter

_QUOTED = re.compile(r'["\u201c]([^"\u201d\n]{1,%d})["\u201d]' % TERM_MAX_CHARS)
_TOKEN_STRIP = ".,;:!?()[]{}<>'\"\u201c\u201d\u2018\u2019`*"
_TERM_STRIP = "()[]{}<>'\"\u201c\u201d\u2018\u2019`*,;:!?"          # not the dots and slashes a path starts with
_ORDINAL = re.compile(r"\d+(?:st|nd|rd|th|am|pm|s|k|x|ms|h|d|w|m)", re.IGNORECASE)
_PATHLIKE = re.compile(r"[~.]?/?[\w.\-]+(?:[/\\][\w.\-]+)+/?")
_DOTTED = re.compile(r"[A-Za-z0-9_\-]+(?:\.[A-Za-z0-9_\-]+)+")
_CAMEL = re.compile(r"[A-Za-z]*[a-z][A-Z][A-Za-z0-9]*")
_FLAG = re.compile(r"--[A-Za-z][\w\-]*")
_HYPHENATED = re.compile(r"[A-Za-z0-9]+(?:-[A-Za-z0-9]+)+")
# what may stand before a word on its line and still leave it at the start of a sentence: a markdown
# heading, bullet, quote or list number
_LINE_START = re.compile(r"\s*(?:#{1,6}|[-*+>\u2022]+|\d{1,3}[.)])?\s*(?:\*\*|__)?")
_SLASH_WORDS = {"and/or", "either/or", "yes/no", "he/she", "his/her", "him/her", "w/o", "n/a", "i/o"}
_CAPS_SKIP = {
    "i", "i'm", "i'll", "i've", "i'd", "the", "a", "an", "and", "but", "or", "so", "if", "when", "what",
    "where", "why", "how", "who", "which", "that", "this", "these", "those", "there", "then", "now",
    "do", "does", "did", "can", "could", "would", "should", "will", "please", "also", "is", "are", "was",
    "were", "it", "its", "we", "you", "he", "she", "they", "my", "our", "your", "yes", "no", "ok", "okay",
    "thanks", "thank", "hi", "hello", "hey", "january", "february", "march", "april", "may", "june", "july",
    "august", "september", "october", "november", "december", "monday", "tuesday", "wednesday", "thursday",
    "friday", "saturday", "sunday", "am", "pm",
}


def _is_identifier(tok: str) -> bool:
    if len(tok) < 2 or _ORDINAL.fullmatch(tok):
        return False
    has_alpha = any(c.isalpha() for c in tok)
    has_digit = any(c.isdigit() for c in tok)
    if has_alpha and has_digit:
        return True                                           # v1.14, 0x80070005, ABC-123, 3f9a1c7e2b
    if _FLAG.fullmatch(tok):
        return True
    if "_" in tok and has_alpha:
        return True                                           # PROSPECTA_DB_POOL_MAX
    if _CAMEL.fullmatch(tok) and has_alpha:
        return True                                           # HybridChunks, jevScore
    if tok.lower() in _SLASH_WORDS:
        return False
    if _PATHLIKE.fullmatch(tok) and has_alpha:
        return any(len(p) >= 2 for p in re.split(r"[/\\]", tok))   # src/main.rs, docs/exact-tsv.md
    if _DOTTED.fullmatch(tok) and has_alpha:
        parts = tok.split(".")
        return len(parts) >= 2 and max(len(p) for p in parts) >= 2 and not all(
            len(p) == 1 for p in parts)                       # config.yaml, main.rs (not e.g. / i.e.)
    return False


@dataclasses.dataclass(frozen=True)
class _Scan:
    quoted: tuple[str, ...]        # the "quoted phrases", as written
    identifiers: tuple[str, ...]
    names: tuple[str, ...]         # runs of capitalised words


def _scan(text: str) -> _Scan:
    """The quoted phrases, identifiers and capitalised names of `text`, each once, in order of
    appearance. A capitalised word is a name unless it stands at the start of a sentence or a line
    (alone), is a function word, a month or a weekday, or is written in capitals and is a plain
    English word (IMPORTANT, SILENT, DELIVERY: emphasis, not a name); a run of capitalised plain words
    that the text also writes in lower case (`Session`, `session`) is emphasis too."""
    seen: set[str] = set()

    def once(items: list[str]) -> tuple[str, ...]:
        out = []
        for it in items:
            key = _norm(it)
            if key and key not in seen:
                seen.add(key)
                out.append(it)
        return tuple(out)

    quoted = once([m.group(1).strip() for m in _QUOTED.finditer(text) if m.group(1).strip()])
    rest = _QUOTED.sub(" ", text)
    cleaned = []
    for m in re.finditer(r"\S+", rest):
        raw, start = m.group(), m.start()
        before = rest[:start].rstrip()
        line_prefix = rest[rest.rfind("\n", 0, start) + 1:start]
        sentence_start = (not before or before[-1] in ".!?:" or "\n" in rest[len(before):start]
                          or _LINE_START.fullmatch(line_prefix) is not None)
        cleaned.append((raw.strip(_TOKEN_STRIP), sentence_start, raw))
    identifiers = once([tok for tok, _, _ in cleaned if _is_identifier(tok)])
    lower = set(re.findall(r"\b[a-z]+\b", rest))        # the words the text also writes in lower case

    def common_use(word: str) -> bool:
        """A plain word the text also writes in lower case: its capital is emphasis or a heading, not a name."""
        w = re.sub(r"'s$", "", word.lower())
        return is_plain_word(w) and (w in lower or w + "s" in lower or w + "es" in lower
                                     or (w.endswith("s") and w[:-1] in lower))

    names: list[str] = []
    run: list[str] = []
    run_starts_sentence = False

    def flush() -> None:
        if (len(run) >= 2 or (run and not run_starts_sentence)) and not all(common_use(w) for w in run):
            names.append(" ".join(run))
        run.clear()

    for tok, sentence_start, raw in cleaned:
        name = (tok[:1].isupper() and tok.lower() not in _CAPS_SKIP and len(tok) >= 2
                and not _is_identifier(tok) and tok.replace("'", "").replace("-", "").isalpha()
                and not (tok.isupper() and is_plain_word(tok)))
        if name:
            if not run:
                run_starts_sentence = sentence_start
            elif sentence_start:
                flush()
                run_starts_sentence = True
            run.append(tok)
            if raw[-1:] in ".,;:!?)":
                flush()
        else:
            flush()
    flush()
    return _Scan(quoted, identifiers, once(names))


def verbatim_terms(text: str) -> list[str]:
    """The names, identifiers and "quoted phrases" of `text`, as written, in this order: every
    "quoted phrase" (kept in its double quotes), then identifiers (versions, error codes, file
    names, flags, snake_case and camelCase words, paths), then capitalised names (a run of
    capitalised words is one name: `Dan Maycock`; one at the start of a sentence counts only as
    part of such a run; months, weekdays and function words never count, nor does an all-caps
    plain word such as IMPORTANT or SILENT unless it is quoted). What the exact retriever must be
    able to find, whatever the writer did to it."""
    scan = _scan(text)
    return [f'"{q}"' for q in scan.quoted] + list(scan.identifiers) + list(scan.names)


@dataclasses.dataclass(frozen=True)
class TermContext:
    """What the term filter needs to know of the prompt: its "quoted phrases" and the words it
    writes with a capital letter inside a sentence (names)."""

    quoted: frozenset[str]
    name_words: frozenset[str]


def term_context(prompt_text: str) -> TermContext:
    scan = _scan(prompt_text or "")
    words = {w.lower() for run in scan.names for w in run.split()}
    return TermContext(frozenset(_norm(q) for q in scan.quoted),
                       frozenset(words | {re.sub(r"'s$", "", w) for w in words}))


def _token_ok(tok: str, ctx: TermContext) -> bool:
    tok = tok.strip(_TERM_STRIP).rstrip(".")
    if not tok:
        return False
    if any(c.isdigit() for c in tok):                        # versions, error codes, hashes, ports, years
        return not _ORDINAL.fullmatch(tok) and not (tok.isdigit() and len(tok) <= 2)
    if _is_identifier(tok) or _HYPHENATED.fullmatch(tok):    # snake_case, camelCase, flags, paths, files, a-b
        return True
    if "/" in tok or "\\" in tok:                            # a path the identifier test did not take (/a/b/c)
        parts = [p for p in re.split(r"[/\\]", tok) if p]
        return (tok.lower() not in _SLASH_WORDS and len(parts) >= 1
                and (tok[0] in "/~." or any(not is_plain_word(p) for p in parts)))
    if tok.lower() in ctx.name_words:                        # capitalised mid-sentence in the prompt
        return True
    return len(tok) >= 2 and not is_plain_word(tok)          # a word the list does not hold: a name, jargon


def keep_term(term: str, prompt: "str | TermContext") -> bool:
    """Whether a term the writer wrote stays: only proper names, identifiers, versions, paths, error
    codes and "quoted phrases" do. Kept: a phrase the prompt quotes; a token with a digit (not an
    ordinal or a time), an underscore, a dot, a slash, a hyphen inside a word, camelCase or a flag;
    a word the prompt writes with a capital letter inside a sentence; any word that is not a plain
    English word. Dropped: a plain English word (session, report, cron, IMPORTANT), alone or in a
    phrase of plain words, however it is written, unless the prompt quoted it. A phrase stays when
    one of its words qualifies (`the Maycock survey`)."""
    ctx = prompt if isinstance(prompt, TermContext) else term_context(prompt)
    inner = _SPACES.sub(" ", term.strip().strip('"\u201c\u201d').strip())
    if not inner:
        return False
    return _norm(inner) in ctx.quoted or any(_token_ok(tok, ctx) for tok in inner.split())


def _norm(term: str) -> str:
    """Normalize a verbatim term for comparison (`ProspectaSpec.FFI.Expand.leanExpandNormTerm`)."""
    lib = _expand_lib()
    out_obj = lib.prospecta_lean_expand_norm_term(_mk_lean_str(lib, term))
    resp = json.loads(_read_and_dec_lean_str(lib, out_obj))
    if not resp.get("ok"):
        raise RuntimeError(resp.get("error") or "prospecta_lean_expand_norm_term failed")
    return resp["norm"]


def guard_terms(searches: list[SearchSpec], prompt_text: str) -> tuple[list[SearchSpec], list[str]]:
    """The verbatim-terms guard: every "quoted phrase", identifier or capitalised name of the
    prompt that no search carries in its terms is put into the FIRST search's terms (as written
    in the prompt). Returns (the searches, the terms put back). A term counts as carried when
    its text is inside some search's terms, ignoring case, quotes and spacing. Common words never
    come back (verbatim_terms has none) and neither do the all-caps words of instructions.

    Implemented in Lean 4.35 (`ProspectaSpec.FFI.Expand.leanExpandGuardTerms`)."""
    if not searches:
        return searches, []
    resp = _call_expand_json(
        "prospecta_lean_expand_guard_terms",
        {
            "searches": [
                {
                    "query": s.query,
                    "terms": list(s.terms),
                    "date_from": s.date_from,
                    "date_to": s.date_to,
                }
                for s in searches
            ],
            "verbatim_terms": verbatim_terms(prompt_text),
        },
    )
    if not resp.get("ok"):
        raise RuntimeError(resp.get("error") or "prospecta_lean_expand_guard_terms failed")
    out_searches = [
        SearchSpec(
            query=s["query"],
            terms=tuple(s["terms"]),
            date_from=s["date_from"],
            date_to=s["date_to"],
        )
        for s in resp["searches"]
    ]
    return out_searches, list(resp["put_back"])


def exact_query(terms: Sequence[str]) -> str | None:
    """What the exact retriever reads for a search's terms (websearch syntax over the 'simple'
    configuration): each term as written, a multi-word one as an adjacent phrase, all OR-ed so a
    note holding ANY term is a candidate. None when there is no term (the exact retriever then
    reads the search's query, as it does for any Stage 1 question)."""
    parts: list[str] = []
    for t in terms:
        t = t.strip()
        inner = t[1:-1] if len(t) >= 2 and t[0] == '"' and t[-1] == '"' else t
        inner = _SPACES.sub(" ", inner.replace('"', " ")).strip().lstrip("-").strip()
        if not inner or inner.lower() == "or":
            continue
        parts.append(f'"{inner}"' if " " in inner else inner)
    return " OR ".join(parts) or None


def apply_maximum(searches: list[SearchSpec], max_searches: int) -> tuple[list[SearchSpec], int | None]:
    """(the searches cut to the hard maximum, how many the writer wrote when it was cut)."""
    if len(searches) <= max_searches:
        return searches, None
    return searches[:max_searches], len(searches)


# ------------------------------------------------------------------ the stage 0 gate

NEEDS_MEMORY_QUESTION = {
    "type": "noul",
    "instructions": ("To respond to `new_lines`, does the agent need something that is NOT in "
                     "`agent_last` or `new_lines`: an earlier decision or note, a document, an earlier "
                     "conversation, earlier work, or what is known of the person? An "
                     "acknowledgement, a go-ahead, a greeting, and a question about the live state of "
                     "something that has to be read from a live tool, need nothing from memory."),
    "criteria": {"true": "Something it needs is outside what it has.",
                 "false": "What it has is enough, or nothing is asked, or the answer is live state."},
}


def needs_memory_request(model: str, prompt: str, agent_last: str | None) -> dict:
    """The System One request of the default gate: one `noul` question, `needs_memory`."""
    return {"model": model,
            "state": {"agent": "an assistant of one person",
                      "turn": "a message from the person in a chat with the agent",
                      "agent_last": (agent_last or "").strip()
                      or "(none: this is the first message of the conversation)",
                      "new_lines": [f"The person (to you): {prompt}"],
                      "in_view": "the agent's last answer is in agent_last; no notes, open work or "
                                 "decisions are in view"},
            "questions": {"needs_memory": NEEDS_MEMORY_QUESTION}}


def jev_gate(transport: Callable[[dict, float], dict], model: str, timeout: float):
    """The default stage 0 decision: the decision model (Jev, System One) answers `needs_memory`
    as a noul in 0..1. Returns a callable (prompt, agent_last) -> GateDecision; it raises on a
    provider or reply error (the caller then goes on without the gate)."""
    def decide(prompt: str, agent_last: str | None) -> GateDecision:
        resp = transport(needs_memory_request(model, prompt, agent_last), timeout)
        answers = resp.get("answers") if isinstance(resp, dict) else None
        a = answers.get("needs_memory") if isinstance(answers, dict) else None
        v = a.get("noul") if isinstance(a, dict) else None
        if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v) or not 0 <= v <= 1:
            raise ValueError("the decision model's answer is not a needs_memory noul in 0..1")
        u = resp.get("usage") or {}
        return GateDecision(needs_memory=float(v), model=resp.get("model") or model,
                            tokens_in=u.get("input_tokens"), tokens_out=u.get("output_tokens"),
                            cost_usd=u.get("cost"))
    return decide


def normalize_decision(out: Any) -> GateDecision:
    """An injected decision callable's return value as a GateDecision: a GateDecision, a number
    (needs_memory in 0..1), a bool (needs memory or not), or a mapping with `needs_memory` (and
    optionally skip / reason / model / cost_usd). Anything else is an error (the caller goes on
    without the gate).

    Implemented in Lean 4.35 (`ProspectaSpec.FFI.Expand.leanExpandNormalizeDecision`)."""
    if isinstance(out, GateDecision):
        return out
    if isinstance(out, bool):
        payload: dict[str, Any] = {"kind": "bool", "value": out}
    elif isinstance(out, (int, float)):
        is_finite = math.isfinite(out)
        payload = {
            "kind": "num",
            "value": _to_exact_rat(out) if is_finite else {"num": 0, "den": 1},
            "is_finite": is_finite,
        }
    elif isinstance(out, Mapping):
        nm = out.get("needs_memory")
        is_num = isinstance(nm, (int, float)) and not isinstance(nm, bool) and math.isfinite(nm)
        cost = out.get("cost_usd")
        cost_rat = (
            _to_exact_rat(cost)
            if isinstance(cost, (int, float)) and not isinstance(cost, bool) and math.isfinite(cost)
            else None
        )
        payload = {
            "kind": "mapping",
            "is_num": is_num,
            "needs_memory": _to_exact_rat(nm) if is_num else None,
            "skip": bool(out.get("skip", False)),
            "reason": out.get("reason") if isinstance(out.get("reason"), str) else None,
            "model": out.get("model") if isinstance(out.get("model"), str) else None,
            "tokens_in": out.get("tokens_in") if isinstance(out.get("tokens_in"), int) and not isinstance(out.get("tokens_in"), bool) else None,
            "tokens_out": out.get("tokens_out") if isinstance(out.get("tokens_out"), int) and not isinstance(out.get("tokens_out"), bool) else None,
            "cost_usd": cost_rat,
        }
    else:
        payload = {"kind": "invalid", "invalid_kind": type(out).__name__}

    resp = _call_expand_json("prospecta_lean_expand_normalize_decision", payload)
    if not resp.get("ok"):
        raise ValueError(
            resp.get("error")
            or f"a gate decision must be a GateDecision, a number in 0..1, a bool or a mapping "
               f"with needs_memory, not {type(out).__name__}"
        )
    d = resp["decision"]
    cost_usd = d.get("cost_usd")
    return GateDecision(
        needs_memory=d["needs_memory"]["num"] / d["needs_memory"]["den"],
        skip=bool(d.get("skip", False)),
        reason=d.get("reason"),
        model=d.get("model"),
        tokens_in=d.get("tokens_in"),
        tokens_out=d.get("tokens_out"),
        cost_usd=None if cost_usd is None else cost_usd["num"] / cost_usd["den"],
    )


# ------------------------------------------------------------------ the merge

def resolve_near_copy_cosine(call: float | None = None, bank: float | None = None) -> float:
    """The cosine similarity at or above which two notes collapse into one by meaning: per-call, else
    the bank's recall_config.expansion.near_copy_cosine, else PROSPECTA_NEAR_COPY_COSINE, else the
    default (stages.NEAR_COPY_COSINE). A number in (0, 1]; a bad per-call or bank value is an error,
    a bad environment value is ignored (and logged) so that a typo there never stops a recall."""
    def check(v: Any, name: str) -> float:
        if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v) or not 0 < v <= 1:
            raise ValueError(f"{name} must be a number in (0, 1]")
        return float(v)
    if call is not None:
        return check(call, "near_copy_cosine")
    if bank is not None:
        return check(bank, "recall_config.expansion.near_copy_cosine")
    raw = os.environ.get("PROSPECTA_NEAR_COPY_COSINE", "").strip()
    if raw:
        try:
            return check(float(raw), "PROSPECTA_NEAR_COPY_COSINE")
        except ValueError:
            logger.warning("PROSPECTA_NEAR_COPY_COSINE=%r is not a number in (0, 1]: using %s", raw,
                           NEAR_COPY_COSINE)
    return NEAR_COPY_COSINE


def _quantize_vector(vec: Sequence[float]) -> list[int] | None:
    vals: list[float] = []
    for x in vec:
        if isinstance(x, bool) or not isinstance(x, (int, float)) or not math.isfinite(x):
            return None
        vals.append(float(x))
    if not vals:
        return []
    max_abs = max(abs(x) for x in vals)
    if max_abs == 0.0:
        return [0] * len(vals)
    scale = 1_000_000.0 / max_abs
    return [int(round(x * scale)) for x in vals]


def _quantize_vectors_map(known: Mapping[str, Sequence[float]]) -> dict[str, list[int]]:
    out: dict[str, list[int]] = {}
    for k, vec in known.items():
        q = _quantize_vector(vec)
        if q is not None:
            out[str(k)] = q
    return out


def _pick_winning_item(candidates: list[RecalledMemory], target_rat: dict[str, int]) -> RecalledMemory:
    target_num = int(target_rat["num"])
    target_den = int(target_rat["den"])
    matching = []
    for it in candidates:
        s = float(it.relevance_score if it.relevance_score is not None else it.score)
        r = _to_exact_rat(s)
        if r["num"] * target_den == target_num * r["den"]:
            matching.append(it)
    if not matching:
        return candidates[0]
    for it in matching:
        if it.exact_snippet:
            return it
    return matching[0]


def merge_records(per_search: Mapping[int, Sequence[RecalledMemory]], *,
                  near_copy_jaccard: float = NEAR_COPY_JACCARD,
                  vectors: "Callable[[list[str]], Mapping[str, Sequence[float]]] | Mapping[str, Sequence[float]] | None" = None,
                  near_copy_cosine: float | None = None) -> list[RecalledMemory]:
    """Merge the searches' records (`per_search`: search number -> its records). One record once: a
    note found by several searches keeps its best score (and that search's chunk and snippet; on a
    tie the copy with an exact-match snippet), and `found_by` lists every search that found it.
    Near-copies collapse into the best-scored one, which also takes the searches that found the
    copies and lists the records that collapsed into it (`collapsed_ids`, `collapsed_sources`):
    first by wording (distinct notes whose text is over `near_copy_jaccard` alike), then, when
    `vectors` is given, by meaning (a record whose chunk embedding has a cosine similarity of
    `near_copy_cosine` or more, default NEAR_COPY_COSINE, to a record kept before it, which is
    always the better scored; see stages.deduplicate_by_meaning). `vectors` is chunk id
    (RecalledMemory.item_id) -> embedding, or a callable that returns it for the chunk ids it is
    given: those of the records the wording collapse kept, and only when there are two or more. A
    record whose vector is missing stays as it is. Ordered by score, best first; nothing is cut by
    count.

    Implemented in Lean 4.35 (`ProspectaSpec.FFI.Expand.leanExpandMergeRecords`)."""
    if not per_search:
        return []
    candidates: dict[str, list[RecalledMemory]] = {}
    lean_per_search: dict[str, list[dict[str, Any]]] = {}
    for n in sorted(per_search):
        items = per_search[n]
        lean_items: list[dict[str, Any]] = []
        for it in items:
            candidates.setdefault(it.document_id, []).append(it)
            lean_items.append({
                "document_id": it.document_id,
                "item_id": it.item_id,
                "source": it.source,
                "original_chunk": it.original_chunk,
                "score": _to_exact_rat(float(it.score)),
                "relevance_score": (
                    None if it.relevance_score is None else _to_exact_rat(float(it.relevance_score))
                ),
                "has_exact_snippet": bool(it.exact_snippet),
            })
        lean_per_search[str(int(n))] = lean_items

    jaccard_rat = _to_exact_rat(float(near_copy_jaccard))
    cosine_rat = _to_exact_rat(float(NEAR_COPY_COSINE if near_copy_cosine is None else near_copy_cosine))

    def _call_merge(vec_map: dict[str, list[int]] | None) -> list[dict[str, Any]]:
        resp = _call_expand_json(
            "prospecta_lean_expand_merge_records",
            {
                "per_search": lean_per_search,
                "near_copy_jaccard": jaccard_rat,
                "vectors": vec_map,
                "near_copy_cosine": cosine_rat,
            },
        )
        if not resp.get("ok"):
            raise RuntimeError(resp.get("error") or "prospecta_lean_expand_merge_records failed")
        return resp["records"]

    if vectors is None:
        records = _call_merge(None)
    elif callable(vectors):
        records = _call_merge(None)
        if len(records) >= 2:
            ids = [
                _pick_winning_item(candidates[r["document_id"]], r["relevance_score"]).item_id
                for r in records
            ]
            known = vectors([x for x in ids if x])
            records = _call_merge(_quantize_vectors_map(known))
    else:
        records = _call_merge(_quantize_vectors_map(vectors))

    out: list[RecalledMemory] = []
    for r in records:
        winning = _pick_winning_item(candidates[r["document_id"]], r["relevance_score"])
        score = r["relevance_score"]["num"] / r["relevance_score"]["den"]
        extra: dict[str, Any] = {}
        if r["collapsed_ids"]:
            extra = {
                "collapsed_ids": tuple(r["collapsed_ids"]),
                "collapsed_sources": tuple(r["collapsed_sources"]),
            }
        out.append(
            dataclasses.replace(
                winning,
                relevance_score=score,
                found_by=tuple(r["found_by"]),
                **extra,
            )
        )
    return out
