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

end ExportHeader

def main (args : List String) : IO Unit := do
  let root :: mods := args | throw (IO.userError "expected source root")
  if mods.isEmpty then throw (IO.userError "no FFI modules")
  let entries := (← mods.mapM (ExportHeader.declarations root)).flatten
  ExportHeader.requireUnique (entries.map Prod.fst) "duplicate ABI symbol across FFI modules"
  IO.println (String.intercalate "\n" (entries.map Prod.snd))
