import ProspectaCli

open ProspectaSpec.CliGlobals

-- Verify the layout erased by the C prototype as well as the emitted symbol.
example : Array String → String → BaseIO
    (Except UInt32 (Array (Option String) × Array String × Array String)) :=
  ProspectaSpec.LocalCli.bootstrap

-- The host template supplies runtime initialization, argv conversion, transport
-- handles and cleanup. Join those around the compiler's CLI preparation export.
-- Only the result layout and borrowing convention are lowered here; no option,
-- command, environment name or credential value enters the generator.
def cut (source anchor : String) : IO (String × String) := do
  let [pre,post] := source.splitOn anchor | throw (IO.userError "invalid CLI template boundary")
  return (pre, anchor ++ post)

def main (args : List String) : IO Unit := do
  let [path, irPath] := args | throw (IO.userError "expected CLI template and compiler output")
  let ir ← IO.FS.readFile irPath
  let sig := "LEAN_EXPORT lean_object* prospecta_cli_prepare(lean_object*, lean_object*);"
  unless (ir.splitOn "\n").contains sig do throw (IO.userError "unexpected CLI preparation ABI")
  let (headers, body) ← cut (← IO.FS.readFile path) "    if (!init_core_or_die())"
  let (init, body) ← cut body "    local_client_t c ="
  let (context, body) ← cut body "    lean_object *args ="
  let (argv, body) ← cut body "    lean_object *res = prospecta_cli_run("
  let (run, body) ← cut body "    return code;"
  let (exit, entry) ← cut body "int main("
  let (start, _) ← cut entry "\n}"
  let fields := keys.map Key.field ++ ["tool_database"]
  unless fields.eraseDups == fields do throw (IO.userError "duplicate CLI field")
  let views := fields.zipIdx.flatMap fun (name,i) =>
    [s!"    lean_object *v{i} = lean_array_get_core(values, {i});",
     s!"    const char *arg_{name} = lean_is_scalar(v{i}) ? NULL : lean_string_cstr(lean_ctor_get(v{i}, 0));"]
  let members := keys.map fun k => s!"        .{k.field} = arg_{k.field},"
  let bridge := ["    lean_object *owner = prospecta_cli_prepare(args, lean_mk_string(prospecta_core_version()));",
    "    lean_object *value = lean_ctor_get(owner, 0);",
    "    if (!lean_obj_tag(owner)) {",
    "        int rc = (int)lean_unbox_uint32(value); lean_dec(owner); return rc;",
    "    }",
    "    lean_object *values = lean_ctor_get(value, 0);",
    s!"    if (lean_array_size(values) != {fields.length})" ++ " { lean_dec(owner); return 2; }"] ++
    views ++ ["    const cli_globals_t globals = {"] ++ members ++
    ["    };", "    const cli_globals_t *g = &globals;",
     "    lean_object *pair = lean_ctor_get(value, 1);",
     "    args = lean_ctor_get(pair, 0); lean_inc(args);",
     "    lean_object *env = lean_ctor_get(pair, 1); lean_inc(env);",
     "    env = prospecta_cli_pg_env(env, arg_tool_database);"]
  IO.print (headers ++ sig ++ "\n" ++ start ++ "\n" ++ init ++ argv ++
    String.intercalate "\n" bridge ++ "\n" ++ context ++ run ++ "    lean_dec(owner);\n" ++ exit)
