module

public import ProspectaSpec.Basic
public import ProspectaSpec.Cited.Types
public import ProspectaSpec.DreamCluster.Types

@[expose] public section

namespace ProspectaSpec.Stages

open ProspectaSpec
open ProspectaSpec.Cited
open ProspectaSpec.DreamCluster

/-! ## 1. Constants (`prospecta/stages.py`) -/

/-- Default Stage 2 reranker top-N (`prospecta/stages.py:RERANK_TOP_N`). -/
def defaultRerankTopN : Nat := 10

/-- Default Stage 2 reranker score floor `0.15 = 15 / 100` (`prospecta/stages.py:RERANK_MIN_SCORE`). -/
def defaultRerankMinScore : ExactRat :=
  { num := 15, den := 100, den_pos := by decide }

/-- Default near-copy token Jaccard threshold `0.88 = 88 / 100` (`prospecta/stages.py:NEAR_COPY_JACCARD`). -/
def defaultNearCopyJaccard : ExactRat :=
  { num := 88, den := 100, den_pos := by decide }

/-- Default near-copy embedding cosine threshold `0.90 = 90 / 100` (`prospecta/stages.py:NEAR_COPY_COSINE`). -/
def defaultNearCopyCosine : ExactRat :=
  { num := 90, den := 100, den_pos := by decide }

/-- Default Stage 3 sufficiency threshold `0.70 = 70 / 100` (`prospecta/stages.py:STAGE3_THRESHOLD`). -/
def defaultStage3Threshold : ExactRat :=
  { num := 70, den := 100, den_pos := by decide }

/-- Default cross-encoder batch token limit (`prospecta/stages.py:RERANK_BATCH_TOKENS`). -/
def defaultRerankBatchTokens : Nat := 32000

/-- Reason recorded when a date-only listing skips reranking (`prospecta/stages.py:DATE_ONLY_REASON`). -/
def dateOnlyReason : String := "date-only listing: nothing to rank"

/-- Supported rerank stages (`prospecta/stages.py:STAGES`). -/
def supportedStages : List String := ["cross_encoder"]

/-- Allowed top-level `recall_config` keys (`prospecta/stages.py:RECALL_CONFIG_KEYS`). -/
def recallConfigKeys : List String :=
  ["rerank", "depth", "models", "stage3_sufficiency", "stage0_gate", "expansion"]

/-- Allowed `recall_config.rerank` keys (`prospecta/stages.py:RERANK_KEYS`). -/
def rerankKeys : List String :=
  ["enabled", "stage", "model", "top_n", "timeout_s", "retries",
   "deduplicate_near_copies", "min_score", "min_rel_score"]

/-! ## 2. `recall_config` Schema & Validation (`prospecta/stages.py:validate_recall_config`) -/

/-- Validation errors raised by `validateRecallConfig`. -/
inductive RecallConfigError where
  | notAnObject
  | unknownKey (key : String)
  | invalidDepth (raw : String)
  | invalidSection (sectionName : String)
  | invalidBool (field : String)
  | invalidIntFloor (field : String) (floor : Int)
  | invalidPositiveNum (field : String)
  | invalidUnitInterval (field : String)
  | invalidHalfOpenUnitInterval (field : String)
  | emptyModelString (field : String)
  | invalidStage (raw : String)
  | missingStageWhenEnabled
  deriving Repr, DecidableEq, BEq, Inhabited

namespace RecallConfigError

def toString : RecallConfigError → String
  | .notAnObject => "recall_config must be an object"
  | .unknownKey k => s!"unknown recall_config key {k}"
  | .invalidDepth d => s!"depth must be one of ['deep', 'standard'], got {d}"
  | .invalidSection s => s!"{s} must be an object with allowed keys"
  | .invalidBool f => s!"{f} must be true or false"
  | .invalidIntFloor f fl => s!"{f} must be an integer >= {fl}"
  | .invalidPositiveNum f => s!"{f} must be a number > 0"
  | .invalidUnitInterval f => s!"{f} must be a number in [0, 1]"
  | .invalidHalfOpenUnitInterval f => s!"{f} must be a number in (0, 1]"
  | .emptyModelString f => s!"{f} must be a non-empty string"
  | .invalidStage s => s!"rerank.stage must be one of ('cross_encoder',), got {s}"
  | .missingStageWhenEnabled => "rerank.stage is required when rerank is enabled: one of ('cross_encoder',)"

end RecallConfigError

/-- `recall_config.models` section. -/
structure ModelsConfig where
  decisionModel : Option String := none
  queryWriterModel : Option String := none
  deriving Repr, DecidableEq, BEq, Inhabited

/-- `recall_config.stage3_sufficiency` section. -/
structure Stage3Config where
  enabled : Bool := false
  threshold : Option ExactRat := none
  deriving Repr, DecidableEq, BEq, Inhabited

/-- `recall_config.stage0_gate` section. -/
structure Stage0Config where
  enabled : Bool := true
  needsMemoryThreshold : Option ExactRat := none
  deriving Repr, DecidableEq, BEq, Inhabited

/-- `recall_config.expansion` section. -/
structure ExpansionConfig where
  maxSearches : Option Int := none
  maxConcurrency : Option Int := none
  deadlineS : Option ExactRat := none
  maxTokens : Option Int := none
  fallbackMinRel : Option ExactRat := none
  nearCopyCosine : Option ExactRat := none
  deriving Repr, DecidableEq, BEq, Inhabited

/-- `recall_config.rerank` section. -/
structure RerankConfig where
  enabled : Bool := false
  stage : Option String := none
  model : Option String := none
  topN : Option Int := none
  timeoutS : Option ExactRat := none
  retries : Option Int := none
  deduplicateNearCopies : Bool := true
  minScore : Option ExactRat := none
  minRelScore : Option ExactRat := none
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Typed representation of `banks.recall_config` (`prospecta/stages.py`). -/
structure RecallConfig where
  depth : Option String := none
  models : ModelsConfig := {}
  stage3Sufficiency : Stage3Config := {}
  stage0Gate : Stage0Config := {}
  expansion : ExpansionConfig := {}
  rerank : RerankConfig := {}
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Predicate: `r ∈ [0, 1]`. -/
def inUnitInterval (r : ExactRat) : Bool :=
  ExactRat.le ExactRat.zero r && ExactRat.le r ExactRat.one

/-- Predicate: `r ∈ (0, 1]`. -/
def inHalfOpenUnitInterval (r : ExactRat) : Bool :=
  ExactRat.lt ExactRat.zero r && ExactRat.le r ExactRat.one

/-- Validate optional `r ∈ [0, 1]`. -/
def checkOptUnitInterval (field : String) : Option ExactRat → Except RecallConfigError Unit
  | none => .ok ()
  | some r =>
    if inUnitInterval r then .ok () else .error (.invalidUnitInterval field)

/-- Validate optional `r ∈ (0, 1]`. -/
def checkOptHalfOpenUnitInterval (field : String) : Option ExactRat → Except RecallConfigError Unit
  | none => .ok ()
  | some r =>
    if inHalfOpenUnitInterval r then .ok () else .error (.invalidHalfOpenUnitInterval field)

/-- Validate optional `r > 0`. -/
def checkOptPositiveRat (field : String) : Option ExactRat → Except RecallConfigError Unit
  | none => .ok ()
  | some r =>
    if ExactRat.isPos r then .ok () else .error (.invalidPositiveNum field)

/-- Validate optional `n ≥ floor`. -/
def checkOptIntFloor (field : String) (floor : Int) : Option Int → Except RecallConfigError Unit
  | none => .ok ()
  | some n =>
    if floor ≤ n then .ok () else .error (.invalidIntFloor field floor)

/-- Validate optional non-empty string. -/
def checkOptNonEmptyStr (field : String) : Option String → Except RecallConfigError Unit
  | none => .ok ()
  | some s =>
    if !s.isEmpty then .ok () else .error (.emptyModelString field)

/-- Check optional `depth` field. -/
def checkOptDepth : Option String → Except RecallConfigError Unit
  | none => .ok ()
  | some d =>
    if (RecallDepth.ofString? d).isSome then .ok () else .error (.invalidDepth d)

/-- Check `rerank.enabled` and `rerank.stage` consistency. -/
def checkRerankStage (rr : RerankConfig) : Except RecallConfigError Unit :=
  match rr.stage with
  | none =>
    if rr.enabled then .error .missingStageWhenEnabled else .ok ()
  | some st =>
    if supportedStages.contains st then .ok () else .error (.invalidStage st)

/-- Validate a typed `RecallConfig`, mirroring `prospecta/stages.py:validate_recall_config`. -/
def validateRecallConfig (cfg : RecallConfig) : Except RecallConfigError RecallConfig := do
  checkOptDepth cfg.depth
  checkOptUnitInterval "stage3_sufficiency.threshold" cfg.stage3Sufficiency.threshold
  checkOptUnitInterval "stage0_gate.needs_memory_threshold" cfg.stage0Gate.needsMemoryThreshold
  checkOptIntFloor "expansion.max_searches" 1 cfg.expansion.maxSearches
  checkOptIntFloor "expansion.max_concurrency" 1 cfg.expansion.maxConcurrency
  checkOptIntFloor "expansion.max_tokens" 0 cfg.expansion.maxTokens
  checkOptPositiveRat "expansion.deadline_s" cfg.expansion.deadlineS
  checkOptUnitInterval "expansion.fallback_min_rel" cfg.expansion.fallbackMinRel
  checkOptHalfOpenUnitInterval "expansion.near_copy_cosine" cfg.expansion.nearCopyCosine
  checkOptNonEmptyStr "decision_model" cfg.models.decisionModel
  checkOptNonEmptyStr "query_writer_model" cfg.models.queryWriterModel
  checkOptNonEmptyStr "model" cfg.rerank.model
  checkOptIntFloor "rerank.top_n" 1 cfg.rerank.topN
  checkOptPositiveRat "rerank.timeout_s" cfg.rerank.timeoutS
  checkOptIntFloor "rerank.retries" 0 cfg.rerank.retries
  checkRerankStage cfg.rerank
  checkOptUnitInterval "min_rel_score" cfg.rerank.minRelScore
  checkOptUnitInterval "min_score" cfg.rerank.minScore
  return cfg

/-! ## 3. Word Tokenization & Greedy Near-Copy Deduplication (`deduplicate_near_copies`) -/

/-- Extract all maximal `\w+` tokens lowercased (ASCII), matching `re.findall(r"\w+", text.lower())`. -/
def wordTokensAux (curRev : List Char) (accRev : List String) : List Char → List String
  | [] =>
    let acc' :=
      if curRev.isEmpty then accRev
      else String.ofList (curRev.reverse.map toLowerAscii) :: accRev
    acc'.reverse
  | c :: cs =>
    if isWordChar c then
      wordTokensAux (c :: curRev) accRev cs
    else
      let acc' :=
        if curRev.isEmpty then accRev
        else String.ofList (curRev.reverse.map toLowerAscii) :: accRev
      wordTokensAux [] acc' cs

/-- Deduplicated lowercased `\w+` token list (`_words` in `prospecta/stages.py`). -/
def wordSet (text : String) : List String :=
  (wordTokensAux [] [] text.toList).eraseDups

/-- Safe lookup in `List String` returning `""` if out of bounds. -/
def getTextAt (texts : List String) (i : Nat) : String :=
  (texts[i]?).getD ""

/-- Strict Jaccard threshold predicate (`_jaccard(a, b) > threshold`). -/
def jaccardExceeds (a b : List String) (threshold : ExactRat) : Bool :=
  ExactRat.lt threshold (exactJaccard a b)

/-- Step of greedy near-copy deduplication:
    given `texts`, `threshold`, current `(survivors, collapsed)` and candidate index `i`,
    if `wordSet (getTextAt texts i)` is empty, keep `i` as a survivor;
    otherwise find the first `s ∈ survivors` with `jaccardExceeds (wordSet i) (wordSet s) threshold`,
    and either collapse `(i, s)` or append `i` to `survivors`. -/
def dedupStep (texts : List String) (threshold : ExactRat)
    (state : List Nat × List (Nat × Nat)) (i : Nat) : List Nat × List (Nat × Nat) :=
  let (survivors, collapsed) := state
  let toks := wordSet (getTextAt texts i)
  if toks.isEmpty then
    (survivors ++ [i], collapsed)
  else
    match survivors.find? (fun s => jaccardExceeds toks (wordSet (getTextAt texts s)) threshold) with
    | some twin => (survivors, collapsed ++ [(i, twin)])
    | none => (survivors ++ [i], collapsed)

/-- Pure specification of `prospecta/stages.py:deduplicate_near_copies`:
    processes `order` best-first, returning `(survivors, collapsed)` where `survivors` preserves
    relative order in `order` and `collapsed` maps each collapsed index to the first survivor
    whose token Jaccard exceeds `threshold`. -/
def deduplicateNearCopies (texts : List String) (order : List Nat)
    (threshold : ExactRat := defaultNearCopyJaccard) : List Nat × List (Nat × Nat) :=
  order.foldl (dedupStep texts threshold) ([], [])

/-! ## 4. Stage 2 Reranker Score-Floor / Top-N Cuts (`CrossEncoderReranker.rerank`) -/

/-- Rank-channel presence flags for a fused candidate (`doc.best.detail`). -/
structure RankFlags where
  exact : Bool := false
  lexical : Bool := false
  semantic : Bool := false
  date : Bool := false
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Pure view of a Stage 2 candidate `Item` (`prospecta/stages.py:Item`). -/
structure StageItem where
  documentId : String
  header : String := ""
  evidence : String := ""
  flags : RankFlags := {}
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Output of Stage 2 rerank cut (`CrossEncoderReranker.rerank`). -/
structure RerankCutOutcome where
  order : List Nat
  nBelowMinScore : Nat
  collapsed : List (Nat × Nat)
  nOverTopN : Nat
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Sort comparator for `(idx, score)` pairs: descending by `score`, then ascending by `idx`. -/
def scoredIdxLt (a b : Nat × ExactRat) : Bool :=
  if ExactRat.lt b.2 a.2 then true
  else if a.2.num * Int.ofNat b.2.den == b.2.num * Int.ofNat a.2.den then a.1 < b.1
  else false

/-- Simple stable insertion sort. -/
def sortBy {α : Type} (lt : α → α → Bool) : List α → List α
  | [] => []
  | x :: xs => insertSorted lt x (sortBy lt xs)
where
  insertSorted {α : Type} (lt : α → α → Bool) (x : α) : List α → List α
    | [] => [x]
    | y :: ys => if lt x y then x :: y :: ys else y :: insertSorted lt x ys

/-- Pure specification of `CrossEncoderReranker.rerank` post-scoring pipeline:
    1. Sort candidates by `(-score, index)`.
    2. Filter to `score ≥ minScore`.
    3. Optionally deduplicate near-copies over `items.map StageItem.evidence`.
    4. Truncate to `topN`. -/
def rerankCut (items : List StageItem) (scores : List (Nat × ExactRat))
    (minScore : ExactRat := defaultRerankMinScore) (topN : Nat := defaultRerankTopN)
    (deduplicate : Bool := true) (jaccardThreshold : ExactRat := defaultNearCopyJaccard) :
    RerankCutOutcome :=
  let ranked := sortBy scoredIdxLt scores
  let keptPairs := ranked.filter (fun p => ExactRat.le minScore p.2)
  let nBelow := ranked.length - keptPairs.length
  let keptIdx := keptPairs.map Prod.fst
  let (afterDedup, collapsed) :=
    if deduplicate then
      deduplicateNearCopies (items.map StageItem.evidence) keptIdx jaccardThreshold
    else
      (keptIdx, [])
  let order := afterDedup.take topN
  { order := order
    nBelowMinScore := nBelow
    collapsed := collapsed
    nOverTopN := afterDedup.length - order.length }

/-! ## 5. Date-Only Skip & Reranker Fallback (`is_date_only`, `run_reranker`) -/

/-- Pure specification of `prospecta/stages.py:is_date_only`:
    true iff `items` is non-empty and every item has `matchKind = some .date`. -/
def isDateOnly (items : List StageItem) : Bool :=
  !items.isEmpty &&
  items.all (fun it =>
    matchKind it.flags.exact it.flags.lexical it.flags.semantic it.flags.date == some .date)

/-- Result of invoking the underlying reranker transport/model. -/
inductive RerankCallResult where
  | ok (order : List Nat)
  | failed (error : String)
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Result of `runReranker` (`prospecta/stages.py:run_reranker`). -/
structure RerankRunResult where
  ordered : List StageItem
  applied : Bool
  skipped : Bool
  fallbackReason : Option String := none
  deriving Repr, DecidableEq, BEq, Inhabited

/-- Pure specification of `prospecta/stages.py:run_reranker`:
    - If `isDateOnly items`, skips reranking (`ordered = items`, `skipped = true`,
      `fallbackReason = some dateOnlyReason`).
    - Else if `callResult = .ok order`, reorders `items` by `order` (`applied = true`, `skipped = false`).
    - Else (`callResult = .failed err`), keeps fused order (`ordered = items`, `applied = false`,
      `skipped = false`, `fallbackReason = some ("fused order stands: " ++ err)`). -/
def runReranker (items : List StageItem) (callResult : RerankCallResult) : RerankRunResult :=
  if isDateOnly items then
    { ordered := items
      applied := false
      skipped := true
      fallbackReason := some dateOnlyReason }
  else
    match callResult with
    | .ok order =>
      { ordered := order.filterMap (fun i => items[i]?)
        applied := true
        skipped := false
        fallbackReason := none }
    | .failed err =>
      { ordered := items
        applied := false
        skipped := false
        fallbackReason := some ("fused order stands: " ++ err) }

end ProspectaSpec.Stages

end
