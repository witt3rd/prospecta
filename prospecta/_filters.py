"""Document filter fields (documents.created_on / person / source_kind),
derived from parsed frontmatter and/or retain metadata (migration 0005)."""
from __future__ import annotations

import datetime as _dt
import logging
import os
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

logger = logging.getLogger(__name__)


def _load_core_ffi():
    try:
        from prospecta._core_ffi import call_lean_json, init_lean_module, load_core_library
        return load_core_library, init_lean_module, call_lean_json
    except ModuleNotFoundError:
        import importlib.util

        mod_path = Path(__file__).resolve().with_name("_core_ffi.py")
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.load_core_library, mod.init_lean_module, mod.call_lean_json


load_core_library, _init_lean_module, _call_lean_json = _load_core_ffi()


def _filters_ignore_lib():
    lib = load_core_library(auto_build=True, verify_abi=True)
    _init_lean_module(lib, "initialize_ProspectaSpec_ProspectaSpec_FFI_FiltersIgnore")
    return lib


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
    resp = _call_lean_json(lib, "prospecta_lean_coerce_date", {"value": _encode_json_value(value)})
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
    resp = _call_lean_json(lib, "prospecta_lean_filter_fields", {"sources": encoded_sources})
    if not resp.get("ok"):
        raise RuntimeError(resp.get("error") or "prospecta_lean_filter_fields failed")
    iso = resp.get("created_on")
    return {
        "created_on": _dt.date.fromisoformat(iso) if iso is not None else None,
        "person": resp.get("person"),
        "source_kind": resp.get("source_kind"),
    }
