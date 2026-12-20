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

inductive Outcome where
  | indexed (revision : String) (items : Nat)
  | unchanged (revision : String)
  | removed (revision : String)
  | absent
  deriving DecidableEq

def Outcome.fields : Outcome → String × Cell × Nat
  | .indexed rev n => ("indexed", some rev, n)
  | .unchanged rev => ("unchanged", some rev, 0)
  | .removed rev => ("removed", some rev, 0)
  | .absent => ("absent", none, 0)

def reply (ref : Ref) (outcome : Outcome) : Reply :=
  let (status, revision, items) := outcome.fields
  ok (.mkObj [("kind", .str ref.kind), ("record_id", .str ref.id), ("status", .str status),
    ("revision", FFI.ProfilePolicy.optStrJson revision), ("items", .num (Int.ofNat items))])

def deleteSql := "DELETE FROM documents d USING source_refs r
 WHERE r.bank_id=$1 AND r.kind=$2 AND r.record_id=$3 AND r.document_id=$4::uuid
 AND r.revision=$5 AND " ++ anchorValid

def retire (bank : String) (ref : Ref) (old : Binding) (finish : Finish) (next : Program) : Program :=
  query deleteSql [bank, ref.kind, ref.id, old.document, old.revision] "failed to retire source" (fun result =>
    if result.tag == "DELETE 1" && result.rows.isEmpty then next else finish (failure "source binding changed" 409)) finish

def anchorSql := "INSERT INTO documents (bank_id,source,original_text,content_hash,document_metadata,created_on,person,source_kind)
 VALUES ($1,$2,'',$3,$4::jsonb,$5::date,$6,$7) RETURNING id::text"

def referenceSql := "INSERT INTO source_refs (bank_id,kind,record_id,revision,document_id,person,project,created_date,audience_key)
 VALUES ($1,$2,$3,$4,$5::uuid,$6,$7,$8::date,$9)"

def store (view bank : String) (ref : Ref) (r : Record) (dim : Nat) (finish : Finish) : Program :=
  let md := r.metadata
  let input : Notes.IndexInput := ⟨bank, r.body, 0, md, "{}"⟩
  query anchorSql [bank,r.kind ++ ":" ++ r.id,r.digest,md,r.date,r.person,r.kind] "failed to create anchor" (fun result => Id.run do
    let #[#[some id]] := result.rows | return finish (failure "missing anchor receipt")
    unless result.tag == "INSERT 0 1" && !id.isEmpty do return finish (failure "invalid anchor receipt")
    return Notes.indexThen input id dim finish fun count =>
      -- The host can change without participating in Prospecta's advisory lock.
      -- Reject a stale projection instead of publishing it after provider I/O.
      load view ref finish fun current =>
        if current != some r then finish (failure "source changed during indexing" 409) else
        query referenceSql [bank,r.kind,r.id,r.revision,id,r.person,r.project,r.date,r.audience]
          "failed to bind source" (fun receipt =>
            if receipt.tag == "INSERT 0 1" && receipt.rows.isEmpty then finish (reply ref (.indexed r.revision count))
            else finish (failure "reference insert not confirmed")) finish) finish

def applyAction (view bank : String) (ref : Ref) (finish : Finish) : Action → Program
  | .absent => finish (reply ref .absent)
  | .unchanged rev => finish (reply ref (.unchanged rev))
  | .retire old => retire bank ref old finish (finish (reply ref (.removed old.revision)))
  | .replace old r =>
    query Banks.checkSql [bank] "failed to read bank" (fun result => Id.run do
      let some rows := selectRows (some result) | return finish (failure "invalid bank receipt")
      if rows.isEmpty then return finish (Banks.missing bank)
      let #[#[some width]] := rows | return finish (failure "invalid bank receipt")
      let some dim := width.toNat? | return finish (failure "invalid bank dimension")
      unless dim > 0 && dim ≤ 2147483647 do return finish (failure "invalid bank dimension")
      let write := store view bank ref r dim finish
      match old with
      | some b => return retire bank ref b finish write
      | none => return write) finish

def sync (view bank : String) (ref : Ref) (remove := false) : Program := transaction fun finish =>
  let key := ref.key bank
  query "SELECT pg_advisory_xact_lock(hashtextextended('source:'||$1::text||':'||$2::text||':'||$3::text,0))"
    key "source lock failed" (fun lock =>
    if selectRows (some lock) != some #[#[some ""]] then finish (failure "source lock not confirmed") else
    query ("SELECT r.revision,d.id::text FROM source_refs r LEFT JOIN documents d ON " ++ anchorValid ++
      " WHERE r.bank_id=$1 AND r.kind=$2 AND r.record_id=$3 FOR UPDATE OF r")
      key "source lookup failed" (fun result => Id.run do
        let old ← match selectRows (some result) with
          | some #[] => pure none
          | some #[#[some revision,some id]] => pure (some (Binding.mk revision id))
          | some #[#[some _,none]] => return finish (failure "invalid source binding" 409)
          | _ => return finish (failure "invalid source reference")
        let run := fun record => applyAction view bank ref finish (decideSync old record)
        return if remove then run none else load view ref finish run) finish) finish

-- docs/source-contract.md, Indexing interface: "same revision -> unchanged".
-- After the read and lock, no provider or mutation is possible on this branch.
theorem unchanged_finishes (view bank : String) (ref : Ref) (finish : Finish) (old : Binding) (r : Record)
    (same : old.revision = r.revision) :
    applyAction view bank ref finish (decideSync (some old) (some r)) =
      finish (reply ref (.unchanged r.revision)) := by
  simp [decideSync, same]
  rfl

theorem missing_unbound_finishes (view bank : String) (ref : Ref) (finish : Finish) :
    applyAction view bank ref finish (decideSync none none) = finish (reply ref .absent) := rfl

end
end ProspectaSpec.Engine.Sources
