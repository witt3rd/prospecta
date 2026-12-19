CREATE EXTENSION IF NOT EXISTS vector;
CREATE TABLE alembic_version (version_num varchar PRIMARY KEY);
CREATE TABLE banks (bank_id text PRIMARY KEY, name text, disposition jsonb NOT NULL DEFAULT '{}',
  created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
  mission text, last_consolidated_at timestamptz, mission_changed_at timestamptz,
  config jsonb NOT NULL DEFAULT '{}', internal_id uuid NOT NULL DEFAULT gen_random_uuid());
CREATE TABLE documents (id text NOT NULL, bank_id text NOT NULL, original_text text, content_hash text,
  created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
  retain_params jsonb, tags varchar[] NOT NULL DEFAULT '{}', file_storage_key text,
  file_original_name text, file_content_type text, PRIMARY KEY (id, bank_id));
CREATE TABLE chunks (chunk_id text PRIMARY KEY, document_id text NOT NULL, bank_id text NOT NULL,
  chunk_index int NOT NULL, chunk_text text NOT NULL, created_at timestamptz NOT NULL DEFAULT now(),
  content_hash text);
CREATE TABLE memory_units (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), bank_id text NOT NULL,
  document_id text, text text NOT NULL, embedding vector, context text, event_date timestamptz,
  occurred_start timestamptz, occurred_end timestamptz, mentioned_at timestamptz,
  fact_type text NOT NULL DEFAULT 'world', metadata jsonb NOT NULL DEFAULT '{}',
  created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
  chunk_id text, tags varchar[] NOT NULL DEFAULT '{}', proof_count int DEFAULT 1,
  source_memory_ids uuid[] DEFAULT '{}', consolidated_at timestamptz, observation_scopes jsonb,
  text_signals text, search_vector tsvector, consolidation_failed_at timestamptz, edited_at timestamptz);
CREATE TABLE entities (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), canonical_name text NOT NULL,
  bank_id text NOT NULL, metadata jsonb NOT NULL DEFAULT '{}', first_seen timestamptz NOT NULL DEFAULT now(),
  last_seen timestamptz NOT NULL DEFAULT now(), mention_count int NOT NULL DEFAULT 1,
  entity_kind text NOT NULL DEFAULT 'regular');
CREATE TABLE unit_entities (unit_id uuid NOT NULL, entity_id uuid NOT NULL, PRIMARY KEY (unit_id, entity_id));
CREATE TABLE entity_cooccurrences (entity_id_1 uuid NOT NULL, entity_id_2 uuid NOT NULL,
  cooccurrence_count int NOT NULL DEFAULT 1, last_cooccurred timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (entity_id_1, entity_id_2));
CREATE TABLE memory_links (from_unit_id uuid NOT NULL, to_unit_id uuid NOT NULL, link_type text NOT NULL,
  entity_id uuid, weight float8 NOT NULL DEFAULT 1, created_at timestamptz NOT NULL DEFAULT now(),
  bank_id text NOT NULL);
CREATE UNIQUE INDEX idx_memory_links_unique ON memory_links
  (from_unit_id, to_unit_id, link_type, COALESCE(entity_id, '00000000-0000-0000-0000-000000000000'::uuid));
CREATE TABLE observation_history (id bigserial PRIMARY KEY, observation_id uuid NOT NULL,
  bank_id text NOT NULL, content jsonb NOT NULL, changed_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE mental_model_history (id bigserial PRIMARY KEY, mental_model_id varchar NOT NULL,
  bank_id text NOT NULL, content jsonb NOT NULL, changed_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE mental_models (id text NOT NULL DEFAULT gen_random_uuid()::text, bank_id text NOT NULL,
  name varchar NOT NULL, source_query text NOT NULL, content text NOT NULL, embedding vector,
  tags varchar[] DEFAULT '{}', last_refreshed_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(), search_vector tsvector, reflect_response jsonb,
  max_tokens int NOT NULL DEFAULT 2048, trigger jsonb NOT NULL DEFAULT '{}',
  last_refreshed_source_query text, structured_content jsonb, subtype varchar NOT NULL DEFAULT 'structural',
  description text NOT NULL DEFAULT '', entity_id uuid, observations jsonb, links varchar[],
  last_updated timestamptz, PRIMARY KEY (bank_id, id));
CREATE TABLE knowledge_pages (id varchar PRIMARY KEY, bank_id text NOT NULL, parent_id varchar,
  kind varchar NOT NULL, name text NOT NULL, mental_model_id varchar, sort_order int NOT NULL DEFAULT 0,
  managed bool NOT NULL DEFAULT false, created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE invalidated_memory_units (id uuid PRIMARY KEY, bank_id text NOT NULL, document_id text,
  text text NOT NULL, fact_type text NOT NULL DEFAULT 'world', metadata jsonb NOT NULL DEFAULT '{}',
  created_at timestamptz NOT NULL DEFAULT now(), invalidation_reason text,
  invalidated_at timestamptz DEFAULT now(), causal_links jsonb NOT NULL DEFAULT '[]');
CREATE TABLE directives (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), bank_id text NOT NULL,
  name varchar NOT NULL, content text NOT NULL, priority int NOT NULL DEFAULT 0,
  is_active bool NOT NULL DEFAULT true, tags varchar[] DEFAULT '{}');
CREATE TABLE file_storage (storage_key text PRIMARY KEY, data bytea NOT NULL);
CREATE TABLE audit_log (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), action text NOT NULL,
  transport text NOT NULL, bank_id text, started_at timestamptz NOT NULL DEFAULT now(),
  request jsonb, response jsonb, metadata jsonb DEFAULT '{}');
CREATE TABLE llm_requests (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), bank_id text, operation text,
  model text, status text NOT NULL, started_at timestamptz NOT NULL DEFAULT now(),
  input jsonb, output jsonb, error text);
CREATE TABLE async_operations (operation_id uuid PRIMARY KEY DEFAULT gen_random_uuid(), bank_id text NOT NULL,
  operation_type text NOT NULL, status text NOT NULL DEFAULT 'pending');
CREATE TABLE bank_stats_cache (bank_id text PRIMARY KEY, payload jsonb NOT NULL);
CREATE TABLE graph_maintenance_queue (bank_id text NOT NULL, unit_id uuid NOT NULL, PRIMARY KEY (bank_id, unit_id));
CREATE TABLE webhooks (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), bank_id text, url text NOT NULL,
  secret text, enabled bool NOT NULL DEFAULT true);
