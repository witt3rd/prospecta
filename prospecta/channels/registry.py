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

import json
from dataclasses import dataclass, field

from prospecta.channels.hybrid import HybridChunks


def _load_core_ffi():
    try:
        from prospecta import _core_ffi
        return _core_ffi
    except ModuleNotFoundError:
        import importlib.util
        from pathlib import Path

        mod_path = Path(__file__).resolve().parent.parent / "_core_ffi.py"
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod


_core_ffi = _load_core_ffi()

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


def _registry_lib():
    lib = _core_ffi.load_core_library(auto_build=True, verify_abi=True)
    _core_ffi.init_lean_module(lib, "initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker")
    return lib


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
    resp = _core_ffi.call_lean_json(lib, "prospecta_lean_effective_channel_config", stored)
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
    resp = json.loads(
        _core_ffi.call_lean_str(lib, "prospecta_lean_validate_channel_config", payload)
    )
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
