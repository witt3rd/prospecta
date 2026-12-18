module

public import VbmDocstore.Types

/-! # Reverse-delta algebra and SHA-256 digest verification for `vbm-docstore`

Pure FIPS 180-4 SHA-256 over `ByteArray`, digest verification, and total
reverse-delta diff/apply operations with bounds and limit checks. -/

namespace VbmDocstore

@[expose] public section

namespace Sha256

/-- SHA-256 round constants (FIPS 180-4 §4.2.2). -/
def K : Array UInt32 := #[
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]

/-- SHA-256 initial hash value (FIPS 180-4 §5.3.3). -/
def H0 : Array UInt32 := #[
  0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
  0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]

/-- 32-bit right rotation. -/
def rotr (x n : UInt32) : UInt32 := (x >>> n) ||| (x <<< (32 - n))

/-- Message schedule for one 64-byte block. -/
def schedule (blk : Array UInt8) : Array UInt32 := Id.run do
  let mut w : Array UInt32 := Array.replicate 64 0
  for i in [0:16] do
    let b (j : Nat) : UInt32 := (blk[4 * i + j]!).toUInt32
    w := w.set! i ((b 0 <<< 24) ||| (b 1 <<< 16) ||| (b 2 <<< 8) ||| b 3)
  for i in [16:64] do
    let x := w[i - 15]!
    let y := w[i - 2]!
    let s0 := rotr x 7 ^^^ rotr x 18 ^^^ (x >>> 3)
    let s1 := rotr y 17 ^^^ rotr y 19 ^^^ (y >>> 10)
    w := w.set! i (w[i - 16]! + s0 + w[i - 7]! + s1)
  return w

/-- One SHA-256 compression step over a 64-byte block. -/
def compress (h : Array UInt32) (blk : Array UInt8) : Array UInt32 := Id.run do
  let w := schedule blk
  let mut a := h[0]!
  let mut b := h[1]!
  let mut c := h[2]!
  let mut d := h[3]!
  let mut e := h[4]!
  let mut f := h[5]!
  let mut g := h[6]!
  let mut hh := h[7]!
  for i in [0:64] do
    let s1 := rotr e 6 ^^^ rotr e 11 ^^^ rotr e 25
    let ch := (e &&& f) ^^^ ((~~~e) &&& g)
    let t1 := hh + s1 + ch + K[i]! + w[i]!
    let s0 := rotr a 2 ^^^ rotr a 13 ^^^ rotr a 22
    let maj := (a &&& b) ^^^ (a &&& c) ^^^ (b &&& c)
    let t2 := s0 + maj
    hh := g
    g := f
    f := e
    e := d + t1
    d := c
    c := b
    b := a
    a := t1 + t2
  return #[h[0]! + a, h[1]! + b, h[2]! + c, h[3]! + d, h[4]! + e, h[5]! + f, h[6]! + g, h[7]! + hh]

/-- FIPS 180-4 §5.1.1 padding over `List UInt8`. -/
def pad (msg : List UInt8) : List UInt8 :=
  let n := msg.length
  let zeros := (119 - n % 64) % 64
  let bits := n * 8
  msg ++ [0x80] ++ List.replicate zeros 0 ++
    (List.range 8).reverse.map fun i => (bits / 256 ^ i % 256).toUInt8

/-- Split a padded message into 64-byte blocks with explicit `fuel`. -/
def blocks : Nat → List UInt8 → List (Array UInt8)
  | 0, _ => []
  | _ + 1, [] => []
  | fuel + 1, l => (l.take 64).toArray :: blocks fuel (l.drop 64)

/-- Serialize eight 32-bit state words into 32 big-endian bytes. -/
def words (h : Array UInt32) : List UInt8 :=
  h.toList.flatMap fun (x : UInt32) =>
    [(x >>> 24).toUInt8, (x >>> 16).toUInt8, (x >>> 8).toUInt8, x.toUInt8]

/-- Pure FIPS 180-4 SHA-256 over `List UInt8`. -/
def hashList (msg : List UInt8) : List UInt8 :=
  let p := pad msg
  words ((blocks (p.length / 64 + 1) p).foldl compress H0)

end Sha256

/-- Compute the 32-byte SHA-256 `Digest` of `content`. -/
def sha256 (content : Content) : Digest :=
  { bytes := (Sha256.hashList content.toList).toByteArray }

/-- Verify that `content` has SHA-256 digest `expected`, returning `digestMismatch` on failure. -/
def verifyDigest (expected : Digest) (content : Content) : Except Refusal Unit :=
  let actual := sha256 content
  if actual == expected then
    .ok ()
  else
    .error (.digestMismatch expected actual)

/-- Longest common prefix length between `a` and `b` starting at `i` (bounded by `fuel`). -/
def commonPrefixFrom (a b : Content) (i fuel : Nat) : Nat :=
  match fuel with
  | 0 => 0
  | fuel + 1 =>
    if h1 : i < a.size then
      if h2 : i < b.size then
        if a[i] == b[i] then
          1 + commonPrefixFrom a b (i + 1) fuel
        else
          0
      else 0
    else 0

/-- Construct a reverse delta transforming `new` back to `old` (targeting `targetRev`). -/
def diffReverse (old new : Content) (targetRev : Rev := 0) : Except Refusal ReverseDelta :=
  if old.size > maxDocBytes then
    .error (.limitExceeded "old content exceeds maxDocBytes")
  else if new.size > maxDocBytes then
    .error (.limitExceeded "new content exceeds maxDocBytes")
  else
    let p := commonPrefixFrom old new 0 (min old.size new.size)
    let rawOps : List DeltaOp :=
      if p == 0 then
        if old.size == 0 then [] else [.insert old]
      else if p == old.size then
        [.copy 0 p]
      else
        [.copy 0 p, .insert (old.extract p old.size)]
    let ops := rawOps
    if ops.length > maxDeltaOps then
      .error (.limitExceeded "reverse delta exceeds maxDeltaOps")
    else
      .ok {
        targetRev := targetRev
        expectedLen := old.size
        targetDigest := sha256 old
        ops := ops
      }

/-- Apply a single `DeltaOp` to `new`, appending onto `acc`. -/
def applyOp (new : Content) (acc : Content) (op : DeltaOp) : Except Refusal Content :=
  match op with
  | .copy offset len =>
    if offset + len <= new.size then
      .ok (acc ++ new.extract offset (offset + len))
    else
      .error (.invalidDelta "copy range out of bounds")
  | .insert bytes =>
    if acc.size + bytes.size <= maxDocBytes then
      .ok (acc ++ bytes)
    else
      .error (.limitExceeded "reconstructed content exceeds maxDocBytes")

/-- Fold `applyOp` across `ops`. -/
def applyOps (new : Content) (acc : Content) : List DeltaOp → Except Refusal Content
  | [] => .ok acc
  | op :: rest =>
    match applyOp new acc op with
    | .ok acc' => applyOps new acc' rest
    | .error e => .error e

/-- Apply a `ReverseDelta` to `new`, checking op limits, bounds, length, and SHA-256 digest. -/
def applyReverse (new : Content) (d : ReverseDelta) : Except Refusal Content :=
  if new.size > maxDocBytes then
    .error (.limitExceeded "new content exceeds maxDocBytes")
  else if d.ops.length > maxDeltaOps then
    .error (.limitExceeded "reverse delta exceeds maxDeltaOps")
  else if d.expectedLen > maxDocBytes then
    .error (.limitExceeded "expectedLen exceeds maxDocBytes")
  else
    match applyOps new ByteArray.empty d.ops with
    | .error e => .error e
    | .ok out =>
      if out.size != d.expectedLen then
        .error (.invalidDelta "reconstructed length mismatch")
      else
        match verifyDigest d.targetDigest out with
        | .error e => .error e
        | .ok () => .ok out

end

end VbmDocstore
