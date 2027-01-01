module

public import ProspectaSpec.Basic
public import VbmRank.Batch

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

def maxRat (a b : ExactRat) : ExactRat :=
  if ExactRat.le a b then b else a

/-- Best score, or none for an empty list. incubating: candidate vbm-rank -/
def bestScore? {α : Type} (score : α → ExactRat) : List α → Option ExactRat
  | [] => none
  | x :: xs => some (xs.foldl (fun acc y => maxRat acc (score y)) (score x))

/-- Keep scores at or above `rel * best` in input order. If either factor is
    nonpositive, retain the whole list. incubating: candidate vbm-rank -/
def relCut {α : Type} (score : α → ExactRat) (rel : ExactRat) (items : List α) : List α :=
  match bestScore? score items with
  | none => []
  | some best =>
    if ExactRat.le best ExactRat.zero || ExactRat.le rel ExactRat.zero then
      items
    else
      let cut := ExactRat.mul rel best
      items.filter (fun x => ExactRat.le cut (score x))

def estimateTokensFromLen (charLen : Nat) : Nat :=
  charLen / charsPerToken + 1

def estimateTokens (text : String) : Nat :=
  estimateTokensFromLen text.length

export VbmRank (splitBatches)

end ProspectaSpec.Scorecut

end
