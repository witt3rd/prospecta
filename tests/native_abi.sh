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
# Independent consumer of the public C ABI. Fixed expectations, not a second
# call through the corresponding Lean export. Exercise ownership on errors too.
LD_BIND_NOW=1 ruby -EUTF-8 -rfiddle/import -rjson - "$lib" <<'RUBY'
# encoding: UTF-8
module Core
  extend Fiddle::Importer
  dlload ARGV.fetch(0)
  extern 'void prospecta_core_free(void*)'
  extern 'void* jmin_parse(const char*, size_t, void*)'
  extern 'void* jmin_serialize(void*)'
  extern 'void jmin_free(void*)'
  extern 'uint64_t prospecta_scorecut_estimate_tokens_len(uint64_t)'
  extern 'int32_t prospecta_scorecut_resolve_depth(int32_t,int32_t)'
  %w[pool_min_rel rel_cut split_batches].each { |f| extern "void* prospecta_scorecut_#{f}_json(const char*)" }
end
# Compare the actual compact serializer against independent escaping, including
# every control byte. Keep repeated keys in order and read the owned copy after
# freeing the view; a borrowed pointer or a truncated string is not a receipt.
text = (0..31).map(&:chr).join + "\"\\é雪"
wire = %Q({"k":"","k":#{JSON.generate(text)}})
root = Core.jmin_parse(wire, wire.bytesize, nil)
raise 'parse failed' if root.null?
copy = Core.jmin_serialize(root)
Core.jmin_free(root)
raise 'serialization failed' if copy.null?
begin
  raise 'incorrect JSON bytes' unless copy.to_s.b == wire.b
ensure
  Core.prospecta_core_free(copy)
end
def check(op, input, expected)
  ptr = Core.public_send("prospecta_scorecut_#{op}_json", input.is_a?(String) ? input : JSON.generate(input))
  raise "null #{op}" if ptr.null?
  begin
    reply = JSON.parse(ptr.to_s, symbolize_names: true)
    raise "wrong #{op} receipt: #{reply}" unless reply.slice(*expected.keys) == expected
  ensure
    Core.prospecta_core_free(ptr)
  end
end
raise unless [0,3,4,4000,4294967296].map { |n| Core.prospecta_scorecut_estimate_tokens_len(n) } == [1,1,2,1001,1073741825]
[[-1,-1,0],[-1,1,1],[0,1,0],[1,0,1],[99,-1,-1],[-1,-2,-1]].each do |a,b,result|
  raise unless Core.prospecta_scorecut_resolve_depth(a,b) == result
end
%w[pool_min_rel rel_cut split_batches].each { |op| check(op, '{', status: 'error') }
check(:pool_min_rel, {depth:'ultra'}, status:'error')
check(:pool_min_rel, {}, status:'ok', pool_min_rel:{num:3,den:20})
check(:pool_min_rel, {depth:'deep',cfg_explicit:{num:1,den:4}}, status:'ok', pool_min_rel:{num:1,den:20})
check(:pool_min_rel, {depth:nil,cfg_depth:'deep',cfg_explicit:{num:1,den:4}}, status:'ok', pool_min_rel:{num:1,den:4})
items = [100,20,15,14].map { |n| {id:n.to_s,score:{num:n,den:1}} }
check(:rel_cut, {rel:{num:15,den:100},items:items}, status:'ok', kept_ids:%w[100 20 15])
ties = [[3,20],[1,8],[1,1],[15,100]].each_with_index.map { |(n,d),i| {id:i.to_s,score:{num:n,den:d}} }
check(:rel_cut, {rel:{num:15,den:100},items:ties}, status:'ok', kept_ids:%w[0 2 3])
check(:rel_cut, {rel:{num:1,den:0},items:items}, status:'error')
check(:rel_cut, {rel:{num:0,den:1},items:items}, status:'ok', kept_ids:%w[100 20 15 14])
negative = [-2,-5].map { |n| {id:n.to_s,score:{num:n,den:1}} }
check(:rel_cut, {rel:{num:1,den:2},items:negative}, status:'ok', kept_ids:%w[-2 -5])
items = [400,400,4000,40].zip(%w[a 雪 c d]).map { |n,id| {id:id,char_len:n} }
check(:split_batches, {budget_tokens:202,items:items}, status:'ok', batches:[%w[a 雪],['c'],['d']])
check(:split_batches, {budget_tokens:0,items:[]}, status:'ok', batches:[])
RUBY
echo "ABI: $(wc -l <"$work/linked") compiled FFI declarations matched; drift, JSON and scorecut controls passed"
