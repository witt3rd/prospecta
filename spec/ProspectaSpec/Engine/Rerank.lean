module
public import ProspectaSpec.Engine.Notes
public import ProspectaSpec.Engine.ProviderSettings
public import ProspectaSpec.FFI.Lookup
public import ProspectaSpec.FFI.Stages
public import ProspectaSpec.Scorecut.Types
public import VbmLlm.OpenAI.Request
public import ProspectaSpec.ExactRat

namespace ProspectaSpec.Engine.Rerank
open LeanJson VbmLlm Lookup Stages Scorecut
@[expose] public section

def instruction := "Instruct: Retrieve memory records that directly answer or provide factual background for the query, honoring exact names, dates, and quoted phrases.\nQuery: "

/-- USER_STORIES.md, Ranking value: only the query changes. Use the same
    formatted text for batch costing and every actual provider request. -/
def formatQuery (format : QueryFormat) (query : String) : String :=
  match format with
  | .plain => query
  | .instruct => instruction ++ query

theorem query_formats (q : String) :
    formatQuery .plain q = q ∧ formatQuery .instruct q = instruction ++ q ∧
    formatQuery ({} : RerankConfig).queryFormat q = instruction ++ q := ⟨rfl, rfl, rfl⟩

def stageItem (h : Hit) : StageItem :=
  let fields := [some (if h.source.isEmpty then h.document else h.source), h.date, h.person]
  { documentId := h.document, evidence := h.content,
    header := String.intercalate " | " (fields.filterMap id), flags := { date := h.why == some .date } }

def request (model q : String) (texts : List String) : String :=
  jsonText (.obj [("model", .str model), ("query", .str q), ("documents", .arr (texts.map Value.str)),
    ("top_n", .num (OpenAI.natNumber texts.length))])

/-- Decode a nonnegative decimal exactly. Refuse exponents outside
    the finite binary64 wire range before constructing a power of ten. -/
def decimal (n : Number) : Option ExactRat := do
  guard (!n.neg)
  let exponent := match n.exp with
    | none => 0
    | some (_, d, ds) => digitsVal ds d.val
  guard (exponent ≤ 340)
  let .ok j := Compat.Json.parse (jsonText (.num n)) | none
  let .ok s := FFI.Codec.decodeExactRat j | none
  return s

def score (n : Number) (divisor : Nat := 1) : Option ExactRat := do
  let normalized := ExactRat.divNat (← decimal n) divisor
  guard (inUnitInterval normalized)
  return normalized

/-- Restore request order rather than trusting provider sort order. Equal
    length plus a row for every index excludes omissions and duplicates. -/
def decode (size : Nat) (body : String) : Option (List (ExactRat × Number)) := do
  let .ok v := parseFast body.toUTF8 | none
  let .arr results := get v "results" | none
  guard (isNull (get v "error") && results.length == size)
  (List.range size).mapM fun i => do
    let row ← results.find? fun r => nat? (get r "index") == some i
    let .num raw := get row "relevance_score" | none
    return (← score raw, raw)

abbrev Scores := List (ExactRat × Number)

def attempt (post : Remote) (payload : String) (size timeout : Nat) (next : Option Scores → Program) : Nat → Program
  | 0 => post .rerank payload timeout fun r => next (r.body.bind (decode size))
  | retries+1 => post .rerank payload timeout fun r =>
    let left := timeout - r.elapsedMs
    if (r.status == 429 || r.status == 503) && left ≥ 500 then
      attempt post payload size left next retries
    else next (r.body.bind (decode size))

def batches (post : Remote) (cfg : RerankConfig) (model q : String) (failed : Program) (next : Scores → Program) :
    List (List String) → Scores → Program
  | [], scores => next scores
  | batch :: rest, scores =>
    let t := cfg.timeoutS.getD (ExactRat.ofNat 4)
    let ms := (t.num.toNat * 1000 / t.den)
    if ms == 0 || ms > 2147483647 then failed else
    attempt post (request model q batch) batch.length ms (fun receipt => match receipt with
      | none => failed
      | some part => batches post cfg model q failed next rest (scores ++ part)) (cfg.retries.getD 1).toNat

def cut (cfg : RerankConfig) (hits : List Hit) (scores : Scores) (automatic : Bool) : List Hit :=
  let indexed := scores.zipIdx.map fun (s,i) => (i,s.1)
  let out := rerankCut (hits.map stageItem) indexed (cfg.minScore.getD defaultRerankMinScore)
    (if automatic then hits.length else (cfg.topN.getD defaultRerankTopN).toNat) cfg.deduplicateNearCopies
  out.order.filterMap fun i => do
    let h ← hits[i]?
    let (_, n) ← scores[i]?
    return { h with relevance := some n }

inductive Fallback where
  | invalidConfig | unavailable | failed

def Fallback.code : Fallback → String
  | .invalidConfig => "invalid_rerank_config"
  | .unavailable => "reranker_unavailable"
  | .failed => "reranker_failed"

abbrev Ranked := List Hit → Option Fallback → Program

def run (post : Remote) (config : Compat.Json) (overrideModel : Option String) (depth : Option RecallDepth) (query : String) (hits : List Hit)
    (next : Ranked) (automatic := false) : Program := Id.run do
  if hits.isEmpty || isDateOnly (hits.map stageItem) then return next hits none
  let .ok cfg := FFI.Stages.parseRerankSection (config.getObjValD "rerank")
    | return next hits (some .invalidConfig)
  if !cfg.enabled || cfg.stage != some "cross_encoder" then return next hits none
  return .model .rerank fun configured => Id.run do
    let some model := configured | return next hits (some .unavailable)
    let model := Provider.rerank.selectModel (overrideModel.or cfg.model) model
    let q := formatQuery cfg.queryFormat query
    let bankDepth := (config.getObjValD "depth").getStr?.toOption.bind RecallDepth.ofString?
    let pool := relCut (fun h : Hit => (score h.score).getD ExactRat.zero)
      (poolMinRel depth cfg.minRelScore bankDepth) hits
    let texts := (pool.map stageItem).map fun it => it.header ++ "\n" ++ it.evidence
    let parts := splitBatches estimateTokens (rerankBatchTokens - estimateTokens q) texts
    return batches post cfg model q (next hits (some .failed)) (fun scores => next (cut cfg pool scores automatic) none) parts []

end
end ProspectaSpec.Engine.Rerank
