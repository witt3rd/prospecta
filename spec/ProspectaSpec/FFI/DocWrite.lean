module
import ProspectaSpec.DocsStore.Write
import ProspectaSpec.FFI.Digest
import ProspectaSpec.FFI.DocsChunker
import LeanJson.Compat

namespace ProspectaSpec.FFI.DocWrite
open LeanJson.Compat (Json)
open ProspectaSpec.DocsStore.Write

private def num (n : Nat) : Json := .num ⟨Int.ofNat n, 0⟩

/-- Positions in the executor's immutable parameter vector. Values never enter SQL text. -/
private inductive Param where
  | bank | source | content | digest | tags | «meta» | docId | size | rev | author | message | prev | delta

private def statement (sql : String) (args : List Param) (op := "one") : Json :=
  Json.mkObj [("op", .str op), ("sql", .str sql), ("args", .arr (args.map (fun a => num a.ctorIdx)).toArray)]

private def encodeEffect : Effect → Json
  | .createDocument => statement
    "INSERT INTO documents (bank_id, source, original_text, content_hash, tags, document_metadata, versioned) VALUES ($1,$2,$3,$4,$5::text[],$6::jsonb,TRUE) RETURNING id::text"
    [.bank,.source,.content,.digest,.tags,.meta] "id"
  | .createHead => statement
    "INSERT INTO doc_heads (bank_id, source, document_id, head_rev, content_hash, size_bytes, metadata, tags) VALUES ($1,$2,$3::uuid,$4::int,$5,$6::int,$7::jsonb,$8::text[])"
    [.bank,.source,.docId,.rev,.digest,.size,.meta,.tags]
  | .saveDelta => statement
    "UPDATE document_revisions SET reverse_delta = $4 WHERE bank_id=$1 AND source=$2 AND rev=$3::int AND document_id=$5::uuid AND reverse_delta=''"
    [.bank,.source,.prev,.delta,.docId]
  | .updateDocument => statement
    "UPDATE documents SET original_text = $2, content_hash=$3, tags=$4::text[], document_metadata=$5::jsonb, updated_at=now() WHERE id=$1::uuid AND bank_id=$6 AND source=$7 AND versioned"
    [.docId,.content,.digest,.tags,.meta,.bank,.source]
  | .updateHead => statement
    "UPDATE doc_heads SET head_rev=$3::int, content_hash=$4, size_bytes=$5::int, metadata=$6::jsonb, tags=$7::text[], updated_at=now() WHERE bank_id=$1 AND source=$2 AND document_id=$8::uuid AND head_rev=$9::int"
    [.bank,.source,.rev,.digest,.size,.meta,.tags,.docId,.prev]
  | .appendRevision => statement
    "INSERT INTO document_revisions (bank_id, source, rev, document_id, content_sha256, size_bytes, reverse_delta, author, message, metadata) VALUES ($1,$2,$3::int,$4::uuid,$5,$6::int,'',$7,$8,$9::jsonb)"
    [.bank,.source,.rev,.docId,.digest,.size,.author,.message,.meta]
  | .clearChunks => statement
    "DELETE FROM memory_items WHERE document_id = $1::uuid AND kind = 'chunk' AND bank_id=$2" [.docId,.bank] "many"
  | .insertChunks => Json.mkObj [("op", .str "embed")]

private def hashText (s : String) : String := String.fromUTF8! (Digest.digestHex s.toUTF8)

@[export prospecta_lean_doc_write_plan]
public def plan (fields : Array String) (actual expected : UInt64) (cas explicitFields : Bool) : String :=
  let content := fields[0]!
  let choice := decideWrite hashText actual.toNat (if cas then some expected.toNat else none)
    fields[1]! fields[2]! content explicitFields fields[3]!
  let out := match choice with
    | .corrupt => Json.mkObj [("error", .str "integrity")]
    | .invalidMode => Json.mkObj [("error", .str "mode")]
    | .conflict e a => Json.mkObj [("conflict", Json.mkObj [
        ("status", .str "conflict"), ("detail", .str "revision conflict"),
        ("bank_id", .str fields[4]!), ("bank", .str fields[4]!), ("source", .str fields[5]!),
        ("path", .str fields[5]!), ("expected_rev", num e), ("actual_rev", num a),
        ("retention", .str fields[6]!)])]
    | .execute p => Json.mkObj [
        ("rev", num p.rev), ("status", .str p.status.toString), ("digest", .str p.digest),
        ("bytes", num content.utf8ByteSize), ("steps", .arr (p.effects.map encodeEffect).toArray),
        ("delta", .str ((p.delta.map fun d => (DocsChunker.reverseDeltaJson d).compress).getD ""))]
  out.compress

@[export prospecta_lean_doc_write_reply]
public def reply (fields : Array String) (rev bytes : UInt64) : String :=
  let bank := Json.str fields[0]!
  let source := Json.str fields[1]!
  let version := num rev.toNat
  let author := if fields[4]!.isEmpty then [] else [("author", Json.str fields[4]!)]
  (Json.mkObj [("status", .str "ok"), ("retention", .str fields[7]!),
    ("doc", Json.mkObj ([("bank", bank), ("path", source), ("version", version),
      ("updated_at", Json.str fields[3]!)] ++ author)),
    ("result", Json.mkObj [("bank_id", bank), ("source", source), ("document_id", .str fields[2]!),
      ("rev", version), ("content_hash", .str fields[5]!), ("size_bytes", num bytes.toNat),
      ("status", .str fields[6]!), ("versioned", .bool true)])]).compress
end ProspectaSpec.FFI.DocWrite
