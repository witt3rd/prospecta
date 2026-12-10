"""Channel registry: banks.channel_config -> the ordered, weighted channels of a recall.

`hybrid_chunk` (the native Postgres Stage 1, docs/postgres-hybrid.md) is the one channel. A bank's
stored config names it with its weight and its params (the slot counts and the HNSW ef_search), and:

- an empty config, or one that names no channel this library has, means `hybrid_chunk` with its
  defaults (`effective_channel_config`): a bank that never set one runs the same Stage 1 as a bank
  created fresh;
- an entry naming a channel this library no longer has (dense_chunk, meta, bm25, keyword, question,
  graph) is ignored, silently, and listed in the recall trace's `skipped`.

A NEW config (set_channel_config) is stricter: only `hybrid_chunk` may be named. No stored config is
ever rewritten.

Channel validation and config resolution are implemented in Lean 4.35
(`ProspectaSpec.FFI.DocsChunker`) and invoked via `libprospecta_core` FFI (`prospecta._core_ffi`)."""
from __future__ import annotations

import ctypes
import json
from dataclasses import dataclass, field

from prospecta.channels.hybrid import HybridChunks


def _load_core_ffi():
    try:
        from prospecta._core_ffi import load_core_library
        return load_core_library
    except ModuleNotFoundError:
        import importlib.util
        from pathlib import Path

        mod_path = Path(__file__).resolve().parent.parent / "_core_ffi.py"
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.load_core_library


load_core_library = _load_core_ffi()

_INITIALIZED_LIBS: set[int] = set()
_LEAN_STR_DATA_OFFSET = ctypes.sizeof(ctypes.c_size_t) * 4

REGISTRY: dict[str, type] = {
    HybridChunks.name: HybridChunks,
}

DEFAULT_CHANNEL_ENTRY: dict = {"name": HybridChunks.name, "enabled": True, "weight": 1, "params": {}}


@dataclass(frozen=True)
class ConfiguredChannel:
    channel: object
    weight: float
    params: dict = field(default_factory=dict)

    @property
    def name(self) -> str:
        return self.channel.name  # type: ignore[attr-defined]


def _registry_lib() -> ctypes.CDLL:
    lib = load_core_library(auto_build=True, verify_abi=True)
    key = id(lib)
    if key not in _INITIALIZED_LIBS:
        lib.lean_mk_string.argtypes = [ctypes.c_char_p]
        lib.lean_mk_string.restype = ctypes.c_void_p

        lib.lean_dec_ref_cold.argtypes = [ctypes.c_void_p]
        lib.lean_dec_ref_cold.restype = None

        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker.argtypes = [ctypes.c_uint8]
        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker.restype = ctypes.c_void_p

        res = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker(1)
        if res:
            tag = ctypes.c_uint8.from_address(res + 7).value
            lib.lean_dec_ref_cold(res)
            if tag != 0:
                raise RuntimeError(
                    f"initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker failed with tag={tag}"
                )

        lib.prospecta_lean_validate_channel_config.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_validate_channel_config.restype = ctypes.c_void_p

        lib.prospecta_lean_effective_channel_config.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_effective_channel_config.restype = ctypes.c_void_p

        _INITIALIZED_LIBS.add(key)
    return lib


def _mk_lean_str(lib: ctypes.CDLL, value: str) -> ctypes.c_void_p:
    ptr = lib.lean_mk_string(value.encode("utf-8"))
    if not ptr:
        raise RuntimeError("lean_mk_string returned NULL")
    return ptr


def _read_and_dec_lean_str(lib: ctypes.CDLL, obj: ctypes.c_void_p) -> str:
    if not obj:
        raise RuntimeError("Lean DocsChunker FFI returned NULL string object")
    try:
        raw = ctypes.c_char_p(obj + _LEAN_STR_DATA_OFFSET).value
        if raw is None:
            raise RuntimeError("Lean DocsChunker FFI returned empty string buffer")
        return raw.decode("utf-8")
    finally:
        lib.lean_dec_ref_cold(obj)


def _decode_weight(w: object) -> int | float:
    if isinstance(w, dict) and "num" in w and "den" in w:
        num = int(w["num"])
        den = int(w["den"])
        if den == 1 or num % den == 0:
            return num // den
        return num / den
    if isinstance(w, (int, float)) and not isinstance(w, bool):
        return w
    return 1


def _decode_entry(entry: dict) -> dict:
    out: dict = {"name": entry.get("name")}
    out["enabled"] = bool(entry.get("enabled", True))
    out["weight"] = _decode_weight(entry.get("weight")) if entry.get("weight") is not None else 1
    out["params"] = dict(entry.get("params") or {})
    return out


def _lean_effective_channel_config_raw(stored: list[dict] | None) -> dict:
    lib = _registry_lib()
    payload = "null" if stored is None else json.dumps(stored)
    req_obj = _mk_lean_str(lib, payload)
    resp = json.loads(_read_and_dec_lean_str(lib, lib.prospecta_lean_effective_channel_config(req_obj)))
    if not resp.get("ok"):
        raise ValueError(resp.get("error") or "effective_channel_config FFI error")
    return resp


def validate_channel_config(config: list[dict]) -> None:
    """For a NEW config (set_channel_config): a list of entries that name `hybrid_chunk` (once), each
    with a weight >= 0. `[]` is valid: it means the defaults."""
    lib = _registry_lib()
    try:
        payload = json.dumps(config)
    except TypeError as exc:
        raise ValueError(f"channel_config must be JSON-serializable: {exc}") from exc
    req_obj = _mk_lean_str(lib, payload)
    resp = json.loads(_read_and_dec_lean_str(lib, lib.prospecta_lean_validate_channel_config(req_obj)))
    if not resp.get("valid"):
        raise ValueError(resp.get("error") or "invalid channel_config")


def effective_channel_config(stored: list[dict] | None) -> list[dict]:
    """The config a recall runs for a bank's STORED one: the stored entries as they are, with the
    default `hybrid_chunk` entry added when none of them names a channel this library has (an empty
    config, or one of channels that were removed)."""
    if stored:
        if not isinstance(stored, list):
            raise ValueError("channel_config must be a list")
        filtered = [e for e in stored if isinstance(e, dict)]
        if any(e.get("name") in REGISTRY for e in filtered):
            return filtered
        resp = _lean_effective_channel_config_raw(filtered)
        return [_decode_entry(resp["effective"][0]), *filtered]
    resp = _lean_effective_channel_config_raw(stored)
    return [_decode_entry(e) for e in resp["effective"]]


def ignored_channels(config: list[dict]) -> list[str]:
    """The names in a STORED config that no channel of this library answers to."""
    resp = _lean_effective_channel_config_raw(config)
    return list(resp["ignored"])


def build_channels(config: list[dict]) -> list[ConfiguredChannel]:
    """The enabled channels of a STORED config, in config order. An entry naming a channel that was
    removed is skipped, never an error: a recall must not fail for what a bank once stored."""
    if not any(isinstance(e, dict) and e.get("name") in REGISTRY for e in config):
        return []
    resp = _lean_effective_channel_config_raw(config)
    out = []
    for e in resp["built"]:
        name = e.get("name")
        if name not in REGISTRY:
            continue
        params = dict(e.get("params") or {})
        out.append(ConfiguredChannel(
            channel=REGISTRY[name](**params),
            weight=float(_decode_weight(e.get("weight"))),
            params=params,
        ))
    return out
