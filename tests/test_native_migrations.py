"""Standalone C23 compile + ctypes Tier 1 tests for native/pg_migrate.c."""
from __future__ import annotations

import ctypes
import hashlib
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
_MIGRATE_H = _NATIVE_DIR / "pg_migrate.h"
_MIGRATE_C = _NATIVE_DIR / "pg_migrate.c"
_JSON_MIN_C = _NATIVE_DIR / "json_min.c"
_MIGRATIONS_DIR = _REPO_ROOT / "prospecta" / "db" / "migrations"

_LIBC = ctypes.CDLL(None)
_LIBC.free.argtypes = [ctypes.c_void_p]
_LIBC.free.restype = None

# Status codes matching prospecta_pg_migrate_status_t in native/pg_migrate.h
STATUS_OK = 0
STATUS_ERR_INVALID_ARG = 1
STATUS_ERR_OOM = 2
STATUS_ERR_IO = 3
STATUS_ERR_CONNECT = 4
STATUS_ERR_SCHEMA = 5
STATUS_ERR_SQL = 6
STATUS_ERR_LOCK = 7

PROSPECTA_MIGRATE_LOCK_KEY = 0x70726F73706563
PROSPECTA_BUILDER_LOCKS = [
    PROSPECTA_MIGRATE_LOCK_KEY + 1,
    PROSPECTA_MIGRATE_LOCK_KEY + 2,
    PROSPECTA_MIGRATE_LOCK_KEY + 3,
    PROSPECTA_MIGRATE_LOCK_KEY + 4,
]

EXACT_TSV_EXPRESSION = (
    "(to_tsvector('simple'::regconfig, original_chunk) || "
    "to_tsvector('simple'::regconfig, translate(original_chunk, '/\\', '  ')))"
)


def _pick_cc() -> str | None:
    for cand in ("/usr/bin/clang", "/usr/bin/gcc", "clang", "gcc", "cc"):
        found = shutil.which(cand)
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
        if inc and inc != "/usr/include":
            return ["-I", inc]
    return []


class _MigrationEntry(ctypes.Structure):
    _fields_ = [
        ("version", ctypes.c_int32),
        ("name", ctypes.c_char_p),
        ("sql", ctypes.c_char_p),
    ]


class _MigrateConfig(ctypes.Structure):
    _fields_ = [
        ("conninfo", ctypes.c_char_p),
        ("schema", ctypes.c_char_p),
        ("migrations_dir", ctypes.c_char_p),
        ("entries", ctypes.POINTER(_MigrationEntry)),
        ("entry_count", ctypes.c_size_t),
        ("connect_timeout_ms", ctypes.c_uint32),
        ("backfill_batch_size", ctypes.c_uint32),
        ("skip_post_commit", ctypes.c_bool),
    ]


class _MigrateResult(ctypes.Structure):
    _fields_ = [
        ("status", ctypes.c_int),
        ("applied_versions", ctypes.POINTER(ctypes.c_int32)),
        ("applied_count", ctypes.c_size_t),
        ("skipped_versions", ctypes.POINTER(ctypes.c_int32)),
        ("skipped_count", ctypes.c_size_t),
        ("highest_version", ctypes.c_int32),
        ("error_message", ctypes.c_char_p),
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
        self.startup_params: list[dict[str, str]] = []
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
                    raw_params = body[4:].split(b"\x00")
                    params: dict[str, str] = {}
                    for i in range(0, len(raw_params) - 1, 2):
                        k = raw_params[i].decode("utf-8", errors="replace")
                        v = raw_params[i + 1].decode("utf-8", errors="replace")
                        if k:
                            params[k] = v
                    with self._lock:
                        self.startup_params.append(params)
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
                    if upper == "BEGIN":
                        in_tx = True
                        tx_failed = False
                        conn.sendall(self._msg(b"C", b"BEGIN\x00"))
                    elif upper == "ROLLBACK":
                        in_tx = False
                        tx_failed = False
                        conn.sendall(self._msg(b"C", b"ROLLBACK\x00"))
                    elif upper == "COMMIT":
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


class TestNativeMigrationsArtifacts(unittest.TestCase):
    def test_required_sources_exist(self) -> None:
        self.assertTrue(_MIGRATE_H.is_file(), f"missing {_MIGRATE_H}")
        self.assertTrue(_MIGRATE_C.is_file(), f"missing {_MIGRATE_C}")


@unittest.skipUnless(_libpq_available(), "C23 compiler and libpq headers required")
class TestNativeMigrations(unittest.TestCase):
    _tmpdir: tempfile.TemporaryDirectory[str]
    _lib: ctypes.CDLL

    @classmethod
    def setUpClass(cls) -> None:
        cc = _pick_cc()
        assert cc is not None
        cls._tmpdir = tempfile.TemporaryDirectory(prefix="prospecta_pg_migrate_test_")
        tmp_dir = Path(cls._tmpdir.name)
        so_path = tmp_dir / "libprospecta_pg_migrate_test.so"
        core = _NATIVE_DIR / 'build/libprospecta_core.so'
        if not core.exists():
            subprocess.run(['bash', 'scripts/build_core.sh'], cwd=_REPO_ROOT, check=True)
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
            str(_NATIVE_DIR),
            *inc_flags,
            str(_JSON_MIN_C),
            str(_MIGRATE_C),
            str(core),
            "-lpq",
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

        lib.prospecta_pg_migrate_status_str.argtypes = [ctypes.c_int]
        lib.prospecta_pg_migrate_status_str.restype = ctypes.c_char_p

        lib.prospecta_pg_migrate_render_sql.argtypes = [ctypes.c_char_p]
        lib.prospecta_pg_migrate_render_sql.restype = ctypes.c_void_p

        lib.prospecta_pg_migrate_discover_dir.argtypes = [
            ctypes.c_char_p,
            ctypes.POINTER(ctypes.POINTER(_MigrationEntry)),
            ctypes.POINTER(ctypes.c_size_t),
        ]
        lib.prospecta_pg_migrate_discover_dir.restype = ctypes.c_int

        lib.prospecta_pg_migrate_free_entries.argtypes = [
            ctypes.POINTER(_MigrationEntry),
            ctypes.c_size_t,
        ]
        lib.prospecta_pg_migrate_free_entries.restype = None

        lib.prospecta_pg_migrate_run.argtypes = [
            ctypes.POINTER(_MigrateConfig),
            ctypes.POINTER(_MigrateResult),
        ]
        lib.prospecta_pg_migrate_run.restype = ctypes.c_int

        lib.prospecta_pg_migrate_get_version.argtypes = [
            ctypes.c_char_p,
            ctypes.c_char_p,
            ctypes.POINTER(ctypes.c_int32),
            ctypes.POINTER(ctypes.c_bool),
        ]
        lib.prospecta_pg_migrate_get_version.restype = ctypes.c_int

        lib.prospecta_pg_migrate_finish_0004.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
        lib.prospecta_pg_migrate_finish_0004.restype = ctypes.c_int

        lib.prospecta_pg_migrate_finish_0005.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
        lib.prospecta_pg_migrate_finish_0005.restype = ctypes.c_int

        lib.prospecta_pg_migrate_ensure_exact_tsv_index.argtypes = [ctypes.c_void_p, ctypes.c_bool]
        lib.prospecta_pg_migrate_ensure_exact_tsv_index.restype = ctypes.c_int

        lib.prospecta_pg_migrate_ensure_bank_lexical_indexes.argtypes = [ctypes.c_void_p]
        lib.prospecta_pg_migrate_ensure_bank_lexical_indexes.restype = ctypes.c_int

        lib.prospecta_pg_migrate_result_free.argtypes = [ctypes.POINTER(_MigrateResult)]
        lib.prospecta_pg_migrate_result_free.restype = None

        # libpq connection helpers (exported via -lpq linkage) for testing post-commit functions directly
        lib.PQconnectdb.argtypes = [ctypes.c_char_p]
        lib.PQconnectdb.restype = ctypes.c_void_p
        lib.PQfinish.argtypes = [ctypes.c_void_p]
        lib.PQfinish.restype = None
        lib.PQstatus.argtypes = [ctypes.c_void_p]
        lib.PQstatus.restype = ctypes.c_int

        cls._lib = lib

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmpdir.cleanup()

    def test_status_strings_and_render_sql(self) -> None:
        lib = self._lib
        expected = {
            STATUS_OK: b"ok",
            STATUS_ERR_INVALID_ARG: b"invalid_arg",
            STATUS_ERR_OOM: b"oom",
            STATUS_ERR_IO: b"io",
            STATUS_ERR_CONNECT: b"connect",
            STATUS_ERR_SCHEMA: b"schema",
            STATUS_ERR_SQL: b"sql",
            STATUS_ERR_LOCK: b"lock",
            99: b"unknown",
        }
        for code, name in expected.items():
            self.assertEqual(lib.prospecta_pg_migrate_status_str(code), name)

        self.assertIsNone(lib.prospecta_pg_migrate_render_sql(None))

        for raw, want in (
            ("", ""),
            ("SELECT 1;", "SELECT 1;"),
            (
                "ALTER TABLE memory_items ADD COLUMN exact_tsv tsvector GENERATED ALWAYS AS {{EXACT_TSV_EXPRESSION}} STORED;",
                f"ALTER TABLE memory_items ADD COLUMN exact_tsv tsvector GENERATED ALWAYS AS {EXACT_TSV_EXPRESSION} STORED;",
            ),
            (
                "A={{EXACT_TSV_EXPRESSION}};B={{EXACT_TSV_EXPRESSION}}",
                f"A={EXACT_TSV_EXPRESSION};B={EXACT_TSV_EXPRESSION}",
            ),
        ):
            ptr = lib.prospecta_pg_migrate_render_sql(raw.encode("utf-8"))
            self.assertIsNotNone(ptr)
            try:
                got = ctypes.cast(ptr, ctypes.c_char_p).value.decode("utf-8")
                self.assertEqual(got, want)
            finally:
                _LIBC.free(ptr)

        # Verify parity with Python exact_tsv.column_expression() when available
        try:
            from prospecta.db.exact_tsv import column_expression
            self.assertEqual(EXACT_TSV_EXPRESSION, column_expression())
        except ImportError:
            pass

    def test_discover_dir_sorting_and_filtering(self) -> None:
        lib = self._lib
        entries = ctypes.POINTER(_MigrationEntry)()
        count = ctypes.c_size_t(0)

        self.assertEqual(
            lib.prospecta_pg_migrate_discover_dir(None, ctypes.byref(entries), ctypes.byref(count)),
            STATUS_ERR_INVALID_ARG,
        )
        self.assertEqual(
            lib.prospecta_pg_migrate_discover_dir(b"", ctypes.byref(entries), ctypes.byref(count)),
            STATUS_ERR_INVALID_ARG,
        )
        self.assertEqual(
            lib.prospecta_pg_migrate_discover_dir(b"/nonexistent/prospecta/dir", ctypes.byref(entries), ctypes.byref(count)),
            STATUS_ERR_IO,
        )
        lib.prospecta_pg_migrate_free_entries(None, 0)

        with tempfile.TemporaryDirectory(prefix="prospecta_mig_dir_") as d:
            p = Path(d)
            (p / "0010_ten.sql").write_text("SELECT 10;", encoding="utf-8")
            (p / "0002_two.sql").write_text("SELECT 2;", encoding="utf-8")
            (p / "0001_one.sql").write_text("SELECT 1;", encoding="utf-8")
            (p / "0003_three.sql").write_text("", encoding="utf-8")
            # Ignored files
            (p / "README.md").write_text("ignore", encoding="utf-8")
            (p / "not_a_migration.sql").write_text("ignore", encoding="utf-8")
            (p / "0001.sql").write_text("ignore", encoding="utf-8")
            (p / "_0001_bad.sql").write_text("ignore", encoding="utf-8")
            (p / "999999999999_overflow.sql").write_text("ignore", encoding="utf-8")

            rc = lib.prospecta_pg_migrate_discover_dir(
                str(p).encode("utf-8"), ctypes.byref(entries), ctypes.byref(count)
            )
            self.assertEqual(rc, STATUS_OK)
            try:
                self.assertEqual(count.value, 4)
                got = [
                    (
                        entries[i].version,
                        entries[i].name.decode("utf-8"),
                        entries[i].sql.decode("utf-8"),
                    )
                    for i in range(count.value)
                ]
                self.assertEqual(
                    got,
                    [
                        (1, "0001_one", "SELECT 1;"),
                        (2, "0002_two", "SELECT 2;"),
                        (3, "0003_three", ""),
                        (10, "0010_ten", "SELECT 10;"),
                    ],
                )
            finally:
                lib.prospecta_pg_migrate_free_entries(entries, count.value)

        if _MIGRATIONS_DIR.is_dir():
            rc = lib.prospecta_pg_migrate_discover_dir(
                str(_MIGRATIONS_DIR).encode("utf-8"), ctypes.byref(entries), ctypes.byref(count)
            )
            self.assertEqual(rc, STATUS_OK)
            try:
                versions = [entries[i].version for i in range(count.value)]
                self.assertGreaterEqual(len(versions), 1)
                self.assertEqual(versions, sorted(versions))
            finally:
                lib.prospecta_pg_migrate_free_entries(entries, count.value)

    def test_get_version_validation_and_queries(self) -> None:
        lib = self._lib
        ver = ctypes.c_int32(0)
        has_ver = ctypes.c_bool(False)

        self.assertEqual(
            lib.prospecta_pg_migrate_get_version(None, None, ctypes.byref(ver), ctypes.byref(has_ver)),
            STATUS_ERR_INVALID_ARG,
        )
        self.assertEqual(
            lib.prospecta_pg_migrate_get_version(b"", None, ctypes.byref(ver), ctypes.byref(has_ver)),
            STATUS_ERR_INVALID_ARG,
        )
        self.assertEqual(
            lib.prospecta_pg_migrate_get_version(
                b"postgresql://localhost/db", b"public", ctypes.byref(ver), ctypes.byref(has_ver)
            ),
            STATUS_ERR_SCHEMA,
        )

        state = {"table_exists": False, "rows": []}

        def pg_handler(sql: str, _params: list[str | None]) -> dict[str, Any]:
            if 'to_regclass(' in sql:
                table = 'prospecta_schema_version' if state['table_exists'] else '"tenant_a".prospecta_schema_version'
                self.assertIn(f"to_regclass('{table}')", sql)
                return {"cols": ["exists"], "rows": [["t" if state["table_exists"] else "f"]]}
            if "COALESCE(MAX(version), 0)" in sql:
                if not state["rows"]:
                    return {"cols": ["max", "has"], "rows": [["0", "f"]]}
                return {"cols": ["max", "has"], "rows": [[str(max(state["rows"])), "t"]]}
            return {"cols": [], "rows": []}

        srv = _MockPgServer(pg_handler)
        try:
            # No table
            rc = lib.prospecta_pg_migrate_get_version(
                srv.uri.encode("utf-8"), b"tenant_a", ctypes.byref(ver), ctypes.byref(has_ver)
            )
            self.assertEqual(rc, STATUS_OK)
            self.assertFalse(has_ver.value)
            self.assertEqual(ver.value, 0)
            opts = srv.startup_params[-1].get("options", "")
            self.assertIn('search_path="tenant_a",public', opts)
            self.assertIn("prospecta.shared=on", opts)

            # Empty table
            state["table_exists"] = True
            rc = lib.prospecta_pg_migrate_get_version(
                srv.uri.encode("utf-8"), None, ctypes.byref(ver), ctypes.byref(has_ver)
            )
            self.assertEqual(rc, STATUS_OK)
            self.assertFalse(has_ver.value)
            self.assertEqual(ver.value, 0)

            # Populated table
            state["rows"] = [1, 4, 20]
            rc = lib.prospecta_pg_migrate_get_version(
                srv.uri.encode("utf-8"), None, ctypes.byref(ver), ctypes.byref(has_ver)
            )
            self.assertEqual(rc, STATUS_OK)
            self.assertTrue(has_ver.value)
            self.assertEqual(ver.value, 20)
        finally:
            srv.close()

    def test_run_validation_and_idempotent_entries_and_rollback(self) -> None:
        lib = self._lib
        res = _MigrateResult()

        self.assertEqual(lib.prospecta_pg_migrate_run(None, None), STATUS_ERR_INVALID_ARG)

        cfg = _MigrateConfig()
        self.assertEqual(lib.prospecta_pg_migrate_run(ctypes.byref(cfg), ctypes.byref(res)), STATUS_ERR_INVALID_ARG)
        self.assertEqual(res.error_message, b"conninfo is required")
        lib.prospecta_pg_migrate_result_free(ctypes.byref(res))

        cfg = _MigrateConfig(conninfo=b"postgresql://localhost/db", schema=b"pg_catalog")
        self.assertEqual(lib.prospecta_pg_migrate_run(ctypes.byref(cfg), ctypes.byref(res)), STATUS_ERR_SCHEMA)
        lib.prospecta_pg_migrate_result_free(ctypes.byref(res))

        cfg = _MigrateConfig(conninfo=b"postgresql://localhost/db")
        self.assertEqual(lib.prospecta_pg_migrate_run(ctypes.byref(cfg), ctypes.byref(res)), STATUS_ERR_INVALID_ARG)
        lib.prospecta_pg_migrate_result_free(ctypes.byref(res))

        applied_in_db: list[int] = []
        tx_pending: list[int] = []
        executed_sql: list[str] = []

        def pg_handler(sql: str, params: list[str | None]) -> dict[str, Any]:
            if "pg_advisory_xact_lock" in sql:
                self.assertEqual(params[0], str(PROSPECTA_MIGRATE_LOCK_KEY))
                return {"cols": ["pg_advisory_xact_lock"], "rows": [[""]]}
            if "CREATE TABLE IF NOT EXISTS prospecta_schema_version" in sql:
                return {"cols": [], "rows": [], "tag": "CREATE TABLE"}
            if "SELECT version FROM prospecta_schema_version" in sql:
                return {"cols": ["version"], "rows": [[str(v)] for v in applied_in_db]}
            if "INSERT INTO prospecta_schema_version" in sql:
                tx_pending.append(int(params[0]))  # type: ignore[arg-type]
                return {"cols": [], "rows": [], "tag": "INSERT 0 1"}
            if "FAIL_HERE" in sql:
                return {"error": "syntax error near FAIL_HERE"}
            executed_sql.append(sql)
            return {"cols": [], "rows": [], "tag": "SELECT 0"}

        srv = _MockPgServer(pg_handler)
        try:
            entries = (_MigrationEntry * 3)(
                _MigrationEntry(1, b"0001_init", b"CREATE TABLE t1 (id int);"),
                _MigrationEntry(2, b"0002_two", b"CREATE TABLE t2 (id int);"),
                _MigrationEntry(20, b"0020_exact_tsv", b"ALTER TABLE memory_items ADD COLUMN exact_tsv tsvector GENERATED ALWAYS AS {{EXACT_TSV_EXPRESSION}} STORED;"),
            )
            cfg = _MigrateConfig(
                conninfo=srv.uri.encode("utf-8"),
                entries=entries,
                entry_count=3,
                skip_post_commit=True,
            )
            rc = lib.prospecta_pg_migrate_run(ctypes.byref(cfg), ctypes.byref(res))
            self.assertEqual(rc, STATUS_OK)
            applied_in_db.extend(tx_pending)
            tx_pending.clear()
            self.assertEqual([res.applied_versions[i] for i in range(res.applied_count)], [1, 2, 20])
            self.assertEqual(res.skipped_count, 0)
            self.assertEqual(res.highest_version, 20)
            self.assertIsNone(res.error_message)
            self.assertTrue(any(EXACT_TSV_EXPRESSION in s for s in executed_sql))
            lib.prospecta_pg_migrate_result_free(ctypes.byref(res))

            # Second run: all 3 skipped
            rc = lib.prospecta_pg_migrate_run(ctypes.byref(cfg), ctypes.byref(res))
            self.assertEqual(rc, STATUS_OK)
            self.assertEqual(res.applied_count, 0)
            self.assertEqual([res.skipped_versions[i] for i in range(res.skipped_count)], [1, 2, 20])
            self.assertEqual(res.highest_version, 20)
            lib.prospecta_pg_migrate_result_free(ctypes.byref(res))

            # SQL error triggers ROLLBACK
            bad_entries = (_MigrationEntry * 2)(
                _MigrationEntry(21, b"0021_ok", b"SELECT 1;"),
                _MigrationEntry(22, b"0022_bad", b"FAIL_HERE;"),
            )
            cfg_bad = _MigrateConfig(
                conninfo=srv.uri.encode("utf-8"),
                entries=bad_entries,
                entry_count=2,
                skip_post_commit=True,
            )
            rc = lib.prospecta_pg_migrate_run(ctypes.byref(cfg_bad), ctypes.byref(res))
            self.assertEqual(rc, STATUS_ERR_SQL)
            self.assertIn(b"FAIL_HERE", res.error_message)
            self.assertIn("ROLLBACK", srv.simple_queries)
            lib.prospecta_pg_migrate_result_free(ctypes.byref(res))
        finally:
            srv.close()

    def test_run_schema_checks_and_vector_extension(self) -> None:
        lib = self._lib
        res = _MigrateResult()
        state = {"has_ns": False, "has_priv": True, "has_vec": False}

        def pg_handler(sql: str, _params: list[str | None]) -> dict[str, Any]:
            if "SELECT current_schema()" in sql:
                return {"cols": ["schema"], "rows": [["tenant_x"]]}
            if "FROM pg_namespace" in sql:
                return {"cols": ["one"], "rows": [["1"]] if state["has_ns"] else []}
            if "CREATE SCHEMA" in sql:
                state["has_ns"] = True
                return {"cols": [], "rows": [], "tag": "CREATE SCHEMA"}
            if "has_schema_privilege" in sql:
                flag = "t" if state["has_priv"] else "f"
                return {"cols": ["u", "c"], "rows": [[flag, flag]]}
            if "_prospecta_write_probe" in sql:
                return {"cols": [], "rows": [], "tag": "OK"}
            if "pg_extension" in sql:
                return {"cols": ["one"], "rows": [["1"]] if state["has_vec"] else []}
            if "pg_advisory_xact_lock" in sql:
                return {"cols": ["pg_advisory_xact_lock"], "rows": [[""]]}
            if "INSERT INTO prospecta_schema_version" in sql:
                return {"cols": [], "rows": [], "tag": "INSERT 0 1"}
            if "SELECT version FROM prospecta_schema_version" in sql:
                return {"cols": ["version"], "rows": []}
            return {"cols": [], "rows": [], "tag": "OK"}

        srv = _MockPgServer(pg_handler)
        try:
            entries = (_MigrationEntry * 1)(_MigrationEntry(1, b"0001_init", b"SELECT 1;"))

            # Missing vector extension -> ERR_SCHEMA
            cfg = _MigrateConfig(
                conninfo=srv.uri.encode("utf-8"),
                schema=b"tenant_x",
                entries=entries,
                entry_count=1,
                skip_post_commit=True,
            )
            rc = lib.prospecta_pg_migrate_run(ctypes.byref(cfg), ctypes.byref(res))
            self.assertEqual(rc, STATUS_ERR_SCHEMA)
            self.assertIn(b"vector extension", res.error_message)
            lib.prospecta_pg_migrate_result_free(ctypes.byref(res))

            # Missing privilege -> ERR_SCHEMA
            state["has_priv"] = False
            rc = lib.prospecta_pg_migrate_run(ctypes.byref(cfg), ctypes.byref(res))
            self.assertEqual(rc, STATUS_ERR_SCHEMA)
            self.assertIn(b"not writable", res.error_message)
            lib.prospecta_pg_migrate_result_free(ctypes.byref(res))

            # Valid schema + vector -> OK
            state["has_priv"] = True
            state["has_vec"] = True
            rc = lib.prospecta_pg_migrate_run(ctypes.byref(cfg), ctypes.byref(res))
            self.assertEqual(rc, STATUS_OK)
            self.assertEqual(res.applied_count, 1)
            lib.prospecta_pg_migrate_result_free(ctypes.byref(res))
        finally:
            srv.close()

    def test_post_commit_helpers_and_builder_locks(self) -> None:
        lib = self._lib

        # NULL conn guards
        self.assertEqual(lib.prospecta_pg_migrate_finish_0004(None, 100), STATUS_ERR_INVALID_ARG)
        self.assertEqual(lib.prospecta_pg_migrate_finish_0005(None, 100), STATUS_ERR_INVALID_ARG)
        self.assertEqual(lib.prospecta_pg_migrate_ensure_exact_tsv_index(None, False), STATUS_ERR_INVALID_ARG)
        self.assertEqual(lib.prospecta_pg_migrate_ensure_bank_lexical_indexes(None), STATUS_ERR_INVALID_ARG)

        long_bank = "bank-" + ("x" * 50)
        long_digest = hashlib.md5(long_bank.encode("utf-8")).hexdigest()[:8]
        locks_taken: list[int] = []
        locks_released: list[int] = []
        state: dict[str, Any] = {
            "batch_0004_calls": 0,
            "batch_0005_calls": 0,
            "exact_tsv_exists": False,
            "lexical_valid": [],
            "invalid_indexes": ["memory_items_bank_kind_idx"],
            "doc_updates": [],
            "ddl": [],
        }

        def pg_handler(sql: str, params: list[str | None]) -> dict[str, Any]:
            if "pg_try_advisory_lock" in sql:
                locks_taken.append(int(params[0]))  # type: ignore[arg-type]
                return {"cols": ["pg_try_advisory_lock"], "rows": [["t"]]}
            if "pg_advisory_unlock" in sql:
                locks_released.append(int(params[0]))  # type: ignore[arg-type]
                return {"cols": ["pg_advisory_unlock"], "rows": [["t"]]}
            if "UPDATE memory_items m" in sql:
                state["batch_0004_calls"] += 1
                n = 2 if state["batch_0004_calls"] == 1 else 0
                return {"cols": [], "rows": [], "tag": f"UPDATE {n}"}
            if "pg_catalog.md5" in sql:
                assert params == [long_bank]
                return {"cols": ["suffix"], "rows": [[long_digest]]}
            if "SELECT bank_id, embedding_dim FROM banks" in sql:
                return {"cols": ["bank_id", "embedding_dim"], "rows": [["main-bank", "32"], [long_bank, "64"]]}
            if "SELECT bank_id FROM banks ORDER BY bank_id" in sql:
                return {"cols": ["bank_id"], "rows": [["main-bank"], [long_bank]]}
            if "NOT i.indisvalid" in sql:
                rows = [[idx] for idx in state["invalid_indexes"]]
                state["invalid_indexes"] = []
                return {"cols": ["relname"], "rows": rows}
            if "SELECT 1 FROM pg_index i" in sql and "c.relname = $1" in sql:
                return {"cols": ["one"], "rows": [["1"]] if state["exact_tsv_exists"] else []}
            if "AND i.indisvalid AND i.indisready" in sql and "ANY($1::text[])" in sql:
                return {"cols": ["relname"], "rows": [[n] for n in state["lexical_valid"]]}
            if "FROM documents" in sql and "ORDER BY id LIMIT" in sql:
                state["batch_0005_calls"] += 1
                if state["batch_0005_calls"] == 1:
                    return {
                        "cols": ["id", "document_metadata"],
                        "rows": [
                            ["00000000-0000-0000-0000-000000000001", '{"created_on":"2026-04-01","person":"Alice","source_kind":"note"}'],
                            ["00000000-0000-0000-0000-000000000002", '{"date":"2026-04-02T10:00:00Z","person":["Bob"],"type":"log"}'],
                        ],
                    }
                return {
                    "cols": ["id", "document_metadata"],
                    "rows": [
                        ["00000000-0000-0000-0000-000000000003", '{"created":"2026-02-30","person":"   ","type":42}'],
                    ],
                }
            if "UPDATE documents SET created_on" in sql:
                state["doc_updates"].append(list(params))
                return {"cols": [], "rows": [], "tag": "UPDATE 1"}
            if any(kw in sql for kw in ("CREATE INDEX", "DROP INDEX", "ALTER INDEX")):
                state["ddl"].append(sql)
                return {"cols": [], "rows": [], "tag": "OK"}
            return {"cols": [], "rows": [], "tag": "OK"}

        srv = _MockPgServer(pg_handler)
        conn = lib.PQconnectdb(srv.uri.encode("utf-8"))
        self.assertTrue(conn)
        self.assertEqual(lib.PQstatus(conn), 0)
        try:
            # 1) finish_0004
            self.assertEqual(lib.prospecta_pg_migrate_finish_0004(conn, 10), STATUS_OK)
            self.assertEqual(locks_taken, PROSPECTA_BUILDER_LOCKS)
            self.assertEqual(locks_released, list(reversed(PROSPECTA_BUILDER_LOCKS)))
            self.assertEqual(state["batch_0004_calls"], 2)
            self.assertTrue(any('DROP INDEX CONCURRENTLY IF EXISTS "memory_items_bank_kind_idx"' in s for s in state["ddl"]))
            self.assertTrue(any("memory_items_embedding_main_bank_chunk_idx" in s for s in state["ddl"]))
            self.assertTrue(any(f"_{long_digest}_chunk_idx" in s for s in state["ddl"]))

            # 2) finish_0005
            locks_taken.clear()
            locks_released.clear()
            self.assertEqual(lib.prospecta_pg_migrate_finish_0005(conn, 2), STATUS_OK)
            self.assertEqual(locks_taken, PROSPECTA_BUILDER_LOCKS)
            self.assertEqual(locks_released, list(reversed(PROSPECTA_BUILDER_LOCKS)))
            self.assertEqual(state["batch_0005_calls"], 2)
            self.assertEqual(
                state["doc_updates"],
                [
                    ["2026-04-01", "Alice", "note", "00000000-0000-0000-0000-000000000001"],
                    ["2026-04-02", "Bob", "log", "00000000-0000-0000-0000-000000000002"],
                    [None, None, "42", "00000000-0000-0000-0000-000000000003"],
                ],
            )
            self.assertTrue(any("documents_bank_created_on_idx" in s for s in state["ddl"]))
            self.assertTrue(any("documents_bank_person_idx" in s for s in state["ddl"]))

            # 3) ensure_exact_tsv_index: missing -> create, existing -> no locks, rebuild -> swap
            locks_taken.clear()
            state["ddl"].clear()
            self.assertEqual(lib.prospecta_pg_migrate_ensure_exact_tsv_index(conn, False), STATUS_OK)
            self.assertEqual(locks_taken, PROSPECTA_BUILDER_LOCKS)
            self.assertTrue(any('CREATE INDEX CONCURRENTLY "memory_items_exact_tsv_gin"' in s for s in state["ddl"]))

            locks_taken.clear()
            state["ddl"].clear()
            state["exact_tsv_exists"] = True
            self.assertEqual(lib.prospecta_pg_migrate_ensure_exact_tsv_index(conn, False), STATUS_OK)
            self.assertEqual(locks_taken, [])
            self.assertEqual(state["ddl"], [])

            self.assertEqual(lib.prospecta_pg_migrate_ensure_exact_tsv_index(conn, True), STATUS_OK)
            self.assertEqual(locks_taken, PROSPECTA_BUILDER_LOCKS)
            self.assertTrue(any('ALTER INDEX "memory_items_exact_tsv_gin_new" RENAME TO "memory_items_exact_tsv_gin"' in s for s in state["ddl"]))

            # 4) ensure_bank_lexical_indexes: missing -> create, all valid -> no locks
            locks_taken.clear()
            state["ddl"].clear()
            self.assertEqual(lib.prospecta_pg_migrate_ensure_bank_lexical_indexes(conn), STATUS_OK)
            self.assertEqual(locks_taken, PROSPECTA_BUILDER_LOCKS)
            self.assertTrue(any("memory_items_body_tsv_main_bank_chunk_gin" in s for s in state["ddl"]))
            self.assertTrue(any("memory_items_exact_tsv_main_bank_chunk_gin" in s for s in state["ddl"]))
            self.assertTrue(any(f"_{long_digest}_chunk_gin" in s for s in state["ddl"]))
        finally:
            lib.PQfinish(conn)
            srv.close()

    def test_run_invokes_post_commit_when_enabled(self) -> None:
        lib = self._lib
        res = _MigrateResult()
        post_calls: list[str] = []

        def pg_handler(sql: str, params: list[str | None]) -> dict[str, Any]:
            if "pg_advisory_xact_lock" in sql:
                return {"cols": ["pg_advisory_xact_lock"], "rows": [[""]]}
            if "SELECT version FROM prospecta_schema_version" in sql:
                return {"cols": ["version"], "rows": [["4"], ["5"], ["20"]]}
            if "pg_try_advisory_lock" in sql:
                return {"cols": ["pg_try_advisory_lock"], "rows": [["t"]]}
            if "pg_advisory_unlock" in sql:
                return {"cols": ["pg_advisory_unlock"], "rows": [["t"]]}
            if "UPDATE memory_items m" in sql:
                post_calls.append("0004")
                return {"cols": [], "rows": [], "tag": "UPDATE 0"}
            if "SELECT bank_id, embedding_dim FROM banks" in sql:
                return {"cols": ["bank_id", "embedding_dim"], "rows": []}
            if "NOT i.indisvalid" in sql:
                return {"cols": ["relname"], "rows": []}
            if "SELECT bank_id FROM banks ORDER BY bank_id" in sql:
                post_calls.append("lexical")
                return {"cols": ["bank_id"], "rows": []}
            if "FROM documents" in sql:
                post_calls.append("0005")
                return {"cols": ["id", "document_metadata"], "rows": []}
            if "SELECT 1 FROM pg_index i" in sql:
                post_calls.append("exact_tsv")
                return {"cols": ["one"], "rows": [["1"]]}
            return {"cols": [], "rows": [], "tag": "OK"}

        srv = _MockPgServer(pg_handler)
        try:
            entries = (_MigrationEntry * 1)(_MigrationEntry(20, b"0020_exact_tsv", b"SELECT 1;"))
            cfg = _MigrateConfig(
                conninfo=srv.uri.encode("utf-8"),
                entries=entries,
                entry_count=1,
                skip_post_commit=False,
            )
            rc = lib.prospecta_pg_migrate_run(ctypes.byref(cfg), ctypes.byref(res))
            self.assertEqual(rc, STATUS_OK, res.error_message)
            self.assertIn("0004", post_calls)
            self.assertIn("0005", post_calls)
            self.assertIn("exact_tsv", post_calls)
            self.assertIn("lexical", post_calls)
            lib.prospecta_pg_migrate_result_free(ctypes.byref(res))
        finally:
            srv.close()
