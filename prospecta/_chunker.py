from __future__ import annotations

import ctypes
import json
from dataclasses import dataclass
from pathlib import Path


def _load_core_ffi():
    try:
        from prospecta import _core_ffi
        return _core_ffi
    except ModuleNotFoundError:
        import importlib.util

        mod_path = Path(__file__).resolve().with_name("_core_ffi.py")
        spec = importlib.util.spec_from_file_location("_prospecta_core_ffi_standalone", mod_path)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod


_core_ffi = _load_core_ffi()

def _docs_chunker_lib() -> ctypes.CDLL:
    lib = _core_ffi.load_core_library(auto_build=True, verify_abi=True)
    _core_ffi.init_lean_module(lib, "initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker")
    if not getattr(lib, "_prospecta_docs_chunker_bound", False):
        lib.prospecta_lean_chunk_paragraphs.argtypes = [
            ctypes.c_void_p,
            ctypes.c_uint32,
            ctypes.c_int32,
        ]
        lib.prospecta_lean_chunk_paragraphs.restype = ctypes.c_void_p
        lib._prospecta_docs_chunker_bound = True
    return lib


@dataclass(frozen=True)
class ParagraphChunk:
    """A child chunk: content == original_text[char_start:char_end]."""

    ordinal: int
    char_start: int
    char_end: int
    content: str


def chunk_paragraphs(
    text: str, max_chars: int = 1000, overlap: int = 100
) -> list[ParagraphChunk]:
    """Child chunks of at most max_chars at paragraph boundaries.

    Implemented in Lean 4.35 (`ProspectaSpec.FFI.DocsChunker.leanChunkParagraphs`)
    and invoked via `libprospecta_core` FFI. Offsets index the original text
    exactly.
    """
    if max_chars <= 0:
        raise ValueError("max_chars must be positive")
    if max_chars > 0xFFFFFFFF:
        raise ValueError("max_chars exceeds uint32 range")
    clamped_overlap = max(0, min(int(overlap), max_chars // 2, 0x7FFFFFFF))

    lib = _docs_chunker_lib()
    lean_text = _core_ffi.mk_lean_string(lib, text)
    out_obj = lib.prospecta_lean_chunk_paragraphs(lean_text, int(max_chars), clamped_overlap)
    raw_resp = _core_ffi.read_lean_string(lib, out_obj, context="prospecta_lean_chunk_paragraphs")

    resp = json.loads(raw_resp)
    if not resp.get("ok"):
        raise ValueError(resp.get("error") or "max_chars must be positive")
    return [
        ParagraphChunk(
            ordinal=c["ordinal"],
            char_start=c["char_start"],
            char_end=c["char_end"],
            content=c["content"],
        )
        for c in resp["chunks"]
    ]
