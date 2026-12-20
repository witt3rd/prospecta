module
public import ProspectaSpec.Dream.Types

namespace ProspectaSpec.Dream.Feedback
@[expose] public section

inductive Signal where
  | considered | recalled | used | harmful | verified | unverified | superseded
  deriving DecidableEq, Repr

def Signal.parse : String → Option Signal
  | "considered" => some .considered
  | "recalled" => some .recalled
  | "used" => some .used
  | "harmful" => some .harmful
  | "verified" => some .verified
  | "unverified" => some .unverified
  | "superseded" => some .superseded
  | _ => none

def Signal.code : Signal → String
  | .considered => "considered"
  | .recalled => "recalled"
  | .used => "used"
  | .harmful => "harmful"
  | .verified => "verified"
  | .unverified => "unverified"
  | .superseded => "superseded"

theorem signal_round_trip (s : Signal) : Signal.parse s.code = some s := by cases s <;> rfl

structure Delta where
  considered : Nat := 0
  recalled : Nat := 0
  used : Nat := 0
  harmful : Nat := 0
  status : Option String := none
  deriving DecidableEq, Repr

def effect : Signal → Delta
  | .considered => { considered := 1 }
  | .recalled => { recalled := 1 }
  | .used => { used := 1 }
  | .harmful => { harmful := 1, status := some "harmful" }
  | .verified => { status := some "verified" }
  | .unverified => { status := some "unverified" }
  | .superseded => { status := some "superseded" }

def reasons (recalled used harmful : Nat) (status : String) : List String :=
  (if harmful ≥ reviewHarmfulMin || status == "harmful" then ["harmful_feedback"] else []) ++
  (if recalled ≥ reviewRecalledWithoutUseMin && used == 0 && status == "unverified"
   then ["recalled_without_use"] else [])

theorem at_most_one_increment (s : Signal) :
    let d := effect s
    d.considered + d.recalled + d.used + d.harmful ≤ 1 := by cases s <;> decide

theorem one_harmful_iff (s : Signal) : (effect s).harmful = 1 ↔ s = .harmful := by
  cases s <;> decide

theorem status_preserved_iff (s : Signal) :
    (effect s).status = none ↔ s = .considered ∨ s = .recalled ∨ s = .used := by
  cases s <;> decide

theorem harmful_iff (r u h : Nat) (s : String) :
    "harmful_feedback" ∈ reasons r u h s ↔ h ≥ reviewHarmfulMin ∨ s = "harmful" := by
  unfold reasons
  split <;> split <;> simp_all

theorem without_use_iff (r u h : Nat) (s : String) :
    "recalled_without_use" ∈ reasons r u h s ↔
      r ≥ reviewRecalledWithoutUseMin ∧ u = 0 ∧ s = "unverified" := by
  unfold reasons
  split <;> split <;> simp_all

example : reasons 3 0 1 "unverified" = ["harmful_feedback", "recalled_without_use"] := by decide
end
end ProspectaSpec.Dream.Feedback
