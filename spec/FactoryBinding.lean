import ProspectaSpec.FFI.Embeddings

/- Build-only lowering for one ABI shape: `Unit → BaseIO (Option (Array String))`
   to an optional opaque handle. The constructor must copy all strings before
   returning. Header declarations check the destination types; the field order
   comes from the same list of projections as the exported producer. Never call
   the producer at build time. -/
structure Factory where
  header : String
  producer : String
  record : String
  fields : List String
  constructor : String
  wrapper : String
  handle : String

-- The C prototype alone erases the result shape. Check both sides.
example : Unit → BaseIO (Option (Array String)) := ProspectaSpec.FFI.Embeddings.config

def binding : Factory := {
  header := "embed_client.h"
  producer := "prospecta_lean_embed_config"
  record := "prospecta_embed_config_t"
  fields := ProspectaSpec.FFI.Embeddings.fields.map Prod.fst
  constructor := "prospecta_embed_client_create"
  wrapper := "prospecta_embed_from_env"
  handle := "prospecta_embed_client_t" }

def Factory.emit (f : Factory) (ir : String) : IO Unit := do
  let some sig := (ir.splitOn "\n").find? (fun line => line.startsWith "LEAN_EXPORT " &&
    line.contains s!" {f.producer}(" && line.endsWith ");") | throw (IO.userError "missing factory declaration")
  unless sig == s!"LEAN_EXPORT lean_object* {f.producer}(lean_object*);" do
    throw (IO.userError "unexpected Lean factory ABI")
  unless !f.fields.isEmpty && f.fields.eraseDups == f.fields do throw (IO.userError "invalid record fields")
  let members := f.fields.zipIdx.map fun (name, i) =>
    s!"      .{name} = lean_string_cstr(lean_array_get_core(values, {i})),"
  let lines := ["#include <lean/lean.h>", "#include \"prospecta_core.h\"", s!"#include \"{f.header}\"", sig,
    s!"bool {f.wrapper}({f.handle} **out)" ++ " {",
    "  if (!out || prospecta_core_init() != 0) return false;",
    "  *out = NULL;",
    s!"  lean_object *owner = {f.producer}(lean_box(0));",
    "  if (lean_is_scalar(owner)) return true;",
    "  lean_object *values = lean_ctor_get(owner, 0);",
    s!"  if (lean_array_size(values) == {f.fields.length})" ++ " {",
    s!"    const {f.record} args = " ++ "{"] ++ members ++ [
    "    };", s!"    *out = {f.constructor}(&args);", "  }",
    "  lean_dec(owner);", "  return *out != NULL;", "}"]
  IO.println (String.intercalate "\n" lines)

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected compiler output path")
  binding.emit (← IO.FS.readFile path)
