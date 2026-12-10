module

public import ProspectaSpec.Basic

@[expose] public section

namespace ProspectaSpec.Scorecut

/-- Sonnet context window in tokens (`prospecta/_scorecut.py:SONNET_CONTEXT_TOKENS`). -/
def sonnetContextTokens : Nat := 200000

/-- Reserved tokens for template, question, and answer (`prospecta/_scorecut.py:RESERVED_TOKENS`). -/
def reservedTokens : Nat := 4000

/-- Default batch token budget (`SONNET_CONTEXT_TOKENS - RESERVED_TOKENS`). -/
def defaultBatchBudget : Nat := sonnetContextTokens - reservedTokens

/-- Characters per estimated token (`prospecta/_scorecut.py:CHARS_PER_TOKEN`). -/
def charsPerToken : Nat := 4

/-- Cross-encoder batch token budget (`prospecta/stages.py:RERANK_BATCH_TOKENS`). -/
def rerankBatchTokens : Nat := 32000

/-- Standard rerank pool relative cut `0.15 = 15 / 100` (`prospecta/_scorecut.py:POOL_MIN_REL`). -/
def poolMinRelStandard : ExactRat :=
  { num := 15, den := 100, den_pos := by decide }

/-- Deep rerank pool relative cut `0.05 = 5 / 100` (`prospecta/_scorecut.py:DEPTHS["deep"]`). -/
def poolMinRelDeep : ExactRat :=
  { num := 5, den := 100, den_pos := by decide }

/-- Relative score cut associated with a `RecallDepth` (`prospecta/_scorecut.py:DEPTHS`). -/
def depthMinRel : RecallDepth → ExactRat
  | .standard => poolMinRelStandard
  | .deep => poolMinRelDeep

/-- Resolve recall depth: per-call depth, else bank config depth, else `standard`
    (`prospecta/_scorecut.py:resolve_depth`). -/
def resolveDepth (depth cfgDepth : Option RecallDepth) : RecallDepth :=
  match depth with
  | some d => d
  | none =>
    match cfgDepth with
    | some d => d
    | none => RecallDepth.default

/-- Effective rerank pool relative cut (`prospecta/_scorecut.py:pool_min_rel`). -/
def poolMinRel (depth : Option RecallDepth) (cfgExplicit : Option ExactRat)
    (cfgDepth : Option RecallDepth) : ExactRat :=
  match depth with
  | some d => depthMinRel d
  | none =>
    match cfgExplicit with
    | some r => r
    | none => depthMinRel (resolveDepth none cfgDepth)

/-- Maximum of two `ExactRat` values using exact cross-multiplication. -/
def maxRat (a b : ExactRat) : ExactRat :=
  if ExactRat.le a b then b else a

/-- Best score in a list of items, or `none` if the list is empty.

    incubating: candidate vbm-rank -/
def bestScore? {α : Type} (score : α → ExactRat) : List α → Option ExactRat
  | [] => none
  | x :: xs => some (xs.foldl (fun acc y => maxRat acc (score y)) (score x))

/-- Exact relative score cut (`prospecta/_scorecut.py:rel_cut`).
    Keeps items in input order whose score is at least `rel * best`.
    If `items` is empty, returns `[]`.
    If `best ≤ 0` or `rel ≤ 0`, there is no basis for a cut and all items are kept.

    incubating: candidate vbm-rank -/
def relCut {α : Type} (score : α → ExactRat) (rel : ExactRat) (items : List α) : List α :=
  match bestScore? score items with
  | none => []
  | some best =>
    if ExactRat.le best ExactRat.zero || ExactRat.le rel ExactRat.zero then
      items
    else
      let cut := ExactRat.mul rel best
      items.filter (fun x => ExactRat.le cut (score x))

/-- Conservative token estimate from character length (`prospecta/_scorecut.py:estimate_tokens`). -/
def estimateTokensFromLen (charLen : Nat) : Nat :=
  charLen / charsPerToken + 1

/-- Conservative token estimate from a `String` (`prospecta/_scorecut.py:estimate_tokens`). -/
def estimateTokens (text : String) : Nat :=
  estimateTokensFromLen text.length

/-- Total token cost of a batch. -/
def batchTokens {α : Type} (tokensOf : α → Nat) (batch : List α) : Nat :=
  batch.foldl (fun acc x => acc + tokensOf x) 0

/-- Tail-recursive helper for `splitBatches`, accumulating current batch in reverse
    and completed batches in reverse. -/
def splitBatchesAux {α : Type} (tokensOf : α → Nat) (budget : Nat)
    (curRev : List α) (used : Nat) (accRev : List (List α)) : List α → List (List α)
  | [] =>
    if curRev.isEmpty then accRev.reverse else (curRev.reverse :: accRev).reverse
  | it :: rest =>
    let n := tokensOf it
    if !curRev.isEmpty && used + n > budget then
      splitBatchesAux tokensOf budget [it] n (curRev.reverse :: accRev) rest
    else
      splitBatchesAux tokensOf budget (it :: curRev) (used + n) accRev rest

/-- Split `items` into consecutive batches each fitting `budget` tokens; a lone item
    exceeding `budget` gets a batch of its own and is never cut or dropped
    (`prospecta/_scorecut.py:split_batches`).

    incubating: candidate vbm-rank -/
def splitBatches {α : Type} (tokensOf : α → Nat) (budget : Nat) (items : List α) : List (List α) :=
  splitBatchesAux tokensOf budget [] 0 [] items

end ProspectaSpec.Scorecut

end
