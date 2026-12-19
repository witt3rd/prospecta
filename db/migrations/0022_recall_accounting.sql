-- 0022: recall accounting: append-only recall_feedback + per-note note_accounting counters.
-- Additive only: new tables, no populated column dropped, rewritten or retyped; no row deleted.

CREATE TABLE IF NOT EXISTS recall_feedback (
    id              BIGSERIAL PRIMARY KEY,
    bank_id         TEXT NOT NULL REFERENCES banks(bank_id) ON DELETE CASCADE,
    document_id     UUID NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
    signal          TEXT NOT NULL
                    CHECK (signal IN ('considered', 'recalled', 'used', 'harmful', 'verified', 'unverified', 'superseded')),
    context         JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS recall_feedback_bank_doc_time_idx
    ON recall_feedback (bank_id, document_id, created_at DESC);

CREATE INDEX IF NOT EXISTS recall_feedback_bank_time_idx
    ON recall_feedback (bank_id, created_at DESC);

COMMENT ON TABLE recall_feedback IS
    'Append-only ledger of per-note recall and verification feedback signals.';

CREATE TABLE IF NOT EXISTS note_accounting (
    bank_id             TEXT NOT NULL REFERENCES banks(bank_id) ON DELETE CASCADE,
    document_id         UUID NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
    considered          INTEGER NOT NULL DEFAULT 0 CHECK (considered >= 0),
    recalled            INTEGER NOT NULL DEFAULT 0 CHECK (recalled >= 0),
    used                INTEGER NOT NULL DEFAULT 0 CHECK (used >= 0),
    harmful             INTEGER NOT NULL DEFAULT 0 CHECK (harmful >= 0),
    verification_status TEXT NOT NULL DEFAULT 'unverified'
                        CHECK (verification_status IN ('unverified', 'verified', 'harmful', 'superseded')),
    last_feedback_at    TIMESTAMPTZ,
    PRIMARY KEY (bank_id, document_id)
);

CREATE INDEX IF NOT EXISTS note_accounting_bank_status_idx
    ON note_accounting (bank_id, verification_status, harmful DESC, recalled DESC);

COMMENT ON TABLE note_accounting IS
    'Per-note recall accounting counters and evidence-gated verification status.';
