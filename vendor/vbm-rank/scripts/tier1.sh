#!/usr/bin/env bash
# Tier 1 (pre-landing gate): forbidden constructs, the import rule, zero-warning build, the axiom gate, trust ledger, recheck, and obligation ledger.
# Run from the library root or repo root: mise exec -- scripts/tier1.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

tests=(); par() { tests+=("$@"); }
bgdir=$(mktemp -d); bgnames=()
bg() { local n=$1; shift; bgnames+=("$n"); ( "$@" ) > "$bgdir/$n.log" 2>&1 & echo $! > "$bgdir/$n.pid"; }
bgwait() { local bad=0 n; for n in "${bgnames[@]}"; do if wait "$(cat "$bgdir/$n.pid")"; then cat "$bgdir/$n.log"; else echo "tier1: FAILED: $n" >&2; cat "$bgdir/$n.log" >&2; bad=1; fi; done; [ $bad = 0 ] || exit 1; }
lean_sources() { find VbmRank VbmRankProofs vectors -name '*.lean' 2>/dev/null; ls VbmRank.lean VbmRankProofs.lean 2>/dev/null; }

# 1. Forbidden constructs anywhere in Lean sources. A comment may mention one only on a line marked `-- tier1-allow`.
forbidden() { grep -HnE '\b(sorry|admit|axiom|unsafe|implemented_by|csimp)\b' "$@" | grep -v 'tier1-allow' || true; }
bad=$(forbidden $(lean_sources))
if [ -n "$bad" ]; then echo "tier1: forbidden construct(s):" >&2; echo "$bad" >&2; exit 1; fi
st=$(mktemp); trap 'rm -f "$st"; rm -rf "$bgdir"' EXIT
for w in sorry admit axiom unsafe implemented_by csimp; do
  echo "theorem t : True := by $w" > "$st"; [ -n "$(forbidden "$st")" ] || { echo "tier1: the forbidden-constructs scan does not flag '$w'" >&2; exit 1; }
done
echo "-- a comment that says sorry -- tier1-allow" > "$st"; [ -z "$(forbidden "$st")" ] || { echo "tier1: the tier1-allow marker is not honoured" >&2; exit 1; }
echo "-- a comment that says sorry" > "$st"; [ -n "$(forbidden "$st")" ] || { echo "tier1: an unmarked comment is not flagged" >&2; exit 1; }
echo "tier1: forbidden-constructs scan: negative self-tests ok (each forbidden word is flagged, the tier1-allow marker is honoured)"

# 1a. VbmRank/ imports Init (implicitly) and other VbmRank modules only: no Std, no Lean, no VbmRankProofs, no `prelude`.
bad_imports() { grep -HnE '^[[:space:]]*((public|meta|private)[[:space:]]+)*(import|prelude)\b' "$@" | grep -vE ':[0-9]+:(public[[:space:]]+)?import VbmRank(\.[A-Za-z0-9_]+)*[[:space:]]*$' || true; }
bad=$(bad_imports $(find VbmRank -name '*.lean') VbmRank.lean)
if [ -n "$bad" ]; then echo "tier1: VbmRank may import only VbmRank modules (Init is implicit):" >&2; echo "$bad" >&2; exit 1; fi
for imp in 'import Lean' 'import Std.Data.HashMap' 'import VbmRankProofs.Ledger' 'prelude' 'public import Lean.Data.Json' 'import VbmRankX'; do
  printf '%s\n' "$imp" > "$st"; [ -n "$(bad_imports "$st")" ] || { echo "tier1: the import scan does not flag: $imp" >&2; exit 1; }
done
printf 'import VbmRank.Types\npublic import VbmRank.Types\n' > "$st"; [ -z "$(bad_imports "$st")" ] || { echo "tier1: the import scan flags an allowed import" >&2; exit 1; }
echo "tier1: import scan: negative self-tests ok (each import outside Init and VbmRank is flagged)"

scripts/lint-pipefail.sh

# 2. Build, zero warnings
scripts/check-zero-warning.sh
lake build VbmRank VbmRankProofs LandLedger

# 2a. Lean gates
bg axiom-gate env LAND_LEAN_ROOT="$PWD" ../../.land/tool/bin/land-lean axiom --selftest
LAND_LEAN_ROOT="$PWD" ../../.land/tool/bin/land-lean trust
LAND_LEAN_ROOT="$PWD" ../../.land/tool/bin/land-lean recheck --selftest
LAND_LEAN_ROOT="$PWD" ../../.land/tool/bin/land-lean ledger --selftest

for g in $(sed -nE 's/^bg ([A-Za-z0-9_-]+) .*/\1/p' scripts/tier1.sh); do
  [ "$g" = tests ] && continue
  grep -qE "^$g " scripts/ran-gates.txt || { echo "tier1: the concurrent gate $g has no line in scripts/ran-gates.txt: its count is not required" >&2; exit 1; }
done

echo "tier1: ${#tests[@]} test scripts: ${tests[*]}"
bgwait
../../.land/tool/bin/ran-evidence check-dir "$bgdir" scripts/ran-gates.txt
echo "tier1: ok"
