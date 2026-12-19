"""F4/F6/F10/F14: embedder dimensions, health mismatch, accounted LLM contract."""
from __future__ import annotations


from prospecta._llmutil import accepts_model, llm_call_record, llm_text
from prospecta.stages import LLMResult


def test_memory_importable_from_package():
    from prospecta import Memory
    from prospecta.memory import Memory as M2
    assert Memory is M2


def test_default_embedder_is_large_1536(monkeypatch):
    import litellm
    from prospecta.defaults import make_default_embedder
    monkeypatch.delenv("PROSPECTA_EMBED_MODEL", raising=False)
    monkeypatch.delenv("PROSPECTA_EMBED_DIM", raising=False)
    got = {}

    class R:
        data = [{"embedding": [0.0]}]
    monkeypatch.setattr(litellm, "embedding", lambda **kw: got.update(kw) or R())
    make_default_embedder()(["x"])
    assert got["model"] == "openai/text-embedding-3-large" and got["dimensions"] == 1536
    make_default_embedder(dimensions=3072)(["x"])
    assert got["dimensions"] == 3072


def _accounted(text):
    return lambda messages, **kw: LLMResult(text=text, model="m", cost_usd=0.5)


def test_every_llm_user_accepts_llmresult():
    """The query writer, `ask` and the judge read a reply through llm_text / llm_call_record: a bare
    string or an accounted LLMResult (tests/test_expand.py and tests/test_cited_evidence_modes.py run
    those callers end to end)."""
    out = _accounted("answer")([])
    assert llm_text(out) == "answer" and llm_text("bare") == "bare"
    rec = llm_call_record(out, purpose="ask_cited")
    assert rec["cost_usd"] == 0.5 and rec["model"] == "m" and rec["purpose"] == "ask_cited"
    assert llm_call_record("bare", purpose="p", model="x")["model"] == "x"


def test_accepts_model_reads_the_signature():
    assert accepts_model(lambda messages, *, json_mode=False, model=None: "")
    assert accepts_model(lambda messages, **kw: "")
    assert not accepts_model(lambda messages, *, json_mode=False: "")
