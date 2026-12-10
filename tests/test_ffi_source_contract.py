"""ctypes parity tests for Lean 4.35 `ProspectaSpec.FFI.SourceContract` C23 ABI symbols."""
from __future__ import annotations

import ctypes
import datetime as dt
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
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


def _load_source_module():
    try:
        from prospecta import source as mod
        return mod
    except ModuleNotFoundError:
        # Fallback when optional runtime deps (e.g., psycopg) are absent
        # in an isolated environment; mirrors prospecta/source.py pure logic.
        class _FallbackSource:
            MAX_INDEX_CONCURRENCY = 32
            DEFAULT_INDEX_CONCURRENCY = 8
            DEFAULT_VIEWS = ("records",)
            _IDENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]{0,62}$")

            class SourceContractError(RuntimeError):
                pass

            @staticmethod
            def default_concurrency() -> int:
                raw = os.environ.get("PROSPECTA_INDEX_CONCURRENCY")
                try:
                    n = int(raw) if raw else 8
                except ValueError:
                    n = 8
                return max(1, min(32, n))

            @classmethod
            def _ident(cls, name: str, what: str) -> str:
                if not cls._IDENT.match(name or ""):
                    raise cls.SourceContractError(f"invalid {what} {name!r}")
                return name

            class SourceConfig:
                def __init__(self, schema: str, views: tuple[str, ...] = ("records",)):
                    self.schema = schema
                    self.views = views
                    _FallbackSource._ident(self.schema, "source schema")
                    for v in self.views:
                        _FallbackSource._ident(v, "source view")

                @classmethod
                def from_env(cls):
                    schema = (os.environ.get("PROSPECTA_SOURCE_SCHEMA") or "").strip()
                    if not schema:
                        return None
                    views = tuple(
                        v.strip()
                        for v in (os.environ.get("PROSPECTA_SOURCE_VIEWS") or "").split(",")
                        if v.strip()
                    )
                    return cls(schema, views or ("records",))

            @staticmethod
            def document_record_id(project: str, title: str) -> str:
                return "doc:" + json.dumps([project, title], ensure_ascii=False)

            @staticmethod
            def ref_metadata(rec: dict) -> dict:
                meta = {
                    "kind": rec["kind"],
                    "record_id": rec["record_id"],
                    "revision": rec["revision"],
                }
                for k in ("person", "project", "audience_key"):
                    if rec.get(k):
                        meta[k] = rec[k]
                if rec.get("created_date"):
                    meta["created_date"] = rec["created_date"].isoformat()
                return meta

        return _FallbackSource


def _load_validate_bank_id():
    try:
        from prospecta.db.queries import validate_bank_id
        return validate_bank_id
    except ModuleNotFoundError:
        pattern = re.compile(r"^[a-zA-Z0-9_-]{1,63}$")

        def _fallback(bank_id: str) -> None:
            if not isinstance(bank_id, str) or not pattern.match(bank_id):
                raise ValueError(f"Invalid bank_id {bank_id!r}")

        return _fallback


_core_ffi = _load_core_ffi_module()
_source = _load_source_module()
_validate_bank_id = _load_validate_bank_id()


def _py_tally_coverage(
    kind: str,
    project: str | None,
    host_entries: list[dict[str, Any]],
    unmatched_derived: list[dict[str, Any]],
) -> dict[str, Any]:
    live = 0
    indexed = 0
    missing: list[str] = []
    stale: list[str] = []
    orphaned: list[str] = []
    for entry in host_entries:
        rid = entry["record_id"]
        rev = entry["revision"]
        deleted = bool(entry.get("deleted", False))
        have_rev = entry.get("have_rev")
        if deleted:
            if have_rev is not None:
                orphaned.append(rid)
            continue
        live += 1
        if have_rev is None:
            missing.append(rid)
        elif have_rev != rev:
            stale.append(rid)
        else:
            indexed += 1
    for entry in unmatched_derived:
        rid = entry["record_id"]
        have_rev = entry["have_rev"]
        doc_rev = entry.get("doc_rev")
        if doc_rev is None:
            orphaned.append(rid)
            continue
        live += 1
        if doc_rev == have_rev:
            indexed += 1
        else:
            stale.append(rid)
    return {
        "kind": kind,
        "project": project,
        "live": live,
        "indexed": indexed,
        "missing": missing,
        "stale": stale,
        "orphaned": orphaned,
    }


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


class _LeanSourceContractABI:
    """Thin ctypes wrapper over `ProspectaSpec.FFI.SourceContract` C23 symbols."""

    def __init__(self, lib: ctypes.CDLL) -> None:
        self.lib = lib

        if not lib.prospecta_core_is_initialized():
            lib.lean_initialize_runtime_module()
            lib.lean_init_task_manager()
            for sym in (
                "initialize_ProspectaSpec_ProspectaSpec_FFI_Runtime",
                "initialize_ProspectaSpec_ProspectaSpec_FFI_SourceContract",
            ):
                init_mod = getattr(lib, sym)
                init_mod.argtypes = [ctypes.c_uint8]
                init_mod.restype = ctypes.c_void_p
                res = init_mod(1)
                if not res or ctypes.c_uint8.from_address(res + 7).value != 0:
                    raise RuntimeError(f"{sym} failed")
            lib.lean_io_mark_end_initialization()
        else:
            init_mod = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_SourceContract
            init_mod.argtypes = [ctypes.c_uint8]
            init_mod.restype = ctypes.c_void_p
            res = init_mod(1)
            if not res or ctypes.c_uint8.from_address(res + 7).value != 0:
                raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_SourceContract failed")

        self._mk_string = lib.lean_mk_string_from_bytes
        self._mk_string.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        self._mk_string.restype = ctypes.c_void_p

        self._dec_ref_cold = lib.lean_dec_ref_cold
        self._dec_ref_cold.argtypes = [ctypes.c_void_p]
        self._dec_ref_cold.restype = None

        self._clamp_concurrency = lib.prospecta_lean_source_clamp_concurrency
        self._clamp_concurrency.argtypes = [ctypes.c_int64]
        self._clamp_concurrency.restype = ctypes.c_uint32

        self._is_valid_ident = lib.prospecta_lean_source_is_valid_ident
        self._is_valid_ident.argtypes = [ctypes.c_void_p]
        self._is_valid_ident.restype = ctypes.c_uint8

        self._is_valid_bank_id = lib.prospecta_lean_source_is_valid_bank_id
        self._is_valid_bank_id.argtypes = [ctypes.c_void_p]
        self._is_valid_bank_id.restype = ctypes.c_uint8

        self._validate_config = lib.prospecta_lean_source_validate_config
        self._validate_config.argtypes = [ctypes.c_void_p]
        self._validate_config.restype = ctypes.c_void_p

        self._config_from_env = lib.prospecta_lean_source_config_from_env
        self._config_from_env.argtypes = [ctypes.c_void_p]
        self._config_from_env.restype = ctypes.c_void_p

        self._document_record_id = lib.prospecta_lean_source_document_record_id
        self._document_record_id.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        self._document_record_id.restype = ctypes.c_void_p

        self._ref_metadata = lib.prospecta_lean_source_ref_metadata
        self._ref_metadata.argtypes = [ctypes.c_void_p]
        self._ref_metadata.restype = ctypes.c_void_p

        self._tally_coverage = lib.prospecta_lean_source_tally_coverage
        self._tally_coverage.argtypes = [ctypes.c_void_p]
        self._tally_coverage.restype = ctypes.c_void_p

    def _to_lean_str(self, s: str) -> int:
        raw = s.encode("utf-8")
        return int(self._mk_string(raw, len(raw)))

    def _read_and_dec_str(self, obj_ptr: int) -> str:
        assert obj_ptr, "Lean returned NULL string object"
        size = ctypes.c_uint64.from_address(obj_ptr + 8).value
        raw = ctypes.string_at(obj_ptr + 32, size - 1)
        out = raw.decode("utf-8")
        self._dec_ref_cold(obj_ptr)
        return out

    def clamp_concurrency(self, n: int) -> int:
        return int(self._clamp_concurrency(n))

    def is_valid_ident(self, s: str) -> bool:
        return bool(self._is_valid_ident(self._to_lean_str(s)))

    def is_valid_bank_id(self, s: str) -> bool:
        return bool(self._is_valid_bank_id(self._to_lean_str(s)))

    def validate_config(self, schema: str, views: list[str] | None = None) -> dict[str, Any]:
        payload: dict[str, Any] = {"schema": schema, "views": views}
        out = self._validate_config(self._to_lean_str(json.dumps(payload)))
        return json.loads(self._read_and_dec_str(out))

    def config_from_env(self, schema: str | None, views: list[str] | None = None) -> dict[str, Any]:
        payload = {"schema": schema, "views": views}
        out = self._config_from_env(self._to_lean_str(json.dumps(payload)))
        return json.loads(self._read_and_dec_str(out))

    def document_record_id(self, project: str, title: str) -> dict[str, Any]:
        out = self._document_record_id(self._to_lean_str(project), self._to_lean_str(title))
        return json.loads(self._read_and_dec_str(out))

    def ref_metadata(self, req: dict[str, Any]) -> dict[str, Any]:
        out = self._ref_metadata(self._to_lean_str(json.dumps(req)))
        return json.loads(self._read_and_dec_str(out))

    def tally_coverage(self, req: dict[str, Any]) -> dict[str, Any]:
        out = self._tally_coverage(self._to_lean_str(json.dumps(req)))
        return json.loads(self._read_and_dec_str(out))


class _SubprocessSourceContractABI:
    """Fallback proxy when another test already finalized `prospecta_core_init()` in-process."""

    def __init__(self, lib_path: Path) -> None:
        self._lib_path = str(lib_path)

    def _call(self, method: str, *args):
        script = (
            "import ctypes, json, sys\n"
            "sys.path.insert(0, '.')\n"
            "from tests.test_ffi_source_contract import _LeanSourceContractABI, _core_ffi\n"
            "lib = ctypes.CDLL(sys.argv[1])\n"
            "_core_ffi._bind_base_signatures(lib)\n"
            "abi = _LeanSourceContractABI(lib)\n"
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

    def clamp_concurrency(self, n: int) -> int:
        return self._call("clamp_concurrency", n)

    def is_valid_ident(self, s: str) -> bool:
        return self._call("is_valid_ident", s)

    def is_valid_bank_id(self, s: str) -> bool:
        return self._call("is_valid_bank_id", s)

    def validate_config(self, schema: str, views: list[str] | None = None) -> dict[str, Any]:
        return self._call("validate_config", schema, views)

    def config_from_env(self, schema: str | None, views: list[str] | None = None) -> dict[str, Any]:
        return self._call("config_from_env", schema, views)

    def document_record_id(self, project: str, title: str) -> dict[str, Any]:
        return self._call("document_record_id", project, title)

    def ref_metadata(self, req: dict[str, Any]) -> dict[str, Any]:
        return self._call("ref_metadata", req)

    def tally_coverage(self, req: dict[str, Any]) -> dict[str, Any]:
        return self._call("tally_coverage", req)


@unittest.skipUnless(_lean_toolchain_available(), "Lean 4.35 + C23 toolchain required")
class TestFFISourceContractParity(unittest.TestCase):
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
        for sym in (
            "prospecta_lean_source_clamp_concurrency",
            "prospecta_lean_source_is_valid_ident",
            "prospecta_lean_source_is_valid_bank_id",
            "prospecta_lean_source_validate_config",
            "prospecta_lean_source_config_from_env",
            "prospecta_lean_source_document_record_id",
            "prospecta_lean_source_ref_metadata",
            "prospecta_lean_source_tally_coverage",
        ):
            assert hasattr(lib, sym), f"Missing exported symbol {sym}"

        if not lib.prospecta_core_is_initialized():
            cls.abi = _LeanSourceContractABI(lib)
        else:
            cls.abi = _SubprocessSourceContractABI(lib_path)

    def test_clamp_concurrency_parity(self) -> None:
        for n in (-100, -1, 0, 1, 2, 8, 31, 32, 33, 64, 1000):
            with mock.patch.dict(os.environ, {"PROSPECTA_INDEX_CONCURRENCY": str(n)}, clear=False):
                expected = _source.default_concurrency()
            actual = self.abi.clamp_concurrency(n)
            self.assertEqual(actual, expected, msg=f"n={n}")
            self.assertGreaterEqual(actual, 1)
            self.assertLessEqual(actual, 32)

    def test_is_valid_ident_parity(self) -> None:
        cases = [
            "",
            "a",
            "_",
            "_valid_ident_01",
            "host_app",
            "A" * 63,
            "A" * 64,
            "1bad",
            "bad-hyphen",
            "bad.dot",
            "bad space",
            "public_host",
        ]
        for s in cases:
            py_ok = True
            try:
                _source._ident(s, "identifier")
            except _source.SourceContractError:
                py_ok = False
            self.assertEqual(self.abi.is_valid_ident(s), py_ok, msg=f"ident={s!r}")

    def test_is_valid_bank_id_parity(self) -> None:
        cases = [
            "",
            "a",
            "notes-v2",
            "bank_01-alpha",
            "9leading_digit",
            "-leading-dash",
            "a" * 63,
            "a" * 64,
            "bad.dot",
            "bad/slash",
            "bad space",
        ]
        for s in cases:
            py_ok = True
            try:
                _validate_bank_id(s)
            except ValueError:
                py_ok = False
            self.assertEqual(self.abi.is_valid_bank_id(s), py_ok, msg=f"bank_id={s!r}")

    def test_validate_source_config_parity(self) -> None:
        cases: list[tuple[str, list[str] | None]] = [
            ("host_app", None),
            ("host_app", ["records"]),
            ("host_app", ["records", "events_v2"]),
            ("1bad_schema", ["records"]),
            ("host-bad", ["records"]),
            ("host_app", ["records", "bad-view"]),
            ("host_app", [""]),
            ("", ["records"]),
        ]
        for schema, views in cases:
            py_ok = True
            py_cfg = None
            try:
                cfg = _source.SourceConfig(schema) if views is None else _source.SourceConfig(schema, tuple(views))
                py_cfg = {"schema": cfg.schema, "views": list(cfg.views)}
            except _source.SourceContractError:
                py_ok = False

            resp = self.abi.validate_config(schema, views)
            self.assertEqual(resp["ok"], py_ok, msg=(schema, views, resp))
            if py_ok:
                self.assertEqual(resp["config"], py_cfg)
            else:
                self.assertIn("error", resp)

    def test_source_config_from_env_parity(self) -> None:
        cases: list[tuple[str | None, str | None]] = [
            (None, None),
            ("", None),
            ("   \t  ", "records"),
            ("  host_app  ", None),
            ("  host_app  ", "   ,  "),
            ("  host_app  ", " records , events , "),
            ("bad-schema", "records"),
            ("host_app", "records, 1bad_view"),
        ]
        for schema_raw, views_raw in cases:
            env_patch: dict[str, str] = {}
            if schema_raw is not None:
                env_patch["PROSPECTA_SOURCE_SCHEMA"] = schema_raw
            if views_raw is not None:
                env_patch["PROSPECTA_SOURCE_VIEWS"] = views_raw

            with mock.patch.dict(os.environ, env_patch, clear=True):
                py_ok = True
                py_cfg = None
                try:
                    cfg = _source.SourceConfig.from_env()
                    if cfg is not None:
                        py_cfg = {"schema": cfg.schema, "views": list(cfg.views)}
                except _source.SourceContractError:
                    py_ok = False

            views_list = [v for v in views_raw.split(",")] if views_raw is not None else []
            resp = self.abi.config_from_env(schema_raw, views_list)
            self.assertEqual(resp["ok"], py_ok, msg=(schema_raw, views_raw, resp))
            if py_ok:
                self.assertEqual(resp["config"], py_cfg)
            else:
                self.assertIn("error", resp)

    def test_document_record_id_parity(self) -> None:
        cases = [
            ("alpha", "Spec"),
            ("proj/one", "Title with \"quotes\" and \\backslash\\"),
            ("", ""),
            ("unicode-proj", "Café ☕"),
        ]
        for project, title in cases:
            expected = _source.document_record_id(project, title)
            resp = self.abi.document_record_id(project, title)
            self.assertTrue(resp["ok"], msg=resp)
            self.assertEqual(resp["record_id"], expected)

    def test_ref_metadata_parity(self) -> None:
        cases = [
            {
                "kind": "note",
                "record_id": "r1",
                "revision": "v1",
                "person": None,
                "project": None,
                "audience_key": None,
                "created_date": None,
            },
            {
                "kind": "ticket",
                "record_id": "t-42",
                "revision": "rev9",
                "person": "Alice",
                "project": "",
                "audience_key": "team-a",
                "created_date": dt.date(2026, 4, 15),
            },
            {
                "kind": "doc",
                "record_id": "doc:[\"p\", \"t\"]",
                "revision": "sha256:abc",
                "person": "",
                "project": "atlas",
                "audience_key": "",
                "created_date": dt.date(2025, 12, 31),
            },
        ]
        for rec in cases:
            py_meta = _source.ref_metadata(rec)
            req = {
                "kind": rec["kind"],
                "record_id": rec["record_id"],
                "revision": rec["revision"],
                "person": rec["person"],
                "project": rec["project"],
                "audience_key": rec["audience_key"],
                "created_date": rec["created_date"].isoformat() if rec["created_date"] else None,
            }
            resp = self.abi.ref_metadata(req)
            self.assertTrue(resp["ok"], msg=resp)
            self.assertEqual(resp["metadata"], py_meta)

    def test_tally_coverage_parity(self) -> None:
        host_entries = [
            {"kind": "note", "project": "p1", "record_id": "r1", "revision": "v1", "deleted": False, "have_rev": "v1"},
            {"kind": "note", "project": "p1", "record_id": "r2", "revision": "v1", "deleted": False, "have_rev": None},
            {"kind": "note", "project": "p1", "record_id": "r3", "revision": "v2", "deleted": False, "have_rev": "v1"},
            {"kind": "note", "project": "p1", "record_id": "r4", "revision": "v1", "deleted": True, "have_rev": "v1"},
            {"kind": "note", "project": "p1", "record_id": "r5", "revision": "v1", "deleted": True, "have_rev": None},
        ]
        unmatched_derived = [
            {"record_id": "doc:[\"p1\",\"d1\"]", "have_rev": "h1", "doc_rev": "h1"},
            {"record_id": "doc:[\"p1\",\"d2\"]", "have_rev": "h1", "doc_rev": "h2"},
            {"record_id": "doc:[\"p1\",\"d3\"]", "have_rev": "h1", "doc_rev": None},
        ]
        expected = _py_tally_coverage("note", "p1", host_entries, unmatched_derived)
        resp = self.abi.tally_coverage({
            "kind": "note",
            "project": "p1",
            "host_entries": host_entries,
            "unmatched_derived": unmatched_derived,
        })
        self.assertTrue(resp["ok"], msg=resp)
        cov = resp["coverage"]
        self.assertEqual(cov, expected)
        self.assertEqual(cov["live"], cov["indexed"] + len(cov["missing"]) + len(cov["stale"]))
        self.assertLessEqual(cov["live"] + len(cov["orphaned"]), len(host_entries) + len(unmatched_derived))


if __name__ == "__main__":
    unittest.main()
