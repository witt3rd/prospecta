#!/usr/bin/env bash
# One toolchain for Lake, generated C, native linking and differential clients.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root/spec"
version=$(tr -d '[:space:]' < lean-toolchain)
version=${version##*:}
version=${version#v}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1

check() {
  local bin=$1 prefix
  [[ -x $bin/lean && -x $bin/lake ]] || return 1
  [[ $("$bin/lean" --version 2>/dev/null) == "Lean (version $version,"* ]] || return 1
  prefix=$("$bin/lean" --print-prefix 2>/dev/null) || return 1
  [[ -x $prefix/bin/lean && -x $prefix/bin/lake ]] || return 1
  printf '%s/bin\n' "$prefix"
}

for bin in "${MISE_DATA_DIR:-$HOME/.local/share/mise}/installs/github-leanprover-lean4/$version/bin" \
           "${ELAN_HOME:-$HOME/.elan}/toolchains/leanprover--lean4---v$version/bin" \
           "${ELAN_HOME:-$HOME/.elan}/toolchains/leanprover--lean4---$version/bin"; do
  if check "$bin"; then exit 0; fi
done
if command -v lean >/dev/null && check "$(dirname "$(command -v lean)")"; then exit 0; fi
if command -v mise >/dev/null; then
  dir=$(mise where "github:leanprover/lean4@$version" 2>/dev/null || true)
  if [[ -n $dir ]] && check "$dir/bin"; then exit 0; fi
fi
echo "error: spec/lean-toolchain requires Lean $version and its matching Lake" >&2
exit 1
