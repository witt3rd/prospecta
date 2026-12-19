module
public import ProspectaCli.Bank
namespace ProspectaSpec.ImportCli
open LeanJson VbmLlm Engine
@[expose] public section

def parse (args : List String) : Except String (Option String × Value) := do
  let "hindsight" :: rest := args | throw "expected import hindsight"
  let mut source := none
  let mut pending := ""
  let mut fields := []
  let mut seen := []
  for arg in rest do
    if pending != "" then
      if arg.startsWith "--" || arg.isEmpty then throw "missing import option value"
      let value ← if pending == "batch" then do
        let some n := arg.toNat? | throw "invalid batch size"
        pure (Files.num n)
      else pure (.str arg)
      fields := (pending,value) :: fields
      pending := ""
    else if arg.startsWith "--" then
      if seen.contains arg then throw "duplicate import option"
      seen := arg :: seen
      let key := (arg.drop 2).toString.replace "-" "_"
      if ["batch","hindsight_bank","source_model"].contains key then pending := key
      else if ["reembed","all_banks"].contains key then fields := (key,.bool true) :: fields
      else if key != "json" then throw "invalid import option"
    else if source.isSome then throw "unexpected argument"
    else source := some arg
  if pending != "" then throw "missing import option value"
  if !seen.contains "--batch" then fields := ("batch", Files.num 1000) :: fields
  return (source,.obj fields)

def run (invoke : BankCli.Invoke) (bank : String) (args : List String) (connected : Bool) : IO UInt32 := do
  if args.contains "--help" || args.contains "-h" then
    IO.println "Usage: prospecta-cli import hindsight [SOURCE_URL] [--hindsight-bank ID|--all-banks] [--source-model ID] [--reembed] [--batch N] [--json]"
    IO.println "Prefer PROSPECTA_HINDSIGHT_URL. Confirm vector compatibility with --source-model or explicitly authorize --reembed."
    return 0
  unless connected do IO.eprintln "DATABASE_URL required"; return 2
  let .ok (source,body) := parse args | IO.eprintln "invalid import arguments; see --help"; return 1
  if let .error msg := Hindsight.decode bank body then IO.eprintln msg; return 1
  let some url := source.or (← IO.getEnv "PROSPECTA_HINDSIGHT_URL") | IO.eprintln "source connection required"; return 1
  if url.trimAscii.isEmpty then return 1
  let (opened,_) ← invoke "input.open" url
  if opened != 200 then IO.eprintln "cannot open import source"; return 1
  let (code,raw) ← invoke "import.hindsight" (jsonText body)
  if code != 200 then IO.eprintln s!"import failed: {raw}"; return if code == 400 then 1 else 2
  let .ok (.arr reports) := parseFast raw.toUTF8 | return 2
  let mut failed := false
  for report in reports do
    if get report "failures" != .arr [] then failed := true
    unless args.contains "--json" do
      IO.println s!"Hindsight → {jsonText (get report "prospecta_bank")}: {jsonText (get report "embeddings")}"
      if let .obj tables := get report "tables" then
        for (name,counts) in tables do IO.println s!"  {name}: {jsonText counts}"
      if let .arr failures := get report "failures" then
        for row in failures do IO.println s!"  FAILED {jsonText row}"
  if args.contains "--json" then IO.println raw
  return if failed then 3 else 0
end
end ProspectaSpec.ImportCli
