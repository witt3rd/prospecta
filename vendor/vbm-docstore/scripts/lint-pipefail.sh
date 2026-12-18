#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
bad_re='\|[[:space:]]*(grep[[:space:]]+(-[A-Za-z]*[qm][A-Za-z0-9]*|--quiet|--max-count)([[:space:]]|=)|head([[:space:]]|$))'
scan() { grep -nE "$bad_re" "$@" | grep -v 'pipefail-ok' || true; }
t=$(mktemp); trap 'rm -f "$t"' EXIT
for bad in 'echo "$x" | grep -q foo' 'cmd | grep -qE x' 'cmd | head -1' 'cmd | grep -m1 x' 'a | grep --quiet x'; do
  printf '%s\n' "$bad" > "$t"; [ -n "$(scan "$t")" ] || { echo "lint-pipefail: self-test: did not flag: $bad" >&2; exit 1; }
done
for ok in 'grep -q foo <<<"$x"' 'cmd | grep foo >/dev/null' 'cmd | sed -n 1p' 'cmd | head -1 # pipefail-ok' 'x | grep -c y'; do
  printf '%s\n' "$ok" > "$t"; [ -z "$(scan "$t")" ] || { echo "lint-pipefail: self-test: flagged a good line: $ok" >&2; exit 1; }
done
files=$(ls scripts/*.sh 2>/dev/null | grep -v '^scripts/lint-pipefail.sh$' || true)
if [ -n "$files" ]; then
  hits=$(scan $files)
  [ -z "$hits" ] || { echo "tier1: pipefail-unsafe pipelines:" >&2; echo "$hits" >&2; exit 1; }
fi
echo "lint-pipefail: ok"
