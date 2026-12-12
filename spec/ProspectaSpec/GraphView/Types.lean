module

public import ProspectaSpec.AclPolicy.Types
public import ProspectaSpec.Provenance.Types

@[expose] public section

namespace ProspectaSpec.GraphView

open ProspectaSpec.AclPolicy
open ProspectaSpec.Provenance

/-- A typed entity node in the knowledge graph. -/
structure GraphNode where
  id : String
  entityType : String
  scope : VisibilityScope
  standing : Standing
  provenance : List ProvenanceRef
  deriving DecidableEq, Repr, Inhabited

/-- A directed typed relationship edge between two entity nodes. -/
structure GraphEdge where
  id : String
  srcId : String
  dstId : String
  relation : String
  scope : VisibilityScope
  standing : Standing
  provenance : List ProvenanceRef
  deriving DecidableEq, Repr, Inhabited

/-- Knowledge graph container. -/
structure Graph where
  nodes : List GraphNode
  edges : List GraphEdge
  deriving DecidableEq, Repr, Inhabited

def nodeVisible (f : AclFilter) (retracted : List String) (n : GraphNode) : Bool :=
  canRead f n.scope &&
  isVisible retracted { id := n.id, standing := n.standing, provenance := n.provenance }

def edgeVisible (f : AclFilter) (retracted : List String) (e : GraphEdge) : Bool :=
  canRead f e.scope &&
  isVisible retracted { id := e.id, standing := e.standing, provenance := e.provenance }

/-- ACL- and provenance-filtered closed subgraph view.
Returns only visible nodes and only visible edges whose endpoints are both in
the visible node set (no dangling edges). -/
def closedSubgraph (f : AclFilter) (retracted : List String) (g : Graph) : Graph :=
  let visNodes := g.nodes.filter (nodeVisible f retracted)
  let visIds := visNodes.map (·.id)
  let visEdges := g.edges.filter fun e =>
    edgeVisible f retracted e && visIds.contains e.srcId && visIds.contains e.dstId
  { nodes := visNodes, edges := visEdges }

/-- Merge two entity nodes: takes `strictScopeMeet` (never escalating visibility),
monotone `meetStanding` (`.retracted` is absorbing, never downgraded to `.disputed`),
and unions provenance chains. -/
def mergeNodes (a b : GraphNode) : GraphNode :=
  { id := a.id
    entityType := a.entityType
    scope := strictScopeMeet a.scope b.scope
    standing := meetStanding a.standing b.standing
    provenance := a.provenance ++ b.provenance }

end ProspectaSpec.GraphView

end
