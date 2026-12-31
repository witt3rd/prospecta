import ProspectaSpec.FFI.Engine

open ProspectaSpec.Engine ProspectaSpec.FFI.Engine

-- The compiler prototype erases both the input and the element type.
example : Program → Array String := providerNames

-- Lower a borrowed host program to owned Lean setting names. getenv returns
-- pointers into the immutable process environment, not the temporary array.
-- The generator neither reads the environment nor enumerates provider roles.
def main (args : List String) : IO Unit := do
  let [path, ir] := args | throw (IO.userError "expected engine and compiler output")
  let sig := "LEAN_EXPORT lean_object* prospecta_lean_engine_provider_names(lean_object*);"
  unless (← IO.FS.lines ir).contains sig do throw (IO.userError "unexpected provider binding ABI")
  let anchor := "    const char *url = NULL, *key = NULL, *model = NULL;"
  let [header, body] := (← IO.FS.readFile path).splitOn "#include \"engine_sql.h\"" |
    throw (IO.userError "expected one engine header boundary")
  let [before, after] := body.splitOn anchor | throw (IO.userError "expected one provider binding")
  let fields := providerFields.zipIdx.map fun ((name,_),i) =>
    s!"        {name} = getenv(lean_string_cstr(lean_array_get_core(names, {i})));"
  let lines := ["#include <lean/lean.h>", sig, "#include \"engine_sql.h\"" ++ before ++ anchor,
    "    lean_inc((lean_object *)p);",
    "    lean_object *names = prospecta_lean_engine_provider_names((lean_object *)p);",
    s!"    if (lean_array_size(names) == {fields.length})" ++ " {"] ++ fields ++
    ["    }", "    lean_dec(names);"]
  IO.print (header ++ String.intercalate "\n" lines ++ after)
