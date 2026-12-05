"""HTTP POST /dream guardrail tests (`include_superseded`, `include_harmful`).

Covers:
  - default values on POST /dream: include_superseded=False, include_harmful=True
  - explicit boolean overrides forwarded to run_dream and reflected in response + summary counts
  - strict boolean validation (non-bools such as int, str, None, list rejected with HTTP 400)

Uses unittest + invented examples only (pytest-compatible).
"""
from __future__ import annotations

import json
import threading
import unittest
import urllib.error
import urllib.request

from prospecta.service import ApiError, Server, Service, make_handler
from tests.test_dream import _FakeMemory
from tests.test_dream_guardrails import _guardrail_state


def _post_dream(url: str, payload: dict) -> tuple[int, dict]:
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read().decode("utf-8"))


class TestServiceDreamGuardrails(unittest.TestCase):
    def test_http_post_dream_guardrail_defaults_and_overrides(self):
        state = _guardrail_state()
        mem = _FakeMemory(state, bank_id="harbour-notes")
        svc = Service(mem, None)
        srv = Server(("127.0.0.1", 0), make_handler(svc, None))
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            url = f"http://127.0.0.1:{srv.server_address[1]}/dream"

            # Defaults: include_superseded=False, include_harmful=True
            status, body = _post_dream(url, {"bank": "harbour-notes"})
            self.assertEqual(status, 200)
            self.assertFalse(body["include_superseded"])
            self.assertTrue(body["include_harmful"])
            self.assertEqual(body["summary"]["notes_scanned"], 4)
            self.assertEqual(body["summary"]["notes_active"], 3)
            self.assertEqual(body["summary"]["notes_superseded"], 1)
            self.assertEqual(body["summary"]["notes_harmful"], 2)
            self.assertEqual(body["summary"]["superseded_excluded"], 1)
            self.assertEqual(body["summary"]["harmful_excluded"], 0)
            self.assertEqual(body["summary"]["clusters_found"], 1)

            # include_superseded=True includes superseded note in clustering
            status_sup, body_sup = _post_dream(
                url,
                {"bank": "harbour-notes", "include_superseded": True},
            )
            self.assertEqual(status_sup, 200)
            self.assertTrue(body_sup["include_superseded"])
            self.assertTrue(body_sup["include_harmful"])
            self.assertEqual(body_sup["summary"]["superseded_excluded"], 0)
            self.assertEqual(body_sup["summary"]["harmful_excluded"], 0)
            self.assertEqual(body_sup["summary"]["clusters_found"], 2)

            # include_harmful=False excludes harmful notes
            status_nh, body_nh = _post_dream(
                url,
                {"bank": "harbour-notes", "include_harmful": False},
            )
            self.assertEqual(status_nh, 200)
            self.assertFalse(body_nh["include_superseded"])
            self.assertFalse(body_nh["include_harmful"])
            self.assertEqual(body_nh["summary"]["superseded_excluded"], 1)
            self.assertEqual(body_nh["summary"]["harmful_excluded"], 2)
            self.assertEqual(body_nh["summary"]["clusters_found"], 0)
            self.assertEqual(body_nh["summary"]["total_proposals"], 0)

            # Combined override
            status_both, body_both = _post_dream(
                url,
                {
                    "bank": "harbour-notes",
                    "include_superseded": True,
                    "include_harmful": False,
                },
            )
            self.assertEqual(status_both, 200)
            self.assertTrue(body_both["include_superseded"])
            self.assertFalse(body_both["include_harmful"])
            self.assertEqual(body_both["summary"]["superseded_excluded"], 0)
            self.assertEqual(body_both["summary"]["harmful_excluded"], 2)
            self.assertEqual(body_both["summary"]["clusters_found"], 1)
        finally:
            srv.shutdown()
            srv.server_close()

    def test_http_post_dream_rejects_non_bool_guardrails(self):
        state = _guardrail_state()
        mem = _FakeMemory(state, bank_id="harbour-notes")
        svc = Service(mem, None)
        srv = Server(("127.0.0.1", 0), make_handler(svc, None))
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            url = f"http://127.0.0.1:{srv.server_address[1]}/dream"
            for field in ("include_superseded", "include_harmful"):
                for bad_value in ("true", 1, 0, None, []):
                    status, err = _post_dream(
                        url,
                        {"bank": "harbour-notes", field: bad_value},
                    )
                    self.assertEqual(status, 400, f"expected 400 for {field}={bad_value!r}")
                    self.assertIn(field, err.get("error", ""))
        finally:
            srv.shutdown()
            srv.server_close()

    def test_service_dream_direct_validation_errors(self):
        state = _guardrail_state()
        mem = _FakeMemory(state, bank_id="harbour-notes")
        svc = Service(mem, None)
        with self.assertRaises(ApiError) as ctx_sup:
            svc.dream({"bank": "harbour-notes", "include_superseded": "yes"})
        self.assertEqual(ctx_sup.exception.status, 400)
        self.assertIn("include_superseded", str(ctx_sup.exception))

        with self.assertRaises(ApiError) as ctx_harm:
            svc.dream({"bank": "harbour-notes", "include_harmful": 0})
        self.assertEqual(ctx_harm.exception.status, 400)
        self.assertIn("include_harmful", str(ctx_harm.exception))


if __name__ == "__main__":
    unittest.main()
