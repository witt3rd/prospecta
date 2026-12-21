module
public import ProspectaSpec.Lookup.Plan
public import ProspectaSpec.Provenance.Types

namespace ProspectaSpec.Lookup.Postgres
@[expose] public section

/-- $1 bank, $2 query, $3/$4 inclusive dates, $5 exclusions, $6 superseded,
    $7 metadata, $8 pool size, $9 optional query vector. One scope for all lanes. -/
def scope := r#" FROM memory_items m JOIN documents d ON d.id = m.document_id
 WHERE m.bank_id = $1 AND d.bank_id = m.bank_id AND m.kind = 'chunk'
 AND "# ++ Provenance.activeDocumentSql ++ " AND " ++ Provenance.activeChunkSql ++ r#"
 AND ($3::date IS NULL OR COALESCE(d.created_on, d.created_at::date) >= $3::date)
 AND ($4::date IS NULL OR COALESCE(d.created_on, d.created_at::date) <= $4::date)
 AND ($5::text[] IS NULL OR d.source IS NULL OR NOT (d.source = ANY($5::text[])))
 AND ($6::boolean OR NOT EXISTS (SELECT 1 FROM note_accounting na WHERE na.bank_id = m.bank_id
      AND na.document_id = m.document_id AND na.verification_status = 'superseded'))
 AND ($7::jsonb IS NULL OR m.metadata @> ($7::jsonb - '_allow'))
 AND ($7::jsonb->'_allow' IS NULL OR (
   ($7::jsonb->'_allow'->'audience_key' IS NULL OR COALESCE(m.metadata->>'audience_key','') IN
     (SELECT jsonb_array_elements_text($7::jsonb->'_allow'->'audience_key')))
   AND ($7::jsonb->'_allow'->'project' IS NULL OR COALESCE(m.metadata->>'project','') IN
     (SELECT jsonb_array_elements_text($7::jsonb->'_allow'->'project'))))) "#

def windowSql (spans : Bool) :=
  "WITH win AS (SELECT m.id, m.document_id, d.source, m.content, m.original_chunk, m.metadata, m.char_start, m.char_end, " ++
  "COALESCE(d.created_on, d.created_at::date) AS created_on, d.created_at AS note_created_at, m.ordinal" ++ scope ++
  r#"AND $2::text IS NOT NULL
  ORDER BY COALESCE(d.created_on, d.created_at::date) DESC, d.created_at DESC, m.document_id, m.ordinal, m.id LIMIT $8::int)
  SELECT id::text, document_id::text, COALESCE(source, ''), content, original_chunk,
    metadata::text, to_char(created_on, 'YYYY-MM-DD'), NULL::bigint, NULL::bigint, NULL::bigint,
    (1.0 / (60 + ROW_NUMBER() OVER w))::float8, NULL::text, ROW_NUMBER() OVER w AS date_rank"# ++
  (if spans then ", char_start, char_end" else "") ++ r#"
  FROM win WINDOW w AS (ORDER BY created_on DESC, note_created_at DESC, document_id, ordinal, id)
  ORDER BY date_rank"#

def stem (web : Bool) := if web then "websearch_to_tsquery('english', $2)" else
  r#"(SELECT COALESCE(string_agg(t.quoted, ' | '), '')::tsquery FROM (
    SELECT '''' || replace(replace(w.lexeme, '\', '\\'), '''', '''''') || '''' AS quoted
    FROM unnest(to_tsvector('english', $2)) AS w ORDER BY w.lexeme) t)"#

def semantic (dim : Nat) :=
  if dim == 0 then "SELECT NULL::uuid AS id, NULL::bigint AS rank_ix WHERE FALSE" else
  let distance := s!"m.embedding::vector({dim}) <=> $9::vector({dim})"
  s!"SELECT m.id, ROW_NUMBER() OVER (ORDER BY {distance}) AS rank_ix" ++ scope ++
  s!"ORDER BY {distance} LIMIT 25"

def lexical (exact : Bool) :=
  let col := if exact then "m.exact_tsv" else "m.body_tsv"
  let q := if exact then "(SELECT exact FROM q)" else "(SELECT stem FROM q)"
  let norm := if exact then ", 4" else ""
  let order := s!"ORDER BY ts_rank_cd({col}, {q}{norm}) DESC, COALESCE(d.created_on, d.created_at::date) DESC, m.id"
  s!"SELECT m.id, ROW_NUMBER() OVER ({order}) AS rank_ix" ++ scope ++ s!"AND {col} @@ {q} {order} LIMIT 20"

/-- Preserve the deployed weighted per-chunk sum. VBM's unweighted document RRF
    is not equivalent. Keep ordering and limiting inside PostgreSQL. -/
def fusion (spans : Bool) := r#"fused AS (
 SELECT COALESCE(s.id, st.id, ex.id) AS id,
 s.rank_ix AS sem_rank, st.rank_ix AS stem_rank, ex.rank_ix AS exact_rank,
 (COALESCE(0.45 / (60 + s.rank_ix), 0.0) + COALESCE(0.25 / (60 + st.rank_ix), 0.0) + COALESCE(0.30 / (60 + ex.rank_ix), 0.0))::float8 AS rrf_score
 FROM semantic_hits s FULL OUTER JOIN stemmed_hits st ON s.id = st.id
 FULL OUTER JOIN exact_hits ex ON COALESCE(s.id, st.id) = ex.id
 ORDER BY rrf_score DESC, COALESCE(s.id, st.id, ex.id) LIMIT $8::int)
 SELECT c.id::text, c.document_id::text, COALESCE(d.source, ''), c.content, c.original_chunk,
 c.metadata::text, to_char(COALESCE(d.created_on, d.created_at::date), 'YYYY-MM-DD'),
 f.sem_rank, f.stem_rank, f.exact_rank, f.rrf_score,
 CASE WHEN f.exact_rank IS NOT NULL THEN ts_headline('simple', c.original_chunk, (SELECT exact FROM q), 'StartSel=<<, StopSel=>>, MaxWords=35, MinWords=15, MaxFragments=2, FragmentDelimiter=" … "')
 WHEN f.stem_rank IS NOT NULL THEN ts_headline('english', c.original_chunk, (SELECT stem FROM q), 'StartSel=<<, StopSel=>>, MaxWords=35, MinWords=15, MaxFragments=2, FragmentDelimiter=" … "') END AS exact_snippet,
 NULL::bigint AS date_rank"# ++ (if spans then ", c.char_start, c.char_end" else "") ++ r#" FROM fused f JOIN memory_items c ON c.id = f.id JOIN documents d ON d.id = c.document_id
 ORDER BY f.rrf_score DESC, c.id"#

def renderWithExact (p : Plan) (exactParam : String) (spans := true) :=
  if p.window then windowSql spans else
  "WITH q AS (SELECT " ++ stem p.web ++ " AS stem, websearch_to_tsquery('simple', " ++ exactParam ++ ") AS exact), " ++
  "semantic_hits AS (" ++ semantic p.width ++ "), stemmed_hits AS (" ++ lexical false ++
  "), exact_hits AS (" ++ lexical true ++ "), " ++ fusion spans

def render (p : Plan) := renderWithExact p "$2"

end
end ProspectaSpec.Lookup.Postgres
