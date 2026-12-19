-- Coarse candidate discovery stays separate from ordinary note retrieval.
-- Digest individual terms so large tokens cannot exceed GIN's entry size.
-- This is a lookup key, never an integrity check or an authorization decision.
CREATE FUNCTION prospecta_epoch_terms(body text) RETURNS text[]
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE AS $$
    SELECT ARRAY(
        SELECT DISTINCT md5(token)
        FROM regexp_split_to_table(lower(body), '[^[:alnum:]_]+') AS token
        WHERE token <> ''
    )
$$;

CREATE INDEX skeletal_epochs_active_terms ON skeletal_epochs
USING gin (prospecta_epoch_terms(skeletal_text)) WHERE standing = 'active';
