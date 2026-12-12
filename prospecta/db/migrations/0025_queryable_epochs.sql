-- 0025_queryable_epochs.sql
-- Product-agnostic Queryable Memory Phase 1:
-- 1. Append-only skeletal_epochs table storing deterministic SkeletalEpoch projections
--    with lossless byte-range escape pointers (raw wire.jsonl stays outside Postgres)
--    and standard 0024 ACL/provenance columns.
-- 2. Nullable lineage coordinates on memory_items linking coarse recall to epochs.

CREATE TABLE IF NOT EXISTS skeletal_epochs (
    bank_id TEXT NOT NULL REFERENCES banks(bank_id) ON DELETE CASCADE,
    agent_id TEXT NOT NULL,
    session_id TEXT NOT NULL,
    epoch_seq INT NOT NULL CHECK (epoch_seq >= 0),
    skeletal_text TEXT NOT NULL,
    token_estimate INT NOT NULL CHECK (token_estimate >= 0),
    escape_pointers JSONB NOT NULL DEFAULT '[]'::jsonb,
    raw_wire_uri TEXT,
    content_sha256 TEXT NOT NULL,
    visibility_scope TEXT NOT NULL DEFAULT 'shared'
        CHECK (visibility_scope IN ('confined', 'scoped', 'shared')),
    acl_principals TEXT[] NOT NULL DEFAULT '{}',
    scope_id TEXT,
    standing TEXT NOT NULL DEFAULT 'active'
        CHECK (standing IN ('active', 'disputed', 'retracted')),
    provenance_refs JSONB NOT NULL DEFAULT '[]'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (bank_id, agent_id, session_id, epoch_seq)
);

CREATE INDEX IF NOT EXISTS idx_skeletal_epochs_acl_standing
    ON skeletal_epochs (bank_id, standing, visibility_scope);

ALTER TABLE memory_items
    ADD COLUMN IF NOT EXISTS agent_id TEXT,
    ADD COLUMN IF NOT EXISTS session_id TEXT,
    ADD COLUMN IF NOT EXISTS epoch_seq INT,
    ADD COLUMN IF NOT EXISTS turn_range INT4RANGE;

CREATE INDEX IF NOT EXISTS idx_memory_items_lineage
    ON memory_items (bank_id, agent_id, session_id, epoch_seq)
    WHERE session_id IS NOT NULL;
