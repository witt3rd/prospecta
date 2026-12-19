module
public import ProspectaSpec.Engine.HindsightBatch
public import ProspectaSpec.Engine.Files

namespace ProspectaSpec.Engine.Hindsight
open LeanJson VbmLlm
open Files (num)
@[expose] public section

structure Options where
  bank : String
  selected : Cell
  allBanks : Bool
  batch : Nat
  sourceModel : Cell
  reembed : Bool

def decode (bank : String) (v : Value) : Except String Options := do
  let field := fun k => match get v k with
    | .null => Except.ok none
    | x => match Files.string x with
      | some s => if s.trimAscii.isEmpty then .error "empty selector" else .ok (some s)
      | none => .error "invalid selector"
  let selected ← field "hindsight_bank"
  let allBanks := get v "all_banks" == .bool true
  if allBanks && selected.isSome then throw "choose one source selector"
  let some batch := nat? (get v "batch") | throw "invalid batch"
  unless batch > 0 && batch ≤ 2147483647 do throw "invalid batch"
  let model ← field "source_model"
  let reembed := get v "reembed" == .bool true
  if model.isNone && !reembed then throw "confirm --source-model or opt in to --reembed"
  return ⟨bank,selected,allBanks,batch,model,reembed⟩

def read (sql : String) (args : List Cell) (next : Array Row → Program) : Program :=
  .inputSql sql args fun r => match r with
    | some result => next result.rows
    | none => .done (failure "source query failed; committed batches may be replayed" 503)

structure Report where
  tables : List (String × Value) := []
  failures : Array Value := #[]
  carried : Nat := 0
  embedded : Nat := 0
  missing : List String := []

-- docs/import-hindsight.md: every row must be accounted for. This gates
-- publication on receipt counts; it does not establish the truth of libpq.
def balanced (total omittedCount : Nat) (c : Counts) := c.total + omittedCount == total

theorem accounts_for_all (total omittedCount : Nat) (c : Counts)
    (h : balanced total omittedCount c = true) :
    total = c.imported + c.duplicates + c.failures.size + omittedCount := by
  simpa [balanced,Counts.total] using (Eq.symm (eq_of_beq h))

example : balanced 4 0 {imported := 3,duplicates := 1} = true := rfl

def add (m : Mapping) (rep : Report) (total : Nat) (c : Counts) (next : Report → Program) : Program := Id.run do
  let excludedCount := if m.kind.isEmpty then total else 0
  if !balanced total excludedCount c then return .done (failure "incomplete import accounting")
  let row := Value.obj [("total",num total),("imported",num c.imported),("skipped_duplicate",num c.duplicates),
    ("failed",num c.failures.size),("not_carried",num excludedCount)]
  let failures := c.failures.map fun (key,reason) => Value.obj [("table",.str m.table),("key",.str key),("reason",.str reason)]
  return next {rep with
    tables := (m.table,row) :: rep.tables, failures := rep.failures ++ failures,
    carried := rep.carried+c.carried, embedded := rep.embedded+c.embedded}

-- The read-only snapshot's count determines the recursion bound. A short
-- or missing receipt is an error, never an implicit end of input.
def pages (m : Mapping) (t : Target) (batch : Nat) (next : Resume) : Nat → Counts → Program
  | 0,c => read "CLOSE hs_rows" [] fun _ => next c
  | n+1,c => read ("FETCH FORWARD " ++ toString batch ++ " FROM hs_rows") [] fun rows =>
    if rows.isEmpty then .done (failure "unexpected end of import cursor") else
    let resume := pages m t batch next n
    if m.kind == "unit" then facts t rows.toList c resume else mapped t m rows.toList c resume

def stream (names : List String) (t : Target) (batch : Nat) (m : Mapping)
    (next : Report → Program) (rep : Report) : Program := Id.run do
  if !names.contains m.table then
    return add m {rep with missing := m.table :: rep.missing} 0 {} next
  let args : List Cell := if m.table == "alembic_version" then [] else [t.origin]
  return read ("SELECT count(*)" ++ m.fromSql) args fun r => Id.run do
    let some total := r[0]?.bind (fun row => row[0]?.join.bind String.toNat?) | return .done (failure "invalid source count")
    let done := add m rep total
    if m.kind.isEmpty || total == 0 then return done {} next
    let order := if m.kind == "unit" then " ORDER BY m.created_at,m.id" else ""
    return read ("DECLARE hs_rows NO SCROLL CURSOR FOR SELECT " ++ m.projection ++ m.fromSql ++ order) args fun _ =>
      pages m t batch (fun c => done c next) ((total + batch - 1) / batch) {}

def load (o : Options) (names : List String) (t : Target) (next : Value → Program) (initial : Report) : Program :=
  let plan := [units (names.contains "entities" && names.contains "unit_entities")] ++ records ++ edges ++ omitted.map excluded
  plan.foldr (stream names t o.batch) (fun rep => next (.obj [
    ("hindsight_bank",.str t.origin),("prospecta_bank",.str t.bank),("tables",.obj rep.tables.reverse),
    ("embeddings",.obj [("carried",num rep.carried),("re_embedded",num rep.embedded)]),
    ("failures",.arr rep.failures.toList),("missing_tables",.arr (rep.missing.reverse.map Value.str))])) initial

-- Claim the bank key before the first unit. Two simultaneous imports must
-- not both pass an empty provenance check and blend unrelated source banks.
def bindOrigin (t : Target) (raw : String) (next : Report → Program) : Program := transaction fun abort =>
  query "SELECT pg_advisory_xact_lock(hashtextextended('hindsight-bank:'||$1::text,0))" [t.bank]
    "bank lock failed" (fun _ =>
    query "SELECT source_key FROM imported_records WHERE bank_id=$1 AND system='hindsight' AND kind='bank'"
      [t.bank] "cannot verify origin" (fun prior =>
        let committed := fun c => Program.sql "COMMIT" [] fun r =>
          if r.any (·.tag == "COMMIT") then add bankRecord {} 1 c next
          else .done (failure "bank binding unconfirmed")
        match prior.rows with
        | #[] => query "INSERT INTO imported_records(bank_id,system,kind,source_key,data)
            VALUES ($1,'hindsight','bank',$2,$3::jsonb)" [t.bank,t.origin,raw] "bank binding failed"
            (fun r => if r.tag == "INSERT 0 1" then committed {imported := 1} else abort (failure "bank binding not recorded")) abort
        | #[#[some key]] => if key == t.origin then committed {duplicates := 1}
          else abort (failure "target already bound to another source bank" 409)
        | _ => abort (failure "ambiguous target bank provenance" 409)) abort) abort

def canCarry (source target : Cell) := source.isSome && (target.isNone || source == target)

theorem unconfirmed (target : Cell) : canCarry none target = false := rfl

theorem different_models (a b : String) (h : a ≠ b) : canCarry (some a) (some b) = false := by
  simp [canCarry,h]

example : canCarry (some "space-a") (some "space-b") = false := by decide

def target (o : Options) (names : List String) (origin rawBank : String) (mission : Cell)
    (provider : Cell) (next : Value → Program) : Program :=
  let bank := if o.allBanks then origin else o.bank
  let start := fun width model =>
    let carry := canCarry o.sourceModel model
    let expected := model.or o.sourceModel
    let embed := o.reembed && provider.isSome && (expected.isNone || expected == provider)
    let t : Target := ⟨bank,origin,width,model,carry,embed⟩
    if !carry && !embed then .done (failure "no confirmed compatible embedding model" 400)
    else bindOrigin t rawBank (load o names t next)
  query "SELECT embedding_dim,embedding_model_id FROM banks WHERE bank_id=$1" [bank] "cannot check target bank" fun info =>
    match info.rows with
    | #[#[some raw,model]] => match raw.toNat? with
      | some width => start width model
      | none => .done (failure "invalid bank dimension")
    | #[] =>
      if o.sourceModel.isNone then .done (failure "create the target bank first for re-embedding" 400) else
      read "SELECT DISTINCT vector_dims(embedding) FROM public.memory_units WHERE bank_id=$1 AND embedding IS NOT NULL"
        [origin] fun rows => Id.run do
          let #[#[some raw]] := rows | return .done (failure "source width is absent or mixed; create the target bank first" 400)
          let some width := raw.toNat? | return .done (failure "invalid source dimension")
          return Banks.insert {bank,mission,model := o.sourceModel} width (start width o.sourceModel)
    | _ => .done (failure "ambiguous bank")

def run (o : Options) : Program :=
  read "BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY" [] fun _ =>
  read "SET LOCAL search_path=pg_catalog,public; SET LOCAL TIME ZONE 'UTC'" [] fun _ =>
  read "SELECT current_setting('transaction_read_only'),current_setting('transaction_isolation')" [] fun settings =>
  if settings != #[#[some "on",some "repeatable read"]] then .done (failure "read-only source snapshot required") else
  read "SELECT tablename FROM pg_catalog.pg_tables WHERE schemaname='public'" [] fun tables =>
  let names := tables.toList.filterMap (fun row => row[0]?.join)
  read "SELECT bank_id FROM public.banks ORDER BY bank_id" [] fun rows => Id.run do
    let some banks := rows.toList.mapM (fun row => row[0]?.join) | return .done (failure "invalid source bank row")
    let selected := match o.selected with
      | some b => banks.filter (· == b)
      | none => banks
    if selected.isEmpty || (!o.allBanks && selected.length != 1) then
      return .done (failure "select an existing --hindsight-bank or use --all-banks" 400)
    if !names.contains "memory_units" || (o.allBanks && !selected.all SourceContract.isValidBankId) then
      return .done (failure "invalid source schema or target bank name" 400)
    -- A missing shared schema can otherwise resolve every unqualified table
    -- through the public fallback used for the vector extension.
    return query "SELECT count(*) FROM pg_catalog.pg_tables WHERE schemaname=current_schema()
      AND tablename IN ('banks','documents','memory_items','prospecta_schema_version')
      AND (current_setting('prospecta.shared',true) IS DISTINCT FROM 'on' OR current_schema()<>'public')"
      [] "cannot check target schema" fun schema =>
      if schema.rows != #[#[some "4"]] then .done (failure "migrate the target schema first" 409) else
      query ddl [] "cannot initialize import storage" fun _ => .embeddingModel fun model =>
      selected.foldr (fun (id : String) (rest : List Value → Program) reports =>
        read "SELECT mission,to_jsonb(b)::text FROM public.banks b WHERE bank_id=$1" [id] fun r => match r with
        | #[#[mission,some raw]] => target o names id raw mission model fun report => rest (report :: reports)
        | _ => .done (failure "invalid source bank details"))
        (fun reports => read "ROLLBACK" [] fun _ => .done ⟨200,jsonText (.arr reports.reverse)⟩) []
end
end ProspectaSpec.Engine.Hindsight
