-- 0026_ghost_probe_trace.sql
-- Product-agnostic Queryable Memory Phase 2:
-- Observability trace table for Ghost Probe runs (Approaches A / B / C, P19).

CREATE TABLE IF NOT EXISTS ghost_probe_runs (
    run_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    bank_id TEXT NOT NULL REFERENCES banks(bank_id) ON DELETE CASCADE,
    engine TEXT NOT NULL CHECK (engine IN ('A', 'B', 'C')),
    candidate_count INT NOT NULL CHECK (candidate_count >= 0),
    escalated_count INT NOT NULL CHECK (escalated_count >= 0),
    escalation_reasons JSONB NOT NULL DEFAULT '[]'::jsonb,
    decision_ms INT NOT NULL DEFAULT 0 CHECK (decision_ms >= 0),
    witness_ms INT NOT NULL DEFAULT 0 CHECK (witness_ms >= 0),
    degraded BOOLEAN NOT NULL DEFAULT false,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_ghost_probe_runs_bank_created
    ON ghost_probe_runs (bank_id, created_at DESC);
