"""Use the product's pinned compiler resolver for test-only builds as well."""
from functools import cache
from pathlib import Path
import shutil
import subprocess


@cache
def lean_bin() -> Path | None:
    root = Path(__file__).resolve().parents[1]
    if Path('/etc/vbm/no-build-host').exists():
        return None
    result = subprocess.run(['bash', str(root / 'scripts/lean_bin.sh')], text=True, capture_output=True)
    return Path(result.stdout.strip()) if result.returncode == 0 else None


def toolchain_available() -> bool:
    return lean_bin() is not None and any(shutil.which(c) for c in ('clang', 'gcc', 'leanc'))
