module

@[expose] public section

namespace ProspectaSpec.EpochSkeletal

/-- Lineage coordinate identifying a single epoch in an agent session. -/
structure EpochId where
  agentId : String
  sessionId : String
  epochSeq : Nat
  deriving DecidableEq, Repr, Inhabited

/-- Role of a turn within a raw transcript or skeletal epoch. -/
inductive TurnRole where
  | user
  | assistant
  | toolCall
  | toolResult
  | compactionSummary
  deriving DecidableEq, Repr, Inhabited

namespace TurnRole

def toString : TurnRole → String
  | .user => "user"
  | .assistant => "assistant"
  | .toolCall => "tool_call"
  | .toolResult => "tool_result"
  | .compactionSummary => "compaction_summary"

def ofString? : String → Option TurnRole
  | "user" => some .user
  | "assistant" => some .assistant
  | "tool_call" => some .toolCall
  | "tool_result" | "tool" => some .toolResult
  | "compaction_summary" => some .compactionSummary
  | _ => none

end TurnRole

/-- Lossless byte-range escape pointer back to an external raw wire archive. -/
structure EscapePointer where
  wireUri : String
  byteStart : Nat
  byteEnd : Nat
  sha256 : String
  deriving DecidableEq, Repr, Inhabited

/-- A raw turn prior to deterministic skeletonization (zero LLM calls). -/
structure RawTurn where
  turnIndex : Nat
  role : TurnRole
  content : String
  hasToolSchemas : Bool := false
  wireUri : String := ""
  byteStart : Nat := 0
  byteEnd : Nat := 0
  sha256 : String := ""
  deriving DecidableEq, Repr, Inhabited

/-- A deterministically normalized turn inside a skeletal epoch. -/
structure SkeletalTurn where
  turnIndex : Nat
  role : TurnRole
  content : String
  trimmed : Bool
  escapePointer : Option EscapePointer
  deriving DecidableEq, Repr, Inhabited

/-- Deterministic skeletal epoch with rumor-free turns and lossless escape pointers. -/
structure SkeletalEpoch where
  epochId : EpochId
  turns : List SkeletalTurn
  escapePointers : List EscapePointer
  rawWireUri : String
  deriving DecidableEq, Repr, Inhabited

/-- Rule 1: identify inherited compaction summaries to prevent rumor echoes. -/
def isInheritedSummary (t : RawTurn) : Bool :=
  t.role == .compactionSummary

/-- Rule 1: strip all inherited compaction summary turns deterministically. -/
def stripInheritedSummary (turns : List RawTurn) : List RawTurn :=
  turns.filter fun t => !isInheritedSummary t

/-- Middle-truncate a string to `half` leading chars + marker + `half` trailing chars. -/
def middleTruncate (maxChars : Nat) (s : String) : String :=
  let half := maxChars / 2
  let head := (s.take half).toString
  let tail := (s.drop (s.length - half)).toString
  head ++ "\n...[trimmed]...\n" ++ tail

/-- Rule 2: skeletonize one turn.
- User prose, assistant prose, and tool calls are preserved byte-identically.
- Tool results exceeding `maxToolChars` with a valid byte range (`byteStart < byteEnd`)
  are middle-truncated and carry a lossless `EscapePointer`.
- Compaction summaries are cleared (and stripped by `stripInheritedSummary`). -/
def skeletonizeTurn (maxToolChars : Nat) (t : RawTurn) : SkeletalTurn :=
  match t.role with
  | .user | .assistant | .toolCall =>
    { turnIndex := t.turnIndex
      role := t.role
      content := t.content
      trimmed := false
      escapePointer := none }
  | .toolResult =>
    if t.content.length > maxToolChars && t.byteStart < t.byteEnd then
      let ptr : EscapePointer := {
        wireUri := t.wireUri
        byteStart := t.byteStart
        byteEnd := t.byteEnd
        sha256 := t.sha256
      }
      { turnIndex := t.turnIndex
        role := .toolResult
        content := middleTruncate maxToolChars t.content
        trimmed := true
        escapePointer := some ptr }
    else
      { turnIndex := t.turnIndex
        role := .toolResult
        content := t.content
        trimmed := false
        escapePointer := none }
  | .compactionSummary =>
    { turnIndex := t.turnIndex
      role := .compactionSummary
      content := ""
      trimmed := false
      escapePointer := none }

/-- Collect all escape pointers from a list of skeletal turns. -/
def collectEscapePointers (turns : List SkeletalTurn) : List EscapePointer :=
  turns.filterMap (·.escapePointer)

/-- Deterministically build a `SkeletalEpoch` from raw turns (0 LLM calls). -/
def skeletonizeEpoch (maxToolChars : Nat) (epochId : EpochId) (rawWireUri : String)
    (turns : List RawTurn) : SkeletalEpoch :=
  let clean := stripInheritedSummary turns
  let skelTurns := clean.map (skeletonizeTurn maxToolChars)
  { epochId := epochId
    turns := skelTurns
    escapePointers := collectEscapePointers skelTurns
    rawWireUri := rawWireUri }

/-- Re-normalize an already skeletal epoch (preserves already-trimmed turns verbatim). -/
def reskeletonizeEpoch (ep : SkeletalEpoch) : SkeletalEpoch :=
  let clean := ep.turns.filter fun t => t.role != .compactionSummary
  { ep with
    turns := clean
    escapePointers := collectEscapePointers clean }

end ProspectaSpec.EpochSkeletal

end
