module

public import Lean.Data.Json
public import ProspectaSpec.Cited.Types

@[expose] public section

namespace ProspectaSpec.FFI.Cited

open Lean (Json)
open ProspectaSpec.Cited

/-! ## JSON helpers -/

def getRequiredField (j : Json) (k : String) : Except String Json :=
  j.getObjVal? k

def getOptField? (j : Json) (k : String) : Option Json :=
  match j.getObjVal? k with
  | .ok v => if v.isNull then none else some v
  | .error _ => none

def decodeOptStr (j : Json) (k : String) : Except String (Option String) :=
  match getOptField? j k with
  | none => .ok none
  | some v => v.getStr?.map some

def optStrJson : Option String → Json
  | none => Json.null
  | some s => Json.str s

def errJson (msg : String) : String :=
  (Json.mkObj [("ok", Json.bool false), ("error", Json.str msg)]).compress

/-! ## Codecs for `RecalledItem` and `Citation` -/

def decodeRecalledItem (j : Json) : Except String RecalledItem := do
  let source ← (← getRequiredField j "source").getStr?
  let createdOn ← decodeOptStr j "created_on"
  let originalChunk ← (← getRequiredField j "original_chunk").getStr?
  let exactSnippet ← decodeOptStr j "exact_snippet"
  .ok {
    source := source
    createdOn := createdOn
    originalChunk := originalChunk
    exactSnippet := exactSnippet
  }

def decodeRecalledItems (j : Json) : Except String (List RecalledItem) := do
  let arr ← j.getArr?
  let mut out : List RecalledItem := []
  for itJ in arr do
    out := out ++ [← decodeRecalledItem itJ]
  .ok out

def citationJson (c : Citation) : Json :=
  if c.known then
    Json.mkObj [
      ("n", Json.num ⟨Int.ofNat c.n, 0⟩),
      ("known", Json.bool true),
      ("source", optStrJson c.source),
      ("created_on", optStrJson c.createdOn),
      ("snippet", optStrJson c.snippet),
      ("exact_snippet", optStrJson c.exactSnippet)
    ]
  else
    Json.mkObj [
      ("n", Json.num ⟨Int.ofNat c.n, 0⟩),
      ("known", Json.bool false)
    ]

def decodeCitation (j : Json) : Except String Citation := do
  let n ← (← getRequiredField j "n").getNat?
  let known ← (← getRequiredField j "known").getBool?
  let source ← decodeOptStr j "source"
  let createdOn ← decodeOptStr j "created_on"
  let snippet ← decodeOptStr j "snippet"
  let exactSnippet ← decodeOptStr j "exact_snippet"
  .ok {
    n := n
    known := known
    source := source
    createdOn := createdOn
    snippet := snippet
    exactSnippet := exactSnippet
  }

def decodeCitations (j : Json) : Except String (List Citation) := do
  let arr ← j.getArr?
  let mut out : List Citation := []
  for cj in arr do
    out := out ++ [← decodeCitation cj]
  .ok out

/-! ## Pure JSON entry points & C23 ABI exports -/

/-- Pure `matchKind` over booleans (`exact`, `lexical`, `semantic`, `date`).
    Returns JSON `{"match_kind": "exact+semantic"|"exact"|"lexical"|"semantic"|"date"|null}`. -/
def matchKindJson (exact lexical semantic date : Bool) : String :=
  let mk := (matchKind exact lexical semantic date).map MatchKind.toString
  (Json.mkObj [("match_kind", optStrJson mk)]).compress

@[export prospecta_lean_cited_match_kind]
def leanCitedMatchKind (exact lexical semantic date : UInt8) : String :=
  matchKindJson (exact != 0) (lexical != 0) (semantic != 0) (date != 0)

/-- Pure `supportingSnippet` over `(chunk, claim)`.
    Returns JSON `{"snippet": "..."}`. -/
def supportingSnippetJson (chunk claim : String) : String :=
  (Json.mkObj [("snippet", Json.str (supportingSnippet chunk claim))]).compress

@[export prospecta_lean_cited_supporting_snippet]
def leanCitedSupportingSnippet (chunk claim : String) : String :=
  supportingSnippetJson chunk claim

/-- Pure `buildCitations` over JSON `{"answer": str, "items": [RecalledItem, ...]}`.
    Returns `{"ok": true, "citations": [...]}` or `{"ok": false, "error": "..."}`. -/
def buildCitationsJson (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let answer ← (← getRequiredField req "answer").getStr?
      let items ← decodeRecalledItems (← getRequiredField req "items")
      let cits := buildCitations answer items
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("citations", Json.arr (cits.map citationJson).toArray)
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

@[export prospecta_lean_cited_build_citations]
def leanCitedBuildCitations (reqJson : String) : String :=
  buildCitationsJson reqJson

/-- Pure `renderAnswer` over JSON `{"answer": str, "citations": [Citation, ...]}`.
    Returns `{"ok": true, "rendered": "..."}` or `{"ok": false, "error": "..."}`. -/
def renderAnswerJson (reqJson : String) : String :=
  match Json.parse reqJson with
  | .error err => errJson s!"json parse error: {err}"
  | .ok req =>
    let res : Except String Json := do
      let answer ← (← getRequiredField req "answer").getStr?
      let cits ← decodeCitations (← getRequiredField req "citations")
      .ok (Json.mkObj [
        ("ok", Json.bool true),
        ("rendered", Json.str (renderAnswer answer cits))
      ])
    match res with
    | .ok j => j.compress
    | .error err => errJson err

@[export prospecta_lean_cited_render_answer]
def leanCitedRenderAnswer (reqJson : String) : String :=
  renderAnswerJson reqJson

end ProspectaSpec.FFI.Cited
