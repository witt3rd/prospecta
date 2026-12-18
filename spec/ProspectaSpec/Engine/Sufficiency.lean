module
public import ProspectaSpec.Engine.Rerank

namespace ProspectaSpec.Engine.Sufficiency
open LeanJson Lookup VbmLlm
@[expose] public section

structure Verdict where
  sufficient : Option Bool := none
  gate : Value := .null

def request (model query : String) (hits : List Hit) : String :=
  let excerpts := String.intercalate "\n\n" (hits.zipIdx.map fun (h,i) =>
    s!"[{i+1}] {header h.source} | {h.date.getD "unknown"}\n{indent h.content}")
  let instructions := Value.obj [("task", .str "Do the excerpts together hold what is needed to answer state.query?"),
    ("kind", .str "note"), ("title", .str "evidence_sufficient"), ("text", .str excerpts)]
  let p := Value.obj [("type", .str "score"), ("instructions", instructions),
    ("criteria", .arr (["No", "Barely", "Mostly", "Yes"].map Value.str))]
  jsonText (.obj [("model", .str model), ("state", .obj [("query", .str query)]),
    ("questions", .obj [("p0", p)])])

def score (body : String) : Option ExactRat := do
  let .ok v := parseFast body.toUTF8 | none
  guard (isNull (get v "error"))
  let .obj [("p0", p)] := get v "answers" | none
  let .num n := get p "score" | none
  Rerank.score n 3

/-- Report six decimals; compare unrounded rationals. -/
def decimal (x : ExactRat) : Value :=
  let scaled := (2000000 * x.num.toNat / x.den + 1) / 2
  (parseFast (Compat.Json.num ⟨scaled, 6⟩).compress.toUTF8).toOption.getD .null

def judge (post : Remote) (model : Cell) (threshold : ExactRat) (q : String) (hits : List Hit)
    (next : Verdict → Program) : Program :=
  let base := [("threshold", decimal threshold)]
  let failed := fun reason => next ⟨none, .obj (("error", .str reason) :: base)⟩
  .model .decision fun transport => match transport with
  | none => failed "sufficiency_unavailable"
  | some fallback =>
    let name := model.getD (if fallback.isEmpty then "typesafe/jev-1.14" else fallback)
    post .decision (request name q hits) 10000 fun receipt => match receipt.body.bind score with
    | none => failed "sufficiency_failed"
    | some s => next ⟨some (ExactRat.le threshold s),
        .obj (base ++ [("score", decimal s), ("model", .str name)])⟩

end
end ProspectaSpec.Engine.Sufficiency
