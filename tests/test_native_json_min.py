"""Native JSON ABI conformance against the compiled Lean/VBM core."""
from __future__ import annotations

import ctypes
import json
import math
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

_REPO_ROOT = Path(__file__).resolve().parent.parent
_JSON_MIN_C = _REPO_ROOT / "native" / "json_min.c"
_JSON_MIN_H = _REPO_ROOT / "native" / "json_min.h"


def _find_c_compiler() -> str | None:
    for cc in ("/usr/bin/clang", "/usr/bin/gcc", "clang", "gcc", "cc"):
        found = shutil.which(cc)
        if found is not None:
            return found
    return None


class _JminSb(ctypes.Structure):
    _fields_ = [
        ("data", ctypes.c_void_p),
        ("len", ctypes.c_size_t),
        ("cap", ctypes.c_size_t),
        ("oom", ctypes.c_bool),
    ]


class _JminErr(ctypes.Structure):
    _fields_ = [
        ("offset", ctypes.c_size_t),
        ("msg", ctypes.c_char * 128),
    ]


class TestNativeJsonMin(unittest.TestCase):
    _tmpdir: tempfile.TemporaryDirectory[str] | None = None
    _lib: ctypes.CDLL | None = None
    _libc: ctypes.CDLL | None = None

    @classmethod
    def setUpClass(cls) -> None:
        cc = _find_c_compiler()
        if cc is None:
            raise unittest.SkipTest("No C23 compiler (clang/gcc) found")

        cls._tmpdir = tempfile.TemporaryDirectory(prefix="test_json_min_")
        so_path = Path(cls._tmpdir.name) / "libjson_min.so"
        core = _REPO_ROOT / 'native/build/libprospecta_core.so'
        if not core.exists():
            subprocess.run(['bash', 'scripts/build_core.sh'], cwd=_REPO_ROOT, check=True)
        proc = subprocess.run(
            [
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
                str(_REPO_ROOT / "native"),
                str(_JSON_MIN_C),
                str(core),
                "-lm",
                "-o",
                str(so_path),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            cls._tmpdir.cleanup()
            cls._tmpdir = None
            raise AssertionError(
                f"Failed to compile native/json_min.c:\nstdout: {proc.stdout}\nstderr: {proc.stderr}"
            )
        combined = (proc.stdout or "") + (proc.stderr or "")
        if "warning:" in combined.lower():
            cls._tmpdir.cleanup()
            cls._tmpdir = None
            raise AssertionError(f"Unexpected compiler warning:\n{combined}")

        lib = ctypes.CDLL(str(so_path))
        cls._libc = ctypes.CDLL(None)
        cls._libc.free.argtypes = [ctypes.c_void_p]
        cls._libc.free.restype = None

        # String builder signatures
        lib.jmin_sb_init.argtypes = [ctypes.POINTER(_JminSb)]
        lib.jmin_sb_init.restype = None
        lib.jmin_sb_init_cap.argtypes = [ctypes.POINTER(_JminSb), ctypes.c_size_t]
        lib.jmin_sb_init_cap.restype = None
        lib.jmin_sb_free.argtypes = [ctypes.POINTER(_JminSb)]
        lib.jmin_sb_free.restype = None
        lib.jmin_sb_reset.argtypes = [ctypes.POINTER(_JminSb)]
        lib.jmin_sb_reset.restype = None
        lib.jmin_sb_take.argtypes = [ctypes.POINTER(_JminSb)]
        lib.jmin_sb_take.restype = ctypes.c_void_p
        lib.jmin_sb_append_n.argtypes = [ctypes.POINTER(_JminSb), ctypes.c_char_p, ctypes.c_size_t]
        lib.jmin_sb_append_n.restype = ctypes.c_bool
        lib.jmin_sb_append.argtypes = [ctypes.POINTER(_JminSb), ctypes.c_char_p]
        lib.jmin_sb_append.restype = ctypes.c_bool
        lib.jmin_sb_append_char.argtypes = [ctypes.POINTER(_JminSb), ctypes.c_char]
        lib.jmin_sb_append_char.restype = ctypes.c_bool
        lib.jmin_sb_append_fmt.argtypes = [ctypes.POINTER(_JminSb), ctypes.c_char_p]
        lib.jmin_sb_append_fmt.restype = ctypes.c_bool

        # JSON-escaped serialization signatures
        lib.jmin_sb_append_json_str_n.argtypes = [ctypes.POINTER(_JminSb), ctypes.c_char_p, ctypes.c_size_t]
        lib.jmin_sb_append_json_str_n.restype = ctypes.c_bool
        lib.jmin_sb_append_json_str.argtypes = [ctypes.POINTER(_JminSb), ctypes.c_char_p]
        lib.jmin_sb_append_json_str.restype = ctypes.c_bool
        lib.jmin_sb_append_json_str_or_null.argtypes = [ctypes.POINTER(_JminSb), ctypes.c_char_p]
        lib.jmin_sb_append_json_str_or_null.restype = ctypes.c_bool
        lib.jmin_sb_append_json_i64.argtypes = [ctypes.POINTER(_JminSb), ctypes.c_int64]
        lib.jmin_sb_append_json_i64.restype = ctypes.c_bool
        lib.jmin_sb_append_json_u64.argtypes = [ctypes.POINTER(_JminSb), ctypes.c_uint64]
        lib.jmin_sb_append_json_u64.restype = ctypes.c_bool
        lib.jmin_sb_append_json_f64.argtypes = [ctypes.POINTER(_JminSb), ctypes.c_double]
        lib.jmin_sb_append_json_f64.restype = ctypes.c_bool
        lib.jmin_sb_append_json_bool.argtypes = [ctypes.POINTER(_JminSb), ctypes.c_bool]
        lib.jmin_sb_append_json_bool.restype = ctypes.c_bool
        lib.jmin_escape_json_str.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        lib.jmin_escape_json_str.restype = ctypes.c_void_p

        # Parser & DOM signatures
        lib.jmin_parse.argtypes = [ctypes.c_char_p, ctypes.c_size_t, ctypes.POINTER(_JminErr)]
        lib.jmin_parse.restype = ctypes.c_void_p
        lib.jmin_parse_cstr.argtypes = [ctypes.c_char_p, ctypes.POINTER(_JminErr)]
        lib.jmin_parse_cstr.restype = ctypes.c_void_p
        lib.jmin_free.argtypes = [ctypes.c_void_p]
        lib.jmin_free.restype = None

        lib.jmin_type.argtypes = [ctypes.c_void_p]
        lib.jmin_type.restype = ctypes.c_int
        lib.jmin_is_null.argtypes = [ctypes.c_void_p]
        lib.jmin_is_null.restype = ctypes.c_bool
        lib.jmin_as_bool.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_bool)]
        lib.jmin_as_bool.restype = ctypes.c_bool
        lib.jmin_as_i64.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_int64)]
        lib.jmin_as_i64.restype = ctypes.c_bool
        lib.jmin_as_f64.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_double)]
        lib.jmin_as_f64.restype = ctypes.c_bool
        lib.jmin_as_str.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_size_t)]
        lib.jmin_as_str.restype = ctypes.c_void_p

        lib.jmin_arr_len.argtypes = [ctypes.c_void_p]
        lib.jmin_arr_len.restype = ctypes.c_size_t
        lib.jmin_arr_get.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
        lib.jmin_arr_get.restype = ctypes.c_void_p

        lib.jmin_obj_len.argtypes = [ctypes.c_void_p]
        lib.jmin_obj_len.restype = ctypes.c_size_t
        lib.jmin_obj_get.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
        lib.jmin_obj_get.restype = ctypes.c_void_p
        lib.jmin_obj_key_at.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)]
        lib.jmin_obj_key_at.restype = ctypes.c_void_p
        lib.jmin_obj_val_at.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
        lib.jmin_obj_val_at.restype = ctypes.c_void_p

        lib.jmin_obj_get_str.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]
        lib.jmin_obj_get_str.restype = ctypes.c_char_p
        lib.jmin_obj_get_bool.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_bool]
        lib.jmin_obj_get_bool.restype = ctypes.c_bool
        lib.jmin_obj_get_i64.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int64]
        lib.jmin_obj_get_i64.restype = ctypes.c_int64
        lib.jmin_obj_get_f64.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_double]
        lib.jmin_obj_get_f64.restype = ctypes.c_double

        lib.jmin_serialize_sb.argtypes = [ctypes.c_void_p, ctypes.POINTER(_JminSb)]
        lib.jmin_serialize_sb.restype = ctypes.c_bool
        lib.jmin_serialize.argtypes = [ctypes.c_void_p]
        lib.jmin_serialize.restype = ctypes.c_void_p

        cls._lib = lib

    @classmethod
    def tearDownClass(cls) -> None:
        if cls._tmpdir is not None:
            cls._tmpdir.cleanup()
            cls._tmpdir = None

    def _take_cstr(self, ptr: int | None) -> str:
        assert ptr is not None and ptr != 0
        try:
            return ctypes.string_at(ptr).decode("utf-8")
        finally:
            assert self._libc is not None
            self._libc.free(ptr)

    def test_files_exist(self) -> None:
        self.assertTrue(_JSON_MIN_H.is_file())
        self.assertTrue(_JSON_MIN_C.is_file())

    def test_string_builder_lifecycle_and_growth(self) -> None:
        lib = self._lib
        assert lib is not None

        sb = _JminSb()
        lib.jmin_sb_init(ctypes.byref(sb))
        empty_ptr = lib.jmin_sb_take(ctypes.byref(sb))
        self.assertEqual(self._take_cstr(empty_ptr), "")

        lib.jmin_sb_init_cap(ctypes.byref(sb), 16)
        self.assertTrue(lib.jmin_sb_append(ctypes.byref(sb), b"hello"))
        self.assertTrue(lib.jmin_sb_append_char(ctypes.byref(sb), b" "))
        self.assertTrue(lib.jmin_sb_append_fmt(ctypes.byref(sb), b"n=%d", 42))
        self.assertEqual(self._take_cstr(lib.jmin_sb_take(ctypes.byref(sb))), "hello n=42")

        # Growth past initial capacity
        lib.jmin_sb_init(ctypes.byref(sb))
        for i in range(200):
            self.assertTrue(lib.jmin_sb_append_fmt(ctypes.byref(sb), b"%03d,", i))
        lib.jmin_sb_reset(ctypes.byref(sb))
        self.assertEqual(sb.len, 0)
        self.assertTrue(lib.jmin_sb_append(ctypes.byref(sb), b"after_reset"))
        self.assertEqual(self._take_cstr(lib.jmin_sb_take(ctypes.byref(sb))), "after_reset")
        lib.jmin_sb_free(ctypes.byref(sb))

    def test_json_escaped_serialization(self) -> None:
        lib = self._lib
        assert lib is not None

        raw = b'a"b\\c\x00\x01\x08\x0c\n\r\t\x1f-utf8-\xc3\xa9'
        escaped_ptr = lib.jmin_escape_json_str(raw, len(raw))
        escaped = self._take_cstr(escaped_ptr)
        expected = r'"a\"b\\c\u0000\u0001\b\f\n\r\t\u001f-utf8-\u00e9"'.replace("\\u00e9", "\u00e9")
        self.assertEqual(escaped, expected)
        self.assertEqual(json.loads(escaped), raw.decode("utf-8"))

        # NULL string to jmin_escape_json_str -> ""
        self.assertEqual(self._take_cstr(lib.jmin_escape_json_str(None, 0)), '""')

        sb = _JminSb()
        lib.jmin_sb_init(ctypes.byref(sb))
        lib.jmin_sb_append(ctypes.byref(sb), b"{")
        lib.jmin_sb_append_json_str(ctypes.byref(sb), b"s")
        lib.jmin_sb_append(ctypes.byref(sb), b":")
        lib.jmin_sb_append_json_str_or_null(ctypes.byref(sb), None)
        lib.jmin_sb_append(ctypes.byref(sb), b",")
        lib.jmin_sb_append_json_str(ctypes.byref(sb), b"i")
        lib.jmin_sb_append(ctypes.byref(sb), b":")
        lib.jmin_sb_append_json_i64(ctypes.byref(sb), -(2**63))
        lib.jmin_sb_append(ctypes.byref(sb), b",")
        lib.jmin_sb_append_json_str(ctypes.byref(sb), b"u")
        lib.jmin_sb_append(ctypes.byref(sb), b":")
        lib.jmin_sb_append_json_u64(ctypes.byref(sb), 2**64 - 1)
        lib.jmin_sb_append(ctypes.byref(sb), b",")
        lib.jmin_sb_append_json_str(ctypes.byref(sb), b"f")
        lib.jmin_sb_append(ctypes.byref(sb), b":")
        lib.jmin_sb_append_json_f64(ctypes.byref(sb), -0.0)
        lib.jmin_sb_append(ctypes.byref(sb), b",")
        lib.jmin_sb_append_json_str(ctypes.byref(sb), b"nan")
        lib.jmin_sb_append(ctypes.byref(sb), b":")
        lib.jmin_sb_append_json_f64(ctypes.byref(sb), math.nan)
        lib.jmin_sb_append(ctypes.byref(sb), b",")
        lib.jmin_sb_append_json_str(ctypes.byref(sb), b"b")
        lib.jmin_sb_append(ctypes.byref(sb), b":")
        lib.jmin_sb_append_json_bool(ctypes.byref(sb), True)
        lib.jmin_sb_append(ctypes.byref(sb), b"}")

        out = self._take_cstr(lib.jmin_sb_take(ctypes.byref(sb)))
        parsed = json.loads(out)
        self.assertEqual(
            parsed,
            {
                "s": None,
                "i": -(2**63),
                "u": 2**64 - 1,
                "f": 0,
                "nan": None,
                "b": True,
            },
        )

    def test_parse_and_accessors_roundtrip(self) -> None:
        lib = self._lib
        assert lib is not None

        doc = {
            "null": None,
            "bool_t": True,
            "bool_f": False,
            "int": -42,
            "int_max": 2**63 - 1,
            "int_min": -(2**63),
            "float": 3.125,
            "exp": 1.5e-4,
            "str": 'hello "world"\n\t\\/\b\f\r\u2603',
            "arr": [1, "two", {"three": [True, False, None]}],
        }
        payload = json.dumps(doc, ensure_ascii=False).encode("utf-8")
        err = _JminErr()
        root = lib.jmin_parse(payload, len(payload), ctypes.byref(err))
        self.assertTrue(root, msg=f"parse failed: {err.msg.decode()}")
        try:
            self.assertEqual(lib.jmin_type(root), 5)  # JMIN_OBJ
            self.assertEqual(lib.jmin_obj_len(root), len(doc))
            self.assertTrue(lib.jmin_is_null(lib.jmin_obj_get(root, b"null")))
            self.assertTrue(lib.jmin_obj_get_bool(root, b"bool_t", False))
            self.assertFalse(lib.jmin_obj_get_bool(root, b"bool_f", True))
            self.assertEqual(lib.jmin_obj_get_i64(root, b"int", 0), -42)
            self.assertEqual(lib.jmin_obj_get_i64(root, b"int_max", 0), 2**63 - 1)
            self.assertEqual(lib.jmin_obj_get_i64(root, b"int_min", 0), -(2**63))
            self.assertAlmostEqual(lib.jmin_obj_get_f64(root, b"float", 0.0), 3.125)
            self.assertAlmostEqual(lib.jmin_obj_get_f64(root, b"exp", 0.0), 1.5e-4)
            self.assertEqual(
                lib.jmin_obj_get_str(root, b"str", b"").decode("utf-8"),
                doc["str"],
            )
            # Fallbacks on missing keys / wrong types
            self.assertEqual(lib.jmin_obj_get_str(root, b"missing", b"def"), b"def")
            self.assertEqual(lib.jmin_obj_get_i64(root, b"str", 99), 99)
            self.assertTrue(lib.jmin_obj_get_bool(root, b"missing", True))

            arr = lib.jmin_obj_get(root, b"arr")
            self.assertEqual(lib.jmin_arr_len(arr), 3)
            self.assertIsNone(lib.jmin_arr_get(arr, 3))

            serialized = self._take_cstr(lib.jmin_serialize(root))
            self.assertEqual(json.loads(serialized), doc)
        finally:
            lib.jmin_free(root)

    def test_unicode_escapes_and_embedded_nul(self) -> None:
        lib = self._lib
        assert lib is not None

        raw = rb'{"emoji":"\uD83D\uDE00","nul":"a\u0000b","ascii":"\u0041"}'
        err = _JminErr()
        root = lib.jmin_parse(raw, len(raw), ctypes.byref(err))
        self.assertTrue(root, msg=f"parse failed: {err.msg.decode()}")
        try:
            self.assertEqual(
                lib.jmin_obj_get_str(root, b"emoji", b"").decode("utf-8"),
                "\U0001f600",
            )
            self.assertEqual(
                lib.jmin_obj_get_str(root, b"ascii", b"").decode("utf-8"),
                "A",
            )
            nul_val = lib.jmin_obj_get(root, b"nul")
            slen = ctypes.c_size_t(0)
            sptr = lib.jmin_as_str(nul_val, ctypes.byref(slen))
            self.assertEqual(slen.value, 3)
            self.assertEqual(ctypes.string_at(sptr, slen.value), b"a\x00b")

            # Re-serializing preserves embedded NUL as \u0000
            re_ser = self._take_cstr(lib.jmin_serialize(root))
            self.assertEqual(json.loads(re_ser), {"emoji": "\U0001f600", "nul": "a\x00b", "ascii": "A"})
        finally:
            lib.jmin_free(root)

    def test_duplicate_keys_last_wins(self) -> None:
        lib = self._lib
        assert lib is not None

        err = _JminErr()
        root = lib.jmin_parse_cstr(b'{"k": 1, "k": 2}', ctypes.byref(err))
        self.assertTrue(root)
        try:
            self.assertEqual(lib.jmin_obj_get_i64(root, b"k", 0), 2)
        finally:
            lib.jmin_free(root)

    def test_concurrent_borrowed_views_and_vbm_serialization(self) -> None:
        from concurrent.futures import ThreadPoolExecutor

        lib = self._lib
        def roundtrip(i):
            # Exercise the actual ABI (including child lifetime and integer precision).
            raw = ('{"n":0,"n":%d,"values":["🌙",null,123456789012345678901]}' % i).encode()
            root = lib.jmin_parse(raw, len(raw), None)
            self.assertTrue(root)
            try:
                child = lib.jmin_obj_get(root, b'values')
                self.assertEqual(self._take_cstr(lib.jmin_serialize(child)),
                                 '["🌙",null,123456789012345678901]')
                self.assertEqual(lib.jmin_obj_get_i64(root, b'n', -1), i)
                self.assertEqual(self._take_cstr(lib.jmin_serialize(root)).encode(), raw)
            finally:
                lib.jmin_free(root)

        with ThreadPoolExecutor(max_workers=12) as workers:
            list(workers.map(roundtrip, range(600)))

    def test_document_size_and_depth_boundary(self) -> None:
        for raw in (b'[' * 128 + b'0' + b']' * 128,
                    b'{"content":"' + b'line\\n' * 300000 + b'"}'):
            root = self._lib.jmin_parse(raw, len(raw), None)
            self.assertTrue(root)
            try:
                self.assertEqual(self._take_cstr(self._lib.jmin_serialize(root)).encode(), raw)
            finally:
                self._lib.jmin_free(root)

    def test_syntax_errors_and_limits(self) -> None:
        lib = self._lib
        assert lib is not None

        bad_inputs = [
            b"",
            b"   ",
            b"123 456",
            b"{} []",
            b"01",
            b"-",
            b"1.",
            b"1e",
            b"1e309",
            b'"unterminated',
            rb'"bad\qescape"',
            b'"raw\nnewline"',
            rb'"\uD800"',
            rb'"\uDC00"',
            rb'"\uD800\u0041"',
            b"[1,]",
            b'{"a":1,}',
            b'{"a" 1}',
            b"tru",
            b"fals",
            b"nul",
            b"[" * 129 + b"]" * 129,
            b'"\xff"',
        ]
        for bad in bad_inputs:
            err = _JminErr()
            val = lib.jmin_parse(bad, len(bad), ctypes.byref(err))
            self.assertFalse(val, msg=f"expected parse failure for {bad!r}")
            self.assertTrue(len(err.msg) > 0, msg=f"expected error msg for {bad!r}")

        # NULL input
        err = _JminErr()
        self.assertFalse(lib.jmin_parse(None, 0, ctypes.byref(err)))
        self.assertFalse(lib.jmin_parse_cstr(None, ctypes.byref(err)))
        lib.jmin_free(None)
