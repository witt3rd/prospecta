module
public import ProspectaSpec.Engine.Search
public import ProspectaSpec.Expand.Terms

namespace ProspectaSpec.Engine.Expansion
open LeanJson VbmLlm Expand
@[expose] public section

def num (n : Nat) := Value.num (OpenAI.natNumber n)
def text (v : Value) (k : String) := (str? (get v k)).getD ""

structure Input where
  base : Search.Request
  prompt : String
  last : String
  task : Bool
  own : String
  options : Value

def decode (raw : Value) (bank : String) : Except String Input := do
  let .obj fields := raw | throw "request body must be a JSON object"
  let task := get raw "task"
  let isTask := !isNull task
  let prompt ← if isTask then do
      let title := text task "title"
      let ask := text task "ask"
      if title.trimAscii.isEmpty || ask.trimAscii.isEmpty then throw "task needs a title and an ask"
      pure (String.intercalate "\n" ([title, ask, text task "done"].filter (!·.isEmpty)))
    else do
      let some s := str? (get raw "prompt") | throw "prompt or task is required"
      pure s
  if prompt.contains '\x00' then throw "invalid prompt"
  let own := (str? (get raw "project")).getD (text task "project")
  let kept := fields.filter fun p => !["task", "prompt", "questions", "query", "limit", "project", "max_tokens"].contains p.1
  let search ← Search.alias (.obj (("query", .str "expansion") :: kept)) false
  let base ← Search.decode search bank
  return ⟨base, prompt, text raw "agent_last", isTask, own, raw⟩

structure Plan where
  input : Input
  base : Search.Request
  dim : Nat
  today : SimpleDate
  maximum : Nat
  workers : Nat
  tokens : Nat
  budget : Nat
  gate : Bool
  threshold : ExactRat
  fallback : ExactRat
  cosine : ExactRat
  writer : Cell
  decision : Cell

def options (i : Input) (base : Search.Request) (dim : Nat) (today : SimpleDate) : Except String Plan := do
  let .ok cfg := parseFast base.config.compress.toUTF8 | throw "invalid bank configuration"
  let x := get cfg "expansion"
  let gate := get cfg "stage0_gate"
  let models := get cfg "models"
  let choose := fun k fallback => if isNull (get i.options k) then fallback else get i.options k
  let natural := fun k defaultVal minimum => do
    let value := choose k (get x k)
    if isNull value then pure defaultVal else do
      let some n := nat? value | throw ("invalid " ++ k)
      if n < minimum || n > 2147483647 then throw ("invalid " ++ k)
      pure n
  let fraction := fun k stored fallback => do
    match choose k stored with
    | .null => pure fallback
    | .num n => match Rerank.score n with
      | some s => pure s
      | none => throw ("invalid " ++ k)
    | _ => throw ("invalid " ++ k)
  let budget ← match choose "deadline" (get x "deadline_s") with
    | .null => pure 7000
    | .num n => do
      let some t := Rerank.decimal n | throw "invalid deadline"
      pure (t.num.toNat * 1000 / t.den)
    | _ => throw "invalid deadline"
  -- PostgreSQL statement_timeout uses a signed 32-bit millisecond value.
  unless budget > 0 && budget ≤ 2147483647 do throw "invalid deadline"
  let on ← match choose "gate" (get gate "enabled") with
    | .null => pure true
    | .bool b => pure b
    | _ => throw "invalid gate"
  let cosine ← fraction "near_copy_cosine" (get x "near_copy_cosine") Stages.defaultNearCopyCosine
  unless cosine.isPos do throw "invalid near_copy_cosine"
  let base ← match get i.options "min_score" with
    | .null => pure base
    | .num n => do
      unless (Rerank.score n).isSome do throw "invalid min_score"
      let .ok value := Compat.Json.parse (jsonText (.num n)) | throw "invalid min_score"
      let rr := base.config.getObjValD "rerank"
      let cfg := base.config.setObjVal! "rerank" (rr.mergeObj (Compat.Json.mkObj [("min_score", value)]))
      pure {base with config := cfg}
    | _ => throw "invalid min_score"
  let half : ExactRat := ⟨1,2,by decide⟩
  return { input := i, base, dim, today, budget, cosine, gate := on && !i.task
           maximum := ← natural "max_searches" 20 1, workers := ← natural "max_concurrency" 8 1
           tokens := ← natural "max_tokens" 0 0
           fallback := ← fraction "fallback_min_rel" (get x "fallback_min_rel") half
           threshold := ← fraction "needs_memory_threshold" (get gate "needs_memory_threshold") half
           writer := str? (choose "query_writer_model" (get models "query_writer_model"))
           decision := base.decision.or (str? (get models "decision_model")) }

def gateRequest (p : Plan) (model : String) : String :=
  let state := Value.obj [("agent_last", .str p.input.last), ("new_lines", .arr [.str p.input.prompt])]
  let criterion := Value.obj [("true", .str "Earlier context is needed."), ("false", .str "No memory needed.")]
  let q := Value.obj [("type", .str "noul"), ("criteria", criterion), ("instructions", .str
    "Does answering new_lines need earlier notes or decisions outside agent_last? Skip greetings, go-aheads, acknowledgements and live-state questions.")]
  jsonText (.obj [("model", .str model), ("state", state), ("questions", .obj [("needs_memory", q)])])

def verdict (body : String) : Option ExactRat := do
  let .ok v := parseFast body.toUTF8 | none
  guard (isNull (get v "error"))
  let .num n := get (get (get v "answers") "needs_memory") "noul" | none
  Rerank.score n

def writerRequest (p : Plan) (model : String) : String :=
  let n := (Terms.words p.input.prompt).length
  let count := if p.input.task then max 8 (min 20 (n / 15)) else if n ≤ 30 then 3 else if n ≤ 80 then 5 else if n ≤ 200 then 8 else 12
  let system := "Write searches for surrounding memory context, never an answer. Return only JSON: {\"searches\":[{\"query\":\"...\",\"terms\":[],\"date_from\":null,\"date_to\":null}]}. Resolve follow-ups from agent_last. Each query stands alone. Cover distinct earlier work, entities, decisions and artifacts. Terms are verbatim names, identifiers and quoted phrases only, never common words. Use ISO dates only if the question asks what happened within a period, not for a deadline or current task. In doubt use no window."
  let prompt := jsonText (.obj [("prompt", .str p.input.prompt), ("project", .str p.input.own),
    ("kind", .str (if p.input.task then "task" else "chat")), ("today", .str p.today.toIso),
    ("agent_last", .str (if p.input.task then "" else p.input.last)),
    ("suggested_searches", num (min p.maximum count)), ("max_searches", num p.maximum)])
  let req : OpenAI.Request := {model, stream := some false, messages := [.system system, .user prompt]}
  jsonText req.encode

def parse (p : Plan) (ctx : Terms.Context) (body : String) : Option (List SearchSpec) := do
  let raw ← Answer.completedJson body
  let .arr entries := (if let .arr _ := raw then raw else get raw "searches") | none
  let mut specs := #[]
  let mut dropped := false
  for entry in entries do
    let asked := match get entry "terms" with
      | .arr xs => Terms.once (((xs.filterMap str?).map Terms.clean).filter fun t => t.length ≤ 200 && !t.contains '\x00')
      | _ => []
    let terms := asked.filter (Terms.keep ctx)
    let q := Terms.clean ((str? entry).getD (text entry "query"))
    let query := if q.isEmpty then String.intercalate " " (terms.map (Terms.strip "\"")) else q
    if query.isEmpty || query.contains '\x00' then
      dropped := dropped || (!asked.isEmpty && terms.isEmpty)
      continue
    let (lo,hi) := cleanWindow (str? (get entry "date_from")) (str? (get entry "date_to")) p.today
    let spec : SearchSpec := ⟨query, terms, lo, hi⟩
    unless specs.any (fun old => old.query.toLower == query.toLower && old.terms.map normTerm == terms.map normTerm && old.dateFrom == lo && old.dateTo == hi) do
      specs := specs.push spec
    if specs.size ≥ p.maximum then break
  guard (!specs.isEmpty || dropped)
  return specs.toList

end
end ProspectaSpec.Engine.Expansion
