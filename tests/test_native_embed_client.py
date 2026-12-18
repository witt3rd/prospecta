"""Tests for the C23 libcurl OpenAI-compatible POST /v1/embeddings client."""
from __future__ import annotations

import ctypes
import http.server
import json
import shutil
import subprocess
import tempfile
import threading
import time
import unittest
from pathlib import Path

_REPO_ROOT = Path(__file__).resolve().parent.parent
_EMBED_C = _REPO_ROOT / "native" / "embed_client.c"
_EMBED_H = _REPO_ROOT / "native" / "embed_client.h"

STATUS_OK = 0
STATUS_ERR_INVALID_ARG = 1
STATUS_ERR_OOM = 2
STATUS_ERR_CURL_INIT = 3
STATUS_ERR_TRANSPORT = 4
STATUS_ERR_TIMEOUT = 5
STATUS_ERR_HTTP = 6
STATUS_ERR_PARSE = 7
STATUS_ERR_SHAPE = 8


class _EmbedConfig(ctypes.Structure):
    _fields_ = [
        ("base_url", ctypes.c_char_p),
        ("api_key", ctypes.c_char_p),
        ("model", ctypes.c_char_p),
        ("batch_size", ctypes.c_uint32),
        ("timeout_ms", ctypes.c_uint32),
        ("connect_timeout_ms", ctypes.c_uint32),
    ]


class _EmbedResult(ctypes.Structure):
    _fields_ = [
        ("status", ctypes.c_int),
        ("http_status", ctypes.c_long),
        ("curl_code", ctypes.c_uint32),
        ("count", ctypes.c_size_t),
        ("dims", ctypes.c_size_t),
        ("vectors", ctypes.POINTER(ctypes.c_float)),
        ("batches_sent", ctypes.c_size_t),
        ("error_message", ctypes.c_char_p),
    ]


def _pick_cc() -> str | None:
    for name in ("clang", "gcc", "cc"):
        found = shutil.which(name)
        if found is not None:
            return found
    return None


def _curl_available() -> bool:
    if _pick_cc() is None:
        return False
    return Path("/usr/include/curl/curl.h").is_file() or shutil.which("curl-config") is not None


class _MockEmbedServer:
    def __init__(self, handler_fn, *, backlog=None):
        self.requests: list[dict] = []
        self._handler_fn = handler_fn

        outer = self

        class _Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length)
                req = {
                    "path": self.path,
                    "headers": {k.lower(): v for k, v in self.headers.items()},
                    "body": json.loads(raw.decode("utf-8")) if raw else None,
                }
                outer.requests.append(req)
                status, payload = outer._handler_fn(req, len(outer.requests))
                if payload is None:
                    return
                body_bytes = payload.encode("utf-8") if isinstance(payload, str) else json.dumps(payload).encode("utf-8")
                try:
                    self.send_response(status)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body_bytes)))
                    self.end_headers()
                    self.wfile.write(body_bytes)
                except (BrokenPipeError, ConnectionResetError):
                    pass

            def log_message(self, format, *args):
                pass

        class _Server(http.server.ThreadingHTTPServer):
            # The barrier releases the entire burst together; Python 3.13 queues only five.
            request_queue_size = max(backlog or 0, http.server.ThreadingHTTPServer.request_queue_size)

        self._server = _Server(("127.0.0.1", 0), _Handler)
        self.port = self._server.server_address[1]
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()

    @property
    def base_url(self) -> str:
        return f"http://127.0.0.1:{self.port}/v1"

    def close(self) -> None:
        self._server.shutdown()
        self._server.server_close()
        self._thread.join(timeout=2.0)


@unittest.skipUnless(_curl_available(), "C23 compiler and libcurl headers required")
class TestNativeEmbedClient(unittest.TestCase):
    _tmpdir: tempfile.TemporaryDirectory[str]
    _lib: ctypes.CDLL

    @classmethod
    def setUpClass(cls) -> None:
        cc = _pick_cc()
        assert cc is not None
        cls._tmpdir = tempfile.TemporaryDirectory(prefix="prospecta_embed_test_")
        so_path = Path(cls._tmpdir.name) / "libprospecta_embed.so"
        core = _REPO_ROOT / 'native/build/libprospecta_core.so'
        if not core.exists():
            subprocess.run(['bash', 'scripts/build_core.sh'], cwd=_REPO_ROOT, check=True)
        proc = subprocess.run(
            [
                cc,
                "-std=c23",
                "-shared",
                "-fPIC",
                "-O2",
                "-Wall",
                "-Wextra",
                "-Werror",
                "-Wpedantic",
                "-I",
                str(_EMBED_H.parent),
                str(_EMBED_C),
                str(core),
                "-lcurl",
                "-lpthread",
                "-o",
                str(so_path),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            cls._tmpdir.cleanup()
            raise AssertionError(f"C23 compile failed:\n{proc.stderr}\n{proc.stdout}")
        combined = (proc.stdout or "") + (proc.stderr or "")
        if "warning:" in combined.lower():
            cls._tmpdir.cleanup()
            raise AssertionError(f"Compiler emitted warnings:\n{combined}")

        lib = ctypes.CDLL(str(so_path))
        lib.prospecta_embed_client_create.argtypes = [ctypes.POINTER(_EmbedConfig)]
        lib.prospecta_embed_client_create.restype = ctypes.c_void_p
        lib.prospecta_embed_client_destroy.argtypes = [ctypes.c_void_p]
        lib.prospecta_embed_client_destroy.restype = None
        lib.prospecta_embed_client_endpoint.argtypes = [ctypes.c_void_p]
        lib.prospecta_embed_client_endpoint.restype = ctypes.c_char_p
        lib.prospecta_embed_texts.argtypes = [
            ctypes.c_void_p,
            ctypes.POINTER(ctypes.c_char_p),
            ctypes.c_size_t,
            ctypes.POINTER(_EmbedResult),
        ]
        lib.prospecta_embed_texts.restype = ctypes.c_int
        lib.prospecta_embed_result_free.argtypes = [ctypes.POINTER(_EmbedResult)]
        lib.prospecta_embed_result_free.restype = None
        lib.prospecta_embed_status_str.argtypes = [ctypes.c_int]
        lib.prospecta_embed_status_str.restype = ctypes.c_char_p
        cls._lib = lib

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmpdir.cleanup()

    def _make_client(
        self,
        base_url: str,
        *,
        api_key: str | None = None,
        model: str = "test-embed-model",
        batch_size: int = 64,
        timeout_ms: int = 5000,
        connect_timeout_ms: int = 2000,
    ) -> int:
        cfg = _EmbedConfig(
            base_url=base_url.encode("utf-8"),
            api_key=api_key.encode("utf-8") if api_key is not None else None,
            model=model.encode("utf-8"),
            batch_size=batch_size,
            timeout_ms=timeout_ms,
            connect_timeout_ms=connect_timeout_ms,
        )
        client = self._lib.prospecta_embed_client_create(ctypes.byref(cfg))
        self.assertIsNotNone(client)
        return client

    def _embed(self, client: int, texts: list[str]) -> tuple[_EmbedResult, list[list[float]]]:
        arr = (ctypes.c_char_p * len(texts))(*(t.encode("utf-8") for t in texts))
        res = _EmbedResult()
        status = self._lib.prospecta_embed_texts(client, arr, len(texts), ctypes.byref(res))
        self.assertEqual(status, res.status)
        vectors: list[list[float]] = []
        if res.status == STATUS_OK and res.count > 0 and res.dims > 0:
            for i in range(res.count):
                base = i * res.dims
                vectors.append([float(res.vectors[base + j]) for j in range(res.dims)])
        return res, vectors

    def test_endpoint_normalization_and_invalid_config(self) -> None:
        self.assertIsNone(self._lib.prospecta_embed_client_create(None))
        bad_cfg = _EmbedConfig(base_url=b"", api_key=None, model=b"m", batch_size=0, timeout_ms=0, connect_timeout_ms=0)
        self.assertIsNone(self._lib.prospecta_embed_client_create(ctypes.byref(bad_cfg)))

        c1 = self._make_client("http://127.0.0.1:8080")
        c2 = self._make_client("http://127.0.0.1:8080/v1/")
        c3 = self._make_client("http://127.0.0.1:8080/v1/embeddings")
        try:
            self.assertEqual(self._lib.prospecta_embed_client_endpoint(c1), b"http://127.0.0.1:8080/v1/embeddings")
            self.assertEqual(self._lib.prospecta_embed_client_endpoint(c2), b"http://127.0.0.1:8080/v1/embeddings")
            self.assertEqual(self._lib.prospecta_embed_client_endpoint(c3), b"http://127.0.0.1:8080/v1/embeddings")
        finally:
            self._lib.prospecta_embed_client_destroy(c1)
            self._lib.prospecta_embed_client_destroy(c2)
            self._lib.prospecta_embed_client_destroy(c3)
            self._lib.prospecta_embed_client_destroy(None)

    def test_batching_auth_escaping_and_out_of_order_indices(self) -> None:
        def handler(req: dict, _seq: int):
            inputs = req["body"]["input"]
            # Return items in reverse order with explicit `index` to test reordering.
            data = []
            for idx in reversed(range(len(inputs))):
                val = float(len(inputs[idx]))
                data.append({"object": "embedding", "index": idx, "embedding": [val, val + 0.5, -1.25]})
            return 200, {"object": "list", "data": data, "model": req["body"]["model"]}

        srv = _MockEmbedServer(handler)
        client = self._make_client(srv.base_url, api_key="secret-token", model="nomic-embed", batch_size=2)
        try:
            texts = ["a", 'b\\"c\\nline', "hello", "world!", "five5"]
            res, vecs = self._embed(client, texts)
            try:
                self.assertEqual(res.status, STATUS_OK)
                self.assertEqual(res.http_status, 200)
                self.assertEqual(res.count, 5)
                self.assertEqual(res.dims, 3)
                self.assertEqual(res.batches_sent, 3)
                self.assertEqual(len(srv.requests), 3)
                self.assertEqual(srv.requests[0]["path"], "/v1/embeddings")
                self.assertNotIn('dimensions', srv.requests[0]['body'])
                self.assertEqual(srv.requests[0]["headers"].get("authorization"), "Bearer secret-token")
                self.assertEqual([len(r["body"]["input"]) for r in srv.requests], [2, 2, 1])
                self.assertEqual(srv.requests[0]["body"]["input"], ["a", 'b\\"c\\nline'])
                for idx, txt in enumerate(texts):
                    self.assertAlmostEqual(vecs[idx][0], float(len(txt)), places=5)
                    self.assertAlmostEqual(vecs[idx][1], float(len(txt)) + 0.5, places=5)
                    self.assertAlmostEqual(vecs[idx][2], -1.25, places=5)
            finally:
                self._lib.prospecta_embed_result_free(ctypes.byref(res))
        finally:
            self._lib.prospecta_embed_client_destroy(client)
            srv.close()

    def test_provider_routing_and_width_at_ffi_boundary(self) -> None:
        encode = self._lib.prospecta_embed_request
        encode.restype = ctypes.c_void_p
        encode.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.POINTER(ctypes.c_char_p),
                           ctypes.c_size_t, ctypes.c_uint32]
        release = self._lib.prospecta_core_free
        release.argtypes = [ctypes.c_void_p]
        release.restype = None
        texts = (ctypes.c_char_p * 1)(b"synthetic input")
        model = 'openai/text-embedding-3-large'
        routed = 'openrouter/' + model
        for host, expected in [('openrouter.ai/api', model), ('example.org', routed)]:
            endpoint = f'https://{host}/v1/embeddings'.encode()
            ptr = encode(endpoint, routed.encode(), texts, 1, 1536)
            self.assertTrue(ptr)
            try:
                body = json.loads(ctypes.string_at(ptr))
                self.assertEqual(body['model'], expected)
                self.assertEqual(body['dimensions'], 1536)
            finally:
                release(ptr)

        def handler(req, seq):
            width = 1536 if seq == 1 else 3072
            return 200, {'data': [{'index': 0, 'embedding': [-1.2e-5] * width}]}

        srv = _MockEmbedServer(handler)
        client = self._make_client(srv.base_url)
        embed = self._lib.prospecta_embed_texts_at_width
        embed.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_char_p), ctypes.c_size_t,
                          ctypes.c_uint32, ctypes.POINTER(_EmbedResult)]
        embed.restype = ctypes.c_int
        try:
            for status in (STATUS_OK, STATUS_ERR_SHAPE):
                res = _EmbedResult()
                try:
                    self.assertEqual(embed(client, texts, 1, 1536, ctypes.byref(res)), status)
                    self.assertEqual(srv.requests[-1]['body']['dimensions'], 1536)
                    if status == STATUS_OK:
                        self.assertEqual(res.dims, 1536)
                        self.assertAlmostEqual(res.vectors[1535], -1.2e-5)
                    else:
                        self.assertFalse(res.vectors)
                finally:
                    self._lib.prospecta_embed_result_free(ctypes.byref(res))
        finally:
            self._lib.prospecta_embed_client_destroy(client)
            srv.close()

    def test_zero_count_and_invalid_args(self) -> None:
        client = self._make_client("http://127.0.0.1:9/v1")
        try:
            res = _EmbedResult()
            status = self._lib.prospecta_embed_texts(client, None, 0, ctypes.byref(res))
            self.assertEqual(status, STATUS_OK)
            self.assertEqual(res.count, 0)
            self.assertEqual(res.batches_sent, 0)
            self._lib.prospecta_embed_result_free(ctypes.byref(res))

            status2 = self._lib.prospecta_embed_texts(client, None, 1, ctypes.byref(res))
            self.assertEqual(status2, STATUS_ERR_INVALID_ARG)
            self._lib.prospecta_embed_result_free(ctypes.byref(res))
        finally:
            self._lib.prospecta_embed_client_destroy(client)

    def test_timeout_handling(self) -> None:
        def slow_handler(_req: dict, _seq: int):
            time.sleep(0.5)
            return 200, {"data": [{"index": 0, "embedding": [1.0, 2.0]}]}

        srv = _MockEmbedServer(slow_handler)
        client = self._make_client(srv.base_url, timeout_ms=100, connect_timeout_ms=100)
        try:
            res, _ = self._embed(client, ["slow text"])
            try:
                self.assertEqual(res.status, STATUS_ERR_TIMEOUT)
                self.assertNotEqual(res.curl_code, 0)
                self.assertEqual(res.batches_sent, 1)
                self.assertIsNotNone(res.error_message)
            finally:
                self._lib.prospecta_embed_result_free(ctypes.byref(res))
        finally:
            self._lib.prospecta_embed_client_destroy(client)
            srv.close()

    def test_http_error_and_shape_errors(self) -> None:
        def err_handler(_req: dict, seq: int):
            if seq == 1:
                return 503, {"error": {"message": "service unavailable"}}
            if seq == 2:
                return 200, "{not valid json"
            if seq == 3:
                return 200, {"data": [{"index": 0, "embedding": [1.0, 2.0]}]}
            return 200, {
                "data": [
                    {"index": 0, "embedding": [1.0, 2.0]},
                    {"index": 1, "embedding": [1.0, 2.0, 3.0]},
                ]
            }

        srv = _MockEmbedServer(err_handler)
        client = self._make_client(srv.base_url, batch_size=2)
        try:
            res1, _ = self._embed(client, ["a", "b"])
            try:
                self.assertEqual(res1.status, STATUS_ERR_HTTP)
                self.assertEqual(res1.http_status, 503)
                self.assertIn(b"service unavailable", res1.error_message)
            finally:
                self._lib.prospecta_embed_result_free(ctypes.byref(res1))

            res2, _ = self._embed(client, ["a", "b"])
            try:
                self.assertEqual(res2.status, STATUS_ERR_PARSE)
            finally:
                self._lib.prospecta_embed_result_free(ctypes.byref(res2))

            res3, _ = self._embed(client, ["a", "b"])
            try:
                self.assertEqual(res3.status, STATUS_ERR_SHAPE)
            finally:
                self._lib.prospecta_embed_result_free(ctypes.byref(res3))

            res4, _ = self._embed(client, ["a", "b"])
            try:
                self.assertEqual(res4.status, STATUS_ERR_SHAPE)
            finally:
                self._lib.prospecta_embed_result_free(ctypes.byref(res4))
        finally:
            self._lib.prospecta_embed_client_destroy(client)
            srv.close()

    def test_concurrent_embed_texts_thread_safety(self) -> None:
        """Regression test: concurrent calls sharing one prospecta_embed_client_t* must be thread-safe."""
        def concurrent_handler(req: dict, _seq: int):
            time.sleep(0.005)
            inputs = req["body"]["input"]
            data = []
            for idx, text in enumerate(inputs):
                # Deterministic per-text 2-dim vector derived from text hash
                parts = text.split("-")
                tid = float(parts[0][1:])
                it = float(parts[1][1:])
                sub = float(parts[2])
                data.append({"index": idx, "embedding": [tid * 100.0 + it, sub + 0.5]})
            return 200, {"data": data}

        num_threads = 16
        srv = _MockEmbedServer(concurrent_handler, backlog=num_threads)
        client = self._make_client(srv.base_url, batch_size=2, timeout_ms=5000, connect_timeout_ms=2000)
        iters_per_thread = 6
        barrier = threading.Barrier(num_threads)
        errors: list[str] = []
        err_lock = threading.Lock()

        def worker(tid: int) -> None:
            try:
                barrier.wait(timeout=5.0)
                for it in range(iters_per_thread):
                    texts = [f"t{tid}-i{it}-0", f"t{tid}-i{it}-1"]
                    res, vecs = self._embed(client, texts)
                    try:
                        if res.status != STATUS_OK:
                            with err_lock:
                                errors.append(f"t{tid} i{it}: status={res.status} err={res.error_message}")
                            return
                        expected = [
                            [tid * 100.0 + it, 0.5],
                            [tid * 100.0 + it, 1.5],
                        ]
                        if vecs != expected:
                            with err_lock:
                                errors.append(f"t{tid} i{it}: got {vecs} != {expected}")
                            return
                    finally:
                        self._lib.prospecta_embed_result_free(ctypes.byref(res))
            except Exception as exc:  # pragma: no cover
                with err_lock:
                    errors.append(f"t{tid}: exception {exc!r}")

        try:
            threads = [threading.Thread(target=worker, args=(tid,)) for tid in range(num_threads)]
            for t in threads:
                t.start()
            for t in threads:
                t.join(timeout=30.0)
            self.assertEqual(errors, [])
            self.assertEqual(len(srv.requests), num_threads * iters_per_thread)
        finally:
            self._lib.prospecta_embed_client_destroy(client)
            srv.close()
