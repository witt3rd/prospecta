"""HTTP POST /dream parameter tests (`as_of_date`, `promote_used_min`).

Covers:
  - `as_of_date` (ISO YYYY-MM-DD) forwarded to `run_dream`, controlling deterministic
    windowed / retention dreaming passes
  - `as_of_date` omitted defaults to None (uses today's date)
  - invalid `as_of_date` values (non-str, bad format, invalid calendar date, empty) rejected with HTTP 400
  - `promote_used_min` (int >= 1, default 1) forwarded to `run_dream`, gating
    `promote_from_staging` proposals on unverified staging notes
  - invalid `promote_used_min` values (bool, float, str, <= 0, None, list) rejected with HTTP 400
  - direct `Service.dream` validation raises `ApiError(400, ...)` for invalid inputs

Uses unittest + invented examples only (pytest-compatible).
"""
from __future__ import annotations

import json
import sys
import threading
import types
import unittest
import urllib.error
import urllib.request


def _ensure_service_importable():
    """Allow importing prospecta.service in minimal environments without optional DB deps."""
    try:
        import prospecta.service  # noqa: F401
        return
    except ModuleNotFoundError:
        pass

    if "psycopg" not in sys.modules:
        psycopg_stub = types.ModuleType("psycopg")
        psycopg_stub.connect = lambda *a, **kw: None
        psycopg_stub.Connection = object
        psycopg_stub.Cursor = object
        sys.modules["psycopg"] = psycopg_stub
    if "psycopg_pool" not in sys.modules:
        pool_stub = types.ModuleType("psycopg_pool")
        pool_stub.ConnectionPool = object
        sys.modules["psycopg_pool"] = pool_stub
    if "pgvector" not in sys.modules:
        pgv_stub = types.ModuleType("pgvector")
        pgv_psycopg = types.ModuleType("pgvector.psycopg")
        pgv_psycopg.register_vector = lambda *a, **kw: None
        pgv_stub.psycopg = pgv_psycopg
        sys.modules["pgvector"] = pgv_stub
        sys.modules["pgvector.psycopg"] = pgv_psycopg
    if "yaml" not in sys.modules:
        yaml_stub = types.ModuleType("yaml")
        yaml_stub.safe_load = lambda s: {}
        sys.modules["yaml"] = yaml_stub
    if "litellm" not in sys.modules:
        litellm_stub = types.ModuleType("litellm")
        sys.modules["litellm"] = litellm_stub
    if "jinja2" not in sys.modules:
        jinja2_stub = types.ModuleType("jinja2")
        jinja2_stub.Environment = object
        jinja2_stub.FileSystemLoader = object
        sys.modules["jinja2"] = jinja2_stub


_ensure_service_importable()

from prospecta.service import ApiError, Server, Service, make_handler  # noqa: E402
from tests.test_dream import _FakeMemory  # noqa: E402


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
        with e:
            return e.code, json.loads(e.read().decode("utf-8"))


def _params_state() -> dict:
    return {
        "banks": {
            "harbour-notes": {
                "profile": "task_domain",
                "embedding_dim": 4,
                "profile_config": {"window": 7},
            },
            "inbox-staging": {
                "profile": "staging",
                "embedding_dim": 4,
                "profile_config": {"promote_to": "harbour-notes"},
            },
        },
        "documents": [
            {
                "id": "11111111-1111-1111-1111-111111111111",
                "bank_id": "harbour-notes",
                "source": "harbour/recent-a.md",
                "original_text": "Cabinet 7 relay R-220 passed inspection on April 12.",
                "metadata": {"created_on": "2026-04-12"},
                "embedding": "[1.0, 0.0, 0.0, 0.0]",
                "exact_tsv": "'cabinet':1 '7':2 'relay':3 'r-220':4",
            },
            {
                "id": "22222222-2222-2222-2222-222222222222",
                "bank_id": "harbour-notes",
                "source": "harbour/recent-b.md",
                "original_text": "Cabinet 7 relay R-220 passed inspection on April 12 (copy).",
                "metadata": {"created_on": "2026-04-12"},
                "embedding": "[0.99, 0.05, 0.0, 0.0]",
                "exact_tsv": "'cabinet':1 '7':2 'relay':3 'r-220':4",
            },
            {
                "id": "33333333-3333-3333-3333-333333333333",
                "bank_id": "inbox-staging",
                "source": "staging/used-twice.md",
                "original_text": "Use R-220 24V relay as the replacement for cabinet 7.",
                "metadata": {"created_on": "2026-04-12"},
                "embedding": "[0.0, 0.7, 0.7, 0.0]",
                "exact_tsv": "'r-220':2 '24v':3 'relay':4 'cabinet':9",
            },
            {
                "id": "44444444-4444-4444-4444-444444444444",
                "bank_id": "inbox-staging",
                "source": "staging/used-once.md",
                "original_text": "Check breaker panel B before resetting cabinet 9.",
                "metadata": {"created_on": "2026-04-12"},
                "embedding": "[0.0, 0.0, 1.0, 0.0]",
                "exact_tsv": "'breaker':2 'panel':3 'cabinet':7",
            },
        ],
        "accounting": {
            ("harbour-notes", "11111111-1111-1111-1111-111111111111"): {
                "considered": 5,
                "recalled": 4,
                "used": 3,
                "harmful": 0,
                "verification_status": "verified",
            },
            ("harbour-notes", "22222222-2222-2222-2222-222222222222"): {
                "considered": 2,
                "recalled": 1,
                "used": 0,
                "harmful": 0,
                "verification_status": "unverified",
            },
            ("inbox-staging", "33333333-3333-3333-3333-333333333333"): {
                "considered": 4,
                "recalled": 3,
                "used": 2,
                "harmful": 0,
                "verification_status": "unverified",
            },
            ("inbox-staging", "44444444-4444-4444-4444-444444444444"): {
                "considered": 2,
                "recalled": 1,
                "used": 1,
                "harmful": 0,
                "verification_status": "unverified",
            },
        },
        "feedback": [],
    }


class TestServiceDreamParams(unittest.TestCase):
    def test_http_post_dream_as_of_date_controls_window(self):
        state = _params_state()
        mem = _FakeMemory(state, bank_id="harbour-notes")
        svc = Service(mem, None)
        srv = Server(("127.0.0.1", 0), make_handler(svc, None))
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            url = f"http://127.0.0.1:{srv.server_address[1]}/dream"

            # Within 7-day window of 2026-04-15 (notes dated 2026-04-12 -> age 3 <= 7)
            status_in, body_in = _post_dream(
                url,
                {"bank": "harbour-notes", "as_of_date": "2026-04-15"},
            )
            self.assertEqual(status_in, 200)
            self.assertEqual(body_in["summary"]["clusters_found"], 1)
            self.assertEqual(body_in["summary"]["merge"], 1)

            # Outside 7-day window of 2026-05-01 (notes dated 2026-04-12 -> age 19 > 7)
            status_out, body_out = _post_dream(
                url,
                {"bank": "harbour-notes", "as_of_date": "2026-05-01"},
            )
            self.assertEqual(status_out, 200)
            self.assertEqual(body_out["summary"]["clusters_found"], 0)
            self.assertEqual(body_out["summary"]["merge"], 0)
        finally:
            srv.shutdown()
            srv.server_close()

    def test_http_post_dream_promote_used_min_gates_promotion(self):
        state = _params_state()
        mem = _FakeMemory(state, bank_id="inbox-staging")
        svc = Service(mem, None)
        srv = Server(("127.0.0.1", 0), make_handler(svc, None))
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            url = f"http://127.0.0.1:{srv.server_address[1]}/dream"

            # Default promote_used_min=1 promotes both used=2 and used=1 notes
            status_def, body_def = _post_dream(url, {"bank": "inbox-staging"})
            self.assertEqual(status_def, 200)
            self.assertEqual(body_def["summary"]["promote_from_staging"], 2)

            # promote_used_min=2 promotes only the used=2 note
            status_2, body_2 = _post_dream(
                url,
                {"bank": "inbox-staging", "promote_used_min": 2},
            )
            self.assertEqual(status_2, 200)
            self.assertEqual(body_2["summary"]["promote_from_staging"], 1)
            self.assertEqual(
                body_2["proposals"][0]["provenance"]["source_document_ids"],
                ["33333333-3333-3333-3333-333333333333"],
            )

            # promote_used_min=3 promotes neither
            status_3, body_3 = _post_dream(
                url,
                {"bank": "inbox-staging", "promote_used_min": 3},
            )
            self.assertEqual(status_3, 200)
            self.assertEqual(body_3["summary"]["promote_from_staging"], 0)
        finally:
            srv.shutdown()
            srv.server_close()

    def test_http_post_dream_rejects_invalid_as_of_date_and_promote_used_min(self):
        state = _params_state()
        mem = _FakeMemory(state, bank_id="harbour-notes")
        svc = Service(mem, None)
        srv = Server(("127.0.0.1", 0), make_handler(svc, None))
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            url = f"http://127.0.0.1:{srv.server_address[1]}/dream"
            for bad_date in ("", "2026-02-30", "04/15/2026", "not-a-date", 20260415, True, []):
                status, err = _post_dream(
                    url,
                    {"bank": "harbour-notes", "as_of_date": bad_date},
                )
                self.assertEqual(status, 400, f"expected 400 for as_of_date={bad_date!r}")
                self.assertIn("as_of_date", err.get("error", ""))

            for bad_min in (0, -1, True, False, 1.5, "2", []):
                status, err = _post_dream(
                    url,
                    {"bank": "harbour-notes", "promote_used_min": bad_min},
                )
                self.assertEqual(status, 400, f"expected 400 for promote_used_min={bad_min!r}")
                self.assertIn("promote_used_min", err.get("error", ""))
        finally:
            srv.shutdown()
            srv.server_close()

    def test_service_dream_direct_validation_and_forwarding(self):
        state = _params_state()
        mem = _FakeMemory(state, bank_id="harbour-notes")
        svc = Service(mem, None)

        with self.assertRaises(ApiError) as ctx_date:
            svc.dream({"bank": "harbour-notes", "as_of_date": "2026-13-01"})
        self.assertEqual(ctx_date.exception.status, 400)
        self.assertIn("as_of_date", str(ctx_date.exception))

        with self.assertRaises(ApiError) as ctx_min:
            svc.dream({"bank": "harbour-notes", "promote_used_min": 0})
        self.assertEqual(ctx_min.exception.status, 400)
        self.assertIn("promote_used_min", str(ctx_min.exception))

        with self.assertRaises(ApiError) as ctx_bool:
            svc.dream({"bank": "harbour-notes", "promote_used_min": True})
        self.assertEqual(ctx_bool.exception.status, 400)
        self.assertIn("promote_used_min", str(ctx_bool.exception))

        res = svc.dream(
            {
                "bank": "harbour-notes",
                "as_of_date": "2026-04-15",
                "promote_used_min": 2,
            }
        )
        self.assertEqual(res["status"], "ok")
        self.assertEqual(res["summary"]["clusters_found"], 1)


if __name__ == "__main__":
    unittest.main()
