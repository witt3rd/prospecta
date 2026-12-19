import ProspectaSpec.FFI.Engine
import ProspectaSpec.Engine.EmbeddingSettings

open ProspectaSpec.Engine ProspectaSpec.Engine.Configuration ProspectaSpec.FFI.Engine

-- Public descriptions only. Never read settings while generating bindings.
def environment : List (String × String) := ServiceSettings.help ++ [
  EmbeddingSettings.base.help,
  sourceSchema.help, sourceViews.help, sourceConcurrency.help,
  EmbeddingSettings.model.help,
  queryable.help, (archiveAcl "").help, dream.help] ++ Provider.roles.flatMap Provider.help ++ [
  EmbeddingSettings.routerKey.help, EmbeddingSettings.openAIKey.help,
  ("PROSPECTA_TIMEZONE", "Timezone for note dates"),
  reindex.help, zdr.help]

def helpLines : List String :=
  ["Options:", "  --help, -h       Show this help message and exit",
   "  --version, -V    Print version and ABI info and exit",
   "  --check-core     Initialize the Lean core and print ping status", "", "Environment:"] ++
  environment.map fun (name, description) =>
    "  " ++ name ++ String.ofList (List.replicate (max 2 (27 - name.length)) ' ') ++ description

-- Check the result shape that the C declaration erases. Lower only borrowed
-- field projections and ownership. The host loop may return early: its caller
-- always releases the owner after the last use of any borrowed string.
example : Unit → BaseIO (Except UInt32 HostFields) := serviceConfig

def bindHost (source ir : String) : IO String := do
  let sig := "LEAN_EXPORT lean_object* prospecta_lean_engine_service_config(lean_object*);"
  unless (ir.splitOn "\n").contains sig do throw (IO.userError "unexpected service configuration ABI")
  let anchor := "        if (migrations_dir != NULL) {"
  let [entry, loop] := source.splitOn anchor | throw (IO.userError "expected one host continuation")
  let strings := textFields.zipIdx.flatMap fun ((name,_),i) =>
    [s!"    lean_object *opt{i} = lean_array_get_core(strings, {i});",
     s!"    const char *{name} = lean_is_scalar(opt{i}) ? NULL : lean_string_cstr(lean_ctor_get(opt{i}, 0));"]
  let ints := scalarFields.zipIdx.map fun ((name,_),i) =>
    s!"    uint32_t {name} = lean_unbox_uint32(lean_array_get_core(scalars, {i}));"
  let decl := "static int run_host(lean_object *fields)"
  let bridge := ["    lean_object *owner = prospecta_lean_engine_service_config(lean_box(0));",
    "    lean_object *value = lean_ctor_get(owner, 0);",
    "    int rc = lean_obj_tag(owner) == 0 ? (int)lean_unbox_uint32(value) : run_host(value);",
    "    lean_dec(owner);", "    return rc;", "}", "", decl ++ " {",
    "    lean_object *strings = lean_ctor_get(fields, 0);",
    "    lean_object *scalars = lean_ctor_get(fields, 1);",
    s!"    if (lean_array_size(strings) != {textFields.length} || lean_array_size(scalars) != {scalarFields.length}) return 1;"] ++ strings ++ ints
  let [header, body] := entry.splitOn "int main(" | throw (IO.userError "expected one bootstrap entry")
  return header ++ "#include <lean/lean.h>\n" ++ sig ++ "\n" ++ decl ++ ";\nint main(" ++ body ++
    String.intercalate "\n" bridge ++ "\n" ++ anchor ++ loop

/-- Validate static help data before embedding it in the bootstrap format string. -/
def main (args : List String) : IO Unit := do
  let [path, compilerOutput] := args | throw (IO.userError "expected bootstrap and compiler output")
  let source ← IO.FS.readFile path
  let anchor := "\"Usage: prospecta-serve [options]\\n\"\n"
  let [pre, post] := source.splitOn anchor | throw (IO.userError "expected one service usage anchor")
  let data ← helpLines.mapM fun line => do
    unless line.toList.all (fun c => c.toNat ≥ 32 && c.toNat < 127 && !['%', '"', '\\'].contains c) do
      throw (IO.userError "unsupported service help character")
    pure ("        \"" ++ line ++ "\\n\"\n")
  IO.print (← bindHost (pre ++ anchor ++ String.join data ++ post) (← IO.FS.readFile compilerOutput))
