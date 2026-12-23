module
public import ProspectaSpec.Engine.Documents

namespace ProspectaSpec.Engine.DocIndex
open LeanJson.Compat ChunkerRegistry
@[expose] public section

-- A claim commits before the provider call. A dead process loses the lease;
-- even a late live process must still own the unique ticket to publish.
def claimSql := "WITH candidate AS (
 SELECT j.bank_id,j.source FROM doc_index_jobs j JOIN documents d ON d.id=j.document_id
 WHERE ($1::text IS NULL OR j.bank_id=$1) AND j.provider_model=$2 AND j.available_at <= statement_timestamp()
 AND " ++ Provenance.activeNoteSql ++ "
 ORDER BY j.available_at,j.ticket LIMIT 1 FOR UPDATE OF j SKIP LOCKED)
 UPDATE doc_index_jobs j SET ticket=gen_random_uuid(), available_at=clock_timestamp()+interval '5 minutes'
 FROM candidate c WHERE j.bank_id=c.bank_id AND j.source=c.source
 RETURNING j.bank_id,j.source,j.ticket::text,j.rev::text"

def snapshotSql := "SELECT d.id::text,h.head_rev,h.content_hash,d.original_text,h.metadata::text,h.tags::text,
 b.embedding_dim,b.embedding_model_id,h.size_bytes
 FROM doc_heads h JOIN documents d ON d.id=h.document_id AND d.bank_id=h.bank_id AND d.source=h.source
 JOIN banks b ON b.bank_id=h.bank_id WHERE h.bank_id=$1 AND h.source=$2 AND d.versioned
 AND d.content_hash=h.content_hash AND " ++ Provenance.activeNoteSql

def ownedSql := " AND EXISTS (SELECT FROM doc_index_jobs j WHERE j.bank_id=h.bank_id AND j.source=h.source
 AND j.ticket=$3::uuid AND j.document_id=d.id AND j.rev=h.head_rev AND j.digest=h.content_hash
 AND j.embedding_dim=b.embedding_dim AND j.embedding_model_id IS NOT DISTINCT FROM b.embedding_model_id)"

structure Job where
  bank : String
  source : String
  rev : String
  ticket : Cell

def Job.args (j : Job) : List Cell := [some j.bank,some j.source] ++ j.ticket.toList.map some

def Job.read (j : Job) := snapshotSql ++ if j.ticket.isSome then ownedSql else ""

def report (status : String) := ok (.mkObj [("status",.str status)])
def num (n : Nat) := Json.num ⟨n,0⟩

def postpone (j : Job) (reason : String) : Program :=
  if j.ticket.isNone then .done (failure reason 503) else
  query "UPDATE doc_index_jobs SET failures=failures+1,available_at=clock_timestamp()+interval '30 seconds'
    WHERE bank_id=$1 AND source=$2 AND ticket=$3::uuid" j.args "retry scheduling failed" fun r =>
    .done (report (if r.tag == "UPDATE 1" then "retry" else "superseded"))

def finishTicket (j : Job) (finish : Finish) (next : Unit → Program) : Program :=
  let guardSql := if j.ticket.isSome then " AND ticket=$3::uuid" else ""
  query ("DELETE FROM doc_index_jobs WHERE bank_id=$1 AND source=$2" ++ guardSql) j.args
    "job removal failed" (fun r =>
      if r.tag == "DELETE 1" || (j.ticket.isNone && r.tag == "DELETE 0") then next ()
      else finish (failure "claim superseded" 409)) finish

-- Check the very same snapshot (including width, model and metadata) under
-- row locks. A second ticket check protects against a reclaim during locking.
def checked (before : Row) (after : Array Row) (next : Unit → Program) (finish : Finish) : Program :=
  if after == #[before] then next () else finish (failure "head or claim changed" 409)

theorem changed_cannot_publish (before : Row) (after : Array Row) (next : Unit → Program)
    (finish : Finish) (h : after ≠ #[before]) :
    checked before after next finish = finish (failure "head or claim changed" 409) := by
  simp [checked,h]

example : (#[] : Array Row) ≠ #[#[some "r1"]] := by decide

def publish (j : Job) (row : Row) (input : Notes.IndexInput) (id : String)
    (chunks : List ParagraphChunk) (vectors : List String) : Program := transaction fun finish =>
  let receipt := ok (.mkObj [("status",.str "indexed"),("chunks",num chunks.length)])
  query (j.read ++ " FOR UPDATE OF h,d FOR SHARE OF b") j.args "head lock failed" (fun r =>
    checked row r.rows (fun _ => finishTicket j finish fun _ =>
      query "DELETE FROM memory_items WHERE bank_id=$1 AND document_id=$2::uuid AND kind='chunk'"
        [j.bank,id] "chunk removal failed" (fun _ =>
          Notes.insertChunks input id chunks finish (finish receipt) (some vectors)) finish) finish) finish

def process (j : Job) : Program :=
  query j.read j.args "head read failed" fun r => Id.run do
    let #[row] := r.rows | return postpone j "head or embedding space unavailable"
    let #[some id,some rev,some digest,some text,some md,some tags,some dim,declared,some bytes] := row
      | return postpone j "invalid document"
    if rev != j.rev then return .done (failure "revision conflict" 409)
    unless FFI.DocWrite.hashText text == digest && bytes.toNat? == some text.utf8ByteSize do
      return postpone j "head integrity check failed"
    let some width := dim.toNat? | return postpone j "invalid width"
    let .ok chunks := chunkParagraphs text | return postpone j "chunking failed"
    let write := publish j row ⟨j.bank,text,0,md,tags⟩ id chunks
    if chunks.isEmpty then return write []
    return .embeddingModel fun configured =>
      if configured.isNone || (declared.isSome && declared != configured) then
        postpone j "embedding model mismatch"
      else .embed (chunks.map (·.content)) width fun vectors => match vectors with
        | none => postpone j "embedding failed"
        | some vs => write vs

def work (bank : Cell) : Program := .embeddingModel fun model =>
  if model.isNone then .done (failure "embedding provider unavailable" 503) else
  query claimSql [bank,model] "claim failed" fun r => match r.rows with
    | #[] => .done (report "idle")
    | #[#[some b,some source,some ticket,some rev]] =>
      if bank.any (· != b) then .done (failure "bank mismatch") else process ⟨b,source,rev,ticket⟩
    | _ => .done (failure "invalid claim")

inductive Coverage where
  | pending (failures : Nat)
  | covered | gap
  deriving DecidableEq

def coverage (actual expected : Nat) : Option Nat → Coverage
  | some failures => .pending failures
  | none => if actual == expected then .covered else .gap

theorem covered_iff (actual expected : Nat) (job : Option Nat) :
    coverage actual expected job = .covered ↔ job = none ∧ actual = expected := by
  cases job <;> simp [coverage]

def Coverage.fields : Coverage → String × Nat
  | .pending failures => ("pending", failures)
  | .covered => ("covered", 0)
  | .gap => ("gap", 0)

def status (bank source : String) : Program :=
  let offline := Program.done (failure "status read failed" 503)
  .connect fun ready => if !ready then offline else
  .sql ("SELECT h.head_rev," ++ Documents.checkedText ++ ",h.content_hash,h.size_bytes,
    (SELECT j.failures FROM doc_index_jobs j WHERE j.bank_id=h.bank_id AND j.source=h.source),
    (SELECT count(*) FROM memory_items m WHERE m.bank_id=h.bank_id AND m.document_id=h.document_id AND m.kind='chunk')"
    ++ Documents.visibleHead) [bank,source] fun receipt => Id.run do
      let some rows := selectRows receipt | return offline
      if rows.isEmpty then return .done (failure "missing head" 404)
      let #[#[some rev,body,some hash,some bytes,failures,some actual]] := rows | return offline
      let corrupt := Program.done (failure "invalid head")
      let some text := body | return corrupt
      unless FFI.DocWrite.hashText text == hash && bytes.toNat? == some text.utf8ByteSize do return corrupt
      let some revision := rev.toNat? | return offline
      let some n := actual.toNat? | return offline
      let job := failures.bind String.toNat?
      if revision == 0 || job.isSome != failures.isSome then return offline
      let .ok chunks := chunkParagraphs text | return .done (failure "chunking failed")
      let (state, failed) := (coverage n chunks.length job).fields
      return .done (ok (.mkObj [("status",.str state),("rev",num revision),
        ("chunks",num n),("expected",num chunks.length),("failures",num failed)]))

end
end ProspectaSpec.Engine.DocIndex
