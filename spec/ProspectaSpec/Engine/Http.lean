module
public import Std.Http.Protocol.H1.Parser
public import Std.Http.Protocol.H1.Message

namespace ProspectaSpec.Engine.Http
open Std.Http Std.Http.Protocol.H1 Std.Internal.Parsec
@[expose] public section

/-- The native host has already bounded the entire head. Do not impose a second
    smaller limit on an individual URI component, field, or field count. -/
def parseHead (size : Nat) : ByteArray.Parser (Request.Head × Array String) := do
  let limits : Config := {
    maxUriLength := size, maxStartLineLength := size,
    maxHeaderValueLength := size, maxHeaderNameLength := size, maxSpaceSequence := size,
    maxLeadingEmptyLines := 0 }
  let head ← parseRequestLine limits
  let mut headers := Headers.empty
  let mut fields := #[]
  -- Each successful field consumes at least one byte. Require the blank line.
  for _ in [:size] do
    let some (name, value) ← parseSingleHeader limits | do
      eof
      return ({head with headers}, fields)
    let some updated := headers.insert? name value | fail "invalid field"
    headers := updated
    fields := (fields.push name).push value
  fail "incomplete head"

/-- RFC 9112 §6.3. Std.Http selects the framing using all occurrences. The
    fixed-length-only adapter cannot consume chunked bodies. Reserve one byte
    for the host terminator before narrowing any arbitrary-precision length. -/
def fixed (capacity : Nat) : Option Body.Length → Option Nat
  | some (.fixed n) => if n < capacity then some n else none
  | _ => none

theorem fixed_iff (capacity n : Nat) (mode : Option Body.Length) :
    fixed capacity mode = some n ↔ mode = some (.fixed n) ∧ n < capacity := by
  cases mode with
  | none => simp [fixed]
  | some m => cases m <;> simp [fixed] <;> grind

example : fixed 2 (some (.fixed 1)) = some 1 := rfl

def receive (bytes : ByteArray) : Option (Nat × Array String) := do
  -- Reject invalid UTF-8 rather than let the standard parser replace octets
  -- in a header later used as a credential. Never parse body bytes here.
  guard (String.fromUTF8? bytes).isSome
  let (head, fields) ← ((parseHead bytes.size).run bytes).toOption
  let .originForm path query := head.uri | none
  let msg : Message.Head .receiving := head
  let n ← fixed USize.size (Message.Head.getSize msg true)
  let keep := Message.Head.shouldKeepAlive msg
  let raw := query.map (·.toRawString) |>.getD ""
  return (n, #[toString head.method, toString head.uri, toString path, raw, if keep then "1" else "0"] ++ fields)

/-- RFC 9112 §6.3 rule 1: representation length and bytes to write differ
    for HEAD. Omit length as well for statuses that never carry a body. -/
def permitsBody (status : Status) :=
  !status.isInformational && status.toCode != 204 && status.toCode != 304

def sendSize (status : Status) (head : Bool) (size : Nat) :=
  if permitsBody status && !head then size else 0

theorem head_sends_no_body (status : Status) (size : Nat) :
    sendSize status true size = 0 := by simp [sendSize]

def reply (code : UInt32) (mime : String) (size : USize) (keep head : Bool) : Option (Nat × ByteArray) := do
  guard (code.toNat ≤ 599 && code.toNat ≥ 100)
  let status ← Status.ofCode none code.toUInt16
  let headers ← Headers.empty.insert? "Content-Type" (if mime.isEmpty then "application/json" else mime)
  let headers := if permitsBody status then headers.insert! "Content-Length" (toString size.toNat) else headers
  let headers := headers.insert! "Connection" (if keep then "keep-alive" else "close")
  let wire := Std.Http.Internal.Encode.encode .v11 .empty ({status, headers} : Response.Head)
  return (sendSize status head size.toNat, wire)

def encode (s : String) := toString (URI.EncodedString.encode (r := Std.Http.Internal.Char.isUnreserved) s)

/-- Parsing failure is not an absent selector: a missing bank can mean all banks. -/
def checkedParameter (raw key : String) (unique := true) : Option (Option String) := do
  let target := (if raw.startsWith "?" then "/" else "/?") ++ raw
  let n := target.utf8ByteSize
  let uri ← ((URI.Parser.parseRequestTarget {maxQueryLength := n, maxQueryParams := n} <* eof).run target.toUTF8).toOption
  -- Compare decoded names, including percent-encoded spellings of the same selector.
  if unique then guard ((uri.query.findAll key).size ≤ 1)
  let some value := uri.query.find? key | return none
  let some param := value | return some ""
  let decoded ← param.decode
  guard (!decoded.contains '\x00')
  return some decoded

-- Compatibility ABI: standalone first-value lookup, not the public route binder.
def parameter (raw key : String) : Option String := (checkedParameter raw key false).join

end
end ProspectaSpec.Engine.Http
