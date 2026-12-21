module
public import ProspectaSpec.Retain.Types
public import ProspectaSpec.Retain.Frontmatter
import ProspectaSpec.FiltersIgnore.Proofs

namespace ProspectaSpec.Retain
public section

/-- USER_STORIES.md 1A: “correct date, source and offsets”. Given a nonblank
    parsed suffix, even an identical earlier occurrence cannot move its start. -/
theorem body_at_suffix (text body : String) (pre : List Char)
    (nonblank : (FiltersIgnore.stripWS body).isEmpty = false)
    (suffix : Expand.stripTrailingWS text.toList = pre ++ body.toList) :
    Frontmatter.bodyProjection text body = (body, pre.length) := by
  simp [Frontmatter.bodyProjection, nonblank, suffix, String.length_toList]

example : (FiltersIgnore.stripWS "é").isEmpty = false ∧
    Expand.stripTrailingWS "éé ".toList = ['é'] ++ "é".toList ∧
    Frontmatter.bodyProjection "éé " "é" = ("é", 1) := by decide

theorem same_digest_other_source_refused (row : Existing) (s : String) (h : row.source ≠ s) :
    decideRetain s row.digest (some row) = .conflict row.source := by
  simp [decideRetain, h]

theorem unchanged_iff (row : Existing) (s d : String) :
    decideRetain s d (some row) = .unchanged row.id ↔
      row.digest = d ∧ row.source = s ∧ row.tagsMatch ∧ row.metadataMatch := by
  simp only [decideRetain]
  split <;> simp_all
  split <;> simp_all

theorem writes_embed_once (d : Decision) :
    d.effects.count .embed = if d.status == "created" || d.status == "replaced" then 1 else 0 := by
  cases d <;> simp [Decision.effects, Decision.status] <;> decide

-- Both the ordinary locked miss and a promotion's vacant target use this
-- plan. Creation has no authority to prune other rows under that source.
theorem creation_does_not_prune : Effect.pruneSource ∉ Decision.create.effects := by decide

theorem no_effects_on_replay_or_conflict (id : String) :
    (Decision.unchanged id).effects = [] ∧ (Decision.conflict id).effects = [] := ⟨rfl, rfl⟩

example : decideRetain "a" "d" (some ⟨"i", "a", "d", true, true⟩) = .unchanged "i" := rfl
example : decideRetain "b" "d" (some ⟨"i", "a", "d", false, false⟩) = .conflict "a" := by decide
example : decideRetain "a" "d" (some ⟨"i", "a", "d", true, false⟩) = .refresh "i" := rfl

open FiltersIgnore

theorem projection_caller_wins (content : String) (caller : FilterSource) (key : String) (v : FilterValue)
    (h : lookupKey caller key = some v) :
    lookupKey (Frontmatter.project content caller).metadata key = some v := by
  simp only [Frontmatter.project]
  exact docMetadata_caller_wins h

example : lookupKey [("kind", .scalar (.str "record"))] "kind" = some (.scalar (.str "record")) := rfl

end
end ProspectaSpec.Retain
