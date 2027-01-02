module

public import LeanJson.Parse
public import LeanJson.PrintBytes

/-! Compatibility view for the native endpoints. The parser and printer are VBM's.
    Arrays keep indexed access constant time. The C boundary borrows fields for the
    lifetime of the root and never mutates the tree. -/
namespace ProspectaSpec.FFI.NativeJson
open LeanJson
@[expose] public section

inductive View where
  | node (raw : Value) (text : String) (children : Array (String × View))

def View.value : View → Value
  | .node v _ _ => v

/-- Retain the existing endpoint limit on nested containers. -/
def project : Nat → Value → Option View
  | 0, _ => none
  | n + 1, v => do
    match v with
    | .arr xs =>
      guard (n > 0)
      let cs ← xs.toArray.mapM fun x => do pure ("", ← project n x)
      return .node v "" cs
    | .obj xs =>
      guard (n > 0)
      let cs ← xs.toArray.mapM fun (k, x) => do pure (k, ← project n x)
      return .node v "" cs
    | .str s => return .node v s #[]
    | .num num => return .node v (String.fromUTF8! (pushNumber ByteArray.empty num)) #[]
    | _ => return .node v "" #[]

@[export prospecta_lean_json_parse]
def parseView (bytes : ByteArray) : Option View :=
  (parseFast bytes).toOption.bind (project 129)

@[export prospecta_lean_json_kind]
def kind (view : View) : UInt8 :=
  match view.value with
  | .null => 0
  | .bool false => 1
  | .bool true => 2
  | .num _ => 3
  | .str _ => 4
  | .arr _ => 5
  | .obj _ => 6

@[export prospecta_lean_json_print]
def render (view : View) : ByteArray := printBytes view.value

/-- Return a one-based slot (zero for missing); later bindings shadow earlier ones. -/
@[export prospecta_lean_json_slot]
def slot (view : View) (key : String) : USize := Id.run do
  let .node _ _ entries := view
  for h : i in [0:entries.size] do
    let k := entries.size - i
    have hi : i < entries.size := h.upper
    if (entries[k - 1]'(by omega)).1 == key then return k.toUSize
  return 0

/-- No value substitution at the native boundary, including duplicate keys and number lexemes. -/
theorem project_preserves (fuel : Nat) (v : Value) (w : View) (h : project fuel v = some w) :
    w.value = v := by
  cases fuel with
  | zero => simp [project] at h
  | succ n =>
    cases v <;> simp [project, guard, bind, Option.bind] at h <;>
      repeat' split at h <;> simp at h
    all_goals subst w; rfl

theorem parseView_sound (b : ByteArray) (w : View) (h : parseView b = some w) :
    parseFast b = .ok w.value := by
  unfold parseView at h
  cases hp : parseFast b with
  | error e => simp [hp, Except.toOption] at h
  | ok v =>
    rw [hp] at h
    rw [project_preserves 129 v w h]

example : project 129 .null = some (.node .null "" #[]) := rfl
end
end ProspectaSpec.FFI.NativeJson
