from __future__ import annotations

import ctypes
from pathlib import Path

def _load_core_ffi():
    try:
        from prospecta._core_ffi import init_lean_module, load_core_library, mk_lean_string, call_lean_str
        return load_core_library, init_lean_module, mk_lean_string, call_lean_str
    except ModuleNotFoundError:
        import importlib.util

        mod_path = Path(__file__).resolve().parent.parent / "_core_ffi.py"
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.load_core_library, mod.init_lean_module, mod.mk_lean_string, mod.call_lean_str


_load_core_library, _init_lean_module, _mk_lean_string, _call_lean_str = _load_core_ffi()
def _source_contract_bank_id_lib() -> ctypes.CDLL:
    lib = _load_core_library(auto_build=True, verify_abi=True)
    if not getattr(lib, "_prospecta_bank_id_bound", False):
        _init_lean_module(lib, "initialize_ProspectaSpec_ProspectaSpec_FFI_SourceContract")
        lib.prospecta_lean_source_is_valid_bank_id.argtypes = [ctypes.c_void_p]
        lib.prospecta_lean_source_is_valid_bank_id.restype = ctypes.c_uint8
        lib._prospecta_bank_id_bound = True
    return lib


# Validate bank_id is safe for use in identifier position.
# Allowed: ASCII letters, digits, underscores, hyphens. Length 1-63.
# Specification and implementation live in ProspectaSpec.FFI.SourceContract.
def validate_bank_id(bank_id: str) -> None:
    if not isinstance(bank_id, str):
        raise ValueError(
            f"Invalid bank_id {bank_id!r}: must be 1-63 ASCII letters, digits, '_', or '-'"
        )
    lib = _source_contract_bank_id_lib()
    lean_str = _mk_lean_string(lib, bank_id)
    if not lib.prospecta_lean_source_is_valid_bank_id(lean_str):
        raise ValueError(
            f"Invalid bank_id {bank_id!r}: must be 1-63 ASCII letters, digits, '_', or '-'"
        )


# The per-bank partial HNSW index over the chunk items (docs/schema.md): the predicate repeats
# bank_id and kind literally so that Stage 1's semantic retriever, which spells both, can use it.
# (A bank created before the question items and the bank-wide index were removed may hold two more
# indexes that nothing reads; they are left alone.)
KIND_INDEX_KINDS = ("chunk",)

def _bank_index_name(stem: str, bank_id: str, kind: str) -> str:
    import hashlib

    validate_bank_id(bank_id)
    if kind not in KIND_INDEX_KINDS:
        raise ValueError(f"unknown kind {kind!r}")
    lib = _source_contract_bank_id_lib()
    lib.prospecta_bank_index.argtypes = [ctypes.c_char_p] * 3 + [ctypes.c_uint64]
    lib.prospecta_bank_index.restype = ctypes.c_void_p
    # Match pg_catalog.md5 for the legacy non-security identifier suffix.
    suffix = hashlib.md5(bank_id.encode(), usedforsecurity=False).hexdigest()[:8]
    ptr = lib.prospecta_bank_index(bank_id.encode(), stem.encode(), suffix.encode(), 0)
    if not ptr:
        raise RuntimeError('bank index naming unavailable')
    try:
        name = ctypes.string_at(ptr).decode('ascii')
        if not name:
            raise ValueError(f'unsupported index stem {stem!r}')
        return name
    finally:
        lib.prospecta_core_free(ptr)


def hnsw_kind_index_name(bank_id: str, kind: str) -> str:
    """memory_items_embedding_<bank>_<kind>_idx, kept within Postgres' 63 bytes.

    When the natural name is too long the bank part is cut and an md5 of the
    full bank_id is appended to reduce collisions.
    """
    return _bank_index_name('embedding', bank_id, kind)


LEXICAL_INDEX_COLUMNS = (("body_tsv", "body_tsv"), ("exact_tsv", "exact_tsv"))   # (name stem, column)

def lexical_kind_index_name(stem: str, bank_id: str, kind: str) -> str:
    """memory_items_<stem>_<bank>_<kind>_gin, kept within 63 bytes (the md5 rule of hnsw_kind_index_name)."""
    return _bank_index_name(stem, bank_id, kind)
