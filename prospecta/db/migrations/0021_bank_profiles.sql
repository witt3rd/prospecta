-- 0021: bank profiles (`task_domain`, `lived_experience`, `staging`) and per-profile config.
-- Additive: ADD COLUMN with constant defaults. Existing banks become `task_domain` with `{}`
-- config; no populated column is dropped, rewritten or retyped; no row is deleted.
ALTER TABLE banks ADD COLUMN IF NOT EXISTS profile TEXT NOT NULL DEFAULT 'task_domain'
    CHECK (profile IN ('task_domain', 'lived_experience', 'staging'));

ALTER TABLE banks ADD COLUMN IF NOT EXISTS profile_config JSONB NOT NULL DEFAULT '{}'::jsonb;

COMMENT ON COLUMN banks.profile IS
    'Bank profile: task_domain (default), lived_experience, or staging (excluded from /lung-memory/1 recall).';

COMMENT ON COLUMN banks.profile_config IS
    'Per-profile JSONB configuration (default {}).';
