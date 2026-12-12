module

public import ProspectaSpec.GraphView.Types
import ProspectaSpec.AclPolicy.Proofs
import ProspectaSpec.Provenance.Proofs

@[expose] public section

namespace ProspectaSpec.GraphView

open ProspectaSpec.AclPolicy
open ProspectaSpec.Provenance

theorem closedSubgraph_no_dangling_edges (f : AclFilter) (retracted : List String)
    (g : Graph) (e : GraphEdge)
    (he : e ∈ (closedSubgraph f retracted g).edges) :
    (∃ n ∈ (closedSubgraph f retracted g).nodes, n.id = e.srcId) ∧
    (∃ n ∈ (closedSubgraph f retracted g).nodes, n.id = e.dstId) := by
  simp only [closedSubgraph, List.mem_filter, Bool.and_eq_true, List.contains_eq_mem,
    decide_eq_true_eq, List.mem_map] at he
  rcases he with ⟨_, ⟨_, hsrc⟩, hdst⟩
  simpa [closedSubgraph, List.mem_filter] using And.intro hsrc hdst

theorem mergeNodes_no_escalation (f : AclFilter) (a b : GraphNode)
    (hShared : f.allowShared = true)
    (h : canRead f (mergeNodes a b).scope = true) :
    canRead f a.scope = true ∧ canRead f b.scope = true := by
  simp only [mergeNodes] at h
  exact ⟨strictScopeMeet_monotone_left f a.scope b.scope hShared h,
         strictScopeMeet_monotone_right f a.scope b.scope hShared h⟩

/-- Retracted standing is absorbing under `mergeNodes` (never upgraded to `.disputed` or `.active`). -/
theorem mergeNodes_retracted_sticky (a b : GraphNode)
    (h : a.standing = .retracted ∨ b.standing = .retracted) :
    (mergeNodes a b).standing = .retracted :=
  meetStanding_retracted_sticky a.standing b.standing h

theorem mergeNodes_preserves_provenance_left (a b : GraphNode) (r : ProvenanceRef)
    (h : r ∈ a.provenance) :
    r ∈ (mergeNodes a b).provenance := by
  simp [mergeNodes, h]

theorem mergeNodes_preserves_provenance_right (a b : GraphNode) (r : ProvenanceRef)
    (h : r ∈ b.provenance) :
    r ∈ (mergeNodes a b).provenance := by
  simp [mergeNodes, h]

/-- Non-vacuity witness: dangling edge to a hidden node is dropped from `closedSubgraph`. -/
example :
    let f : AclFilter := { principal := "alice", authorizedScopes := ["s1"], allowShared := true }
    let n1 : GraphNode := { id := "n1", entityType := "team", scope := .shared, standing := .active, provenance := [] }
    let n2 : GraphNode := { id := "n2", entityType := "person", scope := .confined ["bob"], standing := .active, provenance := [] }
    let e : GraphEdge := { id := "e1", srcId := "n1", dstId := "n2", relation := "owns", scope := .shared, standing := .active, provenance := [] }
    let sub := closedSubgraph f [] { nodes := [n1, n2], edges := [e] }
    sub.nodes.length = 1 ∧ sub.edges.length = 0 := by
  decide

/-- Non-vacuity witness: `mergeNodes` preserves `.retracted` standing and does not escalate scope. -/
example :
    let n1 : GraphNode := { id := "n1", entityType := "team", scope := .shared, standing := .active, provenance := [{ sourceKey := "s1", contentHash := "h1" }] }
    let n2 : GraphNode := { id := "n2", entityType := "team", scope := .confined ["alice"], standing := .retracted, provenance := [{ sourceKey := "s2", contentHash := "h2" }] }
    let m := mergeNodes n1 n2
    m.scope = .confined ["alice"] ∧ m.standing = .retracted ∧ m.provenance.length = 2 := by
  decide

end ProspectaSpec.GraphView

end
