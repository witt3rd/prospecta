import ProspectaSpec.FFI.Engine

open ProspectaSpec.Engine ProspectaSpec.FFI.Engine

-- The compiler prototype erases both the input and the element type.
example : Program → Array String := providerNames
example : Program → Option (Nat × ProspectaSpec.FFI.NativeJson.View) := inspectHost

-- The template's old guards are symbolic handler labels, not executable
-- comparisons. Resolve them by name at build time, never by source position.
def guardName (op : Op) := "!strcmp(kind, \"" ++ op.wire ++ "\")"

def lowerDispatch (src : String) : IO String := do
  let anchor := "        const char *text = jmin_obj_get_str(effect, \"text\", NULL);"
  let [before, rest] := src.splitOn anchor | throw (IO.userError "expected one inspection point")
  let [handlers, after] := rest.splitOn "        } else stop = true;" |
    throw (IO.userError "expected one dispatch end")
  -- The program remains owned by drive. Transfer one reference to the
  -- inspector and retain the payload across release of the option and pair.
  let inspect := ["        lean_inc((lean_object *)p);",
    "        lean_object *inspection = prospecta_lean_engine_inspect_host((lean_object *)p);",
    "        if (lean_is_scalar(inspection)) break;",
    "        lean_object *pair = lean_ctor_get(inspection, 0);",
    "        size_t kind = lean_unbox(lean_ctor_get(pair, 0));",
    "        lean_object *payload = lean_ctor_get(pair, 1);",
    "        lean_inc(payload);",
    "        lean_dec(inspection);",
    "        jmin_val_t *effect = (jmin_val_t *)payload;", anchor]
  let mut lines := []
  let mut seen := []
  for line in handlers.splitOn "\n" do
    let first := seen.isEmpty
    let guardLine := if first then "        if (" else "        } else if ("
    if line.startsWith guardLine && line.endsWith ") {" then
      let mut labels := []
      for test in ((line.drop guardLine.length).dropEnd 3).toString.splitOn " || " do
        let some op := Op.hosted.find? (fun op => guardName op == test) |
          throw (IO.userError "unknown effect handler")
        if seen.contains op then throw (IO.userError "duplicate effect handler")
        seen := op :: seen
        labels := labels ++ [s!"case {op.ctorIdx}: /* {op.wire} */"]
      lines := lines ++ [if first then "        switch (kind) {" else "        } break;",
        "        " ++ String.intercalate " " labels ++ " {"]
    else
      -- Shared handlers may distinguish members of their group.
      lines := lines ++ [Op.hosted.foldl (fun s op => s.replace (guardName op) s!"(kind == {op.ctorIdx})") line]
  unless seen.length == Op.hosted.length && Op.hosted.eraseDups == Op.hosted do
    throw (IO.userError "incomplete effect handlers")
  let out := before ++ String.intercalate "\n" inspect ++ String.intercalate "\n" lines ++
    "        } break;\n        default: stop = true; break;\n        }" ++ after
  if out.contains "strcmp(kind" || out.contains "\"op\"" then throw (IO.userError "unbound effect comparison")
  return out

-- Lower a borrowed host program to owned Lean setting names. getenv returns
-- pointers into the immutable process environment, not the temporary array.
-- The generator neither reads the environment nor enumerates provider roles.
def main (args : List String) : IO Unit := do
  let [path, ir] := args | throw (IO.userError "expected engine and compiler output")
  let sig := "LEAN_EXPORT lean_object* prospecta_lean_engine_provider_names(lean_object*);"
  let inspectSig := "LEAN_EXPORT lean_object* prospecta_lean_engine_inspect_host(lean_object*);"
  let prototypes ← IO.FS.lines ir
  unless prototypes.contains sig do throw (IO.userError "unexpected provider binding ABI")
  unless prototypes.contains inspectSig do throw (IO.userError "unexpected inspection ABI")
  let anchor := "    const char *url = NULL, *key = NULL, *model = NULL;"
  let [header, body] := (← IO.FS.readFile path).splitOn "#include \"engine_sql.h\"" |
    throw (IO.userError "expected one engine header boundary")
  let [before, after] := body.splitOn anchor | throw (IO.userError "expected one provider binding")
  let fields := providerFields.zipIdx.map fun ((name,_),i) =>
    s!"        {name} = getenv(lean_string_cstr(lean_array_get_core(names, {i})));"
  let lines := ["#include <lean/lean.h>", sig, inspectSig, "#include \"engine_sql.h\"" ++ before ++ anchor,
    "    lean_inc((lean_object *)p);",
    "    lean_object *names = prospecta_lean_engine_provider_names((lean_object *)p);",
    s!"    if (lean_array_size(names) == {fields.length})" ++ " {"] ++ fields ++
    ["    }", "    lean_dec(names);"]
  IO.print (← lowerDispatch (header ++ String.intercalate "\n" lines ++ after))
