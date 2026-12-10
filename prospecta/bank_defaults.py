"""What a bank created fresh stores: the hybrid architecture out of the box.

`Memory.create_bank` writes these two values into the new row (the INSERT in
db/queries.py), so every path that creates a bank gets them: `prospecta init`,
`prospecta create-bank`, the service, `migrate-bank`, `import hindsight`.

- channel_config: Stage 1, the native Postgres `hybrid_chunk` channel
  (docs/postgres-hybrid.md). It is stored, not implied, so that the row says what the bank runs;
  a bank whose `channel_config` is empty runs the same channel with its defaults
  (channels/registry.py).
- recall_config: Stage 2, the cross-encoder rerank. The model, floor, top_n and
  timeout are not stored: they come from the code defaults and the environment
  (stages.RERANKER_MODEL, PROSPECTA_RERANKER_MODEL), so changing a default reaches
  every bank that does not set its own.

Existing banks are never changed. These constants are used only by that INSERT:
there is no migration that writes them, and the column DEFAULTs of `banks` stay `[]` and `{}`.
Nothing here imports the channel or stage modules (tests validate each value
against them).

Bank profile policy validation and defaults are implemented in Lean 4.35
(`ProspectaSpec.FFI.ProfilePolicy`) and invoked via `libprospecta_core` FFI.
"""
from __future__ import annotations

import copy
import ctypes
import json

def _load_core_ffi():
    try:
        from prospecta._core_ffi import load_core_library
        return load_core_library
    except ModuleNotFoundError:
        import importlib.util
        from pathlib import Path

        mod_path = Path(__file__).resolve().with_name("_core_ffi.py")
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.load_core_library


load_core_library = _load_core_ffi()

NEW_BANK_CHANNEL_CONFIG: list[dict] = [
    {"name": "hybrid_chunk", "enabled": True, "weight": 1, "params": {}},
]
NEW_BANK_RECALL_CONFIG: dict = {
    "rerank": {"enabled": True, "stage": "cross_encoder"},
}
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

_INITIALIZED_LIBS: set[int] = set()
_LEAN_STR_DATA_OFFSET = ctypes.sizeof(ctypes.c_size_t) * 4


def _profile_lib() -> ctypes.CDLL:
    lib = load_core_library(auto_build=True, verify_abi=True)
    key = id(lib)
    if key not in _INITIALIZED_LIBS:
        lib.lean_mk_string.argtypes = [ctypes.c_char_p]
        lib.lean_mk_string.restype = ctypes.c_void_p

        lib.lean_dec_ref_cold.argtypes = [ctypes.c_void_p]
        lib.lean_dec_ref_cold.restype = None

        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_ProfilePolicy.argtypes = [ctypes.c_uint8]
        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_ProfilePolicy.restype = ctypes.c_void_p

        res = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_ProfilePolicy(1)
        if res:
            lib.lean_dec_ref_cold(res)

        lib.prospecta_lean_validate_bank_profile.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_validate_bank_profile.restype = ctypes.c_uint32

        lib.prospecta_lean_default_profile_config.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_default_profile_config.restype = ctypes.c_void_p

        lib.prospecta_lean_validate_profile_config.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        lib.prospecta_lean_validate_profile_config.restype = ctypes.c_void_p

        lib.prospecta_lean_effective_profile_config.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        lib.prospecta_lean_effective_profile_config.restype = ctypes.c_void_p

        _INITIALIZED_LIBS.add(key)
    return lib


def _mk_lean_str(lib: ctypes.CDLL, value: str) -> ctypes.c_void_p:
    ptr = lib.lean_mk_string(value.encode("utf-8"))
    if not ptr:
        raise RuntimeError("lean_mk_string returned NULL")
    return ptr


def _read_and_dec_lean_str(lib: ctypes.CDLL, obj: ctypes.c_void_p) -> str:
    if not obj:
        raise RuntimeError("Lean FFI returned NULL string object")
    try:
        raw = ctypes.c_char_p(obj + _LEAN_STR_DATA_OFFSET).value
        if raw is None:
            raise RuntimeError("Lean FFI returned empty string buffer")
        return raw.decode("utf-8")
    finally:
        lib.lean_dec_ref_cold(obj)


def validate_bank_profile(profile: str) -> str:
    if not isinstance(profile, str):
        raise ValueError(
            f"Invalid bank profile {profile!r}: must be one of {', '.join(BANK_PROFILES)}"
        )
    lib = _profile_lib()
    p = _mk_lean_str(lib, profile)
    if not bool(lib.prospecta_lean_validate_bank_profile(p)):
        raise ValueError(
            f"Invalid bank profile {profile!r}: must be one of {', '.join(BANK_PROFILES)}"
        )
    return profile


def default_profile_config(profile: str) -> dict:
    """Return a fresh copy of the policy defaults for `profile`."""
    validate_bank_profile(profile)
    lib = _profile_lib()
    p = _mk_lean_str(lib, profile)
    resp = json.loads(_read_and_dec_lean_str(lib, lib.prospecta_lean_default_profile_config(p)))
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

    c = _mk_lean_str(lib, cfg_json)
    p = _mk_lean_str(lib, json.dumps(profile))
    resp = json.loads(_read_and_dec_lean_str(lib, lib.prospecta_lean_validate_profile_config(c, p)))
    if not resp.get("ok"):
        raise ValueError(resp.get("error") or "invalid profile_config")
    return dict(resp["config"])


def effective_profile_config(profile: str, stored: dict | None = None) -> dict:
    """Merge a bank's `PROFILE_POLICY_DEFAULTS[profile]` with its stored `profile_config`.

    Stored values override defaults, except `lived_experience` always keeps `auto_retire=False`.
    """
    validate_bank_profile(profile)
    lib = _profile_lib()
    p = _mk_lean_str(lib, profile)
    stored_payload = json.dumps(stored) if isinstance(stored, dict) else "null"
    s = _mk_lean_str(lib, stored_payload)
    resp = json.loads(_read_and_dec_lean_str(lib, lib.prospecta_lean_effective_profile_config(p, s)))
    if not resp.get("ok"):
        raise ValueError(resp.get("error") or f"invalid profile_config for {profile!r}")
    return dict(resp["effective"])


def new_bank_configs() -> dict:
    """A fresh copy of the two values, keyed by the `banks` column they fill."""
    return {
        "channel_config": copy.deepcopy(NEW_BANK_CHANNEL_CONFIG),
        "recall_config": copy.deepcopy(NEW_BANK_RECALL_CONFIG),
    }
