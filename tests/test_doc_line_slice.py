"""Tier 1 tests for Lean-verified versioned document line-range slicing (`slice_doc_lines`)."""
from __future__ import annotations

import pytest

from prospecta.docs_store import slice_doc_lines


def test_slice_doc_lines_full_roundtrip():
    text = "line1\nline2\nline3\n"
    res = slice_doc_lines(text)
    assert res == {
        "ok": True,
        "content": text,
        "total_lines": 3,
        "line_offset": 1,
        "lines_returned": 3,
        "truncated": False,
    }


def test_slice_doc_lines_offset_and_limit():
    text = "alpha\nbeta\ngamma\ndelta\n"
    res = slice_doc_lines(text, offset=2, limit=2)
    assert res["content"] == "beta\ngamma\n"
    assert res["total_lines"] == 4
    assert res["line_offset"] == 2
    assert res["lines_returned"] == 2
    assert res["truncated"] is True

    tail = slice_doc_lines(text, offset=4, limit=5)
    assert tail["content"] == "delta\n"
    assert tail["total_lines"] == 4
    assert tail["line_offset"] == 4
    assert tail["lines_returned"] == 1
    assert tail["truncated"] is False


def test_slice_doc_lines_lossless_pagination_no_trailing_newline():
    text = "one\ntwo\nthree\nfour"
    p1 = slice_doc_lines(text, offset=1, limit=2)
    p2 = slice_doc_lines(text, offset=3)
    assert p1["content"] + p2["content"] == text
    assert p1["truncated"] is True
    assert p2["truncated"] is False
    assert p1["lines_returned"] == 2
    assert p2["lines_returned"] == 2


def test_slice_doc_lines_empty_and_past_eof():
    empty = slice_doc_lines("")
    assert empty["content"] == ""
    assert empty["total_lines"] == 0
    assert empty["lines_returned"] == 0
    assert empty["truncated"] is False

    past = slice_doc_lines("a\nb\n", offset=10, limit=5)
    assert past["content"] == ""
    assert past["total_lines"] == 2
    assert past["line_offset"] == 10
    assert past["lines_returned"] == 0
    assert past["truncated"] is False


@pytest.mark.parametrize("bad_offset", [0, -1, True])
def test_slice_doc_lines_rejects_invalid_offset(bad_offset):
    with pytest.raises(ValueError, match="offset"):
        slice_doc_lines("a\nb\n", offset=bad_offset)


@pytest.mark.parametrize("bad_limit", [0, -3, False])
def test_slice_doc_lines_rejects_invalid_limit(bad_limit):
    with pytest.raises(ValueError, match="limit"):
        slice_doc_lines("a\nb\n", limit=bad_limit)
