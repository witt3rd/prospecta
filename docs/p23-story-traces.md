# P23 checks for existing stories

Source review of [Prospecta 636a296](https://github.com/witt3rd/prospecta/tree/636a296), its [pins](../.land/pins.lock) and [upstream VBM d1f9a16](https://github.com/witt3rd/vbm/tree/d1f9a16116380339b28e593071d4249be34b1054/lib). Upstream availability is not adoption. These checks supplement the [adoption record](vbm-family-extractions.md) and [roadmap](roadmap.md); they do not change [acceptance](../USER_STORIES.md). No runtime comparison was performed.

## Source spans

**1A/1B · A15.** [Local slicing](../spec/ProspectaSpec/ChunkerRegistry/Types.lean) indexes `Array Char`; [paragraph splitting upstream](https://github.com/witt3rd/vbm/blob/d1f9a16116380339b28e593071d4249be34b1054/lib/vbm-chunk/VbmChunk/Paragraph.lean) selects byte boundaries. In `aéz`, `z` starts at character 2 but UTF-8 byte 3. Compare stored `char_start`, `char_end`, ordinal and reconstructed text across overlapping paragraphs, combining marks and long lines. Reject direct substitution if boundaries differ, even when both outputs decode.

## Ranking

**2A/2B · A15.** Upstream has more than unweighted [RRF](https://github.com/witt3rd/vbm/blob/d1f9a16116380339b28e593071d4249be34b1054/lib/vbm-rank/VbmRank/Rrf.lean): [MultiChannel](https://github.com/witt3rd/vbm/blob/d1f9a16116380339b28e593071d4249be34b1054/lib/vbm-rank/VbmRank/MultiChannel.lean) weights supplied scores, applies an absolute minimum and optionally takes the first K. That alone does not reproduce [rank deduplication and tie order](../spec/ProspectaSpec/Fusion/Types.lean) or [relative thresholds by depth](../spec/ProspectaSpec/Scorecut/Types.lean). Replay duplicate hits, tied channels and uniformly rescaled scores at both depths. Compare ordered IDs, scores and survivors without adding a count cap. Reuse only equivalent steps; extend shared primitives upstream if needed.

## Revision identity

**3A · A15/A20.** [DocWrite.hashText](../spec/ProspectaSpec/FFI/DocWrite.lean) encodes UTF-8 and calls [Digest](../spec/ProspectaSpec/FFI/Digest.lean), which uses `VbmDocstore.sha256`. The [native exports](../native/prospecta_core_shim.c) are wrappers, not separate digest algorithms. After the audit, the Python database writer and reader were retired. The [remaining helper](../prospecta/docs_store.py) uses hashlib for compatibility tests only. The [compiled boundary check](../tests/native_archive_dream.sh) covers an empty head, a multibyte historical revision compared with `sha256sum`, and refusal after digest damage.

## Search visibility

**3A/3B · A15.** [Synchronous writes](../spec/ProspectaSpec/Engine/Documents.lean) use [Notes.index and insertChunks](../spec/ProspectaSpec/Engine/Notes.lean). [Queued publication](../spec/ProspectaSpec/Engine/DocIndex.lean) shares insertion but checks ticket, head revision and digest. Keep those guards. In an isolated bank, delay revision A's job, publish B, then resume A. Verify B remains searchable, A cannot replace it, and a failed synchronous replacement preserves the previous visible revision. Record head and search results separately before factoring out any more orchestration.

## JSON ownership

**5D · A13/A16.** [jmin_parse](../native/json_view.c) bridges to a Lean view; [NativeJson](../spec/ProspectaSpec/FFI/NativeJson.lean) uses `parseFast` and `printBytes`. [json_min.c](../native/json_min.c) still builds strings; [CLI HTTP](../native/cli_http.c) even uses that builder for error details. Its filename is not evidence of a competing parser. Trace each output to its consumer before migrating encoding. Compare duplicate keys, numeric precision, invalid UTF-8 and concurrent independent roots through the actual interface; do not infer thread safety from a pin.

## Client independence

**5D · A04/A20/A21.** [CLI HTTP](../native/cli_http.c) still normalizes base URLs in C. Compare trailing slashes and invalid inputs through the public CLI before moving application decisions into Lean and generating the boundary. Retain transport effects separately. [Tier 1](../scripts/tier1.sh) still invokes Python via `uv`; this is a verification dependency, not proof that the server needs Python. Map each retiring assertion to a replacement that detects the same failure, then demonstrate build, verification, startup and recovery without Python or clients. A server-only smoke test cannot close 5D.
