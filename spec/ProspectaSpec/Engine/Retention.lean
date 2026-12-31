module
public import ProspectaSpec.Engine.EmbeddingSettings
public import ProspectaSpec.Engine.ProviderSettings
public import VbmLlm.Wire
public import LeanJson.Parse
public import LeanJson.PrintBytes

namespace ProspectaSpec.Engine.Retention
open LeanJson EmbeddingSettings
@[expose] public section

/-- OpenRouter provider-selection §Zero Data Retention Enforcement. Provider
    settings still govern Safety Retention. This requests the routing contract,
    not independent evidence about a remote machine's storage. -/
def preferences : Value := .obj [("zdr", .bool true), ("data_collection", .str "deny"),
  ("allow_fallbacks", .bool false)]

def routed (fields : List (String × Value)) : Value :=
  .obj (("provider", preferences) :: fields.filter (·.1 != "provider"))

theorem routing_required (fields : List (String × Value)) :
    VbmLlm.get (routed fields) "provider" = preferences := by
  change VbmLlm.go (fields.filter (·.1 != "provider")) "provider" preferences = preferences
  induction fields with
  | nil => rfl
  | cons a rest ih =>
    by_cases eq : a.1 = "provider" <;> simp [eq, VbmLlm.go, ih]

inductive Destination where
  | disabled | router | internal | unsupported
  deriving DecidableEq

/-- Literal local transport is not evidence of retention policy. Never send
    through a proxy under this exception, nor return an attested local receipt. -/
def localAddress (url : String) : Bool := Id.run do
  for prefixText in ["http://127.0.0.1:", "https://127.0.0.1:"] do
    if url.startsWith prefixText then
      let port := ((url.drop prefixText.length).toString.splitOn "/").headD ""
      return !port.isEmpty && port.toList.all Char.isDigit && port.toNat?.any (fun n => 0 < n && n ≤ 65535)
  return false

def destination (url path : String) (direct : Bool) : Destination :=
  if url.isEmpty then .disabled
  else if !path.isEmpty && url == routerBase ++ path then .router
  else if direct && localAddress url then .internal
  else .unsupported

def providerPath : Provider → String
  | .rerank => "/rerank"
  | .decision => "" -- no verified provider routing contract for System One
  | .writer | .synth | .probe | .witness | .judge => "/chat/completions"

structure Policy where
  embedding : Destination
  role : Provider → Destination

def policy : BaseIO Policy := do
  let proxies ← ["http_proxy", "HTTP_PROXY", "HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy"].mapM IO.getEnv
  let direct := proxies.all (fun p => p.all String.isEmpty)
  let embed ← EmbeddingSettings.read
  let url := ((embed.map Connection.url).getD "").dropEndWhile (· == '/')
  let target := if url.toString == routerBase then routerBase ++ "/embeddings" else url.toString
  -- The legacy constructor otherwise sends an OpenAI key to a custom base.
  let dest := destination target "/embeddings" direct
  let wrongKey := dest == .router && (← routerKey.read).isEmpty && !(← openAIKey.read).isEmpty
  let roles ← Provider.roles.mapM fun r => do
    return (r.name, destination ((← IO.getEnv r.urlName).getD "") (providerPath r) direct)
  return ⟨if wrongKey then .unsupported else dest, fun r => (roles.lookup r.name).getD .unsupported⟩

def refused := Program.structured 503 "{\"outcome\":\"unavailable\",\"reason\":\"retention\",\"retention\":\"unattested\",\"error\":\"unsupported processing destination\"}"

def send (dest : Destination) (role : Provider) (body : String) (ms : Nat) (k : Response → Program) : Program :=
  match dest with
  | .router => match parseFast body.toUTF8 with
    | .ok (.obj fields) => .post role (String.fromUTF8! (printBytes (routed fields))) ms k
    | _ => refused
  | .internal => .post role body ms k
  | _ => refused

/-- A proposed external POST is either refused or carries the encoded policy.
    Assumes the immutable host resolves this role to the checked router URL. -/
theorem router_post (r : Provider) (body : String) (ms : Nat) (k : Response → Program)
    (wire : String) (h : send .router r body ms k = .post r wire ms k) :
    ∃ fields, parseFast body.toUTF8 = .ok (.obj fields) ∧
      wire = String.fromUTF8! (printBytes (routed fields)) := by
  unfold send at h
  simp only at h
  split at h
  · rename_i fields parsed
    exact ⟨fields, parsed, (Program.post.inj h).2.1.symm⟩
  · simp [refused] at h

def receipt (attested : Bool) (code : Nat) (body : String) (structured : Bool) : Program :=
  let fields := if structured || code == 200 then
      match parseFast body.toUTF8 with
      | .ok (.obj kv) => kv
      | _ => [("error", Value.str "invalid engine response")]
    else [("error", Value.str body)]
  let label := if attested && code == 200 then "attested" else "unattested"
  .structured code (String.fromUTF8! (printBytes (.obj (("retention", .str label) :: fields.filter (·.1 != "retention")))))

/- Walk the compiled service continuations, never request-provided instructions.
    Child replies are internal slots, not public response envelopes. -/
mutual
def protect (p : Policy) (label : Option Bool) : Program → Program
  | .done r => match label with
    | some a => receipt a r.status r.body false
    | none => .done r
  | .structured n s => match label with
    | some a => receipt a n s true
    | none => .structured n s
  | .sql s a k => .sql s a fun x => protect p label (k x)
  | .inputSql s a k => .inputSql s a fun x => protect p label (k x)
  | .migrations k => .migrations fun x => protect p label (k x)
  | .sources k => .sources fun a b c => protect p label (k a b c)
  | .embeddingModel k => .embeddingModel fun x => protect p label (k x)
  | .settings k => .settings fun a b => protect p label (k a b)
  | .connect k => .connect fun x => protect p label (k x)
  | .utc k => .utc fun x => protect p label (k x)
  | .today k => .today fun x => protect p label (k x)
  | .sleep n k => .sleep n fun x => protect p label (k x)
  | .elapsed k => .elapsed fun x => protect p label (k x)
  | .model r k => .model r fun x => protect p label (k x)
  | .post r body ms k => send (p.role r) r body ms fun x => protect p label (k x)
  | .embed ts n k => if p.embedding == .unsupported then refused else
      .embed ts n fun x => protect p label (k x)
  | .dimension s k => if p.embedding == .unsupported then refused else
      .dimension s fun x => protect p label (k x)
  | .parallel ⟨js⟩ n ms k => .parallel ⟨children p js⟩ n ms fun x => protect p label (k x)
def children (p : Policy) : List Program → List Program
  | [] => []
  | j::js => protect p none j :: children p js
end

/-- Spire v1 §4: refuse unsupported external destinations before any outbound
    transfer. Preflight before even BEGIN, so a policy refusal cannot strand a write. -/
def admit (p : Policy) (label : Bool) (program : Program) : Program :=
  let routes := p.embedding :: Provider.roles.map p.role
  if Destination.unsupported ∈ routes then refused else
  protect p (if label then some (routes.contains .router && !routes.contains .internal) else none) program

theorem unsupported_refused (p : Policy) (label : Bool) (program : Program)
    (bad : Destination.unsupported ∈ p.embedding :: Provider.roles.map p.role) :
    admit p label program = refused := by
  unfold admit
  exact ite_eq_left bad

end
end ProspectaSpec.Engine.Retention
