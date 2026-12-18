module

public import LeanJson.Compat
public import VbmLlm.OpenAI.Response

/-! # VbmLlm.OpenResponses: Multi-Provider Open Responses Wire Specification

Pure, total, decidable Lean 4.37.0 implementation of the Open Responses specification
(`https://www.openresponses.org/specification`):

1. **Polymorphic `Item` state machines:** `message` (`UserContent` / `ModelContent`),
   `function_call`, `function_call_output`, `reasoning` (`content`, `summary`, `encrypted_content`),
   and provider-prefixed extension items (`providerSlug:typeName`).
2. **Cache-preserving `ToolChoice.allowedTools`, `previous_response_id`, `truncation`, `service_tier`:**
   `allowed_tools` restricts executable tools while keeping `tools` identical for KV cache coherence
   (`allowedTools_preserves_tools_universe`).
3. **Semantic SSE streaming state machine (`foldEvent`, `decodeSseReply`):**
   Handles `response.output_item.added`, `response.content_part.added`, `response.output_text.delta/done`,
   `response.function_call_arguments.delta/done`, `response.reasoning_text.delta`,
   `response.reasoning_summary_text.delta`, `response.output_item.done`, and terminal events
   `response.completed` / `response.failed` / `response.incomplete` (with or without `[DONE]`).
   Provider-prefixed extension events are safely ignored (`extension_event_preserves_state`).
4. **Chat-completions bridge (`fromChatCompletionBody`, `decodeIfOpenResponses`, `rewriteEndpointUrl`):**
   Enables any `vbm-llm` consumer to speak Open Responses on `/responses` endpoints while leaving
   `/chat/completions` traffic byte-identical.

Pure: no I/O, no heuristics. -/

@[expose] public section

open LeanJson.Compat

namespace VbmLlm.OpenResponses

/-! ## 1. Item Lifecycle & Content Unions -/

inductive ItemStatus where
  | inProgress
  | incomplete
  | completed
  deriving DecidableEq, Repr

def ItemStatus.toWord : ItemStatus → String
  | .inProgress => "in_progress"
  | .incomplete => "incomplete"
  | .completed  => "completed"

def ItemStatus.ofWord? : String → Option ItemStatus
  | "in_progress" => some .inProgress
  | "incomplete"  => some .incomplete
  | "completed"   => some .completed
  | _             => none

def ItemStatus.isTerminal : ItemStatus → Bool
  | .inProgress => false
  | .incomplete => true
  | .completed  => true

theorem itemStatus_terminal_iff (s : ItemStatus) :
    s.isTerminal = true ↔ s = .incomplete ∨ s = .completed := by
  cases s <;> simp [ItemStatus.isTerminal]

inductive UserContent where
  | inputText (text : String)
  | inputImage (imageUrl : String) (detail : Option String := none)
  deriving DecidableEq, Repr

def UserContent.toJson : UserContent → Json
  | .inputText t => Json.mkObj [("type", "input_text"), ("text", .str t)]
  | .inputImage u d =>
    let base : List (String × Json) := [("type", "input_image"), ("image_url", .str u)]
    Json.mkObj (match d with | some dt => base ++ [("detail", .str dt)] | none => base)

inductive ModelContent where
  | outputText (text : String)
  | refusal (refusal : String)
  deriving DecidableEq, Repr

def ModelContent.toJson : ModelContent → Json
  | .outputText t => Json.mkObj [("type", "output_text"), ("text", .str t)]
  | .refusal r    => Json.mkObj [("type", "refusal"), ("refusal", .str r)]

structure ReasoningItem where
  id               : String := ""
  status           : ItemStatus := .completed
  content          : List String := []
  summary          : List String := []
  encryptedContent : Option String := none
  deriving DecidableEq, Repr

inductive Item where
  | userMessage (role : String) (parts : List UserContent)
  | assistantMessage (id : String) (status : ItemStatus) (parts : List ModelContent)
  | functionCall (id callId name arguments : String) (status : ItemStatus := .completed)
  | functionCallOutput (callId output : String)
  | reasoning (r : ReasoningItem)
  | extension (id providerSlug typeName : String) (status : ItemStatus) (raw : Json)

def Item.toJson : Item → Json
  | .userMessage role parts =>
    Json.mkObj [
      ("type", "message"),
      ("role", .str role),
      ("content", Json.arr (parts.map UserContent.toJson).toArray)
    ]
  | .assistantMessage id status parts =>
    Json.mkObj [
      ("type", "message"),
      ("id", .str id),
      ("role", "assistant"),
      ("status", .str status.toWord),
      ("content", Json.arr (parts.map ModelContent.toJson).toArray)
    ]
  | .functionCall id callId name args status =>
    let base : List (String × Json) := [
      ("type", "function_call"),
      ("call_id", .str callId),
      ("name", .str name),
      ("arguments", .str args),
      ("status", .str status.toWord)
    ]
    Json.mkObj (if id.isEmpty then base else ("id", .str id) :: base)
  | .functionCallOutput callId out =>
    Json.mkObj [
      ("type", "function_call_output"),
      ("call_id", .str callId),
      ("output", .str out)
    ]
  | .reasoning r =>
    let base : List (String × Json) := [
      ("type", "reasoning"),
      ("status", .str r.status.toWord),
      ("summary", Json.arr (r.summary.map fun s => Json.mkObj [("type", "summary_text"), ("text", .str s)]).toArray),
      ("content", Json.arr (r.content.map fun c => Json.mkObj [("type", "output_text"), ("text", .str c)]).toArray)
    ]
    Json.mkObj (match r.encryptedContent with
      | some enc => base ++ [("encrypted_content", .str enc)]
      | none => base)
  | .extension id slug ty status _ =>
    Json.mkObj [
      ("type", .str s!"{slug}:{ty}"),
      ("id", .str id),
      ("status", .str status.toWord)
    ]

/-! ## 2. Request Surface (`ToolChoice`, `allowed_tools`, `Truncation`, `Request`) -/

inductive ToolChoice where
  | auto
  | required
  | none
  | function (name : String)
  | allowedTools (tools : List String)
  deriving DecidableEq, Repr

def ToolChoice.toJson : ToolChoice → Json
  | .auto => .str "auto"
  | .required => .str "required"
  | .none => .str "none"
  | .function name => Json.mkObj [("type", "function"), ("name", .str name)]
  | .allowedTools ts =>
    Json.mkObj [
      ("type", "allowed_tools"),
      ("tools", Json.arr (ts.map fun n => Json.mkObj [("type", "function"), ("name", .str n)]).toArray)
    ]

inductive Truncation where
  | auto
  | disabled
  deriving DecidableEq, Repr

def Truncation.toWord : Truncation → String
  | .auto     => "auto"
  | .disabled => "disabled"

structure ToolDef where
  name        : String
  description : String
  parameters  : Json

def ToolDef.toJson (t : ToolDef) : Json :=
  Json.mkObj [
    ("type", "function"),
    ("name", .str t.name),
    ("description", .str t.description),
    ("parameters", t.parameters)
  ]

structure Request where
  model              : String
  input              : List Item
  instructions       : Option String := none
  tools              : List ToolDef := []
  toolChoice         : Option ToolChoice := none
  previousResponseId : Option String := none
  maxOutputTokens    : Option Nat := none
  stream             : Bool := true
  store              : Option Bool := none
  truncation         : Option Truncation := none
  serviceTier        : Option String := none
  reasoningEffort    : Option String := none

def Request.withAllowedTools (r : Request) (allowed : List String) : Request :=
  { r with toolChoice := some (.allowedTools allowed) }

theorem allowedTools_preserves_tools_universe (r : Request) (allowed : List String) :
    (r.withAllowedTools allowed).tools = r.tools := rfl

def Request.toJson (r : Request) : Json :=
  let fs : List (String × Json) :=
    [("model", .str r.model),
     ("input", Json.arr (r.input.map Item.toJson).toArray),
     ("stream", .bool r.stream)] ++
    (match r.instructions with | some ins => [("instructions", .str ins)] | none => []) ++
    (if r.tools.isEmpty then [] else [("tools", Json.arr (r.tools.map ToolDef.toJson).toArray)]) ++
    (match r.toolChoice with | some tc => [("tool_choice", tc.toJson)] | none => []) ++
    (match r.previousResponseId with | some pid => [("previous_response_id", .str pid)] | none => []) ++
    (match r.maxOutputTokens with | some n => [("max_output_tokens", (n : Json))] | none => []) ++
    (match r.store with | some b => [("store", .bool b)] | none => []) ++
    (match r.truncation with | some tr => [("truncation", .str tr.toWord)] | none => []) ++
    (match r.serviceTier with | some st => [("service_tier", .str st)] | none => []) ++
    (match r.reasoningEffort with | some ef => [("reasoning", Json.mkObj [("effort", .str ef)])] | none => [])
  Json.mkObj fs

/-! ## 3. URL Detection & Chat-Completions Request Translator -/

def stripSuffixChars (cs suf : List Char) : List Char :=
  let rc := cs.reverse
  let rs := suf.reverse
  if rs.isPrefixOf rc then (rc.drop rs.length).reverse else cs

def hasSuffixChars (cs suf : List Char) : Bool :=
  suf.reverse.isPrefixOf cs.reverse

def isResponsesUrl (url : String) : Bool :=
  let c := stripSuffixChars url.toList ['/']
  hasSuffixChars c "/responses".toList || hasSuffixChars c "/responses/chat/completions".toList

def rewriteEndpointUrl (url : String) (apiStyleEnv : Option String) : Bool × String :=
  let forced := apiStyleEnv == some "responses" || apiStyleEnv == some "openresponses"
  let isResp := forced || isResponsesUrl url
  if !isResp then (false, url)
  else
    let c1 := stripSuffixChars url.toList ['/']
    let c2 := stripSuffixChars c1 "/chat/completions".toList
    let c3 := stripSuffixChars c2 "/responses".toList
    (true, String.ofList c3 ++ "/responses")

def jStr (j : Json) (k : String) : Option String :=
  match j.getObjVal? k with
  | .ok (.str s) => some s
  | _ => none

def jNat (j : Json) (k : String) : Option Nat :=
  match j.getObjVal? k with
  | .ok (.num n) => if n.exponent == 0 && n.mantissa >= 0 then some n.mantissa.toNat else none
  | _ => none

def jBool (j : Json) (k : String) : Option Bool :=
  match j.getObjVal? k with
  | .ok (.bool b) => some b
  | _ => none

def parseUserContentParts (v : Json) : List UserContent :=
  match v with
  | .str s => if s.isEmpty then [] else [.inputText s]
  | .arr xs =>
    xs.toList.filterMap fun p =>
      match jStr p "type" with
      | some "text" | some "input_text" => (jStr p "text").map .inputText
      | some "image_url" =>
        match p.getObjVal? "image_url" with
        | .ok (.str u) => some (.inputImage u none)
        | .ok obj => (jStr obj "url").map fun u => .inputImage u (jStr obj "detail")
        | _ => none
      | some "input_image" => (jStr p "image_url").map fun u => .inputImage u (jStr p "detail")
      | _ => none
  | _ => []

def translateChatMessage (m : Json) : Option String × List Item :=
  match jStr m "role" with
  | some "system" =>
    let txt := match m.getObjVal? "content" with
      | .ok (.str s) => some s
      | .ok (.arr xs) =>
        let parts := xs.toList.filterMap fun p => jStr p "text"
        if parts.isEmpty then none else some ("\n".intercalate parts)
      | _ => none
    (txt, [])
  | some "user" =>
    let parts := match m.getObjVal? "content" with
      | .ok c => parseUserContentParts c
      | _ => []
    (none, if parts.isEmpty then [] else [.userMessage "user" parts])
  | some "tool" =>
    let cid := (jStr m "tool_call_id").getD ""
    let out := match m.getObjVal? "content" with
      | .ok (.str s) => s
      | .ok other => other.compress
      | _ => ""
    (none, [.functionCallOutput cid out])
  | some "assistant" =>
    let textItems : List Item := match m.getObjVal? "content" with
      | .ok (.str s) => if s.isEmpty then [] else [.assistantMessage "" .completed [.outputText s]]
      | _ => []
    let callItems : List Item := match m.getObjVal? "tool_calls" with
      | .ok (.arr cs) =>
        cs.toList.filterMap fun tc =>
          let cid := (jStr tc "id").getD ""
          match tc.getObjVal? "function" with
          | .ok fn =>
            let name := (jStr fn "name").getD ""
            let args := (jStr fn "arguments").getD "{}"
            if name.isEmpty then none else some (.functionCall "" cid name args .completed)
          | _ => none
      | _ => []
    (none, textItems ++ callItems)
  | _ => (none, [])

def translateToolDef (j : Json) : Option ToolDef :=
  match j.getObjVal? "function" with
  | .ok fn =>
    let name := (jStr fn "name").getD ""
    let desc := (jStr fn "description").getD ""
    let params := match fn.getObjVal? "parameters" with | .ok p => p | _ => Json.mkObj []
    if name.isEmpty then none else some { name := name, description := desc, parameters := params }
  | _ =>
    let name := (jStr j "name").getD ""
    let desc := (jStr j "description").getD ""
    let params := match j.getObjVal? "parameters" with | .ok p => p | _ => Json.mkObj []
    if name.isEmpty then none else some { name := name, description := desc, parameters := params }

def fromChatCompletionBody (body : String) : String :=
  match Json.parse body with
  | .error _ => body
  | .ok j =>
    match j.getObjVal? "input" with
    | .ok _ => body
    | .error _ =>
      let model := (jStr j "model").getD ""
      let stream := (jBool j "stream").getD true
      let maxOut := (jNat j "max_tokens").orElse (fun _ => jNat j "max_completion_tokens")
      let effort := match j.getObjVal? "reasoning" with
        | .ok r => jStr r "effort"
        | _ => jStr j "reasoning_effort"
      let msgs : List Json := match j.getObjVal? "messages" with
        | .ok (.arr xs) => xs.toList
        | _ => []
      let translated := msgs.map translateChatMessage
      let sysParts := translated.filterMap Prod.fst
      let instr : Option String := if sysParts.isEmpty then none else some ("\n\n".intercalate sysParts)
      let items := translated.flatMap Prod.snd
      let tools : List ToolDef := match j.getObjVal? "tools" with
        | .ok (.arr ts) => ts.toList.filterMap translateToolDef
        | _ => []
      let req : Request := {
        model := model
        input := items
        instructions := instr
        tools := tools
        maxOutputTokens := maxOut
        stream := stream
        store := some false
        truncation := some .disabled
        reasoningEffort := effort
      }
      req.toJson.compress

/-! ## 4. Semantic SSE Streaming State Machine & Decoded Reply -/

/-- Decoded Open Responses reply (generic across any `vbm-llm` consumer). -/
structure DecodedReply where
  content   : String
  calls     : List VbmLlm.OpenAI.ToolCall
  served    : Option String
  finish    : Option String
  usage     : Option VbmLlm.OpenAI.Usage
  reasoning : Option String
  deriving Repr

structure StreamState where
  text        : String := ""
  reasoning   : String := ""
  calls       : List (String × String × String) := []
  activeCalls : List (String × String × String) := []
  callArgs    : List (String × String) := []
  served      : Option String := none
  finish      : Option String := none
  usage       : Option VbmLlm.OpenAI.Usage := none
  terminal    : Bool := false
  failedMsg   : Option String := none
  deriving Repr

inductive StreamEvent where
  | outputItemAdded (itemId itemType callId name : String)
  | outputTextDelta (delta : String)
  | functionCallArgsDelta (itemId delta : String)
  | functionCallArgsDone (itemId args : String)
  | reasoningDelta (delta : String)
  | outputItemDone (item : Json)
  | responseCompleted (resp : Json)
  | responseIncomplete (resp : Json)
  | responseFailed (message : String)
  | extension (eventType : String)

def appendCallArg (m : List (String × String)) (itemId delta : String) : List (String × String) :=
  match m with
  | [] => [(itemId, delta)]
  | (k, v) :: tl => if k == itemId then (k, v ++ delta) :: tl else (k, v) :: appendCallArg tl itemId delta

def setCallArg (m : List (String × String)) (itemId args : String) : List (String × String) :=
  match m with
  | [] => [(itemId, args)]
  | (k, v) :: tl => if k == itemId then (k, args) :: tl else (k, v) :: setCallArg tl itemId args

def lookupStr (m : List (String × String)) (k : String) : String :=
  match m.find? (fun p => p.1 == k) with
  | some (_, v) => v
  | none => ""

def parseUsageOf (j : Json) : Option VbmLlm.OpenAI.Usage :=
  match j.getObjVal? "usage" with
  | .ok u =>
    let inp := (jNat u "input_tokens").getD ((jNat u "prompt_tokens").getD 0)
    let out := (jNat u "output_tokens").getD ((jNat u "completion_tokens").getD 0)
    let cached := match u.getObjVal? "input_tokens_details" with
      | .ok d => (jNat d "cached_tokens").getD 0
      | _ => 0
    let reas := match u.getObjVal? "output_tokens_details" with
      | .ok d => jNat d "reasoning_tokens"
      | _ => none
    some {
      promptTokens := some inp
      completionTokens := some out
      totalTokens := some (inp + out)
      cachedTokens := some cached
      reasoningTokens := reas
      cost := none
    }
  | _ => none

def foldEvent (st : StreamState) (ev : StreamEvent) : StreamState :=
  match ev with
  | .outputItemAdded itemId itemType callId name =>
    if itemType == "function_call" then
      { st with activeCalls := st.activeCalls ++ [(itemId, callId, name)] }
    else st
  | .outputTextDelta delta =>
    { st with text := st.text ++ delta }
  | .functionCallArgsDelta itemId delta =>
    { st with callArgs := appendCallArg st.callArgs itemId delta }
  | .functionCallArgsDone itemId args =>
    { st with callArgs := setCallArg st.callArgs itemId args }
  | .reasoningDelta delta =>
    { st with reasoning := st.reasoning ++ delta }
  | .outputItemDone item =>
    match jStr item "type" with
    | some "function_call" =>
      let itemId := (jStr item "id").getD ""
      let cid := (jStr item "call_id").getD itemId
      let name := (jStr item "name").getD ""
      let args := (jStr item "arguments").getD (lookupStr st.callArgs itemId)
      if name.isEmpty then st
      else { st with calls := st.calls ++ [(cid, name, args)] }
    | _ => st
  | .responseCompleted resp =>
    { st with
      served := (jStr resp "model").orElse (fun _ => st.served)
      finish := some (if st.calls.isEmpty then "stop" else "tool_calls")
      usage := (parseUsageOf resp).orElse (fun _ => st.usage)
      terminal := true }
  | .responseIncomplete resp =>
    { st with
      served := (jStr resp "model").orElse (fun _ => st.served)
      finish := some "length"
      usage := (parseUsageOf resp).orElse (fun _ => st.usage)
      terminal := true }
  | .responseFailed msg =>
    { st with finish := some "error", failedMsg := some msg, terminal := true }
  | .extension _ => st

theorem extension_event_preserves_state (st : StreamState) (ty : String) :
    foldEvent st (.extension ty) = st := rfl

theorem terminal_completed_sets_done (st : StreamState) (resp : Json) :
    (foldEvent st (.responseCompleted resp)).terminal = true := rfl

def decodeStreamEvent (j : Json) : StreamEvent :=
  match jStr j "type" with
  | some "response.output_item.added" =>
    match j.getObjVal? "item" with
    | .ok item =>
      .outputItemAdded ((jStr item "id").getD "") ((jStr item "type").getD "")
        ((jStr item "call_id").getD "") ((jStr item "name").getD "")
    | _ => .extension "response.output_item.added"
  | some "response.output_text.delta" =>
    .outputTextDelta ((jStr j "delta").getD "")
  | some "response.function_call_arguments.delta" =>
    .functionCallArgsDelta ((jStr j "item_id").getD "") ((jStr j "delta").getD "")
  | some "response.function_call_arguments.done" =>
    .functionCallArgsDone ((jStr j "item_id").getD "") ((jStr j "arguments").getD "")
  | some "response.reasoning_text.delta" | some "response.reasoning_summary_text.delta" =>
    .reasoningDelta ((jStr j "delta").getD "")
  | some "response.output_item.done" =>
    match j.getObjVal? "item" with
    | .ok item => .outputItemDone item
    | _ => .extension "response.output_item.done"
  | some "response.completed" =>
    match j.getObjVal? "response" with
    | .ok resp => .responseCompleted resp
    | _ => .responseCompleted j
  | some "response.incomplete" =>
    match j.getObjVal? "response" with
    | .ok resp => .responseIncomplete resp
    | _ => .responseIncomplete j
  | some "response.failed" =>
    let msg := match j.getObjVal? "response" with
      | .ok r => match r.getObjVal? "error" with | .ok e => (jStr e "message").getD "response failed" | _ => "response failed"
      | _ => (jStr j "message").getD "response failed"
    .responseFailed msg
  | some other => .extension other
  | none => .extension ""

def stateToReply (st : StreamState) : Except String DecodedReply :=
  match st.failedMsg with
  | some err => .error s!"openresponses: {err}"
  | none =>
    let finalCalls : List (String × String × String) :=
      if !st.calls.isEmpty then st.calls
      else st.activeCalls.map fun (itemId, cid, name) =>
        (if cid.isEmpty then itemId else cid, name, lookupStr st.callArgs itemId)
    let wireCalls : List VbmLlm.OpenAI.ToolCall :=
      finalCalls.map fun (cid, name, args) => { id := cid, name := name, arguments := args }
    let reasOpt : Option String :=
      if st.reasoning.isEmpty then none else some st.reasoning
    .ok {
      content := st.text
      calls := wireCalls
      served := st.served
      finish := st.finish
      usage := st.usage
      reasoning := reasOpt
    }

def decodeResponseJson (j : Json) : Except String DecodedReply :=
  match j.getObjVal? "error" with
  | .ok (.obj _) =>
    let msg := match j.getObjVal? "error" with | .ok e => (jStr e "message").getD "openresponses error" | _ => "openresponses error"
    .error s!"openresponses: {msg}"
  | _ =>
    let outputs : List Json := match j.getObjVal? "output" with
      | .ok (.arr xs) => xs.toList
      | _ => []
    let textParts : List String := outputs.flatMap fun item =>
      match jStr item "type" with
      | some "message" =>
        match item.getObjVal? "content" with
        | .ok (.arr cs) =>
          cs.toList.filterMap fun p =>
            match jStr p "type" with
            | some "output_text" => jStr p "text"
            | _ => none
        | _ => []
      | _ => []
    let reasParts : List String := outputs.flatMap fun item =>
      match jStr item "type" with
      | some "reasoning" =>
        let rawC := match item.getObjVal? "content" with
          | .ok (.arr cs) => cs.toList.filterMap fun p => jStr p "text"
          | _ => []
        let sumC := match item.getObjVal? "summary" with
          | .ok (.arr cs) => cs.toList.filterMap fun p => jStr p "text"
          | _ => []
        if !rawC.isEmpty then rawC else sumC
      | _ => []
    let calls : List VbmLlm.OpenAI.ToolCall := outputs.filterMap fun item =>
      match jStr item "type" with
      | some "function_call" =>
        let cid := (jStr item "call_id").getD ((jStr item "id").getD "")
        let name := (jStr item "name").getD ""
        let args := (jStr item "arguments").getD "{}"
        if name.isEmpty then none else some { id := cid, name := name, arguments := args }
      | _ => none
    let usage := parseUsageOf j
    let status := (jStr j "status").getD "completed"
    let finish := if status == "incomplete" then some "length"
                  else if status == "failed" then some "error"
                  else some (if calls.isEmpty then "stop" else "tool_calls")
    let reas := "\n".intercalate reasParts
    .ok {
      content := String.join textParts
      calls := calls
      served := jStr j "model"
      finish := finish
      usage := usage
      reasoning := if reas.isEmpty then none else some reas
    }

def decodeSseReply (raw : String) : Except String DecodedReply :=
  let lines := raw.splitOn "\n"
  let dataPayloads : List String := lines.filterMap fun line =>
    let trimmed := line.trimAscii.toString
    if trimmed.startsWith "data:" then
      let body := (trimmed.drop 5).toString.trimAscii.toString
      if body.isEmpty || body == "[DONE]" then none else some body
    else none
  let events := dataPayloads.filterMap fun s =>
    match Json.parse s with
    | .ok j => some (decodeStreamEvent j)
    | .error _ => none
  stateToReply (events.foldl foldEvent {})

def isOpenResponsesPayload (raw : String) : Bool :=
  let t := raw.trimAscii.toString
  if t.startsWith "{" then
    match Json.parse t with
    | .ok j =>
      jStr j "object" == some "response" ||
      (match j.getObjVal? "output" with | .ok (.arr _) => true | _ => false)
    | .error _ => false
  else
    (raw.splitOn "event: response.").length > 1 ||
    (raw.splitOn "\"type\":\"response.").length > 1 ||
    (raw.splitOn "\"type\": \"response.").length > 1

def decodeIfOpenResponses (raw : String) : Option (Except String DecodedReply) :=
  if !isOpenResponsesPayload raw then none
  else
    let t := raw.trimAscii.toString
    if t.startsWith "{" then
      match Json.parse t with
      | .ok j => some (decodeResponseJson j)
      | .error e => some (.error s!"openresponses: invalid JSON: {e}")
    else
      some (decodeSseReply raw)

/-! ## Non-vacuity witnesses (`decide +kernel`) -/

example : isResponsesUrl "https://api.openai.com/v1/responses" = true := by decide +kernel
example : isResponsesUrl "https://api.openai.com/v1/responses/chat/completions" = true := by decide +kernel
example : isResponsesUrl "https://openrouter.ai/api/v1/chat/completions" = false := by decide +kernel

example : rewriteEndpointUrl "https://api.openai.com/v1/responses/chat/completions" none
    = (true, "https://api.openai.com/v1/responses") := by decide +kernel
example : rewriteEndpointUrl "https://openrouter.ai/api/v1/chat/completions" (some "responses")
    = (true, "https://openrouter.ai/api/v1/responses") := by decide +kernel
example : rewriteEndpointUrl "https://openrouter.ai/api/v1/chat/completions" none
    = (false, "https://openrouter.ai/api/v1/chat/completions") := by decide +kernel

example : ItemStatus.ofWord? (ItemStatus.completed.toWord) = some .completed := by decide +kernel
example : ItemStatus.incomplete.isTerminal = true := by decide +kernel
example : ItemStatus.inProgress.isTerminal = false := by decide +kernel

example :
    (foldEvent (foldEvent (foldEvent {} (.outputTextDelta "Hello")) (.extension "acme:trace_event")) (.outputTextDelta " world")).text
      = "Hello world" := by decide +kernel

end VbmLlm.OpenResponses

end
