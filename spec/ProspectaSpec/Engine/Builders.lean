module
public import Std.Data.HashSet
public import ProspectaSpec.Engine.Program
public import ProspectaSpec.SourceContract.Index
public import ProspectaSpec.FFI.FiltersIgnore

namespace ProspectaSpec.Engine.Builders
open LeanJson.Compat SourceContract FiltersIgnore
@[expose] public section

-- Session locks, not transaction locks. A waiter must be idle outside PostgreSQL
-- between attempts (db/builder_locks.py); otherwise concurrent DDL can wait on it.
def keys : List Nat := [1,2,3,4].map (0x70726F73706563 + ·)
def lockError := failure "builder lock failed" 503
local instance : Inhabited Program := ⟨.done lockError⟩

def release (done : Finish) (held : List Nat) (reply : Reply) : Program :=
  held.foldr (fun k rest next => .sql "SELECT pg_advisory_unlock($1::bigint)" [toString k] fun r =>
    rest (if r.any (·.rows == #[#[some "t"]]) then next else lockError)) done reply

-- Waiting for another session is unbounded. Separate the one-step
-- decision from the polling loop so the lock gate is kernel reducible.
def acquired (r : Option Result) (yes retry failed : Unit → Program) : Program :=
  match r.map (·.rows) with
  | some #[#[some "t"]] => yes ()
  | some #[#[some "f"]] => .sleep 50 retry
  | _ => failed ()

partial def acquire (done : Finish) (todo held : List Nat) (body : Finish → Program) : Program :=
  match todo with
  | [] => body (release done held)
  | k :: ks => .sql "SELECT pg_try_advisory_lock($1::bigint)" [toString k] fun r =>
    acquired r (fun _ => acquire done ks (k :: held) body) (fun _ => acquire done todo held body)
      (fun _ => release done held lockError)

def lockedWith (body : Finish → Program) (done : Finish) := acquire done keys [] body
def locked := acquire .done keys []

def ddlReceipt (finish : Finish) (next : Program) : Option Result → Program
  | some _ => next
  | none => finish (failure "index DDL failed")

def ddl (cmds : List String) (finish : Finish) (reply : Reply) : Program :=
  cmds.foldr (fun cmd next => .sql cmd [] (ddlReceipt finish next)) (finish reply)

-- db/exact_tsv.py at 8cec4b4: build the replacement before dropping the live
-- index. Under the session host's mapping of libpq failure to none, no suffix
-- of the DDL sequence is entered after a failed statement. Not atomic swap.
theorem failed_ddl_aborts (finish : Finish) (remaining : List String) (reply : Reply) :
    ddlReceipt finish (ddl remaining finish reply) none = finish (failure "index DDL failed") := rfl

def dropIndex (name : String) := s!"DROP INDEX CONCURRENTLY IF EXISTS \"{name}\""
def namesArg (names : List String) := "{" ++ String.intercalate "," names ++ "}"

def repair (table : String) (indexes : List (String × String)) (finish : Finish) (reply : Reply) : Program :=
  let names := indexes.map Prod.fst
  query ("SELECT c.relname FROM pg_index i JOIN pg_class c ON c.oid=i.indexrelid WHERE i.indrelid='" ++
    table ++ "'::regclass AND NOT i.indisvalid AND c.relname = ANY($1::text[])") [namesArg names]
    "invalid index lookup failed" (fun r =>
      let invalid := r.rows.toList.filterMap fun row => row[0]?.join
      ddl (((names.filter invalid.contains).map dropIndex) ++ indexes.map Prod.snd) finish reply) finish

def exactName := "memory_items_exact_tsv_gin"
def exactResult (created rebuilt : Bool) := ok (.mkObj [("index",.str exactName),
  ("created",.bool created),("rebuilt",.bool rebuilt)])

def checkExact (next : Bool → Program) (finish : Finish) :=
  query "SELECT 1 FROM pg_index i JOIN pg_class c ON c.oid=i.indexrelid WHERE i.indrelid='memory_items'::regclass AND i.indisvalid AND i.indisready AND c.relname = $1"
    [exactName] "exact index lookup failed" (fun r => next (!r.rows.isEmpty)) finish

def buildExact (rebuild : Bool) (finish : Finish) : Program :=
  checkExact (fun present =>
    let create := fun name => s!"CREATE INDEX CONCURRENTLY \"{name}\" ON memory_items USING GIN (exact_tsv)"
    let tmp := exactName ++ "_new"
    if !present then ddl [dropIndex exactName,create exactName] finish (exactResult true false)
    else if rebuild then ddl [dropIndex tmp,create tmp,dropIndex exactName,
      s!"ALTER INDEX \"{tmp}\" RENAME TO \"{exactName}\""] finish (exactResult false true)
    else finish (exactResult false false)) finish

def exactWith (rebuild : Bool) (done : Finish) : Program :=
  if rebuild then lockedWith (buildExact true) done else
  checkExact (fun present => if present then done (exactResult false false) else lockedWith (buildExact false) done) done

def exact (rebuild : Bool) := exactWith rebuild .done

structure Bank where
  id : String
  indexes : List (String × String)

def banks (lex : Bool) (finish : Finish) (next : List Bank → Program) : Program :=
  let sql := if lex then "SELECT bank_id FROM banks ORDER BY bank_id" else "SELECT bank_id, embedding_dim FROM banks"
  query sql [] "bank lookup failed" (fun r =>
    let kinds := if lex then [IndexKind.body,.exact] else [.embedding]
    let bad := finish (failure "invalid bank index definition")
    r.rows.toList.foldr (fun row (rest : List Bank → Program) acc => Id.run do
      let some id := row[0]?.join | return bad
      let some dim := if lex then some 1 else row[1]?.join.bind String.toNat? | return bad
      if dim == 0 then return bad
      let render := fun suffix =>
        match kinds.mapM (fun k => do return (← k.name id suffix, ← k.render id suffix dim)) with
        | none => bad
        | some pairs => rest (⟨id,pairs⟩ :: acc)
      if kinds.all (fun k => (k.name id "").isSome) then return render ""
      return query "SELECT left(pg_catalog.md5($1::text),8)" [id] "suffix lookup failed" (fun result =>
        match result.rows with | #[#[some suffix]] => render suffix | _ => bad) finish)
      (fun acc => next acc.reverse) []) finish

def count (n : Nat) := Json.num ⟨n,0⟩

def lexicalCheck (bs : List Bank) (finish : Finish) (missing : List Bank → Reply → Program) :=
  let names := bs.flatMap (fun b => b.indexes.map Prod.fst)
  query "SELECT c.relname FROM pg_index i JOIN pg_class c ON c.oid=i.indexrelid WHERE i.indrelid='memory_items'::regclass AND i.indisvalid AND i.indisready AND c.relname = ANY($1::text[])"
    [namesArg names] "lexical index lookup failed" (fun r =>
      let valid := Std.HashSet.ofList (r.rows.toList.filterMap fun row => row[0]?.join)
      let todo := bs.filter fun b => b.indexes.any fun i => !valid.contains i.1
      let reply := ok (.mkObj [("banks",count bs.length),("built",count todo.length)])
      if todo.isEmpty then finish reply else missing todo reply) finish

def lexicalWith (done : Finish) : Program := banks true done fun bs =>
  lexicalCheck bs done fun _ _ => acquire done keys [] fun finish =>
    lexicalCheck bs finish fun todo => repair "memory_items" (todo.flatMap Bank.indexes) finish

def lexical := lexicalWith .done

def chunksSql := "WITH batch AS (SELECT id FROM memory_items WHERE kind = 'question'
 AND created_at <= (SELECT applied_at FROM prospecta_schema_version WHERE version = 4)
 AND metadata->>'chunk_index' ~ '^[0-9]{1,9}$' AND metadata->>'start_char' ~ '^[0-9]{1,9}$'
 AND metadata->>'end_char' ~ '^[0-9]{1,9}$' LIMIT $1 FOR UPDATE SKIP LOCKED)
 UPDATE memory_items m SET kind='chunk',ordinal=(m.metadata->>'chunk_index')::integer,
 char_start=(m.metadata->>'start_char')::integer,char_end=(m.metadata->>'end_char')::integer
 FROM batch WHERE m.id=batch.id"

partial def chunks (size total : Nat) (finish : Finish) : Program :=
  query chunksSql [toString size] "chunk backfill failed" (fun r =>
    match r.tag.splitOn " " with
    | ["UPDATE","0"] => banks false finish fun bs =>
      repair "memory_items" (("memory_items_bank_kind_idx","CREATE INDEX CONCURRENTLY IF NOT EXISTS memory_items_bank_kind_idx ON memory_items (bank_id, kind)") :: bs.flatMap Bank.indexes)
        finish (ok (.mkObj [("backfilled",count total),("banks",count bs.length),("kinds",.arr #[.str "chunk"])]))
    | ["UPDATE",n] => match n.toNat? with
      | some k => chunks size (total+k) finish
      | none => finish (failure "invalid batch count")
    | _ => finish (failure "invalid batch receipt")) finish

def docsSql := "SELECT id, document_metadata FROM documents WHERE ($1::uuid IS NULL OR id > $1::uuid)
 AND created_on IS NULL AND person IS NULL AND source_kind IS NULL
 AND document_metadata ?| ARRAY['created_on','created','date','person','source_kind','type'] ORDER BY id LIMIT $2"

def updateDoc (row : Row) (finish : Finish) (rest : Nat → Program) (total : Nat) : Program := Id.run do
  let bad := finish (failure "invalid filter backfill row")
  let #[some id,some raw] := row | return bad
  let .ok json := Json.parse raw | return bad
  let .obj _ := json | return rest total
  let .ok source := FFI.FiltersIgnore.decodeFilterSource json | return bad
  let f := filterFields [source]
  let fields := [f.createdOn.map Expand.SimpleDate.toIso,f.person,f.sourceKind]
  if fields.all Option.isNone then return rest total
  return query "UPDATE documents SET created_on=$1,person=$2,source_kind=$3 WHERE id=$4 AND created_on IS NULL AND person IS NULL AND source_kind IS NULL"
    (fields ++ [some id]) "filter backfill failed" (fun r => match r.tag with
      | "UPDATE 1" => rest (total+1)
      | "UPDATE 0" => rest total
      | _ => finish (failure "invalid update receipt")) finish

partial def documents (size total : Nat) (cursor : Cell) (finish : Finish) : Program :=
  query docsSql [cursor,toString size] "filter scan failed" (fun r =>
    r.rows.toList.foldr (fun row => updateDoc row finish) (fun n =>
      if r.rows.size < size then
        repair "documents" (["created_on","person"].map fun col =>
          let name := "documents_bank_" ++ col ++ "_idx"
          (name,s!"CREATE INDEX CONCURRENTLY IF NOT EXISTS {name} ON documents (bank_id, {col})"))
          finish (ok (.mkObj [("backfilled",count n)]))
      else documents size n (r.rows.back?.bind fun row => row[0]?.join) finish) total) finish

-- A contended builder cannot enter the DDL continuation or spin inside PG.
theorem busy_waits (yes retry failed : Unit → Program) :
    acquired (some ⟨"SELECT 1",#[#[some "f"]]⟩) yes retry failed = .sleep 50 retry := by rfl

theorem lock_failure_stops (yes retry failed : Unit → Program) :
    acquired none yes retry failed = failed () := by rfl

end
end ProspectaSpec.Engine.Builders
