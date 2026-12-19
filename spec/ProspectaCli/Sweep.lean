module
public import ProspectaSpec.Engine.Commands

namespace ProspectaSpec.SweepCli
open Engine LeanJson VbmLlm
@[expose] public section

structure Options where
  roots : Array System.FilePath := #[]
  watch : Bool := false
  json : Bool := false
  delay : UInt32 := 86400000

/-- Decimal seconds, exactly representable in the host's millisecond timer. -/
def delay (s : String) : Option UInt32 := do
  let (whole,part) ← match s.splitOn "." with
    | [a] => some (a,"0")
    | [a,b] => some (a,b)
    | _ => none
  guard (!part.isEmpty && part.length ≤ 3)
  let ms := 1000 * (← whole.toNat?) + (← part.toNat?) * 10^(3-part.length)
  guard (0 < ms && ms < 2^32)
  return ms.toUInt32

def parse (args : List String) : Except String Options := do
  let mut o : Options := {}
  let mut interval := false
  for arg in args do
    if interval then
      let some ms := delay arg | throw "invalid positive --interval in seconds (millisecond precision)"
      o := {o with delay := ms}
      interval := false
    else if arg == "--interval" then interval := true
    else if arg == "--json" then o := {o with json := true}
    else if arg == "--watch" then o := {o with watch := true}
    else if arg == "--once" then continue
    else if arg.isEmpty || arg.startsWith "-" then throw "invalid sweep argument"
    else o := {o with roots := o.roots.push arg}
  if interval || o.roots.isEmpty then throw "missing path or interval"
  if o.watch && args.contains "--once" then throw "choose either --once or --watch"
  return o

abbrev Scan := System.FilePath → IO (Array Value)
abbrev RecordPass := Value → IO Value

def once (o : Options) (scan : Scan) (recordPass : RecordPass) : IO Bool := do
  let mut ok := true
  for root in o.roots do
    let started ← IO.monoMsNow
    let result ← (scan root).toBaseIO
    let failed := result.toOption.isNone
    let ms := (← IO.monoMsNow) - started
    try
      let report ← recordPass (.obj [("corpus_path",.str root.toString),("duration_ms",Files.num ms),
        ("scan_failed",.bool failed),("files",.arr (result.toOption.getD #[]).toList)])
      let n := fun k => jsonText (get report k)
      if o.json then IO.println (jsonText report) else
        IO.println s!"sweep {root}: files_scanned={n "files_scanned"} files_indexed={n "files_indexed"} files_skipped={n "files_skipped"} files_unseen={n "files_unseen"} errors={n "errors"}"
      if get report "errors" != Files.num 0 then ok := false
    catch _ =>
      IO.eprintln s!"sweep {root}: pass recording failed; previously committed files remain indexed"
      ok := false
  (← IO.getStdout).flush
  return ok

def run (args : List String) (scan : Scan) (recordPass : RecordPass) : IO UInt32 := do
  match parse args with
  | .error e => IO.eprintln e; return 2
  | .ok o =>
    repeat
      let ok ← once o scan recordPass
      if !o.watch then return if ok then 0 else 2
      IO.sleep o.delay
    return 0
end
end ProspectaSpec.SweepCli
