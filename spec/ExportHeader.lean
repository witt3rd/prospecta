-- Build-only. The pinned compiler emits a prototype per @[export] and a
-- definition for the module initializer. Copy the compiler's types verbatim;
-- never infer a C type from a Lean source type (erasure and boxing matter).
namespace ExportHeader

def requireUnique (names : List String) (message : String) : IO Unit := do
  unless names.eraseDups.length == names.length do throw (IO.userError message)

def declarations (root : System.FilePath) (mod : String) : IO (List (String × String)) := do
  unless mod.startsWith "ProspectaSpec.FFI." do throw (IO.userError "unexpected FFI module")
  let path := mod.replace "." "/"
  let source ← IO.FS.readFile (root / (path ++ ".lean"))
  let ir ← IO.FS.readFile (root / ".lake/build/ir" / (path ++ ".c"))
  let names := (source.splitOn "\n").filterMap fun line =>
    if line.trimAscii.startsWith "@[export " then
      some (((line.trimAscii.drop 9).takeWhile (· != ']')).toString)
    else none
  let init := "initialize_ProspectaSpec_" ++ mod.replace "." "_"
  let mut found := []
  for line in ir.splitOn "\n" do
    unless line.startsWith "LEAN_EXPORT " do continue
    let proto := (line.drop 12).toString
    let [head, _] := proto.splitOn "(" | continue
    let some name := (head.splitOn " ").getLast? | continue
    if name == init && proto.endsWith " {" then
      found := (name, "extern " ++ (proto.dropEnd 2).toString ++ ";") :: found
    else if name.startsWith "prospecta_lean_" && proto.endsWith ");" then
      found := (name, "extern " ++ proto) :: found
  let expected := init :: names
  requireUnique expected s!"{mod}: duplicate export name"
  requireUnique (found.map Prod.fst) s!"{mod}: duplicate compiler declaration"
  unless (found.map Prod.fst).mergeSort == expected.mergeSort do
    throw (IO.userError s!"{mod}: source/compiler export mismatch")
  return found.reverse

-- Explicit compatibility surface: the C prototype alone cannot distinguish
-- an owned String from an array, borrowed object or other lean_object*.
-- Reuse the existing null, initialization and ownership helpers. C checks
-- each generated call against both the public header and compiler exports.
def stringBindings (exports : List String) : IO String := do
  let unary := ["scorecut_pool_min_rel_json", "scorecut_rel_cut_json", "scorecut_split_batches_json",
    "cited_build_citations", "cited_render_answer", "doc_put", "feedback_delta", "doc_get",
    "doc_slice_lines", "validate_channel_config", "effective_channel_config", "dream_run",
    "dream_plan_note_proposals_json", "dream_apply_proposals_json", "dream_cluster_near_duplicates_json",
    "expand_clean_window", "expand_norm_term", "expand_guard_terms", "expand_normalize_decision",
    "expand_deduplicate_by_meaning", "expand_merge_records", "coerce_date", "filter_fields",
    "doc_metadata", "parse_ignore_patterns", "should_ignore", "resolve_reindex_mode", "fusion_fuse_json",
    "default_profile_config", "source_validate_config", "source_config_from_env", "source_ref_metadata",
    "source_tally_coverage", "stages_validate_recall_config", "stages_deduplicate_near_copies",
    "ext_can_read_json", "ext_strict_scope_meet_json", "ext_is_visible_json", "ext_closed_subgraph_json",
    "ext_merge_nodes_json", "ext_can_promote_overlay_json", "ext_eligible_rollup_json",
    "epoch_skeletonize_json", "ghost_probe_compile_json", "ghost_probe_escalate_json", "ghost_can_see_epoch_json"]
  let binary := ["cited_supporting_snippet", "doc_compute_reverse_delta", "doc_apply_reverse_delta",
    "retain_reply", "dream_context", "dream_finish", "retain_projection", "body_and_offset",
    "validate_profile_config", "effective_profile_config", "source_document_record_id"]
  requireUnique (unary ++ binary) "duplicate string binding"
  -- This ABI returns static storage even before Lean runtime initialization.
  -- Restrict build inputs to literal-safe ASCII; never splice arbitrary file text into C.
  let release := (include_str "../VERSION").trimAscii.toString
  let label := release ++ "-lean" ++ Lean.versionString
  unless !release.isEmpty && label.toList.all (fun c => c.isAlphanum || ['.', '-', '+'].contains c) do
    throw (IO.userError "invalid native version label")
  let mut out := "#include \"prospecta_core_shim.c\"\n" ++
    "const char *prospecta_core_version(void) { return \"" ++ label ++ "\"; }\n"
  for (names,params,args,arity) in [(unary,"const char *a","a",1),
      (binary,"const char *a, const char *b","a, b",2)] do
    for name in names do
      let target := "prospecta_lean_" ++ name
      unless exports.contains target do throw (IO.userError s!"missing export {target}")
      out := out ++ s!"char *prospecta_{name}({params}) " ++ "{ " ++
        s!"return call_lean_str{arity}({target}, {args});" ++ " }\n"
  return out

end ExportHeader

def main (args : List String) : IO Unit := do
  let (output,args) := match args with
    | "--bindings" :: path :: rest => (some path,rest)
    | _ => (none,args)
  let root :: mods := args | throw (IO.userError "expected source root")
  if mods.isEmpty then throw (IO.userError "no FFI modules")
  let entries := (← mods.mapM (ExportHeader.declarations root)).flatten
  ExportHeader.requireUnique (entries.map Prod.fst) "duplicate ABI symbol across FFI modules"
  if let some path := output then
    IO.FS.writeFile path (← ExportHeader.stringBindings (entries.map Prod.fst))
  IO.println (String.intercalate "\n" (entries.map Prod.snd))
