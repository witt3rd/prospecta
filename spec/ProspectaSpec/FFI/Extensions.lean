module

public import LeanJson.Compat
public import ProspectaSpec.AclPolicy.Types
public import ProspectaSpec.Provenance.Types
public import ProspectaSpec.GraphView.Types
public import ProspectaSpec.OverlayDream.Types
public import ProspectaSpec.FFI.Codec

@[expose] public section

namespace ProspectaSpec.FFI.Extensions

open LeanJson.Compat (Json)
open ProspectaSpec.AclPolicy
open ProspectaSpec.Provenance
open ProspectaSpec.GraphView
open ProspectaSpec.OverlayDream
open ProspectaSpec.FFI.Codec

def errJson (e : String) : String :=
  (Json.mkObj [("status", Json.str "error"), ("error", Json.str e)]).compress

def decodeScope (j : Json) : Except String VisibilityScope := do
  let kind ← (← getRequiredField j "kind").getStr?
  match kind with
  | "confined" =>
    let ps ← match getOptField? j "principals" with
      | none => .ok []
      | some v => decodeStrList v
    .ok (.confined ps)
  | "scoped" =>
    let sid? ← decodeOptStr j "scope_id"
    match sid? with
    | some sid => .ok (.scoped sid)
    | none => .ok (.confined [])
  | "shared" => .ok .shared
  | other => .error s!"invalid visibility_scope kind: {other}"

def encodeScope : VisibilityScope → Json
  | .confined ps =>
    Json.mkObj [
      ("kind", Json.str "confined"),
      ("principals", Json.arr (ps.map Json.str).toArray),
      ("scope_id", Json.null)
    ]
  | .scoped sid =>
    Json.mkObj [
      ("kind", Json.str "scoped"),
      ("principals", Json.arr #[]),
      ("scope_id", Json.str sid)
    ]
  | .shared =>
    Json.mkObj [
      ("kind", Json.str "shared"),
      ("principals", Json.arr #[]),
      ("scope_id", Json.null)
    ]

def decodeAclFilter (j : Json) : Except String AclFilter := do
  let principal ← (← getRequiredField j "principal").getStr?
  let scopes ← match getOptField? j "authorized_scopes" with
    | none => .ok []
    | some v => decodeStrList v
  let allowShared := (← decodeOptBool j "allow_shared").getD true
  .ok { principal, authorizedScopes := scopes, allowShared }

def decodeStanding (s : String) : Except String Standing :=
  match Standing.ofString? s with
  | some st => .ok st
  | none => .error s!"invalid standing: {s}"

def decodeProvenanceRef (j : Json) : Except String ProvenanceRef := do
  let sk ← (← getRequiredField j "source_key").getStr?
  let ch := (← decodeOptStr j "content_hash").getD ""
  .ok { sourceKey := sk, contentHash := ch }

def decodeProvenanceList (j : Json) : Except String (List ProvenanceRef) := do
  let arr ← j.getArr?
  let mut out : List ProvenanceRef := []
  for elem in arr do
    out := out ++ [← decodeProvenanceRef elem]
  .ok out

def encodeProvenanceRef (r : ProvenanceRef) : Json :=
  Json.mkObj [
    ("source_key", Json.str r.sourceKey),
    ("content_hash", Json.str r.contentHash)
  ]

def decodeGraphNode (j : Json) : Except String GraphNode := do
  let id ← (← getRequiredField j "id").getStr?
  let etype := (← decodeOptStr j "entity_type").getD ""
  let scope ← decodeScope (← getRequiredField j "scope")
  let standing ← decodeStanding (← (← getRequiredField j "standing").getStr?)
  let prov ← match getOptField? j "provenance" with
    | none => .ok []
    | some v => decodeProvenanceList v
  .ok { id, entityType := etype, scope, standing, provenance := prov }

def decodeGraphEdge (j : Json) : Except String GraphEdge := do
  let id ← (← getRequiredField j "id").getStr?
  let srcId ← (← getRequiredField j "src_id").getStr?
  let dstId ← (← getRequiredField j "dst_id").getStr?
  let rel := (← decodeOptStr j "relation").getD ""
  let scope ← decodeScope (← getRequiredField j "scope")
  let standing ← decodeStanding (← (← getRequiredField j "standing").getStr?)
  let prov ← match getOptField? j "provenance" with
    | none => .ok []
    | some v => decodeProvenanceList v
  .ok { id, srcId, dstId, relation := rel, scope, standing, provenance := prov }

def decodeRollupItem (j : Json) : Except String RollupItem := do
  let id ← (← getRequiredField j "id").getStr?
  let seq ← (← getRequiredField j "seq").getNat?
  let scope ← decodeScope (← getRequiredField j "scope")
  let standing ← decodeStanding (← (← getRequiredField j "standing").getStr?)
  let prov ← match getOptField? j "provenance" with
    | none => .ok []
    | some v => decodeProvenanceList v
  .ok { id, seq, scope, standing, provenance := prov }

/-- JSON-in/JSON-out `AclPolicy.canRead`. -/
@[export prospecta_lean_ext_can_read_json]
def leanExtCanReadJson (reqStr : String) : String :=
  let res : Except String Json := do
    let req ← Json.parse reqStr
    let acl ← decodeAclFilter (← getRequiredField req "acl")
    let scope ← decodeScope (← getRequiredField req "scope")
    .ok (Json.mkObj [("status", Json.str "ok"), ("allowed", Json.bool (canRead acl scope))])
  match res with | .ok j => j.compress | .error e => errJson e

/-- JSON-in/JSON-out `AclPolicy.strictScopeMeet`. -/
@[export prospecta_lean_ext_strict_scope_meet_json]
def leanExtStrictScopeMeetJson (reqStr : String) : String :=
  let res : Except String Json := do
    let req ← Json.parse reqStr
    let s1 ← decodeScope (← getRequiredField req "s1")
    let s2 ← decodeScope (← getRequiredField req "s2")
    .ok (Json.mkObj [("status", Json.str "ok"), ("scope", encodeScope (strictScopeMeet s1 s2))])
  match res with | .ok j => j.compress | .error e => errJson e

/-- JSON-in/JSON-out `Provenance.isVisible`. -/
@[export prospecta_lean_ext_is_visible_json]
def leanExtIsVisibleJson (reqStr : String) : String :=
  let res : Except String Json := do
    let req ← Json.parse reqStr
    let standing ← decodeStanding (← (← getRequiredField req "standing").getStr?)
    let prov ← match getOptField? req "provenance" with
      | none => .ok []
      | some v => decodeProvenanceList v
    let retracted ← match getOptField? req "retracted" with
      | none => .ok []
      | some v => decodeStrList v
    let vis := isVisible retracted { id := "", standing, provenance := prov }
    .ok (Json.mkObj [("status", Json.str "ok"), ("visible", Json.bool vis)])
  match res with | .ok j => j.compress | .error e => errJson e

/-- JSON-in/JSON-out `GraphView.closedSubgraph`. -/
@[export prospecta_lean_ext_closed_subgraph_json]
def leanExtClosedSubgraphJson (reqStr : String) : String :=
  let res : Except String Json := do
    let req ← Json.parse reqStr
    let acl ← decodeAclFilter (← getRequiredField req "acl")
    let retracted ← match getOptField? req "retracted" with
      | none => .ok []
      | some v => decodeStrList v
    let nodeArr ← (← getRequiredField req "nodes").getArr?
    let mut nodes : List GraphNode := []
    for n in nodeArr do
      nodes := nodes ++ [← decodeGraphNode n]
    let edgeArr ← (← getRequiredField req "edges").getArr?
    let mut edges : List GraphEdge := []
    for e in edgeArr do
      edges := edges ++ [← decodeGraphEdge e]
    let sub := closedSubgraph acl retracted { nodes, edges }
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("node_ids", Json.arr (sub.nodes.map (fun n => Json.str n.id)).toArray),
      ("edge_ids", Json.arr (sub.edges.map (fun e => Json.str e.id)).toArray)
    ])
  match res with | .ok j => j.compress | .error e => errJson e

/-- JSON-in/JSON-out `GraphView.mergeNodes`. -/
@[export prospecta_lean_ext_merge_nodes_json]
def leanExtMergeNodesJson (reqStr : String) : String :=
  let res : Except String Json := do
    let req ← Json.parse reqStr
    let a ← decodeGraphNode (← getRequiredField req "target")
    let b ← decodeGraphNode (← getRequiredField req "source")
    let m := mergeNodes a b
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("id", Json.str m.id),
      ("entity_type", Json.str m.entityType),
      ("scope", encodeScope m.scope),
      ("standing", Json.str m.standing.toString),
      ("provenance", Json.arr (m.provenance.map encodeProvenanceRef).toArray)
    ])
  match res with | .ok j => j.compress | .error e => errJson e

/-- JSON-in/JSON-out `OverlayDream.canPromoteOverlay`. -/
@[export prospecta_lean_ext_can_promote_overlay_json]
def leanExtCanPromoteOverlayJson (reqStr : String) : String :=
  let res : Except String Json := do
    let req ← Json.parse reqStr
    let sanitized ← (← getRequiredField req "sanitized").getBool?
    let floorPreserved ← (← getRequiredField req "floor_preserved").getBool?
    let evalCertified ← (← getRequiredField req "eval_certified").getBool?
    let grantRecorded ← (← getRequiredField req "grant_recorded").getBool?
    let ok := canPromoteOverlay { sanitized, floorPreserved, evalCertified, grantRecorded }
    .ok (Json.mkObj [("status", Json.str "ok"), ("allowed", Json.bool ok)])
  match res with | .ok j => j.compress | .error e => errJson e

/-- JSON-in/JSON-out `OverlayDream` rollup decision (`eligibleRollupItems`, `foldScope`, `foldProvenance`, `nextWatermark`). -/
@[export prospecta_lean_ext_eligible_rollup_json]
def leanExtEligibleRollupJson (reqStr : String) : String :=
  let res : Except String Json := do
    let req ← Json.parse reqStr
    let acl ← decodeAclFilter (← getRequiredField req "acl")
    let retracted ← match getOptField? req "retracted" with
      | none => .ok []
      | some v => decodeStrList v
    let watermark ← (← getRequiredField req "watermark").getNat?
    let itemArr ← (← getRequiredField req "items").getArr?
    let mut items : List RollupItem := []
    for it in itemArr do
      items := items ++ [← decodeRollupItem it]
    let elig := eligibleRollupItems acl retracted watermark items
    let foldedScope := foldScope elig
    let foldedProv := foldProvenance elig
    let nextWm := nextWatermark watermark elig
    .ok (Json.mkObj [
      ("status", Json.str "ok"),
      ("eligible_ids", Json.arr (elig.map (fun x => Json.str x.id)).toArray),
      ("scope", encodeScope foldedScope),
      ("provenance", Json.arr (foldedProv.map encodeProvenanceRef).toArray),
      ("next_watermark", Json.num nextWm)
    ])
  match res with | .ok j => j.compress | .error e => errJson e

end ProspectaSpec.FFI.Extensions

end
