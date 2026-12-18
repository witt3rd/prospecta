"""Standalone C23 compile + ctypes Tier 1 tests for /banks, /banks/profile, and /retain."""
from __future__ import annotations

import ctypes
import hashlib
import http.client
import http.server
import json
import os
import shutil
import socket
import struct
import subprocess
import tempfile
import threading
import unittest
from pathlib import Path
from typing import Any

_REPO_ROOT = Path(__file__).resolve().parent.parent
_NATIVE_DIR = _REPO_ROOT / "native"
_EP_H = _NATIVE_DIR / "ep_retain_banks.h"
_EP_BANKS_C = _NATIVE_DIR / "ep_banks.c"
_EP_RETAIN_C = _NATIVE_DIR / "ep_retain.c"
_EP_RETAIN_CRYPTO_C = _NATIVE_DIR / "ep_retain_crypto.c"
_EP_RETAIN_DB_C = _NATIVE_DIR / "ep_retain_db.c"
_BUILD_CORE_SH = _REPO_ROOT / "scripts" / "build_core.sh"

_LEAN_CANDIDATES = (
    Path.home() / ".local/share/mise/installs/github-leanprover-lean4/4.36.0/bin",
    Path("/home/dt/.local/share/mise/installs/github-leanprover-lean4/4.36.0/bin"),
    Path.home() / ".elan/toolchains/leanprover--lean4---4.36.0/bin",
)

_LIBC = ctypes.CDLL(None)
_LIBC.free.argtypes = [ctypes.c_void_p]
_LIBC.free.restype = None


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


def _find_existing_core_so() -> Path | None:
    env_path = os.environ.get("PROSPECTA_CORE_LIB")
    if env_path and Path(env_path).is_file():
        return Path(env_path)
    for cand in (
        _NATIVE_DIR / "build" / "libprospecta_core.so",
        _REPO_ROOT / "prospecta" / "libprospecta_core.so",
    ):
        if cand.is_file():
            return cand
    return None


def _find_libpq_include_flags() -> list[str]:
    if Path("/usr/include/libpq-fe.h").is_file():
        return []
    if Path("/usr/include/postgresql/libpq-fe.h").is_file():
        return ["-I", "/usr/include/postgresql"]
    pg_cfg = shutil.which("pg_config")
    if pg_cfg is not None:
        inc = subprocess.check_output([pg_cfg, "--includedir"], text=True).strip()
        if inc and inc != "/usr/include":
            return ["-I", inc]
    return []


def _has_libpq() -> bool:
    return (
        Path("/usr/include/libpq-fe.h").is_file()
        or Path("/usr/include/postgresql/libpq-fe.h").is_file()
        or shutil.which("pg_config") is not None
    )


def _has_libcurl() -> bool:
    return Path("/usr/include/curl/curl.h").is_file() or shutil.which("curl-config") is not None


def _has_native_deps() -> bool:
    if _find_c_compiler() is None or not _has_libpq() or not _has_libcurl():
        return False
    return _find_existing_core_so() is not None or _find_lean_bin() is not None


class _PgPoolConfig(ctypes.Structure):
    _fields_ = [
        ("conninfo", ctypes.c_char_p),
        ("schema", ctypes.c_char_p),
        ("max_size", ctypes.c_uint32),
        ("idle_timeout_ms", ctypes.c_uint32),
        ("acquire_timeout_ms", ctypes.c_uint32),
        ("connect_timeout_ms", ctypes.c_uint32),
        ("statement_timeout_ms", ctypes.c_uint32),
    ]


class _EmbedConfig(ctypes.Structure):
    _fields_ = [
        ("base_url", ctypes.c_char_p),
        ("api_key", ctypes.c_char_p),
        ("model", ctypes.c_char_p),
        ("batch_size", ctypes.c_uint32),
        ("timeout_ms", ctypes.c_uint32),
        ("connect_timeout_ms", ctypes.c_uint32),
    ]


class _HttpServerConfig(ctypes.Structure):
    _fields_ = [
        ("host", ctypes.c_char_p),
        ("port", ctypes.c_uint16),
        ("bearer_token", ctypes.c_char_p),
        ("num_workers", ctypes.c_size_t),
        ("queue_capacity", ctypes.c_size_t),
        ("listen_backlog", ctypes.c_int),
        ("max_body_bytes", ctypes.c_size_t),
        ("max_header_bytes", ctypes.c_size_t),
        ("read_timeout_ms", ctypes.c_int),
        ("default_handler", ctypes.c_void_p),
        ("default_user_data", ctypes.c_void_p),
    ]


class _EpRetainBanksCtx(ctypes.Structure):
    _fields_ = [
        ("pool", ctypes.c_void_p),
        ("embed_client", ctypes.c_void_p),
        ("default_bank_id", ctypes.c_char_p),
        ("default_embedding_dim", ctypes.c_uint32),
    ]


class _MockPgServer:
    """Minimal PostgreSQL v3 wire-protocol server supporting Simple + Extended Query."""

    def __init__(self, handler_fn) -> None:
        self._handler_fn = handler_fn
        self._sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._sock.bind(("127.0.0.1", 0))
        self._sock.listen(32)
        self._sock.settimeout(0.05)
        self.port = self._sock.getsockname()[1]

        self._stop = threading.Event()
        self._lock = threading.Lock()
        self.simple_queries: list[str] = []
        self.extended_queries: list[tuple[str, list[str | None]]] = []
        self._client_threads: list[threading.Thread] = []

        self._accept_thread = threading.Thread(target=self._accept_loop, daemon=True)
        self._accept_thread.start()

    @property
    def uri(self) -> str:
        return f"postgresql://postgres@127.0.0.1:{self.port}/postgres?sslmode=disable"

    def _accept_loop(self) -> None:
        while not self._stop.is_set():
            try:
                conn, _ = self._sock.accept()
            except TimeoutError:
                continue
            except OSError:
                break
            t = threading.Thread(target=self._handle_client, args=(conn,), daemon=True)
            t.start()
            self._client_threads.append(t)

    @staticmethod
    def _recv_exact(conn: socket.socket, n: int) -> bytes | None:
        buf = bytearray()
        while len(buf) < n:
            try:
                chunk = conn.recv(n - len(buf))
            except OSError:
                return None
            if not chunk:
                return None
            buf.extend(chunk)
        return bytes(buf)

    @staticmethod
    def _msg(tag: bytes, payload: bytes = b"") -> bytes:
        return tag + struct.pack("!I", 4 + len(payload)) + payload

    def _send_ready(self, conn: socket.socket, tx_status: bytes) -> None:
        conn.sendall(self._msg(b"Z", tx_status))

    @staticmethod
    def _read_cstr(buf: bytes, off: int) -> tuple[str, int]:
        end = buf.index(0, off)
        return buf[off:end].decode("utf-8", errors="replace"), end + 1

    @classmethod
    def _row_desc(cls, cols: list[str]) -> bytes:
        out = bytearray(struct.pack("!H", len(cols)))
        for name in cols:
            out.extend(name.encode("utf-8") + b"\x00")
            out.extend(struct.pack("!IhIhih", 0, 0, 25, -1, -1, 0))
        return cls._msg(b"T", bytes(out))

    @classmethod
    def _data_row(cls, row: list[Any]) -> bytes:
        out = bytearray(struct.pack("!H", len(row)))
        for val in row:
            if val is None:
                out.extend(struct.pack("!i", -1))
            else:
                b = str(val).encode("utf-8")
                out.extend(struct.pack("!i", len(b)))
                out.extend(b)
        return cls._msg(b"D", bytes(out))

    def _handle_client(self, conn: socket.socket) -> None:
        in_tx = False
        tx_failed = False
        parsed_sql = ""
        bound_params: list[str | None] = []
        last_result: dict[str, Any] | None = None

        try:
            conn.settimeout(0.5)
            while True:
                hdr = self._recv_exact(conn, 4)
                if hdr is None:
                    return
                (length,) = struct.unpack("!I", hdr)
                if length < 8 or length > 65536:
                    return
                body = self._recv_exact(conn, length - 4)
                if body is None:
                    return
                (proto,) = struct.unpack("!I", body[:4])
                if proto == 80877103:  # SSLRequest
                    conn.sendall(b"N")
                    continue
                if proto == 196608:  # Protocol 3.0
                    conn.sendall(self._msg(b"R", struct.pack("!I", 0)))
                    conn.sendall(self._msg(b"K", struct.pack("!II", os.getpid() & 0xFFFFFFFF, 1)))
                    self._send_ready(conn, b"I")
                    break
                return

            while not self._stop.is_set():
                try:
                    tag = conn.recv(1)
                except TimeoutError:
                    continue
                except OSError:
                    break
                if not tag:
                    break
                len_bytes = self._recv_exact(conn, 4)
                if len_bytes is None:
                    break
                (length,) = struct.unpack("!I", len_bytes)
                payload = self._recv_exact(conn, length - 4) if length > 4 else b""
                if payload is None:
                    break

                if tag == b"X":  # Terminate
                    break

                if tag == b"Q":  # Simple Query
                    sql = payload.rstrip(b"\x00").decode("utf-8", errors="replace")
                    with self._lock:
                        self.simple_queries.append(sql)
                    upper = sql.strip().upper()
                    if upper.startswith("BEGIN"):
                        in_tx = True
                        tx_failed = False
                        conn.sendall(self._msg(b"C", b"BEGIN\x00"))
                    elif upper.startswith("ROLLBACK"):
                        in_tx = False
                        tx_failed = False
                        conn.sendall(self._msg(b"C", b"ROLLBACK\x00"))
                    elif upper.startswith("COMMIT"):
                        in_tx = False
                        tx_failed = False
                        conn.sendall(self._msg(b"C", b"COMMIT\x00"))
                    else:
                        res = self._handler_fn(sql, [])
                        if "error" in res:
                            if in_tx:
                                tx_failed = True
                            err = f"SERROR\x00C42000\x00M{res['error']}\x00\x00".encode("utf-8")
                            conn.sendall(self._msg(b"E", err))
                        else:
                            cols = res.get("cols") or []
                            rows = res.get("rows") or []
                            if cols:
                                conn.sendall(self._row_desc(cols))
                                for r in rows:
                                    conn.sendall(self._data_row(r))
                            tag_str = res.get("tag", f"SELECT {len(rows)}")
                            conn.sendall(self._msg(b"C", tag_str.encode("utf-8") + b"\x00"))
                    st = b"E" if tx_failed else (b"T" if in_tx else b"I")
                    self._send_ready(conn, st)

                elif tag == b"P":  # Parse
                    _stmt, off = self._read_cstr(payload, 0)
                    parsed_sql, _ = self._read_cstr(payload, off)
                    conn.sendall(self._msg(b"1"))

                elif tag == b"B":  # Bind
                    _portal, off = self._read_cstr(payload, 0)
                    _stmt, off = self._read_cstr(payload, off)
                    (n_fmt,) = struct.unpack("!H", payload[off:off + 2])
                    off += 2 + 2 * n_fmt
                    (n_params,) = struct.unpack("!H", payload[off:off + 2])
                    off += 2
                    bound_params = []
                    for _ in range(n_params):
                        (plen,) = struct.unpack("!i", payload[off:off + 4])
                        off += 4
                        if plen < 0:
                            bound_params.append(None)
                        else:
                            bound_params.append(payload[off:off + plen].decode("utf-8", errors="replace"))
                            off += plen
                    with self._lock:
                        self.extended_queries.append((parsed_sql, list(bound_params)))
                    last_result = self._handler_fn(parsed_sql, bound_params)
                    conn.sendall(self._msg(b"2"))

                elif tag == b"D":  # Describe
                    res = last_result or {}
                    if "error" in res:
                        conn.sendall(self._msg(b"n"))
                    else:
                        cols = res.get("cols") or []
                        if cols:
                            conn.sendall(self._row_desc(cols))
                        else:
                            conn.sendall(self._msg(b"n"))

                elif tag == b"E":  # Execute
                    res = last_result or {}
                    if "error" in res:
                        if in_tx:
                            tx_failed = True
                        err = f"SERROR\x00C42000\x00M{res['error']}\x00\x00".encode("utf-8")
                        conn.sendall(self._msg(b"E", err))
                    else:
                        rows = res.get("rows") or []
                        for r in rows:
                            conn.sendall(self._data_row(r))
                        tag_str = res.get("tag", f"SELECT {len(rows)}")
                        conn.sendall(self._msg(b"C", tag_str.encode("utf-8") + b"\x00"))

                elif tag == b"S":  # Sync
                    st = b"E" if tx_failed else (b"T" if in_tx else b"I")
                    self._send_ready(conn, st)
        except OSError:
            pass
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def close(self) -> None:
        self._stop.set()
        try:
            self._sock.close()
        except OSError:
            pass
        self._accept_thread.join(timeout=2.0)
        for t in self._client_threads:
            t.join(timeout=1.0)


class _MockEmbedServer:
    """Minimal OpenAI-compatible /v1/embeddings HTTP server."""

    def __init__(self, dims: int = 3) -> None:
        self.requests: list[dict[str, Any]] = []
        self._dims = dims

        outer = self

        class _Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self) -> None:
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length)
                req_body = json.loads(raw.decode("utf-8")) if raw else {}
                outer.requests.append({"path": self.path, "body": req_body})
                inputs = req_body.get("input") or []
                data = [
                    {
                        "object": "embedding",
                        "index": i,
                        "embedding": [1.0 if j == (i % outer._dims) else 0.0 for j in range(outer._dims)],
                    }
                    for i, _ in enumerate(inputs)
                ]
                payload = json.dumps({"object": "list", "data": data, "model": req_body.get("model", "stub")}).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

            def log_message(self, format: str, *args: Any) -> None:
                pass

        self._server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
        self.port = self._server.server_port
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()

    @property
    def base_url(self) -> str:
        return f"http://127.0.0.1:{self.port}/v1"

    def close(self) -> None:
        self._server.shutdown()
        self._server.server_close()
        self._thread.join(timeout=2.0)


class TestNativeEpRetainBanksArtifacts(unittest.TestCase):
    def test_required_sources_exist(self) -> None:
        for path in (_EP_H, _EP_BANKS_C, _EP_RETAIN_C, _EP_RETAIN_CRYPTO_C, _EP_RETAIN_DB_C):
            self.assertTrue(path.is_file(), f"missing {path}")


@unittest.skipUnless(_has_native_deps(), "C23 compiler, libpq/libcurl headers, and Lean 4.35 / libprospecta_core.so required")
class TestNativeEpRetainBanks(unittest.TestCase):
    _tmpdir: tempfile.TemporaryDirectory[str]
    _lib: ctypes.CDLL
    _core_lib: ctypes.CDLL

    @classmethod
    def setUpClass(cls) -> None:
        cc = _find_c_compiler()
        assert cc is not None
        cls._tmpdir = tempfile.TemporaryDirectory(prefix="prospecta_ep_rb_test_")
        tmp_dir = Path(cls._tmpdir.name)

        core_so = _find_existing_core_so()
        if core_so is None:
            core_so = tmp_dir / "libprospecta_core.so"
            env = os.environ.copy()
            lean_bin = _find_lean_bin()
            if lean_bin is not None:
                env["PATH"] = f"{lean_bin}:{env.get('PATH', '')}"
            proc = subprocess.run(
                ["bash", str(_BUILD_CORE_SH), str(core_so)],
                cwd=_REPO_ROOT,
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            if proc.returncode != 0:
                cls._tmpdir.cleanup()
                raise AssertionError(f"build_core.sh failed:\n{proc.stderr}\n{proc.stdout}")

        cls._core_lib = ctypes.CDLL(str(core_so), mode=ctypes.RTLD_GLOBAL)

        so_path = tmp_dir / "libprospecta_ep_retain_banks_test.so"
        core_dir = str(core_so.parent)
        core_name = core_so.name.removeprefix("lib").removesuffix(".so")
        inc_flags = _find_libpq_include_flags()

        cmd = [
            cc,
            "-std=c23",
            "-shared",
            "-fPIC",
            "-O2",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-Wpedantic",
            f"-I{_NATIVE_DIR}",
            *inc_flags,
            str(_NATIVE_DIR / "json_min.c"),
            str(_NATIVE_DIR / "pg_pool.c"),
            str(_NATIVE_DIR / "embed_client.c"),
            str(_NATIVE_DIR / "http_server.c"),
            str(_EP_RETAIN_CRYPTO_C),
            str(_EP_RETAIN_DB_C),
            str(_EP_BANKS_C),
            str(_EP_RETAIN_C),
            f"-Wl,-rpath,{core_dir}",
            f"-L{core_dir}",
            f"-l{core_name}",
            "-lpq",
            "-lcurl",
            "-lpthread",
            "-lm",
            "-o",
            str(so_path),
        ]
        proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if proc.returncode != 0:
            cls._tmpdir.cleanup()
            raise AssertionError(f"C23 compile failed:\n{proc.stderr}\n{proc.stdout}")
        combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
        if "warning:" in combined.lower():
            cls._tmpdir.cleanup()
            raise AssertionError(f"Compiler emitted warnings:\n{combined}")

        lib = ctypes.CDLL(str(so_path))

        lib.prospecta_pg_pool_create.argtypes = [ctypes.POINTER(_PgPoolConfig), ctypes.POINTER(ctypes.c_void_p)]
        lib.prospecta_pg_pool_create.restype = ctypes.c_int
        lib.prospecta_pg_pool_destroy.argtypes = [ctypes.c_void_p]
        lib.prospecta_pg_pool_destroy.restype = None

        lib.prospecta_embed_client_create.argtypes = [ctypes.POINTER(_EmbedConfig)]
        lib.prospecta_embed_client_create.restype = ctypes.c_void_p
        lib.prospecta_embed_client_destroy.argtypes = [ctypes.c_void_p]
        lib.prospecta_embed_client_destroy.restype = None

        lib.prospecta_http_server_create.argtypes = [ctypes.POINTER(_HttpServerConfig)]
        lib.prospecta_http_server_create.restype = ctypes.c_void_p
        lib.prospecta_http_server_port.argtypes = [ctypes.c_void_p]
        lib.prospecta_http_server_port.restype = ctypes.c_uint16
        lib.prospecta_http_server_start.argtypes = [ctypes.c_void_p]
        lib.prospecta_http_server_start.restype = ctypes.c_int
        lib.prospecta_http_server_destroy.argtypes = [ctypes.c_void_p]
        lib.prospecta_http_server_destroy.restype = None

        lib.prospecta_ep_retain_banks_register.argtypes = [
            ctypes.c_void_p,
            ctypes.POINTER(_EpRetainBanksCtx),
        ]
        lib.prospecta_ep_retain_banks_register.restype = ctypes.c_int

        lib.prospecta_ep_retain_note.argtypes = [
            ctypes.c_void_p,
            ctypes.c_char_p,
            ctypes.c_char_p,
            ctypes.c_char_p,
            ctypes.POINTER(ctypes.c_int),
            ctypes.POINTER(ctypes.c_void_p),
        ]
        lib.prospecta_ep_retain_note.restype = ctypes.c_void_p

        cls._lib = lib

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmpdir.cleanup()

    def _start_stack(
        self,
        pg_handler,
        *,
        default_bank_id: bytes | None = b"default",
        default_embedding_dim: int = 0,
        embed_url: str | None = None,
    ):
        pg = _MockPgServer(pg_handler)
        pg_cfg = _PgPoolConfig(
            conninfo=pg.uri.encode("utf-8"),
            schema=None,
            max_size=4,
            idle_timeout_ms=5000,
            acquire_timeout_ms=2000,
            connect_timeout_ms=2000,
            statement_timeout_ms=0,
        )
        pool = ctypes.c_void_p()
        rc = self._lib.prospecta_pg_pool_create(ctypes.byref(pg_cfg), ctypes.byref(pool))
        self.assertEqual(rc, 0)

        embed_client = None
        if embed_url is not None:
            ecfg = _EmbedConfig(
                base_url=embed_url.encode("utf-8"),
                api_key=None,
                model=b"stub-embed",
                batch_size=8,
                timeout_ms=2000,
                connect_timeout_ms=1000,
            )
            embed_client = self._lib.prospecta_embed_client_create(ctypes.byref(ecfg))
            self.assertTrue(embed_client)

        srv_cfg = _HttpServerConfig(host=b"127.0.0.1", port=0, num_workers=2)
        srv = self._lib.prospecta_http_server_create(ctypes.byref(srv_cfg))
        self.assertTrue(srv)

        ctx = _EpRetainBanksCtx(
            pool=pool,
            embed_client=embed_client,
            default_bank_id=default_bank_id,
            default_embedding_dim=default_embedding_dim,
        )
        self.assertEqual(self._lib.prospecta_ep_retain_banks_register(srv, ctypes.byref(ctx)), 0)
        self.assertEqual(self._lib.prospecta_http_server_start(srv), 0)
        port = self._lib.prospecta_http_server_port(srv)
        return pg, pool, embed_client, srv, ctx, port

    def _stop_stack(
        self,
        pg: _MockPgServer,
        pool: ctypes.c_void_p,
        embed_client: Any,
        srv: ctypes.c_void_p,
    ) -> None:
        self._lib.prospecta_http_server_destroy(srv)
        if embed_client:
            self._lib.prospecta_embed_client_destroy(embed_client)
        self._lib.prospecta_pg_pool_destroy(pool)
        pg.close()

    @staticmethod
    def _http_req(port: int, method: str, path: str, body: Any = None) -> tuple[int, dict[str, Any]]:
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        try:
            raw = body.encode("utf-8") if isinstance(body, str) else (json.dumps(body).encode("utf-8") if body is not None else None)
            headers = {"Content-Type": "application/json"} if raw is not None else {}
            conn.request(method, path, body=raw, headers=headers)
            resp = conn.getresponse()
            data = json.loads(resp.read().decode("utf-8"))
            return resp.status, data
        finally:
            conn.close()

    def test_register_guards_and_unconfigured_pool(self) -> None:
        lib = self._lib
        ctx = _EpRetainBanksCtx(pool=None, embed_client=None, default_bank_id=None, default_embedding_dim=0)
        self.assertEqual(lib.prospecta_ep_retain_banks_register(None, ctypes.byref(ctx)), -1)

        srv_cfg = _HttpServerConfig(host=b"127.0.0.1", port=0, num_workers=1)
        srv = lib.prospecta_http_server_create(ctypes.byref(srv_cfg))
        self.assertTrue(srv)
        try:
            self.assertEqual(lib.prospecta_ep_retain_banks_register(srv, None), -1)
            self.assertEqual(lib.prospecta_ep_retain_banks_register(srv, ctypes.byref(ctx)), 0)
            self.assertEqual(lib.prospecta_http_server_start(srv), 0)
            port = lib.prospecta_http_server_port(srv)

            for method, path, payload in (
                ("GET", "/banks", None),
                ("POST", "/banks", {"bank_id": "b1"}),
                ("GET", "/banks/profile", None),
                ("POST", "/banks/profile", {"profile": "staging"}),
                ("POST", "/retain", {"content": "hello", "source": "s.md"}),
            ):
                st, data = self._http_req(port, method, path, payload)
                self.assertEqual(st, 503, f"{method} {path}")
                self.assertEqual(data["error"], "database pool not configured")
        finally:
            lib.prospecta_http_server_destroy(srv)

    def test_banks_list_and_create(self) -> None:
        banks: dict[str, dict[str, Any]] = {
            "alpha": {
                "bank_id": "alpha",
                "embedding_dim": "3",
                "embedding_model_id": "stub-embed",
                "mission": "alpha mission",
                "retain_mission": None,
                "created_at": "2026-04-15T10:00:00.000000+00:00",
                "updated_at": "2026-04-15T10:00:00.000000+00:00",
                "profile": "task_domain",
                "profile_config": "{}",
            }
        }
        embed_srv = _MockEmbedServer(dims=3)

        def pg_handler(sql: str, params: list[str | None]) -> dict[str, Any]:
            if "FROM banks ORDER BY bank_id" in sql:
                rows = [
                    [
                        b["bank_id"], b["embedding_dim"], b["embedding_model_id"],
                        b["mission"], b["retain_mission"], b["created_at"],
                        b["updated_at"], b["profile"], b["profile_config"],
                    ]
                    for _, b in sorted(banks.items())
                ]
                return {"cols": ["bank_id", "embedding_dim", "embedding_model_id", "mission", "retain_mission", "created_at", "updated_at", "profile", "profile_config"], "rows": rows}
            if "SELECT embedding_dim FROM banks WHERE bank_id = $1" in sql:
                b = banks.get(params[0] or "")
                return {"cols": ["embedding_dim"], "rows": [[b["embedding_dim"]]] if b else []}
            if "INSERT INTO banks" in sql:
                bid = params[0] or ""
                if bid in banks:
                    return {"cols": ["bank_id", "embedding_dim"], "rows": []}
                banks[bid] = {
                    "bank_id": bid,
                    "embedding_dim": params[1],
                    "embedding_model_id": params[2],
                    "mission": params[3],
                    "retain_mission": params[4],
                    "created_at": "2026-04-15T12:00:00.000000+00:00",
                    "updated_at": "2026-04-15T12:00:00.000000+00:00",
                    "profile": params[7],
                    "profile_config": params[8],
                }
                return {"cols": ["bank_id", "embedding_dim"], "rows": [[bid, params[1]]]}
            if 'pg_catalog.md5' in sql:
                suffix = hashlib.md5(params[0].encode(), usedforsecurity=False).hexdigest()[:8]
                return {'cols': ['suffix'], 'rows': [[suffix]]}
            if "CREATE INDEX CONCURRENTLY" in sql:
                return {"cols": [], "rows": [], "tag": "CREATE INDEX"}
            if "FROM banks WHERE bank_id = $1" in sql:
                b = banks.get(params[0] or "")
                if not b:
                    return {"cols": ["bank_id", "embedding_dim", "embedding_model_id", "mission", "retain_mission", "created_at", "updated_at", "profile", "profile_config"], "rows": []}
                return {
                    "cols": ["bank_id", "embedding_dim", "embedding_model_id", "mission", "retain_mission", "created_at", "updated_at", "profile", "profile_config"],
                    "rows": [[
                        b["bank_id"], b["embedding_dim"], b["embedding_model_id"],
                        b["mission"], b["retain_mission"], b["created_at"],
                        b["updated_at"], b["profile"], b["profile_config"],
                    ]],
                }
            return {"cols": [], "rows": []}

        pg, pool, embed_client, srv, _ctx, port = self._start_stack(pg_handler, embed_url=embed_srv.base_url)
        try:
            # GET /banks
            st, lst = self._http_req(port, "GET", "/banks")
            self.assertEqual(st, 200, lst)
            self.assertEqual(len(lst["banks"]), 1)
            self.assertEqual(lst["banks"][0]["bank_id"], "alpha")
            self.assertEqual(lst["banks"][0]["embedding_dim"], 3)

            # POST /banks validation errors
            for bad_body, expected_status in (
                ("not json", 400),
                ("[]", 400),
                ({}, 400),
                ({"bank_id": ""}, 400),
                ({"bank_id": "bad bank!"}, 400),
                ({"bank_id": "b1", "profile": "bogus"}, 400),
                ({"bank_id": "b1", "profile_config": [1, 2]}, 400),
                ({"bank_id": "b1", "profile": "staging", "profile_config": {"unknown_key": 1}}, 400),
                ({"bank_id": "b1", "embedding_dim": 0}, 400),
                ({"bank_id": "b1", "embedding_dim": "3"}, 400),
                ({"bank_id": "b1", "mission": 123}, 400),
                ({"bank_id": "alpha", "embedding_dim": 768}, 409),
            ):
                st, _ = self._http_req(port, "POST", "/banks", bad_body)
                self.assertEqual(st, expected_status, f"body={bad_body!r}")

            # POST /banks idempotent re-create with matching dim
            st_idem, idem = self._http_req(port, "POST", "/banks", {"bank_id": "alpha", "embedding_dim": 3})
            self.assertEqual(st_idem, 200, idem)
            self.assertEqual(idem["bank"]["bank_id"], "alpha")

            # POST /banks create new bank with >63-char index name truncation + embed probe
            long_bank = "b_" + "x" * 50
            st_new, created = self._http_req(
                port,
                "POST",
                "/banks",
                {
                    "bank_id": long_bank,
                    "profile": "staging",
                    "profile_config": {"recall_allowed": True},
                    "mission": "staging mission",
                },
            )
            self.assertEqual(st_new, 200, created)
            self.assertEqual(created["bank"]["bank_id"], long_bank)
            self.assertEqual(created["bank"]["embedding_dim"], 3)
            self.assertEqual(created["bank"]["profile"], "staging")
            self.assertEqual(created["bank"]["profile_config"], {"recall_allowed": True})
            self.assertEqual(len(embed_srv.requests), 1)

            idx_queries = [q for q in pg.simple_queries if "CREATE INDEX CONCURRENTLY" in q]
            self.assertEqual(len(idx_queries), 3)
            for iq in idx_queries:
                idx_name = iq.split('"')[1]
                self.assertEqual(len(idx_name), 63, idx_name)
                self.assertIn(hashlib.md5(long_bank.encode(), usedforsecurity=False).hexdigest()[:8], idx_name)
        finally:
            self._stop_stack(pg, pool, embed_client, srv)
            embed_srv.close()

    def test_banks_profile_get_and_set(self) -> None:
        banks: dict[str, dict[str, str]] = {
            "default": {"profile": "task_domain", "profile_config": "{}"},
            "stage-bank": {"profile": "staging", "profile_config": '{"recall_allowed":false}'},
        }

        def pg_handler(sql: str, params: list[str | None]) -> dict[str, Any]:
            if "SELECT bank_id, COALESCE(profile" in sql:
                b = banks.get(params[0] or "")
                if not b:
                    return {"cols": ["bank_id", "profile", "profile_config"], "rows": []}
                return {"cols": ["bank_id", "profile", "profile_config"], "rows": [[params[0], b["profile"], b["profile_config"]]]}
            if "SELECT COALESCE(profile" in sql:
                b = banks.get(params[0] or "")
                if not b:
                    return {"cols": ["profile", "profile_config"], "rows": []}
                return {"cols": ["profile", "profile_config"], "rows": [[b["profile"], b["profile_config"]]]}
            if "UPDATE banks SET profile = $1" in sql:
                b = banks.get(params[2] or "")
                if not b:
                    return {"cols": [], "rows": [], "tag": "UPDATE 0"}
                b["profile"] = params[0] or "task_domain"
                b["profile_config"] = params[1] or "{}"
                return {"cols": [], "rows": [], "tag": "UPDATE 1"}
            if "UPDATE banks SET profile_config = $1" in sql:
                b = banks.get(params[1] or "")
                if not b:
                    return {"cols": [], "rows": [], "tag": "UPDATE 0"}
                b["profile_config"] = params[0] or "{}"
                return {"cols": [], "rows": [], "tag": "UPDATE 1"}
            if "FROM banks WHERE bank_id = $1" in sql:
                b = banks.get(params[0] or "")
                if not b:
                    return {"cols": ["bank_id", "embedding_dim", "embedding_model_id", "mission", "retain_mission", "created_at", "updated_at", "profile", "profile_config"], "rows": []}
                return {
                    "cols": ["bank_id", "embedding_dim", "embedding_model_id", "mission", "retain_mission", "created_at", "updated_at", "profile", "profile_config"],
                    "rows": [[params[0], "3", None, None, None, "2026-04-15T10:00:00.000000+00:00", "2026-04-15T12:00:00.000000+00:00", b["profile"], b["profile_config"]]],
                }
            return {"cols": [], "rows": []}

        pg, pool, embed_client, srv, _ctx, port = self._start_stack(pg_handler)
        try:
            # GET /banks/profile validation & success
            for bad_path, expected in (
                ("/banks/profile?bank=", 400),
                ("/banks/profile?bank=bad%20bank", 400),
                ("/banks/profile?bank=missing-bank", 404),
            ):
                st, _ = self._http_req(port, "GET", bad_path)
                self.assertEqual(st, expected, bad_path)

            st, gp = self._http_req(port, "GET", "/banks/profile?bank=stage-bank")
            self.assertEqual(st, 200, gp)
            self.assertEqual(gp["bank_id"], "stage-bank")
            self.assertEqual(gp["profile"], "staging")
            self.assertFalse(gp["effective_profile_config"]["recall_allowed"])

            # POST /banks/profile validation errors
            for bad_body, expected in (
                ("bad", 400),
                ({}, 400),
                ({"bank": "a", "bank_id": "b", "profile": "staging"}, 400),
                ({"bank": "", "profile": "staging"}, 400),
                ({"bank": "bad bank!", "profile": "staging"}, 400),
                ({"profile": "bogus"}, 400),
                ({"profile_config": [1]}, 400),
                ({"bank": "missing", "profile": "staging"}, 404),
                ({"bank": "stage-bank", "profile_config": {"invalid_opt": True}}, 400),
            ):
                st, _ = self._http_req(port, "POST", "/banks/profile", bad_body)
                self.assertEqual(st, expected, f"body={bad_body!r}")

            # Update profile + config
            st, sp = self._http_req(
                port,
                "POST",
                "/banks/profile",
                {
                    "bank": "stage-bank",
                    "bank_id": "stage-bank",
                    "profile": "lived_experience",
                    "profile_config": {"auto_retire": False},
                },
            )
            self.assertEqual(st, 200, sp)
            self.assertEqual(sp["bank"]["profile"], "lived_experience")
            self.assertEqual(sp["bank"]["profile_config"], {"auto_retire": False})
            self.assertIn("COMMIT", pg.simple_queries)
        finally:
            self._stop_stack(pg, pool, embed_client, srv)

    def test_vbm_digest_and_proposal_abi(self):
        for name, size in [('bytes', 32), ('hex', 64)]:
            fn = getattr(self._lib, 'prospecta_ep_retain_sha256_' + name)
            fn.argtypes = [ctypes.c_char_p, ctypes.c_size_t, ctypes.c_void_p]
            fn.restype = ctypes.c_bool
            for n in (0, 1, 55, 56, 63, 64, 65, 1024, 1600000):
                payload = (bytes(range(256)) * (n // 256 + 1))[:n]
                buf = ctypes.create_string_buffer(size + 1)
                self.assertTrue(fn(payload, n, buf))
                digest = hashlib.sha256(payload)
                expected = digest.digest() if size == 32 else digest.hexdigest().encode()
                self.assertEqual(buf.raw[:size], expected)
        proposal = self._lib.prospecta_proposal_id
        proposal.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.POINTER(ctypes.c_char_p),
                             ctypes.c_size_t, ctypes.c_char_p]
        proposal.restype = None
        out = ctypes.create_string_buffer(17)
        proposal(b'merge', b'trial', (ctypes.c_char_p * 2)(b'b', b'a'), 2, out)
        self.assertEqual(out.value.decode(), hashlib.sha256(b'merge:trial:a,b').hexdigest()[:16])

    def test_post_retain_and_retain_note(self) -> None:
        banks: dict[str, int] = {"work-bank": 3, "mismatch-bank": 768}
        docs: dict[tuple[str, str], dict[str, Any]] = {}
        next_doc_num = {"n": 1}
        embed_srv = _MockEmbedServer(dims=3)

        def pg_handler(sql: str, params: list[str | None]) -> dict[str, Any]:
            if "SELECT embedding_dim FROM banks WHERE bank_id = $1" in sql:
                dim = banks.get(params[0] or "")
                return {"cols": ["embedding_dim"], "rows": [[str(dim)]] if dim is not None else []}
            if "INSERT INTO banks" in sql:
                bid = params[0] or ""
                if bid in banks:
                    return {"cols": ["bank_id", "embedding_dim"], "rows": []}
                banks[bid] = int(params[1] or "3")
                return {"cols": ["bank_id", "embedding_dim"], "rows": [[bid, params[1]]]}
            if "CREATE INDEX CONCURRENTLY" in sql:
                return {"cols": [], "rows": [], "tag": "CREATE INDEX"}
            if "SELECT id::text, content_hash" in sql:
                bank_id, source = params[0] or "", params[1] or ""
                rows = [
                    [d["id"], d["content_hash"], d["tags_json"], d["doc_meta"]]
                    for (b, s), d in docs.items()
                    if b == bank_id and s == source
                ]
                return {"cols": ["id", "content_hash", "tags", "document_metadata"], "rows": rows}
            if "pg_advisory_xact_lock" in sql:
                return {"cols": ["pg_advisory_xact_lock"], "rows": [[""]]}
            if "SELECT id::text, source FROM documents WHERE bank_id = $1 AND content_hash = $2" in sql:
                bank_id, chash = params[0] or "", params[1] or ""
                for (b, s), d in docs.items():
                    if b == bank_id and d["content_hash"] == chash:
                        return {"cols": ["id", "source"], "rows": [[d["id"], s]]}
                return {"cols": ["id", "source"], "rows": []}
            if "INSERT INTO documents" in sql:
                bank_id = params[0] or ""
                source = params[1] or ""
                doc_id = f"50000000-0000-0000-0000-{next_doc_num['n']:012d}"
                next_doc_num["n"] += 1
                docs[(bank_id, source)] = {
                    "id": doc_id,
                    "content_hash": params[3] or "",
                    "tags_json": json.dumps(
                        [t.strip('"') for t in (params[4] or "{}").strip("{}").split(",") if t]
                    ) if (params[4] or "{}") != "{}" else "[]",
                    "doc_meta": params[5] or "{}",
                }
                return {"cols": ["id"], "rows": [[doc_id]]}
            if "DELETE FROM documents WHERE bank_id = $1 AND source = $2 AND id <> $3::uuid" in sql:
                bank_id, source, keep_id = params[0] or "", params[1] or "", params[2] or ""
                deleted = 0
                for k in list(docs.keys()):
                    if k == (bank_id, source) and docs[k]["id"] != keep_id:
                        del docs[k]
                        deleted += 1
                return {"cols": [], "rows": [], "tag": f"DELETE {deleted}"}
            if "INSERT INTO memory_items" in sql:
                return {"cols": [], "rows": [], "tag": "INSERT 0 1"}
            return {"cols": [], "rows": []}

        pg, pool, embed_client, srv, ctx, port = self._start_stack(
            pg_handler,
            default_bank_id=b"work-bank",
            default_embedding_dim=3,
            embed_url=embed_srv.base_url,
        )
        try:
            # Validation errors
            for bad_body, expected in (
                ("not json", 400),
                ({}, 400),
                ({"content": "   ", "source": "s.md"}, 400),
                ({"content": "hello", "source": ""}, 400),
                ({"content": "hello", "source": "s.md", "metadata": {"bad_key": "x"}}, 400),
                ({"content": "hello", "source": "s.md", "metadata": {"created_on": "2026-02-30"}}, 400),
                ({"content": "hello", "source": "s.md", "tags": ["ok", 1]}, 400),
                ({"content": "hello", "source": "s.md", "tags": None}, 400),
                ({"content": "hello", "source": "s.md", "create": None}, 400),
                ({"content": "hello\x00world", "source": "s.md"}, 400),
                ({"content": "hello", "source": "s.md", "metadata": {"created_on": "2025-02-29"}}, 400),
                ({"content": "hello", "source": "s.md", "metadata": {"created_on": "2026"}}, 400),
                ({"content": "hello", "source": "s.md", "create": "yes"}, 400),
                ({"content": "hello", "source": "s.md", "bank": "bad bank!"}, 400),
                ({"content": "hello", "source": "s.md", "bank": "no-such-bank"}, 404),
                ({"content": "hello", "source": "s.md", "bank": "mismatch-bank"}, 409),
            ):
                st, _ = self._http_req(port, "POST", "/retain", bad_body)
                self.assertEqual(st, expected, f"body={bad_body!r}")

            note_v1 = "---\nperson: alice\n---\nFirst note body."
            # 1. Create note in auto-created bank
            st, r1 = self._http_req(
                port,
                "POST",
                "/retain",
                {
                    "bank": "auto-bank",
                    "create": True,
                    "source": "notes/a.md",
                    "content": note_v1,
                    "tags": ["t1"],
                    "metadata": {"created_on": "2026-04-15", "project": "hort"},
                },
            )
            self.assertEqual(st, 200, r1)
            self.assertEqual(r1["status"], "created")
            doc_id_1 = r1["document_id"]
            self.assertEqual(len(embed_srv.requests), 1)

            # 2. Idempotent re-retain -> unchanged (no new embed call)
            st2, r2 = self._http_req(
                port,
                "POST",
                "/retain",
                {
                    "bank": "auto-bank",
                    "source": "notes/a.md",
                    "content": note_v1,
                    "tags": ["t1"],
                    "metadata": {"created_on": "2026-04-15", "project": "hort"},
                },
            )
            self.assertEqual(st2, 200, r2)
            self.assertEqual(r2["status"], "unchanged")
            self.assertEqual(r2["document_id"], doc_id_1)
            self.assertEqual(len(embed_srv.requests), 1)

            # 3. Same content under different source -> 409 conflict
            st_conf, err_conf = self._http_req(
                port,
                "POST",
                "/retain",
                {"bank": "auto-bank", "source": "notes/other.md", "content": note_v1},
            )
            self.assertEqual(st_conf, 409, err_conf)
            self.assertIn("notes/a.md", err_conf["error"])

            # 4. Same source with updated content -> replaced
            st3, r3 = self._http_req(
                port,
                "POST",
                "/retain",
                {"bank": "auto-bank", "source": "notes/a.md", "content": "Updated note body."},
            )
            self.assertEqual(st3, 200, r3)
            self.assertEqual(r3["status"], "replaced")
            self.assertNotEqual(r3["document_id"], doc_id_1)

            # 5. Direct C callback: prospecta_ep_retain_note
            out_status = ctypes.c_int(0)
            out_err = ctypes.c_void_p(0)
            bad_ptr = self._lib.prospecta_ep_retain_note(
                ctypes.byref(ctx), b"bad bank!", b"text", b"s.md", ctypes.byref(out_status), ctypes.byref(out_err)
            )
            self.assertFalse(bad_ptr)
            self.assertEqual(out_status.value, 400)
            if out_err.value:
                _LIBC.free(out_err.value)

            out_status.value = 0
            out_err.value = 0
            ok_ptr = self._lib.prospecta_ep_retain_note(
                ctypes.byref(ctx), b"auto-bank", b"Programmatic retained text.", b"auto.md", ctypes.byref(out_status), ctypes.byref(out_err)
            )
            self.assertTrue(ok_ptr)
            auto_doc_id = ctypes.cast(ok_ptr, ctypes.c_char_p).value.decode("utf-8")
            _LIBC.free(ok_ptr)
            self.assertTrue(auto_doc_id.startswith("50000000-"))
            self.assertIn("auto-bank", banks)
        finally:
            self._stop_stack(pg, pool, embed_client, srv)
            embed_srv.close()
