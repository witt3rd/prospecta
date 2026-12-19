import ProspectaSpec.Engine.Routes

open ProspectaSpec.Engine.Routes

-- Independent wire inventory from the public routes at 2565fe9. A new
-- exposure needs explicit review even if its target is a valid local command.
def expected := [
  ("/GET/banks", "banks.list"), ("/POST/banks", "banks.create"),
  ("/GET/banks/profile", "banks.profile"), ("/POST/banks/profile", "banks.change"),
  ("/POST/retain", "notes.retain"), ("/POST/lookup", "notes.lookup"),
  ("/POST/docs/get", "docs.get"), ("/POST/docs/put", "docs.put"),
  ("/POST/docs/list", "docs.list"), ("/POST/docs/history", "docs.history"),
  ("/POST/docs/index-status", "docs.index_status"), ("/POST/dream", "dream.run"),
  ("/GET/accounting", "accounting.summary"), ("/POST/feedback", "feedback.record"),
  ("/POST/index", "source.index"), ("/POST/remove", "source.remove"),
  ("/POST/reconcile", "source.reconcile"), ("/GET/coverage", "source.coverage"),
  ("/POST/search", "notes.search"), ("/POST/recall", "notes.recall"),
  ("/POST/ask", "notes.ask"), ("/POST/expand", "notes.expand"),
  ("/POST/epochs/put", "epochs.put"), ("/POST/epochs/get", "epochs.get"),
  ("/POST/ghost-probe", "ghost.probe")]

def main : IO Unit := do
  unless expected.length == table.length do throw (IO.userError "route count changed")
  for (key,command) in expected do
    let [r] := table.filter (·.key == key) | throw (IO.userError key)
    let raw := if r.method == "GET" then "op=schema.migrate" else r#"{"op":"schema.migrate"}"#
    let .ok call := resolve key "fixture" raw.toUTF8 | throw (IO.userError key)
    unless call.command == command && call.bank == "fixture" && call.route == r && ofCommand command == some r do
      throw (IO.userError key)
    unless r.target true == command && r.target false == r.path do throw (IO.userError "wrong client target")
    unless r.unlimited == ["/POST/docs/put", "/POST/retain", "/POST/reconcile"].contains key do
      throw (IO.userError s!"body policy changed: {key}")
    let .ok empty := resolve key "fixture" ByteArray.empty | throw (IO.userError key)
    if r.method == "POST" then
      let useObject := key == "/POST/dream" || key.startsWith "/POST/docs/"
      unless call.body == raw.toUTF8 && empty.body == (if useObject then "{}".toUTF8 else ByteArray.empty) do
        throw (IO.userError s!"body translation changed: {key}")
  for key in ["/POST/docs/work", "/POST/docs/reindex", "/POST/banks/migrate", "/POST/schema.migrate", "/GET/retain"] do
    if (resolve key "fixture" ByteArray.empty).isOk then throw (IO.userError key)
  IO.println "HTTP inventory: 25 mappings, body policy, empty input and local-only refusals passed"
