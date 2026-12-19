module
public import ProspectaSpec.Engine.HindsightSql
public import ProspectaSpec.Engine.Notes
public import ProspectaSpec.FFI.DocWrite

namespace ProspectaSpec.Engine.Hindsight
open LeanJson
@[expose] public section

structure Target where
  bank : String
  origin : String
  width : Nat
  model : Cell
  carry : Bool
  reembed : Bool

structure Counts where
  imported : Nat := 0
  duplicates : Nat := 0
  failures : Array (String × String) := #[]
  carried : Nat := 0
  embedded : Nat := 0

def Counts.failed (c : Counts) (key reason : String) := {c with failures := c.failures.push (key,reason)}
def Counts.total (c : Counts) := c.imported + c.duplicates + c.failures.size
abbrev Resume := Counts → Program

def inserted (r : Option Result) : Option Nat := do
  let ["INSERT","0",n] := (← r).tag.splitOn " " | none
  n.toNat?

def mapped (t : Target) (m : Mapping) (rows : List Row) (c : Counts) (next : Resume) : Program :=
  let write := fun (xs : List Row) (seen : Counts) (ok : Resume) (bad : Unit → Program) =>
    let values := xs.filterMap fun r => r[1]?.join
    if xs.length != values.length then bad () else
    Program.sql (insertMapped m.edge) [t.bank,m.kind,"[" ++ String.intercalate "," values ++ "]"] fun r =>
      match inserted r with
      | some n => if n ≤ xs.length then ok {seen with
          imported := seen.imported+n, duplicates := seen.duplicates+(xs.length-n)} else bad ()
      | none => bad ()
  write rows c next fun _ => rows.foldr (fun row rest acc =>
    write [row] acc rest fun _ => rest (acc.failed (row[0]?.join.getD "") "insert failed")) next c

structure Fact where
  key : String
  text : String
  digest : String
  attributes : Value
  vector : Cell

def Fact.source (f : Fact) := "hindsight:" ++ f.key

def vectorFor (t : Target) (width vector : Cell) : Cell :=
  if t.carry && width.bind String.toNat? == some t.width then vector else none

theorem no_implicit_carry (t : Target) (width vector : Cell) (h : t.carry = false) :
    vectorFor t width vector = none := by simp [vectorFor,h]

def decodeFact (t : Target) (row : Row) : Option Fact := do
  let #[some key,some text,vector,width,some raw] := row | none
  let .ok data := parseFast raw.toUTF8 | none
  return ⟨key,text,FFI.DocWrite.hashText ("hindsight:" ++ key ++ "\n" ++ text),data,vectorFor t width vector⟩

abbrev Ready := Fact × String

def save (t : Target) (xs : List Ready) (c : Counts) (next : Resume) (bad : Unit → Program) : Program :=
  if xs.isEmpty then next c else
  let rollback := fun _ : Unit => Program.sql "ROLLBACK" [] fun _ => bad ()
  let sources := pgArray (xs.map (·.1.source))
  .sql "BEGIN" [] fun begun =>
    if !begun.any (·.tag == "BEGIN") then rollback () else
    .sql lockSources [t.bank,sources] fun locked =>
      if locked.isNone then rollback () else
      let values := xs.map fun (f,v) => Value.arr [.str f.source,.str f.text,.str f.digest,.str v,f.attributes]
      .sql insertUnits [t.bank,jsonText (.arr values),toString t.width,t.model] fun res =>
        if inserted res != some xs.length then rollback () else
        .sql "COMMIT" [] fun receipt =>
          if !receipt.any (·.tag == "COMMIT") then .done (failure "unit commit unconfirmed; rerun the import") else
          let n := (xs.filter (·.1.vector.isSome)).length
          next {c with imported := c.imported+xs.length, carried := c.carried+n, embedded := c.embedded+(xs.length-n)}

def existing (t : Target) (rows : Array Row) (f : Fact) : Option Bool := do
  let matchesSource := rows.filter fun r => r[0]?.join == some f.source
  if matchesSource.isEmpty then none else
  return matchesSource.size == 1 && matchesSource[0]![1]?.join == some f.digest &&
    matchesSource[0]![2]?.join == some t.origin && matchesSource[0]![3]?.join == some "t"

def writeFacts (t : Target) (xs : List Ready) (c : Counts) (next : Resume) : Program :=
  save t xs c next fun _ => xs.foldr (fun pair rest acc =>
    save t [pair] acc rest fun _ =>
      query checkExisting [t.bank,pgArray [pair.1.source]] "cannot verify concurrent insert" fun r =>
        if existing t r.rows pair.1 == some true then rest {acc with duplicates := acc.duplicates+1}
        else rest (acc.failed pair.1.key "unit insert failed")) next c

/-- First try one provider batch. If that fails isolate each missing vector;
    never retry already carried vectors or discard their rows. -/
def fill (t : Target) (ready : List Ready) (missing : List Fact) (c : Counts) (next : Resume) : Program :=
  if missing.isEmpty then writeFacts t ready c next else
  if !t.reembed then writeFacts t ready (missing.foldl (fun a f => a.failed f.key "no compatible embedding") c) next else
  .embed (missing.map Fact.text) t.width fun result => match result with
  | some vs => if vs.length == missing.length then writeFacts t (ready ++ missing.zip vs) c next
    else .done (failure "incomplete embedding receipt")
  | none => missing.foldr (fun f rest acc done => Program.embed [f.text] t.width fun receipt =>
      match receipt with
      | some [v] => rest acc ((f,v)::done)
      | _ => rest (acc.failed f.key "embedding failed") done)
    (fun acc done => writeFacts t done acc next) c ready

def facts (t : Target) (rows : List Row) (c : Counts) (next : Resume) : Program := Id.run do
  let some fs := rows.mapM (decodeFact t) | return .done (failure "invalid source unit row")
  return query checkExisting [t.bank,pgArray (fs.map Fact.source)] "cannot check imported units" fun r => Id.run do
    let mut seen := c
    let mut ready := #[]
    let mut missing := #[]
    for f in fs do
      match existing t r.rows f with
      | some true => seen := {seen with duplicates := seen.duplicates+1}
      | some false => seen := seen.failed f.key "source identity conflict"
      | none => match f.vector with
        | some v => ready := ready.push (f,v)
        | none => missing := missing.push f
    return fill t ready.toList missing.toList seen next
end
end ProspectaSpec.Engine.Hindsight
