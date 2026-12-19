module
public import ProspectaSpec.Engine.ServiceSettings
public import ProspectaSpec.Engine.ProviderSettings
public import ProspectaSpec.Engine.EmbeddingSettings
public import ProspectaSpec.FFI.Runtime

namespace ProspectaSpec.Engine.ServiceOptions
open Configuration FFI.Runtime
@[expose] public section

inductive Action where
  | help | version | check
  deriving DecidableEq

def flags : List (List String × Action × String) := [
  (["--help", "-h"], .help, "Show this help message and exit"),
  (["--version", "-V"], .version, "Print version and ABI info and exit"),
  (["--check-core"], .check, "Initialize the Lean core and print ping status")]

-- Only public descriptions, never process values.
def environment : List (String × String) := ServiceSettings.help ++ [
  EmbeddingSettings.base.help,
  sourceSchema.help, sourceViews.help, sourceConcurrency.help,
  EmbeddingSettings.model.help,
  queryable.help, (archiveAcl "").help, dream.help] ++ Provider.roles.flatMap Provider.help ++ [
  EmbeddingSettings.routerKey.help, EmbeddingSettings.openAIKey.help,
  ("PROSPECTA_TIMEZONE", "Timezone for note dates"), reindex.help, zdr.help]

def line (width : Nat) (name description : String) :=
  "  " ++ name ++ String.ofList (List.replicate (max 2 (width - name.length)) ' ') ++ description

def usage := String.intercalate "\n" <|
  ["Usage: prospecta-serve [options]", "Options:"] ++
  flags.map (fun (aliases,_,desc) => line 17 (String.intercalate ", " aliases) desc) ++
  ["", "Environment:"] ++ environment.map (fun (name,desc) => line 27 name desc)

-- The old bootstrap returned immediately on the first argument. With args
-- present, even an unknown flag must not fall through to database startup.
def response (arg version : String) : UInt32 × String :=
  let abi := leanAbiVersion ()
  let ping := leanPing 0
  match flags.find? (fun f => f.1.contains arg) with
  | some (_, .help, _) => (0, usage)
  | some (_, .version, _) =>
    (if ping == 42 then 0 else 1, s!"prospecta-serve {version} (abi={abi}, lean_ping={ping})")
  | some (_, .check, _) =>
    if ping == 42 then (0, s!"ok abi={abi} version={version} ping={ping}")
    else (1, s!"prospecta-serve: Lean core ping failed ({ping})")
  | none => (2, "prospecta-serve: unknown argument")

end
end ProspectaSpec.Engine.ServiceOptions
