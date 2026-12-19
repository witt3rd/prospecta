module
public import ProspectaSpec.Engine.Banks

namespace ProspectaSpec.Engine.Hindsight
@[expose] public section

-- Legacy storage contract: _import_hindsight.py at 8e816eb. Table names and
-- expressions are closed over here, never supplied by the command caller.
def ddl := "CREATE TABLE IF NOT EXISTS imported_records (
 bank_id text NOT NULL REFERENCES banks(bank_id) ON DELETE CASCADE,
 system text NOT NULL,kind text NOT NULL,source_key text NOT NULL,data jsonb NOT NULL,
 PRIMARY KEY(bank_id,system,kind,source_key));
 CREATE TABLE IF NOT EXISTS imported_edges (
 bank_id text NOT NULL REFERENCES banks(bank_id) ON DELETE CASCADE,
 system text NOT NULL,kind text NOT NULL,src text NOT NULL,dst text NOT NULL,
 subtype text NOT NULL DEFAULT '',ref text NOT NULL DEFAULT '',weight double precision,
 count integer,ts timestamptz,PRIMARY KEY(bank_id,system,kind,src,dst,subtype,ref));
 CREATE INDEX IF NOT EXISTS imported_edges_dst_idx ON imported_edges(bank_id,kind,dst)"

structure Mapping where
  table : String
  kind : String
  fromSql : String
  projection : String
  edge : Bool := false

def record (table kind : String) (key := "id") : Mapping :=
  let scope := if table == "file_storage" then
    "t.storage_key IN (SELECT file_storage_key FROM public.documents WHERE bank_id=$1)" else "t.bank_id=$1"
  let id := "t." ++ key ++ "::text"
  ⟨table,kind," FROM public." ++ table ++ " t WHERE " ++ scope,
    id ++ ",jsonb_build_array(" ++ id ++ ",to_jsonb(t))::text",false⟩

def bankRecord := record "banks" "bank" "bank_id"

def records := [record "documents" "document",record "chunks" "chunk" "chunk_id",
  record "entities" "entity",record "directives" "directive",record "mental_models" "mental_model",
  record "mental_model_history" "mental_model_history",record "knowledge_pages" "knowledge_page",
  record "observation_history" "observation_history",record "invalidated_memory_units" "invalidated_unit",
  record "file_storage" "file_storage" "storage_key",record "audit_log" "audit_log",record "llm_requests" "llm_request"]

def edges : List Mapping := [
  ⟨"memory_links","memory_link"," FROM public.memory_links WHERE bank_id=$1",
   "from_unit_id::text||'->'||to_unit_id::text,jsonb_build_array(from_unit_id,to_unit_id,link_type,coalesce(entity_id::text,''),weight,1,created_at)::text",true⟩,
  ⟨"unit_entities","unit_entity"," FROM public.unit_entities u JOIN public.memory_units m ON m.id=u.unit_id WHERE m.bank_id=$1",
   "u.unit_id::text||'->'||u.entity_id::text,jsonb_build_array(u.unit_id,u.entity_id,'','',1,1,NULL)::text",true⟩,
  ⟨"entity_cooccurrences","cooccurrence"," FROM public.entity_cooccurrences c JOIN public.entities e ON e.id=c.entity_id_1 WHERE e.bank_id=$1",
   "c.entity_id_1::text||'->'||c.entity_id_2::text,jsonb_build_array(c.entity_id_1,c.entity_id_2,'','',1,c.cooccurrence_count,c.last_cooccurred)::text",true⟩]

def omitted := ["alembic_version","async_operations","bank_stats_cache","graph_maintenance_queue","webhooks"]

-- No row data is selected for the excluded tables, including webhook secrets.
def excluded (table : String) : Mapping :=
  ⟨table,""," FROM public." ++ table ++ (if table == "alembic_version" then "" else " WHERE bank_id=$1"),"",false⟩

def units (withEntities : Bool) : Mapping :=
  let names := if withEntities then "(SELECT array_agg(e.canonical_name ORDER BY e.id)
    FROM public.unit_entities u JOIN public.entities e ON e.id=u.entity_id
    WHERE u.unit_id=m.id AND e.bank_id=m.bank_id)" else "NULL::text[]"
  ⟨"memory_units","unit"," FROM public.memory_units m WHERE m.bank_id=$1",
    "m.id::text,m.text,m.embedding::text,vector_dims(m.embedding),
    jsonb_build_array(m.created_at,m.updated_at,m.fact_type,coalesce(m.tags,ARRAY[]::varchar[]),
    to_jsonb(m)-'embedding'-'search_vector'-'text',coalesce(" ++ names ++ ",ARRAY[]::text[]))::text",false⟩

def insertMapped (edge : Bool) := (if edge then
  "INSERT INTO imported_edges(bank_id,system,kind,src,dst,subtype,ref,weight,count,ts)
   SELECT $1,'hindsight',$2,v->>0,v->>1,v->>2,v->>3,(v->>4)::float8,(v->>5)::int,(v->>6)::timestamptz"
  else "INSERT INTO imported_records(bank_id,system,kind,source_key,data) SELECT $1,'hindsight',$2,v->>0,v->1") ++
  " FROM jsonb_array_elements($3::jsonb) v ON CONFLICT DO NOTHING"

def checkExisting := "SELECT d.source,d.content_hash,d.document_metadata->'hindsight'->>'bank_id',
 (NOT d.versioned AND d.document_metadata->'hindsight'->>'id'=substring(d.source FROM 11)
 AND EXISTS (SELECT FROM memory_items i WHERE i.bank_id=d.bank_id AND i.document_id=d.id
 AND i.kind='chunk' AND i.original_chunk=d.original_text AND i.ordinal=0))
 FROM documents d WHERE d.bank_id=$1 AND d.source=ANY($2::text[])"

def lockSources := "SELECT pg_advisory_xact_lock(hashtextextended('retain-source:'||$1::text||':'||s,0))
 FROM unnest($2::text[]) s ORDER BY s"

-- Unit identity and offsets differ from ordinary note retention. One unit =
-- one verbatim chunk, not a projection or paragraph split. Keep pgvector's
-- own round-trippable text and PostgreSQL character offsets.
def insertUnits := "WITH target AS MATERIALIZED (SELECT bank_id FROM banks WHERE bank_id=$1
 AND embedding_dim=$3::int AND embedding_model_id IS NOT DISTINCT FROM $4::text FOR SHARE),
 incoming AS MATERIALIZED (SELECT v->>0 AS source,v->>1 AS body,v->>2 AS digest,
 (v->>3)::vector AS vec,(v->4->>0)::timestamptz AS created,(v->4->>1)::timestamptz AS updated,
 v->4->>2 AS fact,v->4->4 AS original,v->4->5 AS names,
 ARRAY(SELECT tag FROM unnest(ARRAY['hindsight','fact_type:'||(v->4->>2)] ||
 ARRAY(SELECT 'entity:'||lower(regexp_replace(trim(n),'[[:space:]]+','-','g')) FROM jsonb_array_elements_text(v->4->5) n) ||
 ARRAY(SELECT jsonb_array_elements_text(v->4->3))) WITH ORDINALITY AS t(tag,pos) GROUP BY tag ORDER BY min(pos)) AS tags
 FROM jsonb_array_elements($2::jsonb) v),
 saved AS (INSERT INTO documents(bank_id,source,original_text,content_hash,tags,document_metadata,created_at,updated_at)
 SELECT $1,i.source,i.body,i.digest,i.tags,jsonb_build_object('hindsight',i.original,'hindsight_entities',i.names),i.created,i.updated
 FROM incoming i CROSS JOIN target WHERE NOT EXISTS (SELECT FROM documents d WHERE d.bank_id=$1 AND d.source=i.source)
 RETURNING id,source)
 INSERT INTO memory_items(bank_id,document_id,content,original_chunk,embedding,metadata,tags,update_mode,llm_generated,
 created_at,updated_at,kind,ordinal,char_start,char_end)
 SELECT $1,s.id,i.body,i.body,i.vec,jsonb_build_object('hindsight_id',i.original->>'id','fact_type',i.fact),i.tags,
 'append',false,i.created,i.updated,'chunk',0,0,char_length(i.body) FROM saved s JOIN incoming i USING(source)"
end
end ProspectaSpec.Engine.Hindsight
