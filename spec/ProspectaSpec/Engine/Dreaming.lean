module
public import ProspectaSpec.Engine.Notes
public import ProspectaSpec.Engine.Ledger
public import ProspectaSpec.FFI.Dream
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
        | some today => Notes.persist n width today closeTransaction .create (some next)) closeTransaction

abbrev Continue := List String → Program

def record (s : Snapshot) (i : Item) (n : NoteView) (receipt : Option String) (next : Program) : Program :=
  let ctx := FFI.Dream.feedbackContext false s.request.profile.toString s.request i
  let ctx := match receipt with
    | none => ctx
    | some id => FFI.Dream.withReceipt ctx id
  Ledger.recordWith s.request.bank n.documentId "superseded" ctx.compress fun reply =>
    if reply.status == 200 then next else closeTransaction reply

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

def execute (s : Snapshot) : Program :=
  if s.request.dry then
    query "ROLLBACK" [] "failed to finish dream transaction" fun _ => .done (ok s.report)
  else s.items.foldr (applyItem s) (complete s) []

def profileSql := "SELECT profile, profile_config::text FROM banks WHERE bank_id = $1 FOR SHARE"

def load (r : Request) (limit : Nat) : Program :=
  query (FFI.Dream.snapshotSql "libpq") [r.bank, toString limit] "failed to load notes for dreaming" (fun rows =>
    match snapshot r rows.rows with
    | .error _ => abort "invalid dream snapshot"
    | .ok s => execute s) closeTransaction

def resolve (v : Value) (bank : String) (limit : Nat) : Program :=
  query profileSql [bank] "failed to load bank profile" (fun result => Id.run do
    if result.rows.isEmpty then return abort ("no such bank: " ++ bank) 404
    let #[#[some profile, some cfg]] := result.rows | return abort "invalid bank profile"
    let .ok raw := Json.parse (jsonText v) | return abort "invalid normalized request"
    let .ok bound := FFI.Dream.bindConfig raw profile cfg | return abort "invalid bank profile config"
    let .ok r := FFI.Dream.decodeRun bound | return abort "invalid dream policy"
    let some target := r.target | return load r limit
    return query profileSql [target] "failed to load target profile" (fun row => Id.run do
      if row.rows.isEmpty then return abort ("no such target bank: " ++ target) 404
      let #[#[some name, _]] := row.rows | return abort "invalid target profile"
      unless FFI.Dream.targetAllowed name do return abort ("target bank cannot be staging: " ++ target) 400
      return load r limit) closeTransaction) closeTransaction

def run (fallback : String) (body : Value) : Program := .utc fun now => Id.run do
  let some stamp := now | return .done (failure "clock unavailable")
  match Input.normalize body fallback (stamp.take 10).toString with
  | .error e => return .done (failure e 400)
  | .ok v =>
    let .str bank := VbmLlm.get v "bank_id" | return .done (failure "missing bank")
    let some limit := VbmLlm.nat? (VbmLlm.get v "limit") | return .done (failure "missing limit")
    return transaction fun _ => resolve v bank limit

end
end ProspectaSpec.Engine.Dreaming
