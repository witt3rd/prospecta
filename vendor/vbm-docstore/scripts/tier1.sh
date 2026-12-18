#!/usr/bin/env bash
# Tier 1 (pre-landing gate) for vbm-docstore.
set -euo pipefail
cd "$(dirname "$0")/.."
. ../../.land/tool/lib/no-crash-record.sh; nocrash_begin

tests=(); par() { tests+=("$@"); }
bgdir=$(mktemp -d); bgnames=()
bg() { local n=$1; shift; bgnames+=("$n"); ( "$@" ) > "$bgdir/$n.log" 2>&1 & echo $! > "$bgdir/$n.pid"; }
bgwait() { local bad=0 n; for n in "${bgnames[@]}"; do if wait "$(cat "$bgdir/$n.pid")"; then cat "$bgdir/$n.log"; else echo "tier1: FAILED: $n" >&2; cat "$bgdir/$n.log" >&2; bad=1; fi; done; [ $bad = 0 ] || exit 1; }

lean_sources() { find VbmDocstore VbmDocstoreProofs vectors -name '*.lean' 2>/dev/null; ls VbmDocstore.lean VbmDocstoreProofs.lean 2>/dev/null; }

# 1. Forbidden constructs anywhere in Lean sources.
forbidden() { grep -HnE '\b(sorry|admit|axiom|unsafe|implemented_by|csimp)\b' "$@" | grep -v 'tier1-allow' || true; }
bad=$(forbidden $(lean_sources))
if [ -n "$bad" ]; then echo "tier1: forbidden construct(s):" >&2; echo "$bad" >&2; exit 1; fi
st=$(mktemp); trap 'rm -f "$st"; rm -rf "$bgdir"' EXIT
for w in sorry admit axiom unsafe implemented_by csimp; do
  echo "theorem t : True := by $w" > "$st"; [ -n "$(forbidden "$st")" ] || { echo "tier1: forbidden scan did not flag '$w'" >&2; exit 1; }
done
echo "-- a comment that says sorry -- tier1-allow" > "$st"; [ -z "$(forbidden "$st")" ] || { echo "tier1: tier1-allow marker not honoured" >&2; exit 1; }
echo "-- a comment that says sorry" > "$st"; [ -n "$(forbidden "$st")" ] || { echo "tier1: unmarked comment not flagged" >&2; exit 1; }
echo "tier1: forbidden-constructs scan: negative self-tests ok"

# 1a. VbmDocstore/ imports Init (implicitly), VbmMemory, and VbmDocstore modules only.
bad_imports() { grep -HnE '^[[:space:]]*((public|meta|private)[[:space:]]+)*(import|prelude)\b' "$@" | grep -vE ':[0-9]+:(public[[:space:]]+)?import (VbmDocstore|VbmMemory)(\.[A-Za-z0-9_]+)*[[:space:]]*$' || true; }
bad=$(bad_imports $(find VbmDocstore -name '*.lean') VbmDocstore.lean)
if [ -n "$bad" ]; then echo "tier1: VbmDocstore may import only VbmDocstore and VbmMemory modules:" >&2; echo "$bad" >&2; exit 1; fi
for imp in 'import Lean' 'import Std.Data.HashMap' 'import VbmDocstoreProofs.Ledger' 'prelude' 'public import Lean.Data.Json' 'import VbmMemoryX' 'import VbmDocstoreX'; do
  printf '%s\n' "$imp" > "$st"; [ -n "$(bad_imports "$st")" ] || { echo "tier1: import scan did not flag: $imp" >&2; exit 1; }
done
printf 'import VbmMemory.Scope\npublic import VbmMemory.Scope\nimport VbmDocstore.Types\npublic import VbmDocstore.Types\n' > "$st"; [ -z "$(bad_imports "$st")" ] || { echo "tier1: import scan flags allowed import" >&2; exit 1; }
echo "tier1: import scan: negative self-tests ok"

scripts/lint-pipefail.sh
../../.land/tool/bin/no-build-guard --lint .

# 2. Zero-warning build.
scripts/check-zero-warning.sh
lake build VbmDocstore VbmDocstoreProofs LandLedger

# 2a. Axiom, trust, recheck, ledger.
bg axiom-gate env LAND_LEAN_ROOT="$PWD" ../../.land/tool/bin/land-lean axiom --selftest
LAND_LEAN_ROOT="$PWD" ../../.land/tool/bin/land-lean trust
LAND_LEAN_ROOT="$PWD" ../../.land/tool/bin/land-lean recheck --selftest
bg ledger-gate env LAND_LEAN_ROOT="$PWD" ../../.land/tool/bin/land-lean ledger --selftest

for g in $(sed -nE 's/^bg ([A-Za-z0-9_-]+) .*/\1/p' scripts/tier1.sh); do
  [ "$g" = tests ] && continue
  grep -qE "^$g " scripts/ran-gates.txt || { echo "tier1: concurrent gate $g missing from scripts/ran-gates.txt" >&2; exit 1; }
done

echo "tier1: ${#tests[@]} test scripts: ${tests[*]}"
bgwait
../../.land/tool/bin/ran-evidence check-dir "$bgdir" scripts/ran-gates.txt
nocrash_end
echo "tier1: ok"
