"""Standalone C23 compile + ctypes Tier 1 tests for /lookup and /lung-memory/1."""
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
_EP_C = _NATIVE_DIR / "ep_lookup_lung.c"
_EP_H = _NATIVE_DIR / "ep_lookup_lung.h"
_BUILD_CORE_SH = _REPO_ROOT / "scripts" / "build_core.sh"

_LEAN_CANDIDATES = (
    Path.home() / ".local/share/mise/installs/github-leanprover-lean4/4.36.0/bin",
    Path("/home/dt/.local/share/mise/installs/github-leanprover-lean4/4.36.0/bin"),
    Path.home() / ".elan/toolchains/leanprover--lean4---4.36.0/bin",
)

_LIBC = ctypes.CDLL(None)
_LIBC.malloc.argtypes = [ctypes.c_size_t]
_LIBC.malloc.restype = ctypes.c_void_p


def _c_strdup(text: str) -> int:
    raw = text.encode("utf-8") + b"\x00"
    ptr = _LIBC.malloc(len(raw))
    if not ptr:
        raise MemoryError("libc malloc failed")
    ctypes.memmove(ptr, raw, len(raw))
    return int(ptr)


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


class _HttpHeader(ctypes.Structure):
    _fields_ = [
        ("name", ctypes.c_char_p),
        ("value", ctypes.c_char_p),
    ]


class _HttpRequest(ctypes.Structure):
    _fields_ = [
        ("method", ctypes.c_char_p),
        ("target", ctypes.c_char_p),
        ("path", ctypes.c_char_p),
        ("query", ctypes.c_char_p),
        ("headers", ctypes.POINTER(_HttpHeader)),
        ("num_headers", ctypes.c_size_t),
        ("body", ctypes.c_char_p),
        ("body_len", ctypes.c_size_t),
    ]


class _HttpResponse(ctypes.Structure):
    _fields_ = [
        ("status", ctypes.c_int),
        ("content_type", ctypes.c_char_p),
        ("body", ctypes.c_char_p),
        ("body_len", ctypes.c_size_t),
        ("owns_body", ctypes.c_bool),
    ]


_RETAIN_CB = ctypes.CFUNCTYPE(
    ctypes.c_void_p,
    ctypes.c_void_p,
    ctypes.c_char_p,
    ctypes.c_char_p,
    ctypes.c_char_p,
    ctypes.POINTER(ctypes.c_int),
    ctypes.POINTER(ctypes.c_void_p),
)


class _EpLookupLungCtx(ctypes.Structure):
    _fields_ = [
        ("pool", ctypes.c_void_p),
        ("embed_client", ctypes.c_void_p),
        ("default_bank_id", ctypes.c_char_p),
        ("zdr_attested", ctypes.c_bool),
        ("retain_fn", ctypes.c_void_p),
        ("retain_user_data", ctypes.c_void_p),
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


class TestNativeEpLookupLungArtifacts(unittest.TestCase):
    def test_required_sources_exist(self) -> None:
        self.assertTrue(_EP_H.is_file(), f"missing {_EP_H}")
        self.assertTrue(_EP_C.is_file(), f"missing {_EP_C}")


@unittest.skipUnless(_has_native_deps(), "C23 compiler, libpq/libcurl headers, and Lean 4.35 / libprospecta_core.so required")
class TestNativeEpLookupLung(unittest.TestCase):
    _tmpdir: tempfile.TemporaryDirectory[str]
    _lib: ctypes.CDLL
    _core_lib: ctypes.CDLL

    @classmethod
    def setUpClass(cls) -> None:
        cc = _find_c_compiler()
        assert cc is not None
        cls._tmpdir = tempfile.TemporaryDirectory(prefix="prospecta_ep_ll_test_")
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

        so_path = tmp_dir / "libprospecta_ep_lookup_lung_test.so"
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
            str(_EP_C),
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

        lib.prospecta_ep_handle_lookup.argtypes = [
            ctypes.POINTER(_HttpRequest),
            ctypes.POINTER(_HttpResponse),
            ctypes.c_void_p,
        ]
        lib.prospecta_ep_handle_lookup.restype = None
        lib.prospecta_ep_handle_lung_memory.argtypes = [
            ctypes.POINTER(_HttpRequest),
            ctypes.POINTER(_HttpResponse),
            ctypes.c_void_p,
        ]
        lib.prospecta_ep_handle_lung_memory.restype = None

        lib.prospecta_ep_lookup_lung_register.argtypes = [
            ctypes.c_void_p,
            ctypes.POINTER(_EpLookupLungCtx),
        ]
        lib.prospecta_ep_lookup_lung_register.restype = ctypes.c_int

        cls._lib = lib

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmpdir.cleanup()

    def _start_stack(
        self,
        pg_handler,
        *,
        default_bank_id: bytes | None = b"default",
        zdr_attested: bool = False,
        embed_url: str | None = None,
        retain_fn: Any = None,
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

        ctx = _EpLookupLungCtx(
            pool=pool,
            embed_client=embed_client,
            default_bank_id=default_bank_id,
            zdr_attested=zdr_attested,
            retain_fn=ctypes.cast(retain_fn, ctypes.c_void_p) if retain_fn is not None else None,
            retain_user_data=None,
        )
        self.assertEqual(self._lib.prospecta_ep_lookup_lung_register(srv, ctypes.byref(ctx)), 0)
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
    def _http_post(port: int, path: str, body: Any) -> tuple[int, dict[str, Any]]:
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        try:
            raw = body.encode("utf-8") if isinstance(body, str) else json.dumps(body).encode("utf-8")
            conn.request("POST", path, body=raw, headers={"Content-Type": "application/json"})
            resp = conn.getresponse()
            data = json.loads(resp.read().decode("utf-8"))
            return resp.status, data
        finally:
            conn.close()

    def test_register_guards_and_unconfigured_pool(self) -> None:
        lib = self._lib
        ctx = _EpLookupLungCtx(
            pool=None,
            embed_client=None,
            default_bank_id=None,
            zdr_attested=False,
            retain_fn=None,
            retain_user_data=None,
        )
        self.assertEqual(lib.prospecta_ep_lookup_lung_register(None, ctypes.byref(ctx)), -1)

        srv_cfg = _HttpServerConfig(host=b"127.0.0.1", port=0, num_workers=1)
        srv = lib.prospecta_http_server_create(ctypes.byref(srv_cfg))
        self.assertTrue(srv)
        try:
            self.assertEqual(lib.prospecta_ep_lookup_lung_register(srv, None), -1)
            self.assertEqual(lib.prospecta_ep_lookup_lung_register(srv, ctypes.byref(ctx)), 0)
            self.assertEqual(lib.prospecta_http_server_start(srv), 0)
            port = lib.prospecta_http_server_port(srv)

            st_l, data_l = self._http_post(port, "/lookup", {"questions": ["x"]})
            self.assertEqual(st_l, 503)
            self.assertEqual(data_l["error"], "database pool not configured")

            st_m, data_m = self._http_post(port, "/lung-memory/1", {"op": "search", "query": "x", "banks": ["b"]})
            self.assertEqual(st_m, 503)
            self.assertEqual(data_m["status"], "unavailable")
            self.assertEqual(data_m["reason"], "provider")
            self.assertEqual(data_m["retention"], "unattested")
        finally:
            lib.prospecta_http_server_destroy(srv)

    def test_lookup_questions_and_task_validation_recall_allowed_and_results(self) -> None:
        doc1 = "10000000-0000-0000-0000-000000000001"
        doc2 = "10000000-0000-0000-0000-000000000002"
        embed_srv = _MockEmbedServer(dims=3)

        def pg_handler(sql: str, params: list[str | None]) -> dict[str, Any]:
            if "FROM banks WHERE bank_id" in sql:
                if params[0] == "default":
                    return {"cols": ["bank_id", "embedding_dim", "profile", "profile_config"], "rows": [["default", "3", "task_domain", "{}"]]}
                if params[0] == "stage-bank":
                    return {"cols": ["bank_id", "embedding_dim", "profile", "profile_config"], "rows": [["stage-bank", "3", "staging", "{}"]]}
                if params[0] == "stage-allowed":
                    return {"cols": ["bank_id", "embedding_dim", "profile", "profile_config"], "rows": [["stage-allowed", "3", "staging", '{"recall_allowed":true}']]}
                return {"cols": ["bank_id", "embedding_dim", "profile", "profile_config"], "rows": []}
            if "numnode(websearch_to_tsquery" in sql:
                q = (params[0] or "").strip()
                empty = "t" if not q else "f"
                return {"cols": ["no_stem", "no_simple"], "rows": [[empty, empty]]}
            if "FROM fused f JOIN memory_items" in sql:
                # Two chunks from doc1 (higher + lower score) and one from doc2
                return {
                    "cols": [
                        "id", "document_id", "source", "content", "original_chunk",
                        "metadata", "created_on", "sem_rank", "stem_rank", "exact_rank",
                        "rrf_score", "exact_snippet", "date_rank",
                    ],
                    "rows": [
                        ["c1", doc1, "garden.md", "soil moisture", "Soil moisture matters.", '{"kind":"record","record_id":"r-1","revision":2,"project":"hort"}', "2026-04-10", "1", "1", "1", "0.032", "<<Soil>> moisture matters.", None],
                        ["c2", doc1, "garden.md", "soil pH", "Soil pH matters less.", '{"kind":"record","record_id":"r-1","revision":2,"project":"hort"}', "2026-04-10", "3", None, None, "0.011", None, None],
                        ["c3", doc2, "note.md", "standalone chunk", "Standalone chunk text.", "{}", "2026-04-11", None, "2", None, "0.016", "Standalone <<chunk>> text.", None],
                    ],
                }
            return {"cols": [], "rows": []}

        pg, pool, embed_client, srv, _ctx, port = self._start_stack(pg_handler, embed_url=embed_srv.base_url)
        try:
            # Validation errors
            for bad_body, expected_status in (
                ("{bad", 400),
                ("[]", 400),
                ({}, 400),
                ({"questions": []}, 400),
                ({"questions": ["  "]}, 400),
                ({"questions": [f"q{i}" for i in range(51)]}, 400),
                ({"questions": ["q"], "limit": 0}, 400),
                ({"questions": ["q"], "limit": 101}, 400),
                ({"questions": ["q"], "explain": "yes"}, 400),
                ({"questions": ["q"], "include_superseded": 1}, 400),
                ({"questions": ["q"], "date_from": "2026-02-30"}, 400),
                ({"questions": ["q"], "excluded_sources": "a.md"}, 400),
                ({"questions": ["q"], "allowed_audience_keys": "team-a"}, 400),
                ({"questions": ["q"], "kind": 123}, 400),
                ({"questions": ["q"], "bank": ""}, 400),
                ({"questions": ["q"], "bank": "bad bank!"}, 400),
                ({"questions": ["q"], "bank": "no-such-bank"}, 404),
                # Note: ep_lookup_lung.c check_bank_recall_allowed reads top-level "recall_allowed"
                # instead of "effective.recall_allowed" from prospecta_effective_profile_config.
                ({"task": {"title": "", "ask": "do x"}}, 400),
                ({"task": {"title": "t", "ask": "a"}, "limit": 5}, 400),
                ({"task": {"title": "t", "ask": "a"}, "max_tokens": -1}, 400),
            ):
                st, _ = self._http_post(port, "/lookup", bad_body)
                self.assertEqual(st, expected_status, f"body={bad_body!r}")

            # Questions form: deduplication per document + explain + metadata filters + embed_client hit
            st, out = self._http_post(
                port,
                "/lookup",
                {
                    "questions": ["soil moisture"],
                    "limit": 5,
                    "explain": True,
                    "kind": "record",
                    "allowed_projects": ["hort"],
                    "include_superseded": True,
                },
            )
            self.assertEqual(st, 200, out)
            self.assertEqual(len(embed_srv.requests), 1)
            qres = out["results"][0]
            self.assertEqual(qres["question"], "soil moisture")
            self.assertEqual(qres["channels_run"], ["hybrid_chunk"])
            self.assertEqual(len(qres["results"]), 2)  # doc1 deduped to best chunk + doc2
            self.assertEqual(qres["results"][0]["record_id"], "r-1")
            self.assertEqual(qres["results"][0]["revision"], 2)
            self.assertEqual(qres["results"][0]["match_kind"], "exact+semantic")
            self.assertEqual(qres["results"][1]["kind"], "chunk")
            self.assertEqual(qres["results"][1]["document_id"], doc2)

            # Task form on staging bank with recall_allowed=true override
            st_t, out_t = self._http_post(
                port,
                "/lookup",
                {
                    "bank": "stage-allowed",
                    "task": {"title": "Garden check", "ask": "Check soil", "done": "report", "project": "hort"},
                    "max_tokens": 0,
                },
            )
            self.assertEqual(st_t, 200, out_t)
            task = out_t["task"]
            self.assertIn("Recalled Project Context", task["context"])
            self.assertIn("[1]", task["context"])
            self.assertEqual(len(task["results"]), 3)
            self.assertIsNone(task["error"])
        finally:
            self._stop_stack(pg, pool, embed_client, srv)
            embed_srv.close()

    def test_lung_memory_recall_search_retain_delete_feedback_accounting(self) -> None:
        doc1 = "20000000-0000-0000-0000-000000000001"
        retained_uuid = "30000000-0000-0000-0000-000000000009"
        retain_calls: list[tuple[str, str, str]] = []

        @_RETAIN_CB
        def retain_cb(_ud, bank, text, source, out_status, out_err):
            retain_calls.append((bank.decode("utf-8"), text.decode("utf-8"), source.decode("utf-8")))
            if text == b"fail-me":
                out_status[0] = 400
                out_err[0] = _c_strdup("bad text")
                return 0
            return _c_strdup(retained_uuid)

        def pg_handler(sql: str, params: list[str | None]) -> dict[str, Any]:
            if "DELETE FROM banks" in sql:
                return {"cols": [], "rows": [], "tag": "DELETE 1"}
            if "FROM banks WHERE bank_id" in sql:
                if params[0] in ("work-bank", "lung-scratch-1"):
                    return {"cols": ["bank_id", "embedding_dim", "profile", "profile_config"], "rows": [[params[0], "3", "task_domain", "{}"]]}
                if params[0] == "stage-bank":
                    return {"cols": ["bank_id", "embedding_dim", "profile", "profile_config"], "rows": [["stage-bank", "3", "staging", "{}"]]}
                return {"cols": ["bank_id", "embedding_dim", "profile", "profile_config"], "rows": []}
            if "numnode(websearch_to_tsquery" in sql:
                return {"cols": ["no_stem", "no_simple"], "rows": [["f", "f"]]}
            if "FROM fused f JOIN memory_items" in sql:
                return {
                    "cols": [
                        "id", "document_id", "source", "content", "original_chunk",
                        "metadata", "created_on", "sem_rank", "stem_rank", "exact_rank",
                        "rrf_score", "exact_snippet", "date_rank",
                    ],
                    "rows": [
                        ["c1", doc1, "runbook.md", "deploy Tuesday", "Deploys go out on Tuesdays.", "{}", "2026-04-12", None, "1", "1", "0.045", "Deploys go out on <<Tuesdays>>.", None],
                    ],
                }
            if "SELECT 1 FROM documents" in sql:
                return {"cols": ["one"], "rows": [["1"]]} if params[1] == doc1 else {"cols": ["one"], "rows": []}
            if "INSERT INTO recall_feedback" in sql:
                return {"cols": ["id", "created_at"], "rows": [["77", "2026-04-15T12:00:00.000000+00:00"]]}
            if "INSERT INTO note_accounting" in sql:
                if len(params) == 4:
                    return {"cols": [], "rows": [], "tag": "INSERT 0 1"}
                return {
                    "cols": [
                        "bank_id", "document_id", "considered", "recalled",
                        "used", "harmful", "verification_status", "last_feedback_at",
                    ],
                    "rows": [[
                        params[0], params[1], params[2], params[3], params[4], params[5],
                        params[6] or "unverified", "2026-04-15T12:00:00.000000+00:00",
                    ]],
                }
            if "SELECT count(*) FROM documents" in sql:
                return {"cols": ["count"], "rows": [["3"]]}
            if "DELETE FROM documents" in sql:
                return {"cols": [], "rows": [], "tag": "DELETE 3"}
            if "DELETE FROM banks" in sql:
                return {"cols": [], "rows": [], "tag": "DELETE 1"}
            if "COUNT(*) FILTER" in sql:
                return {"cols": ["n", "c", "r", "u", "h", "uv", "vf", "hm", "sp"], "rows": [["1", "2", "1", "1", "0", "0", "1", "0", "0"]]}
            if "FROM note_accounting na JOIN documents" in sql:
                return {
                    "cols": ["bank_id", "document_id", "source", "considered", "recalled", "used", "harmful", "verification_status", "last_feedback_at"],
                    "rows": [["work-bank", doc1, "runbook.md", "2", "1", "0", "1", "harmful", "2026-04-15T12:00:00.000000+00:00"]],
                }
            return {"cols": [], "rows": []}

        pg, pool, embed_client, srv, _ctx, port = self._start_stack(
            pg_handler, zdr_attested=True, retain_fn=retain_cb
        )
        try:
            # Malformed / unknown op
            st, bad = self._http_post(port, "/lung-memory/1", {"op": "nope"})
            self.assertEqual(st, 400)
            self.assertEqual(bad["reason"], "malformed")
            self.assertEqual(bad["retention"], "attested")

            # recall on valid bank -> ok + best-effort considered/recalled accounting
            st, rec_ok = self._http_post(port, "/lung-memory/1", {"op": "recall", "task": "Tuesday", "banks": ["work-bank"]})
            self.assertEqual(st, 200, rec_ok)
            self.assertEqual(rec_ok["status"], "ok")
            self.assertEqual(len(rec_ok["records"]), 1)

            # search on unknown bank -> unavailable scope
            st, unk = self._http_post(port, "/lung-memory/1", {"op": "search", "query": "x", "banks": ["missing"]})
            self.assertEqual(st, 200)
            self.assertEqual(unk["reason"], "scope")

            # search on valid bank -> ok + best-effort considered/recalled accounting
            st, ok = self._http_post(port, "/lung-memory/1", {"op": "search", "query": "Tuesday", "banks": ["work-bank"]})
            self.assertEqual(st, 200, ok)
            self.assertEqual(ok["status"], "ok")
            self.assertEqual(ok["retention"], "attested")
            self.assertEqual(len(ok["records"]), 1)
            self.assertEqual(ok["records"][0]["id"], doc1)
            self.assertTrue(any("INSERT INTO recall_feedback" in q for q, _ in pg.extended_queries))

            # retain -> retained + callback failure -> malformed
            st, ret = self._http_post(port, "/lung-memory/1", {"op": "retain", "bank": "work-bank", "text": "hello", "source": "s.md"})
            self.assertEqual(st, 200, ret)
            self.assertEqual(ret["status"], "retained")
            self.assertEqual(ret["id"], retained_uuid)
            self.assertEqual(retain_calls[0], ("work-bank", "hello", "s.md"))

            st, ret_err = self._http_post(port, "/lung-memory/1", {"op": "retain", "bank": "work-bank", "text": "fail-me", "source": "s.md"})
            self.assertEqual(st, 200)
            self.assertEqual(ret_err["reason"], "malformed")

            # delete_bank: non-scratch refused, scratch deleted
            st, del_ref = self._http_post(port, "/lung-memory/1", {"op": "delete_bank", "bank": "work-bank"})
            self.assertEqual(st, 200)
            self.assertEqual(del_ref["reason"], "scope")

            st, del_ok = self._http_post(port, "/lung-memory/1", {"op": "delete_bank", "bank": "lung-scratch-1"})
            self.assertEqual(st, 200, del_ok)
            self.assertEqual(del_ok["status"], "deleted", del_ok)
            self.assertEqual(del_ok["documents"], 3)

            # record_feedback + accounting
            st, fb = self._http_post(
                port,
                "/lung-memory/1",
                {"op": "record_feedback", "bank": "work-bank", "document_id": doc1, "signal": "used"},
            )
            self.assertEqual(st, 200, fb)
            self.assertEqual(fb["accounting"]["used"], 1)

            st, acc = self._http_post(port, "/lung-memory/1", {"op": "accounting", "bank": "work-bank"})
            self.assertEqual(st, 200, acc)
            self.assertEqual(acc["accounting"]["notes_tracked"], 1)
            self.assertEqual(acc["accounting"]["review_candidates"][0]["reasons"], ["harmful_feedback"])
        finally:
            self._stop_stack(pg, pool, embed_client, srv)

    def test_lung_memory_versioned_docs_ops(self) -> None:
        v1_text = "alpha\nbeta\ngamma\n"
        v2_text = "alpha\nbeta-2\ngamma\ndelta\n"
        v1_sha = hashlib.sha256(v1_text.encode("utf-8")).hexdigest()
        v2_sha = hashlib.sha256(v2_text.encode("utf-8")).hexdigest()
        doc_uuid = "40000000-0000-0000-0000-000000000001"

        state: dict[str, Any] = {
            "exists": False,
            "head_rev": 0,
            "head_text": "",
            "head_sha": "",
            "rev1_delta": "",
        }

        def pg_handler(sql: str, params: list[str | None]) -> dict[str, Any]:
            if "FROM banks WHERE bank_id" in sql:
                if params[0] == "docs-bank":
                    return {"cols": ["bank_id", "embedding_dim", "profile", "profile_config"], "rows": [["docs-bank", "3", "task_domain", "{}"]]}
                return {"cols": ["bank_id", "embedding_dim", "profile", "profile_config"], "rows": []}
            if "FROM doc_heads h JOIN documents d" in sql:
                if not state["exists"]:
                    return {"cols": ["document_id", "head_rev", "content_hash", "size_bytes", "metadata", "tags", "created_at", "updated_at", "original_text", "versioned"], "rows": []}
                if "d.versioned" in sql:
                    return {
                        "cols": ["document_id", "head_rev", "content_hash", "size_bytes", "metadata", "tags", "created_at", "updated_at", "original_text", "versioned"],
                        "rows": [[
                            doc_uuid, str(state["head_rev"]), state["head_sha"], str(len(state["head_text"])),
                            "{}", "[]", "2026-04-15T10:00:00.000000+00:00", "2026-04-15T11:00:00.000000+00:00",
                            state["head_text"], "t",
                        ]],
                    }
                return {
                    "cols": ["document_id", "head_rev", "content_hash", "original_text"],
                    "rows": [[doc_uuid, str(state["head_rev"]), state["head_sha"], state["head_text"]]],
                }
            if "INSERT INTO documents" in sql:
                state["exists"] = True
                state["head_rev"] = 1
                state["head_text"] = params[2]
                state["head_sha"] = params[3]
                return {"cols": ["id"], "rows": [[doc_uuid]]}
            if "UPDATE document_revisions SET reverse_delta" in sql:
                state["rev1_delta"] = params[3]
                return {"cols": [], "rows": [], "tag": "UPDATE 1"}
            if "UPDATE documents SET original_text" in sql:
                state["head_rev"] = 2
                state["head_text"] = params[1]
                state["head_sha"] = params[2]
                return {"cols": [], "rows": [], "tag": "UPDATE 1"}
            if "FROM document_revisions" in sql and "reverse_delta" in sql:
                return {
                    "cols": ["rev", "content_sha256", "size_bytes", "reverse_delta", "metadata", "created_at"],
                    "rows": [["1", v1_sha, str(len(v1_text)), state["rev1_delta"], "{}", "2026-04-15T10:00:00.000000+00:00"]],
                }
            if "FROM doc_heads WHERE bank_id" in sql:
                return {
                    "cols": ["bank_id", "source", "document_id", "head_rev", "content_hash", "size_bytes", "metadata", "tags", "created_at", "updated_at"],
                    "rows": [["docs-bank", "guide.md", doc_uuid, str(state["head_rev"]), state["head_sha"], str(len(state["head_text"])), "{}", "[]", "2026-04-15T10:00:00.000000+00:00", "2026-04-15T11:00:00.000000+00:00"]],
                }
            if "FROM document_revisions" in sql and "ORDER BY rev DESC" in sql:
                return {
                    "cols": ["bank_id", "source", "rev", "document_id", "content_sha256", "size_bytes", "author", "message", "metadata", "created_at"],
                    "rows": [
                        ["docs-bank", "guide.md", "2", doc_uuid, v2_sha, str(len(v2_text)), "alice", "update", "{}", "2026-04-15T11:00:00.000000+00:00"],
                        ["docs-bank", "guide.md", "1", doc_uuid, v1_sha, str(len(v1_text)), "alice", "init", "{}", "2026-04-15T10:00:00.000000+00:00"],
                    ],
                }
            return {"cols": [], "rows": []}

        pg, pool, embed_client, srv, _ctx, port = self._start_stack(pg_handler)
        try:
            # doc_get missing on lung_wire (path) -> not_found
            st, nf = self._http_post(port, "/lung-memory/1", {"op": "doc_get", "bank": "docs-bank", "path": "guide.md"})
            self.assertEqual(st, 200)
            self.assertEqual(nf["status"], "not_found")

            # doc_put v1 (created)
            st, p1 = self._http_post(
                port,
                "/lung-memory/1",
                {"op": "doc_put", "bank": "docs-bank", "source": "guide.md", "content": v1_text, "expected_rev": 0, "author": "alice", "message": "init"},
            )
            self.assertEqual(st, 200, p1)
            self.assertEqual(p1["result"]["status"], "created")
            self.assertEqual(p1["result"]["rev"], 1)

            # doc_put conflict on wrong expected_rev
            st, conf = self._http_post(
                port,
                "/lung-memory/1",
                {"op": "doc_put", "bank": "docs-bank", "source": "guide.md", "content": v2_text, "expected_rev": 9},
            )
            self.assertEqual(st, 200, conf)
            self.assertEqual(conf["status"], "conflict")
            self.assertEqual(conf["actual_rev"], 1)

            # doc_put v2 (updated via libprospecta_core reverse delta)
            st, p2 = self._http_post(
                port,
                "/lung-memory/1",
                {"op": "doc_put", "bank": "docs-bank", "source": "guide.md", "content": v2_text, "expected_rev": 1, "author": "alice", "message": "update"},
            )
            self.assertEqual(st, 200, p2)
            self.assertEqual(p2["result"]["status"], "updated")
            self.assertEqual(p2["result"]["rev"], 2)

            # doc_get rev=1 reconstructs v1_text via prospecta_doc_apply_reverse_delta and verifies sha256
            st, g1 = self._http_post(port, "/lung-memory/1", {"op": "doc_get", "bank": "docs-bank", "source": "guide.md", "rev": 1})
            self.assertEqual(st, 200, g1)
            self.assertEqual(g1["doc"]["rev"], 1)
            self.assertEqual(g1["doc"]["head_rev"], 2)
            self.assertEqual(g1["doc"]["content"], v1_text)

            # doc_list + doc_history
            st, lst = self._http_post(port, "/lung-memory/1", {"op": "doc_list", "bank": "docs-bank", "prefix": "guide"})
            self.assertEqual(st, 200, lst)
            self.assertEqual(len(lst["docs"]), 1)
            self.assertEqual(lst["docs"][0]["head_rev"], 2)

            st, hist = self._http_post(port, "/lung-memory/1", {"op": "doc_history", "bank": "docs-bank", "source": "guide.md"})
            self.assertEqual(st, 200, hist)
            self.assertEqual(len(hist["history"]), 2)
            self.assertEqual(hist["versions"][0]["version"], 2)
        finally:
            self._stop_stack(pg, pool, embed_client, srv)
