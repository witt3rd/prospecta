"""Tier 1 tests for native/prospecta_serve_main.c, scripts/build_serve.sh, and deploy/Dockerfile.bare."""
from __future__ import annotations

import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

_REPO_ROOT = Path(__file__).resolve().parent.parent
_SERVE_MAIN_C = _REPO_ROOT / "native" / "prospecta_serve_main.c"
_BUILD_SERVE_SH = _REPO_ROOT / "scripts" / "build_serve.sh"
_DOCKERFILE_BARE = _REPO_ROOT / "deploy" / "Dockerfile.bare"

_LEAN_CANDIDATES = (
    Path.home() / ".local/share/mise/installs/github-leanprover-lean4/4.36.0/bin",
    Path("/home/dt/.local/share/mise/installs/github-leanprover-lean4/4.36.0/bin"),
    Path.home() / ".elan/toolchains/leanprover--lean4---4.36.0/bin",
)


def _find_c_compiler() -> str | None:
    for cand in ("/usr/bin/clang", "/usr/bin/gcc", "clang", "gcc", "cc"):
        found = shutil.which(cand)
        if found:
            return found
    return None


def _find_lean_bin() -> Path | None:
    lean_cmd = shutil.which("lean")
    if lean_cmd:
        resolved = Path(lean_cmd).resolve()
        if "/shims/" not in lean_cmd and resolved.name != "mise":
            return Path(lean_cmd).parent
    for cand in _LEAN_CANDIDATES:
        if (cand / "lean").is_file() and (cand / "lake").is_file():
            return cand
    return None


def _has_native_deps() -> bool:
    if _find_c_compiler() is None or _find_lean_bin() is None:
        return False
    has_pq = (
        Path("/usr/include/libpq-fe.h").is_file()
        or Path("/usr/include/postgresql/libpq-fe.h").is_file()
        or shutil.which("pg_config") is not None
    )
    has_curl = (
        Path("/usr/include/curl/curl.h").is_file()
        or shutil.which("curl-config") is not None
    )
    return has_pq and has_curl


class TestNativeServeBinaryArtifacts(unittest.TestCase):
    def test_required_files_exist(self) -> None:
        self.assertTrue(_SERVE_MAIN_C.is_file(), f"missing {_SERVE_MAIN_C}")
        self.assertTrue(_BUILD_SERVE_SH.is_file(), f"missing {_BUILD_SERVE_SH}")
        self.assertTrue(_DOCKERFILE_BARE.is_file(), f"missing {_DOCKERFILE_BARE}")

    def test_serve_main_and_build_script_wire_all_endpoints(self) -> None:
        serve_src = _SERVE_MAIN_C.read_text(encoding="utf-8")
        build_sh = _BUILD_SERVE_SH.read_text(encoding="utf-8")

        self.assertNotIn("handle_not_implemented", serve_src)
        self.assertIn("prospecta_ep_dream_feedback_register", serve_src)
        self.assertIn("prospecta_ep_retain_banks_register", serve_src)
        self.assertIn("prospecta_ep_lookup_register", serve_src)
        self.assertIn(".promote_fn = prospecta_promote_in_transaction", serve_src)
        self.assertIn("prospecta_pg_migrate_run", serve_src)

        for unit in (
            "pg_migrate.c",
            "pg_migrate_post.c",
            "ep_dream_feedback.c",
            "ep_retain_crypto.c",
            "ep_retain_db.c",
            "ep_banks.c",
            "ep_retain.c",
            "ep_lookup.c",
        ):
            self.assertIn(unit, build_sh, f"missing {unit} in scripts/build_serve.sh")

    def test_dockerfile_bare_has_zero_python_and_valid_structure(self) -> None:
        text = _DOCKERFILE_BARE.read_text(encoding="utf-8")
        non_comment = "\n".join(
            line for line in text.splitlines() if not line.lstrip().startswith("#")
        )
        # Must use multi-stage build with debian runtime and no Python base image or pip/python install.
        self.assertIn("AS builder", text)
        self.assertIn("AS runtime", text)
        self.assertNotRegex(non_comment, re.compile(r"^FROM\s+python:", re.MULTILINE | re.IGNORECASE))
        self.assertNotRegex(non_comment, re.compile(r"\b(python3?|pip3?|uv)\b", re.IGNORECASE))
        self.assertIn("scripts/build_core.sh", text)
        self.assertIn("scripts/build_serve.sh", text)
        self.assertIn("/usr/local/bin/prospecta-serve", text)
        self.assertIn('ENTRYPOINT ["/usr/local/bin/prospecta-serve"]', text)
        self.assertIn("/healthz", text)


@unittest.skipUnless(_has_native_deps(), "C23 compiler, Lean 4.35, libpq, and libcurl required")
class TestNativeServeBinaryBuild(unittest.TestCase):
    _tmpdir: tempfile.TemporaryDirectory[str]
    _bin_path: Path

    @classmethod
    def setUpClass(cls) -> None:
        cls._tmpdir = tempfile.TemporaryDirectory(prefix="prospecta_serve_bin_test_")
        tmp_dir = Path(cls._tmpdir.name)
        core_so = tmp_dir / "libprospecta_core.so"
        cls._bin_path = tmp_dir / "prospecta-serve"

        env = os.environ.copy()
        lean_bin = _find_lean_bin()
        if lean_bin is not None:
            env["PATH"] = f"{lean_bin}:{env.get('PATH', '')}"
        env["PROSPECTA_CORE_SO"] = str(core_so)

        # Build libprospecta_core.so and prospecta-serve into temp dir, verifying zero warnings.
        proc = subprocess.run(
            ["bash", str(_BUILD_SERVE_SH), str(cls._bin_path)],
            cwd=_REPO_ROOT,
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            cls._tmpdir.cleanup()
            raise AssertionError(
                f"build_serve.sh failed (exit {proc.returncode}):\n{proc.stderr}\n{proc.stdout}"
            )
        combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
        if "warning:" in combined.lower():
            cls._tmpdir.cleanup()
            raise AssertionError(f"Compiler emitted warnings:\n{combined}")

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmpdir.cleanup()

    def test_binary_size_and_ldd_zero_python(self) -> None:
        self.assertTrue(self._bin_path.is_file())
        size_bytes = self._bin_path.stat().st_size
        self.assertGreater(size_bytes, 0)
        # Includes generated core and static Lean runtime (~8 MiB on x86_64).
        self.assertLess(size_bytes, 16 * 1024 * 1024, f"unexpectedly large binary: {size_bytes} bytes")

        ldd = shutil.which("ldd")
        if ldd is not None:
            proc = subprocess.run([ldd, str(self._bin_path)], capture_output=True, text=True, check=True)
            out = proc.stdout
            self.assertNotIn("libpython", out.lower(), f"unexpected Python dependency in ldd:\n{out}")
            self.assertNotIn("python", out.lower(), f"unexpected Python reference in ldd:\n{out}")
            self.assertNotIn("libleanshared", out)
            self.assertNotIn("libprospecta_core.so", out)
            self.assertIn("libpq.so", out)
            self.assertIn("libcurl.so", out)

    def test_cli_flags_and_env_guards(self) -> None:
        help_proc = subprocess.run([str(self._bin_path), "--help"], capture_output=True, text=True, check=False)
        self.assertEqual(help_proc.returncode, 0, help_proc.stderr)
        self.assertIn("prospecta-serve", help_proc.stdout)
        self.assertIn("DATABASE_URL", help_proc.stdout)

        ver_proc = subprocess.run([str(self._bin_path), "--version"], capture_output=True, text=True, check=False)
        self.assertEqual(ver_proc.returncode, 0, ver_proc.stderr)
        self.assertIn("abi=1", ver_proc.stdout)
        self.assertIn("lean_ping=42", ver_proc.stdout)

        core_proc = subprocess.run([str(self._bin_path), "--check-core"], capture_output=True, text=True, check=False)
        self.assertEqual(core_proc.returncode, 0, core_proc.stderr)
        self.assertIn("ok abi=1", core_proc.stdout)
        self.assertIn("ping=42", core_proc.stdout)

        # Missing DATABASE_URL exits cleanly with status 2
        clean_env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin")}
        no_db = subprocess.run([str(self._bin_path)], env=clean_env, capture_output=True, text=True, check=False)
        self.assertEqual(no_db.returncode, 2)
        self.assertIn("DATABASE_URL", no_db.stderr)

        # Non-loopback bind without PROSPECTA_SERVICE_TOKEN is refused with status 2
        non_loop_env = {
            **clean_env,
            "DATABASE_URL": "postgresql://postgres@127.0.0.1:5432/postgres",
            "PROSPECTA_SERVICE_HOST": "0.0.0.0",
        }
        no_tok = subprocess.run([str(self._bin_path)], env=non_loop_env, capture_output=True, text=True, check=False)
        self.assertEqual(no_tok.returncode, 2)
        self.assertIn("PROSPECTA_SERVICE_TOKEN", no_tok.stderr)

        # Invalid PROSPECTA_EMBEDDING_DIM exits with status 2
        bad_dim_env = {
            **clean_env,
            "DATABASE_URL": "postgresql://postgres@127.0.0.1:5432/postgres",
            "PROSPECTA_EMBEDDING_DIM": "not-a-number",
        }
        bad_dim = subprocess.run([str(self._bin_path)], env=bad_dim_env, capture_output=True, text=True, check=False)
        self.assertEqual(bad_dim.returncode, 2)
        self.assertIn("PROSPECTA_EMBEDDING_DIM", bad_dim.stderr)

        # Verify all expected symbols from wired C23 modules are linked into the binary
        nm = shutil.which("nm")
        if nm is not None:
            nm_proc = subprocess.run([nm, "-u", str(self._bin_path)], capture_output=True, text=True, check=True)
            self.assertNotIn("prospecta_ep_handle_retain", nm_proc.stdout)
            self.assertNotIn("prospecta_ep_handle_lookup", nm_proc.stdout)
            self.assertNotIn("prospecta_pg_migrate_run", nm_proc.stdout)
