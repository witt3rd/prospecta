"""ctypes parity tests for Lean 4.35 `ProspectaSpec.FFI.ProfilePolicy` C23 ABI symbols.

Loads `native/build/libprospecta_core.so` via `prospecta._core_ffi.load_core_library()`,
initializes the `ProspectaSpec.FFI.ProfilePolicy` Lean module, and exercises the exported
C-ABI symbols:
  - `prospecta_lean_validate_bank_profile`
  - `prospecta_lean_default_profile_config`
  - `prospecta_lean_validate_profile_config`
  - `prospecta_lean_effective_profile_config`
  - `prospecta_lean_retire_block_code`

Verifies 100% parity against `prospecta.bank_defaults` (`validate_bank_profile`,
`default_profile_config`, `validate_profile_config`, `effective_profile_config`)
and `prospecta.dream` retire-block semantics.
"""
from __future__ import annotations

import ctypes
import importlib.util
import json
import shutil
import unittest
from pathlib import Path
from typing import Any

_REPO_ROOT = Path(__file__).resolve().parent.parent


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


_core_ffi = _load_core_ffi_module()

def _load_bank_defaults():
    try:
        from prospecta import bank_defaults as mod
        return mod
    except ModuleNotFoundError:
        spec = importlib.util.spec_from_file_location(
            "prospecta_bank_defaults",
            _REPO_ROOT / "prospecta" / "bank_defaults.py",
        )
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod


bank_defaults = _load_bank_defaults()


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


class _LeanStringBridge:
    """Minimal C-ABI bridge to call Lean `@[export]` functions taking/returning `String`."""

    def __init__(self, lib: ctypes.CDLL) -> None:
        self.lib = lib

        # Lean runtime string helpers from libleanshared
        lib.lean_mk_string.argtypes = [ctypes.c_char_p]
        lib.lean_mk_string.restype = ctypes.c_void_p

        lib.lean_dec_ref_cold.argtypes = [ctypes.c_void_p]
        lib.lean_dec_ref_cold.restype = None

        # Module initializer for ProspectaSpec.FFI.ProfilePolicy
        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_ProfilePolicy.argtypes = [ctypes.c_uint8]
        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_ProfilePolicy.restype = ctypes.c_void_p

        res = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_ProfilePolicy(1)
        if res:
            self._dec_ref(res)

        # @[export] ProfilePolicy symbols
        lib.prospecta_lean_validate_bank_profile.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_validate_bank_profile.restype = ctypes.c_uint32

        lib.prospecta_lean_default_profile_config.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_default_profile_config.restype = ctypes.c_void_p

        lib.prospecta_lean_validate_profile_config.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        lib.prospecta_lean_validate_profile_config.restype = ctypes.c_void_p

        lib.prospecta_lean_effective_profile_config.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        lib.prospecta_lean_effective_profile_config.restype = ctypes.c_void_p

        lib.prospecta_lean_retire_block_code.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        lib.prospecta_lean_retire_block_code.restype = ctypes.c_uint32

    def _mk_str(self, s: str) -> ctypes.c_void_p:
        ptr = self.lib.lean_mk_string(s.encode("utf-8"))
        assert ptr, "lean_mk_string returned NULL"
        return ptr

    def _dec_ref(self, obj: ctypes.c_void_p) -> None:
        # lean_dec_ref_cold is exported in libleanshared; safe for RC==1 heap objects.
        if obj:
            self.lib.lean_dec_ref_cold(obj)

    def _read_and_dec_str(self, obj: ctypes.c_void_p) -> str:
        assert obj, "Lean returned NULL string object"
        # Layout of lean_string_object (include/lean/lean.h):
        #   lean_object m_header (8 bytes: int m_rc, unsigned m_cs_sz:16, m_other:8, m_tag:8)
        #   size_t m_size (8 bytes on 64-bit)
        #   size_t m_capacity (8 bytes)
        #   size_t m_length (8 bytes)
        #   char m_data[] (offset 32 on 64-bit)
        offset = ctypes.sizeof(ctypes.c_size_t) * 4
        raw = ctypes.c_char_p(obj + offset).value
        assert raw is not None
        out = raw.decode("utf-8")
        self._dec_ref(obj)
        return out

    def validate_bank_profile(self, profile: str) -> bool:
        p = self._mk_str(profile)
        return bool(self.lib.prospecta_lean_validate_bank_profile(p))

    def default_profile_config(self, profile: str) -> dict[str, Any]:
        p = self._mk_str(profile)
        res = self.lib.prospecta_lean_default_profile_config(p)
        return json.loads(self._read_and_dec_str(res))

    def validate_profile_config(self, config: Any, profile: str | None = None) -> dict[str, Any]:
        c = self._mk_str(json.dumps(config))
        p = self._mk_str(json.dumps(profile))
        res = self.lib.prospecta_lean_validate_profile_config(c, p)
        return json.loads(self._read_and_dec_str(res))

    def effective_profile_config(self, profile: str, stored: dict[str, Any] | None = None) -> dict[str, Any]:
        p = self._mk_str(profile)
        s = self._mk_str("null" if stored is None else json.dumps(stored))
        res = self.lib.prospecta_lean_effective_profile_config(p, s)
        return json.loads(self._read_and_dec_str(res))

    def retire_block_code(self, profile: str, stored: dict[str, Any] | None = None) -> int:
        p = self._mk_str(profile)
        s = self._mk_str("null" if stored is None else json.dumps(stored))
        return int(self.lib.prospecta_lean_retire_block_code(p, s))


@unittest.skipUnless(_lean_toolchain_available(), "Lean 4.35 + C23 toolchain required")
class TestFFIProfilePolicyParity(unittest.TestCase):
    bridge: _LeanStringBridge

    @classmethod
    def setUpClass(cls) -> None:
        _core_ffi.reset_cache_for_tests()
        lib = _core_ffi.load_core_library(auto_build=True, verify_abi=True)
        cls.bridge = _LeanStringBridge(lib)

    def test_validate_bank_profile_parity(self) -> None:
        for profile in ("task_domain", "lived_experience", "staging", "", "unknown", "taskDomain"):
            py_ok = True
            try:
                bank_defaults.validate_bank_profile(profile)
            except ValueError:
                py_ok = False
            lean_ok = self.bridge.validate_bank_profile(profile)
            self.assertEqual(lean_ok, py_ok, f"mismatch for profile={profile!r}")

    def test_default_profile_config_parity(self) -> None:
        for profile in ("task_domain", "lived_experience", "staging", "unknown", ""):
            py_ok = True
            py_cfg: dict[str, Any] | None = None
            try:
                py_cfg = bank_defaults.default_profile_config(profile)
            except ValueError:
                py_ok = False
            resp = self.bridge.default_profile_config(profile)
            self.assertEqual(resp["ok"], py_ok, f"mismatch for profile={profile!r}")
            if py_ok:
                self.assertEqual(resp["config"], py_cfg)
            else:
                self.assertIn("error", resp)

    def test_validate_profile_config_parity(self) -> None:
        cases: list[tuple[Any, str | None]] = [
            ({}, None),
            ({}, "task_domain"),
            ({"recall_allowed": True, "auto_retire": False}, "task_domain"),
            ({"promote_to": "harbour-notes", "retention_days": 30, "window": 7}, "staging"),
            ({"auto_retire": False, "window": 14}, "lived_experience"),
            ({"auto_retire": True}, "lived_experience"),
            ({"unknown_flag": True}, "task_domain"),
            ({"recall_allowed": "yes"}, "task_domain"),
            ({"auto_retire": 1}, "task_domain"),
            ({"promote_to": ""}, "task_domain"),
            ({"promote_to": "   "}, "task_domain"),
            ({"promote_to": 123}, "task_domain"),
            ({"retention_days": 0}, "task_domain"),
            ({"retention_days": -5}, "task_domain"),
            ({"retention_days": True}, "task_domain"),
            ({"window": 0}, "task_domain"),
            ({"window": False}, "task_domain"),
            (["not", "a", "dict"], "task_domain"),
            ("not-a-dict", None),
            ({}, "bad_profile"),
        ]
        for cfg, profile in cases:
            py_ok = True
            py_res: dict[str, Any] | None = None
            try:
                py_res = bank_defaults.validate_profile_config(cfg, profile=profile)
            except ValueError:
                py_ok = False
            resp = self.bridge.validate_profile_config(cfg, profile=profile)
            self.assertEqual(resp["ok"], py_ok, f"validity mismatch for cfg={cfg!r}, profile={profile!r}")
            if py_ok:
                self.assertEqual(resp["config"], py_res)
            else:
                self.assertTrue(resp.get("error"))

    def test_effective_profile_config_and_retire_block_parity(self) -> None:
        cases: list[tuple[str, dict[str, Any] | None, str | None, int]] = [
            ("task_domain", None, None, 0),
            ("task_domain", {"auto_retire": True, "window": 7}, None, 0),
            ("task_domain", {"auto_retire": False, "window": 14}, "auto_retire_disabled", 2),
            ("lived_experience", None, "lived_experience_protected", 1),
            ("lived_experience", {"auto_retire": True, "window": 7, "retention_days": 30}, "lived_experience_protected", 1),
            ("staging", None, None, 0),
            ("staging", {"promote_to": "harbour-notes", "recall_allowed": True}, None, 0),
            ("staging", {"auto_retire": False}, "auto_retire_disabled", 2),
        ]
        for profile, stored, expected_reason, expected_code in cases:
            py_eff = bank_defaults.effective_profile_config(profile, stored)
            resp = self.bridge.effective_profile_config(profile, stored)
            self.assertTrue(resp["ok"], f"expected ok for {profile!r}, {stored!r}: {resp}")
            self.assertEqual(resp["effective"], py_eff)
            self.assertEqual(resp["retire_blocked_reason"], expected_reason)
            self.assertEqual(self.bridge.retire_block_code(profile, stored), expected_code)

        # Invalid profile returns ok=False and retire_block_code=255
        bad_resp = self.bridge.effective_profile_config("nonexistent", None)
        self.assertFalse(bad_resp["ok"])
        self.assertEqual(self.bridge.retire_block_code("nonexistent", None), 255)


if __name__ == "__main__":
    unittest.main()
