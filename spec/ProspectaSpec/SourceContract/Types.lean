module

public import ProspectaSpec.Basic

@[expose] public section

namespace ProspectaSpec.SourceContract

open ProspectaSpec

/-! ## 1. Constants & Identifier Validation (`prospecta/source.py`, `prospecta/db/queries.py`) -/

/-- Default indexing concurrency (`prospecta/source.py:DEFAULT_INDEX_CONCURRENCY`). -/
def defaultIndexConcurrency : Nat := 8

/-- Maximum indexing concurrency (`prospecta/source.py:MAX_INDEX_CONCURRENCY`). -/
def maxIndexConcurrency : Nat := 32

/-- Clamp requested concurrency to `[1, MAX_INDEX_CONCURRENCY]` (`prospecta/source.py:default_concurrency`). -/
def clampConcurrency (n : Int) : Nat :=
  if n ≤ 1 then 1
  else if n ≥ Int.ofNat maxIndexConcurrency then maxIndexConcurrency
  else n.toNat

/-- Default view list (`prospecta/source.py:DEFAULT_VIEWS`). -/
def defaultViews : List String := ["records"]

/-- Fixed contract columns (`prospecta/source.py:SOURCE_COLUMNS`). -/
def sourceColumns : List String :=
  ["kind", "record_id", "revision", "title", "text",
   "person", "project", "created_date", "audience_key", "deleted_at"]

/-- ASCII letter `A-Z` or `a-z`. -/
def isAsciiLetter (c : Char) : Bool :=
  ('A' ≤ c && c ≤ 'Z') || ('a' ≤ c && c ≤ 'z')

/-- ASCII digit `0-9`. -/
def isAsciiDigit (c : Char) : Bool :=
  '0' ≤ c && c ≤ '9'

/-- First character of a SQL identifier (`[A-Za-z_]`). -/
def isIdentStart (c : Char) : Bool :=
  isAsciiLetter c || c == '_'

/-- Continuation character of a SQL identifier (`[A-Za-z0-9_]`). -/
def isIdentCont (c : Char) : Bool :=
  isIdentStart c || isAsciiDigit c

/-- Character allowed in a bank identifier (`[A-Za-z0-9_-]`). -/
def isBankIdChar (c : Char) : Bool :=
  isIdentCont c || c == '-'

/-- Pure specification of `prospecta/source.py:_IDENT` (`^[A-Za-z_][A-Za-z0-9_]{0,62}$`). -/
def isValidIdent (s : String) : Bool :=
  match s.toList with
  | [] => false
  | c :: cs => cs.length ≤ 62 && isIdentStart c && cs.all isIdentCont

/-- Pure specification of `prospecta/db/queries.py:_BANK_ID_PATTERN` (`^[a-zA-Z0-9_-]{1,63}$`). -/
def isValidBankId (s : String) : Bool :=
  let cs := s.toList
  1 ≤ cs.length && cs.length ≤ 63 && cs.all isBankIdChar

/-- Source configuration (`prospecta/source.py:SourceConfig`). -/
structure SourceConfig where
  schema : String
  views : List String := defaultViews
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Errors raised by `SourceConfig` validation (`prospecta/source.py:SourceContractError`). -/
inductive SourceIdentError where
  | invalidSchema (name : String)
  | invalidView (name : String)
  deriving Repr, DecidableEq, BEq, Inhabited

namespace SourceIdentError

def toString : SourceIdentError → String
  | .invalidSchema name => s!"invalid source schema '{name}'"
  | .invalidView name => s!"invalid source view '{name}'"

end SourceIdentError

/-- Validate a `SourceConfig` (`prospecta/source.py:SourceConfig.__post_init__`). -/
def validateSourceConfig (cfg : SourceConfig) : Except SourceIdentError SourceConfig :=
  if !isValidIdent cfg.schema then
    .error (.invalidSchema cfg.schema)
  else
    match cfg.views.find? (fun v => !isValidIdent v) with
    | some bad => .error (.invalidView bad)
    | none => .ok cfg

def isAsciiWs (c : Char) : Bool :=
  c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\x0b' || c == '\x0c'

def trimWs (s : String) : String :=
  String.ofList (((s.toList.dropWhile isAsciiWs).reverse.dropWhile isAsciiWs).reverse)

/-- Construct `SourceConfig` from `(schema?, views?)` (`prospecta/source.py:SourceConfig.from_env`),
    returning `none` when `schema` is missing/empty (after trimming) and defaulting empty `views` to `["records"]`. -/
def sourceConfigFromEnv (schemaRaw : Option String) (viewsRaw : List String) :
    Option (Except SourceIdentError SourceConfig) :=
  let schema := trimWs (schemaRaw.getD "")
  if schema.isEmpty then
    none
  else
    let views := (viewsRaw.map trimWs).filter (fun v => !v.isEmpty)
    let views' := if views.isEmpty then defaultViews else views
    some (validateSourceConfig { schema := schema, views := views' })

/-- Pure specification of `prospecta/source.py:document_record_id`. -/
def documentRecordId (project title : String) : String :=
  let esc (s : String) : String :=
    String.ofList (s.toList.flatMap fun c =>
      if c == '\\' then ['\\', '\\']
      else if c == '"' then ['\\', '"']
      else [c])
  "doc:[\"" ++ esc project ++ "\", \"" ++ esc title ++ "\"]"

/-- Pure specification of `prospecta/source.py:ref_metadata` key-value pairs. -/
def refMetadata (kind recordId revision : String)
    (person project audienceKey createdDate : Option String := none) :
    List (String × String) :=
  let base := [("kind", kind), ("record_id", recordId), ("revision", revision)]
  let addOpt (acc : List (String × String)) (k : String) (v? : Option String) : List (String × String) :=
    match v? with
    | some v => if v.isEmpty then acc else acc ++ [(k, v)]
    | none => acc
  let acc1 := addOpt base "person" person
  let acc2 := addOpt acc1 "project" project
  let acc3 := addOpt acc2 "audience_key" audienceKey
  addOpt acc3 "created_date" createdDate

/-! ## 2. Coverage Partition (`prospecta/source.py:SourceIndexer.coverage`) -/

/-- A host view row `(kind, project, record_id, revision, deleted)`. -/
structure HostRow where
  kind : String
  project : Option String := none
  recordId : String
  revision : String
  deleted : Bool := false
  deriving Repr, DecidableEq, BEq, Inhabited

/-- A derived `source_refs` row `(kind, project, record_id, revision)`. -/
structure DerivedRef where
  kind : String
  project : Option String := none
  recordId : String
  revision : String
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Classification of a `(kind, record_id)` pair for Coverage accounting. -/
inductive CoverageClass where
  | indexed
  | missing
  | stale
  | orphaned
  | ignored   -- deleted in host and no derived ref exists
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Per-`(kind, project)` coverage summary (`prospecta/source.py:Coverage`). -/
structure CoverageSummary where
  kind : String
  project : Option String := none
  live : Nat := 0
  indexed : Nat := 0
  missing : List String := []
  stale : List String := []
  orphaned : List String := []
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Classify one host row against an optional derived revision `haveRev?`. -/
def classifyHostRow (row : HostRow) (haveRev? : Option String) : CoverageClass :=
  if row.deleted then
    match haveRev? with
    | some _ => .orphaned
    | none => .ignored
  else
    match haveRev? with
    | none => .missing
    | some haveRev =>
      if haveRev == row.revision then .indexed else .stale

/-- Classify an unmatched derived ref (not present in `host`) given optional live document revision `docRev?`. -/
def classifyUnmatchedDerived (docRev? : Option String) (haveRev : String) : CoverageClass :=
  match docRev? with
  | none => .orphaned
  | some docRev => if docRev == haveRev then .indexed else .stale

/-- Pure Coverage tally for a single `(kind, project)` bucket over host rows and
    unmatched derived document states (`(record_id, haveRev, docRev?)`). -/
def tallyCoverage (kind : String) (project : Option String)
    (hostEntries : List (HostRow × Option String))
    (unmatchedDerived : List (String × String × Option String)) : CoverageSummary :=
  let init : CoverageSummary := { kind := kind, project := project }
  let afterHost := hostEntries.foldl (fun c (row, haveRev?) =>
    match classifyHostRow row haveRev? with
    | .orphaned => { c with orphaned := c.orphaned ++ [row.recordId] }
    | .ignored => c
    | .missing => { c with live := c.live + 1, missing := c.missing ++ [row.recordId] }
    | .stale => { c with live := c.live + 1, stale := c.stale ++ [row.recordId] }
    | .indexed => { c with live := c.live + 1, indexed := c.indexed + 1 }
  ) init
  unmatchedDerived.foldl (fun c (rid, haveRev, docRev?) =>
    match classifyUnmatchedDerived docRev? haveRev with
    | .orphaned => { c with orphaned := c.orphaned ++ [rid] }
    | .indexed => { c with live := c.live + 1, indexed := c.indexed + 1 }
    | .stale => { c with live := c.live + 1, stale := c.stale ++ [rid] }
    | .missing | .ignored => c
  ) afterHost

/-! ## 3. Embed-Migration Batching & Backoff (`prospecta/_embed_migrate.py`) -/

/-- Default target embedding dimension (`prospecta/_embed_migrate.py:DEFAULT_TARGET_DIM`). -/
def defaultTargetDim : Nat := 1536

/-- Default embed batch size (`prospecta/_embed_migrate.py:BATCH_SIZE`). -/
def defaultBatchSize : Nat := 128

/-- Metadata key recording resumable migration provenance (`prospecta/_embed_migrate.py:MIGRATED_FROM_KEY`). -/
def migratedFromKey : String := "migrated_from_document_id"

/-- Default target bank name (`prospecta/_embed_migrate.py:default_target_bank`). -/
def defaultTargetBank (sourceBank : String) : String :=
  s!"{sourceBank}-v2"

/-- Exponential backoff delay `baseDelay * 2^attempt` (`prospecta/_embed_migrate.py:retrying_embed`). -/
def backoffDelay (baseDelay : ExactRat) (attempt : Nat) : ExactRat :=
  ExactRat.mul baseDelay (ExactRat.ofNat (2 ^ attempt))

/-- Full retry delay schedule `[backoffDelay baseDelay 0, ..., backoffDelay baseDelay (retries - 1)]`. -/
def retrySchedule (baseDelay : ExactRat) (retries : Nat) : List ExactRat :=
  (List.range retries).map (backoffDelay baseDelay)

/-- Split `texts` into contiguous batches of size `≤ batchSize` (`prospecta/_embed_migrate.py:_embed_all`). -/
def embedBatches {α : Type} (batchSize : Nat) (xs : List α) : List (List α) :=
  if h : batchSize = 0 then
    []
  else
    match xs with
    | [] => []
    | x :: xt =>
      have hpos : 0 < batchSize := Nat.pos_of_ne_zero h
      have hdrop : ((x :: xt).drop batchSize).length < (x :: xt).length := by
        simp only [List.length_drop, List.length_cons]
        omega
      (x :: xt).take batchSize :: embedBatches batchSize ((x :: xt).drop batchSize)
termination_by xs.length

/-- Minimal representation of a source document for resumable migration planning. -/
structure MigrationDoc where
  docId : String
  contentHash : String
  chunkCount : Nat
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Filter source documents to those not yet migrated (`migrated_from_document_id` absent in target). -/
def pendingDocs (sourceDocs : List MigrationDoc) (migratedIds : List String) : List MigrationDoc :=
  sourceDocs.filter (fun d => !migratedIds.contains d.docId)

/-- Apply optional `max_documents` budget to a pending document list. -/
def budgetedDocs (pending : List MigrationDoc) (maxDocs? : Option Nat) : List MigrationDoc :=
  match maxDocs? with
  | none => pending
  | some b => pending.take b

/-- Group budgeted pending documents into run groups such that each group accumulates
    at least `batchSize` chunks (unless the remaining documents run out),
    matching `prospecta/_embed_migrate.py:migrate_bank`'s inner grouping loop. -/
def takeGroupAux (batchSize : Nat) (acc : List MigrationDoc) (texts : Nat) :
    List MigrationDoc → List MigrationDoc × List MigrationDoc
  | [] => (acc, [])
  | d :: ds =>
    let acc' := acc ++ [d]
    let texts' := texts + d.chunkCount
    if texts' ≥ batchSize then (acc', ds)
    else takeGroupAux batchSize acc' texts' ds

private theorem takeGroupAux_snd_length_le (batchSize : Nat) (acc : List MigrationDoc)
    (texts : Nat) (xs : List MigrationDoc) :
    (takeGroupAux batchSize acc texts xs).2.length ≤ xs.length := by
  induction xs generalizing acc texts with
  | nil => simp [takeGroupAux]
  | cons y ys ih =>
    unfold takeGroupAux
    dsimp
    split
    · exact Nat.le_succ _
    · exact Nat.le_trans (ih _ _) (Nat.le_succ _)

def planMigrationGroups (batchSize : Nat) (docs : List MigrationDoc) : List (List MigrationDoc) :=
  match docs with
  | [] => []
  | d :: ds =>
    let res := takeGroupAux batchSize [] 0 (d :: ds)
    have hrest : res.2.length < (d :: ds).length := by
      dsimp [res, takeGroupAux]
      split
      · simp
      · exact Nat.lt_succ_of_le (takeGroupAux_snd_length_le batchSize [d] (0 + d.chunkCount) ds)
    res.1 :: planMigrationGroups batchSize res.2
termination_by docs.length

end ProspectaSpec.SourceContract

end
