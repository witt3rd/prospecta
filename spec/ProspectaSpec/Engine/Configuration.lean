module
public import ProspectaSpec.Dream.Authority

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

def readDream : BaseIO Dream.Authority.Grants := do
  return dream.decode (← IO.getEnv dream.name)

/-- Decision 0002: “A schedule, a permissive profile, a high similarity score or
    the passage of time is not consent.” Absence supplies no deployment authority.
    This is about the decoded input, not who controls the process environment. -/
theorem missing_denies : dream.decode none = [] ∧ dream.decode (some "") = [] := by decide

end
end ProspectaSpec.Engine.Configuration
