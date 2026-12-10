"""ctypes parity tests for Lean 4.35 `ProspectaSpec.FFI.FiltersIgnore` C23 ABI symbols."""
from __future__ import annotations

import ctypes
import datetime as dt
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any
from unittest import mock

_REPO_ROOT = Path(__file__).resolve().parent.parent
_BUILD_SCRIPT = _REPO_ROOT / "scripts" / "build_core.sh"


def _load_core_ffi_module():
    try:
        from prospecta import _core_ffi as mod
        return mod
    except ModuleNotFoundError:
        spec = importlib.util.spec_from_file_location(
            "prospecta_core_ffi",
            _REPO_ROOT / "prospecta" / "_core_ffi.py",
        )
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod


def _load_local_module(name: str, rel_path: str):
    if name in sys.modules:
        return sys.modules[name]
    spec = importlib.util.spec_from_file_location(name, _REPO_ROOT / rel_path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


_core_ffi = _load_core_ffi_module()
_filters = _load_local_module("prospecta_filters_mod", "prospecta/_filters.py")
_ignore = _load_local_module("prospecta_ignore_mod", "prospecta/_ignore.py")


def _load_resolve_reindex_mode():
    try:
        from prospecta.docs_reindex import resolve_reindex_mode
        return resolve_reindex_mode
    except ModuleNotFoundError:
        # Lightweight fallback when optional runtime deps (e.g., psycopg) are absent
        # in an isolated environment; mirrors prospecta/docs_reindex.py:resolve_reindex_mode.
        valid = ("sync", "async", "none")

        def _fallback(mode: str | None = None) -> str:
            raw = os.environ.get("PROSPECTA_DOCS_REINDEX_MODE") if mode is None else mode
            if raw is None or (isinstance(raw, str) and not raw.strip()):
                return "sync"
            if not isinstance(raw, str):
                raise ValueError(f"Invalid reindex mode {raw!r}; expected one of {valid}")
            norm = raw.strip().lower()
            if norm not in valid:
                raise ValueError(f"Invalid reindex mode {mode!r}; expected one of {valid}")
            return norm

        return _fallback


_resolve_reindex_mode = _load_resolve_reindex_mode()


def _py_doc_metadata(metadata: dict[str, Any], frontmatter: dict[str, Any]) -> dict[str, Any]:
    fields = _filters.filter_fields(metadata, frontmatter)
    derived: dict[str, Any] = {}
    if fields["created_on"] is not None:
        iso = fields["created_on"].isoformat()
        derived["created"] = iso
        derived["created_on"] = iso
    if fields["person"] is not None:
        derived["person"] = fields["person"]
    return {**derived, **(metadata or {})}


def _py_body_and_offset(content: str, parsed_body: str) -> tuple[str, int]:
    if not parsed_body.strip():
        return content, 0
    off = content.find(parsed_body)
    return parsed_body, max(off, 0)


def _encode_json_value(val: Any) -> Any:
    if isinstance(val, dt.datetime):
        d = val.date()
        return {"__date__": {"year": d.year, "month": d.month, "day": d.day}}
    if isinstance(val, dt.date):
        return {"__date__": {"year": val.year, "month": val.month, "day": val.day}}
    if isinstance(val, dict):
        return {k: _encode_json_value(v) for k, v in val.items()}
    if isinstance(val, (list, tuple)):
        return [_encode_json_value(v) for v in val]
    return val


def _lean_toolchain_available() -> bool:
    has_cc = any(shutil.which(c) is not None for c in ("clang", "gcc", "leanc"))
    if not has_cc:
        return False
    if shutil.which("lean") is not None and shutil.which("lake") is not None:
        return True
    for base in (
        Path.home() / ".local" / "share" / "mise" / "installs" / "github-leanprover-lean4" / "4.35.0" / "bin",
        Path("/home/dt/.local/share/mise/installs/github-leanprover-lean4/4.35.0/bin"),
        Path.home() / ".elan" / "toolchains" / "leanprover--lean4---4.35.0" / "bin",
    ):
        if (base / "lean").is_file() and (base / "lake").is_file():
            return True
    return False


class _LeanFiltersIgnoreABI:
    """Thin ctypes wrapper over `ProspectaSpec.FFI.FiltersIgnore` C23 symbols."""

    def __init__(self, lib: ctypes.CDLL) -> None:
        self.lib = lib

        if not lib.prospecta_core_is_initialized():
            lib.lean_initialize_runtime_module()
            lib.lean_init_task_manager()
            for sym in (
                "initialize_ProspectaSpec_ProspectaSpec_FFI_Runtime",
                "initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore",
            ):
                init_mod = getattr(lib, sym)
                init_mod.argtypes = [ctypes.c_uint8]
                init_mod.restype = ctypes.c_void_p
                res = init_mod(1)
                if not res or ctypes.c_uint8.from_address(res + 7).value != 0:
                    raise RuntimeError(f"{sym} failed")
            lib.lean_io_mark_end_initialization()
        else:
            init_mod = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore
            init_mod.argtypes = [ctypes.c_uint8]
            init_mod.restype = ctypes.c_void_p
            res = init_mod(1)
            if not res or ctypes.c_uint8.from_address(res + 7).value != 0:
                raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore failed")

        self._mk_string = lib.lean_mk_string_from_bytes
        self._mk_string.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        self._mk_string.restype = ctypes.c_void_p

        self._coerce_date = lib.prospecta_lean_coerce_date
        self._coerce_date.argtypes = [ctypes.c_void_p]
        self._coerce_date.restype = ctypes.c_void_p

        self._filter_fields = lib.prospecta_lean_filter_fields
        self._filter_fields.argtypes = [ctypes.c_void_p]
        self._filter_fields.restype = ctypes.c_void_p

        self._doc_metadata = lib.prospecta_lean_doc_metadata
        self._doc_metadata.argtypes = [ctypes.c_void_p]
        self._doc_metadata.restype = ctypes.c_void_p

        self._body_and_offset = lib.prospecta_lean_body_and_offset
        self._body_and_offset.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        self._body_and_offset.restype = ctypes.c_void_p

        self._parse_ignore_patterns = lib.prospecta_lean_parse_ignore_patterns
        self._parse_ignore_patterns.argtypes = [ctypes.c_void_p]
        self._parse_ignore_patterns.restype = ctypes.c_void_p

        self._should_ignore = lib.prospecta_lean_should_ignore
        self._should_ignore.argtypes = [ctypes.c_void_p]
        self._should_ignore.restype = ctypes.c_void_p

        self._resolve_reindex_mode = lib.prospecta_lean_resolve_reindex_mode
        self._resolve_reindex_mode.argtypes = [ctypes.c_void_p]
        self._resolve_reindex_mode.restype = ctypes.c_void_p

    def _to_lean_str(self, s: str) -> int:
        raw = s.encode("utf-8")
        return int(self._mk_string(raw, len(raw)))

    @staticmethod
    def _from_lean_str(obj_ptr: int) -> str:
        size = ctypes.c_uint64.from_address(obj_ptr + 8).value
        raw = ctypes.string_at(obj_ptr + 32, size - 1)
        return raw.decode("utf-8")

    def coerce_date(self, value: Any) -> dict:
        out = self._coerce_date(self._to_lean_str(json.dumps({"value": _encode_json_value(value)})))
        return json.loads(self._from_lean_str(out))

    def filter_fields(self, sources: list[dict[str, Any] | None]) -> dict:
        payload = {"sources": [_encode_json_value(s) for s in sources]}
        out = self._filter_fields(self._to_lean_str(json.dumps(payload)))
        return json.loads(self._from_lean_str(out))

    def doc_metadata(self, metadata: dict[str, Any] | None, frontmatter: dict[str, Any] | None) -> dict:
        payload = {
            "metadata": _encode_json_value(metadata),
            "frontmatter": _encode_json_value(frontmatter),
        }
        out = self._doc_metadata(self._to_lean_str(json.dumps(payload)))
        return json.loads(self._from_lean_str(out))

    def body_and_offset(self, content: str, parsed_body: str) -> dict:
        out = self._body_and_offset(self._to_lean_str(content), self._to_lean_str(parsed_body))
        return json.loads(self._from_lean_str(out))

    def parse_ignore_patterns(self, content: str) -> dict:
        out = self._parse_ignore_patterns(self._to_lean_str(content))
        return json.loads(self._from_lean_str(out))

    def should_ignore(self, path_parts: list[str], root_parts: list[str], patterns: list[str]) -> dict:
        payload = {"path_parts": path_parts, "root_parts": root_parts, "patterns": patterns}
        out = self._should_ignore(self._to_lean_str(json.dumps(payload)))
        return json.loads(self._from_lean_str(out))

    def resolve_reindex_mode(self, mode: str | None, env_mode: str | None) -> dict:
        payload = {"mode": mode, "env_mode": env_mode}
        out = self._resolve_reindex_mode(self._to_lean_str(json.dumps(payload)))
        return json.loads(self._from_lean_str(out))


class _SubprocessFiltersIgnoreABI:
    """Fallback proxy when another test already finalized `prospecta_core_init()` in-process."""

    def __init__(self, lib_path: Path) -> None:
        self._lib_path = str(lib_path)

    def _call(self, method: str, *args):
        script = (
            "import ctypes, json, sys\n"
            "sys.path.insert(0, '.')\n"
            "from tests.test_ffi_filters_ignore import _LeanFiltersIgnoreABI, _core_ffi\n"
            "lib = ctypes.CDLL(sys.argv[1])\n"
            "_core_ffi._bind_base_signatures(lib)\n"
            "abi = _LeanFiltersIgnoreABI(lib)\n"
            "payload = json.loads(sys.stdin.read())\n"
            "res = getattr(abi, payload['method'])(*payload['args'])\n"
            "print(json.dumps(res))\n"
        )
        proc = subprocess.run(
            [sys.executable, "-c", script, self._lib_path],
            input=json.dumps({"method": method, "args": list(args)}),
            cwd=str(_REPO_ROOT),
            capture_output=True,
            text=True,
            check=True,
        )
        return json.loads(proc.stdout)

    def coerce_date(self, value: Any) -> dict:
        return self._call("coerce_date", _encode_json_value(value))

    def filter_fields(self, sources: list[dict[str, Any] | None]) -> dict:
        return self._call("filter_fields", [_encode_json_value(s) for s in sources])

    def doc_metadata(self, metadata: dict[str, Any] | None, frontmatter: dict[str, Any] | None) -> dict:
        return self._call("doc_metadata", _encode_json_value(metadata), _encode_json_value(frontmatter))

    def body_and_offset(self, content: str, parsed_body: str) -> dict:
        return self._call("body_and_offset", content, parsed_body)

    def parse_ignore_patterns(self, content: str) -> dict:
        return self._call("parse_ignore_patterns", content)

    def should_ignore(self, path_parts: list[str], root_parts: list[str], patterns: list[str]) -> dict:
        return self._call("should_ignore", path_parts, root_parts, patterns)

    def resolve_reindex_mode(self, mode: str | None, env_mode: str | None) -> dict:
        return self._call("resolve_reindex_mode", mode, env_mode)


@unittest.skipUnless(_lean_toolchain_available(), "Lean 4.35 + C23 toolchain required")
class TestFFIFiltersIgnoreParity(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        proc = subprocess.run(
            ["bash", str(_BUILD_SCRIPT)],
            cwd=str(_REPO_ROOT),
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            raise AssertionError(f"build_core.sh failed:\n{proc.stderr or proc.stdout}")
        combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
        if "warning:" in combined.lower():
            raise AssertionError(f"build_core.sh emitted warnings:\n{combined}")

        _core_ffi.reset_cache_for_tests()
        lib_path = _core_ffi.find_core_library(auto_build=False)
        lib = ctypes.CDLL(str(lib_path))
        _core_ffi._bind_base_signatures(lib)
        if not lib.prospecta_core_is_initialized():
            cls.abi = _LeanFiltersIgnoreABI(lib)
        else:
            cls.abi = _SubprocessFiltersIgnoreABI(lib_path)

    def test_coerce_date_parity(self) -> None:
        cases: list[Any] = [
            None,
            True,
            False,
            20260401,
            {"nested": "2026-04-01"},
            ["2026-04-01"],
            "",
            "2026-04",
            "not-a-date",
            "2026-02-30",
            "2024-02-29",
            "2025-02-29",
            "  2026-04-15T12:34:56Z  ",
            dt.date(2026, 4, 1),
            dt.datetime(2026, 4, 2, 9, 30, 0),
        ]
        for val in cases:
            py_d = _filters.coerce_date(val)
            expected = py_d.isoformat() if py_d is not None else None
            resp = self.abi.coerce_date(val)
            self.assertTrue(resp["ok"], msg=(val, resp))
            self.assertEqual(resp["date"], expected, msg=val)

    def test_filter_fields_and_doc_metadata_parity(self) -> None:
        source_pairs: list[tuple[dict[str, Any] | None, dict[str, Any] | None]] = [
            (None, None),
            ({}, {}),
            (
                {"created_on": "2026-04-01", "person": "  Alice  "},
                {"created_on": "2020-01-01", "person": "Bob", "type": "note"},
            ),
            (
                {"created": "bad-date", "date": "2025-12-31", "person": ["  Carol ", "Dan"]},
                {"source_kind": "journal", "created_on": "2020-01-01"},
            ),
            (
                {"person": True, "type": ["", "   "]},
                {"created": dt.date(2024, 2, 29), "person": 42, "source_kind": "memo"},
            ),
            (
                {"created": "custom-raw-string"},
                {"created": "2026-04-01", "person": "Eve"},
            ),
        ]
        for meta, fm in source_pairs:
            py_fields = _filters.filter_fields(meta, fm)
            resp = self.abi.filter_fields([meta, fm])
            self.assertTrue(resp["ok"], msg=resp)
            self.assertEqual(
                resp["created_on"],
                py_fields["created_on"].isoformat() if py_fields["created_on"] else None,
            )
            self.assertEqual(resp["person"], py_fields["person"])
            self.assertEqual(resp["source_kind"], py_fields["source_kind"])

            py_doc_meta = _py_doc_metadata(meta or {}, fm or {})
            meta_resp = self.abi.doc_metadata(meta, fm)
            self.assertTrue(meta_resp["ok"], msg=meta_resp)
            self.assertEqual(meta_resp["metadata"], _encode_json_value(py_doc_meta))

    def test_body_and_offset_parity(self) -> None:
        cases = [
            ("---\ntitle: Hi\n---\n\nHello body", "Hello body"),
            ("---\ntitle: Empty\n---\n   \n  ", "   \n  "),
            ("Plain note without frontmatter", "Plain note without frontmatter"),
            ("Prefix\n\nBody text", "Missing body"),
        ]
        for content, parsed_body in cases:
            exp_body, exp_off = _py_body_and_offset(content, parsed_body)
            resp = self.abi.body_and_offset(content, parsed_body)
            self.assertTrue(resp["ok"], msg=resp)
            self.assertEqual((resp["body"], resp["offset"]), (exp_body, exp_off))

    def test_ignore_patterns_and_should_ignore_parity(self) -> None:
        ignore_text = "\n# comment line\n\n*.log\nprivate/\n!keep.log\n"
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".memoryignore").write_text(ignore_text, encoding="utf-8")
            _ignore.clear_ignore_cache()
            py_patterns = _ignore.load_ignore_patterns(root)

            lean_pats = self.abi.parse_ignore_patterns(ignore_text)
            self.assertTrue(lean_pats["ok"], msg=lean_pats)
            self.assertEqual(lean_pats["patterns"], py_patterns)

            rel_paths = [
                ("notes", "a.md"),
                ("notes", "debug.log"),
                ("notes", "keep.log"),
                ("private", "secret.md"),
                ("sub", "private", "secret.md"),
                (".git", "config"),
                ("repo", ".venv", "pyvenv.cfg"),
                ("build", "pkg.egg-info"),
                ("keep.log",),
            ]
            root_parts = list(root.parts)
            for rel in rel_paths:
                p = root.joinpath(*rel)
                py_ignored = _ignore.should_ignore(p, root)
                resp = self.abi.should_ignore(list(p.parts), root_parts, lean_pats["patterns"])
                self.assertTrue(resp["ok"], msg=(rel, resp))
                self.assertEqual(resp["ignored"], py_ignored, msg=rel)

    def test_resolve_reindex_mode_parity(self) -> None:
        cases: list[tuple[str | None, str | None]] = [
            (None, None),
            (None, "sync"),
            (None, "  ASYNC "),
            (None, "none"),
            (None, "   "),
            ("sync", "none"),
            ("  ASYNC ", "none"),
            ("NoNe", "sync"),
            ("   ", "async"),
            ("invalid", None),
            (None, "bogus"),
        ]
        for mode, env_mode in cases:
            env_patch = {} if env_mode is None else {"PROSPECTA_DOCS_REINDEX_MODE": env_mode}
            with mock.patch.dict(os.environ, env_patch, clear=True):
                py_ok = True
                py_mode: str | None = None
                try:
                    py_mode = _resolve_reindex_mode(mode)
                except ValueError:
                    py_ok = False

            resp = self.abi.resolve_reindex_mode(mode, env_mode)
            self.assertEqual(resp["ok"], py_ok, msg=(mode, env_mode, resp))
            if py_ok:
                self.assertEqual(resp["mode"], py_mode, msg=(mode, env_mode))
            else:
                self.assertIn("Invalid reindex mode", resp["error"])


if __name__ == "__main__":
    unittest.main()
