module
public import ProspectaSpec.Engine.Notes

namespace ProspectaSpec.Engine.Reembed
@[expose] public section

-- This migration is for active note banks, not a way to flatten revision
-- histories, host-owned anchors, archived turns or scoped items into notes.
def ordinary (aliasName : String) := aliasName ++ ".standing='active' AND " ++ aliasName ++
  ".visibility_scope='shared' AND " ++ aliasName ++ ".scope_id IS NULL AND cardinality(" ++ aliasName ++
  ".acl_principals)=0 AND " ++ aliasName ++ ".provenance_refs='[]'::jsonb"

def eligible := "NOT s.versioned AND " ++ ordinary "s" ++ " AND NOT (s.document_metadata ? 'hindsight')
 AND NOT EXISTS (SELECT FROM source_refs sr WHERE sr.document_id=s.id)
 AND NOT EXISTS (SELECT FROM memory_items i WHERE i.document_id=s.id AND
  (i.bank_id<>s.bank_id OR i.agent_id IS NOT NULL OR i.session_id IS NOT NULL OR i.epoch_seq IS NOT NULL
   OR i.turn_range IS NOT NULL OR NOT (" ++ ordinary "i" ++ ")
   OR (i.kind='chunk' AND (i.metadata->'audience_key' IS DISTINCT FROM s.document_metadata->'audience_key'
     OR i.metadata->'project' IS DISTINCT FROM s.document_metadata->'project'))))
 AND NOT EXISTS (SELECT FROM note_accounting a WHERE a.document_id=s.id AND a.verification_status='superseded')"

def policy := "SELECT b.profile,b.profile_config::text,b.mission,b.retain_mission,
 NOT EXISTS (SELECT FROM documents s WHERE s.bank_id IN ($1,$2) AND NOT (" ++ eligible ++ "))
 AND NOT EXISTS (SELECT FROM retracted_sources WHERE bank_id IN ($1,$2))
 AND NOT EXISTS (SELECT FROM skeletal_epochs WHERE bank_id IN ($1,$2))
 AND NOT EXISTS (SELECT FROM documents t WHERE t.bank_id=$2 AND NOT EXISTS
   (SELECT FROM documents s WHERE s.bank_id=$1 AND t.content_hash=s.content_hash AND t.document_metadata->>'migrated_from_document_id'=s.id::text))
 AND (current_setting('prospecta.shared',true) IS DISTINCT FROM 'on' OR current_schema()<>'public')
 FROM banks b WHERE b.bank_id=$1"

-- Only a target with the selected model and the same visibility policy may
-- be claimed. An existing binding is immutable, even between staged runs.
def compatible := "t.bank_id=$2 AND s.bank_id=$1 AND t.embedding_dim=$3::int AND t.embedding_model_id=$4
 AND t.profile=s.profile AND t.profile_config=s.profile_config AND s.profile=$5 AND s.profile_config=$6::jsonb"

def claim := "UPDATE banks t SET config=jsonb_set(t.config,'{reembedded_from}',to_jsonb(s.bank_id))
 FROM banks s WHERE " ++ compatible ++ " AND NOT (t.config ? 'reembedded_from') RETURNING t.bank_id"

def bound := compatible ++ " AND t.config->>'reembedded_from'=$1"

def ids := "SELECT d.id::text FROM banks s JOIN banks t ON " ++ bound ++
  " LEFT JOIN documents d ON d.bank_id=s.bank_id ORDER BY d.id"

def marker := "jsonb_build_object('migrated_from_document_id',s.id::text)"

-- A marker alone is not a completion receipt. Compare every copied field,
-- the current projection, and the ordered layout recomputed from source text.
def page := "SELECT s.id::text,s.xmin::text,s.original_text,(s.document_metadata-'migrated_from_document_id')::text,
 s.tags::text,t.id::text,
 (t.source IS NOT DISTINCT FROM s.source AND t.original_text=s.original_text AND t.tags=s.tags
 AND t.retain_params=s.retain_params AND t.created_at=s.created_at AND t.created_on IS NOT DISTINCT FROM s.created_on
 AND t.person IS NOT DISTINCT FROM s.person AND t.source_kind IS NOT DISTINCT FROM s.source_kind
 AND t.document_metadata=(s.document_metadata || " ++ marker ++ ") AND
 (to_jsonb(a)-'bank_id'-'document_id') IS NOT DISTINCT FROM (to_jsonb(b)-'bank_id'-'document_id')),
 CASE WHEN t.id IS NOT NULL THEN (SELECT string_agg(CASE WHEN i.kind='chunk' AND i.bank_id=t.bank_id
 AND i.content=i.original_chunk AND i.original_chunk=substring(s.original_text FROM i.char_start+1 FOR i.char_end-i.char_start)
 AND i.metadata=(s.document_metadata-'migrated_from_document_id') AND i.tags=s.tags AND vector_dims(i.embedding)=$3::int
 THEN concat(i.ordinal,':',i.char_start,':',i.char_end) ELSE 'invalid' END,',' ORDER BY i.ordinal)
 FROM memory_items i WHERE i.document_id=t.id) END
 FROM documents s LEFT JOIN documents t ON t.bank_id=$2 AND NOT t.versioned AND t.content_hash=s.content_hash
 LEFT JOIN note_accounting a ON a.bank_id=$1 AND a.document_id=s.id
 LEFT JOIN note_accounting b ON b.bank_id=$2 AND b.document_id=t.id
 WHERE s.bank_id=$1 AND s.id=ANY($4::uuid[]) AND " ++ eligible ++ " ORDER BY s.id"

-- Check the complete page again before each outbound batch, including a
-- retry after sleeping. The page contains only documents selected for work.
def beforeSend := "SELECT count(*) FROM banks s JOIN banks t ON " ++ bound ++ "
 WHERE NOT EXISTS (SELECT FROM retracted_sources WHERE bank_id IN ($1,$2)) AND NOT EXISTS (
   SELECT FROM unnest($7::uuid[],$8::text[]) expected(id,version) WHERE NOT EXISTS (
     SELECT FROM documents s WHERE s.bank_id=$1 AND s.id=expected.id
     AND s.xmin::text=expected.version AND " ++ eligible ++ "))"

def lockBanks := "SELECT t.bank_id FROM banks s JOIN banks t ON " ++ bound ++ " FOR SHARE OF s,t"

def copyDoc := "INSERT INTO documents(bank_id,source,original_text,content_hash,tags,document_metadata,retain_params,
 created_at,updated_at,created_on,person,source_kind)
 SELECT $2,s.source,s.original_text,s.content_hash,s.tags,s.document_metadata || " ++ marker ++ ",s.retain_params,
 s.created_at,s.updated_at,s.created_on,s.person,s.source_kind FROM documents s
 WHERE s.bank_id=$1 AND s.id=$3::uuid AND s.xmin::text=$4 AND " ++ eligible ++ "
 AND NOT EXISTS (SELECT FROM retracted_sources WHERE bank_id IN ($1,$2))
 AND NOT EXISTS (SELECT FROM documents other WHERE other.bank_id=$2 AND other.source=s.source
  AND other.document_metadata->>'migrated_from_document_id' IS NULL)
 FOR SHARE OF s RETURNING id::text"

def copyAccounting := "INSERT INTO note_accounting(bank_id,document_id,considered,recalled,used,harmful,verification_status,last_feedback_at)
 SELECT $2,$4::uuid,considered,recalled,used,harmful,verification_status,last_feedback_at
 FROM note_accounting WHERE bank_id=$1 AND document_id=$3::uuid"
end
end ProspectaSpec.Engine.Reembed
