#!/usr/bin/env bash
# Exercise the production hook with a synthetic Git index. No repository changes.
set -euo pipefail
hook=$(realpath "$(dirname "$0")/../.land/land.d/post-rebase")
tmp=$(mktemp -d)
trap 'rm -r -- "$tmp"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "$tmp"
git init -q
mkdir -p native spec tui/src/db sdk/python
printf '%s\n' one two three four >native/host.c
git add native
LAND_BASE_REF=$(git write-tree); export LAND_BASE_REF
check() {
    local want=$1 got=0
    git add -u -- .
    "$hook" 2>"$tmp/log" || got=$?
    [[ $got == "$want" ]] || { printf 'expected %s, got %s\n' "$want" "$got" >&2; exit 1; }
    if [[ $want == 1 ]]; then grep -q '^A01:' "$tmp/log"; fi
}
# Even a net reduction must not mask new policy, help or dispatch in C.
for line in 'getenv("PROSPECTA_DREAM_GRANTS");' '"  PROSPECTA_DREAM_GRANTS  Help"' 'if (is_dream) apply();'; do
    printf '%s\n' "$line" >native/host.c
    check 1
done
printf 'one\n' >native/host.c
printf 'def config := "PROSPECTA_DREAM_GRANTS"\n' >spec/Config.lean
touch sdk/python/client.py
git add spec/Config.lean sdk/python/client.py
check 0
for path in 'native/new.h' 'elsewhere.c' 'test.py' 'tui/src/db/query.rs' $'native/odd\tname.c'; do
    printf 'new\n' >"$path"
    git add -- "$path"
    check 1
    rm -- "$path"
done
printf '\0binary' >native/host.c
check 1
rm native/host.c
check 0
if LAND_BASE_REF=missing "$hook" 2>/dev/null; then exit 1; fi
printf 'A01 boundary checks passed\n'
