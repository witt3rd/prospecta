module

public import ProspectaSpec.DreamCluster.Types
import ProspectaSpec.Dream.Proofs

namespace ProspectaSpec.Dream.Run
open ProspectaSpec.ProfilePolicy ProspectaSpec.DreamCluster
@[expose] public section

structure Request where
  bank : String
  profile : BankProfile
  stored : ProfileConfig
  target : Option String
  dry : Bool
  promoteMin : Nat
  asOf : Int
  superseded : Bool
  harmful : Bool
  cosine : ExactRat
  jaccard : ExactRat

/-- Keep the evidence attached through application; never zip a filtered list
    of decisions back onto the unfiltered input. -/
structure Item where
  decision : DreamProposal
  note : NoteView
  cluster : Option DreamClusterSpec := none

def Item.duplicates (i : Item) : List NoteView :=
  match i.cluster with
  | some c => c.duplicates.map (·.note)
  | none => []

def Item.sources (i : Item) := i.note :: i.duplicates

def authorize (r : Request) (i : Item) : Item :=
  { i with decision := applyProposal r.dry r.profile r.stored i.decision }

def eligible (r : Request) (notes : List ClusterNoteView) : List ClusterNoteView :=
  let window := effectiveWindow (effectiveProfileConfig r.profile r.stored)
  filterClusterNotes (notes.filter fun n => inTrailingWindow window r.asOf n.note)
    r.superseded r.harmful

def proposeEligible (r : Request) (active : List ClusterNoteView) : List Item :=
  let clusters := clusterNearDuplicates active r.cosine r.jaccard true true
  let duplicates := clusters.flatMap fun c => c.duplicates.map (·.documentId)
  let merges := clusters.map fun c =>
    Item.mk (mkMergeProposal r.bank r.dry) c.canonical.note (some c)
  let singles := (active.filter fun n => !duplicates.contains n.documentId).mergeSort fun a b =>
    if a.source == b.source then decide (a.documentId ≤ b.documentId) else decide (a.source ≤ b.source)
  let proposals := singles.flatMap fun n =>
    (planNoteProposals r.bank r.profile r.stored r.target r.dry r.promoteMin r.asOf [n.note]).map
      fun p => Item.mk p n.note none
  merges ++ proposals

def propose (r : Request) (notes : List ClusterNoteView) : List Item :=
  proposeEligible r (eligible r notes)

def prepare (r : Request) (notes : List ClusterNoteView) : Nat × List Item :=
  let active := eligible r notes
  (active.length, (proposeEligible r active).map (authorize r))

def plan (r : Request) (notes : List ClusterNoteView) : List Item := (prepare r notes).2

theorem prepare_preserves_plan (r : Request) (notes : List ClusterNoteView) :
    prepare r notes = ((eligible r notes).length, (propose r notes).map (authorize r)) := rfl

/-- Report only matching edges, using exactly the same vectors and predicates
    as clustering. Round half up to millionths, without a floating point cutoff.
    floor(2*x) is sufficient to decide which side of a half integer x lies on. -/
def edgeScores (cosineCut jaccardCut : ExactRat) (a b : ClusterNoteView) : Nat × Nat := Id.run do
  if !notesSimilar cosineCut jaccardCut a b then return (0, 0)
  let x := a.embedding?.getD []
  let y := b.embedding?.getD []
  let dot := (intDot x y).toNat
  let norm := (intNormSq x * intNormSq y).toNat
  let cosine := if x.length != y.length || norm == 0 then 0 else
    (Nat.sqrt ((2000000 * dot)^2 / norm) + 1) / 2
  let j := exactJaccard a.exactTokens b.exactTokens
  return (cosine, (2000000 * j.num.toNat / j.den + 1) / 2)

def peakScores (cosineCut jaccardCut : ExactRat) (ns : List ClusterNoteView) : Nat × Nat := Id.run do
  let mut best := (0, 0)
  let mut prior := []
  for n in ns do
    for m in prior do
      let (c, j) := edgeScores cosineCut jaccardCut n m
      best := (max best.1 c, max best.2 j)
    prior := n :: prior
  return best

inductive Effect where
  | annotate (canonical : NoteView) (duplicates : List NoteView)
  | promote (note : NoteView) (target : String)
  | supersede (note : NoteView)

def effects (dry : Bool) (i : Item) : List Effect :=
  if dry || !i.decision.applied || i.decision.blockedReason?.isSome then [] else
  match i.decision.kind with
  | .merge => .annotate i.note i.duplicates :: i.duplicates.map Effect.supersede
  | .retire => [.supersede i.note]
  | .promoteFromStaging => match i.decision.targetBankId? with
    | some target => [.promote i.note target, .supersede i.note]
    | none => []

theorem dry_no_effects (i : Item) : effects true i = [] := by simp [effects]

theorem blocked_no_effects (dry : Bool) (i : Item) (h : i.decision.blockedReason?.isSome = true) :
    effects dry i = [] := by simp [effects, h]

theorem lived_retire_no_effects (r : Request) (i : Item) (hp : r.profile = .livedExperience)
    (hk : i.decision.kind = .retire) (fresh : i.decision.applied = false) :
    effects r.dry (authorize r i) = [] := by
  have h := applyProposal_livedExperience_retire_never_applied r.dry r.stored i.decision hk fresh
  simp [authorize, effects, hp, h]

theorem merge_annotates_before_feedback (i : Item) (h : i.decision.kind = .merge)
    (runs : effects false i ≠ []) : effects false i =
      .annotate i.note i.duplicates :: i.duplicates.map Effect.supersede := by
  simp [effects, h] at runs ⊢
  simp_all

theorem promote_before_supersede (i : Item) (h : i.decision.kind = .promoteFromStaging)
    (runs : effects false i ≠ []) : ∃ target, effects false i = [.promote i.note target, .supersede i.note] := by
  cases ht : i.decision.targetBankId? <;> simp [effects, h, ht] at runs ⊢
  simp_all

end
end ProspectaSpec.Dream.Run
