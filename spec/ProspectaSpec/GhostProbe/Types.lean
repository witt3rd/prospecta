module

public import ProspectaSpec.ExactRat
public import ProspectaSpec.AclPolicy.Types
public import ProspectaSpec.Provenance.Types

@[expose] public section

namespace ProspectaSpec.GhostProbe

open ProspectaSpec (ExactRat)
open ProspectaSpec.AclPolicy
open ProspectaSpec.Provenance

/-- Sentinel option identifiers injected into every compiled MCQ question. -/
def sentinelUnmentioned : String := "UNMENTIONED"
def sentinelNeedsAnalysis : String := "NEEDS_ANALYSIS"

/-- Construct an exact rational `n / d` (clamping `d = 0` to `1`). -/
def mkRat (n : Int) (d : Nat) : ExactRat :=
  if h : d > 0 then { num := n, den := d, den_pos := h }
  else { num := n, den := 1, den_pos := by decide }

/-- Exact rational comparison `a ≤ b`. -/
def ratLe (a b : ExactRat) : Bool :=
  decide (a.num * Int.ofNat b.den ≤ b.num * Int.ofNat a.den)

/-- Default needs-analysis probability threshold (0.20 = 20/100). -/
def defaultNeedsAnalysisThreshold : ExactRat := mkRat 20 100

/-- Default split-entropy escalation threshold (0.50 = 50/100). -/
def defaultEntropyThreshold : ExactRat := mkRat 50 100

/-- One caller-supplied multiple-choice question for a Ghost probe. -/
structure McqQuestion where
  id : String
  prompt : String
  options : List String
  deriving DecidableEq, Repr, Inhabited

/-- A compiled MCQ question guaranteed to carry both sentinel options. -/
structure CompiledQuestion where
  id : String
  prompt : String
  options : List String
  hasUnmentioned : Bool
  hasNeedsAnalysis : Bool
  deriving DecidableEq, Repr, Inhabited

/-- Caller probe specification (0–4 MCQs; 0 triggers Approach A fallback). -/
structure ProbeSpec where
  questions : List McqQuestion
  deriving DecidableEq, Repr, Inhabited

/-- Compiled probe carrying sentinel-augmented MCQs and orthogonal `unlisted_clue`. -/
structure CompiledProbe where
  questions : List CompiledQuestion
  hasUnlistedClue : Bool
  deriving DecidableEq, Repr, Inhabited

/-- Orthogonal session-level escape hatch for clues outside the MCQ framing. -/
inductive UnlistedClueFlag where
  | none
  | escalate
  deriving DecidableEq, Repr, Inhabited

namespace UnlistedClueFlag

def toString : UnlistedClueFlag → String
  | .none => "NONE"
  | .escalate => "ESCALATE"

def ofString? : String → Option UnlistedClueFlag
  | "NONE" => some .none
  | "none" => some .none
  | "ESCALATE" => some .escalate
  | "escalate" => some .escalate
  | _ => none

end UnlistedClueFlag

/-- Per-question answer emitted by Pass 1 (Decision Model or Grammar-Gated Hybrid). -/
structure QuestionAnswer where
  questionId : String
  chosenOption : String
  confidence : ExactRat
  needsAnalysisProb : ExactRat
  entropy : ExactRat
  deriving DecidableEq, Repr, Inhabited

/-- Per-epoch Pass 1 response. -/
structure EpochAnswer where
  epochKey : String
  answers : List QuestionAnswer
  unlistedClue : UnlistedClueFlag
  deriving DecidableEq, Repr, Inhabited

/-- Machine-checked escalation reasons triggering Pass 2 literal Witness. -/
inductive EscalationReason where
  | needsAnalysis
  | unlistedClue
  | splitEntropy
  | contradiction
  deriving DecidableEq, Repr, Inhabited

namespace EscalationReason

def toString : EscalationReason → String
  | .needsAnalysis => "needs_analysis"
  | .unlistedClue => "unlisted_clue"
  | .splitEntropy => "split_entropy"
  | .contradiction => "contradiction"

end EscalationReason

/-- Access metadata for an epoch before any model sees its text. -/
structure EpochAccessRecord where
  epochKey : String
  scope : VisibilityScope
  item : DerivedItem
  deriving DecidableEq, Repr, Inhabited

/-- Hard pre-model visibility gate: requires BOTH unified ACL `.ghostProbe` AND active non-retracted provenance. -/
def canGhostSeeEpoch (f : AclFilter) (retracted : List String) (rec : EpochAccessRecord) : Bool :=
  canReadOn .ghostProbe f rec.scope && isVisible retracted rec.item

/-- Compile a single MCQ question by injecting `UNMENTIONED` and `NEEDS_ANALYSIS`. -/
def compileQuestion (q : McqQuestion) : CompiledQuestion :=
  let withUnm := if q.options.contains sentinelUnmentioned then q.options else q.options ++ [sentinelUnmentioned]
  let withBoth := if withUnm.contains sentinelNeedsAnalysis then withUnm else withUnm ++ [sentinelNeedsAnalysis]
  { id := q.id
    prompt := q.prompt
    options := withBoth
    hasUnmentioned := true
    hasNeedsAnalysis := true }

/-- Compile a `ProbeSpec` into a `CompiledProbe` with orthogonal `unlisted_clue`. -/
def compileProbe (spec : ProbeSpec) : CompiledProbe :=
  { questions := spec.questions.map compileQuestion
    hasUnlistedClue := true }

/-- Whether a chosen option is a crisp non-sentinel answer. -/
def isCrispAnswer (opt : String) : Bool :=
  opt != sentinelUnmentioned && opt != sentinelNeedsAnalysis

/-- Whether two epochs return distinct crisp options for the same question ID. -/
def hasContradictionFor (allAnswers : List EpochAnswer) (ep : EpochAnswer) : Bool :=
  ep.answers.any fun a =>
    isCrispAnswer a.chosenOption &&
    allAnswers.any fun other =>
      other.epochKey != ep.epochKey &&
      other.answers.any fun b =>
        b.questionId == a.questionId &&
        isCrispAnswer b.chosenOption &&
        b.chosenOption != a.chosenOption

/-- Compute escalation reasons for one epoch given the full batch of Pass 1 answers. -/
def reasonsForEpoch (needsThresh entropyThresh : ExactRat) (allAnswers : List EpochAnswer)
    (ep : EpochAnswer) : List EscalationReason :=
  let rNeeds :=
    if ep.answers.any (fun a => a.chosenOption == sentinelNeedsAnalysis || ratLe needsThresh a.needsAnalysisProb)
    then [EscalationReason.needsAnalysis] else []
  let rClue :=
    if ep.unlistedClue == .escalate then [EscalationReason.unlistedClue] else []
  let rEnt :=
    if ep.answers.any (fun a => ratLe entropyThresh a.entropy)
    then [EscalationReason.splitEntropy] else []
  let rContra :=
    if hasContradictionFor allAnswers ep then [EscalationReason.contradiction] else []
  rNeeds ++ rClue ++ rEnt ++ rContra

/-- Evaluate escalation across all epochs; returns `(epochKey, reasons)` for every escalated epoch. -/
def evaluateEscalation (needsThresh entropyThresh : ExactRat) (answers : List EpochAnswer) :
    List (String × List EscalationReason) :=
  answers.filterMap fun ep =>
    let rs := reasonsForEpoch needsThresh entropyThresh answers ep
    if rs.isEmpty then none else some (ep.epochKey, rs)

end ProspectaSpec.GhostProbe

end
