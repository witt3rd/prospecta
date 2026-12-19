-- No existing document is scheduled by this migration. Only changed async
-- writes create work. The queue holds identity, never a second copy of text.
CREATE TABLE doc_index_jobs (
    bank_id text NOT NULL,
    source text NOT NULL,
    ticket uuid NOT NULL DEFAULT gen_random_uuid(),
    document_id uuid NOT NULL,
    rev integer NOT NULL CHECK (rev > 0),
    digest text NOT NULL,
    embedding_dim integer NOT NULL,
    embedding_model_id text,
    provider_model text NOT NULL,
    available_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    failures bigint NOT NULL DEFAULT 0,
    PRIMARY KEY (bank_id, source),
    FOREIGN KEY (bank_id, source) REFERENCES doc_heads(bank_id, source) ON DELETE CASCADE
);
CREATE INDEX doc_index_jobs_ready ON doc_index_jobs (available_at, ticket);
