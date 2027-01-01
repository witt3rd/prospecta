from __future__ import annotations

import ctypes
import json

def _load_core_ffi():
    try:
        from prospecta import _core_ffi
        return _core_ffi
    except ModuleNotFoundError:
        import importlib.util
        from pathlib import Path

        mod_path = Path(__file__).resolve().with_name("_core_ffi.py")
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod


_core_ffi = _load_core_ffi()

BANK_PROFILES: tuple[str, ...] = ("task_domain", "lived_experience", "staging")
DEFAULT_BANK_PROFILE: str = "task_domain"
NEW_BANK_PROFILE_CONFIG: dict = {}

PROFILE_CONFIG_KEYS: tuple[str, ...] = (
    "recall_allowed",
    "auto_retire",
    "promote_to",
    "retention_days",
    "window",
)

def _profile_lib() -> ctypes.CDLL:
    lib = _core_ffi.load_core_library(auto_build=True, verify_abi=True)
    _core_ffi.init_lean_module(lib, "initialize_ProspectaSpec_ProspectaSpec_FFI_ProfilePolicy")
    if not getattr(lib, "_prospecta_profile_bound", False):
        lib.prospecta_lean_validate_bank_profile.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_validate_bank_profile.restype = ctypes.c_uint32

        lib._prospecta_profile_bound = True
    return lib


def validate_bank_profile(profile: str) -> str:
    if not isinstance(profile, str):
        raise ValueError(
            f"Invalid bank profile {profile!r}: must be one of {', '.join(BANK_PROFILES)}"
        )
    lib = _profile_lib()
    p = _core_ffi.mk_lean_string(lib, profile)
    if not bool(lib.prospecta_lean_validate_bank_profile(p)):
        raise ValueError(
            f"Invalid bank profile {profile!r}: must be one of {', '.join(BANK_PROFILES)}"
        )
    return profile


def default_profile_config(profile: str) -> dict:
    """Return a fresh copy of the policy defaults for `profile`."""
    validate_bank_profile(profile)
    lib = _profile_lib()
    resp = json.loads(
        _core_ffi.call_lean_str(lib, "prospecta_lean_default_profile_config", profile)
    )
    if not resp.get("ok"):
        raise ValueError(resp.get("error") or f"Invalid bank profile {profile!r}")
    return dict(resp["config"])


PROFILE_POLICY_DEFAULTS: dict[str, dict] = {
    profile: default_profile_config(profile) for profile in BANK_PROFILES
}


def validate_profile_config(config: dict, *, profile: str | None = None) -> dict:
    """Validate a `profile_config` dict and return a normalized shallow copy.

    Allowed keys (`PROFILE_CONFIG_KEYS`):
      - `recall_allowed`: bool
      - `auto_retire`: bool (cannot be True for `lived_experience`)
      - `promote_to`: non-empty str (bank_id; optional)
      - `retention_days`: positive int (not bool)
      - `window`: positive int (not bool)
    """
    if not isinstance(config, dict):
        raise ValueError("profile_config must be a dict")
    if profile is not None:
        validate_bank_profile(profile)

    lib = _profile_lib()
    try:
        cfg_json = json.dumps(config)
    except TypeError as exc:
        raise ValueError(f"profile_config must be JSON-serializable: {exc}") from exc

    resp = json.loads(
        _core_ffi.call_lean_str(
            lib, "prospecta_lean_validate_profile_config", cfg_json, json.dumps(profile)
        )
    )
    if not resp.get("ok"):
        raise ValueError(resp.get("error") or "invalid profile_config")
    return dict(resp["config"])


def effective_profile_config(profile: str, stored: dict | None = None) -> dict:
    """Merge a bank's `PROFILE_POLICY_DEFAULTS[profile]` with its stored `profile_config`.

    Stored values override defaults, except `lived_experience` always keeps `auto_retire=False`.
    """
    validate_bank_profile(profile)
    lib = _profile_lib()
    stored_payload = json.dumps(stored) if isinstance(stored, dict) else "null"
    resp = json.loads(
        _core_ffi.call_lean_str(
            lib, "prospecta_lean_effective_profile_config", profile, stored_payload
        )
    )
    if not resp.get("ok"):
        raise ValueError(resp.get("error") or f"invalid profile_config for {profile!r}")
    return dict(resp["effective"])
