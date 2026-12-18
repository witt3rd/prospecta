module

public import VbmLlm.OpenAI.Request

/-! Opt-in text batch profile of POST /embeddings. No HTTP or model registry. -/
namespace VbmLlm.OpenAI.Embeddings
@[expose] public section
open LeanJson

/-- Only strip a routing namespace when explicitly requested. Preserve the provider slug. -/
def wireModel (model : String) (routed : Bool := false) : String :=
  if routed then (model.dropPrefix "openrouter/").toString else model

/-- A nonempty batch with an explicit positive output width. -/
structure Request where
  model : String
  inputs : List String
  dimensions : Nat
  validModel : model ≠ ""
  nonempty : inputs ≠ []
  validInputs : "" ∉ inputs
  positive : 0 < dimensions

/-- Validate before transmission; paths refer to the wire fields. -/
def request (model : String) (inputs : List String) (width : Nat) (routed : Bool := false) :
    Except Fault Request :=
  let m := wireModel model routed
  if hm : m ≠ "" then
    if hi : inputs ≠ [] then
      if hs : "" ∉ inputs then
        if hw : 0 < width then .ok ⟨m, inputs, width, hm, hi, hs, hw⟩
        else .error ⟨[.key "dimensions"], .unsupported "0"⟩
      else .error ⟨[.key "input"], .unsupported "empty string"⟩
    else .error ⟨[.key "input"], .empty⟩
  else .error ⟨[.key "model"], .missing⟩

def Request.encode (r : Request) : Value :=
  .obj [("model", .str r.model), ("input", .arr (r.inputs.map Value.str)),
    ("dimensions", .num (natNumber r.dimensions)), ("encoding_format", .str "float")]

/-- Preserve each coordinate's original JSON number, including signed exponents. -/
abbrev Row := Nat × List Number

def readRow (v : Value) : Except Fault Row := do
  let some i := nat? (get v "index") | throw ⟨[.key "index"], .wrongType .natural⟩
  let .arr xs := get v "embedding" | throw ⟨[.key "embedding"], .wrongType .array⟩
  let coords ← xs.mapM fun x => match x with
    | .num n => pure n
    | _ => throw (⟨[.key "embedding"], .wrongType .number⟩ : Fault)
  return (i, coords)

def rows (v : Value) : Except Fault (List Row) :=
  match get v "data" with
  | .arr xs => underStep (.key "data") (xs.zipIdx.mapM fun (x, i) => underStep (.idx i) (readRow x))
  | _ => .error ⟨[.key "data"], .wrongType .array⟩

def ordered (xs : List Row) := xs.mergeSort fun a b => a.1 ≤ b.1

/-- Accept reordered data but never pair a vector with a different input. -/
def validate (r : Request) (xs : List Row) : Except Fault (List Row) :=
  if xs.map Prod.fst = List.range r.inputs.length then
    if xs.all (fun x => x.2.length == r.dimensions) then .ok xs
    else .error ⟨[.key "data"], .unsupported "embedding width"⟩
  else .error ⟨[.key "data"], .unsupported "embedding indices"⟩

def decode (r : Request) (v : Value) : Except Fault (List Row) :=
  match rows v with
  | .error f => .error f
  | .ok xs => validate r (ordered xs)

end
end VbmLlm.OpenAI.Embeddings
