module
public import VbmDocstore.Access
public import LeanJson.Compat
public import ProspectaSpec.SourceContract.Types

/-! One authenticated service credential denotes one actor. The deployment
owns this snapshot. Neither the actor nor grants come from command JSON. -/
namespace ProspectaSpec.Engine.Authority
open VbmAuthority
open LeanJson.Compat (Json)
@[expose] public section

inductive Target where
  | document (source : String)
  | withdrawal (documentId : String)
  | epoch (agent session : String) (seq : Nat)
  | collection
  deriving DecidableEq

abbrev Operation := VbmDocstore.Access.Operation

abbrev Resource := String × Target
/-- A trusted assignment to one procedure. The base grant is read-only,
only via resolution, never a second attached collection. -/
structure Skill where
  base : String
  path : String
  project : Nat
  role : Nat

/-- Explicit listener capabilities, not transferable document grants. -/
inductive OwnerOp where
  | retain | profile | accounting | indexStatus | withdrawHead | reviseCapture | captureMembers
  deriving DecidableEq

structure Binding where
  actor : Principal
  rules : Policy Resource Operation
  skill : Option Skill := none
  enabled : List OwnerOp := []

def Binding.ownerOp (b : Binding) (bank : String) (op : OwnerOp) : Bool :=
  b.skill.isNone && b.enabled.contains op && decide (b.rules.owner (bank, .collection) = some b.actor)

/-- docs/deployment.md, Binding a service credential: “Only an explicitly enabled
operation on the owner's own bank is available outside procedure mode.” This
characterizes the decoded check, not the authenticity of the deployment. -/
theorem ownerOp_iff (b : Binding) (bank : String) (op : OwnerOp) :
    b.ownerOp bank op = true ↔ (b.skill = none ∧ op ∈ b.enabled) ∧
      b.rules.owner (bank, .collection) = some b.actor := by
  simp [Binding.ownerOp]

def Binding.permits (b : Binding) (bank : String) (target : Target) (op : Operation) :=
  b.rules.allows b.actor (bank, target) op

def principal (j : Json) : Option Principal := do
  let .arr #[.str kind, id] := j | none
  let n ← id.getNat?.toOption
  match kind with
  | "agent" => some (.agent n)
  | "user" => some (.user n)
  | "plugin" => some (.plugin n)
  | _ => none

/-- An exact grant never names a collection. Only the bank owner can request
bulk reads. Tuple encoding rejects extra, duplicate and missing fields. -/
def permission (j : Json) : Option (Target × Operation) := do
  let .arr #[.str verb, address] := j | none
  if verb == "withdraw" then
    let .arr #[.str id] := address | none
    return (.withdrawal id, .write)
  let op ← match verb with
    | "read" => some VbmDocstore.Access.Operation.read
    | "write" => some VbmDocstore.Access.Operation.write
    | _ => none
  match address with
  | .arr #[.str source] => some (.document source, op)
  | .arr #[.str a, .str s, n] => return (.epoch a s (← n.getNat?.toOption), op)
  | _ => none

def decode (raw : String) : Option Binding := do
  let .arr fields ← (Json.parse raw).toOption | none
  let .str bank :: who :: holder :: .arr grants :: tail := fields.toList | none
  let skill ← match tail with
    | [] => some none
    | [.arr #[.str base, .str path, project, role]] => do
      guard (SourceContract.isValidBankId base && base != bank && !path.trimAscii.isEmpty && !path.contains '\x00')
      pure (some (Skill.mk base path (← project.getNat?.toOption) (← role.getNat?.toOption)))
    | _ => none
  guard (SourceContract.isValidBankId bank)
  let actor ← principal who
  let owner ← principal holder
  let mut rules : Policy Resource Operation := ⟨fun k => if k.1 == bank then some owner else none, []⟩
  let mut enabled := []
  for row in grants do
    match row with
    | .arr #[.str verb, .arr #[]] =>
      guard (actor == owner && skill.isNone)
      let op ← match verb with
        | "retain" => some OwnerOp.retain
        | "profile" => some OwnerOp.profile
        | "accounting" => some OwnerOp.accounting
        | "index_status" => some OwnerOp.indexStatus
        | "withdraw_head" => some OwnerOp.withdrawHead
        | "revise_capture" => some OwnerOp.reviseCapture
        | "capture_members" => some OwnerOp.captureMembers
        | _ => none
      enabled := op :: enabled
    | _ =>
      let (target, op) ← permission row
      rules ← rules.issue owner actor (bank, target) op
  return ⟨actor, rules, skill, enabled⟩

def policyName := "PROSPECTA_AUTHORITY"
def credentialName := "PROSPECTA_ACTOR_TOKEN"

/-- Missing half of a binding can never promote its credential to unrestricted
service access. The old service credential is not a second path into this listener. -/
def resolve (service token policy : Option String) : Except String (Option String × Option Binding) :=
  match service, token, policy with
  | _, none, none => .ok (service, none)
  | none, some t, some raw =>
    match decode raw with
    | some b => if !t.trimAscii.isEmpty then .ok (some t, some b) else .error "empty actor credential"
    | none => .error "invalid service authority"
  | _, _, _ => .error "expected exclusive actor credential and authority"

theorem missing_policy (s : Option String) (t : String) :
    (resolve s (some t) none).isOk = false := by cases s <;> rfl

example : (resolve none (some "fixture") none).isOk = false := rfl

end
end ProspectaSpec.Engine.Authority
