module
public import ProspectaSpec.Dream.Feedback

namespace ProspectaSpec.Dream.Feedback
@[expose] public section

/-- $1 bank, $2 document, $3 signal, $4 context, $5 Lean counter deltas.
    The event and its projection share one statement. No matching document in
    the requested bank means neither insert runs. -/
def insertSql (keyed : Bool) := r#"WITH target AS (
  SELECT bank_id,id FROM documents WHERE bank_id=$1 AND id=$2::uuid
), event AS (
  INSERT INTO recall_feedback (bank_id, document_id, signal, context"# ++
  (if keyed then ", event_id" else "") ++ ") SELECT bank_id,id,$3,$4::jsonb" ++
  (if keyed then ",$6::uuid FROM target ON CONFLICT (bank_id,event_id) WHERE event_id IS NOT NULL DO NOTHING"
   else " FROM target") ++ r#"
  RETURNING bank_id, document_id, id, created_at"# ++
  (if keyed then ", event_id, signal, context" else "") ++ r#"
), projected AS (
  INSERT INTO note_accounting (bank_id, document_id, considered, recalled, used, harmful,
                                verification_status, last_feedback_at)
  SELECT bank_id, document_id, ($5::jsonb->>0)::int, ($5::jsonb->>1)::int,
         ($5::jsonb->>2)::int, ($5::jsonb->>3)::int,
         COALESCE($5::jsonb->>4, 'unverified'), created_at FROM event
  ON CONFLICT (bank_id, document_id) DO UPDATE SET
    considered=note_accounting.considered + EXCLUDED.considered,
    recalled=note_accounting.recalled + EXCLUDED.recalled,
    used=note_accounting.used + EXCLUDED.used,
    harmful=note_accounting.harmful + EXCLUDED.harmful,
    verification_status=COALESCE($5::jsonb->>4, note_accounting.verification_status),
    last_feedback_at=EXCLUDED.last_feedback_at
  RETURNING *
)
SELECT p.bank_id, p.document_id::text, p.considered, p.recalled, p.used, p.harmful,
       p.verification_status, to_char(p.last_feedback_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"+00:00"'),
       e.id, to_char(e.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"+00:00"')
FROM target t LEFT JOIN event e ON e.bank_id=t.bank_id AND e.document_id=t.id
  LEFT JOIN projected p ON p.bank_id=e.bank_id AND p.document_id=e.document_id"# ++
  (if keyed then " WHERE e.id IS NULL OR (e.event_id=$6::uuid AND e.signal=$3 AND e.context=$4::jsonb)" else "")

def writeSql := insertSql false

/-- A conflicting insert may have waited for another transaction. Use a new
    READ COMMITTED statement to see its event, never another increment. -/
def replaySql := r#"SELECT p.bank_id,p.document_id::text,p.considered,p.recalled,p.used,p.harmful,
  p.verification_status,to_char(p.last_feedback_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"+00:00"'),
  e.id,to_char(e.created_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"+00:00"'),
  e.signal,(e.context=$3::jsonb)::text
 FROM recall_feedback e JOIN note_accounting p USING (bank_id,document_id)
 WHERE e.bank_id=$1 AND e.event_id=$2::uuid"#

/-- A single snapshot for summary and review list. The LEFT JOIN retains totals
    even when nothing needs review. Null $1 requests all banks. -/
def summarySql := r#"WITH totals AS (
  SELECT count(*) AS notes_tracked, coalesce(sum(considered),0), coalesce(sum(recalled),0),
    coalesce(sum(used),0), coalesce(sum(harmful),0),
    count(*) FILTER (WHERE verification_status='unverified'),
    count(*) FILTER (WHERE verification_status='verified'),
    count(*) FILTER (WHERE verification_status='harmful'),
    count(*) FILTER (WHERE verification_status='superseded')
  FROM note_accounting WHERE ($1::text IS NULL OR bank_id=$1)
  HAVING $1::text IS NULL OR EXISTS (SELECT FROM banks b WHERE b.bank_id=$1)
), candidates AS (
  SELECT na.bank_id, na.document_id, d.source, na.considered, na.recalled, na.used,
    na.harmful, na.verification_status,
    to_char(na.last_feedback_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"+00:00"')
  FROM note_accounting na JOIN documents d ON d.id=na.document_id AND d.bank_id=na.bank_id
  WHERE ($1::text IS NULL OR na.bank_id=$1) AND (na.harmful >= "# ++ toString reviewHarmfulMin ++
  " OR na.verification_status='harmful' OR (na.recalled >= " ++ toString reviewRecalledWithoutUseMin ++
  " AND na.used=0 AND na.verification_status='unverified')) " ++
  "ORDER BY na.harmful DESC, na.recalled DESC, na.bank_id, na.document_id LIMIT $2::int) " ++
  "SELECT totals.*, c.* FROM totals LEFT JOIN candidates c ON true " ++
  "ORDER BY c.harmful DESC, c.recalled DESC, c.bank_id, c.document_id"
end
end ProspectaSpec.Dream.Feedback
