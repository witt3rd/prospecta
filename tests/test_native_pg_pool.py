"""Tests for the C23 bounded thread-safe libpq connection pool."""
from __future__ import annotations

import ctypes
import os
import shutil
import socket
import struct
import subprocess
import tempfile
import threading
import time
import unittest
from pathlib import Path

_REPO_ROOT = Path(__file__).resolve().parent.parent
_POOL_C = _REPO_ROOT / "native" / "pg_pool.c"
_POOL_H = _REPO_ROOT / "native" / "pg_pool.h"

STATUS_OK = 0
STATUS_ERR_INVALID_ARG = 1
STATUS_ERR_OOM = 2
STATUS_ERR_CLOSED = 3
STATUS_ERR_TIMEOUT = 4
STATUS_ERR_CONNECT = 5
STATUS_ERR_SCHEMA = 6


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


class _PgPoolStats(ctypes.Structure):
    _fields_ = [
        ("max_size", ctypes.c_uint32),
        ("open_connections", ctypes.c_uint32),
        ("in_use", ctypes.c_uint32),
        ("idle", ctypes.c_uint32),
        ("closed", ctypes.c_bool),
    ]


def _pick_cc() -> str | None:
    for name in ("clang", "gcc", "cc"):
        found = shutil.which(name)
        if found is not None:
            return found
    return None


def _libpq_available() -> bool:
    if _pick_cc() is None:
        return False
    return (
        Path("/usr/include/libpq-fe.h").is_file()
        or Path("/usr/include/postgresql/libpq-fe.h").is_file()
        or shutil.which("pg_config") is not None
    )


def _find_libpq_include_flags() -> list[str]:
    if Path("/usr/include/libpq-fe.h").is_file():
        return []
    if Path("/usr/include/postgresql/libpq-fe.h").is_file():
        return ["-I", "/usr/include/postgresql"]
    pg_cfg = shutil.which("pg_config")
    if pg_cfg is not None:
        inc = subprocess.check_output([pg_cfg, "--includedir"], text=True).strip()
        if inc:
            return ["-I", inc]
    return []


class _MockPgServer:
    """Minimal PostgreSQL v3 wire-protocol server for testing libpq pooling without Postgres."""

    def __init__(self, *, accept_delay_s: float = 0.0) -> None:
        self._accept_delay_s = accept_delay_s
        self._sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._sock.bind(("127.0.0.1", 0))
        self._sock.listen(32)
        self._sock.settimeout(0.05)
        self.port = self._sock.getsockname()[1]

        self._stop = threading.Event()
        self._lock = threading.Lock()
        self.accepted_connections = 0
        self.active_connections = 0
        self.startup_params: list[dict[str, str]] = []
        self.queries: list[str] = []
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

    def _send_ready_for_query(self, conn: socket.socket, tx_status: bytes = b"I") -> None:
        conn.sendall(self._msg(b"Z", tx_status))

    def _handle_client(self, conn: socket.socket) -> None:
        with self._lock:
            self.accepted_connections += 1
            self.active_connections += 1
        in_tx = False
        try:
            if self._accept_delay_s > 0.0:
                time.sleep(self._accept_delay_s)

            conn.settimeout(0.5)
            # Startup / optional SSLRequest loop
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
                    raw_params = body[4:].split(b"\x00")
                    params: dict[str, str] = {}
                    for i in range(0, len(raw_params) - 1, 2):
                        k = raw_params[i].decode("utf-8", errors="replace")
                        v = raw_params[i + 1].decode("utf-8", errors="replace")
                        if k:
                            params[k] = v
                    with self._lock:
                        self.startup_params.append(params)
                    # AuthenticationOk + ReadyForQuery
                    conn.sendall(self._msg(b"R", struct.pack("!I", 0)))
                    conn.sendall(self._msg(b"K", struct.pack("!II", os.getpid() & 0xFFFFFFFF, 1)))
                    self._send_ready_for_query(conn, b"I")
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
                        self.queries.append(sql)
                    upper = sql.strip().upper()
                    if upper.startswith("BEGIN"):
                        in_tx = True
                        conn.sendall(self._msg(b"C", b"BEGIN\x00"))
                    elif upper.startswith("ROLLBACK"):
                        in_tx = False
                        conn.sendall(self._msg(b"C", b"ROLLBACK\x00"))
                    elif upper.startswith("COMMIT"):
                        in_tx = False
                        conn.sendall(self._msg(b"C", b"COMMIT\x00"))
                    else:
                        conn.sendall(self._msg(b"C", b"SELECT 1\x00"))
                    self._send_ready_for_query(conn, b"T" if in_tx else b"I")
        except OSError:
            pass
        finally:
            try:
                conn.close()
            except OSError:
                pass
            with self._lock:
                self.active_connections -= 1

    def close(self) -> None:
        self._stop.set()
        try:
            self._sock.close()
        except OSError:
            pass
        self._accept_thread.join(timeout=2.0)
        for t in self._client_threads:
            t.join(timeout=1.0)


@unittest.skipUnless(_libpq_available(), "C23 compiler and libpq headers required")
class TestNativePgPool(unittest.TestCase):
    _tmpdir: tempfile.TemporaryDirectory[str]
    _lib: ctypes.CDLL

    @classmethod
    def setUpClass(cls) -> None:
        cc = _pick_cc()
        assert cc is not None
        cls._tmpdir = tempfile.TemporaryDirectory(prefix="prospecta_pg_pool_test_")
        so_path = Path(cls._tmpdir.name) / "libprospecta_pg_pool.so"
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
            "-I",
            str(_POOL_H.parent),
            *inc_flags,
            str(_POOL_C),
            "-lpq",
            "-lpthread",
            "-o",
            str(so_path),
        ]
        proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if proc.returncode != 0:
            cls._tmpdir.cleanup()
            raise AssertionError(f"C23 compile failed:\n{proc.stderr}\n{proc.stdout}")
        combined = (proc.stdout or "") + (proc.stderr or "")
        if "warning:" in combined.lower():
            cls._tmpdir.cleanup()
            raise AssertionError(f"Compiler emitted warnings:\n{combined}")

        lib = ctypes.CDLL(str(so_path))
        lib.prospecta_pg_pool_validate_schema_name.argtypes = [ctypes.c_char_p]
        lib.prospecta_pg_pool_validate_schema_name.restype = ctypes.c_bool

        lib.prospecta_pg_pool_create.argtypes = [
            ctypes.POINTER(_PgPoolConfig),
            ctypes.POINTER(ctypes.c_void_p),
        ]
        lib.prospecta_pg_pool_create.restype = ctypes.c_int

        lib.prospecta_pg_pool_close.argtypes = [ctypes.c_void_p]
        lib.prospecta_pg_pool_close.restype = None

        lib.prospecta_pg_pool_destroy.argtypes = [ctypes.c_void_p]
        lib.prospecta_pg_pool_destroy.restype = None

        lib.prospecta_pg_pool_acquire.argtypes = [
            ctypes.c_void_p,
            ctypes.POINTER(ctypes.c_void_p),
        ]
        lib.prospecta_pg_pool_acquire.restype = ctypes.c_int

        lib.prospecta_pg_pool_release.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        lib.prospecta_pg_pool_release.restype = None

        lib.prospecta_pg_pool_discard.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        lib.prospecta_pg_pool_discard.restype = None

        lib.prospecta_pg_pool_reap_idle.argtypes = [ctypes.c_void_p]
        lib.prospecta_pg_pool_reap_idle.restype = ctypes.c_size_t

        lib.prospecta_pg_pool_stats.argtypes = [
            ctypes.c_void_p,
            ctypes.POINTER(_PgPoolStats),
        ]
        lib.prospecta_pg_pool_stats.restype = ctypes.c_int

        lib.prospecta_pg_pool_conninfo.argtypes = [ctypes.c_void_p]
        lib.prospecta_pg_pool_conninfo.restype = ctypes.c_char_p

        lib.prospecta_pg_pool_schema.argtypes = [ctypes.c_void_p]
        lib.prospecta_pg_pool_schema.restype = ctypes.c_char_p

        lib.prospecta_pg_pool_status_str.argtypes = [ctypes.c_int]
        lib.prospecta_pg_pool_status_str.restype = ctypes.c_char_p

        # Direct libpq helpers for issuing queries in tests
        lib.PQexec.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
        lib.PQexec.restype = ctypes.c_void_p
        lib.PQclear.argtypes = [ctypes.c_void_p]
        lib.PQclear.restype = None
        lib.PQresultStatus.argtypes = [ctypes.c_void_p]
        lib.PQresultStatus.restype = ctypes.c_int

        cls._lib = lib

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmpdir.cleanup()

    def _create_pool(
        self,
        conninfo: str,
        *,
        schema: str | None = None,
        max_size: int = 4,
        idle_timeout_ms: int = 5000,
        acquire_timeout_ms: int = 1000,
        connect_timeout_ms: int = 1000,
        statement_timeout_ms: int = 0,
    ) -> int:
        cfg = _PgPoolConfig(
            conninfo=conninfo.encode("utf-8"),
            schema=schema.encode("utf-8") if schema is not None else None,
            max_size=max_size,
            idle_timeout_ms=idle_timeout_ms,
            acquire_timeout_ms=acquire_timeout_ms,
            connect_timeout_ms=connect_timeout_ms,
            statement_timeout_ms=statement_timeout_ms,
        )
        pool = ctypes.c_void_p()
        rc = self._lib.prospecta_pg_pool_create(ctypes.byref(cfg), ctypes.byref(pool))
        self.assertEqual(rc, STATUS_OK)
        self.assertIsNotNone(pool.value)
        return int(pool.value)

    def _stats(self, pool: int) -> _PgPoolStats:
        st = _PgPoolStats()
        rc = self._lib.prospecta_pg_pool_stats(pool, ctypes.byref(st))
        self.assertEqual(rc, STATUS_OK)
        return st

    def test_schema_validation_and_search_path_scoping(self) -> None:
        for valid in ("tenant_a", "_priv", "bank_01"):
            self.assertTrue(self._lib.prospecta_pg_pool_validate_schema_name(valid.encode("utf-8")))
        for invalid in ("", "public", "information_schema", "pg_catalog", "pg_temp", "BadUpper", "1bad", "a-b", "a" * 64):
            self.assertFalse(self._lib.prospecta_pg_pool_validate_schema_name(invalid.encode("utf-8")))

        out = ctypes.c_void_p()
        bad_cfg = _PgPoolConfig(conninfo=b"postgresql://localhost/db", schema=b"public")
        self.assertEqual(self._lib.prospecta_pg_pool_create(ctypes.byref(bad_cfg), ctypes.byref(out)), STATUS_ERR_SCHEMA)
        self.assertIsNone(out.value)

        empty_cfg = _PgPoolConfig(conninfo=b"", schema=None)
        self.assertEqual(self._lib.prospecta_pg_pool_create(ctypes.byref(empty_cfg), ctypes.byref(out)), STATUS_ERR_INVALID_ARG)

        srv = _MockPgServer()
        pool = self._create_pool(srv.uri, schema="tenant_42", statement_timeout_ms=2500)
        try:
            self.assertEqual(self._lib.prospecta_pg_pool_schema(pool), b"tenant_42")
            conninfo = self._lib.prospecta_pg_pool_conninfo(pool).decode("utf-8")
            self.assertIn("options=", conninfo)
            self.assertIn("connect_timeout=1", conninfo)

            conn = ctypes.c_void_p()
            rc = self._lib.prospecta_pg_pool_acquire(pool, ctypes.byref(conn))
            self.assertEqual(rc, STATUS_OK)
            self._lib.prospecta_pg_pool_release(pool, conn)

            self.assertEqual(len(srv.startup_params), 1)
            opts = srv.startup_params[0].get("options", "")
            self.assertIn('search_path="tenant_42",public', opts)
            self.assertIn("prospecta.shared=on", opts)
            self.assertIn("statement_timeout=2500", opts)
        finally:
            self._lib.prospecta_pg_pool_destroy(pool)
            srv.close()

    def test_bounded_pool_concurrency_and_acquire_timeout(self) -> None:
        srv = _MockPgServer()
        pool = self._create_pool(srv.uri, max_size=2, acquire_timeout_ms=120)
        try:
            c1 = ctypes.c_void_p()
            c2 = ctypes.c_void_p()
            c3 = ctypes.c_void_p()
            self.assertEqual(self._lib.prospecta_pg_pool_acquire(pool, ctypes.byref(c1)), STATUS_OK)
            self.assertEqual(self._lib.prospecta_pg_pool_acquire(pool, ctypes.byref(c2)), STATUS_OK)

            st = self._stats(pool)
            self.assertEqual((st.open_connections, st.in_use, st.idle), (2, 2, 0))

            # Pool is full -> 3rd acquire times out
            t0 = time.monotonic()
            rc3 = self._lib.prospecta_pg_pool_acquire(pool, ctypes.byref(c3))
            elapsed = time.monotonic() - t0
            self.assertEqual(rc3, STATUS_ERR_TIMEOUT)
            self.assertIsNone(c3.value)
            self.assertGreaterEqual(elapsed, 0.08)

            # Release c1 in another thread while c3 waits
            def release_later() -> None:
                time.sleep(0.05)
                self._lib.prospecta_pg_pool_release(pool, c1)

            th = threading.Thread(target=release_later)
            th.start()
            rc3_retry = self._lib.prospecta_pg_pool_acquire(pool, ctypes.byref(c3))
            th.join()
            self.assertEqual(rc3_retry, STATUS_OK)
            self.assertEqual(c3.value, c1.value)  # Reused connection!

            self._lib.prospecta_pg_pool_release(pool, c2)
            self._lib.prospecta_pg_pool_release(pool, c3)
            self.assertEqual(srv.accepted_connections, 2)
        finally:
            self._lib.prospecta_pg_pool_destroy(pool)
            srv.close()

    def test_uncommitted_transaction_rolled_back_on_release(self) -> None:
        srv = _MockPgServer()
        pool = self._create_pool(srv.uri, max_size=1)
        try:
            conn = ctypes.c_void_p()
            self.assertEqual(self._lib.prospecta_pg_pool_acquire(pool, ctypes.byref(conn)), STATUS_OK)
            res = self._lib.PQexec(conn, b"BEGIN")
            self._lib.PQclear(res)
            self._lib.prospecta_pg_pool_release(pool, conn)

            self.assertIn("BEGIN", srv.queries)
            self.assertIn("ROLLBACK", srv.queries)
        finally:
            self._lib.prospecta_pg_pool_destroy(pool)
            srv.close()

    def test_idle_eviction_and_discard(self) -> None:
        srv = _MockPgServer()
        pool = self._create_pool(srv.uri, max_size=2, idle_timeout_ms=100)
        try:
            c1 = ctypes.c_void_p()
            c2 = ctypes.c_void_p()
            self.assertEqual(self._lib.prospecta_pg_pool_acquire(pool, ctypes.byref(c1)), STATUS_OK)
            self.assertEqual(self._lib.prospecta_pg_pool_acquire(pool, ctypes.byref(c2)), STATUS_OK)

            # Discard c1 immediately
            self._lib.prospecta_pg_pool_discard(pool, c1)
            st = self._stats(pool)
            self.assertEqual((st.open_connections, st.in_use, st.idle), (1, 1, 0))

            # Release c2 and wait for background reaper to evict it
            self._lib.prospecta_pg_pool_release(pool, c2)
            deadline = time.monotonic() + 2.0
            while time.monotonic() < deadline:
                st = self._stats(pool)
                if st.open_connections == 0 and st.idle == 0:
                    break
                time.sleep(0.03)
            st = self._stats(pool)
            self.assertEqual((st.open_connections, st.in_use, st.idle), (0, 0, 0))
        finally:
            self._lib.prospecta_pg_pool_destroy(pool)
            srv.close()

    def test_close_wakes_waiters_and_rejects_acquire(self) -> None:
        srv = _MockPgServer()
        pool = self._create_pool(srv.uri, max_size=1, acquire_timeout_ms=5000)
        try:
            c1 = ctypes.c_void_p()
            self.assertEqual(self._lib.prospecta_pg_pool_acquire(pool, ctypes.byref(c1)), STATUS_OK)

            waiter_rc: list[int] = []

            def waiter() -> None:
                c2 = ctypes.c_void_p()
                waiter_rc.append(self._lib.prospecta_pg_pool_acquire(pool, ctypes.byref(c2)))

            th = threading.Thread(target=waiter)
            th.start()
            time.sleep(0.05)
            self._lib.prospecta_pg_pool_close(pool)
            th.join(timeout=2.0)

            self.assertEqual(waiter_rc, [STATUS_ERR_CLOSED])
            self._lib.prospecta_pg_pool_release(pool, c1)
            st = self._stats(pool)
            self.assertTrue(st.closed)
            self.assertEqual(st.open_connections, 0)
        finally:
            self._lib.prospecta_pg_pool_destroy(pool)
            srv.close()

    def test_multithreaded_contention(self) -> None:
        srv = _MockPgServer()
        pool = self._create_pool(srv.uri, max_size=3, acquire_timeout_ms=2000)
        errors: list[str] = []
        lock = threading.Lock()

        def worker(tid: int) -> None:
            for idx in range(10):
                conn = ctypes.c_void_p()
                rc = self._lib.prospecta_pg_pool_acquire(pool, ctypes.byref(conn))
                if rc != STATUS_OK:
                    with lock:
                        errors.append(f"worker {tid} iter {idx}: rc={rc}")
                    return
                res = self._lib.PQexec(conn, b"SELECT 1")
                self._lib.PQclear(res)
                self._lib.prospecta_pg_pool_release(pool, conn)

        try:
            threads = [threading.Thread(target=worker, args=(i,)) for i in range(6)]
            for t in threads:
                t.start()
            for t in threads:
                t.join(timeout=5.0)
            self.assertEqual(errors, [])
            self.assertLessEqual(srv.accepted_connections, 3)
            self.assertEqual(len(srv.queries), 60)
        finally:
            self._lib.prospecta_pg_pool_destroy(pool)
            srv.close()
