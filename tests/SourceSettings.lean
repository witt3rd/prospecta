import ProspectaSpec.FFI.Engine

open ProspectaSpec.Engine ProspectaSpec.FFI.Engine

-- Run with process settings host_app / records,extra / 3. The identical
-- command cannot select either binding, bank, schema or view through JSON.
def payload := r#"{"schema":"forged","views":["forged"],"host":"stepped"}"#.toUTF8

def requireCatalog (program : Program) (schema view : String) : IO Unit := do
  let .sql sql params _ := program | throw (IO.userError "missing source catalog read")
  unless sql.contains "pg_attribute" && params == [some s!"\"{schema}\".\"{view}\""] do
    throw (IO.userError "source selector crossed bindings")

def requireFailure (p : Program) (code : Nat) : IO Unit := do
  let .done r := p | throw (IO.userError "unexpected effect on invalid settings")
  unless r.status == code do throw (IO.userError "wrong failure")

def workers (p : Program) (count : Nat) : IO Unit := do
  let .parallel _ n _ _ := p | throw (IO.userError "missing jobs")
  unless n == count do throw (IO.userError "wrong worker count")

def main : IO Unit := do
  let hosted ← beginHosted "source.check" "trial" payload 0 false
  requireCatalog hosted "host_app" "records"
  let columns := (ProspectaSpec.SourceContract.sourceColumns.map (fun name => #[some name])).toArray
  requireCatalog (advance hosted ("SELECT " ++ toString columns.size) columns true 0) "host_app" "extra"
  let left ← beginCommand "source.check" "trial" payload 0 false
  let right ← beginCommand "source.check" "trial" payload 0 false
  requireCatalog (advance right "private_b" #[#[some "", some "2"]] true 0) "private_b" "records"
  requireCatalog (advance left "private_a" #[#[some "view_a", some "9"]] true 0) "private_a" "view_a"
  requireFailure (advance left "private_a" #[] true 0) 503
  requireFailure (advance left "private_a" #[#[some "records", some "1"]] false 0) 503
  requireFailure (advance left "private_a" #[#[some "bad.view", some "1"]] true 0) 409
  let other := r#"{"bank":"other"}"#.toUTF8
  requireFailure (← beginCommand "source.check" "trial" other 0 false) 400
  requireFailure (← beginHosted "source.check" "trial" other 0 false) 400
  let batch := r#"{"references":[{"kind":"note","record_id":"1"}]}"#.toUTF8
  workers (← beginHosted "source.reconcile" "trial" batch 0 false) 3
  let step ← beginCommand "source.reconcile" "trial" batch 0 false
  for (raw,n) in [("-1",1),("5",5),("oops",8),("99",32)] do
    workers (advance step "private_a" #[#[some "records", some raw]] true 0) n
  IO.println "source bindings: process, independent instances, refusals and worker bounds passed"
