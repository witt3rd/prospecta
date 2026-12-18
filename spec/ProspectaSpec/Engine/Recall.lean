module
public import ProspectaSpec.Engine.RecallMerge

namespace ProspectaSpec.Engine.Expansion
open LeanJson VbmLlm Expand
@[expose] public section

def degraded (msg : String) := Program.done (response [] [] "" [msg])

def checkBank (p : Plan) (next : Program) : Program :=
  .sql Search.bankSql [p.base.bank] fun info =>
    if info.map (·.rows) == some p.base.authorization then next
    else .done (failure "bank policy changed" 503)

def joined (p : Plan) (specs : List SearchSpec) (issues : List String) (rows : Array Row) : Program := Id.run do
  if rows.size != specs.length then return degraded "parallel_search_unavailable"
  let mut runs := #[]
  let mut late := #[]
  let mut problems := issues
  for (spec, i) in specs.zipIdx do
    let row := rows[i]!
    if row[0]?.join == some "late" then
      late := late.push (i+1)
      continue
    let some result := row[1]?.join.bind (unpack (i+1) spec) | do
      problems := problems ++ [s!"search_{i+1}_failed"]
      continue
    runs := runs.push result
    problems := problems ++ result.fallbacks
  if runs.isEmpty then return .done (response [] [] "" problems none late.toList)
  let searches := runs.toList
  let final := searches.foldr (fun r tail =>
    if r.items.isEmpty then tail else
    Search.recheck (restrict p r.spec) (r.items.map Prod.snd).toArray fun _ => tail)
    (merge p searches problems.eraseDups late.toList)
  return query "BEGIN" [] "failed to validate recall" fun _ =>
    .sql Search.bankSql [p.base.bank] fun info =>
      if info.map (·.rows) == some p.base.authorization then final
      else Search.finish (failure "bank policy changed" 503)

def launch (p : Plan) (issues : List String) (body : Cell) : Program := Id.run do
  let ctx := Terms.scan p.input.prompt
  let parsed := body.bind (parse p ctx)
  let planned := parsed.getD [{query := p.input.prompt}]
  let problems := if parsed.isNone then issues ++ ["writer_fallback"] else issues
  if planned.isEmpty then return .done (response [] [] "" problems "no_terms")
  let (specs, _) := guardTerms planned ctx.verbatim
  let jobs := (specs.map (child p)).toArray
  return .elapsed fun elapsed =>
    if elapsed ≥ p.budget then .done (response [] [] "" problems none (List.range' 1 specs.length))
    else .parallel jobs (min specs.length p.workers) (p.budget - elapsed) (joined p specs problems)

def write (p : Plan) (issues : List String) : Program := .elapsed fun elapsed =>
  let remaining := p.budget - elapsed
  let budget := min (p.budget / 2) (remaining - p.budget / 4)
  if budget == 0 then launch p issues none else
  .model .writer fun transport => match transport with
  | none => launch p issues none
  | some configured =>
    let model := p.writer.getD configured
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
  | none => write p ["gate_unavailable"]
  | some configured =>
    let model := p.decision.getD (if configured.isEmpty then "typesafe/jev-1.14" else configured)
    .elapsed fun elapsed =>
    if elapsed ≥ p.budget then write p ["gate_late"] else
    .post .decision (gateRequest p model) (min (p.budget - elapsed) (max 1 (p.budget * 3 / 10))) fun result =>
      let score := result.body.bind verdict
      if skip p.input.task p.threshold score then .done (response [] [] "" [] "gate")
      else write p (if score.isNone then ["gate_failed"] else [])

def run (i : Input) : Program := Id.run do
  if i.prompt.trimAscii.isEmpty then return .done (response [] [] "" [] "empty_prompt")
  let bank := i.base.bank
  return .utc fun stamp => Id.run do
    let some date := stamp.bind (fun s => parseDay (s.take 10).toString false) | return degraded "clock_unavailable"
    return .sql Search.bankSql [bank] fun info => Id.run do
      let some r := info | return degraded "bank_unavailable"
      if r.rows.isEmpty then return .done (Banks.missing bank)
      let #[#[some id, some width, some profile, some policy, some config]] := r.rows | return degraded "bank_unavailable"
      unless id == bank && FFI.ProfilePolicy.recallAllowed profile policy do return .done (failure "recall not allowed" 403)
      let some dim := width.toNat? | return degraded "invalid_embedding_width"
      unless dim > 0 && dim ≤ 2147483647 do return degraded "invalid_embedding_width"
      let .ok cfg := Compat.Json.parse config | return degraded "invalid_recall_config"
      let .obj _ := cfg | return degraded "invalid_recall_config"
      let base := { i.base with config := cfg, authorization := r.rows }
      match options i base dim date with
      | .error e => return .done (failure e 400)
      | .ok p => return .sql "SELECT channel_config::text FROM banks WHERE bank_id=$1" [bank] fun result => Id.run do
        let some #[#[some channels]] := result.map (·.rows) | return degraded "channel_config_unavailable"
        let .ok (.arr entries) := parseFast channels.toUTF8 | return degraded "invalid_channel_config"
        if !entries.isEmpty && !entries.any (fun v => text v "name" == "hybrid_chunk" && get v "enabled" != .bool false) then
          return degraded "hybrid_channel_disabled"
        return gate p

end
end ProspectaSpec.Engine.Expansion
