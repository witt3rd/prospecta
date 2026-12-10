"""
Text Chunking for Semantic Index

Sliding window chunker for RAG-style indexing.

Pure Python - no LLM tokens consumed. Runs as batch operation.

Ported from animus (animus/memory/chunker.py). No behavior changes.
"""

from __future__ import annotations

import ctypes
import json
from dataclasses import dataclass
from pathlib import Path
from typing import Iterator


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


def _docs_chunker_lib() -> ctypes.CDLL:
    lib = load_core_library(auto_build=True, verify_abi=True)
    key = id(lib)
    if key not in _INITIALIZED_LIBS:
        lib.lean_mk_string_from_bytes.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        lib.lean_mk_string_from_bytes.restype = ctypes.c_void_p

        lib.lean_dec_ref_cold.argtypes = [ctypes.c_void_p]
        lib.lean_dec_ref_cold.restype = None

        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker.argtypes = [ctypes.c_uint8]
        lib.initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker.restype = ctypes.c_void_p

        res = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker(1)
        if not res:
            raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker returned NULL")
        tag = ctypes.c_uint8.from_address(res + 7).value
        lib.lean_dec_ref_cold(res)
        if tag != 0:
            raise RuntimeError(f"initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker failed (tag={tag})")

        lib.prospecta_lean_chunk_paragraphs.argtypes = [
            ctypes.c_void_p,
            ctypes.c_uint32,
            ctypes.c_int32,
        ]
        lib.prospecta_lean_chunk_paragraphs.restype = ctypes.c_void_p

        _INITIALIZED_LIBS.add(key)
    return lib


@dataclass
class Chunk:
    """A chunk of text with source metadata."""

    content: str
    source_path: Path
    chunk_index: int
    start_char: int
    end_char: int

    @property
    def id(self) -> str:
        """Unique ID for this chunk."""
        # Use path + chunk index for stable IDs
        path_str = str(self.source_path).replace("\\", "/").replace("/", "_")
        return f"{path_str}__chunk_{self.chunk_index}"

    def to_metadata(self) -> dict:
        """Build metadata dict for vector store."""
        return {
            "source_path": str(self.source_path),
            "chunk_index": self.chunk_index,
            "start_char": self.start_char,
            "end_char": self.end_char,
        }


def chunk_text(
    content: str,
    source_path: Path,
    chunk_size: int = 1000,
    overlap: int = 200,
) -> Iterator[Chunk]:
    """Split text into overlapping chunks.

    Parameters
    ----------
    content : str
        Text content to chunk.
    source_path : Path
        Source file path (for metadata).
    chunk_size : int
        Target size of each chunk in characters. Default 1000.
    overlap : int
        Overlap between consecutive chunks in characters. Default 200.

    Yields
    ------
    Chunk
        Chunk objects with content and metadata.
    """
    if not content or not content.strip():
        return

    # For small content, return as single chunk
    if len(content) <= chunk_size:
        yield Chunk(
            content=content,
            source_path=source_path,
            chunk_index=0,
            start_char=0,
            end_char=len(content),
        )
        return

    # Sliding window with overlap
    step = chunk_size - overlap
    if step <= 0:
        step = chunk_size // 2  # Fallback if overlap >= chunk_size

    chunk_index = 0
    start = 0

    while start < len(content):
        end = min(start + chunk_size, len(content))

        # Try to break at word boundary
        if end < len(content):
            # Look backwards for whitespace
            search_start = max(start + chunk_size - 100, start)
            last_space = content.rfind(" ", search_start, end)
            if last_space > search_start:
                end = last_space + 1

        chunk_content = content[start:end].strip()

        if chunk_content:
            yield Chunk(
                content=chunk_content,
                source_path=source_path,
                chunk_index=chunk_index,
                start_char=start,
                end_char=end,
            )
            chunk_index += 1

        start += step

        # Avoid tiny final chunks
        if len(content) - start < overlap:
            break


def chunk_file(
    path: Path,
    chunk_size: int = 1000,
    overlap: int = 200,
    encoding: str = "utf-8",
) -> Iterator[Chunk]:
    """Read and chunk a file.

    Parameters
    ----------
    path : Path
        File to read and chunk.
    chunk_size : int
        Target chunk size in characters.
    overlap : int
        Overlap between chunks in characters.
    encoding : str
        File encoding. Default utf-8.

    Yields
    ------
    Chunk
        Chunk objects with content and metadata.
    """
    try:
        content = path.read_text(encoding=encoding)
    except (UnicodeDecodeError, OSError):
        # Skip files that can't be read
        return

    yield from chunk_text(content, path, chunk_size, overlap)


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
    raw_text = text.encode("utf-8")
    lean_text = lib.lean_mk_string_from_bytes(raw_text, len(raw_text))
    if not lean_text:
        raise RuntimeError("lean_mk_string_from_bytes returned NULL")

    out_obj = lib.prospecta_lean_chunk_paragraphs(lean_text, int(max_chars), clamped_overlap)
    if not out_obj:
        raise RuntimeError("prospecta_lean_chunk_paragraphs returned NULL")
    try:
        size = ctypes.c_size_t.from_address(out_obj + _LEAN_STR_SIZE_OFFSET).value
        raw_resp = ctypes.string_at(out_obj + _LEAN_STR_DATA_OFFSET, size - 1).decode("utf-8")
    finally:
        lib.lean_dec_ref_cold(out_obj)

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
