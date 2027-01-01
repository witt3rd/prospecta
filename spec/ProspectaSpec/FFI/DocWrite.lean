module
public import ProspectaSpec.DocsStore.Write
import ProspectaSpec.FFI.Digest
import ProspectaSpec.FFI.DocsChunker
import LeanJson.Compat
public import ProspectaSpec.FFI.Codec

namespace ProspectaSpec.FFI.DocWrite
open LeanJson.Compat (Json)
open ProspectaSpec.DocsStore.Write

private def num (n : Nat) : Json := .num ⟨Int.ofNat n, 0⟩

open ProspectaSpec.FFI.Codec.Persistence

public def sqlStep : Effect → Option (String × List Param × String)
  | .createDocument => some ("INSERT INTO documents (bank_id, source, original_text, content_hash, tags, document_metadata, versioned, created_on) VALUES ($1,$2,$3,$4,$5::text[],$6::jsonb,TRUE,($6::jsonb->>'created_on')::date) RETURNING id::text",
    [.bank,.source,.content,.digest,.tags,.meta], "id")
  | .createHead => some ("INSERT INTO doc_heads (bank_id, source, document_id, head_rev, content_hash, size_bytes, metadata, tags) VALUES ($1,$2,$3::uuid,$4::int,$5,$6::int,$7::jsonb,$8::text[])",
    [.bank,.source,.docId,.rev,.digest,.size,.meta,.tags], "one")
  | .saveDelta => some ("UPDATE document_revisions SET reverse_delta = $4 WHERE bank_id=$1 AND source=$2 AND rev=$3::int AND document_id=$5::uuid AND reverse_delta=''",
    [.bank,.source,.prev,.delta,.docId], "one")
  | .updateDocument => some ("UPDATE documents SET original_text = $2, content_hash=$3, tags=$4::text[], document_metadata=$5::jsonb, created_on=($5::jsonb->>'created_on')::date, updated_at=now() WHERE id=$1::uuid AND bank_id=$6 AND source=$7 AND versioned",
    [.docId,.content,.digest,.tags,.meta,.bank,.source], "one")
  | .updateHead => some ("UPDATE doc_heads SET head_rev=$3::int, content_hash=$4, size_bytes=$5::int, metadata=$6::jsonb, tags=$7::text[], updated_at=now() WHERE bank_id=$1 AND source=$2 AND document_id=$8::uuid AND head_rev=$9::int",
    [.bank,.source,.rev,.digest,.size,.meta,.tags,.docId,.prev], "one")
  | .appendRevision => some ("INSERT INTO document_revisions (bank_id, source, rev, document_id, content_sha256, size_bytes, reverse_delta, author, message, metadata) VALUES ($1,$2,$3::int,$4::uuid,$5,$6::int,'',$7,$8,$9::jsonb)",
    [.bank,.source,.rev,.docId,.digest,.size,.author,.message,.meta], "one")
  | .clearChunks => some ("WITH cancel AS (DELETE FROM doc_index_jobs WHERE document_id=$1::uuid AND bank_id=$2) DELETE FROM memory_items WHERE document_id = $1::uuid AND kind = 'chunk' AND bank_id=$2",
    [.docId,.bank], "many")
  | .enqueue => some ("INSERT INTO doc_index_jobs (bank_id,source,document_id,rev,digest,embedding_dim,embedding_model_id,provider_model)
      SELECT bank_id,$2,$3::uuid,$4::int,$5,embedding_dim,embedding_model_id,$6 FROM banks WHERE bank_id=$1
        AND (embedding_model_id IS NULL OR embedding_model_id=$6)",
    [.bank,.source,.docId,.rev,.digest,.providerModel], "one")
  | .insertChunks => none

private def encodeEffect (e : Effect) : Json :=
  match sqlStep e with
  | some (sql, args, op) => statement sql args op
  | none => Json.mkObj [("op", .str "embed")]

public def hashText (s : String) : String := String.fromUTF8! (Digest.digestHex s.toUTF8)

public def conflict (bank source retention : String) (e a : Nat) : Json :=
  Json.mkObj [
        ("status", .str "conflict"), ("detail", .str "revision conflict"),
        ("bank_id", .str bank), ("bank", .str bank), ("source", .str source),
        ("path", .str source), ("expected_rev", num e), ("actual_rev", num a),
        ("retention", .str retention)]

@[export prospecta_lean_doc_write_plan]
public def plan (fields : Array String) (actual expected : UInt64) (cas explicitFields : Bool) : String :=
  let content := fields[0]!
  let choice := decideWrite hashText actual.toNat (if cas then some expected.toNat else none)
    fields[1]! fields[2]! content explicitFields (FiltersIgnore.resolveReindexMode none (some fields[3]!))
  let out := match choice with
    | .corrupt => Json.mkObj [("error", .str "integrity")]
    | .invalidMode => Json.mkObj [("error", .str "mode")]
    | .conflict e a => Json.mkObj [("conflict", conflict fields[4]! fields[5]! fields[6]! e a)]
    | .execute p => Json.mkObj [
        ("rev", num p.rev), ("status", .str p.status.toString), ("digest", .str p.digest),
        ("bytes", num content.utf8ByteSize), ("steps", .arr (p.effects.map encodeEffect).toArray),
        ("delta", .str ((p.delta.map fun d => (DocsChunker.reverseDeltaJson d).compress).getD ""))]
  out.compress

public def value (fields : Array String) (rev bytes : UInt64) : Json :=
  let bank := Json.str fields[0]!
  let source := Json.str fields[1]!
  let version := num rev.toNat
  let author := if fields[4]!.isEmpty then [] else [("author", Json.str fields[4]!)]
  (Json.mkObj [("status", .str "ok"), ("retention", .str fields[7]!),
    ("doc", Json.mkObj ([("bank", bank), ("path", source), ("version", version),
      ("updated_at", Json.str fields[3]!)] ++ author)),
    ("result", Json.mkObj [("bank_id", bank), ("source", source), ("document_id", .str fields[2]!),
      ("rev", version), ("content_hash", .str fields[5]!), ("size_bytes", num bytes.toNat),
      ("status", .str fields[6]!), ("versioned", .bool true)])])

@[export prospecta_lean_doc_write_reply]
public def reply (fields : Array String) (rev bytes : UInt64) : String :=
  (value fields rev bytes).compress
end ProspectaSpec.FFI.DocWrite
