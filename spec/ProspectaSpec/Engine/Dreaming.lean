module
public import ProspectaSpec.Engine.Notes
public import ProspectaSpec.Engine.Ledger
public import ProspectaSpec.FFI.Dream
public import ProspectaSpec.Dream.Authority
public import Std.Data.HashMap

namespace ProspectaSpec.Engine.Dreaming
open LeanJson
open LeanJson.Compat (Json)
open ProspectaSpec.Dream ProspectaSpec.Dream.Run
@[expose] public section

inductive Outcome where
  | empty | noEligible | noProposals | incomplete | preview | blocked | applied
  deriving DecidableEq

def Outcome.code : Outcome → String
  | .empty => "empty"
  | .noEligible => "no_eligible"
  | .noProposals => "no_proposals"
  | .incomplete => "incomplete"
  | .preview => "preview"
  | .blocked => "blocked"
  | .applied => "applied"

structure Scan where
  limit : Nat
  scanned : Nat
  eligible : Nat
  more : Bool

/-- Decision 0002: one oldest-first batch is not a bank-wide pass. The
    lookahead is never decoded as a note or submitted to the planner. -/
def classify (scan : Scan) (dry : Bool) (items : List Item) : Outcome :=
  if items.isEmpty then
    if scan.more then .incomplete else if scan.scanned == 0 then .empty
    else if scan.eligible == 0 then .noEligible else .noProposals
  else if dry then .preview
  else if items.any (fun i => !(effects false i).isEmpty) then .applied else .blocked

theorem truncated_miss (scan : Scan) (dry : Bool) (h : scan.more = true) :
    classify scan dry [] = .incomplete := by simp [classify,h]

theorem applied_requires_effect (scan : Scan) (dry : Bool) (items : List Item)
    (h : classify scan dry items = .applied) :
    dry = false ∧ ∃ i ∈ items, effects false i ≠ [] := by
  unfold classify at h
  repeat' split at h
  all_goals simp_all

structure Snapshot where
  request : Request
  content : Std.HashMap String String
  items : List Item
  report : Json
  scan : Scan
  lastScannedId : Option String

def snapshot (r : Request) (limit : Nat) (rows : Array Row) : Except String Snapshot := do
  unless limit > 0 && rows.size ≤ limit + 1 do throw "invalid snapshot count"
  let mut content := {}
  let mut dates : Std.HashMap String String := {}
  let mut notes := #[]
  for row in rows.take limit do
    unless row.size == 14 do throw "invalid snapshot width"
    let (n, date) ← FFI.Dream.readRow row
    let some text := row[2]?.join | throw "missing document body"
    if n.documentId.isEmpty || content.contains n.documentId then throw "invalid snapshot identity"
    if let some d := date then dates := dates.insert n.documentId d
    content := Std.HashMap.insert content n.documentId text
    notes := notes.push n
  let (eligibleCount, items) := prepare r notes.toList
  unless items.all (fun i => i.decision.applied == !(effects r.dry i).isEmpty) do
    throw "inconsistent application plan"
  let lastId := notes.back?.map (·.documentId)
  return ⟨r, content, items, FFI.Dream.report r notes.toList dates items,
    ⟨limit,notes.size,eligibleCount,decide (limit < rows.size)⟩, lastId⟩

def abort (msg : String) (code := 500) : Program := closeTransaction (failure msg code)

def noTarget := abort "promotion target unavailable or staging evidence changed" 503

/-- The locked claim yields the actual tags, origin metadata and target width.
    No second connection, external promotion callback, or independent COMMIT. -/
def promote (s : Snapshot) (note : NoteView) (target : String) (next : String → Program) : Program := Id.run do
  let some text := s.content[note.documentId]? | return noTarget
  let digest := String.fromUTF8! (FFI.Digest.digestHex text.toUTF8)
  let key : List Cell := [target, note.source, digest]
  let status := match note.verificationStatus with
    | .verified => "verified" | .unverified => "unverified"
    | .harmful => "harmful" | .superseded => "superseded"
  let args := key ++ [some s.request.bank, some note.documentId, some text,
    some (toString note.used), some (toString note.harmful), some status]
  return query (FFI.Retain.locks "libpq") key "failed to lock target" (fun lock =>
    if selectRows (some lock) != some #[#[some ""]] then noTarget else
    .sql (FFI.Dream.promotionSql "libpq") args fun claim => Id.run do
      let some #[#[some metadata, some tags, some dim]] := selectRows claim | return noTarget
      let some width := dim.toNat? | return noTarget
      unless width > 0 && width ≤ 2147483647 do return noTarget
      let .ok md := parseFast metadata.toUTF8 | return noTarget
      let .ok ts := parseFast tags.toUTF8 | return noTarget
      let input := Value.obj [("source", .str note.source), ("content", .str text), ("tags", ts), ("metadata", md)]
      let .ok n := Notes.decode input target true | return noTarget
      return .today fun date => match date with
        | none => noTarget
        | some today => Notes.persist n width today closeTransaction .create next) closeTransaction

abbrev Continue := List String → Program

def record (s : Snapshot) (i : Item) (n : NoteView) (receipt : Option String) (next : Program) : Program :=
  let ctx := FFI.Dream.feedbackContext false s.request.profile.toString s.request i
  let ctx := match receipt with
    | none => ctx
    | some id => FFI.Dream.withReceipt ctx id
  Ledger.recordWith s.request.bank n.documentId .superseded ctx.compress fun result =>
    match result with
    | .ok _ => next
    | .error why => .sql "ROLLBACK" [] fun _ => Ledger.refuse why

def applyItem (s : Snapshot) (i : Item) (next : Continue) (ids : List String) : Program :=
  match effects s.request.dry i with
  | [.promote n target, .supersede origin] =>
    if n.documentId != origin.documentId then abort "inconsistent promotion" else
    promote s n target fun id => record s i origin (some id) (next (id :: ids))
  | actions => actions.foldr (fun action tail => match action with
    | .annotate n ds =>
      query (FFI.Dream.annotationSql false) [(FFI.Dream.mergeMetadata ds).compress, s.request.bank, n.documentId]
        "failed to update canonical note" (fun r => if r.tag == "UPDATE 1" && r.rows.isEmpty then tail else abort "merge target unavailable") closeTransaction
    | .supersede n => record s i n none tail
    | .promote .. => abort "missing promotion feedback") (next ids)

def refusal (code : Nat) (outcome msg : String) : Program :=
  .structured code (Json.mkObj [("error",.str msg),("outcome",.str outcome)]).compress

def nextAfterDocumentId (s : Snapshot) : Option String :=
  if s.request.dry && s.scan.more then s.lastScannedId else none

theorem next_after_only_incomplete_preview (s : Snapshot) (id : String)
    (h : nextAfterDocumentId s = some id) :
    s.request.dry = true ∧ s.scan.more = true ∧ s.lastScannedId = some id := by
  unfold nextAfterDocumentId at h
  split at h
  · simp_all
  · cases h

def publish (s : Snapshot) (report : Json) (receipt : Option Result) : Program :=
  let dry := s.request.dry
  if (if dry then rollbackConfirmed receipt else commitConfirmed receipt) then
    let nextField := match nextAfterDocumentId s with
      | some id => [("next_after_document_id", .str id)]
      | none => []
    let fields := Json.mkObj ([("outcome",.str (classify s.scan dry s.items).code),
      ("transaction",.str (if dry then "rolled_back" else "committed")),
      ("scan_complete",.bool (!s.scan.more)), ("scan_limit",.num s.scan.limit),
      ("notes_eligible",.num s.scan.eligible)] ++ nextField)
    .done (ok (report.mergeObj fields))
  else if dry then refusal 500 "rollback_unconfirmed" "failed to finish dream transaction"
  else refusal 500 "commit_unconfirmed" "failed to commit transaction"

theorem publication_requires_confirmation (s : Snapshot) (report : Json) (receipt : Option Result)
    (reply : Reply) (h : publish s report receipt = .done reply) :
    receipt = some ⟨if s.request.dry then "ROLLBACK" else "COMMIT", #[]⟩ := by
  cases dry : s.request.dry <;> simp [publish,dry] at h ⊢ <;>
    split at h <;> simp_all [refusal, rollbackConfirmed_iff, commitConfirmed_iff]

def complete (s : Snapshot) (ids : List String) : Program :=
  match FFI.Dream.finish s.report ids.reverse with
  | .error e => abort e
  | .ok report => .sql "COMMIT" [] (publish s report)

def denied := refusal 403 "denied" "dream apply not authorized"

def rollbackDenied := Program.sql "ROLLBACK" [] fun _ => denied

def execute (s : Snapshot) (g : Authority.Grants) : Program :=
  if s.request.dry then
    .sql "ROLLBACK" [] (publish s s.report)
  else if Authority.covers g s.request.bank s.items then
    s.items.foldr (applyItem s) (complete s) []
  else rollbackDenied

/-- P01: refuse the whole batch before any item, including provider effects. -/
theorem uncovered_rolls_back (s : Snapshot) (g : Authority.Grants)
    (apply : s.request.dry = false) (missing : Authority.covers g s.request.bank s.items = false) :
    execute s g = .sql "ROLLBACK" [] (fun _ => denied) := by
  simp [execute, apply, missing, rollbackDenied]

/-- Decision 0002, Preserve current operations: “Keep proposals separate from application.”
    A writable transaction is necessary, not sufficient, for apply. Read intent from
    the original wire value, not a default or a profile. Input.normalize also rejects
    malformed requests and duplicate fields before opening either transaction. -/
def previewOnly (body : Value) : Bool :=
  match VbmLlm.get body "dry_run" with
  | .bool false => false
  | _ => true

theorem writable_requires_explicit_apply (body : Value) (h : previewOnly body = false) :
    VbmLlm.get body "dry_run" = .bool false := by
  unfold previewOnly at h
  split at h <;> simp_all

example : previewOnly (.obj []) = true := by rfl
example : previewOnly (.obj [("dry_run", .bool false)]) = false := by rfl

-- PostgreSQL forbids FOR SHARE in read-only transactions. Preview both bank
-- profiles and the notes in the same snapshot; keep row locks for application.
def profileSql (dry : Bool) := "SELECT profile, profile_config::text FROM banks WHERE bank_id = $1" ++
  if dry then "" else " FOR SHARE"

def parseCursor (body : Value) (dry : Bool) : Except String (Option String) :=
  let field := VbmLlm.get body "after_document_id"
  if VbmLlm.isNull field then .ok none
  else if !dry then .error "after_document_id is only allowed on dry_run previews"
  else match VbmLlm.str? field with
    | none => .error "after_document_id must be a UUID string"
    | some raw => match FFI.Dream.uuid raw with
      | some id => .ok (some id)
      | none => .error "invalid after_document_id"

def load (r : Request) (limit : Nat) (cursor : Option String) (g : Authority.Grants) : Program :=
  let finishSnapshot := fun (result : Result) => Id.run do
    let some rows := selectRows (some result) | return abort "invalid dream snapshot"
    return match snapshot r limit rows with
    | .error _ => abort "invalid dream snapshot"
    | .ok s => execute s g
  match cursor with
  | none =>
    query (FFI.Dream.snapshotSql "libpq") [some r.bank, some (toString (limit+1))]
      "failed to load notes for dreaming" finishSnapshot closeTransaction
  | some id =>
    query FFI.Dream.anchorSql [some r.bank, some id] "failed to validate after_document_id" (fun result => Id.run do
      let some rows := selectRows (some result) | return abort "invalid dream anchor"
      if rows.isEmpty then return abort "after_document_id not found in bank" 400
      return query FFI.Dream.snapshotAfterSql [some r.bank, some (toString (limit+1)), some id]
        "failed to load notes for dreaming" finishSnapshot closeTransaction) closeTransaction

def resolve (v : Value) (bank : String) (limit : Nat) (cursor : Option String) (dry : Bool) (g : Authority.Grants) : Program :=
  query (profileSql dry) [bank] "failed to load bank profile" (fun result => Id.run do
    let some rows := selectRows (some result) | return abort "invalid bank receipt"
    if rows.isEmpty then return abort ("no such bank: " ++ bank) 404
    let #[#[some profile, some cfg]] := rows | return abort "invalid bank profile"
    let .ok raw := Json.parse (jsonText v) | return abort "invalid normalized request"
    let .ok bound := FFI.Dream.bindConfig raw profile cfg | return abort "invalid bank profile config"
    let .ok r := FFI.Dream.decodeRun bound | return abort "invalid dream policy"
    unless r.bank == bank && r.dry == dry do return abort "dream request binding changed"
    let some target := r.target | return load r limit cursor g
    if !dry && (bank, Authority.Action.promote target) ∉ g then return rollbackDenied
    return query (profileSql dry) [target] "failed to load target profile" (fun row => Id.run do
      let some targets := selectRows (some row) | return abort "invalid target receipt"
      if targets.isEmpty then return abort ("no such target bank: " ++ target) 404
      let #[#[some name, _]] := targets | return abort "invalid target profile"
      unless FFI.Dream.targetAllowed name do return abort ("target bank cannot be staging: " ++ target) 400
      return load r limit cursor g) closeTransaction) closeTransaction

def openSnapshot (body v : Value) (bank : String) (limit : Nat) (grants : Authority.Grants) : Program :=
  match parseCursor body (previewOnly body) with
  | .error e => .done (failure e 400)
  | .ok cursor =>
    if previewOnly body then beginChecked true fun _ => resolve v bank limit cursor true []
    else if grants.any (·.1 == bank) then beginChecked false fun _ => resolve v bank limit none false grants
    else denied

/-- Roadmap A05: “without weakening default denial”. With no deployment grants,
    even a literal apply request cannot emit BEGIN or any provider effect here. -/
theorem ungranted_apply (body v : Value) (bank : String) (limit : Nat)
    (h : VbmLlm.get body "dry_run" = .bool false)
    (hc : VbmLlm.isNull (VbmLlm.get body "after_document_id") = true) :
    openSnapshot body v bank limit [] = denied := by
  simp [openSnapshot, previewOnly, parseCursor, h, hc]

example : VbmLlm.get (.obj [("dry_run", .bool false)]) "dry_run" = .bool false := rfl

/-- Roadmap P01: “ordinary operation and previews do not initiate consolidation.”
    After validation, every non-apply input starts only a read-only snapshot,
    even if normalized fields differ. This proves the emitted SQL, assuming an
    idle session and faithful execution/receipts from PostgreSQL, not its enforcement. -/
theorem preview_opens_read_only (body v : Value) (bank : String) (limit : Nat) (g : Authority.Grants)
    (h : VbmLlm.get body "dry_run" ≠ .bool false)
    (hc : ∃ c, parseCursor body true = .ok c) :
    ∃ next, openSnapshot body v bank limit g =
      .sql "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY" [] next := by
  have dry : previewOnly body = true := by
    cases he : previewOnly body with
    | false => exact False.elim (h (writable_requires_explicit_apply body he))
    | true => rfl
  obtain ⟨c, hcur⟩ := hc
  unfold openSnapshot
  simp only [dry, hcur, ite_true]
  exact ⟨_, rfl⟩

/-- Witness: a valid preview request with an after_document_id cursor opens a read-only snapshot. -/
example : ∃ next, openSnapshot
    (.obj [("after_document_id", .str "00000000-0000-0000-0000-000000000001")])
    (.obj []) "trial" 1 [] =
    .sql "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY" [] next := by
  have hu := FFI.Dream.uuid_sample
  refine preview_opens_read_only _ _ _ _ _ (by intro h; cases h) ⟨some "00000000-0000-0000-0000-000000000001", ?_⟩
  simp [parseCursor, VbmLlm.get, VbmLlm.lookup, VbmLlm.go, VbmLlm.isNull, VbmLlm.str?, hu]

/-- Cursor outside preview is rejected before opening any transaction. -/
theorem cursor_rejected_outside_preview (body v : Value) (bank : String) (limit : Nat) (g : Authority.Grants)
    (h : VbmLlm.get body "dry_run" = .bool false)
    (hc : VbmLlm.isNull (VbmLlm.get body "after_document_id") = false) :
    openSnapshot body v bank limit g = .done (failure "after_document_id is only allowed on dry_run previews" 400) := by
  have dry : previewOnly body = false := by simp [previewOnly, h]
  simp [openSnapshot, dry, parseCursor, hc]

example : VbmLlm.get (.obj []) "dry_run" ≠ .bool false := by
  change Value.null ≠ Value.bool false
  intro h; cases h

def run (fallback : String) (body : Value) (grants : Authority.Grants) : Program := .utc fun now => Id.run do
  let some stamp := now | return .done (failure "clock unavailable")
  match Input.normalize body fallback (stamp.take 10).toString with
  | .error e => return .done (failure e 400)
  | .ok v =>
    let .str bank := VbmLlm.get v "bank_id" | return .done (failure "missing bank")
    let some limit := VbmLlm.nat? (VbmLlm.get v "limit") | return .done (failure "missing limit")
    return openSnapshot body v bank limit grants

end
end ProspectaSpec.Engine.Dreaming
