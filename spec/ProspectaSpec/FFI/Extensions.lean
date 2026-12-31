module

public import LeanJson.Compat
public import ProspectaSpec.AclPolicy.Types
public import ProspectaSpec.Provenance.Types
public import ProspectaSpec.FFI.Codec

@[expose] public section

namespace ProspectaSpec.FFI.Extensions

open LeanJson.Compat (Json)
open ProspectaSpec.AclPolicy
open ProspectaSpec.Provenance
open ProspectaSpec.FFI.Codec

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

end ProspectaSpec.FFI.Extensions

end
