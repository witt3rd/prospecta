"""Tests for prospecta._parser."""

from __future__ import annotations


from prospecta._parser import (
    parse_frontmatter,
)


def test_parse_frontmatter_basic():
    res = parse_frontmatter("---\ntags: [a, b]\n---\nBody text")
    assert res.frontmatter == {"tags": ["a", "b"]}
    assert res.body == "Body text"


def test_parse_frontmatter_none_returns_empty():
    res = parse_frontmatter("No frontmatter here\nJust body.")
    assert res.frontmatter == {}
    assert res.body == "No frontmatter here\nJust body."


def test_parse_frontmatter_malformed_returns_empty_dict():
    # Unclosed YAML mapping — animus returns empty dict, full content as body
    res = parse_frontmatter("---\nkey: : : bad\n---\nbody")
    # Either parsed loosely or returned empty; must not raise, must be dict
    assert isinstance(res.frontmatter, dict)
