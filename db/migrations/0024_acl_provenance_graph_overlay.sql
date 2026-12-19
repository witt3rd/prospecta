-- 0024_acl_provenance_graph_overlay.sql
-- Product-agnostic extensions:
-- 1. Grant-scoped ACL visibility columns (visibility_scope, acl_principals, scope_id)
-- 2. Provenance chains & non-destructive soft-retraction (standing, provenance_refs, retracted_sources)
-- 3. Typed knowledge-graph ACL/provenance support on memory_entities & memory_links
-- 4. Copy-on-write doc_heads overlay metadata & watermarked cross-bank dream rollups

ALTER TABLE documents
    ADD COLUMN IF NOT EXISTS visibility_scope TEXT NOT NULL DEFAULT 'shared'
        CHECK (visibility_scope IN ('confined', 'scoped', 'shared')),
    ADD COLUMN IF NOT EXISTS acl_principals TEXT[] NOT NULL DEFAULT '{}',
    ADD COLUMN IF NOT EXISTS scope_id TEXT,
    ADD COLUMN IF NOT EXISTS standing TEXT NOT NULL DEFAULT 'active'
        CHECK (standing IN ('active', 'disputed', 'retracted')),
    ADD COLUMN IF NOT EXISTS provenance_refs JSONB NOT NULL DEFAULT '[]'::jsonb;

ALTER TABLE memory_items
    ADD COLUMN IF NOT EXISTS visibility_scope TEXT NOT NULL DEFAULT 'shared'
        CHECK (visibility_scope IN ('confined', 'scoped', 'shared')),
    ADD COLUMN IF NOT EXISTS acl_principals TEXT[] NOT NULL DEFAULT '{}',
    ADD COLUMN IF NOT EXISTS scope_id TEXT,
    ADD COLUMN IF NOT EXISTS standing TEXT NOT NULL DEFAULT 'active'
        CHECK (standing IN ('active', 'disputed', 'retracted')),
    ADD COLUMN IF NOT EXISTS provenance_refs JSONB NOT NULL DEFAULT '[]'::jsonb;

ALTER TABLE memory_entities
    ADD COLUMN IF NOT EXISTS visibility_scope TEXT NOT NULL DEFAULT 'shared'
        CHECK (visibility_scope IN ('confined', 'scoped', 'shared')),
    ADD COLUMN IF NOT EXISTS acl_principals TEXT[] NOT NULL DEFAULT '{}',
    ADD COLUMN IF NOT EXISTS scope_id TEXT,
    ADD COLUMN IF NOT EXISTS standing TEXT NOT NULL DEFAULT 'active'
        CHECK (standing IN ('active', 'disputed', 'retracted')),
    ADD COLUMN IF NOT EXISTS provenance_refs JSONB NOT NULL DEFAULT '[]'::jsonb;

ALTER TABLE memory_links
    ADD COLUMN IF NOT EXISTS visibility_scope TEXT NOT NULL DEFAULT 'shared'
        CHECK (visibility_scope IN ('confined', 'scoped', 'shared')),
    ADD COLUMN IF NOT EXISTS acl_principals TEXT[] NOT NULL DEFAULT '{}',
    ADD COLUMN IF NOT EXISTS scope_id TEXT,
    ADD COLUMN IF NOT EXISTS standing TEXT NOT NULL DEFAULT 'active'
        CHECK (standing IN ('active', 'disputed', 'retracted')),
    ADD COLUMN IF NOT EXISTS provenance_refs JSONB NOT NULL DEFAULT '[]'::jsonb;

CREATE TABLE IF NOT EXISTS retracted_sources (
    bank_id TEXT NOT NULL REFERENCES banks(bank_id) ON DELETE CASCADE,
    source_key TEXT NOT NULL,
    retracted_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    reason TEXT,
    PRIMARY KEY (bank_id, source_key)
);

ALTER TABLE doc_heads
    ADD COLUMN IF NOT EXISTS overlay_of_bank_id TEXT,
    ADD COLUMN IF NOT EXISTS overlay_of_path TEXT,
    ADD COLUMN IF NOT EXISTS promotion_attestation JSONB;

CREATE TABLE IF NOT EXISTS dream_watermarks (
    bank_id TEXT NOT NULL REFERENCES banks(bank_id) ON DELETE CASCADE,
    source_bank_id TEXT NOT NULL,
    watermark_seq BIGINT NOT NULL DEFAULT 0,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (bank_id, source_bank_id)
);

CREATE INDEX IF NOT EXISTS idx_documents_acl_standing
    ON documents (bank_id, standing, visibility_scope);

CREATE INDEX IF NOT EXISTS idx_memory_items_acl_standing
    ON memory_items (bank_id, standing, visibility_scope);

CREATE INDEX IF NOT EXISTS idx_memory_entities_acl_standing
    ON memory_entities (bank_id, standing, visibility_scope);

CREATE INDEX IF NOT EXISTS idx_memory_links_acl_standing
    ON memory_links (bank_id, standing, visibility_scope);

CREATE TABLE IF NOT EXISTS entity_links (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    bank_id TEXT NOT NULL REFERENCES banks(bank_id) ON DELETE CASCADE,
    src_entity_id UUID NOT NULL REFERENCES memory_entities(id) ON DELETE CASCADE,
    dst_entity_id UUID NOT NULL REFERENCES memory_entities(id) ON DELETE CASCADE,
    relation TEXT NOT NULL,
    visibility_scope TEXT NOT NULL DEFAULT 'shared'
        CHECK (visibility_scope IN ('confined', 'scoped', 'shared')),
    acl_principals TEXT[] NOT NULL DEFAULT '{}',
    scope_id TEXT,
    standing TEXT NOT NULL DEFAULT 'active'
        CHECK (standing IN ('active', 'disputed', 'retracted')),
    provenance_refs JSONB NOT NULL DEFAULT '[]'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_entity_links_acl_standing
    ON entity_links (bank_id, standing, visibility_scope);
