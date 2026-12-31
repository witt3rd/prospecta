"""JSON over HTTP. Policy, evidence and degradation belong to the server."""

from http.client import HTTPConnection, HTTPSConnection
import json
from urllib.parse import urlencode, urlsplit

from ._routes import Routes

__all__ = ["Client", "ResponseError"]


class ResponseError(Exception):
    def __init__(self, status: int, body: bytes):
        self.status = status
        self.body = body
        super().__init__(f"Prospecta returned HTTP {status}")


class Client(Routes):
    def __init__(self, origin: str, *, token: str | None = None, timeout: float = 30):
        url = urlsplit(origin)
        if (url.scheme not in ("http", "https") or not url.hostname or url.username is not None
                or url.path not in ("", "/") or url.query or url.fragment or url.port == 0):
            raise ValueError("expected an HTTP(S) origin without credentials or path")
        self._url = url
        self._timeout = timeout
        self._headers = {"Content-Type": "application/json"}
        if token is not None:
            self._headers["Authorization"] = f"Bearer {token}"

    def _get(self, path: str, fields: dict) -> dict:
        query = urlencode([(k, v) for k, v in fields.items() if v is not None])
        return self._request("GET", path + ("?" + query if query else ""), None)

    def _post(self, path: str, fields: dict) -> dict:
        data = json.dumps(fields, ensure_ascii=False, allow_nan=False).encode()
        return self._request("POST", path, data)

    def _request(self, method: str, path: str, data: bytes | None) -> dict:
        transport = HTTPSConnection if self._url.scheme == "https" else HTTPConnection
        conn = transport(self._url.hostname, self._url.port, timeout=self._timeout)
        try:
            conn.request(method, path, data, self._headers)
            with conn.getresponse() as response:
                body = response.read()
                if not 200 <= response.status < 300:
                    raise ResponseError(response.status, body)
                result = json.loads(body)
                if not isinstance(result, dict):
                    raise ValueError("expected a Prospecta response object")
                return result
        finally:
            conn.close()
