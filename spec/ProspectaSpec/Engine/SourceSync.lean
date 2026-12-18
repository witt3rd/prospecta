module
public import ProspectaSpec.Engine.SourceRows

namespace ProspectaSpec.Engine.Sources
open LeanJson SourceContract
@[expose] public section

structure Binding where
  revision : String
  document : String

inductive Action where
  | absent
  | retire (old : Binding)
  | unchanged (revision : String)
  | replace (old : Option Binding) (record : Record)

/-- Only a *successful* host read reaches this function. Opaque revisions are
    compared for equality, including after a concurrent request waits. -/
def decideSync : Option Binding → Option Record → Action
  | none, none => .absent
  | some old, none => .retire old
  | old, some r => match old with
    | some b => if b.revision == r.revision then .unchanged r.revision else .replace old r
    | none => .replace none r

def reply (ref : Ref) (status : String) (revision : Cell) (items := 0) : Reply :=
  ok (.mkObj [("kind", .str ref.kind), ("record_id", .str ref.id), ("status", .str status),
    ("revision", FFI.ProfilePolicy.optStrJson revision), ("items", .num (Int.ofNat items))])

def deleteSql := "DELETE FROM documents d USING source_refs r
 WHERE r.bank_id=$1 AND r.kind=$2 AND r.record_id=$3 AND r.document_id=$4::uuid
 AND d.id=r.document_id AND d.bank_id=r.bank_id AND NOT d.versioned AND d.original_text=''
 AND d.source=r.kind||':'||r.record_id AND d.document_metadata->>'record_id'=r.record_id
 AND NOT EXISTS (SELECT 1 FROM source_refs other WHERE other.document_id=d.id AND
 (other.bank_id,other.kind,other.record_id)<>(r.bank_id,r.kind,r.record_id))"

def retire (bank : String) (ref : Ref) (old : Binding) (finish : Finish) (next : Program) : Program :=
  query deleteSql [bank, ref.kind, ref.id, old.document] "failed to retire source" (fun result =>
    if result.tag == "DELETE 1" then next else finish (failure "source binding changed" 409)) finish

def anchorSql := "INSERT INTO documents (bank_id,source,original_text,content_hash,document_metadata,created_on,person,source_kind)
 VALUES ($1,$2,'',$3,$4::jsonb,$5::date,$6,$7) RETURNING id::text"

def referenceSql := "INSERT INTO source_refs (bank_id,kind,record_id,revision,document_id,person,project,created_date,audience_key)
 VALUES ($1,$2,$3,$4,$5::uuid,$6,$7,$8::date,$9)"

def store (view bank : String) (ref : Ref) (r : Record) (dim : Nat) (finish : Finish) : Program :=
  let md := r.metadata
  let input : Notes.IndexInput := ⟨bank, r.body, 0, md, "{}"⟩
  query anchorSql [bank,r.kind ++ ":" ++ r.id,r.digest,md,r.date,r.person,r.kind] "failed to create anchor" (fun result => Id.run do
    let #[#[some id]] := result.rows | return finish (failure "missing anchor receipt")
    return Notes.indexThen input id dim finish fun count =>
      -- The host can change without participating in Prospecta's advisory lock.
      -- Reject a stale projection instead of publishing it after provider I/O.
      load view ref finish fun current =>
        if current != some r then finish (failure "source changed during indexing" 409) else
        query referenceSql [bank,r.kind,r.id,r.revision,id,r.person,r.project,r.date,r.audience]
          "failed to bind source" (fun receipt =>
            if receipt.tag == "INSERT 0 1" then finish (reply ref "indexed" r.revision count)
            else finish (failure "reference insert not confirmed")) finish) finish

def applyAction (view bank : String) (ref : Ref) (finish : Finish) : Action → Program
  | .absent => finish (reply ref "absent" none)
  | .unchanged rev => finish (reply ref "unchanged" rev)
  | .retire old => retire bank ref old finish (finish (reply ref "removed" old.revision))
  | .replace old r =>
    query Banks.checkSql [bank] "failed to read bank" (fun result => Id.run do
      let #[#[some width]] := result.rows | return finish (Banks.missing bank)
      let some dim := width.toNat? | return finish (failure "invalid bank dimension")
      unless dim > 0 && dim ≤ 2147483647 do return finish (failure "invalid bank dimension")
      let write := store view bank ref r dim finish
      match old with
      | some b => return retire bank ref b finish write
      | none => return write) finish

def sync (view bank : String) (ref : Ref) (remove := false) : Program := transaction fun finish =>
  let key := ref.key bank
  query "SELECT pg_advisory_xact_lock(hashtextextended('source:'||$1::text||':'||$2::text||':'||$3::text,0))"
    key "source lock failed" (fun _ =>
    query "SELECT revision,document_id::text FROM source_refs WHERE bank_id=$1 AND kind=$2 AND record_id=$3 FOR UPDATE"
      key "source lookup failed" (fun result => Id.run do
        let old ← match result.rows with
          | #[] => pure none
          | #[#[some revision,some id]] => pure (some (Binding.mk revision id))
          | _ => return finish (failure "invalid source reference")
        let run := fun record => applyAction view bank ref finish (decideSync old record)
        return if remove then run none else load view ref finish run) finish) finish

-- docs/source-contract.md, Indexing interface: "same revision -> unchanged".
-- After the read and lock, no provider or mutation is possible on this branch.
theorem unchanged_finishes (view bank : String) (ref : Ref) (finish : Finish) (old : Binding) (r : Record)
    (same : old.revision = r.revision) :
    applyAction view bank ref finish (decideSync (some old) (some r)) =
      finish (reply ref "unchanged" r.revision) := by
  simp [decideSync, same]
  rfl

theorem missing_unbound_finishes (view bank : String) (ref : Ref) (finish : Finish) :
    applyAction view bank ref finish (decideSync none none) = finish (reply ref "absent" none) := rfl

end
end ProspectaSpec.Engine.Sources
