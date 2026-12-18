-- psql -X -f scripts/audit_docs.sql (set the database and search_path externally).
-- Counts only. Exit nonzero on discrepancies. Missing chunks need review if indexing is opt-out.
\set ON_ERROR_STOP on
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '90s';
WITH checks AS (
  SELECT h.document_id,
    d.id IS NULL OR NOT d.versioned OR d.bank_id IS DISTINCT FROM h.bank_id
      OR d.source IS DISTINCT FROM h.source AS wrong_binding,
    d.content_hash IS DISTINCT FROM h.content_hash OR octet_length(d.original_text) <> h.size_bytes
      OR encode(sha256(convert_to(d.original_text,'UTF8')), 'hex') IS DISTINCT FROM h.content_hash AS wrong_bytes,
    r.rev IS NULL OR r.document_id <> h.document_id OR r.content_sha256 <> h.content_hash
      OR r.size_bytes <> h.size_bytes OR h.head_rev <> (SELECT count(*) FROM document_revisions x
        WHERE x.bank_id=h.bank_id AND x.source=h.source AND x.document_id=h.document_id) AS wrong_history,
    chunks.n = 0 AND d.original_text ~ '[^[:space:]]' AS missing,
    chunks.bad AS bad_chunk
  FROM doc_heads h
  LEFT JOIN documents d ON d.id=h.document_id
  LEFT JOIN document_revisions r ON r.bank_id=h.bank_id AND r.source=h.source AND r.rev=h.head_rev
  LEFT JOIN banks b ON b.bank_id=h.bank_id
  CROSS JOIN LATERAL (
    SELECT count(*) AS n, bool_or(i.bank_id <> h.bank_id OR i.embedding IS NULL
      OR vector_dims(i.embedding) <> b.embedding_dim OR i.char_start IS NULL OR i.char_end IS NULL
      OR i.char_start < 0 OR i.char_end <= i.char_start OR i.char_end > char_length(d.original_text)
      OR substring(d.original_text FROM i.char_start+1 FOR greatest(0,i.char_end-i.char_start))
         IS DISTINCT FROM i.original_chunk) AS bad
    FROM memory_items i WHERE i.document_id=h.document_id AND i.kind='chunk'
  ) chunks
), totals AS (
  SELECT count(*) AS heads, count(*) FILTER (WHERE wrong_binding) AS binding_errors,
    count(*) FILTER (WHERE wrong_bytes) AS content_errors,
    count(*) FILTER (WHERE wrong_history) AS revision_errors,
    count(*) FILTER (WHERE missing) AS missing_chunks,
    count(*) FILTER (WHERE bad_chunk) AS chunk_errors
  FROM checks
)
SELECT *, (binding_errors+content_errors+revision_errors+missing_chunks+chunk_errors=0) AS clean FROM totals
\gset
\echo heads=:heads binding_errors=:binding_errors content_errors=:content_errors revision_errors=:revision_errors missing_chunks=:missing_chunks chunk_errors=:chunk_errors
\if :clean
  COMMIT;
\else
  DO $$ BEGIN RAISE EXCEPTION 'Document integrity check failed'; END $$;
\endif
