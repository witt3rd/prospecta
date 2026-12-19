"""T15 — full CLI surface tests.

Each test that needs a Memory monkeypatches `_common.make_memory` to return
the fixture-built Memory rather than constructing one from env + LLM/embed
defaults (T23 not shipped). This exercises the CLI body in-process and keeps
tests fast.
"""
from __future__ import annotations


import pytest


def test_cli_help(capsys):
    """`prospecta --help` lists all subcommands."""
    from prospecta.cli.__main__ import main

    with pytest.raises(SystemExit) as exc:
        main(["--help"])
    assert exc.value.code == 0
    out = capsys.readouterr().out
    for sub in [
        "sweep",
    ]:
        assert sub in out


def test_cli_sweep_once(
    memory_with_bank_and_mock_llm, tmp_corpus, capsys, monkeypatch
):
    from prospecta.cli import _common
    from prospecta.cli.__main__ import main

    mem = memory_with_bank_and_mock_llm
    monkeypatch.setattr(_common, "make_memory", lambda args: mem)
    rc = main(["sweep", str(tmp_corpus), "--once"])
    assert rc == 0
    out = capsys.readouterr().out
    assert "files_indexed" in out or "indexed" in out.lower()


def test_resolve_embedder_default_is_litellm(monkeypatch):
    """Unset PROSPECTA_EMBEDDER routes to the LiteLLM default factory."""
    from prospecta.cli import _common

    monkeypatch.delenv("PROSPECTA_EMBEDDER", raising=False)
    sentinel = object()

    import prospecta.defaults as defaults
    monkeypatch.setattr(
        defaults, "make_default_embedder", lambda **kw: sentinel, raising=False
    )
    assert _common._resolve_embedder() is sentinel


def test_resolve_embedder_litellm_explicit(monkeypatch):
    from prospecta.cli import _common

    monkeypatch.setenv("PROSPECTA_EMBEDDER", "litellm")
    sentinel = object()
    import prospecta.defaults as defaults
    monkeypatch.setattr(
        defaults, "make_default_embedder", lambda **kw: sentinel, raising=False
    )
    assert _common._resolve_embedder() is sentinel


def test_resolve_embedder_sentence_transformers(monkeypatch):
    """PROSPECTA_EMBEDDER=sentence-transformers routes to the offline factory
    with the model from PROSPECTA_EMBED_MODEL (default all-MiniLM-L6-v2)."""
    from prospecta.cli import _common

    monkeypatch.setenv("PROSPECTA_EMBEDDER", "sentence-transformers")
    monkeypatch.delenv("PROSPECTA_EMBED_MODEL", raising=False)

    captured = {}
    sentinel = object()

    import prospecta.embed as embed_mod

    def fake_st(model_name="all-MiniLM-L6-v2"):
        captured["model"] = model_name
        return sentinel

    monkeypatch.setattr(embed_mod, "sentence_transformers", fake_st)
    result = _common._resolve_embedder()
    assert result is sentinel
    assert captured["model"] == "all-MiniLM-L6-v2"


def test_resolve_embedder_st_alias_and_custom_model(monkeypatch):
    from prospecta.cli import _common

    monkeypatch.setenv("PROSPECTA_EMBEDDER", "st")
    monkeypatch.setenv("PROSPECTA_EMBED_MODEL", "BAAI/bge-small-en-v1.5")

    captured = {}
    import prospecta.embed as embed_mod

    def fake_st(model_name="all-MiniLM-L6-v2"):
        captured["model"] = model_name
        return object()

    monkeypatch.setattr(embed_mod, "sentence_transformers", fake_st)
    _common._resolve_embedder()
    assert captured["model"] == "BAAI/bge-small-en-v1.5"


def test_resolve_embedder_unknown_errors(monkeypatch, capsys):
    """Unknown PROSPECTA_EMBEDDER fails loud (no silent fallback) — a
    wrong-embedder mismatch corrupts a bank's vector space."""
    from prospecta.cli import _common

    monkeypatch.setenv("PROSPECTA_EMBEDDER", "magic-beans")
    with pytest.raises(SystemExit) as exc:
        _common._resolve_embedder()
    assert exc.value.code == 1
    err = capsys.readouterr().err
    assert "magic-beans" in err
    assert "sentence-transformers" in err


def test_resolve_embedder_unknown_lists_st_alias(monkeypatch, capsys):
    """The unknown-value error advertises the `st` alias (matches the docs)."""
    from prospecta.cli import _common

    monkeypatch.setenv("PROSPECTA_EMBEDDER", "nope")
    with pytest.raises(SystemExit):
        _common._resolve_embedder()
    assert "st" in capsys.readouterr().err


def test_resolve_embedder_st_missing_extra_fails_loud(monkeypatch, capsys):
    """An EXPLICIT sentence-transformers selection whose extra isn't installed
    fails loud with the factory's install hint — not a swallowed ImportError
    that devolves into a confusing downstream RuntimeError (issue #2 review)."""
    from prospecta.cli import _common

    monkeypatch.setenv("PROSPECTA_EMBEDDER", "sentence-transformers")

    import prospecta.embed as embed_mod

    def boom(model_name="all-MiniLM-L6-v2"):
        raise ImportError(
            "prospecta.embed.sentence_transformers requires the "
            "sentence-transformers library. Install with: "
            "pip install 'prospecta[embed-sentence-transformers]'"
        )

    monkeypatch.setattr(embed_mod, "sentence_transformers", boom)
    with pytest.raises(SystemExit) as exc:
        _common._resolve_embedder()
    assert exc.value.code == 1
    err = capsys.readouterr().err
    assert "embed-sentence-transformers" in err


def test_make_memory_st_missing_extra_propagates_systemexit(monkeypatch):
    """make_memory does NOT swallow the explicit-offline-missing SystemExit —
    its ImportError guard only catches the litellm-default soft-fail path."""
    from prospecta.cli import _common

    monkeypatch.setenv("PROSPECTA_EMBEDDER", "st")

    import prospecta.embed as embed_mod

    def boom(model_name="all-MiniLM-L6-v2"):
        raise ImportError("install with: pip install 'prospecta[embed-sentence-transformers]'")

    monkeypatch.setattr(embed_mod, "sentence_transformers", boom)

    class _Args:
        database_url = "postgres://u:p@localhost/db"
        bank = "default"

    with pytest.raises(SystemExit) as exc:
        _common.make_memory(_Args())
    assert exc.value.code == 1


def test_eval_rejects_invalid_depth():
    from prospecta.cli.__main__ import main

    with pytest.raises(SystemExit):
        main(["eval", "q.md", "--depth", "shallow"])
