from __future__ import annotations

import re
from dataclasses import dataclass, field

import yaml


@dataclass
class FrontmatterParsed:
    """Result of parsing YAML frontmatter from content."""

    frontmatter: dict
    body: str


def parse_frontmatter(content: str) -> FrontmatterParsed:
    """Extract YAML frontmatter from content.

    Works for markdown (--- delimited) and docstrings.

    Args:
        content: String content potentially containing YAML frontmatter.

    Returns:
        FrontmatterParsed with frontmatter dict and remaining body.
    """
    content = content.strip()

    if not content.startswith("---"):
        return FrontmatterParsed(frontmatter={}, body=content)

    # Find closing ---
    # Look for \n---\n or \n--- followed by end of string
    end_match = re.search(r"\n---\s*\n", content[3:])
    if not end_match:
        # Try end of content
        end_match = re.search(r"\n---\s*$", content[3:])
        if not end_match:
            return FrontmatterParsed(frontmatter={}, body=content)

    yaml_content = content[3 : end_match.start() + 3]
    remaining = content[end_match.end() + 3 :].lstrip("\n")

    try:
        frontmatter = yaml.safe_load(yaml_content) or {}
    except yaml.YAMLError:
        frontmatter = {}

    # Ensure frontmatter is a dict (could be string if malformed)
    if not isinstance(frontmatter, dict):
        frontmatter = {}

    return FrontmatterParsed(frontmatter=frontmatter, body=remaining)
