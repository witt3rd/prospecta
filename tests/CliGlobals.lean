import ProspectaCli.Globals

open ProspectaSpec.CliGlobals

def check (args : List String) (expected : String) (tail : List String := []) : IO Unit := do
  let .ok (.run values _ rest) := parse (fun _ => none) args | throw (IO.userError "command rejected")
  unless values .bank == some expected && rest == tail do throw (IO.userError "bank or tail changed")

def main : IO Unit := do
  check ["init"] "default"
  check ["--bank", "other", "init"] "other"
  check ["--bank=first", "--bank", "last", "--", "search", "--bank", "arg"] "last" ["--bank", "arg"]
  check ["--bank=", "config"] ""
  check ["--bank", "--help", "config"] "--help"
  for (cmd, _) in commands do
    check [cmd, "--help"] (if cmd == "init" then "default" else "prospecta") ["--help"]
  let env : Values := fun _ => some "env"
  for key in keys do
    for value in ["", "value", "a=b=c", "雪"] do
      for args in [[key.flag, value, "config"], [key.flag ++ "=" ++ value, "config"]] do
        let .ok (.run resolved _ []) := parse env args | throw (IO.userError "global rejected")
        for k in keys do
          unless resolved k == some (if k == key then value else "env") do throw (IO.userError "precedence")
    if (parse env [key.flag]).isOk then throw (IO.userError "missing value accepted")
  for args in [[], ["--"], ["--", "--help"], ["--banking=x", "config"], ["unknown"]] do
    if (parse env args).isOk then throw (IO.userError "invalid arguments accepted")
  IO.println "CLI globals: defaults, precedence, empty values, option boundary and command tails passed"
