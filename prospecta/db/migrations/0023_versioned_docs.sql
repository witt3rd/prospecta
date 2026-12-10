-- 0023: versioned context documents (doc_heads, document_revisions) and scoped content_hash.
-- Additive tables + constraint update on documents:
--   * Replace unconditional UNIQUE (bank_id, content_hash) on documents with a partial
--     unique index scoped to non-versioned documents (versioned = FALSE), and add
--     documents.versioned BOOLEAN NOT NULL DEFAULT FALSE so versioned context documents
--     can share identical content across distinct (bank_id, source) paths without
--     colliding on content_hash, while non-versioned retain/index flows keep their
--     existing (bank_id, content_hash) uniqueness semantics.
--   * doc_heads: O(1) HEAD state per (bank_id, source), holding current revision,
--     content_hash, size_bytes, updated_at, and document_id.
--   * document_revisions: append-only reverse-delta revision history per (bank_id, source, rev),
--     storing unified/line-level reverse deltas from rev -> rev-1 (empty/NULL at HEAD or
--     base) and content_sha256 for full reconstruction verification.

ALTER TABLE documents
    ADD COLUMN IF NOT EXISTS versioned BOOLEAN NOT NULL DEFAULT FALSE;

COMMENT ON COLUMN documents.versioned IS
    'TRUE for versioned context documents managed via doc_heads/document_revisions; FALSE for unversioned retain/index documents.';

ALTER TABLE documents
    DROP CONSTRAINT IF EXISTS documents_bank_id_content_hash_key;

DROP INDEX IF EXISTS documents_bank_id_content_hash_key;

CREATE UNIQUE INDEX IF NOT EXISTS documents_bank_unversioned_content_hash_uidx
    ON documents (bank_id, content_hash)
    WHERE versioned = FALSE;

CREATE UNIQUE INDEX IF NOT EXISTS documents_bank_versioned_source_uidx
    ON documents (bank_id, source)
    WHERE versioned = TRUE;

CREATE TABLE IF NOT EXISTS doc_heads (
    bank_id       TEXT NOT NULL REFERENCES banks(bank_id) ON DELETE CASCADE,
    source        TEXT NOT NULL,
    document_id   UUID NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
    head_rev      INTEGER NOT NULL CHECK (head_rev >= 1),
    content_hash  TEXT NOT NULL,
    size_bytes    INTEGER NOT NULL CHECK (size_bytes >= 0),
    metadata      JSONB NOT NULL DEFAULT '{}'::jsonb,
    tags          TEXT[] NOT NULL DEFAULT ARRAY[]::TEXT[],
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (bank_id, source)
);

CREATE INDEX IF NOT EXISTS doc_heads_bank_updated_idx
    ON doc_heads (bank_id, updated_at DESC);

CREATE INDEX IF NOT EXISTS doc_heads_document_idx
    ON doc_heads (document_id);

COMMENT ON TABLE doc_heads IS
    'O(1) HEAD pointer and metadata for versioned context documents per (bank_id, source).';

CREATE TABLE IF NOT EXISTS document_revisions (
    bank_id         TEXT NOT NULL,
    source          TEXT NOT NULL,
    rev             INTEGER NOT NULL CHECK (rev >= 1),
    document_id     UUID NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
    content_sha256  TEXT NOT NULL,
    size_bytes      INTEGER NOT NULL CHECK (size_bytes >= 0),
    reverse_delta   TEXT NOT NULL DEFAULT '',
    author          TEXT,
    message         TEXT,
    metadata        JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (bank_id, source, rev),
    FOREIGN KEY (bank_id, source) REFERENCES doc_heads(bank_id, source) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS document_revisions_bank_source_rev_desc_idx
    ON document_revisions (bank_id, source, rev DESC);

CREATE INDEX IF NOT EXISTS document_revisions_document_idx
    ON document_revisions (document_id);

COMMENT ON TABLE document_revisions IS
    'Append-only reverse-delta revision log for versioned context documents. Each row rev stores the reverse delta to reconstruct rev from rev+1 (or empty at HEAD).';
