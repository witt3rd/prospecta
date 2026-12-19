module
public import ProspectaSpec.Dream.Authority
public import ProspectaSpec.FFI.Extensions
public import ProspectaSpec.SourceContract.Types
public import ProspectaSpec.FiltersIgnore.Types

namespace ProspectaSpec.Engine.Configuration
@[expose] public section

/-- A setting's documentation is public, never its configured value. Only
    explicitly named inputs are read; there is no caller-selected variable. -/
structure Setting (α : Type) where
  name : String
  description : String
  decode : Option String → α

def dream : Setting Dream.Authority.Grants :=
  { name := "PROSPECTA_DREAM_GRANTS"
    description := "Process-wide JSON grants for dream apply (default deny)"
    decode := fun value => match value with
      | none | some "" => []
      | some raw => Dream.Authority.decode raw }

def Setting.help (s : Setting α) := (s.name, s.description)

def Setting.read (s : Setting α) : BaseIO α := do
  return s.decode (← IO.getEnv s.name)

def queryable : Setting Bool :=
  { name := "PROSPECTA_QUERYABLE_MEMORY"
    description := "Opt in to archive probing (default off)"
    decode := fun raw => raw.any fun flag => ["1", "true", "yes", "on"].contains flag.toLower }

abbrev Ceiling := Except String AclPolicy.AclFilter

def sharedOnly : AclPolicy.AclFilter := ⟨"", [], true⟩

/-- The bank is a selector inside trusted configuration, never a variable name.
    Preserve a malformed ceiling as an error; do not fall back to shared access. -/
def archiveAcl (bank : String) : Setting Ceiling :=
  { name := "PROSPECTA_ARCHIVE_ACL"
    description := "Bank-specific grant ceilings (default shared only)"
    decode := fun raw => do
      let some text := raw | return sharedOnly
      if text.isEmpty then return sharedOnly
      let all ← LeanJson.Compat.Json.parse text
      let _ ← all.getObj?
      match FFI.Codec.getOptField? all bank with
      | none => return sharedOnly
      | some cfg => FFI.Extensions.decodeAclFilter cfg }

open SourceContract

def sourceSchema : Setting (Option String) :=
  ⟨"PROSPECTA_SOURCE_SCHEMA", "Optional host record schema (read only)", id⟩

def sourceViews : Setting (List String) :=
  ⟨"PROSPECTA_SOURCE_VIEWS", "Comma-separated host views (default records)",
    fun raw => (raw.getD "").splitOn ","⟩

def sourceConcurrency : Setting Nat :=
  ⟨"PROSPECTA_INDEX_CONCURRENCY", s!"Source workers (default {defaultIndexConcurrency})",
    fun raw => clampConcurrency ((raw.bind String.toInt?).getD (Int.ofNat defaultIndexConcurrency))⟩

structure SourceInputs where
  config : Option (Except SourceIdentError SourceConfig)
  workers : Nat

def sourceInputs (schema views concurrency : Option String) : SourceInputs :=
  ⟨sourceConfigFromEnv (sourceSchema.decode schema) (sourceViews.decode views),
   sourceConcurrency.decode concurrency⟩

def readSources : BaseIO SourceInputs := do
  return sourceInputs (← IO.getEnv sourceSchema.name) (← IO.getEnv sourceViews.name)
    (← IO.getEnv sourceConcurrency.name)

/-- docs/source-contract.md: the host supplies the schema. An unconfigured
    process must not gain a source from views or worker settings. -/
theorem missing_schema (views workers : Option String) :
    (sourceInputs none views workers).config = none := by rfl

example : (sourceInputs none (some "records") (some "2")).config = none := by rfl

inductive SourceBinding where
  | process (inputs : SourceInputs)
  | stepped

abbrev IndexMode := Except String FiltersIgnore.ReindexMode

def reindex : Setting IndexMode :=
  ⟨"PROSPECTA_DOCS_REINDEX_MODE", "Set to async for durable background document indexing",
    FiltersIgnore.resolveReindexMode none⟩

def zdr : Setting Bool :=
  ⟨"PROSPECTA_ZDR_ATTESTED", "Set to 1 to attest zero-data-retention", fun raw => raw == some "1"⟩

structure DocumentSettings where
  mode : IndexMode
  attested : Bool

def readServiceDocuments : BaseIO DocumentSettings := do
  return ⟨← reindex.read, ← zdr.read⟩

/-- Native `engine.h` at cf749d4: “Trusted service attestation is supplied by
    the host, never command data.” Only the service reads the deployment flag.
    Other bindings take the host's boolean. Local file sync historically defaults
    to no embedding when its host supplies no explicit mode. -/
def callerDocuments (raw : String) (attested fileSync : Bool) : DocumentSettings :=
  let mode := if fileSync && raw.trimAscii.isEmpty then .ok .none else reindex.decode (some raw)
  ⟨mode, attested⟩

theorem caller_owns_attestation (raw : String) (attested fileSync : Bool) :
    (callerDocuments raw attested fileSync).attested = attested := rfl

/-- `prospecta_serve_main.c` at cf749d4: `strcmp(zdr, "1") == 0`.
    This checks the host assertion's spelling, not a provider's retention practice. -/
theorem exact_attestation (raw : Option String) : zdr.decode raw = true ↔ raw = some "1" := by
  simp [zdr]

#guard zdr.decode (some "1") && !zdr.decode (some "true")

structure Inputs where
  documents : Option DocumentSettings := none
  sources : SourceBinding := .stepped
  grants : Dream.Authority.Grants := []
  probes : Bool := false
  ceiling : Ceiling := .error "archive configuration not loaded"

/-- docs/queryable-memory.md: “PROSPECTA_QUERYABLE_MEMORY=1 enables probes.”
    Only the existing host opt-in vocabulary enables the engine. No request fields
    participate. This assumes faithful process environment reads. -/
theorem enabled_requires_opt_in (raw : Option String) (h : queryable.decode raw = true) :
    ∃ flag, raw = some flag ∧ flag.toLower ∈ ["1", "true", "yes", "on"] := by
  cases raw with
  | none => contradiction
  | some flag => exact ⟨flag, rfl, List.contains_iff_mem.mp h⟩

#guard queryable.decode (some "TRUE")
example : queryable.decode none = false := by decide

/-- Decision 0002: “A schedule, a permissive profile, a high similarity score or
    the passage of time is not consent.” Absence supplies no deployment authority.
    This is about the decoded input, not who controls the process environment. -/
theorem missing_denies : dream.decode none = [] ∧ dream.decode (some "") = [] := by decide

end
end ProspectaSpec.Engine.Configuration
