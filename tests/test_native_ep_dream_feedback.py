"""Standalone C23 compile + ctypes Tier 1 tests for /feedback, /accounting, and /dream."""
from __future__ import annotations

import ctypes
import http.client
import json
import os
import re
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
_EP_C = _NATIVE_DIR / "ep_dream_feedback.c"
_EP_H = _NATIVE_DIR / "ep_dream_feedback.h"
_BUILD_CORE_SH = _REPO_ROOT / "scripts" / "build_core.sh"

_LEAN_CANDIDATES = (
    Path.home() / ".local/share/mise/installs/github-leanprover-lean4/4.35.0/bin",
    Path("/home/dt/.local/share/mise/installs/github-leanprover-lean4/4.35.0/bin"),
    Path.home() / ".elan/toolchains/leanprover--lean4---4.35.0/bin",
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


def _has_native_deps() -> bool:
    if _find_c_compiler() is None or not _has_libpq():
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


_PROMOTE_CB = ctypes.CFUNCTYPE(
    ctypes.c_void_p,
    ctypes.c_void_p,
    ctypes.c_char_p,
    ctypes.c_char_p,
    ctypes.c_char_p,
    ctypes.c_char_p,
    ctypes.c_char_p,
    ctypes.c_char_p,
    ctypes.c_char_p,
    ctypes.POINTER(ctypes.c_void_p),
)


class _EpDreamFeedbackCtx(ctypes.Structure):
    _fields_ = [
        ("pool", ctypes.c_void_p),
        ("default_bank_id", ctypes.c_char_p),
        ("promote_fn", ctypes.c_void_p),
        ("promote_user_data", ctypes.c_void_p),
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
            # table_oid=0, attnum=0, type_oid=25 (TEXT), typlen=-1, typmod=-1, format=0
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
            # Startup / SSLRequest handshake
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


class TestNativeEpDreamFeedbackArtifacts(unittest.TestCase):
    def test_required_sources_exist(self) -> None:
        self.assertTrue(_EP_H.is_file(), f"missing {_EP_H}")
        self.assertTrue(_EP_C.is_file(), f"missing {_EP_C}")


@unittest.skipUnless(_has_native_deps(), "C23 compiler, libpq headers, and Lean 4.35 / libprospecta_core.so required")
class TestNativeEpDreamFeedback(unittest.TestCase):
    _tmpdir: tempfile.TemporaryDirectory[str]
    _lib: ctypes.CDLL
    _core_lib: ctypes.CDLL

    @classmethod
    def setUpClass(cls) -> None:
        cc = _find_c_compiler()
        assert cc is not None
        cls._tmpdir = tempfile.TemporaryDirectory(prefix="prospecta_ep_df_test_")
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

        # Load core first with RTLD_GLOBAL so Lean symbols are available.
        cls._core_lib = ctypes.CDLL(str(core_so), mode=ctypes.RTLD_GLOBAL)

        so_path = tmp_dir / "libprospecta_ep_dream_feedback_test.so"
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
            str(_NATIVE_DIR / "http_server.c"),
            str(_EP_C),
            f"-Wl,-rpath,{core_dir}",
            f"-L{core_dir}",
            f"-l{core_name}",
            "-lpq",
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

        lib.prospecta_http_server_create.argtypes = [ctypes.POINTER(_HttpServerConfig)]
        lib.prospecta_http_server_create.restype = ctypes.c_void_p
        lib.prospecta_http_server_port.argtypes = [ctypes.c_void_p]
        lib.prospecta_http_server_port.restype = ctypes.c_uint16
        lib.prospecta_http_server_start.argtypes = [ctypes.c_void_p]
        lib.prospecta_http_server_start.restype = ctypes.c_int
        lib.prospecta_http_server_destroy.argtypes = [ctypes.c_void_p]
        lib.prospecta_http_server_destroy.restype = None

        lib.prospecta_ep_handle_feedback.argtypes = [
            ctypes.POINTER(_HttpRequest),
            ctypes.POINTER(_HttpResponse),
            ctypes.c_void_p,
        ]
        lib.prospecta_ep_handle_feedback.restype = None
        lib.prospecta_ep_handle_accounting.argtypes = [
            ctypes.POINTER(_HttpRequest),
            ctypes.POINTER(_HttpResponse),
            ctypes.c_void_p,
        ]
        lib.prospecta_ep_handle_accounting.restype = None
        lib.prospecta_ep_handle_dream.argtypes = [
            ctypes.POINTER(_HttpRequest),
            ctypes.POINTER(_HttpResponse),
            ctypes.c_void_p,
        ]
        lib.prospecta_ep_handle_dream.restype = None

        lib.prospecta_ep_dream_feedback_register.argtypes = [
            ctypes.c_void_p,
            ctypes.POINTER(_EpDreamFeedbackCtx),
        ]
        lib.prospecta_ep_dream_feedback_register.restype = ctypes.c_int

        cls._lib = lib

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmpdir.cleanup()

    def _start_stack(
        self,
        pg_handler,
        *,
        default_bank_id: bytes | None = b"default",
        promote_fn: Any = None,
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

        srv_cfg = _HttpServerConfig(host=b"127.0.0.1", port=0, num_workers=2)
        srv = self._lib.prospecta_http_server_create(ctypes.byref(srv_cfg))
        self.assertTrue(srv)

        ctx = _EpDreamFeedbackCtx(
            pool=pool,
            default_bank_id=default_bank_id,
            promote_fn=ctypes.cast(promote_fn, ctypes.c_void_p) if promote_fn is not None else None,
            promote_user_data=None,
        )
        self.assertEqual(self._lib.prospecta_ep_dream_feedback_register(srv, ctypes.byref(ctx)), 0)
        self.assertEqual(self._lib.prospecta_http_server_start(srv), 0)
        port = self._lib.prospecta_http_server_port(srv)
        return pg, pool, srv, ctx, port

    def _stop_stack(self, pg: _MockPgServer, pool: ctypes.c_void_p, srv: ctypes.c_void_p) -> None:
        self._lib.prospecta_http_server_destroy(srv)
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
        ctx = _EpDreamFeedbackCtx(pool=None, default_bank_id=None, promote_fn=None, promote_user_data=None)
        self.assertEqual(lib.prospecta_ep_dream_feedback_register(None, ctypes.byref(ctx)), -1)

        srv_cfg = _HttpServerConfig(host=b"127.0.0.1", port=0, num_workers=1)
        srv = lib.prospecta_http_server_create(ctypes.byref(srv_cfg))
        self.assertTrue(srv)
        try:
            self.assertEqual(lib.prospecta_ep_dream_feedback_register(srv, None), -1)
            self.assertEqual(lib.prospecta_ep_dream_feedback_register(srv, ctypes.byref(ctx)), 0)
            self.assertEqual(lib.prospecta_http_server_start(srv), 0)
            port = lib.prospecta_http_server_port(srv)

            for method, path, payload in (
                ("POST", "/feedback", {}),
                ("GET", "/accounting", None),
                ("POST", "/dream", {}),
            ):
                st, data = self._http_req(port, method, path, payload)
                self.assertEqual(st, 503)
                self.assertEqual(data["error"], "database pool not configured")
        finally:
            lib.prospecta_http_server_destroy(srv)

    def test_post_feedback_validation_and_signals(self) -> None:
        doc_uuid = "12345678-1234-5678-9abc-1234567890ab"
        doc_hex_upper = "12345678123456789ABC1234567890AB"
        missing_doc = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"

        def pg_handler(sql: str, params: list[str | None]) -> dict[str, Any]:
            if "FROM banks WHERE bank_id" in sql:
                if params[0] in ("default", "alt-bank"):
                    return {"cols": ["profile", "profile_config"], "rows": [["task_domain", "{}"]]}
                return {"cols": ["profile", "profile_config"], "rows": []}
            if "SELECT 1 FROM documents" in sql:
                if params[1] == doc_uuid:
                    return {"cols": ["one"], "rows": [["1"]]}
                return {"cols": ["one"], "rows": []}
            if "INSERT INTO recall_feedback" in sql:
                return {"cols": ["id", "created_at"], "rows": [["42", "2026-04-15T12:00:00.000000+00:00"]]}
            if "INSERT INTO note_accounting" in sql:
                return {
                    "cols": [
                        "bank_id", "document_id", "considered", "recalled",
                        "used", "harmful", "verification_status", "last_feedback_at",
                    ],
                    "rows": [[
                        params[0], params[1],
                        params[2], params[3], params[4], params[5],
                        params[6] or "unverified",
                        "2026-04-15T12:00:00.000000+00:00",
                    ]],
                }
            return {"cols": [], "rows": []}

        pg, pool, srv, _ctx, port = self._start_stack(pg_handler)
        try:
            # Validation errors
            for bad_body, expected_status in (
                ("{not json", 400),
                ("[]", 400),
                ({}, 400),
                ({"document_id": "not-a-uuid", "signal": "used"}, 400),
                ({"document_id": doc_uuid}, 400),
                ({"document_id": doc_uuid, "signal": "bogus"}, 400),
                ({"document_id": doc_uuid, "signal": "used", "context": [1, 2]}, 400),
                ({"document_id": doc_uuid, "signal": "used", "bank": ""}, 400),
                ({"document_id": doc_uuid, "signal": "used", "bank": "bad bank!"}, 400),
                ({"document_id": doc_uuid, "signal": "used", "bank": "missing-bank"}, 404),
                ({"document_id": missing_doc, "signal": "used"}, 404),
            ):
                st, _ = self._http_req(port, "POST", "/feedback", bad_body)
                self.assertEqual(st, expected_status, f"body={bad_body!r}")

            # 32-char uppercase UUID canonicalization + signal effects
            st, data = self._http_req(
                port,
                "POST",
                "/feedback",
                {
                    "document_id": doc_hex_upper,
                    "signal": "harmful",
                    "bank": "alt-bank",
                    "context": {"query": "test"},
                },
            )
            self.assertEqual(st, 200, data)
            self.assertEqual(data["status"], "ok")
            acct = data["accounting"]
            self.assertEqual(acct["feedback_id"], 42)
            self.assertEqual(acct["bank_id"], "alt-bank")
            self.assertEqual(acct["document_id"], doc_uuid)
            self.assertEqual(acct["harmful"], 1)
            self.assertEqual(acct["verification_status"], "harmful")

            # Verify verified signal sets next_status='verified'
            st2, data2 = self._http_req(
                port,
                "POST",
                "/feedback",
                {"document_id": doc_uuid, "signal": "verified"},
            )
            self.assertEqual(st2, 200, data2)
            self.assertEqual(data2["accounting"]["verification_status"], "verified")
            self.assertIn("COMMIT", pg.simple_queries)
            self.assertIn("ROLLBACK", pg.simple_queries)
        finally:
            self._stop_stack(pg, pool, srv)

    def test_get_accounting_validation_summary_and_candidates(self) -> None:
        def pg_handler(sql: str, params: list[str | None]) -> dict[str, Any]:
            if "FROM banks WHERE bank_id" in sql:
                if params[0] in ("default", "bank-a"):
                    return {"cols": ["profile", "profile_config"], "rows": [["task_domain", "{}"]]}
                return {"cols": ["profile", "profile_config"], "rows": []}
            if "notes_tracked" in sql:
                return {
                    "cols": [
                        "notes_tracked", "considered", "recalled", "used", "harmful",
                        "unverified", "verified", "harmful_cnt", "superseded",
                    ],
                    "rows": [["5", "20", "10", "4", "1", "3", "1", "1", "0"]],
                }
            if "review_candidates" in sql or "JOIN documents d ON d.id = na.document_id" in sql:
                return {
                    "cols": [
                        "bank_id", "document_id", "source",
                        "considered", "recalled", "used", "harmful",
                        "verification_status", "last_feedback_at",
                    ],
                    "rows": [
                        [
                            "bank-a",
                            "11111111-1111-1111-1111-111111111111",
                            "note-1.md",
                            "5", "4", "0", "1",
                            "unverified",
                            "2026-04-15T10:00:00.000000+00:00",
                        ],
                        [
                            "bank-a",
                            "22222222-2222-2222-2222-222222222222",
                            None,
                            "3", "3", "0", "0",
                            "unverified",
                            None,
                        ],
                    ],
                }
            return {"cols": [], "rows": []}

        pg, pool, srv, _ctx, port = self._start_stack(pg_handler)
        try:
            for bad_path, expected_status in (
                ("/accounting?limit=0", 400),
                ("/accounting?limit=501", 400),
                ("/accounting?limit=abc", 400),
                ("/accounting?bank=bad%20bank", 400),
                ("/accounting?bank=no-such-bank", 404),
            ):
                st, _ = self._http_req(port, "GET", bad_path)
                self.assertEqual(st, expected_status, f"path={bad_path}")

            st, data = self._http_req(port, "GET", "/accounting?bank=bank-a&limit=10")
            self.assertEqual(st, 200, data)
            self.assertEqual(data["status"], "ok")
            acct = data["accounting"]
            self.assertEqual(acct["notes_tracked"], 5)
            self.assertEqual(acct["by_status"]["unverified"], 3)
            self.assertEqual(len(acct["review_candidates"]), 2)
            self.assertEqual(
                acct["review_candidates"][0]["reasons"],
                ["harmful_feedback", "recalled_without_use"],
            )
            self.assertEqual(
                acct["review_candidates"][1]["reasons"],
                ["recalled_without_use"],
            )
            self.assertIsNone(acct["review_candidates"][1]["source"])
        finally:
            self._stop_stack(pg, pool, srv)

    def test_post_dream_validation_dry_run_merge_and_retire(self) -> None:
        d1 = "10000000-0000-0000-0000-000000000001"
        d2 = "10000000-0000-0000-0000-000000000002"
        d3 = "10000000-0000-0000-0000-000000000003"
        d4 = "10000000-0000-0000-0000-000000000004"

        def pg_handler(sql: str, params: list[str | None]) -> dict[str, Any]:
            if "FROM banks WHERE bank_id" in sql:
                if params[0] == "default":
                    return {"cols": ["profile", "profile_config"], "rows": [["task_domain", '{"window":14,"retention_days":30}']]}
                if params[0] == "lived-bank":
                    return {"cols": ["profile", "profile_config"], "rows": [["lived_experience", '{"window":14}']]}
                if params[0] == "staging-target":
                    return {"cols": ["profile", "profile_config"], "rows": [["staging", "{}"]]}
                return {"cols": ["profile", "profile_config"], "rows": []}
            if "FROM documents d" in sql:
                return {
                    "cols": [
                        "id", "source", "original_text", "document_metadata", "tags",
                        "embedding", "exact_tsv", "considered", "recalled", "used",
                        "harmful", "verification_status", "created_on", "created_at",
                    ],
                    "rows": [
                        # Near-duplicate pair (cosine=1.0, used=5 vs used=1)
                        [d1, "s1.md", "alpha beta gamma", "{}", "[]", "[1.0,0.0,0.0]", "'alpha':1 'beta':2", "5", "5", "5", "0", "verified", "2026-04-14", "2026-04-14"],
                        [d2, "s2.md", "alpha beta gamma", "{}", "[]", "[1.0,0.0,0.0]", "'alpha':1 'beta':2", "2", "2", "1", "0", "unverified", "2026-04-14", "2026-04-14"],
                        # Harmful note inside window -> retire
                        [d3, "s3.md", "harmful note", "{}", "[]", "[0.0,1.0,0.0]", "'harmful':1", "3", "3", "0", "2", "harmful", "2026-04-14", "2026-04-14"],
                        # Already superseded note -> excluded when include_superseded=false
                        [d4, "s4.md", "old note", "{}", "[]", "[0.0,0.0,1.0]", "'old':1", "1", "1", "0", "0", "superseded", "2026-04-14", "2026-04-14"],
                    ],
                }
            if "UPDATE documents" in sql:
                return {"cols": [], "rows": [], "tag": "UPDATE 1"}
            if "INSERT INTO recall_feedback" in sql:
                return {"cols": ["id", "created_at"], "rows": [["101", "2026-04-15T12:00:00.000000+00:00"]]}
            if "INSERT INTO note_accounting" in sql:
                return {
                    "cols": ["bank_id", "document_id", "considered", "recalled", "used", "harmful", "verification_status", "last_feedback_at"],
                    "rows": [[params[0], params[1], "0", "0", "0", "0", "superseded", "2026-04-15T12:00:00.000000+00:00"]],
                }
            return {"cols": [], "rows": []}

        pg, pool, srv, _ctx, port = self._start_stack(pg_handler)
        try:
            # Validation errors
            for bad_body, expected_status in (
                ("not json", 400),
                ({"bank": ""}, 400),
                ({"dry_run": "yes"}, 400),
                ({"include_superseded": 1}, 400),
                ({"include_harmful": "no"}, 400),
                ({"target_bank": "default"}, 400),
                ({"cosine_threshold": 0.0}, 400),
                ({"jaccard_threshold": 1.5}, 400),
                ({"promote_used_min": 0}, 400),
                ({"limit": 5001}, 400),
                ({"as_of_date": "2026-02-30"}, 400),
                ({"bank": "no-such-bank"}, 404),
                ({"target_bank": "no-such-target"}, 404),
                ({"target_bank": "staging-target"}, 400),
            ):
                st, _ = self._http_req(port, "POST", "/dream", bad_body)
                self.assertEqual(st, expected_status, f"body={bad_body!r}")

            # 1. dry_run=true -> proposals planned, ROLLBACK issued, applied_total=0
            st, rep = self._http_req(port, "POST", "/dream", {"as_of_date": "2026-04-15", "dry_run": True})
            self.assertEqual(st, 200, rep)
            self.assertTrue(rep["dry_run"])
            self.assertEqual(rep["summary"]["notes_scanned"], 4)
            self.assertEqual(rep["summary"]["superseded_excluded"], 1)
            self.assertEqual(rep["summary"]["merge"], 1)
            self.assertEqual(rep["summary"]["retire"], 1)
            self.assertEqual(rep["summary"]["applied_total"], 0)
            for p in rep["proposals"]:
                self.assertRegex(p["proposal_id"], re.compile(r"^[0-9a-f]{16}$"))
            self.assertNotIn("COMMIT", pg.simple_queries)

            # 2. dry_run=false -> merge + retire applied and COMMITted
            st2, rep2 = self._http_req(port, "POST", "/dream", {"as_of_date": "2026-04-15", "dry_run": False})
            self.assertEqual(st2, 200, rep2)
            self.assertFalse(rep2["dry_run"])
            self.assertEqual(rep2["summary"]["applied_merge"], 1)
            self.assertEqual(rep2["summary"]["applied_retire"], 1)
            self.assertEqual(rep2["summary"]["applied_total"], 2)
            self.assertIn("COMMIT", pg.simple_queries)

            # 3. lived_experience guardrail blocks retire when dry_run=false
            st3, rep3 = self._http_req(
                port,
                "POST",
                "/dream",
                {"bank": "lived-bank", "as_of_date": "2026-04-15", "dry_run": False},
            )
            self.assertEqual(st3, 200, rep3)
            self.assertEqual(rep3["summary"]["applied_retire"], 0)
            self.assertGreaterEqual(rep3["summary"]["blocked"], 1)
            retires = [p for p in rep3["proposals"] if p["kind"] == "retire"]
            self.assertEqual(len(retires), 1)
            self.assertFalse(retires[0]["applied"])
            self.assertEqual(retires[0]["blocked_reason"], "lived_experience_protected")
        finally:
            self._stop_stack(pg, pool, srv)

    def test_post_dream_staging_promote_callback(self) -> None:
        staging_doc = "20000000-0000-0000-0000-000000000001"
        promoted_uuid = "30000000-0000-0000-0000-000000000009"
        promote_calls: list[dict[str, str]] = []
        should_fail = {"flag": False}

        @_PROMOTE_CB
        def promote_cb(
            _ud,
            target_bank_id,
            source_bank_id,
            document_id,
            source,
            content,
            tags_json,
            metadata_json,
            out_err_ptr,
        ):
            promote_calls.append({
                "target": target_bank_id.decode("utf-8"),
                "source_bank": source_bank_id.decode("utf-8"),
                "document_id": document_id.decode("utf-8"),
                "source": source.decode("utf-8"),
                "content": content.decode("utf-8"),
                "tags": tags_json.decode("utf-8"),
                "meta": metadata_json.decode("utf-8"),
            })
            if should_fail["flag"]:
                out_err_ptr[0] = _c_strdup("embedder unavailable")
                return 0
            return _c_strdup(promoted_uuid)

        def pg_handler(sql: str, params: list[str | None]) -> dict[str, Any]:
            if "FROM banks WHERE bank_id" in sql:
                if params[0] == "staging-bank":
                    return {"cols": ["profile", "profile_config"], "rows": [["staging", '{"window":14,"promote_to":"prod-bank","retention_days":30}']]}
                if params[0] == "prod-bank":
                    return {"cols": ["profile", "profile_config"], "rows": [["task_domain", "{}"]]}
                return {"cols": ["profile", "profile_config"], "rows": []}
            if "FROM documents d" in sql:
                return {
                    "cols": [
                        "id", "source", "original_text", "document_metadata", "tags",
                        "embedding", "exact_tsv", "considered", "recalled", "used",
                        "harmful", "verification_status", "created_on", "created_at",
                    ],
                    "rows": [
                        [staging_doc, "staging-note.md", "useful staging fact", '{"k":1}', '["tag1"]', "[1.0,0.0]", "'useful':1", "4", "3", "2", "0", "verified", "2026-04-14", "2026-04-14"],
                    ],
                }
            if "INSERT INTO recall_feedback" in sql:
                return {"cols": ["id", "created_at"], "rows": [["202", "2026-04-15T12:00:00.000000+00:00"]]}
            if "INSERT INTO note_accounting" in sql:
                return {
                    "cols": ["bank_id", "document_id", "considered", "recalled", "used", "harmful", "verification_status", "last_feedback_at"],
                    "rows": [[params[0], params[1], "0", "0", "0", "0", "superseded", "2026-04-15T12:00:00.000000+00:00"]],
                }
            return {"cols": [], "rows": []}

        pg, pool, srv, _ctx, port = self._start_stack(
            pg_handler,
            default_bank_id=b"staging-bank",
            promote_fn=promote_cb,
        )
        try:
            st, rep = self._http_req(
                port,
                "POST",
                "/dream",
                {"bank": "staging-bank", "target_bank": "prod-bank", "as_of_date": "2026-04-15", "dry_run": False},
            )
            self.assertEqual(st, 200, rep)
            self.assertEqual(rep["summary"]["applied_promote_from_staging"], 1, rep)
            self.assertEqual(len(promote_calls), 1)
            self.assertEqual(promote_calls[0]["target"], "prod-bank")
            self.assertEqual(promote_calls[0]["document_id"], staging_doc)
            prop = rep["proposals"][0]
            self.assertEqual(prop["kind"], "promote_from_staging")
            self.assertTrue(prop["applied"])
            self.assertEqual(prop["provenance"]["promoted_document_id"], promoted_uuid)

            # Callback error -> 503
            should_fail["flag"] = True
            st_err, err_data = self._http_req(
                port,
                "POST",
                "/dream",
                {"bank": "staging-bank", "target_bank": "prod-bank", "as_of_date": "2026-04-15", "dry_run": False},
            )
            self.assertEqual(st_err, 503)
            self.assertIn("embedder unavailable", err_data["error"])
        finally:
            self._stop_stack(pg, pool, srv)
