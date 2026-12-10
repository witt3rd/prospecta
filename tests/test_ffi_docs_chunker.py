"""Parity and C23 ABI tests for Lean 4.35 `ProspectaSpec.FFI.DocsChunker` exports."""
from __future__ import annotations

import ctypes
import importlib.util
import json
import shutil
import subprocess
import sys
import unittest
from pathlib import Path

_REPO_ROOT = Path(__file__).resolve().parent.parent
_BUILD_SCRIPT = _REPO_ROOT / "scripts" / "build_core.sh"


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


def _load_local_module(name: str, rel_path: str):
    if name in sys.modules:
        return sys.modules[name]
    spec = importlib.util.spec_from_file_location(name, _REPO_ROOT / rel_path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


_core_ffi = _load_core_ffi_module()
_chunker = _load_local_module("prospecta_chunker_mod", "prospecta/_chunker.py")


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


class _LeanDocsChunkerABI:
    """Thin ctypes wrapper over `ProspectaSpec.FFI.DocsChunker` C23 symbols."""

    def __init__(self, lib: ctypes.CDLL) -> None:
        self.lib = lib

        # `initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker` transitively
        # initializes `Lean.Data.Json`, which registers Lean options before
        # `lean_io_mark_end_initialization()`.
        if not lib.prospecta_core_is_initialized():
            lib.lean_initialize_runtime_module()
            lib.lean_init_task_manager()
            for sym in (
                "initialize_ProspectaSpec_ProspectaSpec_FFI_Runtime",
                "initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker",
            ):
                init_mod = getattr(lib, sym)
                init_mod.argtypes = [ctypes.c_uint8]
                init_mod.restype = ctypes.c_void_p
                res = init_mod(1)
                if not res or ctypes.c_uint8.from_address(res + 7).value != 0:
                    raise RuntimeError(f"{sym} failed")
            lib.lean_io_mark_end_initialization()
        else:
            init_mod = lib.initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker
            init_mod.argtypes = [ctypes.c_uint8]
            init_mod.restype = ctypes.c_void_p
            res = init_mod(1)
            if not res or ctypes.c_uint8.from_address(res + 7).value != 0:
                raise RuntimeError("initialize_ProspectaSpec_ProspectaSpec_FFI_DocsChunker failed")

        self._mk_string = lib.lean_mk_string_from_bytes
        self._mk_string.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        self._mk_string.restype = ctypes.c_void_p

        self._doc_compute_reverse_delta = lib.prospecta_lean_doc_compute_reverse_delta
        self._doc_compute_reverse_delta.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        self._doc_compute_reverse_delta.restype = ctypes.c_void_p

        self._doc_apply_reverse_delta = lib.prospecta_lean_doc_apply_reverse_delta
        self._doc_apply_reverse_delta.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        self._doc_apply_reverse_delta.restype = ctypes.c_void_p

        self._doc_put = lib.prospecta_lean_doc_put
        self._doc_put.argtypes = [ctypes.c_void_p]
        self._doc_put.restype = ctypes.c_void_p

        self._doc_get = lib.prospecta_lean_doc_get
        self._doc_get.argtypes = [ctypes.c_void_p]
        self._doc_get.restype = ctypes.c_void_p

        self._chunk_paragraphs = lib.prospecta_lean_chunk_paragraphs
        self._chunk_paragraphs.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_int32]
        self._chunk_paragraphs.restype = ctypes.c_void_p

        self._validate_channel_config = lib.prospecta_lean_validate_channel_config
        self._validate_channel_config.argtypes = [ctypes.c_void_p]
        self._validate_channel_config.restype = ctypes.c_void_p

        self._effective_channel_config = lib.prospecta_lean_effective_channel_config
        self._effective_channel_config.argtypes = [ctypes.c_void_p]
        self._effective_channel_config.restype = ctypes.c_void_p

    def _to_lean_str(self, s: str) -> int:
        raw = s.encode("utf-8")
        return int(self._mk_string(raw, len(raw)))

    @staticmethod
    def _from_lean_str(obj_ptr: int) -> str:
        # lean_string_object: m_header (8B) + m_size (8B) + m_capacity (8B) + m_length (8B) + m_data[]
        size = ctypes.c_uint64.from_address(obj_ptr + 8).value
        raw = ctypes.string_at(obj_ptr + 32, size - 1)
        return raw.decode("utf-8")

    def compute_reverse_delta(self, new_text: str, old_text: str) -> dict:
        out = self._doc_compute_reverse_delta(
            self._to_lean_str(new_text),
            self._to_lean_str(old_text),
        )
        return json.loads(self._from_lean_str(out))

    def apply_reverse_delta(self, current_text: str, delta_json: str) -> dict:
        out = self._doc_apply_reverse_delta(
            self._to_lean_str(current_text),
            self._to_lean_str(delta_json),
        )
        return json.loads(self._from_lean_str(out))

    def doc_put(self, req: dict) -> dict:
        out = self._doc_put(self._to_lean_str(json.dumps(req)))
        return json.loads(self._from_lean_str(out))

    def doc_get(self, req: dict) -> dict:
        out = self._doc_get(self._to_lean_str(json.dumps(req)))
        return json.loads(self._from_lean_str(out))

    def chunk_paragraphs(self, text: str, max_chars: int = 1000, overlap: int = 100) -> dict:
        out = self._chunk_paragraphs(self._to_lean_str(text), max_chars, overlap)
        return json.loads(self._from_lean_str(out))

    def validate_channel_config(self, cfg_obj) -> dict:
        out = self._validate_channel_config(self._to_lean_str(json.dumps(cfg_obj)))
        return json.loads(self._from_lean_str(out))

    def effective_channel_config(self, stored_obj) -> dict:
        out = self._effective_channel_config(self._to_lean_str(json.dumps(stored_obj)))
        return json.loads(self._from_lean_str(out))


class _SubprocessDocsChunkerABI:
    """Fallback proxy when another test already finalized `prospecta_core_init()` in-process."""

    def __init__(self, lib_path: Path) -> None:
        self._lib_path = str(lib_path)

    def _call(self, method: str, *args):
        script = (
            "import ctypes, json, sys\n"
            "sys.path.insert(0, '.')\n"
            "from tests.test_ffi_docs_chunker import _LeanDocsChunkerABI, _core_ffi\n"
            "lib = ctypes.CDLL(sys.argv[1])\n"
            "_core_ffi._bind_base_signatures(lib)\n"
            "abi = _LeanDocsChunkerABI(lib)\n"
            "payload = json.loads(sys.stdin.read())\n"
            "res = getattr(abi, payload['method'])(*payload['args'])\n"
            "print(json.dumps(res))\n"
        )
        proc = subprocess.run(
            [sys.executable, "-c", script, self._lib_path],
            input=json.dumps({"method": method, "args": list(args)}),
            cwd=str(_REPO_ROOT),
            capture_output=True,
            text=True,
            check=True,
        )
        return json.loads(proc.stdout)

    def compute_reverse_delta(self, new_text: str, old_text: str) -> dict:
        return self._call("compute_reverse_delta", new_text, old_text)

    def apply_reverse_delta(self, current_text: str, delta_json: str) -> dict:
        return self._call("apply_reverse_delta", current_text, delta_json)

    def doc_put(self, req: dict) -> dict:
        return self._call("doc_put", req)

    def doc_get(self, req: dict) -> dict:
        return self._call("doc_get", req)

    def chunk_paragraphs(self, text: str, max_chars: int = 1000, overlap: int = 100) -> dict:
        return self._call("chunk_paragraphs", text, max_chars, overlap)

    def validate_channel_config(self, cfg_obj) -> dict:
        return self._call("validate_channel_config", cfg_obj)

    def effective_channel_config(self, stored_obj) -> dict:
        return self._call("effective_channel_config", stored_obj)


@unittest.skipUnless(_lean_toolchain_available(), "Lean 4.35 + C23 toolchain required")
class TestFFIDocsChunker(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        proc = subprocess.run(
            ["bash", str(_BUILD_SCRIPT)],
            cwd=str(_REPO_ROOT),
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            raise AssertionError(f"build_core.sh failed:\n{proc.stderr or proc.stdout}")
        combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
        if "warning:" in combined.lower():
            raise AssertionError(f"build_core.sh emitted warnings:\n{combined}")

        _core_ffi.reset_cache_for_tests()
        lib_path = _core_ffi.find_core_library(auto_build=False)
        lib = ctypes.CDLL(str(lib_path))
        _core_ffi._bind_base_signatures(lib)
        if not lib.prospecta_core_is_initialized():
            cls.abi = _LeanDocsChunkerABI(lib)
        else:
            cls.abi = _SubprocessDocsChunkerABI(lib_path)

    def test_reverse_delta_roundtrip_and_noop(self) -> None:
        pairs = [
            ("", ""),
            ("same\ntext\n", "same\ntext\n"),
            ("", "hello\nworld\n"),
            ("hello\nworld\n", ""),
            ("alpha\nbeta\ngamma", "alpha\ndelta\nepsilon\ngamma\nzeta"),
            ("a\nb\nc\n", "a\nx\nc\n"),
            ("no-trailing-nl", "no-trailing-nl\nwith-nl"),
            ("unicode: café ☕\nline 2", "unicode: café 🍵\nline 2\nline 3"),
        ]
        for new_text, old_text in pairs:
            delta = self.abi.compute_reverse_delta(new_text, old_text)
            self.assertEqual(delta["v"], 1)
            if new_text == old_text:
                self.assertTrue(delta.get("noop"))
                self.assertEqual(delta["ops"], [])
            else:
                self.assertFalse(delta.get("noop", False))

            applied = self.abi.apply_reverse_delta(new_text, json.dumps(delta))
            self.assertTrue(applied["ok"], msg=applied)
            self.assertEqual(applied["text"], old_text)

        # Empty delta string is a pass-through
        passthru = self.abi.apply_reverse_delta("hello", "")
        self.assertEqual(passthru, {"ok": True, "text": "hello"})

        # Invalid delta returns ok=False
        bad = self.abi.apply_reverse_delta("hello", '{"v":99,"ops":[]}')
        self.assertFalse(bad["ok"])
        self.assertIn("Unsupported reverse_delta format", bad["error"])

    def test_doc_put_and_doc_get_cas_state_machine(self) -> None:
        # Absent doc with expected_rev=1 -> revision_conflict
        conflict0 = self.abi.doc_put({
            "content": "v1",
            "payload": {"content_hash": "h1"},
            "expected_rev": 1,
        })
        self.assertFalse(conflict0["ok"])
        self.assertEqual(conflict0["error"], {"kind": "revision_conflict", "expected_rev": 1, "actual_rev": 0})

        # Create rev 1
        r1 = self.abi.doc_put({
            "content": "alpha\nbeta\n",
            "payload": {"content_hash": "h1", "metadata_key": "m1", "tags_key": ["t1"]},
            "expected_rev": 0,
        })
        self.assertTrue(r1["ok"])
        self.assertEqual(r1["rev"], 1)
        self.assertEqual(r1["put_status"], "created")
        s1 = r1["state"]
        self.assertEqual(s1["head_rev"], 1)

        # Idempotent unchanged put
        r1_same = self.abi.doc_put({
            "state": s1,
            "content": "alpha\nbeta\n",
            "payload": {"content_hash": "h1", "metadata_key": "m1", "tags_key": ["t1"]},
            "expected_rev": 1,
        })
        self.assertTrue(r1_same["ok"])
        self.assertEqual(r1_same["rev"], 1)
        self.assertEqual(r1_same["put_status"], "unchanged")

        # Update to rev 2
        r2 = self.abi.doc_put({
            "state": s1,
            "content": "alpha\ngamma\ndelta\n",
            "payload": {"content_hash": "h2", "metadata_key": "m1", "tags_key": ["t1"]},
            "expected_rev": 1,
        })
        self.assertTrue(r2["ok"])
        self.assertEqual(r2["rev"], 2)
        self.assertEqual(r2["put_status"], "updated")
        s2 = r2["state"]

        # Stale expected_rev=1 against head_rev=2 -> revision_conflict
        stale = self.abi.doc_put({
            "state": s2,
            "content": "v3",
            "payload": {"content_hash": "h3"},
            "expected_rev": 1,
        })
        self.assertFalse(stale["ok"])
        self.assertEqual(stale["error"], {"kind": "revision_conflict", "expected_rev": 1, "actual_rev": 2})

        # docGet rev 1 (reconstructed via reverse delta) and rev 2 (HEAD)
        g1 = self.abi.doc_get({"state": s2, "rev": 1})
        self.assertEqual(g1, {"ok": True, "rev": 1, "content": "alpha\nbeta\n"})
        g_head = self.abi.doc_get({"state": s2})
        self.assertEqual(g_head, {"ok": True, "rev": 2, "content": "alpha\ngamma\ndelta\n"})

    def test_chunk_paragraphs_parity_with_python(self) -> None:
        cases = [
            ("", 1000, 100),
            ("   \n\n\t  ", 1000, 100),
            ("Short single paragraph.", 1000, 100),
            ("First para.\n\nSecond para.\n   \n\nThird para.", 25, 10),
            (
                "one two three four five six seven eight nine ten eleven twelve thirteen fourteen",
                24,
                8,
            ),
            ("supercalifragilisticexpialidociousword", 10, 3),
        ]
        for text, max_chars, overlap in cases:
            res = self.abi.chunk_paragraphs(text, max_chars=max_chars, overlap=overlap)
            self.assertTrue(res["ok"], msg=res)
            py_chunks = _chunker.chunk_paragraphs(text, max_chars=max_chars, overlap=overlap)
            expected = [
                {
                    "ordinal": c.ordinal,
                    "char_start": c.char_start,
                    "char_end": c.char_end,
                    "content": c.content,
                }
                for c in py_chunks
            ]
            self.assertEqual(res["chunks"], expected, msg=(text, max_chars, overlap))

        # max_chars = 0 -> error
        err = self.abi.chunk_paragraphs("hello", max_chars=0, overlap=0)
        self.assertEqual(err, {"ok": False, "error": "max_chars must be positive"})

    def test_channel_registry_validation_and_effective_config(self) -> None:
        self.assertEqual(self.abi.validate_channel_config([]), {"valid": True})
        self.assertEqual(
            self.abi.validate_channel_config([{"name": "hybrid_chunk", "weight": 1.5}]),
            {"valid": True},
        )

        not_list = self.abi.validate_channel_config({"name": "hybrid_chunk"})
        self.assertFalse(not_list["valid"])
        self.assertEqual(not_list["error"], "channel_config must be a list")

        unknown = self.abi.validate_channel_config([{"name": "dense_chunk"}])
        self.assertFalse(unknown["valid"])
        self.assertIn("unknown channel 'dense_chunk'", unknown["error"])

        dup = self.abi.validate_channel_config([
            {"name": "hybrid_chunk", "weight": 1},
            {"name": "hybrid_chunk", "weight": 2},
        ])
        self.assertFalse(dup["valid"])
        self.assertEqual(dup["error"], "channel 'hybrid_chunk' configured twice")

        bad_w = self.abi.validate_channel_config([{"name": "hybrid_chunk", "weight": -1}])
        self.assertFalse(bad_w["valid"])
        self.assertIn("weight must be a number >= 0", bad_w["error"])

        # Effective config: empty -> prepends default hybrid_chunk
        eff_empty = self.abi.effective_channel_config([])
        self.assertTrue(eff_empty["ok"])
        self.assertEqual(eff_empty["ignored"], [])
        self.assertEqual([c["name"] for c in eff_empty["effective"]], ["hybrid_chunk"])
        self.assertEqual([c["name"] for c in eff_empty["built"]], ["hybrid_chunk"])

        # Effective config: legacy removed channels -> prepends default, preserves legacy, lists ignored
        eff_legacy = self.abi.effective_channel_config([
            {"name": "dense_chunk", "weight": 1},
            {"name": "meta", "weight": 2},
        ])
        self.assertTrue(eff_legacy["ok"])
        self.assertEqual(eff_legacy["ignored"], ["dense_chunk", "meta"])
        self.assertEqual(
            [c["name"] for c in eff_legacy["effective"]],
            ["hybrid_chunk", "dense_chunk", "meta"],
        )
        self.assertEqual([c["name"] for c in eff_legacy["built"]], ["hybrid_chunk"])

        # Disabled hybrid_chunk stays disabled
        eff_off = self.abi.effective_channel_config([
            {"name": "hybrid_chunk", "enabled": False, "weight": 1},
        ])
        self.assertTrue(eff_off["ok"])
        self.assertEqual(eff_off["built"], [])
