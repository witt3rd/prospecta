"""Standalone C23 compile + live HTTP/1.1 integration tests for native/http_server.{h,c}."""
from __future__ import annotations

import concurrent.futures
import ctypes
import http.client
import json
import shutil
import socket
import subprocess
import tempfile
import unittest
from pathlib import Path

_REPO_ROOT = Path(__file__).resolve().parent.parent
_NATIVE_DIR = _REPO_ROOT / "native"
_SRC_C = _NATIVE_DIR / "http_server.c"
_SRC_H = _NATIVE_DIR / "http_server.h"


def _find_c_compiler() -> str | None:
    for cand in ("/usr/bin/clang", "/usr/bin/gcc", "clang", "gcc", "cc"):
        path = shutil.which(cand)
        if path:
            return path
    return None


class _HttpHeader(ctypes.Structure):
    _fields_ = [
        ("name", ctypes.c_char_p),
        ("value", ctypes.c_char_p),
    ]


class _HttpRequest(ctypes.Structure):
    _fields_ = [
        ("method", ctypes.c_char_p),
        ("target", ctypes.c_char_p),
        ("path", ctypes.c_char_p),
        ("query", ctypes.c_char_p),
        ("headers", ctypes.POINTER(_HttpHeader)),
        ("num_headers", ctypes.c_size_t),
        ("body", ctypes.c_char_p),
        ("body_len", ctypes.c_size_t),
    ]


class _HttpResponse(ctypes.Structure):
    _fields_ = [
        ("status", ctypes.c_int),
        ("content_type", ctypes.c_char_p),
        ("body", ctypes.c_char_p),
        ("body_len", ctypes.c_size_t),
        ("owns_body", ctypes.c_bool),
    ]


_ROUTE_CB = ctypes.CFUNCTYPE(
    None,
    ctypes.POINTER(_HttpRequest),
    ctypes.POINTER(_HttpResponse),
    ctypes.c_void_p,
)


class _ServerConfig(ctypes.Structure):
    _fields_ = [
        ("host", ctypes.c_char_p),
        ("port", ctypes.c_uint16),
        ("bearer_token", ctypes.c_char_p),
        ("num_workers", ctypes.c_size_t),
        ("queue_capacity", ctypes.c_size_t),
        ("listen_backlog", ctypes.c_int),
        ("max_body_bytes", ctypes.c_size_t),
        ("max_header_bytes", ctypes.c_size_t),
        ("read_timeout_ms", ctypes.c_int),
        ("default_handler", ctypes.c_void_p),
        ("default_user_data", ctypes.c_void_p),
    ]


def _bind_lib(lib: ctypes.CDLL) -> ctypes.CDLL:
    lib.prospecta_http_is_loopback.argtypes = [ctypes.c_char_p]
    lib.prospecta_http_is_loopback.restype = ctypes.c_bool

    lib.prospecta_http_check_bearer.argtypes = [ctypes.c_char_p, ctypes.c_char_p]
    lib.prospecta_http_check_bearer.restype = ctypes.c_bool

    lib.prospecta_http_req_header.argtypes = [ctypes.POINTER(_HttpRequest), ctypes.c_char_p]
    lib.prospecta_http_req_header.restype = ctypes.c_char_p

    lib.prospecta_http_query_param.argtypes = [
        ctypes.c_char_p,
        ctypes.c_char_p,
        ctypes.c_char_p,
        ctypes.c_size_t,
    ]
    lib.prospecta_http_query_param.restype = ctypes.c_bool

    lib.prospecta_http_res_set_json.argtypes = [
        ctypes.POINTER(_HttpResponse),
        ctypes.c_int,
        ctypes.c_char_p,
    ]
    lib.prospecta_http_res_set_json.restype = None

    lib.prospecta_http_res_set_error.argtypes = [
        ctypes.POINTER(_HttpResponse),
        ctypes.c_int,
        ctypes.c_char_p,
    ]
    lib.prospecta_http_res_set_error.restype = None

    lib.prospecta_http_server_create.argtypes = [ctypes.POINTER(_ServerConfig)]
    lib.prospecta_http_server_create.restype = ctypes.c_void_p

    lib.prospecta_http_server_route.argtypes = [
        ctypes.c_void_p,
        ctypes.c_char_p,
        ctypes.c_char_p,
        _ROUTE_CB,
        ctypes.c_void_p,
    ]
    lib.prospecta_http_server_route.restype = ctypes.c_int

    lib.prospecta_http_server_route_ex.argtypes = [
        ctypes.c_void_p,
        ctypes.c_char_p,
        ctypes.c_char_p,
        _ROUTE_CB,
        ctypes.c_void_p,
        ctypes.c_size_t,
        ctypes.c_bool,
    ]
    lib.prospecta_http_server_route_ex.restype = ctypes.c_int

    lib.prospecta_http_server_port.argtypes = [ctypes.c_void_p]
    lib.prospecta_http_server_port.restype = ctypes.c_uint16

    lib.prospecta_http_server_start.argtypes = [ctypes.c_void_p]
    lib.prospecta_http_server_start.restype = ctypes.c_int

    lib.prospecta_http_server_stop.argtypes = [ctypes.c_void_p]
    lib.prospecta_http_server_stop.restype = None

    lib.prospecta_http_server_destroy.argtypes = [ctypes.c_void_p]
    lib.prospecta_http_server_destroy.restype = None

    return lib


@unittest.skipUnless(_find_c_compiler() is not None, "C23 compiler required")
class TestNativeHttpServer(unittest.TestCase):
    _tmpdir: tempfile.TemporaryDirectory[str]
    _lib: ctypes.CDLL

    @classmethod
    def setUpClass(cls) -> None:
        assert _SRC_C.is_file() and _SRC_H.is_file()
        cc = _find_c_compiler()
        assert cc is not None
        cls._tmpdir = tempfile.TemporaryDirectory(prefix="prospecta_http_test_")
        core = _NATIVE_DIR / 'build/libprospecta_core.so'
        if not core.exists():
            subprocess.run(['bash', 'scripts/build_core.sh'], cwd=_REPO_ROOT, check=True)
        so_path = Path(cls._tmpdir.name) / "libhttp_server_test.so"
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
                f"-I{_NATIVE_DIR}",
                str(_SRC_C), str(core),
                "-lpthread",
                "-o",
                str(so_path),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            raise AssertionError(
                f"Failed to compile http_server.c cleanly (exit {proc.returncode}):\n"
                f"{proc.stderr or proc.stdout}"
            )
        combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
        if "warning:" in combined.lower():
            raise AssertionError(f"Compiler emitted warnings:\n{combined}")
        cls._lib = _bind_lib(ctypes.CDLL(str(so_path)))

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmpdir.cleanup()

    def test_loopback_guard_and_bearer_helpers(self) -> None:
        lib = self._lib
        self.assertTrue(lib.prospecta_http_is_loopback(b"127.0.0.1"))
        self.assertTrue(lib.prospecta_http_is_loopback(b"localhost"))
        self.assertTrue(lib.prospecta_http_is_loopback(b"LOCALHOST"))
        self.assertTrue(lib.prospecta_http_is_loopback(b"::1"))
        self.assertTrue(lib.prospecta_http_is_loopback(b"[::1]"))
        self.assertFalse(lib.prospecta_http_is_loopback(b"0.0.0.0"))
        self.assertFalse(lib.prospecta_http_is_loopback(b"192.168.1.10"))
        self.assertFalse(lib.prospecta_http_is_loopback(b""))
        self.assertFalse(lib.prospecta_http_is_loopback(None))

        self.assertTrue(lib.prospecta_http_check_bearer(None, None))
        self.assertTrue(lib.prospecta_http_check_bearer(b"", b""))
        self.assertTrue(lib.prospecta_http_check_bearer(b"Bearer secret-123", b"secret-123"))
        self.assertFalse(lib.prospecta_http_check_bearer(None, b"secret-123"))
        self.assertFalse(lib.prospecta_http_check_bearer(b"Basic secret-123", b"secret-123"))
        self.assertFalse(lib.prospecta_http_check_bearer(b"Bearer secret-12", b"secret-123"))
        self.assertFalse(lib.prospecta_http_check_bearer(b"Bearer secret-124", b"secret-123"))

        # Non-loopback without token must be refused
        cfg = _ServerConfig(host=b"0.0.0.0", port=0, bearer_token=None)
        self.assertFalse(lib.prospecta_http_server_create(ctypes.byref(cfg)))
        cfg_empty = _ServerConfig(host=b"0.0.0.0", port=0, bearer_token=b"")
        self.assertFalse(lib.prospecta_http_server_create(ctypes.byref(cfg_empty)))

    def test_query_param_decoding(self) -> None:
        lib = self._lib
        buf = ctypes.create_string_buffer(128)
        self.assertTrue(
            lib.prospecta_http_query_param(b"bank=my%20bank&limit=25", b"bank", buf, 128)
        )
        self.assertEqual(buf.value, b"my bank")
        self.assertTrue(
            lib.prospecta_http_query_param(b"?bank=alpha+beta&limit=25", b"limit", buf, 128)
        )
        self.assertEqual(buf.value, b"25")
        self.assertFalse(
            lib.prospecta_http_query_param(b"bank=alpha", b"missing", buf, 128)
        )

    def test_standard_uri_codec(self):
        lib = self._lib
        encode = lib.prospecta_cli_url_encode
        encode.argtypes = [ctypes.c_char_p]
        encode.restype = ctypes.c_void_p
        release = lib.prospecta_core_free
        release.argtypes = [ctypes.c_void_p]
        release.restype = None
        text = '水 a+b?=&#/~'.encode()
        ptr = encode(text)
        try:
            encoded = ctypes.string_at(ptr)
        finally:
            release(ptr)
        self.assertEqual(encoded, b'%E6%B0%B4%20a%2Bb%3F%3D%26%23%2F~')
        buf = ctypes.create_string_buffer(len(text) + 1)
        for query in (b'b%61nk=' + encoded, b'bank=' + encoded.replace(b'%20', b'+') + b'&bank=second'):
            self.assertTrue(lib.prospecta_http_query_param(query, b'bank', buf, len(buf)))
            self.assertEqual(buf.value, text)
            self.assertFalse(lib.prospecta_http_query_param(query, b'bank', buf, len(text)))
        for raw in (b'%', b'%xx', b'%00', b'%FF'):
            self.assertFalse(lib.prospecta_http_query_param(b'bank=' + raw, b'bank', buf, len(buf)))

    def test_healthz_auth_routing_body_limit_and_keepalive(self) -> None:
        lib = self._lib
        cfg = _ServerConfig(
            host=b"127.0.0.1",
            port=0,
            bearer_token=b"tok-xyz",
            num_workers=4,
            queue_capacity=32,
            listen_backlog=32,
            max_body_bytes=64,
            max_header_bytes=8192,
            read_timeout_ms=5000,
        )
        srv = lib.prospecta_http_server_create(ctypes.byref(cfg))
        self.assertTrue(srv)

        @_ROUTE_CB
        def echo_handler(req_ptr, res_ptr, _ud):
            req = req_ptr.contents
            body = ctypes.string_at(req.body, req.body_len).decode("utf-8") if req.body_len else ""
            payload = json.dumps({
                "method": req.method.decode("utf-8"),
                "path": req.path.decode("utf-8"),
                "query": req.query.decode("utf-8"),
                "len": req.body_len,
                "body": body,
            }).encode("utf-8")
            lib.prospecta_http_res_set_json(res_ptr, 200, payload)

        @_ROUTE_CB
        def query_handler(req_ptr, res_ptr, _ud):
            req = req_ptr.contents
            bank_buf = ctypes.create_string_buffer(64)
            found = lib.prospecta_http_query_param(req.query, b"bank", bank_buf, 64)
            x_hdr = lib.prospecta_http_req_header(req_ptr, b"x-custom-id")
            payload = json.dumps({
                "bank": bank_buf.value.decode("utf-8") if found else None,
                "custom": x_hdr.decode("utf-8") if x_hdr else None,
            }).encode("utf-8")
            lib.prospecta_http_res_set_json(res_ptr, 200, payload)

        @_ROUTE_CB
        def empty_handler(_req_ptr, res_ptr, _ud):
            lib.prospecta_http_res_set_json(res_ptr, 204, b'"must not be sent"')

        try:
            self.assertEqual(lib.prospecta_http_server_route(srv, b'GET', b'/empty', empty_handler, None), 0)
            self.assertEqual(
                lib.prospecta_http_server_route(srv, b"POST", b"/echo", echo_handler, None),
                0,
            )
            self.assertEqual(
                lib.prospecta_http_server_route_ex(
                    srv, b"POST", b"/retain", echo_handler, None, 0, True
                ),
                0,
            )
            self.assertEqual(
                lib.prospecta_http_server_route(srv, b"GET", b"/items", query_handler, None),
                0,
            )
            self.assertEqual(lib.prospecta_http_server_start(srv), 0)
            port = lib.prospecta_http_server_port(srv)
            self.assertGreater(port, 0)

            # 1. /healthz bypasses bearer auth
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            conn.request("GET", "/healthz")
            r = conn.getresponse()
            self.assertEqual(r.status, 200)
            self.assertEqual(json.loads(r.read()), {"status": "ok"})

            # 2. Reuse same keep-alive connection for authenticated GET /items
            conn.request(
                "GET",
                "/items?bank=test%20bank",
                headers={"Authorization": "Bearer tok-xyz", "X-Custom-ID": "abc-99"},
            )
            r = conn.getresponse()
            self.assertEqual(r.status, 200)
            self.assertEqual(json.loads(r.read()), {"bank": "test bank", "custom": "abc-99"})

            # 3. Unknown route with valid auth -> 404 JSON error
            conn.request("GET", "/nope", headers={"Authorization": "Bearer tok-xyz"})
            r = conn.getresponse()
            self.assertEqual(r.status, 404)
            self.assertEqual(json.loads(r.read()), {"error": "not found"})
            conn.close()

            # 4. Missing / wrong bearer token -> 401
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            conn.request("POST", "/echo", body=b"{}")
            r = conn.getresponse()
            self.assertEqual(r.status, 401)
            self.assertEqual(json.loads(r.read()), {"error": "unauthorized"})
            conn.close()

            # 5. Body exceeding max_body_bytes (64) on /echo -> 413
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            conn.request(
                "POST",
                "/echo",
                body=b"x" * 100,
                headers={"Authorization": "Bearer tok-xyz"},
            )
            r = conn.getresponse()
            self.assertEqual(r.status, 413)
            self.assertEqual(json.loads(r.read()), {"error": "body too large"})
            conn.close()

            # 6. Unlimited body route /retain accepts > max_body_bytes
            big = b"y" * 2048
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            conn.request(
                "POST",
                "/retain",
                body=big,
                headers={"Authorization": "Bearer tok-xyz"},
            )
            r = conn.getresponse()
            self.assertEqual(r.status, 200)
            data = json.loads(r.read())
            self.assertEqual(data["len"], 2048)
            self.assertEqual(data["body"], big.decode("utf-8"))
            conn.close()

            # 7. Concurrent requests across the pthread worker pool
            def _worker(idx: int) -> tuple[int, dict]:
                c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
                try:
                    c.request(
                        "POST",
                        "/echo",
                        body=f'{{"i":{idx}}}'.encode("utf-8"),
                        headers={"Authorization": "Bearer tok-xyz"},
                    )
                    resp = c.getresponse()
                    return resp.status, json.loads(resp.read())
                finally:
                    c.close()

            with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
                results = list(pool.map(_worker, range(24)))
            self.assertTrue(all(st == 200 for st, _ in results))
            self.assertEqual(
                {json.loads(body["body"])["i"] for _, body in results},
                set(range(24)),
            )

            def exchange(data):
                with socket.create_connection(('127.0.0.1', port), timeout=5) as sock:
                    sock.sendall(data)
                    with sock.makefile('rb') as reader:
                        return reader.read()

            start = b'GET /healthz HTTP/1.1\r\nHost: local\r\n'
            for fields in (b'Content-Length: 0\r\ncOnTeNt-Length: 0',
                           b'Content-Length: 0\r\nContent-Length: 2',
                           b'Transfer-Encoding:', b'Transfer-Encoding: chunked',
                           b'Content-Length : 0', b'Content-Length: 0\x00',
                           b'Content-Length: 18446744073709551615',
                           b'X: 1\r\n' * 64 + b'Content-Length: 1'):
                reply = exchange(start + fields + b'\r\n\r\n')
                self.assertTrue(reply.startswith(b'HTTP/1.1 400 '), reply)
                self.assertIn(b'Connection: close', reply)

            # Framing and credentials still arrive after the former 64-field array.
            first = (b'POST /echo HTTP/1.1\r\nHost: local\r\n' + b'X: 1\r\n' * 65 +
                     b'Authorization: Bearer tok-xyz\r\nContent-Length: 002\r\n\r\n{}')
            second = start + b'Connection: keep-alive\r\nConnection: close\r\n\r\n'
            reply = exchange(first + second)
            self.assertEqual(reply.count(b'HTTP/1.1 200 '), 2, reply)
            self.assertIn(b'"body": "{}"', reply)
            self.assertIn(b'Connection: close', reply)

            # No HEAD or 204 body may spill into the next response.
            auth = b' HTTP/1.1\r\nHost: local\r\nAuthorization: Bearer tok-xyz\r\n\r\n'
            reply = exchange(b'HEAD /missing' + auth + b'GET /empty' + auth + second)
            head, empty, rest = reply.split(b'\r\n\r\n', 2)
            self.assertTrue(head.startswith(b'HTTP/1.1 404 '), head)
            self.assertTrue(empty.startswith(b'HTTP/1.1 204 '), empty)
            self.assertNotIn(b'content-length:', empty.lower())
            self.assertTrue(rest.startswith(b'HTTP/1.1 200 '), rest)

            # 8. Malformed request line -> 400
            with socket.create_connection(("127.0.0.1", port), timeout=5) as s:
                s.sendall(b"BADREQUEST\r\n\r\n")
                raw = s.recv(4096)
            self.assertIn(b"HTTP/1.1 400 Bad Request", raw)
        finally:
            lib.prospecta_http_server_destroy(srv)
