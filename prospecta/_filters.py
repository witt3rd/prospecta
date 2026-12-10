"""Document filter fields (documents.created_on / person / source_kind),
derived from parsed frontmatter and/or retain metadata (migration 0005)."""
from __future__ import annotations

import ctypes
import datetime as _dt
import json
import logging
import os
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

logger = logging.getLogger(__name__)


def _load_core_ffi():
    try:
        from prospecta._core_ffi import load_core_library
        return load_core_library
    except ModuleNotFoundError:
        import importlib.util

        mod_path = Path(__file__).resolve().with_name("_core_ffi.py")
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.load_core_library


load_core_library = _load_core_ffi()

_INITIALIZED_LIBS: set[int] = set()
_LEAN_STR_SIZE_OFFSET = ctypes.sizeof(ctypes.c_size_t)
_LEAN_STR_DATA_OFFSET = ctypes.sizeof(ctypes.c_size_t) * 4


def _filters_ignore_lib() -> ctypes.CDLL:
    lib = load_core_library(auto_build=True, verify_abi=True)
    key = id(lib)
    if key not in _INITIALIZED_LIBS:
        lib.lean_mk_string_from_bytes.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        lib.lean_mk_string_from_bytes.restype = ctypes.c_void_p

        lib.lean_dec_ref_cold.argtypes = [ctypes.c_void_p]
        lib.lean_dec_ref_cold.restype = None

        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore.argtypes = [ctypes.c_uint8]
        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore.restype = ctypes.c_void_p

        res = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore(1)
        if not res:
            raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore returned NULL")
        tag = ctypes.c_uint8.from_address(res + 7).value
        lib.lean_dec_ref_cold(res)
        if tag != 0:
            raise RuntimeError(f"initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore failed (tag={tag})")

        lib.prospecta_lean_coerce_date.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_coerce_date.restype = ctypes.c_void_p

        lib.prospecta_lean_filter_fields.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_filter_fields.restype = ctypes.c_void_p

        _INITIALIZED_LIBS.add(key)
    return lib


def _mk_lean_str(lib: ctypes.CDLL, value: str) -> ctypes.c_void_p:
    raw = value.encode("utf-8")
    ptr = lib.lean_mk_string_from_bytes(raw, len(raw))
    if not ptr:
        raise RuntimeError("lean_mk_string_from_bytes returned NULL")
    return ptr


def _read_and_dec_lean_str(lib: ctypes.CDLL, obj: ctypes.c_void_p) -> str:
    if not obj:
        raise RuntimeError("Lean FiltersIgnore FFI returned NULL string object")
    try:
        size = ctypes.c_size_t.from_address(obj + _LEAN_STR_SIZE_OFFSET).value
        raw = ctypes.string_at(obj + _LEAN_STR_DATA_OFFSET, size - 1)
        return raw.decode("utf-8")
    finally:
        lib.lean_dec_ref_cold(obj)


def _encode_json_value(val: Any) -> Any:
    # bool is a subclass of int in Python; keep bool before int if int is special-cased.
    if isinstance(val, _dt.datetime):
        d = val.date()
        return {"__date__": {"year": d.year, "month": d.month, "day": d.day}}
    if isinstance(val, _dt.date):
        return {"__date__": {"year": val.year, "month": val.month, "day": val.day}}
    if isinstance(val, dict):
        return {str(k): _encode_json_value(v) for k, v in val.items()}
    if isinstance(val, (list, tuple)):
        return [_encode_json_value(v) for v in val]
    if isinstance(val, (bool, int, str)) or val is None:
        return val
    # Any non-JSON scalar object (e.g. Path, float, custom object): stringify like Python's _text
    # except coerceDate only accepts date/datetime/str so non-str/non-date objects return None.
    return str(val)


def coerce_date(value: Any) -> _dt.date | None:
    """A date, datetime or 'YYYY-MM-DD[...]' string -> date; else None.

    Implemented in Lean 4.35 (`ProspectaSpec.FFI.FiltersIgnore.leanCoerceDate`)
    and invoked via `libprospecta_core` FFI.
    """
    if isinstance(value, (bool, int, float, dict, list, tuple)) or value is None:
        return None
    if not isinstance(value, (_dt.date, str)):
        return None
    lib = _filters_ignore_lib()
    payload = json.dumps({"value": _encode_json_value(value)})
    out_obj = lib.prospecta_lean_coerce_date(_mk_lean_str(lib, payload))
    resp = json.loads(_read_and_dec_lean_str(lib, out_obj))
    if not resp.get("ok"):
        raise RuntimeError(resp.get("error") or "prospecta_lean_coerce_date failed")
    iso = resp.get("date")
    return _dt.date.fromisoformat(iso) if iso is not None else None


def today() -> _dt.date:
    """The current date in the zone named by PROSPECTA_TIMEZONE (an IANA name such
    as America/Los_Angeles); UTC when it is unset or not a known zone."""
    name = os.environ.get("PROSPECTA_TIMEZONE")
    zone = _dt.timezone.utc
    if name:
        try:
            zone = ZoneInfo(name)
        except (KeyError, ValueError, OSError):
            logger.warning("PROSPECTA_TIMEZONE=%r is not a known time zone; using UTC", name)
    return _dt.datetime.now(zone).date()


def filter_fields(*sources: dict | None) -> dict:
    """First source that carries a key wins. Returns
    {"created_on": date|None, "person": str|None, "source_kind": str|None}.

    Implemented in Lean 4.35 (`ProspectaSpec.FFI.FiltersIgnore.leanFilterFields`)
    and invoked via `libprospecta_core` FFI.
    """
    lib = _filters_ignore_lib()
    encoded_sources = [
        _encode_json_value(src) if src else None
        for src in sources
    ]
    payload = json.dumps({"sources": encoded_sources})
    out_obj = lib.prospecta_lean_filter_fields(_mk_lean_str(lib, payload))
    resp = json.loads(_read_and_dec_lean_str(lib, out_obj))
    if not resp.get("ok"):
        raise RuntimeError(resp.get("error") or "prospecta_lean_filter_fields failed")
    iso = resp.get("created_on")
    return {
        "created_on": _dt.date.fromisoformat(iso) if iso is not None else None,
        "person": resp.get("person"),
        "source_kind": resp.get("source_kind"),
    }
