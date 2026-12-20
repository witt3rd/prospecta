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

structure Snapshot where
  request : Request
  content : Std.HashMap String String
  items : List Item
  report : Json

def snapshot (r : Request) (rows : Array Row) : Except String Snapshot := do
  let mut content := {}
  let mut dates : Std.HashMap String String := {}
  let mut notes := #[]
  for row in rows do
    unless row.size == 14 do throw "invalid snapshot width"
    let (n, date) ← FFI.Dream.readRow row
    let some text := row[2]?.join | throw "missing document body"
    if let some d := date then dates := dates.insert n.documentId d
    content := Std.HashMap.insert content n.documentId text
    notes := notes.push n
  let items := plan r notes.toList
  return ⟨r, content, items, FFI.Dream.report r notes.toList dates items⟩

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
  return query (FFI.Retain.locks "libpq") key "failed to lock target" (fun _ =>
    .sql (FFI.Dream.promotionSql "libpq") args fun claim => Id.run do
      let some #[#[some metadata, some tags, some dim]] := claim.map (·.rows) | return noTarget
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
        "failed to update canonical note" (fun r => if r.tag == "UPDATE 1" then tail else abort "merge target unavailable") closeTransaction
    | .supersede n => record s i n none tail
    | .promote .. => abort "missing promotion feedback") (next ids)

def complete (s : Snapshot) (ids : List String) : Program :=
  match FFI.Dream.finish s.report ids.reverse with
  | .error e => abort e
  | .ok report => closeTransaction (ok report)

def denied := failure "dream apply not authorized" 403

def execute (s : Snapshot) (g : Authority.Grants) : Program :=
  if s.request.dry then
    query "ROLLBACK" [] "failed to finish dream transaction" fun _ => .done (ok s.report)
  else if Authority.covers g s.request.bank s.items then
    s.items.foldr (applyItem s) (complete s) []
  else closeTransaction denied

/-- P01: refuse the whole batch before any item, including provider effects. -/
theorem uncovered_rolls_back (s : Snapshot) (g : Authority.Grants)
    (apply : s.request.dry = false) (missing : Authority.covers g s.request.bank s.items = false) :
    execute s g = .sql "ROLLBACK" [] (fun _ => .done denied) := by
  simp [execute, apply, missing]; rfl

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

def load (r : Request) (limit : Nat) (g : Authority.Grants) : Program :=
  query (FFI.Dream.snapshotSql "libpq") [r.bank, toString limit] "failed to load notes for dreaming" (fun rows =>
    match snapshot r rows.rows with
    | .error _ => abort "invalid dream snapshot"
    | .ok s => execute s g) closeTransaction

def resolve (v : Value) (bank : String) (limit : Nat) (dry : Bool) (g : Authority.Grants) : Program :=
  query (profileSql dry) [bank] "failed to load bank profile" (fun result => Id.run do
    if result.rows.isEmpty then return abort ("no such bank: " ++ bank) 404
    let #[#[some profile, some cfg]] := result.rows | return abort "invalid bank profile"
    let .ok raw := Json.parse (jsonText v) | return abort "invalid normalized request"
    let .ok bound := FFI.Dream.bindConfig raw profile cfg | return abort "invalid bank profile config"
    let .ok r := FFI.Dream.decodeRun bound | return abort "invalid dream policy"
    unless r.bank == bank && r.dry == dry do return abort "dream request binding changed"
    let some target := r.target | return load r limit g
    if !dry && (bank, Authority.Action.promote target) ∉ g then return closeTransaction denied
    return query (profileSql dry) [target] "failed to load target profile" (fun row => Id.run do
      if row.rows.isEmpty then return abort ("no such target bank: " ++ target) 404
      let #[#[some name, _]] := row.rows | return abort "invalid target profile"
      unless FFI.Dream.targetAllowed name do return abort ("target bank cannot be staging: " ++ target) 400
      return load r limit g) closeTransaction) closeTransaction

def openSnapshot (body v : Value) (bank : String) (limit : Nat) (grants : Authority.Grants) : Program :=
  if previewOnly body then beginChecked true fun _ => resolve v bank limit true []
  else if grants.any (·.1 == bank) then beginChecked false fun _ => resolve v bank limit false grants
  else .done denied

/-- Roadmap A05: “without weakening default denial”. With no deployment grants,
    even a literal apply request cannot emit BEGIN or any provider effect here. -/
theorem ungranted_apply (body v : Value) (bank : String) (limit : Nat)
    (h : VbmLlm.get body "dry_run" = .bool false) :
    openSnapshot body v bank limit [] = .done denied := by
  simp [openSnapshot, previewOnly, h]

example : VbmLlm.get (.obj [("dry_run", .bool false)]) "dry_run" = .bool false := rfl

/-- Roadmap P01: “ordinary operation and previews do not initiate consolidation.”
    After validation, every non-apply input starts only a read-only snapshot,
    even if normalized fields differ. This proves the emitted SQL, assuming an
    idle session and faithful execution/receipts from PostgreSQL, not its enforcement. -/
theorem preview_opens_read_only (body v : Value) (bank : String) (limit : Nat) (g : Authority.Grants)
    (h : VbmLlm.get body "dry_run" ≠ .bool false) :
    ∃ next, openSnapshot body v bank limit g =
      .sql "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY" [] next := by
  have dry : previewOnly body = true := by
    cases he : previewOnly body with
    | false => exact False.elim (h (writable_requires_explicit_apply body he))
    | true => rfl
  unfold openSnapshot
  simp only [dry, ite_true]
  exact ⟨_, rfl⟩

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
