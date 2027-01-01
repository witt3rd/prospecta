module

public import ProspectaSpec.AclPolicy.Types

@[expose] public section

namespace ProspectaSpec.Provenance

/-- Standing of a derived memory item in read views. -/
inductive Standing where
  | active
  | disputed
  | retracted
  deriving DecidableEq, Repr, Inhabited

namespace Standing

def toString : Standing → String
  | .active => "active"
  | .disputed => "disputed"
  | .retracted => "retracted"

def ofString? : String → Option Standing
  | "active" => some .active
  | "disputed" => some .disputed
  | "retracted" => some .retracted
  | _ => none

end Standing

/-- Monotone standing meet: `.retracted` is absorbing (never upgraded to `.disputed` or `.active`),
    `.active` requires both operands `.active`, otherwise `.disputed`. -/
def meetStanding (a b : Standing) : Standing :=
  match a, b with
  | .retracted, _ => .retracted
  | _, .retracted => .retracted
  | .active, .active => .active
  | _, _ => .disputed

/-- One provenance link pointing to an immutable source record. -/
structure ProvenanceRef where
  sourceKey : String
  contentHash : String
  deriving DecidableEq, Repr, Inhabited

/-- A derived memory item carrying its standing and provenance chain. -/
structure DerivedItem where
  id : String
  standing : Standing
  provenance : List ProvenanceRef
  deriving DecidableEq, Repr, Inhabited

/-- Whether any source referenced by `item` is in `retracted`. -/
def isSourceRetracted (retracted : List String) (item : DerivedItem) : Bool :=
  item.provenance.any fun r => retracted.contains r.sourceKey

/-- Whether `item` is visible in active read views. -/
def isVisible (retracted : List String) (item : DerivedItem) : Bool :=
  (item.standing == .active) && !isSourceRetracted retracted item

/-- USER_STORIES.md, KR 4A `withhold-unentitled-evidence`: “A restricted
observation must not become available simply because its standing is active.”
Migration 0024 stores these non-null tags independently on parent and chunk.
No resolved principal or scopes on this path: only the shared tag is eligible.
An absent identity is not an empty-string principal. -/
def scopeTag : AclPolicy.VisibilityScope → String
  | .shared => "shared"
  | .confined _ => "confined"
  | .scoped _ => "scoped"

def ordinaryTag := scopeTag .shared

/-- The two tag equalities emitted by `activeSql`, assuming 0024 encoding
and SQL text equality. Standing and provenance can still deny both shared.
SQL placement and provider effects are checked by the compiled fixture. -/
theorem ordinary_pair (parent chunk : AclPolicy.VisibilityScope) :
    (scopeTag parent = ordinaryTag ∧ scopeTag chunk = ordinaryTag) ↔
      parent = .shared ∧ chunk = .shared := by
  cases parent <;> cases chunk <;> simp [ordinaryTag, scopeTag]

example : scopeTag .shared = ordinaryTag := rfl
example : scopeTag (.confined [""]) ≠ ordinaryTag := by decide
example : scopeTag (.scoped "team") ≠ ordinaryTag := by decide

/-- Ordinary read projection: scope AND `isVisible`. The database owns
    bank-local string keys. Malformed links cannot establish active standing.
    Only internal table aliases are supplied here. -/
def activeSql (document : Bool) : String :=
  let row := if document then "d" else "m"
  let refs := row ++ ".provenance_refs"
  "(" ++ row ++ ".visibility_scope='" ++ ordinaryTag ++ "' AND " ++
    row ++ ".standing='" ++ Standing.active.toString ++ "' AND CASE
    WHEN " ++ refs ++ "='[]'::jsonb THEN true
    WHEN jsonb_typeof(" ++ refs ++ ")='array' THEN NOT EXISTS (
      SELECT FROM jsonb_array_elements(" ++ refs ++ ") AS link(ref)
      LEFT JOIN retracted_sources withdrawn ON withdrawn.bank_id=" ++ row ++ ".bank_id
        AND withdrawn.source_key=link.ref->>'source_key'
      WHERE jsonb_typeof(link.ref->'source_key') IS DISTINCT FROM 'string'
         OR btrim(link.ref->>'source_key')='' OR withdrawn.source_key IS NOT NULL)
    ELSE false END)"

def sharedScopeSql (aliasName : String) := aliasName ++ ".visibility_scope='" ++ ordinaryTag ++ "' AND " ++
  aliasName ++ ".scope_id IS NULL AND cardinality(" ++ aliasName ++ ".acl_principals)=0"

/-- An ordinary rewrite cannot carry forward ACLs or provenance links. Even a
    currently readable link must survive for future withdrawal. Internal aliases only. -/
def unprotectedSql (aliasName : String) := aliasName ++ ".standing='" ++ Standing.active.toString ++ "' AND " ++
  sharedScopeSql aliasName ++ " AND " ++
  aliasName ++ ".provenance_refs='[]'::jsonb"

/-- A past source projection is history, not a retraction or a feedback signal. -/
def activeDocumentSql := "(" ++ activeSql true ++ " AND NOT (d.retain_params ? 'capture_successor'))"
def activeChunkSql := activeSql false

/-- A whole-note proposal may expose more than the representative chunk. -/
def activeNoteSql := activeDocumentSql ++ " AND NOT EXISTS (
  SELECT FROM memory_items m WHERE m.document_id=d.id AND m.kind='chunk'
    AND (m.bank_id<>d.bank_id OR NOT " ++ activeChunkSql ++ "))"

/-- Filter derived items to those visible in active read views. -/
def filterVisible (retracted : List String) (items : List DerivedItem) : List DerivedItem :=
  items.filter (isVisible retracted)

/-- Record a soft-retraction for source key `k`. -/
def softRetract (retracted : List String) (k : String) : List String :=
  k :: retracted

end ProspectaSpec.Provenance

end
