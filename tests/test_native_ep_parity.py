"""Tier-1 tests for C23 prospecta-serve full HTTP route parity (native/ep_parity.c)."""

from __future__ import annotations

import json
import os
import shutil
import socket
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
NATIVE = ROOT / "native"
CORE_SO = NATIVE / "build" / "libprospecta_core.so"


def _pick_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def _http_req(port: int, method: str, path: str, body: dict | None = None) -> tuple[int, dict]:
    url = f"http://127.0.0.1:{port}{path}"
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(
        url,
        data=data,
        method=method,
        headers={"Content-Type": "application/json"} if data is not None else {},
    )
    try:
        with urllib.request.urlopen(req, timeout=5) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read().decode("utf-8"))


def test_native_epoch_archive_and_retraction(fresh_db, tmp_path):
    import hashlib
    import psycopg

    binary = tmp_path / 'prospecta-serve'
    subprocess.run(['bash', 'scripts/build_serve.sh', str(binary)], cwd=ROOT, check=True)
    with psycopg.connect(fresh_db, autocommit=True) as db:
        db.execute("INSERT INTO banks(bank_id, embedding_dim) VALUES ('trial', 3), ('other', 3)")
        proc = subprocess.Popen([binary], stderr=subprocess.PIPE, text=True, env={
            'DATABASE_URL': fresh_db, 'PROSPECTA_SKIP_MIGRATE': '1', 'PROSPECTA_BANK': 'trial',
            'PROSPECTA_SERVICE_PORT': '0', 'PROSPECTA_SERVICE_HOST': '127.0.0.1',
            'PROSPECTA_QUERYABLE_MEMORY': '1',
        })
        try:
            assert 'embedder disabled' in proc.stderr.readline()
            port = int(proc.stderr.readline().rsplit(':', 1)[1])
            ref = dict(agent_id='agent-1', session_id='sess-1', epoch_seq=0)
            payload = dict(**ref, turns=[
                dict(role='user', turn_index=0, content='Check status'),
                dict(role='assistant', turn_index=1, content='All green')],
                provenance_refs=[dict(source_key='report', content_hash='fixture')])
            for _ in range(2):
                status, saved = _http_req(port, 'POST', '/epochs/put', payload)
                assert status == 200
            assert db.execute('SELECT count(*) FROM skeletal_epochs').fetchone() == (1,)
            db.execute("INSERT INTO retracted_sources(bank_id,source_key) VALUES ('other','report')")
            status, result = _http_req(port, 'POST', '/epochs/get', ref)
            assert status == 200
            text = result['epoch']['skeletal_text']
            assert '[user#0] Check status' in text and '[assistant#1] All green' in text
            assert hashlib.sha256(text.encode()).hexdigest() == saved['content_sha256']
            db.execute("INSERT INTO retracted_sources(bank_id,source_key) VALUES ('trial','report')")
            assert _http_req(port, 'POST', '/epochs/get', ref)[0] == 404
        finally:
            proc.terminate()
            proc.wait(timeout=10)


def _build_parity_harness(out_bin: Path) -> None:
    cc = shutil.which("clang") or shutil.which("gcc")
    assert cc, "C compiler required"
    if not CORE_SO.exists():
        subprocess.run(["bash", str(ROOT / "scripts" / "build_core.sh")], check=True, cwd=str(ROOT))

    harness_c = out_bin.with_suffix(".c")
    harness_c.write_text(
        r"""
#include "ep_parity.h"
#include "http_server.h"
#include "prospecta_core.h"
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    uint16_t port = (uint16_t)atoi(argv[1]);
    if (prospecta_core_init() != 0) return 1;
    prospecta_http_server_config_t cfg = {
        .host = "127.0.0.1",
        .port = port,
        .read_timeout_ms = 5000,
    };
    prospecta_http_server_t *srv = prospecta_http_server_create(&cfg);
    if (!srv) return 1;
    prospecta_ep_lookup_ctx_t lctx = {.pool = NULL, .default_bank_id = "prospecta"};
    prospecta_ep_parity_ctx_t pctx = {.pool = NULL, .default_bank_id = "prospecta", .lookup_ctx = &lctx};
    if (prospecta_ep_parity_register(srv, &pctx) != 0) return 1;
    fprintf(stderr, "READY\n");
    fflush(stderr);
    int rc = prospecta_http_server_run(srv);
    prospecta_http_server_destroy(srv);
    return rc;
}
"""
    )

    pg_inc = []
    if Path("/usr/include/postgresql").is_dir() and not Path("/usr/include/libpq-fe.h").exists():
        pg_inc = ["-I/usr/include/postgresql"]

    lean_rpath = []
    for cand in (
        Path.home() / ".local/share/mise/installs/github-leanprover-lean4/4.36.0/lib/lean",
        Path("/home/dt/.local/share/mise/installs/github-leanprover-lean4/4.36.0/lib/lean"),
    ):
        if cand.is_dir():
            lean_rpath = [f"-Wl,-rpath,{cand}"]
            break

    cmd = [
        cc,
        "-std=c23",
        "-O2",
        "-Wall",
        "-Wextra",
        "-Werror",
        "-I",
        str(NATIVE),
        *pg_inc,
        str(harness_c),
        str(NATIVE / "json_min.c"),
        str(NATIVE / "http_server.c"),
        str(NATIVE / "pg_pool.c"),
        str(NATIVE / "embed_client.c"),
        str(NATIVE / "ep_retain_crypto.c"),
        str(NATIVE / "ep_retain_db.c"),
        str(NATIVE / "ep_lookup.c"),
        str(NATIVE / "ep_parity.c"),
        f"-L{CORE_SO.parent}",
        f"-Wl,-rpath,{CORE_SO.parent}",
        *lean_rpath,
        "-lprospecta_core",
        "-lpq",
        "-lcurl",
        "-lpthread",
        "-lm",
        "-ldl",
        "-o",
        str(out_bin),
    ]
    subprocess.run(cmd, check=True)


def test_native_ep_parity_routes_end_to_end() -> None:
    with tempfile.TemporaryDirectory() as td:
        bin_path = Path(td) / "test_ep_parity"
        _build_parity_harness(bin_path)
        port = _pick_free_port()
        env = os.environ.copy()
        env["PROSPECTA_QUERYABLE_MEMORY"] = "1"
        proc = subprocess.Popen(
            [str(bin_path), str(port)],
            env=env,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            assert proc.stderr is not None
            for _ in range(50):
                line = proc.stderr.readline()
                if "READY" in line:
                    break
                time.sleep(0.05)

            # 1. Built-in /healthz
            st, body = _http_req(port, "GET", "/healthz")
            assert st == 200 and body.get("status") == "ok"

            # 2. Source indexer routes: validation + 409 parity
            st, body = _http_req(port, "POST", "/index", {"kind": "doc", "record_id": "1"})
            assert st == 409 and "PROSPECTA_SOURCE_SCHEMA" in body["error"]
            st, _ = _http_req(port, "POST", "/index", {})
            assert st == 400

            st, body = _http_req(port, "POST", "/remove", {"kind": "doc", "record_id": "1"})
            assert st == 409 and "PROSPECTA_SOURCE_SCHEMA" in body["error"]

            st, body = _http_req(port, "POST", "/reconcile", {"references": [{"kind": "doc", "record_id": "1"}]})
            assert st == 409 and "PROSPECTA_SOURCE_SCHEMA" in body["error"]
            st, _ = _http_req(port, "POST", "/reconcile", {"references": []})
            assert st == 400

            st, body = _http_req(port, "GET", "/coverage")
            assert st == 409 and "PROSPECTA_SOURCE_SCHEMA" in body["error"]

            # 3. Retrieval convenience routes (/search, /recall, /ask) input validation
            for route in ("/search", "/recall", "/ask"):
                st, _ = _http_req(port, "POST", route, {})
                assert st == 400

            # 4. A projection without storage is not a successful archive.
            st, ep = _http_req(
                port,
                "POST",
                "/epochs/put",
                {
                    "agent_id": "agent-1",
                    "session_id": "sess-1",
                    "epoch_seq": 0,
                    "raw_wire_uri": "file:///tmp/wire.jsonl",
                    "max_tool_chars": 100,
                    "turns": [
                        {"role": "user", "turn_index": 0, "content": "Check status"},
                        {"role": "assistant", "turn_index": 1, "content": "All green"},
                    ],
                },
            )
            assert st == 503
            assert ep == {"error": "epoch storage unavailable"}
            st, unavailable = _http_req(port, "POST", "/ghost-probe", {"query": "status"})
            assert st == 200 and unavailable["degraded"] is True
            assert unavailable["reason"] == "archive_probe_unavailable"

            # 5. v1.4.0 Queryable Memory: POST /ghost-probe via Lean GhostProbe FFI
            st, gp = _http_req(
                port,
                "POST",
                "/ghost-probe",
                {
                    "acl": {"principal": "alice", "authorized_scopes": ["s1"], "allow_shared": True},
                    "retracted_sources": ["bad-src"],
                    "epochs": [
                        {"visibility_scope": "shared", "standing": "active", "provenance_refs": []},
                        {"visibility_scope": "private", "acl_principals": ["bob"], "standing": "active", "provenance_refs": []},
                        {"visibility_scope": "shared", "standing": "retracted", "provenance_refs": []},
                    ],
                    "questions": [
                        {"id": "q1", "prompt": "Did tests pass?", "options": ["yes", "no"]},
                    ],
                },
            )
            assert st == 200
            assert gp["engine"] == "C"
            assert gp["visible_epoch_count"] == 1
            assert gp["degraded"] is False
            assert gp["compiled_probe"]["status"] == "ok"
        finally:
            proc.terminate()
            proc.wait(timeout=5)


def test_service_exec_shim_finds_native_serve_binary() -> None:
    from prospecta.service import _find_native_serve_bin

    serve_bin = NATIVE / "build" / "prospecta-serve"
    if serve_bin.exists():
        assert _find_native_serve_bin() is not None


def test_service_py_is_exec_only_shim_with_zero_python_fallback(monkeypatch: pytest.MonkeyPatch) -> None:
    import prospecta.service as svc

    src = (ROOT / "prospecta" / "service.py").read_text(encoding="utf-8")
    assert len(src.splitlines()) <= 30
    for forbidden in ("Server", "make_handler", "build_service", "PROSPECTA_LEGACY_PYTHON_SERVER", "BaseHTTPRequestHandler"):
        assert forbidden not in src
    monkeypatch.setattr(svc, "_find_native_serve_bin", lambda: None)
    with pytest.raises(SystemExit, match="prospecta-serve not found"):
        svc.main()
