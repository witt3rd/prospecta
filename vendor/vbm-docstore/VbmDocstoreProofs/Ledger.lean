import VbmDocstoreProofs.Delta
import VbmDocstoreProofs.Store
import VbmDocstoreProofs.Access
import LandLedger

/-! # The obligation ledger for `vbm-docstore`

Claims are tracked here and checked by `land-lean ledger`.
(`LandLedger` is a non-`module` shared tool dependency, so `Ledger.lean` stays non-`module`.) -/

open Land.Ledger

def ledger : List Obligation := [
  O "reverse-delta-invertible" (.proved [``VbmDocstoreProofs.diffReverse_applyReverse_exact]),
  O "digest-integrity" (.proved [``VbmDocstoreProofs.applyReverse_digest_integrity, ``VbmDocstoreProofs.verifyDigest_ok_iff]),
  O "cas-conflict-safety" (.proved [``VbmDocstoreProofs.put_cas_conflict_refused, ``VbmDocstoreProofs.put_cas_succeeds_advances]),
  O "actor-authority" (.proved [``VbmDocstoreProofs.denied_read, ``VbmDocstoreProofs.denied_write, ``VbmDocstoreProofs.author_independent, ``VbmDocstoreProofs.write_authority, ``VbmDocstoreProofs.actor_roundtrip]),
  O "read-after-write" (.proved [``VbmDocstoreProofs.put_getRev_roundtrip]),
  O "history-monotonicity" (.proved [``VbmDocstoreProofs.put_history_monotonic, ``VbmDocstoreProofs.put_non_interference])
]
