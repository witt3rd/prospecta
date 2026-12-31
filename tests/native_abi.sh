#!/usr/bin/env bash
# Compare the generator with the actual exported ELF surface, not a fixed count.
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/.."
export PATH="$(bash scripts/lean_bin.sh):$PATH"
lib=${PROSPECTA_CORE_SO:-$PWD/native/build/libprospecta_core.so}
work=$(mktemp -d)
trap 'rm -r -- "$work"' EXIT
mods=()
for f in spec/ProspectaSpec/FFI/*.lean; do
    name=${f##*/}
    mods+=("ProspectaSpec.FFI.${name%.lean}")
    # Codec-only modules must stay internal; every other module has a C boundary.
    case $name in
        Codec.lean|Extensions.lean|EpochSkeletal.lean|GhostProbe.lean)
            if grep -q '^@\[export ' "$f"; then echo "unexpected export: $name" >&2; exit 1; fi ;;
        *) grep -q '^@\[export ' "$f" || { echo "missing export: $name" >&2; exit 1; } ;;
    esac
done
lean --run spec/ExportHeader.lean spec "${mods[@]}" >"$work/header"
awk '{split($3, parts, "\\("); print parts[1]}' "$work/header" | sort >"$work/declared"
nm -D --defined-only "$lib" | awk '$3 ~ /^(prospecta_lean_|initialize_ProspectaSpec_ProspectaSpec_FFI_)/ {print $3}' |
    sort >"$work/linked"
diff -u "$work/declared" "$work/linked"

# Check the compatibility header against the actual library, not a minimum
# count that treats intentional retirement as lost coverage.
grep -oE '^[[:alpha:]][^(]*prospecta_[[:alnum:]_]+\(' native/prospecta_core.h |
    grep -oE 'prospecta_[[:alnum:]_]+' | sort -u >"$work/public"
nm -D --defined-only "$lib" | awk '{print $3}' | sort -u >"$work/exports"
comm -23 "$work/public" "$work/exports" >"$work/missing-public"
if [[ -s $work/missing-public ]]; then
    echo 'missing public ABI symbols:' >&2
    head "$work/missing-public" >&2
    exit 1
fi
if grep -E '^extern .*(prospecta_lean_|initialize_ProspectaSpec_ProspectaSpec_FFI_)' native/*.[ch]; then exit 1; fi

# An exported symbol need not be initialized. Follow the calls emitted by
# Lake, not source import text, and check the one root invoked by the shim.
units=()
for file in spec/.lake/build/ir/ProspectaSpec/*/*.c; do
    rel=${file#spec/.lake/build/ir/}
    if [[ -f spec/${rel%.c}.lean ]]; then units+=("$file"); fi
done
awk '
FNR==1 {parent=""}
/^LEAN_EXPORT lean_object\* initialize_ProspectaSpec_.*\) \{$/ {split($3,s,"\\("); parent=s[1]}
/^res = initialize_ProspectaSpec_/ && parent!="" {split($3,s,"\\("); print parent, s[1]}
' "${units[@]}" >"$work/edges"
check_root() {
    awk -v root="$1" '
        NR==FNR {if ($1 ~ /^initialize_/) required[$1]=1; next}
        {edge[$1,$2]=1}
        END {
            seen[root]=1
            do {
                n=length(seen)
                for (pair in edge) {
                    split(pair,s,SUBSEP)
                    if (s[1] in seen) seen[s[2]]=1
                }
            } while (length(seen)>n)
            for (module in required) if (!(module in seen)) {print "unreachable initializer: " module; bad=1}
            exit bad
        }' "$work/declared" "$work/edges"
}
root=$(awk '/^ +initialize_ProspectaSpec_ProspectaSpec_FFI_/ {sub(/,$/,"",$1);print $1}' native/prospecta_core_shim.c)
check_root "$root"
if check_root initialize_ProspectaSpec_ProspectaSpec_FFI_Runtime >"$work/missing"; then exit 1; fi
grep -q 'unreachable initializer' "$work/missing"

# Seed faults in a scratch copy. Neither missing nor ambiguous declarations
# may pass, even if a stale shared library still exports the expected name.
unit=ProspectaSpec/FFI/Runtime
mkdir -p "$work/ProspectaSpec/FFI" "$work/.lake/build/ir/ProspectaSpec/FFI"
cp "spec/$unit.lean" "$work/$unit.lean"
ir="spec/.lake/build/ir/$unit.c"
copy="$work/.lake/build/ir/$unit.c"
check() { lean --run spec/ExportHeader.lean "$work" ProspectaSpec.FFI.Runtime; }
cp "$ir" "$copy"
check >"$work/control"
grep -q 'prospecta_lean_ping(' "$work/control"
grep -v '^LEAN_EXPORT .* prospecta_lean_ping(.*);$' "$ir" >"$copy"
if check >"$work/out" 2>&1; then exit 1; fi
grep -q 'source/compiler export mismatch' "$work/out"
cp "$ir" "$copy"
grep '^LEAN_EXPORT .* prospecta_lean_ping(.*);$' "$ir" >>"$copy"
if check >"$work/out" 2>&1; then exit 1; fi
grep -q 'duplicate compiler declaration' "$work/out"
echo "ABI: $(wc -l <"$work/linked") compiled FFI declarations matched; drift controls passed"
