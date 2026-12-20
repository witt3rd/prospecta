from __future__ import annotations

import http.client
import http.server
import json
import threading
import unittest
from typing import Any

class _MockEmbedServer:
    """Minimal OpenAI-compatible /v1/embeddings HTTP server."""

    def __init__(self, dims: int = 3) -> None:
        self.requests: list[dict[str, Any]] = []
        self._dims = dims

        outer = self

        class _Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self) -> None:
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length)
                req_body = json.loads(raw.decode("utf-8")) if raw else {}
                outer.requests.append({"path": self.path, "body": req_body})
                inputs = req_body.get("input") or []
                data = [
                    {
                        "object": "embedding",
                        "index": i,
                        "embedding": [1.0 if j == (i % outer._dims) else 0.0 for j in range(outer._dims)],
                    }
                    for i, _ in enumerate(inputs)
                ]
                payload = json.dumps({"object": "list", "data": data, "model": req_body.get("model", "stub")}).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

            def log_message(self, format: str, *args: Any) -> None:
                pass

        self._server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
        self.port = self._server.server_port
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()

    @property
    def base_url(self) -> str:
        return f"http://127.0.0.1:{self.port}/v1"

    def close(self) -> None:
        self._server.shutdown()
        self._server.server_close()
        self._thread.join(timeout=2.0)


class TestNativeEpLookup(unittest.TestCase):
    @staticmethod
    def _http_post(port: int, path: str, body: Any) -> tuple[int, dict[str, Any]]:
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        try:
            raw = body.encode("utf-8") if isinstance(body, str) else json.dumps(body).encode("utf-8")
            conn.request("POST", path, body=raw, headers={"Content-Type": "application/json"})
            resp = conn.getresponse()
            data = json.loads(resp.read().decode("utf-8"))
            return resp.status, data
        finally:
            conn.close()
