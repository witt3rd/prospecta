module
public import ProspectaSpec.Engine.Program
public import ProspectaSpec.Engine.Schema

namespace ProspectaSpec.Engine.Health
open LeanJson.Compat (Json)
@[expose] public section

def compatible (bank actual : Option Nat) : Bool :=
  actual.any fun n => n > 0 && bank.all (· == n)

theorem mismatch (n m : Nat) (h : n ≠ m) : compatible (some n) (some m) = false := by
  simp [compatible,h]

example : compatible (some 3) (some 2) = false := rfl
example : compatible (some 3) (some 3) = true := rfl

def report (bank : String) (db : Bool) (width : Option Nat) (model : Cell) (actual : Option Nat) : Reply :=
  let number := fun (n : Option Nat) => n.elim Json.null fun k => .num ⟨k,0⟩
  let matchesBank := compatible width actual
  let problems := (if db then [] else [Json.str "database unavailable"]) ++
    (if actual.isNone then [.str "embedder unavailable"] else if matchesBank then [] else [.str "embedding dimension mismatch"])
  ok (.mkObj [("ok",.bool (db && matchesBank)),("database_ok",.bool db),("embedder_ok",.bool matchesBank),
    ("bank_id",.str bank),("bank_dim",number width),("embed_dim",number actual),
    ("embed_model",model.elim .null Json.str),("problems",.arr problems.toArray)])

def probe (bank : String) (db : Bool) (width : Option Nat) : Program := .embeddingModel fun model =>
  if model.isNone then .done (report bank db width none none) else
  match width with
  | none => .dimension "prospecta health probe" fun actual => .done (report bank db none model actual)
  | some n =>
    -- Exercise exactly the width used by reads and writes. The batch gate
    -- refuses wrong dimensions before returning a vector to this continuation.
    .embed ["prospecta health probe"] n fun result =>
      .done (report bank db width model (result.map fun _ => n))

def run (bank : String) (schema : Cell) : Program := .connect fun ready =>
  let down := probe bank false none
  if !ready then down else
  let read := Program.sql "SELECT embedding_dim FROM banks WHERE bank_id=$1" [bank] fun result =>
    match result.map (·.rows) with
    | some #[] => probe bank true none
    | some #[#[some dim]] => match dim.toNat? with
      | some n => probe bank true (some n)
      | none => down
    | _ => down
  match schema with
  | none => read
  | some s => Schema.prepare s false true read

end
end ProspectaSpec.Engine.Health
