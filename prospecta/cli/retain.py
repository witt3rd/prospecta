"""`prospecta retain CONTENT` — write a note as chunks."""
from __future__ import annotations

import sys
from pathlib import Path


def cmd_retain(args) -> int:
    from prospecta.cli import _common

    # Resolve content — @path indirection reads from disk.
    content = args.content
    if content.startswith("@"):
        body_path = Path(content[1:])
        try:
            content = body_path.read_text(encoding="utf-8")
        except OSError as e:
            print(f"error: failed to read {body_path}: {e}", file=sys.stderr)
            return 1

    # Parse tags
    tags = None
    if args.tags:
        tags = [t.strip() for t in args.tags.split(",") if t.strip()]

    try:
        memory = _common.make_memory(args)
    except SystemExit as e:
        return int(e.code) if isinstance(e.code, int) else 1

    try:
        document_id = memory.retain(
            content,
            source=args.source,
            path=args.path,
            tags=tags,
        )
    except PermissionError as e:
        print(f"error: {e}", file=sys.stderr)
        return 3
    except ValueError as e:
        msg = str(e)
        print(f"error: {msg}", file=sys.stderr)
        if "no such" in msg.lower():
            return 3
        return 4
    except Exception as e:
        print(f"error: retain failed: {e}", file=sys.stderr)
        return 2

    print(document_id)
    return 0
