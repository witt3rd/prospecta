module
public import ProspectaSpec.Engine.RecallMerge

namespace ProspectaSpec.Engine.Expansion
open LeanJson VbmLlm Expand
@[expose] public section

def degraded (issue : Issue) := Program.done (response [] [] "" [issue])

def checkBank (p : Plan) (next : Program) : Program :=
  .sql Search.bankSql [p.base.bank] fun info =>
    if info.map (·.rows) == some p.base.authorization then next
    else withheld .bank

inductive Receipt where
  | completed (run : Run)
  | late
  | failed

/-- Native worker contract (`native/engine.c:worker`): exactly two cells.
    Only a successful slot has a body. A parseable payload cannot override
    the worker's status or promote a malformed receipt into a clean miss. -/
def receipt (index : Nat) (spec : SearchSpec) (row : Row) : Receipt :=
  match row.toList with
  | [some "ok", some body] => (unpack index spec body).elim .failed .completed
  | [some "late", _] => .late
  | _ => .failed

-- `tests/RecallContract.lean` supplies both successful and failed slots with
-- identical nonempty payloads. The host must still associate slots by index.
theorem completed_requires_success (index : Nat) (spec : SearchSpec) (row : Row) (run : Run)
    (h : receipt index spec row = .completed run) :
    ∃ body, row.toList = [some "ok", some body] ∧ unpack index spec body = some run := by
  unfold receipt at h
  generalize row.toList = xs at h ⊢
  split at h
  · rename_i body
    cases he : unpack index spec body <;> simp_all
  · contradiction
  · contradiction

theorem failed_never_releases (index : Nat) (spec : SearchSpec) (payload : Cell) :
    receipt index spec #[some "failed", payload] = .failed := rfl

def joined (p : Plan) (specs : List SearchSpec) (issues : List Issue) (rows : Array Row) : Program := Id.run do
  if rows.size != specs.length then return degraded .parallel
  let mut runs := #[]
  let mut late := #[]
  let mut problems := issues
  for (spec, i) in specs.zipIdx do
    match receipt (i+1) spec rows[i]! with
    | .late => late := late.push (i+1)
    | .failed => problems := problems ++ [.searchFailed (i+1)]
    | .completed result =>
      runs := runs.push result
      problems := problems ++ result.fallbacks
  if runs.isEmpty then return .done (response [] [] "" problems none late.toList)
  let searches := runs.toList
  let final := searches.foldr (fun r tail =>
    if r.items.isEmpty then tail else
    Search.recheckWith (restrict p r.spec) (r.items.map Prod.snd).toArray (rollbackWithheld .evidence) fun _ => tail)
    (merge p searches problems late.toList)
  return query "BEGIN" [] "failed to validate recall" fun _ =>
    .sql Search.bankSql [p.base.bank] fun info =>
      if info.map (·.rows) == some p.base.authorization then final
      else rollbackWithheld .bank

def launch (p : Plan) (issues : List Issue) (body : Cell) : Program := Id.run do
  let ctx := Terms.scan p.input.prompt
  let parsed := body.bind (parse p ctx)
  let planned := parsed.getD [{query := p.input.prompt}]
  let problems := if parsed.isNone then issues ++ [.writerFallback] else issues
  if planned.isEmpty then return .done (response [] [] "" problems (some .noTerms))
  let (specs, _) := guardTerms planned ctx.verbatim
  let jobs := (specs.map (child p)).toArray
  return .elapsed fun elapsed =>
    if elapsed ≥ p.budget then .done (response [] [] "" problems none (List.range' 1 specs.length))
    else .parallel jobs (min specs.length p.workers) (p.budget - elapsed) (joined p specs problems)

def write (p : Plan) (issues : List Issue) : Program := .elapsed fun elapsed =>
  let remaining := p.budget - elapsed
  let budget := min (p.budget / 2) (remaining - p.budget / 4)
  if budget == 0 then launch p issues none else
  .model .writer fun transport => match transport with
  | none => launch p issues none
  | some configured =>
    let model := Provider.writer.selectModel p.writer configured
    if model.isEmpty then launch p issues none else
    checkBank p (.post .writer (writerRequest p model) budget fun r => launch p issues r.body)

/-- skills/recall/SKILL.md §1: a task is never gated. Missing or malformed
    gate output is not permission to suppress a search. -/
def skip (task : Bool) (threshold : ExactRat) (score : Option ExactRat) : Bool :=
  !task && score.any (fun s => ExactRat.lt s threshold)

theorem task_not_skipped (threshold : ExactRat) (score : Option ExactRat) : skip true threshold score = false := rfl
theorem missing_not_skipped (task : Bool) (threshold : ExactRat) : skip task threshold none = false := by cases task <;> rfl
example : skip false ExactRat.one (some ExactRat.zero) = true := by decide

def gate (p : Plan) : Program :=
  if p.input.task || !p.gate then write p [] else
  .model .decision fun transport => match transport with
  | none => write p [.gateUnavailable]
  | some configured =>
    let model := Provider.decision.selectModel p.decision configured
    .elapsed fun elapsed =>
    if elapsed ≥ p.budget then write p [.gateLate] else
    .post .decision (gateRequest p model) (min (p.budget - elapsed) (max 1 (p.budget * 3 / 10))) fun result =>
      let score := result.body.bind verdict
      if skip p.input.task p.threshold score then .done (response [] [] "" [] (some .gate))
      else write p (if score.isNone then [.gateFailed] else [])

def run (i : Input) : Program := Id.run do
  if i.prompt.trimAscii.isEmpty then return .done (response [] [] "" [] (some .emptyPrompt))
  let bank := i.base.bank
  return .utc fun stamp => Id.run do
    let some date := stamp.bind (fun s => parseDay (s.take 10).toString false) | return degraded .clock
    return .sql Search.bankSql [bank] fun info => Id.run do
      let some r := info | return degraded .bank
      if r.rows.isEmpty then return .done (Banks.missing bank)
      let #[#[some id, some width, some profile, some policy, some config]] := r.rows | return degraded .bank
      unless id == bank && FFI.ProfilePolicy.recallAllowed profile policy do return withheld .denied
      let some dim := width.toNat? | return degraded .width
      unless dim > 0 && dim ≤ 2147483647 do return degraded .width
      let .ok cfg := Compat.Json.parse config | return degraded .config
      let .obj _ := cfg | return degraded .config
      let base := { i.base with config := cfg, authorization := r.rows }
      match options i base dim date with
      | .error e => return .done (failure e 400)
      | .ok p => return .sql "SELECT channel_config::text FROM banks WHERE bank_id=$1" [bank] fun result => Id.run do
        let some #[#[some channels]] := result.map (·.rows) | return degraded .channels
        let .ok (.arr entries) := parseFast channels.toUTF8 | return degraded .channelConfig
        if !entries.isEmpty && !entries.any (fun v => text v "name" == "hybrid_chunk" && get v "enabled" != .bool false) then
          return degraded .hybrid
        return gate p

end
end ProspectaSpec.Engine.Expansion
