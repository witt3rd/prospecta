module

public import ProspectaSpec.ExactRat
public import VbmRank.Batch
public import VbmRank.Relative

@[expose] public section

namespace ProspectaSpec.Scorecut

-- Keep the historical compatibility defaults separate from the live reranker.
def sonnetContextTokens : Nat := 200000
def reservedTokens : Nat := 4000
def defaultBatchBudget : Nat := sonnetContextTokens - reservedTokens

def charsPerToken : Nat := 4
def rerankBatchTokens : Nat := 32000

def poolMinRelStandard : ExactRat :=
  { num := 15, den := 100, den_pos := by decide }

def poolMinRelDeep : ExactRat :=
  { num := 5, den := 100, den_pos := by decide }

def depthMinRel : RecallDepth → ExactRat
  | .standard => poolMinRelStandard
  | .deep => poolMinRelDeep

/-- Per-call depth, else bank depth, else standard. -/
def resolveDepth (depth cfgDepth : Option RecallDepth) : RecallDepth :=
  match depth with
  | some d => d
  | none =>
    match cfgDepth with
    | some d => d
    | none => RecallDepth.default

/-- Per-call depth overrides even a bank's explicit relative cutoff. -/
def poolMinRel (depth : Option RecallDepth) (cfgExplicit : Option ExactRat)
    (cfgDepth : Option RecallDepth) : ExactRat :=
  match depth with
  | some d => depthMinRel d
  | none =>
    match cfgExplicit with
    | some r => r
    | none => depthMinRel (resolveDepth none cfgDepth)

/-- Keep exact cross-products, including ties between unreduced fractions. -/
def relative : VbmRank.Relative ExactRat :=
  ⟨ExactRat.zero, ExactRat.le, ExactRat.mul, ExactRat.le_total, ExactRat.le_trans⟩

abbrev bestScore? {α : Type} (score : α → ExactRat) := relative.best? score
abbrev relCut {α : Type} (score : α → ExactRat) := relative.cut score

def estimateTokensFromLen (charLen : Nat) : Nat :=
  charLen / charsPerToken + 1

def estimateTokens (text : String) : Nat :=
  estimateTokensFromLen text.length

export VbmRank (splitBatches)

end ProspectaSpec.Scorecut

end
