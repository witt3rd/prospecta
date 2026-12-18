#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
bad() { echo "check-zero-warning: $*" >&2; exit 1; }
grep -q 'warningAsError, true' lakefile.lean || bad "lakefile.lean does not set warningAsError"
st=$(mktemp "${TMPDIR:-/tmp}/zero-warning.XXXXXX.lean"); trap 'rm -f "$st"' EXIT
printf 'def f (x : Nat) : Nat :=\n  let y := 1\n  2\n' > "$st"
rc=0; wout=$(lake env lean -DwarningAsError=true "$st" 2>&1) || rc=$?
[ "$rc" != 0 ] || bad "a build with a warning succeeds under warningAsError"
grep -q 'not explicitly referenced' <<<"$wout" || bad "failed (exit $rc) without warning diagnostic: $wout"
printf 'def f (x : Nat) : Nat := x\n' > "$st"
cout=$(lake env lean -DwarningAsError=true "$st" 2>&1) || bad "a clean file fails under warningAsError: $cout"
echo "tier1: zero-warning build: negative self-test ok"
echo "ran: zero-warning: 3 cases"
