"""Standalone C23 compile + CLI Tier 1 test suite for prospecta-cli."""
from __future__ import annotations

import http.server
import json
import os
import shutil
import subprocess
import tempfile
import threading
import unittest
from pathlib import Path

_REPO_ROOT = Path(__file__).resolve().parent.parent
_NATIVE_DIR = _REPO_ROOT / "native"
_CLI_MAIN_C = _NATIVE_DIR / "prospecta_cli_main.c"
_CLI_HTTP_C = _NATIVE_DIR / "cli_http.c"
_CLI_HTTP_H = _NATIVE_DIR / "cli_http.h"
_CLI_MIGRATE_C = _NATIVE_DIR / "cli_migrate.c"
_CLI_MIGRATE_H = _NATIVE_DIR / "cli_migrate.h"
_BUILD_CLI_SH = _REPO_ROOT / "scripts" / "build_cli.sh"

_LEAN_CANDIDATES = (
    Path.home() / ".local/share/mise/installs/github-leanprover-lean4/4.36.0/bin",
    Path("/home/dt/.local/share/mise/installs/github-leanprover-lean4/4.36.0/bin"),
    Path.home() / ".elan/toolchains/leanprover--lean4---4.36.0/bin",
)


def _find_c_compiler() -> str | None:
    for cand in ("/usr/bin/clang", "/usr/bin/gcc", "clang", "gcc", "cc"):
        found = shutil.which(cand)
        if found is not None:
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


class _MockServeServer:
    """In-process mock of prospecta-serve HTTP endpoints for CLI Tier 1 tests."""

    def __init__(self, handler_fn):
        self.requests: list[dict] = []
        self._handler_fn = handler_fn
        outer = self

        class _Handler(http.server.BaseHTTPRequestHandler):
            def _handle(self, method: str) -> None:
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length) if length > 0 else b""
                body = json.loads(raw.decode("utf-8")) if raw else None
                req = {
                    "method": method,
                    "path": self.path,
                    "headers": {k.lower(): v for k, v in self.headers.items()},
                    "body": body,
                }
                outer.requests.append(req)
                status, payload = outer._handler_fn(req)
                body_bytes = (
                    payload.encode("utf-8")
                    if isinstance(payload, str)
                    else json.dumps(payload).encode("utf-8")
                )
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body_bytes)))
                self.end_headers()
                self.wfile.write(body_bytes)

            def do_GET(self) -> None:
                self._handle("GET")

            def do_POST(self) -> None:
                self._handle("POST")

            def log_message(self, format, *args) -> None:
                pass

        self._server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
        self.port = self._server.server_address[1]
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()

    @property
    def base_url(self) -> str:
        return f"http://127.0.0.1:{self.port}"

    def close(self) -> None:
        self._server.shutdown()
        self._server.server_close()
        self._thread.join(timeout=2.0)


class TestNativeCliArtifacts(unittest.TestCase):
    def test_required_sources_exist(self) -> None:
        for path in (_CLI_MAIN_C, _CLI_HTTP_C, _CLI_HTTP_H, _CLI_MIGRATE_C, _CLI_MIGRATE_H, _BUILD_CLI_SH):
            self.assertTrue(path.is_file(), f"missing {path}")


@unittest.skipUnless(_has_native_deps(), "C23 compiler, Lean 4.36, libpq, and libcurl required")
class TestNativeCliBinary(unittest.TestCase):
    _tmpdir: tempfile.TemporaryDirectory[str]
    _bin_path: Path

    @classmethod
    def setUpClass(cls) -> None:
        cls._tmpdir = tempfile.TemporaryDirectory(prefix="prospecta_cli_bin_test_")
        tmp_dir = Path(cls._tmpdir.name)
        core_so = tmp_dir / "libprospecta_core.so"
        cls._bin_path = tmp_dir / "prospecta-cli"

        env = os.environ.copy()
        lean_bin = _find_lean_bin()
        if lean_bin is not None:
            env["PATH"] = f"{lean_bin}:{env.get('PATH', '')}"
        env["PROSPECTA_CORE_SO"] = str(core_so)

        proc = subprocess.run(
            ["bash", str(_BUILD_CLI_SH), str(cls._bin_path)],
            cwd=_REPO_ROOT,
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            cls._tmpdir.cleanup()
            raise AssertionError(
                f"build_cli.sh failed (exit {proc.returncode}):\n{proc.stderr}\n{proc.stdout}"
            )
        combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
        if "warning:" in combined.lower():
            cls._tmpdir.cleanup()
            raise AssertionError(f"Compiler emitted warnings:\n{combined}")

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmpdir.cleanup()

    def _run_cli(self, *args: str, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
        run_env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin")}
        if env:
            run_env.update(env)
        return subprocess.run(
            [str(self._bin_path), *args],
            cwd=_REPO_ROOT,
            env=run_env,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_binary_size_and_ldd_zero_python(self) -> None:
        self.assertTrue(self._bin_path.is_file())
        size_bytes = self._bin_path.stat().st_size
        self.assertGreater(size_bytes, 0)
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

    def test_global_flags_and_unknown_command_or_option(self) -> None:
        help_proc = self._run_cli("--help")
        self.assertEqual(help_proc.returncode, 0, help_proc.stderr)
        self.assertIn("prospecta-cli", help_proc.stdout)
        self.assertIn("create-bank", help_proc.stdout)
        self.assertIn("retain", help_proc.stdout)

        ver_proc = self._run_cli("--version")
        self.assertEqual(ver_proc.returncode, 0, ver_proc.stderr)
        self.assertIn("abi=1", ver_proc.stdout)
        self.assertIn("lean_ping=42", ver_proc.stdout)

        core_proc = self._run_cli("--check-core")
        self.assertEqual(core_proc.returncode, 0, core_proc.stderr)
        self.assertIn("ok abi=1", core_proc.stdout)
        self.assertIn("ping=42", core_proc.stdout)

        no_cmd = self._run_cli()
        self.assertEqual(no_cmd.returncode, 2)
        self.assertIn("Usage: prospecta-cli", no_cmd.stderr)

        bad_opt = self._run_cli("--no-such-flag")
        self.assertEqual(bad_opt.returncode, 2)
        self.assertIn("unknown option", bad_opt.stderr)

        bad_cmd = self._run_cli("no-such-cmd")
        self.assertEqual(bad_cmd.returncode, 2)
        self.assertIn("unknown command", bad_cmd.stderr)

    def test_config_redacts_database_url_and_token(self) -> None:
        proc = self._run_cli(
            "--database-url",
            "postgresql://alice:super-secret-pw@db.example:5432/prospecta",
            "--schema",
            "custom_schema",
            "--bank",
            "alpha-bank",
            "--service-url",
            "http://127.0.0.1:9090",
            "--token",
            "tok-secret-123",
            "config",
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("postgresql://alice:****@db.example:5432/prospecta", proc.stdout)
        self.assertNotIn("super-secret-pw", proc.stdout)
        self.assertIn("schema:        custom_schema", proc.stdout)
        self.assertIn("bank:          alpha-bank", proc.stdout)
        self.assertIn("service_url:   http://127.0.0.1:9090", proc.stdout)
        self.assertIn("service_token: ****", proc.stdout)
        self.assertNotIn("tok-secret-123", proc.stdout)

        unset_proc = self._run_cli("config")
        self.assertEqual(unset_proc.returncode, 0, unset_proc.stderr)
        self.assertIn("database_url:  (unset)", unset_proc.stdout)
        self.assertIn("service_token: (unset)", unset_proc.stdout)

    def test_migrate_and_health_validation_without_live_pg(self) -> None:
        mig_no_db = self._run_cli("migrate")
        self.assertEqual(mig_no_db.returncode, 2)
        self.assertIn("DATABASE_URL", mig_no_db.stderr)

        mig_bad_schema = self._run_cli(
            "--database-url",
            "postgresql://postgres@127.0.0.1:5432/postgres",
            "--schema",
            "bad;schema",
            "migrate",
        )
        self.assertEqual(mig_bad_schema.returncode, 2)
        self.assertIn("invalid schema", mig_bad_schema.stderr)

        health_down = self._run_cli("health")
        self.assertEqual(health_down.returncode, 1)
        self.assertIn("PROSPECTA DOWN:", health_down.stdout)

        health_json = self._run_cli("health", "--json")
        self.assertEqual(health_json.returncode, 1)
        data = json.loads(health_json.stdout)
        self.assertFalse(data["ok"])
        self.assertFalse(data["database_ok"])
        self.assertFalse(data["embedder_ok"])

    def test_local_validation_errors(self) -> None:
        # Invalid bank id (Lean prospecta_source_is_valid_bank_id) -> exit 4
        bad_bank = self._run_cli("--bank", "../bad", "retain", "hello")
        self.assertEqual(bad_bank.returncode, 4)
        self.assertIn("invalid bank id", bad_bank.stderr)

        # Invalid embedding dim -> exit 4
        bad_dim = self._run_cli("create-bank", "--id", "good-bank", "--embedding-dim", "99999")
        self.assertEqual(bad_dim.returncode, 4)
        self.assertIn("1..4096", bad_dim.stderr)

        # Invalid profile -> exit 4
        bad_prof = self._run_cli("create-bank", "--id", "good-bank", "--embedding-dim", "384", "--profile", "bogus")
        self.assertEqual(bad_prof.returncode, 4)
        self.assertIn("invalid --profile", bad_prof.stderr)

        # Invalid profile-config JSON -> exit 4
        bad_cfg = self._run_cli("set-profile", "--profile-config", "[1,2]")
        self.assertEqual(bad_cfg.returncode, 4)
        self.assertIn("JSON object", bad_cfg.stderr)

        # set-profile with neither --profile nor --profile-config -> exit 4
        empty_sp = self._run_cli("set-profile")
        self.assertEqual(empty_sp.returncode, 4)

        # search with out-of-range limit or bad depth -> exit 4
        bad_lim = self._run_cli("search", "q", "--limit", "500")
        self.assertEqual(bad_lim.returncode, 4)
        bad_depth = self._run_cli("search", "q", "--depth", "shallow")
        self.assertEqual(bad_depth.returncode, 4)

        # dream with out-of-range threshold -> exit 4
        bad_cos = self._run_cli("dream", "--cosine-threshold", "1.5")
        self.assertEqual(bad_cos.returncode, 4)

    def test_http_commands_against_mock_server(self) -> None:
        def handler(req: dict) -> tuple[int, dict]:
            path = req["path"]
            method = req["method"]
            if req["headers"].get("authorization") != "Bearer tok-cli-1":
                return 401, {"error": "unauthorized"}
            if method == "POST" and path == "/banks":
                return 200, {"bank_id": req["body"]["bank_id"], "embedding_dim": req["body"]["embedding_dim"]}
            if method == "POST" and path == "/banks/profile":
                return 200, {"bank_id": req["body"]["bank_id"], "profile": req["body"].get("profile", "task_domain")}
            if method == "POST" and path == "/retain":
                return 200, {"document_id": "doc-42", "chunk_count": 2}
            if method == "POST" and path == "/lookup":
                return 200, {
                    "results": [
                        {"relevance_score": 0.9123, "source": "notes/a.md", "content": "alpha result"}
                    ]
                }
            if method == "POST" and path == "/dream":
                return 200, {
                    "dry_run": req["body"]["dry_run"],
                    "bank_id": req["body"]["bank"],
                    "profile": "task_domain",
                    "summary": {
                        "notes_scanned": 3,
                        "clusters_found": 1,
                        "total_proposals": 1,
                        "applied_total": 0,
                        "blocked": 0,
                    },
                    "proposals": [
                        {
                            "kind": "merge_near_duplicate",
                            "proposal_id": "p1",
                            "reason": "high similarity",
                            "applied": False,
                        }
                    ],
                }
            if method == "GET" and path == "/banks":
                return 200, {
                    "banks": [
                        {"bank_id": "prospecta", "embedding_dim": 384, "profile": "task_domain"}
                    ]
                }
            if method == "GET" and path == "/banks/profile?bank=test%20bank":
                return 200, {"bank_id": "test bank", "profile": "staging"}
            if method == "GET" and path == "/accounting?bank=prospecta":
                return 200, {
                    "accounting": {
                        "notes_tracked": 5,
                        "considered": 4,
                        "recalled": 3,
                        "used": 2,
                        "harmful": 0,
                        "by_status": {"unverified": 3, "verified": 2, "harmful": 0, "superseded": 0},
                        "review_candidates": [],
                    }
                }
            return 404, {"error": f"unexpected {method} {path}"}

        srv = _MockServeServer(handler)
        try:
            common = ["--service-url", srv.base_url, "--token", "tok-cli-1"]

            # 1. create-bank
            cb = self._run_cli(
                *common,
                "create-bank",
                "--id",
                "alpha-1",
                "--embedding-dim",
                "384",
                "--profile",
                "staging",
                "--mission",
                "verify cli",
                "--profile-config",
                '{"recall_allowed":true}',
            )
            self.assertEqual(cb.returncode, 0, cb.stderr)
            self.assertIn("Bank 'alpha-1' ready", cb.stdout)

            # 2. set-profile
            sp = self._run_cli(*common, "--bank", "alpha-1", "set-profile", "--profile", "lived_experience")
            self.assertEqual(sp.returncode, 0, sp.stderr)
            self.assertIn('"lived_experience"', sp.stdout)

            # 3. retain from @file with --tags and --create
            with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False) as tf:
                tf.write("hello from file")
                tf_path = tf.name
            try:
                rt = self._run_cli(
                    *common,
                    "--bank",
                    "alpha-1",
                    "retain",
                    f"@{tf_path}",
                    "--tags",
                    "tag1, tag2",
                    "--create",
                )
            finally:
                Path(tf_path).unlink(missing_ok=True)
            self.assertEqual(rt.returncode, 0, rt.stderr)
            self.assertEqual(rt.stdout.strip(), "doc-42")

            # 4. search (text + --json)
            sr = self._run_cli(
                *common,
                "--bank",
                "alpha-1",
                "search",
                "alpha query",
                "--limit",
                "5",
                "--depth",
                "deep",
                "--include-superseded",
            )
            self.assertEqual(sr.returncode, 0, sr.stderr)
            self.assertIn("score=0.9123", sr.stdout)
            self.assertIn("notes/a.md", sr.stdout)

            # 5. dream
            dr = self._run_cli(*common, "--bank", "alpha-1", "dream", "--no-include-harmful")
            self.assertEqual(dr.returncode, 0, dr.stderr)
            self.assertIn("dream [dry-run] bank=alpha-1", dr.stdout)
            self.assertIn("merge_near_duplicate", dr.stdout)

            # 6. stats (banks, --bank-only, --accounting)
            st_banks = self._run_cli(*common, "stats")
            self.assertEqual(st_banks.returncode, 0, st_banks.stderr)
            self.assertIn("prospecta", st_banks.stdout)

            st_acc = self._run_cli(*common, "stats", "--accounting")
            self.assertEqual(st_acc.returncode, 0, st_acc.stderr)
            self.assertIn("notes_tracked     5", st_acc.stdout)

            # Verify HTTP payloads sent by prospecta-cli
            retain_reqs = [r for r in srv.requests if r["path"] == "/retain"]
            self.assertEqual(len(retain_reqs), 1)
            self.assertEqual(retain_reqs[0]["body"]["content"], "hello from file")
            self.assertEqual(retain_reqs[0]["body"]["tags"], ["tag1", "tag2"])
            self.assertTrue(retain_reqs[0]["body"]["create"])

            search_reqs = [r for r in srv.requests if r["path"] == "/lookup"]
            self.assertEqual(len(search_reqs), 1)
            self.assertEqual(search_reqs[0]["body"]["questions"], ["alpha query"])
            self.assertEqual(search_reqs[0]["body"]["limit"], 5)
            self.assertEqual(search_reqs[0]["body"]["depth"], "deep")
            self.assertTrue(search_reqs[0]["body"]["include_superseded"])
        finally:
            srv.close()

    def test_http_error_exit_code_mapping(self) -> None:
        def handler(req: dict) -> tuple[int, dict]:
            if req["path"] == "/banks":
                return 403, {"error": "forbidden bank"}
            if req["path"] == "/lookup":
                return 400, {"detail": "bad lookup"}
            return 500, {"error": "internal failure"}

        srv = _MockServeServer(handler)
        try:
            common = ["--service-url", srv.base_url]
            r403 = self._run_cli(*common, "stats")
            self.assertEqual(r403.returncode, 3)
            self.assertIn("forbidden bank", r403.stderr)

            r400 = self._run_cli(*common, "search", "hello")
            self.assertEqual(r400.returncode, 4)
            self.assertIn("bad lookup", r400.stderr)

            r500 = self._run_cli(*common, "dream")
            self.assertEqual(r500.returncode, 2)
            self.assertIn("internal failure", r500.stderr)
        finally:
            srv.close()
