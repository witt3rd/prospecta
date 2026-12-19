module
public import ProspectaSpec.Engine.ReembedSql
public import ProspectaSpec.Engine.Files

namespace ProspectaSpec.Engine.Reembed
open SourceContract ChunkerRegistry LeanJson VbmLlm
open Files (num)
@[expose] public section

structure Request where
  source : String
  target : String
  model : String
  label : String
  width : Nat
  batch : Nat
  budget : Option Nat
  retries : Nat
  verify : Bool

def decode (v : Value) : Except String Request := do
  let field := fun key d => Files.opt (get v key) d
  let src ← field "source_bank" ""
  let dst ← field "target_bank" (defaultTargetBank src)
  unless isValidBankId src && isValidBankId dst && src != dst do throw "two distinct valid bank IDs required"
  -- The bank index uses pgvector HNSW over vector, not halfvec.
  let width ← FFI.DocRequest.bounded (get v "embedding_dim") 1 2000 defaultTargetDim "invalid target dimension"
  let batch ← FFI.DocRequest.bounded (get v "batch_size") 1 2147483647 defaultBatchSize "invalid batch size"
  let retries ← FFI.DocRequest.bounded (get v "retries") 0 22 6 "invalid retry count"
  let budget := nat? (get v "max_documents")
  if !isNull (get v "max_documents") && !budget.any (· > 0) then throw "invalid document budget"
  let model ← field "embed_model" ""
  let label ← field "embedding_model_id" model
  if model.trimAscii.isEmpty || !(label == model || label == s!"{model}@{width}") then
    throw "specify the target embedding model; label must match model and width"
  let flag := fun k => match get v k with
    | .null => Except.ok false
    | .bool b => .ok b
    | _ => .error "invalid migration flag"
  let verify ← flag "verify_only"
  let confirmed ← flag "confirm_backup"
  unless verify != confirmed do throw "choose --verify-only or confirm a verified backup and rehearsal"
  if verify && budget.isSome then throw "verification always checks the whole bank"
  return ⟨src,dst,model,label,width,batch,budget,retries,verify⟩

structure Run extends Request where
  profile : String
  config : String

def Run.params (r : Run) : List Cell := [r.source,r.target,toString r.width,r.label,r.profile,r.config]

structure Progress where
  copied : Nat := 0
  chunks : Nat := 0
  batches : Nat := 0
  retries : Nat := 0

structure Doc where
  id : String
  version : String
  input : Notes.IndexInput
  chunks : List ParagraphChunk
  done : Bool

def layout (offset : Nat) (chunks : List ParagraphChunk) : String :=
  String.intercalate "," (chunks.map fun c => s!"{c.ordinal}:{offset+c.charStart}:{offset+c.charEnd}")

/-- An origin marker with missing or mismatched chunks is not completion. -/
def covered (matching actual : Cell) (expected : String) :=
  matching == some "t" && actual.getD "" == expected

theorem gap_refused (matching : Cell) (expected : String) (h : expected ≠ "") :
    covered matching none expected = false := by simp [covered, Ne.symm h]

example : covered (some "t") none "0:0:3" = false := by decide

def document (r : Run) (row : Row) : Option Doc := do
  let #[some id,some version,some text,some md,some tags,targetId,matching,actual] := row | none
  let projection := Retain.Frontmatter.project text []
  let .ok chunks := chunkParagraphs projection.body | none
  if targetId.isSome then
    guard (covered matching actual (layout projection.offset chunks))
  return ⟨id,version,⟨r.target,projection.body,projection.offset,md,tags⟩,chunks,targetId.isSome⟩

abbrev Continue := Progress → Program

def advance (p : Progress) (chunks : Nat) (next : Continue) (receipt : Option Result) :=
  if receipt.any (·.tag == "COMMIT") then next {p with copied := p.copied+1, chunks := p.chunks+chunks}
  else Program.done (failure "document commit not confirmed; rerun migration")

-- A rollback tag can be delivered as a successful libpq command.
theorem rollback_never_counts (p : Progress) (n : Nat) (next : Continue) :
    advance p n next (some ⟨"ROLLBACK",#[]⟩) = .done (failure "document commit not confirmed; rerun migration") := rfl

def save (r : Run) (d : Doc) (vectors : List String) (p : Progress) (next : Continue) : Program :=
  transaction fun abort =>
    query lockBanks r.params "bank lock failed" (fun banks =>
      if banks.rows.size != 1 then abort (failure "bank binding changed" 409) else
      query copyDoc [r.source,r.target,d.id,d.version] "cannot copy document; rerun after checking target" (fun row =>
        match row.rows with
        | #[#[some id]] => query copyAccounting [r.source,r.target,d.id,id] "accounting copy failed" (fun _ =>
            Notes.insertChunks d.input id d.chunks abort (.sql "COMMIT" [] (advance p d.chunks.length next)) (some vectors)) abort
        | _ => abort (failure "source changed during migration" 409)) abort) abort

abbrev Embedded := Progress → List String → Program

def send (r : Run) (guardArgs : List Cell) (texts : List String) (resume : Option (List String) → Program) :=
  query beforeSend guardArgs "cannot check migration scope" fun result =>
    if result.rows == #[#[some "1"]] then .embed texts r.width resume
    else .done (failure "source or target changed before embedding" 409)

def attempt (r : Run) (guardArgs : List Cell) (texts : List String) (next : Embedded) (p : Progress) : List ExactRat → Program
  | [] => send r guardArgs texts fun result => match result with
    | some vs => next {p with batches := p.batches+1} vs
    | none => .done (failure "embedding failed; resume the same migration" 503)
  | delay :: delays => send r guardArgs texts fun result => match result with
    | some vs => next {p with batches := p.batches+1} vs
    | none => .sleep (delay.num.toNat / delay.den) fun _ =>
      attempt r guardArgs texts next {p with retries := p.retries+1} delays

def group (r : Run) (docs : List Doc) (p : Progress) (next : Continue) : Program :=
  let texts := docs.flatMap fun d => d.chunks.map ParagraphChunk.content
  let write : Embedded := docs.foldr (fun d (rest : Embedded) state vectors =>
    save r d (vectors.take d.chunks.length) state fun updated => rest updated (vectors.drop d.chunks.length))
    (fun state vs => if vs.isEmpty then next state else .done (failure "unexpected extra vectors"))
  let delays := retrySchedule (.ofNat 1000) r.retries
  let guardArgs := r.params ++ [some (pgArray (docs.map Doc.id)), some (pgArray (docs.map Doc.version))]
  (embedBatches r.batch texts).foldr (fun batch (rest : Embedded) state prior =>
    attempt r guardArgs batch (fun updated vs => rest updated (prior ++ vs)) state delays) write p []

def load (r : Run) (keys : List String) (next : List Doc → Program) (fail : Finish) : Program :=
  query page [r.source,r.target,toString r.width,pgArray keys] "cannot inspect document coverage" (fun result => Id.run do
    let some docs := result.rows.toList.mapM (document r) | return fail (failure "target data or chunks differ from source" 409)
    if docs.map Doc.id != keys then return fail (failure "source membership changed" 409)
    return next docs) fail

def report (r : Run) (p : Progress) (total remaining : Nat) := Reply.mk 200 (jsonText (.obj [
  ("source_bank",.str r.source),("target_bank",.str r.target),("documents_total",num total),
  ("documents_already_done",num (total-remaining-p.copied)),("documents_migrated",num p.copied),
  ("chunks_inserted",num p.chunks),("embed_batches",num p.batches),("embed_retries",num p.retries),
  ("remaining",num remaining),("verified",.bool (remaining == 0))]))

def inspectIds (r : Run) (finish : Finish) (next : List String → Program) :=
  query ids r.params "bank check failed" (fun rows =>
    if rows.rows.isEmpty then finish (failure "target is missing or incompatible" 409)
    else next (rows.rows.toList.filterMap fun row => row[0]?.join)) finish

-- Re-read every completed document and its chunk layout in one database
-- snapshot. An origin marker or a previous success count alone is insufficient.
def audit (r : Run) (p : Progress) := transaction fun finish =>
  query "SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY" [] "audit snapshot failed" (fun _ =>
    query policy [r.source,r.target] "audit policy check failed" (fun status =>
      if status.rows[0]?.bind (fun row => row[4]?.join) != some "t" then finish (failure "bank contents changed" 409) else
      inspectIds r finish fun keys =>
        (embedBatches r.batch keys).foldr (fun batch (rest : Nat → Program) pending =>
          load r batch (fun ds => rest (pending+(ds.filter (!·.done)).length)) finish)
          (fun pending => finish (report r p keys.length pending)) 0) finish) finish

def copyAll (r : Run) := inspectIds r .done fun keys =>
  (embedBatches r.batch keys).foldr (fun batch (rest : Continue) state =>
    if r.budget.any (· ≤ state.copied) then audit r state else
    load r batch (fun docs =>
      let todo := docs.filter (!·.done)
      let selected := r.budget.elim todo fun n => todo.take (n-state.copied)
      group r selected state rest) .done) (audit r) {}

def start (req : Request) := query policy [req.source,req.target] "source check failed" fun result => Id.run do
  if result.rows.isEmpty then return .done (failure "source bank not found" 404)
  let #[#[some profile,some cfg,mission,retain,some "t"]] := result.rows
    | return .done (failure "unsupported source or unrelated target; use an isolated note bank" 409)
  let r : Run := ⟨req,profile,cfg⟩
  if req.verify then return audit r {}
  let some kind := BankProfile.ofString? profile | return .done (failure "invalid profile")
  let .ok config := FFI.ProfilePolicy.decodeStoredProfileConfig cfg | return .done (failure "invalid profile")
  unless FFI.ProfilePolicy.recallAllowed profile cfg do return .done (failure "source does not allow recall" 403)
  return .embeddingModel fun model =>
    if model != some req.model then .done (failure "configured embedder must match target model" 409) else
    Banks.insert {bank := req.target, model := req.label, mission, retainMission := retain, profile := kind, config}
      req.width (query claim r.params "cannot bind target" fun _ => copyAll r)

end
end ProspectaSpec.Engine.Reembed
