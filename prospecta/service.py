"""Exec shim for the bare-metal C23 prospecta-serve HTTP service."""
from __future__ import annotations

import os
import shutil
import sys


def _find_native_serve_bin() -> str | None:
    env_bin = os.environ.get("PROSPECTA_SERVE_BIN")
    if env_bin and os.path.isfile(env_bin) and os.access(env_bin, os.X_OK):
        return env_bin
    found = shutil.which("prospecta-serve")
    if found:
        return found
    local = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "native", "build", "prospecta-serve"))
    return local if os.path.isfile(local) and os.access(local, os.X_OK) else None


def main() -> int:
    native_bin = _find_native_serve_bin()
    if not native_bin:
        raise SystemExit("prospecta-serve not found; run scripts/build_serve.sh or set PROSPECTA_SERVE_BIN")
    os.execv(native_bin, [native_bin, *sys.argv[1:]])


if __name__ == "__main__":
    raise SystemExit(main())
