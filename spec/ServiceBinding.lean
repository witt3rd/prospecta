import ProspectaSpec.FFI.Engine

open ProspectaSpec.Engine ProspectaSpec.FFI.Engine

-- Lower only the transport ABI. The key is generated from a closed declaration,
-- not a client string. Query decoding, empty bodies and command selection run
-- inside Routes.resolve. The HTTP runtime owns the request buffers.
def callback (method : String) : String :=
  let args := if method == "GET" then "req->query, req->query ? strlen(req->query) : 0"
              else "req->body, req->body_len"
  String.intercalate "\n" [
    s!"static void route_{method}(const prospecta_http_request_t *req, prospecta_http_response_t *res, void *data)" ++ " {",
    "    const route_binding *b = data;",
    s!"    engine_http(b->host, b->key, b->bank, {args}, res);", "}"]

def register (source : String) : IO String := do
  let routes := Routes.table
  let keys := routes.map Routes.Route.key
  unless !keys.isEmpty && keys.eraseDups == keys do throw (IO.userError "duplicate or empty route table")
  for r in routes do
    unless r.path.startsWith "/" && r.path.toList.all (fun c => c.isAlphanum || ['/', '-', '_'].contains c) do
      throw (IO.userError "invalid application route literal")
  let methods := (routes.map Routes.Route.method).eraseDups
  let decl := ["#include \"engine_http.h\"",
    "typedef struct { const engine_host_t *host; const char *bank; const char *key; } route_binding;"] ++
    methods.map callback
  let records := keys.map fun k => "        {&http_host, default_bank, \"" ++ k ++ "\"},"
  let calls := routes.zipIdx.map fun (r,i) =>
    s!"prospecta_http_server_route_ex(srv, \"{r.method}\", \"{r.path}\", route_{r.method}, &routes[{i}], 0u, {r.unlimited}) != 0"
  let registration := [
    "    const engine_host_t http_host = {.pool = pool, .embed = embed_client, .dimension = embedding_dim};",
    "    route_binding routes[] = {"] ++ records ++
    ["    };", "    if (" ++ String.intercalate " ||\n        " calls ++ ") {"]
  let anchor := "        fprintf(stderr, \"failed to register HTTP routes"
  let [before, after] := source.splitOn anchor | throw (IO.userError "expected one registration boundary")
  let [header, entry] := before.splitOn "int main(" | throw (IO.userError "missing main")
  return header ++ String.intercalate "\n" decl ++ "\nint main(" ++ entry ++
    String.intercalate "\n" registration ++ "\n" ++ anchor ++ after

-- The C declaration erases the result layout. Verify that shape in Lean too.
example : Array String → String → BaseIO (Except UInt32 HostFields) := serviceEntry

def bindHost (source ir : String) : IO String := do
  let sig := "LEAN_EXPORT lean_object* prospecta_lean_engine_service_entry(lean_object*, lean_object*);"
  unless (ir.splitOn "\n").contains sig do throw (IO.userError "unexpected service configuration ABI")
  let anchor := "        if (migrations_dir != NULL) {"
  let [entry, loop] := source.splitOn anchor | throw (IO.userError "expected one host continuation")
  let strings := textFields.zipIdx.flatMap fun ((name,_),i) =>
    [s!"    lean_object *opt{i} = lean_array_get_core(strings, {i});",
     s!"    const char *{name} = lean_is_scalar(opt{i}) ? NULL : lean_string_cstr(lean_ctor_get(opt{i}, 0));"]
  let ints := scalarFields.zipIdx.map fun ((name,_),i) =>
    s!"    uint32_t {name} = lean_unbox_uint32(lean_array_get_core(scalars, {i}));"
  let decl := "static int run_host(lean_object *fields)"
  let bridge := ["    lean_object *args = lean_mk_empty_array_with_capacity(lean_box(argc));",
    "    for (int i = 1; i < argc; ++i) args = lean_array_push(args, lean_mk_string(argv[i]));",
    "    lean_object *owner = prospecta_lean_engine_service_entry(args, lean_mk_string(prospecta_core_version()));",
    "    lean_object *value = lean_ctor_get(owner, 0);",
    "    int rc = lean_obj_tag(owner) == 0 ? (int)lean_unbox_uint32(value) : run_host(value);",
    "    lean_dec(owner);", "    return rc;", "}", "", decl ++ " {",
    "    lean_object *strings = lean_ctor_get(fields, 0);",
    "    lean_object *scalars = lean_ctor_get(fields, 1);",
    s!"    if (lean_array_size(strings) != {textFields.length} || lean_array_size(scalars) != {scalarFields.length}) return 1;"] ++ strings ++ ints
  let [header, body] := entry.splitOn "int main(" | throw (IO.userError "expected one bootstrap entry")
  return header ++ "#include <lean/lean.h>\n" ++ sig ++ "\n" ++ decl ++ ";\nint main(" ++ body ++
    String.intercalate "\n" bridge ++ "\n" ++ anchor ++ loop

def main (args : List String) : IO Unit := do
  let [path, compilerOutput] := args | throw (IO.userError "expected bootstrap and compiler output")
  let source ← IO.FS.readFile path
  IO.print (← register (← bindHost source (← IO.FS.readFile compilerOutput)))
