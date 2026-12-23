from __future__ import annotations

import unittest

from prospecta.dream import (  # noqa: E402
    NoteSnapshot,
    plan_dream,
)


class TestDreamAutoRetirePolicy(unittest.TestCase):
    def test_plan_dream_and_apply_belt_and_suspenders(self):
        note = NoteSnapshot(
            bank_id="task-no-retire",
            document_id="99999999-9999-9999-9999-999999999999",
            source="s-harmful",
            content="bad",
            harmful=2,
            verification_status="harmful",
        )
        _, proposals = plan_dream(
            [note],
            bank_id="task-no-retire",
            profile="task_domain",
            profile_config={"auto_retire": False},
            dry_run=False,
        )
        self.assertEqual(len(proposals), 1)
        self.assertFalse(proposals[0].auto_apply_allowed)
        self.assertEqual(proposals[0].blocked_reason, "auto_retire_disabled")

        self.assertFalse(proposals[0].applied)

    def test_review_thresholds_match_libprospecta_core(self):
        from prospecta._core_ffi import load_core_library
        from prospecta.db.queries import REVIEW_HARMFUL_MIN, REVIEW_RECALLED_WITHOUT_USE_MIN

        lib = load_core_library(auto_build=True, verify_abi=True)
        self.assertIsInstance(REVIEW_HARMFUL_MIN, int)
        self.assertIsInstance(REVIEW_RECALLED_WITHOUT_USE_MIN, int)
        self.assertEqual(REVIEW_HARMFUL_MIN, int(lib.prospecta_dream_review_harmful_min()))
        self.assertEqual(
            REVIEW_RECALLED_WITHOUT_USE_MIN,
            int(lib.prospecta_dream_review_recalled_without_use_min()),
        )
        self.assertGreater(REVIEW_HARMFUL_MIN, 0)
        self.assertGreater(REVIEW_RECALLED_WITHOUT_USE_MIN, 0)


if __name__ == "__main__":
    unittest.main()
