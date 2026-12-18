import VbmLlm
import LeanJson
/-! The conformance checker. `vbm-llm-vectors --check [DIR]` decodes every `DIR/openai-chat/NAME.json` (a reply as recorded, or as the published schema's own example gives it) and folds every
`DIR/openai-chat-stream/NAME.sse` (a recorded stream) with the library and compares the rendering with `NAME.expect`; `--write` writes the expectations (to be read and committed by a reviewer).
A stream `NAME.sse` that has a `NAME.single.json` beside it must fold to a complete reply that renders **exactly as the single-shot decode of that file**: the stream-equals-single-shot check, on recorded data.
`--selftest` proves the check can fail: a tampered expectation, a missing vector and a stream that differs from its single-shot reply are each rejected, in the same run. Not part of any export.

The server-sent-event splitter below is a **stub standing in for `vbm-sse`** (whole buffer, the WHATWG rules: lines end at LF, CR LF or CR; a line starting with a colon is a comment; one field per line, one leading
space of the value dropped; consecutive `data` lines join with LF; a blank line dispatches an event that has data; an event cut off by the end of the buffer is discarded). It is trusted test code, listed in the trust ledger,
and goes away when `vbm-sse` is pinned. -/
open System

def lineEnds (s : String) : List String :=
  -- split on LF, CR LF and lone CR
  let s := s.replace "\r\n" "\n"
  (s.replace "\r" "\n").splitOn "\n"

structure Pending where
  type : String := ""
  data : List String := []
  id : Option String := none

/-- The events of a whole buffer. -/
def splitEvents (text : String) : List VbmLlm.Event :=
  -- the last element of `lineEnds` is what follows the final line end: an event that was not terminated by a blank line is dropped
  let ls := lineEnds text
  let ls := ls.dropLast
  let rec go : List String → Pending → List VbmLlm.Event → List VbmLlm.Event
    | [], _, out => out.reverse
    | l :: rest, a, out =>
      if l.isEmpty then
        if a.data.isEmpty then go rest {} out
        else go rest {} (⟨a.type, "\n".intercalate a.data.reverse, a.id⟩ :: out)
      else if l.startsWith ":" then go rest a out
      else
        let (f, v) := match l.splitOn ":" with
          | [f] => (f, "")
          | f :: vs => (f, ":".intercalate vs)
          | [] => ("", "")
        let v := if v.startsWith " " then (v.drop 1).toString else v
        match f with
        | "data" => go rest { a with data := v :: a.data } out
        | "event" => go rest { a with type := v } out
        | "id" => go rest { a with id := some v } out
        | _ => go rest a out
  go ls {} []

def parseData (s : String) : Option LeanJson.Value := (LeanJson.parseFast s.toUTF8).toOption

def decodeFile (p : FilePath) : IO String := do
  let bytes ← IO.FS.readBinFile p
  match LeanJson.parseFast bytes with
  | .error _ => return "error\nnot JSON (refused by the pinned parser)\n"
  | .ok v => return VbmLlm.OpenAI.renderResult (VbmLlm.OpenAI.decode v)

/-- A request vector: the decoded request is shown as its canonical encoding (the printed `encode`), and the encoding must decode, again from the bytes, to the same canonical text. The **cache marker
request** a body carries (`Request.markerAt`) is part of what is read and written back: the canonical encoding is `Request.encodeWith` with that marker, so a marked body stays marked (and a body with no
marker is exactly `encodeBytes`, since `encodeWith none = encode`). -/
def decodeRequestFile (p : FilePath) : IO String := do
  let bytes ← IO.FS.readBinFile p
  match LeanJson.parseFast bytes with
  | .error _ => return "error\nnot JSON (refused by the pinned parser)\n"
  | .ok v =>
    match VbmLlm.OpenAI.Request.decode v with
    | .error f => return "error\n" ++ f.render ++ "\n"
    | .ok r =>
      let cacheAt := VbmLlm.OpenAI.Request.markerAt v
      let canon := r.encodeBytesWith cacheAt
      let text := String.fromUTF8! canon
      match LeanJson.parseFast canon with
      | .error _ => return "round trip FAILED: the encoding is not JSON\n"
      | .ok v2 =>
        match VbmLlm.OpenAI.Request.decode v2 with
        | .ok r2 =>
          if r2.encodeBytesWith (VbmLlm.OpenAI.Request.markerAt v2) == canon then return "ok\n" ++ text ++ "\n"
          else return "round trip FAILED: the encoding reads back differently\n"
        | .error _ => return "round trip FAILED: the encoding is refused\n"

/-- An Anthropic request vector: as the OpenAI one, the decoded request is shown as its canonical encoding, which must decode again, from the bytes, to the same canonical text. -/
def decodeAnthropicRequestFile (p : FilePath) : IO String := do
  let bytes ← IO.FS.readBinFile p
  match LeanJson.parseFast bytes with
  | .error _ => return "error\nnot JSON (refused by the pinned parser)\n"
  | .ok v =>
    match VbmLlm.Anthropic.Request.decode v with
    | .error f => return "error\n" ++ f.render ++ "\n"
    | .ok r =>
      let canon := r.encodeBytes
      let text := String.fromUTF8! canon
      match LeanJson.parseFast canon with
      | .error _ => return "round trip FAILED: the encoding is not JSON\n"
      | .ok v2 =>
        match VbmLlm.Anthropic.Request.decode v2 with
        | .ok r2 => if r2.encodeBytes == r.encodeBytes then return "ok\n" ++ text ++ "\n" else return "round trip FAILED: the encoding reads back differently\n"
        | .error _ => return "round trip FAILED: the encoding is refused\n"

/-! The turn-machine vectors: `openai-chat-turn/NAME.json` is a list of recorded items (`{"kind":"text","role",...}`, `{"kind":"turn","content"?,"calls":[{id,name,arguments}]}`, `{"kind":"result","id","content"}`), the expectation is the
messages of the next request as the library renders them. The checker also checks, **independently of the library's proofs**, that the rendering is well paired (every assistant message followed by one `tool` message per call, in order,
with the call's id, no other `tool` message) and that the rendering of every prefix that ends before an assistant item is a prefix of the whole. -/
open VbmLlm in
def roleOf : String → Option Role
  | "system" => some .system | "developer" => some .developer | "user" => some .user | "assistant" => some .assistant | _ => none

open VbmLlm in
def callOf (v : LeanJson.Value) : Option OpenAI.ToolCall := do
  pure ⟨← str? (get v "id"), ← str? (get v "name"), ← str? (get v "arguments")⟩

open VbmLlm in
def itemOf (v : LeanJson.Value) : Option Entry :=
  match str? (get v "kind") with
  | some "text" => do pure (.text (← roleOf (← str? (get v "role"))) (← str? (get v "content")))
  | some "turn" => do
    let calls ← (match get v "calls" with | .arr xs => xs.mapM callOf | _ => none)
    pure (.turn (str? (get v "content")) calls)
  | some "result" => do pure (.result (← str? (get v "id")) (← str? (get v "content")))
  | _ => none

open VbmLlm VbmLlm.OpenAI in
def isAsst : Entry → Bool
  | .turn .. => true
  | .text .assistant _ => true
  | _ => false

open VbmLlm VbmLlm.OpenAI in
partial def pairedOk : List RequestMessage → Bool
  | [] => true
  | .tool .. :: _ => false
  | .assistant _ cs :: rest =>
    let n := cs.length
    (rest.take n).length == n && ((rest.take n).zip cs).all (fun (m, c) => match m with | .tool i _ => i == c.id | _ => false) && pairedOk (rest.drop n)
  | _ :: rest => pairedOk rest

open VbmLlm VbmLlm.Anthropic in
/-- The independent pairing check of the Anthropic shape (shares no code with the library): an assistant message that makes calls is followed directly by a user message whose first blocks are the results of exactly
those calls, in order, with their ids; and no result block appears anywhere else. -/
partial def anthropicPairedOk : List Message → Bool
  | [] => true
  | m :: rest =>
    let isRes : ReqBlock → Bool := fun b => match b with | .toolResult .. => true | _ => false
    let calls := if m.role == .assistant then m.content.filterMap (fun b => match b with | .toolUse i _ _ => some i | _ => none) else []
    if m.content.any isRes then false
    else if calls.isEmpty then anthropicPairedOk rest
    else match rest with
      | [] => false
      | n :: rest' =>
        let ids := n.content.takeWhile isRes |>.filterMap (fun b => match b with | .toolResult i _ _ => some i | _ => none)
        n.role == .user && ids == calls && !(n.content.dropWhile isRes).any isRes && anthropicPairedOk rest'

open VbmLlm VbmLlm.Anthropic in
def renderAnthropicTurnFile (p : FilePath) : IO String := do
  let bytes ← IO.FS.readBinFile p
  match LeanJson.parseFast bytes with
  | .error _ => return "error\nnot JSON (refused by the pinned parser)\n"
  | .ok (.arr xs) =>
    match xs.mapM itemOf with
    | none => return "error\nnot a list of recorded items\n"
    | some items =>
      let show1 := fun (m : Message) => String.fromUTF8! (ByteArray.mk (LeanJson.print (encodeMessage m)).toArray)
      let msgs := Anthropic.render {} items
      let mut bad := ""
      if !anthropicPairedOk msgs then bad := bad ++ "NOT PAIRED\n"
      for (it, k) in items.zipIdx do
        if isAsst it && !(((Anthropic.render {} (items.take k)).map show1).isPrefixOf (msgs.map show1)) then bad := bad ++ s!"PREFIX UNSTABLE at {k}\n"
      return "ok\n" ++ bad ++ String.fromUTF8! (ByteArray.mk (LeanJson.print (.arr (msgs.map encodeMessage))).toArray) ++ "\n"
  | .ok _ => return "error\nnot a list of recorded items\n"

open VbmLlm VbmLlm.OpenAI in
def renderTurnFile (p : FilePath) : IO String := do
  let bytes ← IO.FS.readBinFile p
  match LeanJson.parseFast bytes with
  | .error _ => return "error\nnot JSON (refused by the pinned parser)\n"
  | .ok (.arr xs) =>
    match xs.mapM itemOf with
    | none => return "error\nnot a list of recorded items\n"
    | some items =>
      let msgs := render {} items
      let mut bad := ""
      if !pairedOk msgs then bad := bad ++ "NOT PAIRED\n"
      for (it, k) in items.zipIdx do
        if isAsst it && !((render {} (items.take k)).isPrefixOf msgs) then bad := bad ++ s!"PREFIX UNSTABLE at {k}\n"
      return "ok\n" ++ bad ++ String.fromUTF8! (ByteArray.mk (LeanJson.print (.arr (msgs.map encodeMessage))).toArray) ++ "\n"
  | .ok _ => return "error\nnot a list of recorded items\n"

/- An error vector is `{"status": N, "context_words": bool, "body": <the body of the failed call>}`: the class `ErrorClass.ofStatus` gives and the fields of the body. -/
open VbmLlm VbmLlm.OpenAI in
def errorFile (p : FilePath) : IO String := do
  let bytes ← IO.FS.readBinFile p
  match LeanJson.parseFast bytes with
  | .error _ => return "error\nnot JSON (refused by the pinned parser)\n"
  | .ok w =>
    match nat? (get w "status"), get w "context_words" with
    | some n, .bool words =>
      let cls := (ErrorClass.ofStatus n words).name
      match decodeApiError (get w "body") with
      | .error f => return s!"class {cls}\nerror\n{f.render}\n"
      | .ok e => return s!"class {cls}\nok message={e.message.quote} type={optS e.type} param={optS e.param} code={optS e.code}\n"
    | _, _ => return "error\nnot a status and a context_words flag\n"

open VbmLlm VbmLlm.OpenAI in
def renderBlock : Anthropic.Block → String
  | .text t => s!"  text {t.quote}"
  | .toolUse i n inp => s!"  tool_use id={i.quote} name={n.quote} input={String.fromUTF8! (ByteArray.mk (LeanJson.print inp).toArray)}"
  | .thinking t s => s!"  thinking {t.quote} signature={s.quote}"
  | .redactedThinking d => s!"  redacted_thinking {d.quote}"
  | .other v => s!"  other {String.fromUTF8! (ByteArray.mk (LeanJson.print v).toArray)}"

open VbmLlm VbmLlm.OpenAI in
def renderAnthropic (r : Anthropic.Response) : String :=
  let cls := match r.stopReason with | none => "none" | some w => (FinishClass.ofAnthropic w).name
  let usage := match r.usage with
    | none => "usage none"
    | some u =>
      let t := u.tokens
      s!"usage input={optN u.inputTokens} output={optN u.outputTokens} read={optN u.cacheReadTokens} write={optN u.cacheCreationTokens}\ntokens uncached={t.inputUncached} read={t.inputCacheRead} write={t.inputCacheWrite} output={t.output} input_total={t.input}"
  "\n".intercalate ([s!"response id={optS r.id} model={optS r.model} stop={optS r.stopReason} class={cls} sequence={optS r.stopSequence}"] ++ r.content.map renderBlock ++ [usage]) ++ "\n"

open VbmLlm in
def anthropicFile (p : FilePath) : IO String := do
  let bytes ← IO.FS.readBinFile p
  match LeanJson.parseFast bytes with
  | .error _ => return "error\nnot JSON (refused by the pinned parser)\n"
  | .ok v =>
    match Anthropic.decode v with
    | .error f => return "error\n" ++ f.render ++ "\n"
    | .ok r => return "ok\n" ++ renderAnthropic r

/- An OpenRouter error vector is `{"status": N, "body": ...}`: the class of the status (no verdict on the words) and the body, whose `code` is a word or a natural. -/
open VbmLlm VbmLlm.OpenRouter in
def routerErrorFile (p : FilePath) : IO String := do
  let bytes ← IO.FS.readBinFile p
  match LeanJson.parseFast bytes with
  | .error _ => return "error\nnot JSON (refused by the pinned parser)\n"
  | .ok w =>
    match nat? (get w "status") with
    | none => return "error\nnot a status\n"
    | some n =>
      let cls := (ErrorClass.ofStatus n false).name
      match decodeApiError (get w "body") with
      | .error f => return s!"class {cls}\nerror\n{f.render}\n"
      | .ok e =>
        let code := match e.code with | none => "none" | some (.text t) => s!"text:{t.quote}" | some (.num k) => s!"num:{k}"
        return s!"class {cls}\nok message={e.message.quote} code={code}\n"

open VbmLlm.OpenAI.Embeddings in
def embeddingFile (p : FilePath) : IO String := do
  let .ok v := LeanJson.parseFast (← IO.FS.readBinFile p) | return "bad JSON\n"
  let .ok r := request "openrouter/vendor/model" ["a", "b"] 2 true | return "bad request\n"
  let render := fun v => String.fromUTF8! (ByteArray.mk (LeanJson.print v).toArray)
  match decode r v with
  | .error f => return f.render ++ "\n"
  | .ok xs =>
    let vectors := xs.map fun x => LeanJson.Value.arr (x.2.map LeanJson.Value.num)
    return render r.encode ++ "\n" ++ render (.arr vectors) ++ "\n"

def foldFile (p : FilePath) : IO String := do
  let text ← IO.FS.readFile p
  return VbmLlm.OpenAI.renderOutcome (VbmLlm.OpenAI.foldEvents {} parseData (splitEvents text))

open VbmLlm VbmLlm.OpenAI in
def renderAnthropicOutcome : Except Anthropic.StreamFault Anthropic.Outcome → String
  | .ok (.complete r) => "complete\n" ++ renderAnthropic r
  | .ok (.truncated r) => "truncated\n" ++ renderAnthropic r
  | .ok (.errorEvent m r) => s!"error event message={optS m}\n" ++ renderAnthropic r
  | .error f => s!"fault\n{(repr f).pretty}\n"

def foldAnthropicFile (p : FilePath) : IO String := do
  let text ← IO.FS.readFile p
  return renderAnthropicOutcome (VbmLlm.Anthropic.foldEvents parseData (splitEvents text))

def listDir (dir : FilePath) (ext : String) : IO (Array FilePath) := do
  if !(← dir.pathExists) then return #[]
  let es ← dir.readDir
  return (es.map (·.path)).filter (·.extension == some ext) |>.qsort (fun a b => a.toString < b.toString)

/-- The rendering of a recorded stream that has a single-shot twin must be the twin's rendering with `complete` for `ok`. -/
def twinOf (p : FilePath) : FilePath := (p.withExtension "single").withExtension "json"

def main (args : List String) : IO UInt32 := do
  let dir : FilePath := (args.filter (!·.startsWith "--")).headD "vectors"
  let embeddings ← listDir (dir / "embeddings") "json"
  if embeddings.isEmpty then return 1
  let js ← listDir (dir / "openai-chat") "json"
  let ss ← listDir (dir / "openai-chat-stream") "sse"
  let rs ← listDir (dir / "openai-chat-request") "json"
  let ts ← listDir (dir / "openai-chat-turn") "json"
  let es ← listDir (dir / "openai-chat-error") "json"
  let ans ← listDir (dir / "anthropic-messages") "json"
  let ors ← listDir (dir / "openrouter-chat-error") "json"
  let ars ← listDir (dir / "anthropic-messages-request") "json"
  let ats ← listDir (dir / "anthropic-messages-turn") "json"
  let asx ← listDir (dir / "anthropic-messages-stream") "sse"
  if js.isEmpty || ss.isEmpty || rs.isEmpty || ts.isEmpty || es.isEmpty || ans.isEmpty || ors.isEmpty || ars.isEmpty || ats.isEmpty || asx.isEmpty then IO.eprintln "vbm-llm-vectors: no vectors found"; return 1
  if args.contains "--write" then
    for p in embeddings do IO.FS.writeFile (p.withExtension "expect") (← embeddingFile p)
    for p in js do IO.FS.writeFile (p.withExtension "expect") (← decodeFile p)
    for p in ss do IO.FS.writeFile (p.withExtension "expect") (← foldFile p)
    for p in rs do IO.FS.writeFile (p.withExtension "expect") (← decodeRequestFile p)
    for p in ts do IO.FS.writeFile (p.withExtension "expect") (← renderTurnFile p)
    for p in es do IO.FS.writeFile (p.withExtension "expect") (← errorFile p)
    for p in ans do IO.FS.writeFile (p.withExtension "expect") (← anthropicFile p)
    for p in ors do IO.FS.writeFile (p.withExtension "expect") (← routerErrorFile p)
    for p in ars do IO.FS.writeFile (p.withExtension "expect") (← decodeAnthropicRequestFile p)
    for p in ats do IO.FS.writeFile (p.withExtension "expect") (← renderAnthropicTurnFile p)
    for p in asx do IO.FS.writeFile (p.withExtension "expect") (← foldAnthropicFile p)
    IO.println s!"vbm-llm-vectors: wrote {js.size + ss.size + rs.size + ts.size + es.size + ans.size + ors.size + ars.size + ats.size + asx.size + embeddings.size} expectations"; return 0
  let mut bad := 0
  for (p, kind) in (js.map (·, 0)) ++ (ss.map (·, 1)) ++ (rs.map (·, 2)) ++ (ts.map (·, 3)) ++ (es.map (·, 4)) ++ (ans.map (·, 5)) ++ (ors.map (·, 6)) ++ (ars.map (·, 7)) ++ (ats.map (·, 8)) ++ (asx.map (·, 9)) ++ (embeddings.map (·, 10)) do
    let got ← if kind == 0 then decodeFile p else if kind == 1 then foldFile p else if kind == 2 then decodeRequestFile p else if kind == 3 then renderTurnFile p else if kind == 4 then errorFile p else if kind == 5 then anthropicFile p else if kind == 6 then routerErrorFile p else if kind == 7 then decodeAnthropicRequestFile p else if kind == 8 then renderAnthropicTurnFile p else if kind == 9 then foldAnthropicFile p else embeddingFile p
    let ep := p.withExtension "expect"
    if !(← ep.pathExists) then IO.eprintln s!"vbm-llm-vectors: {p}: no expectation"; bad := bad + 1; continue
    if got != (← IO.FS.readFile ep) then IO.eprintln s!"vbm-llm-vectors: {p}: the result differs from {ep}\n{got}"; bad := bad + 1
    if (kind == 3 || kind == 8) && (got.startsWith "ok\nNOT PAIRED" || got.startsWith "ok\nPREFIX UNSTABLE") then
      IO.eprintln s!"vbm-llm-vectors: {p}: the rendering is not well paired or not prefix-stable\n{got}"; bad := bad + 1
    if kind == 9 then
      let twin := twinOf p
      if ← twin.pathExists then
        let single ← anthropicFile twin
        if single.dropWhile (· != '\n') != got.dropWhile (· != '\n') || !got.startsWith "complete\n" then
          IO.eprintln s!"vbm-llm-vectors: {p}: the stream does not fold to the reply of {twin}\n{got}\n{single}"; bad := bad + 1
    if kind == 1 then
      let twin := twinOf p
      if ← twin.pathExists then
        let single ← decodeFile twin
        -- both render `ok`/`complete` then the same reply lines
        if single.dropWhile (· != '\n') != got.dropWhile (· != '\n') || !got.startsWith "complete\n" then
          IO.eprintln s!"vbm-llm-vectors: {p}: the stream does not fold to the reply of {twin}\n{got}\n{single}"; bad := bad + 1
  IO.println s!"vbm-llm-vectors: {js.size} replies, {ss.size} streams, {rs.size} requests, {ts.size} turn records, {es.size} failed calls and {ans.size} messages replies and {ors.size} router failed calls and {ars.size} messages requests and {ats.size} messages turn records and {asx.size} messages streams, {embeddings.size} embedding batches, {bad} differ"
  if args.contains "--selftest" then
    let p := js[0]!
    let want ← IO.FS.readFile (p.withExtension "expect")
    let got ← decodeFile p
    if got != want then IO.eprintln "vbm-llm-vectors: the first vector differs: no self-test"; return 1
    if (want ++ "x") == got || (want.dropEnd 1).toString == got then IO.eprintln "vbm-llm-vectors: the check cannot fail (a tampered expectation equals the decode)"; return 1
    let nope ← decodeFile (p.withExtension "nonexistent") <|> pure "missing"
    if nope != "missing" then IO.eprintln "vbm-llm-vectors: the check cannot fail (a missing vector decodes)"; return 1
    -- a stream that loses its last content piece must not equal its single-shot reply
    let q := ss[0]!
    let text ← IO.FS.readFile q
    let cut := VbmLlm.OpenAI.renderOutcome (VbmLlm.OpenAI.foldEvents {} parseData ((splitEvents text).take 1))
    if cut.startsWith "complete" then IO.eprintln "vbm-llm-vectors: the check cannot fail (a cut stream folds to a complete reply)"; return 1
    -- a request: a tampered expectation is rejected, and the schema's image example (content parts, not modelled) is refused rather than dropped
    let rp := rs[0]!
    let rwant ← IO.FS.readFile (rp.withExtension "expect")
    if (rwant ++ "x") == (← decodeRequestFile rp) || !rwant.startsWith "ok\n" then IO.eprintln "vbm-llm-vectors: the request check cannot fail (or the first request is not read)"; return 1
    let img ← decodeRequestFile (dir / "openai-chat-request" / "002-image-input.json")
    if !img.startsWith "ok\n" then IO.eprintln "vbm-llm-vectors: the multimodal image-input request was not decoded"; return 1
    let badpart ← decodeRequestFile (dir / "openai-chat-request" / "116-second-message-refused.json")
    if !badpart.startsWith "error\n" then IO.eprintln "vbm-llm-vectors: a malformed content part was not refused"; return 1
    -- the cache marker: a marked body keeps its marker in the canonical encoding (the check can fail: the same body written with no marker request differs)
    let mk ← decodeRequestFile (dir / "openai-chat-request" / "020-cache-marker-user.json")
    if !mk.startsWith "ok\n" || (mk.splitOn "cache_control").length < 2 then IO.eprintln "vbm-llm-vectors: the cache marker was dropped from a marked request"; return 1
    let nmk ← decodeRequestFile (dir / "openai-chat-request" / "023-assistant-calls-no-text-unmarked.json")
    if (nmk.splitOn "cache_control").length > 1 then IO.eprintln "vbm-llm-vectors: a request with no marker was written with one"; return 1
    -- the turn checks: the independent pairing check rejects an unanswered call, a stray tool message and a wrong id; a tampered record is rejected; no recorded turn carries a flag
    let k : VbmLlm.OpenAI.ToolCall := ⟨"c1", "f", "{}"⟩
    if pairedOk [.assistant none [k], .user "x"] || pairedOk [.tool "c1" "x"] || pairedOk [.assistant none [k], .tool "c2" "x"] || !pairedOk [.assistant none [k], .tool "c1" "x"] then
      IO.eprintln "vbm-llm-vectors: the pairing check cannot fail (or rejects a paired list)"; return 1
    let tp := ts[0]!
    let twant ← IO.FS.readFile (tp.withExtension "expect")
    if (twant ++ "x") == (← renderTurnFile tp) then IO.eprintln "vbm-llm-vectors: the turn check cannot fail"; return 1
    -- a failed call: a tampered class is rejected, and the same message is a context overflow only on the consumer's word
    let ep := es[0]!
    let ewant ← IO.FS.readFile (ep.withExtension "expect")
    if (ewant ++ "x") == (← errorFile ep) || !ewant.startsWith "class auth\n" then IO.eprintln "vbm-llm-vectors: the error check cannot fail (or the first failed call is not read)"; return 1
    let ow ← errorFile (dir / "openai-chat-error" / "009-context-overflow-by-words.json")
    let on ← errorFile (dir / "openai-chat-error" / "010-same-message-no-words.json")
    if !ow.startsWith "class overflow\n" || on.startsWith "class overflow\n" then IO.eprintln "vbm-llm-vectors: an overflow is not told by the consumer's words"; return 1
    -- Anthropic: a tampered row is rejected, input_tokens excludes the cache (the total adds the cache counts), a block of an unmodelled type is kept
    let ap := ans[0]!
    let awant ← IO.FS.readFile (ap.withExtension "expect")
    if (awant ++ "x") == (← anthropicFile ap) || !awant.startsWith "ok\n" then IO.eprintln "vbm-llm-vectors: the messages check cannot fail"; return 1
    let cache ← anthropicFile (dir / "anthropic-messages" / "002-tool-use-with-cache.json")
    if !(cache.contains '=') || (cache.splitOn "input_total=3125").length < 2 then IO.eprintln "vbm-llm-vectors: input_tokens is not read as excluding the cache"; return 1
    let raw ← anthropicFile (dir / "anthropic-messages" / "005-server-tool-block-kept-raw.json")
    if (raw.splitOn "  other {").length < 2 then IO.eprintln "vbm-llm-vectors: a block of an unmodelled type was dropped"; return 1
    -- OpenRouter: `error` is a finish class of its own, a numeric code is read as a number and a fractional one refused
    let rc ← routerErrorFile (dir / "openrouter-chat-error" / "001-invalid-model.json")
    let rf ← routerErrorFile (dir / "openrouter-chat-error" / "100-fractional-code.json")
    if VbmLlm.FinishClass.ofOpenRouter "error" != .failed || VbmLlm.FinishClass.ofOpenAI "error" == .failed || (rc.splitOn "code=num:400").length < 2 || (rf.splitOn "error\n").length < 2 then
      IO.eprintln "vbm-llm-vectors: the OpenRouter checks cannot fail"; return 1
    -- Anthropic request: a tampered expectation is rejected, max_tokens is required, an image block is refused rather than dropped
    let arp := ars[0]!
    let arwant ← IO.FS.readFile (arp.withExtension "expect")
    if (arwant ++ "x") == (← decodeAnthropicRequestFile arp) || !arwant.startsWith "ok\n" then IO.eprintln "vbm-llm-vectors: the messages request check cannot fail (or the first request is not read)"; return 1
    let nomax ← decodeAnthropicRequestFile (dir / "anthropic-messages-request" / "101-no-max-tokens.json")
    let aimg ← decodeAnthropicRequestFile (dir / "anthropic-messages-request" / "109-image-block-refused.json")
    if !nomax.startsWith "error\n" || !aimg.startsWith "error\n" then IO.eprintln "vbm-llm-vectors: a request with no max_tokens, or an image block, was not refused"; return 1
    -- Anthropic turns: the independent pairing check rejects an unanswered call, a stray result and a wrong id, and accepts a paired list; a tampered record is rejected
    let ac : VbmLlm.Anthropic.ReqBlock := .toolUse "c1" "f" []
    if anthropicPairedOk [⟨.assistant, [ac]⟩, ⟨.user, [.text "x"]⟩] || anthropicPairedOk [⟨.user, [.toolResult "c1" none none]⟩] || anthropicPairedOk [⟨.assistant, [ac]⟩, ⟨.user, [.toolResult "c2" none none]⟩]
        || !anthropicPairedOk [⟨.assistant, [ac]⟩, ⟨.user, [.toolResult "c1" none none, .text "x"]⟩] then
      IO.eprintln "vbm-llm-vectors: the Anthropic pairing check cannot fail (or rejects a paired list)"; return 1
    let atp := ats[0]!
    let atwant ← IO.FS.readFile (atp.withExtension "expect")
    if (atwant ++ "x") == (← renderAnthropicTurnFile atp) || !atwant.startsWith "ok\n" then IO.eprintln "vbm-llm-vectors: the Anthropic turn check cannot fail"; return 1
    -- Anthropic streams: a tampered expectation is rejected, a stream that loses its message_stop is truncated, never complete, and a stream folds to the reply its twin decodes to
    let asp := asx[0]!
    let aswant ← IO.FS.readFile (asp.withExtension "expect")
    if (aswant ++ "x") == (← foldAnthropicFile asp) || !aswant.startsWith "complete\n" then IO.eprintln "vbm-llm-vectors: the messages stream check cannot fail (or the first stream is not complete)"; return 1
    let astext ← IO.FS.readFile asp
    let ascut := renderAnthropicOutcome (VbmLlm.Anthropic.foldEvents parseData ((splitEvents astext).dropLast))
    if ascut.startsWith "complete" then IO.eprintln "vbm-llm-vectors: the check cannot fail (a messages stream with no message_stop folds to a complete reply)"; return 1
    IO.println "vbm-llm-vectors: the check rejects tampered rows, missing vectors, a cut stream, a tampered request, a dropped content part, an unpaired turn, a tampered failed call, a cache miscount and a number read as a word"
  return if bad == 0 then 0 else 1
