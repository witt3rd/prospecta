"""Unit tests for Service.dream, Service.accounting, and Service.set_bank_profile
delegating to Memory helpers (Memory.dream, Memory.recall_accounting, Memory.bank_profile /
Memory.set_profile_config).

Offline unit tests (Tier 1, no Postgres required) using unittest + in-memory fakes.
Invented examples only.
"""
from __future__ import annotations

import datetime
import sys
import types
import unittest
from contextlib import contextmanager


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


_ensure_service_importable()

from prospecta.bank_defaults import effective_profile_config, validate_bank_profile, validate_profile_config  # noqa: E402
from prospecta.db.queries import validate_bank_id  # noqa: E402
from prospecta.dream import DreamReport  # noqa: E402
from prospecta.service import ApiError, Service  # noqa: E402


class _BankLookupOnlyPool:
    """Pool that allows SELECT_BANK (used by _bank / final _bank_dict) but forbids raw
    dream / accounting / profile SQL that should be handled by Memory helpers."""

    def __init__(self, rows: dict[str, tuple], *, allow_select_bank: bool = True):
        self._rows = rows
        self._allow_select_bank = allow_select_bank

    @contextmanager
    def connection(self):
        rows = self._rows
        allow_select = self._allow_select_bank

        class _Cursor:
            def __init__(self):
                self._one = None

            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

            def execute(self, sql, params=None):
                s = " ".join(sql.split()).lower()
                if allow_select and "from banks where bank_id =" in s:
                    key = params["bank_id"] if isinstance(params, dict) else params[0]
                    self._one = rows.get(key)
                    return
                raise AssertionError(f"Service should delegate to Memory helper instead of SQL: {sql}")

            def fetchone(self):
                return self._one

        class _Conn:
            def cursor(self):
                return _Cursor()

            def commit(self):
                pass

            def rollback(self):
                pass

        yield _Conn()


class _DelegatingMemory:
    @property
    def default_bank_id(self) -> str:
        return self._default_bank_id

    def __init__(self, initial: dict[str, tuple[str, dict]] | None = None):
        self._default_bank_id = "harbour-main"
        self._shadow_bank_id = None
        self._shadow_embed = None
        self._embed = lambda texts: [[0.0] * 4 for _ in texts]
        now = datetime.datetime(2026, 2, 1, tzinfo=datetime.timezone.utc)
        self.rows: dict[str, tuple] = {}
        for bid, (profile, cfg) in (
            initial or {"harbour-main": ("task_domain", {"window": 7}), "harbour-ops": ("lived_experience", {})}
        ).items():
            self.rows[bid] = (bid, 4, None, None, None, now, now, profile, dict(cfg))
        self._pool = _BankLookupOnlyPool(self.rows)

        self.dream_calls: list[dict] = []
        self.accounting_calls: list[dict] = []
        self.bank_profile_calls: list[str | None] = []
        self.set_profile_calls: list[tuple[dict, str | None, str | None]] = []

        self.dream_error: Exception | None = None
        self.accounting_error: Exception | None = None

    def dream(
        self,
        bank_id: str | None = None,
        *,
        target_bank_id: str | None = None,
        dry_run: bool = True,
        cosine_threshold: float = 0.90,
        jaccard_threshold: float = 0.85,
        promote_used_min: int = 1,
        limit: int = 500,
        include_superseded: bool = False,
        include_harmful: bool = True,
        as_of_date=None,
    ):
        self.dream_calls.append({
            "bank_id": bank_id,
            "target_bank_id": target_bank_id,
            "dry_run": dry_run,
            "cosine_threshold": cosine_threshold,
            "jaccard_threshold": jaccard_threshold,
            "promote_used_min": promote_used_min,
            "limit": limit,
            "include_superseded": include_superseded,
            "include_harmful": include_harmful,
            "as_of_date": as_of_date,
        })
        if self.dream_error is not None:
            raise self.dream_error
        target = bank_id or self.default_bank_id
        profile = self.rows[target][7] if target in self.rows else "task_domain"
        return DreamReport(
            bank_id=target,
            profile=profile,
            target_bank_id=target_bank_id,
            dry_run=dry_run,
            notes_scanned=0,
            clusters_found=0,
            proposals=[],
            include_superseded=include_superseded,
            include_harmful=include_harmful,
        )

    def recall_accounting(
        self,
        bank_id: str | None = None,
        *,
        review_limit: int = 50,
        all_banks: bool = False,
    ) -> dict:
        self.accounting_calls.append({
            "bank_id": bank_id,
            "review_limit": review_limit,
            "all_banks": all_banks,
        })
        if self.accounting_error is not None:
            raise self.accounting_error
        return {
            "bank_id": None if all_banks else (bank_id or self.default_bank_id),
            "totals": {"considered": 10, "recalled": 6, "used": 4, "harmful": 1},
            "review_candidates": [],
        }

    def bank_profile(self, bank_id: str | None = None) -> dict:
        self.bank_profile_calls.append(bank_id)
        target = self.default_bank_id if bank_id is None else bank_id
        validate_bank_id(target)
        if target not in self.rows:
            raise ValueError(f"No such bank: {target!r}")
        row = self.rows[target]
        profile = row[7]
        cfg = dict(row[8])
        return {
            "bank_id": target,
            "profile": profile,
            "profile_config": cfg,
            "effective_profile_config": effective_profile_config(profile, cfg),
        }

    def set_profile_config(
        self,
        config: dict,
        bank_id: str | None = None,
        *,
        profile: str | None = None,
    ) -> None:
        self.set_profile_calls.append((dict(config), bank_id, profile))
        target = bank_id or self.default_bank_id
        if target not in self.rows:
            raise ValueError(f"No such bank: {target!r}")
        row = self.rows[target]
        eff_profile = profile if profile is not None else row[7]
        if profile is not None:
            validate_bank_profile(profile)
        validated = validate_profile_config(config, profile=eff_profile)
        now = datetime.datetime(2026, 2, 2, tzinfo=datetime.timezone.utc)
        self.rows[target] = (
            row[0], row[1], row[2], row[3], row[4], row[5], now, eff_profile, validated
        )


class TestServiceDreamDelegation(unittest.TestCase):
    def test_dream_delegates_to_memory_dream_with_all_options(self):
        mem = _DelegatingMemory()
        svc = Service(mem, None)

        res = svc.dream({
            "bank": "harbour-ops",
            "target_bank": "harbour-main",
            "dry_run": False,
            "cosine_threshold": 0.92,
            "jaccard_threshold": 0.80,
            "promote_used_min": 3,
            "limit": 120,
            "include_superseded": True,
            "include_harmful": False,
            "as_of_date": "2026-04-15",
        })

        self.assertEqual(res["status"], "ok")
        self.assertEqual(res["bank_id"], "harbour-ops")
        self.assertEqual(len(mem.dream_calls), 1)
        call = mem.dream_calls[0]
        self.assertEqual(call["bank_id"], "harbour-ops")
        self.assertEqual(call["target_bank_id"], "harbour-main")
        self.assertFalse(call["dry_run"])
        self.assertAlmostEqual(call["cosine_threshold"], 0.92)
        self.assertAlmostEqual(call["jaccard_threshold"], 0.80)
        self.assertEqual(call["promote_used_min"], 3)
        self.assertEqual(call["limit"], 120)
        self.assertTrue(call["include_superseded"])
        self.assertFalse(call["include_harmful"])
        self.assertEqual(call["as_of_date"], datetime.date(2026, 4, 15))

    def test_dream_maps_memory_errors_to_api_errors(self):
        mem = _DelegatingMemory()
        svc = Service(mem, None)

        mem.dream_error = ValueError("target_bank_id must differ from bank_id")
        with self.assertRaises(ApiError) as ctx_val:
            svc.dream({"target_bank": "harbour-main"})
        self.assertEqual(ctx_val.exception.status, 400)
        self.assertIn("target_bank_id", str(ctx_val.exception))

        mem.dream_error = RuntimeError("Memory.dream promotion requires an `embed` callable")
        with self.assertRaises(ApiError) as ctx_rt:
            svc.dream({})
        self.assertEqual(ctx_rt.exception.status, 503)
        self.assertIn("embed", str(ctx_rt.exception))


class TestServiceAccountingDelegation(unittest.TestCase):
    def test_accounting_delegates_all_banks_and_single_bank(self):
        mem = _DelegatingMemory()
        svc = Service(mem, None)

        all_res = svc.accounting(bank=None, limit=25)
        self.assertEqual(all_res["status"], "ok")
        self.assertIsNone(all_res["accounting"]["bank_id"])
        self.assertEqual(mem.accounting_calls[-1], {
            "bank_id": None,
            "review_limit": 25,
            "all_banks": True,
        })

        one_res = svc.accounting(bank="harbour-ops", limit=10)
        self.assertEqual(one_res["status"], "ok")
        self.assertEqual(one_res["accounting"]["bank_id"], "harbour-ops")
        self.assertEqual(mem.accounting_calls[-1], {
            "bank_id": "harbour-ops",
            "review_limit": 10,
            "all_banks": False,
        })

    def test_accounting_maps_value_error_to_400(self):
        mem = _DelegatingMemory()
        mem.accounting_error = ValueError("review_limit must be an integer 1..500")
        svc = Service(mem, None)
        with self.assertRaises(ApiError) as ctx:
            svc.accounting(bank=None, limit=50)
        self.assertEqual(ctx.exception.status, 400)


class TestServiceSetBankProfileDelegation(unittest.TestCase):
    def test_set_bank_profile_profile_only_delegates_to_bank_profile_and_set_profile_config(self):
        mem = _DelegatingMemory()
        svc = Service(mem, None)

        out = svc.set_bank_profile({"bank": "harbour-main", "profile": "staging"})
        self.assertEqual(out["bank"]["bank_id"], "harbour-main")
        self.assertEqual(out["bank"]["profile"], "staging")
        self.assertEqual(out["bank"]["profile_config"], {"window": 7})
        self.assertEqual(mem.bank_profile_calls, ["harbour-main"])
        self.assertEqual(mem.set_profile_calls, [({"window": 7}, "harbour-main", "staging")])

    def test_set_bank_profile_missing_bank_raises_404_via_bank_profile(self):
        mem = _DelegatingMemory()
        svc = Service(mem, None)

        with self.assertRaises(ApiError) as ctx:
            svc.set_bank_profile({"bank": "unknown-bank", "profile": "task_domain"})
        self.assertEqual(ctx.exception.status, 404)
        self.assertEqual(mem.bank_profile_calls, ["unknown-bank"])
        self.assertEqual(mem.set_profile_calls, [])

    def test_set_bank_profile_config_only_skips_prelookup_and_delegates(self):
        mem = _DelegatingMemory()
        svc = Service(mem, None)

        out = svc.set_bank_profile({"bank": "harbour-ops", "profile_config": {"auto_retire": False}})
        self.assertEqual(out["bank"]["bank_id"], "harbour-ops")
        self.assertEqual(out["bank"]["profile"], "lived_experience")
        self.assertEqual(out["bank"]["profile_config"], {"auto_retire": False})
        self.assertEqual(mem.bank_profile_calls, [])
        self.assertEqual(mem.set_profile_calls, [({"auto_retire": False}, "harbour-ops", None)])


if __name__ == "__main__":
    unittest.main()
