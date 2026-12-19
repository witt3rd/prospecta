import ProspectaSpec.Engine.ServiceSettings

open ProspectaSpec.Engine.ServiceSettings

def scenario (overrides : List (String × String)) :=
  resolve fun name => (overrides ++ [("DATABASE_URL", "fixture")]).lookup name

def main : IO Unit := do
  let .ok defaults := scenario [] | throw (IO.userError "invalid defaults")
  unless defaults.poolMax == 10 && defaults.timeout == 30 && defaults.idle == 60 &&
      defaults.bank == "prospecta" && defaults.host == "127.0.0.1" && defaults.port == 8080 &&
      defaults.dimension == 0 && !defaults.background && defaults.schema.isNone && defaults.token.isNone do
    throw (IO.userError "service defaults changed")
  for (setting, low, high) in [(poolMax,1,1024), (idle,1,86400), (timeout,1,3600),
                              (port,0,65535), (dimension,0,65536)] do
    for value in [low,high] do
      unless setting.decode (some ("00" ++ toString value)) == some value do throw (IO.userError setting.name)
    unless setting.decode (some "") == setting.decode none do throw (IO.userError setting.name)
    for value in [toString (high+1), "-1", "+1", "1 ", " 1", "1_0", "0x10", "1.5", "１２", "99999999999999999999999"] do
      if (scenario [(setting.name,value)]).isOk then throw (IO.userError setting.name)
  for h in ["localhost", "LOCALHOST", "127.0.0.1", "::1", "[::1]"] do
    unless (scenario [(host.name,h)]).isOk do throw (IO.userError "loopback rejected")
  for h in ["0.0.0.0", "::", "localhost.example", "127.0.0.2"] do
    if (scenario [(host.name,h),(token.name,"")]).isOk then throw (IO.userError "missing bearer allowed")
    unless (scenario [(host.name,h),(token.name,"test")]).isOk do throw (IO.userError "bearer rejected")
  for (raw, expected) in [("",false), ("none",false), ("sync",false), ("bad",false), (" ASYNC ",true)] do
    let .ok cfg := scenario [("PROSPECTA_DOCS_REINDEX_MODE",raw)] | throw (IO.userError "unexpected mode failure")
    unless cfg.background == expected do throw (IO.userError "wrong worker activation")
  unless (← migrationPath (some "explicit") true) == some "explicit" do throw (IO.userError "directory overridden")
  IO.println "service settings: numeric bounds, loopback, directory and worker activation passed"
