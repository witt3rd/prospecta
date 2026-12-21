import ProspectaSpec.Engine.Evaluate

open ProspectaSpec Engine LeanJson VbmLlm

-- A transport success is not evidence that synthesis succeeded. The fixture
-- uses the production OpenAI decoder, not a second parser or a live model.
def hit : Lookup.Hit := ⟨"d", "fixture", "Copper lantern", none, none, none, none, none,
  none, none, OpenAI.natNumber 1, none, none, "chunk", none⟩

def response (claims : String) : String :=
  jsonText (.obj [("choices", .arr [.obj [("index", .num (OpenAI.natNumber 0)),
    ("finish_reason", .str "stop"), ("message", .obj [("role", .str "assistant"),
      ("content", .str ("{\"claims\":" ++ claims ++ "}"))])]])])

def main : IO Unit := do
  let good := r#"{"text":"Copper","n":1,"quote":"Copper lantern"}"#
  let bad := r#"{"text":"Other","n":1,"quote":"Missing passage"}"#
  let answer := Answer.fromProvider [hit] true (some (response ("[" ++ good ++ "]")))
  let .cited claim [] true := answer | throw (IO.userError "valid partial evidence lost")
  unless claim.hit.document == "d" && answer.text == some "Copper [1]" do throw (IO.userError "citation changed")
  -- An authentic quote can contradict the interpretation. Label both cases
  -- alike: occurrence is checked, semantic support is not.
  let contrary := r#"[{"text":"The lantern is not copper.","n":1,"quote":"Copper lantern"}]"#
  for o in [answer, Answer.fromProvider [hit] false (some (response contrary))] do
    let wire := Value.obj o.fields
    unless str? (get wire "answer_outcome") == some "cited_unverified" &&
        str? (get wire "citation_check") == some "verbatim_passage" &&
        (str? (get wire "rendered")).any (·.contains "claim support was not verified") do
      throw (IO.userError "unverified interpretation not labelled")
  for failed in [true,false] do
    let mixed := Answer.fromProvider [hit] failed (some (response ("[" ++ good ++ "," ++ bad ++ "]")))
    let .unavailable .invalidCitation := mixed | throw (IO.userError "invalid claim did not withhold answer")
    unless mixed.claims.isEmpty && (Eval.Report.abstention mixed).isNone do throw (IO.userError "invalid result scored")
    let o := Answer.fromProvider [hit] failed (some (response "[]"))
    unless o.text.isNone == failed && (Eval.Report.abstention o).isNone == failed do
      throw (IO.userError "provider abstention confused with outage")
    let .ok r := Search.decode (.obj [("questions",.arr [.str "lantern"])]) "trial" true |
      throw (IO.userError "invalid test request")
    let p := Search.respondAnswer r 3 "lantern" ⟨[], #[], none, failed⟩ fun a =>
      .done ⟨200, jsonText (a.wire r "lantern")⟩
    let .done reply := p | throw (IO.userError "empty result attempted a provider or database effect")
    let .ok wire := parseFast reply.body.toUTF8 | throw (IO.userError "invalid answer JSON")
    unless str? (get wire "status") == some (if failed then "unavailable" else "ok") &&
        str? (get wire "answer_outcome") == some (if failed then "unavailable" else "no_evidence") &&
        isNull (get wire "answer") == failed do throw (IO.userError "incorrect empty-result status")
  IO.println "answer contract: cited, abstained and unavailable outcomes passed"
