import ProspectaSpec.FFI.Engine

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

def main (args : List String) : IO Unit := do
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
      -- Repeated array elements are legal; a repeated decoded object key is not.
      for bad in [r#"{"bank":"trial","bank":"other"}"#,
                  r#"{"acl":{"principal":"a","pr\u0069ncipal":"b"}}"#,
                  r#"{"references":[{"record_id":"a","record_id":"b"}]}"#] do
        for start in [ProspectaSpec.FFI.Engine.beginHosted command, ProspectaSpec.FFI.Engine.beginService key] do
          match ← start "fixture" bad.toUTF8 3 true with
          | .done ⟨400,"duplicate request field"⟩ => pure ()
          | .structured 400 body =>
            unless body.contains "duplicate request field" && body.contains "unattested" do throw (IO.userError key)
          | _ => throw (IO.userError "effect before refusal")
      let useObject := key == "/POST/dream" || key.startsWith "/POST/docs/"
      unless call.body == raw.toUTF8 && empty.body == (if useObject then "{}".toUTF8 else ByteArray.empty) do
        throw (IO.userError s!"body translation changed: {key}")
  for key in ["/POST/docs/work", "/POST/docs/reindex", "/POST/banks/migrate", "/POST/schema.migrate", "/GET/retain"] do
    if (resolve key "fixture" ByteArray.empty).isOk then throw (IO.userError key)
  for (key,query) in [("/GET/accounting","bank=&b%61nk=other"), ("/GET/accounting","limit=1&limit=2"),
      ("/GET/banks/profile","bank=one&bank=two"), ("/GET/coverage","project=p&project=q")] do
    if (resolve key "fixture" query.toUTF8).isOk then throw (IO.userError query)
  unless ProspectaSpec.Engine.unambiguous (ProspectaSpec.Engine.payload
      r#"{"references":[{"record_id":"a"},{"record_id":"a"}]}"#.toUTF8) do throw (IO.userError "distinct objects")
  if args == ["--inventory"] then
    for (key,command) in expected do IO.println s!"{key} {command}"
  else IO.println "HTTP inventory: 25 mappings, duplicate refusal, body policy, empty input and local-only refusals passed"
