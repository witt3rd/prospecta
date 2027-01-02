#!/usr/bin/env bash
# Compare review records to source names and pre-link evidence, never live settings.
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/.."
obj=${1:-native/build/libprospecta_engine.o}
work=$(mktemp -d)
trap 'rm -r -- "$work"' EXIT

# Reject duplicate, stale and unclassified units. The optional SDK may be absent.
awk -F ' *[|] *' '/^\| / && $2!="Directory" {
    if (NF!=7 || !$3 || !$4 || !$5 || !$6) exit 1
    n=split($3,a," "); for(i=1;i<=n;i++) print ($2=="." ? "" : $2 "/") a[i]
}' docs/ownership.md | sort >"$work/record"
git ls-files -- native prospecta scripts deploy Dockerfile docker-compose.yml .dockerignore pyproject.toml \
    sdk/python/prospecta_client sdk/python/check.sh sdk/python/generate.sh sdk/python/Generate.lean sdk/python/pyproject.toml | sort >"$work/tracked"
if [[ ! -d sdk/python ]]; then
    for list in record tracked; do
        grep -v '^sdk/python/' "$work/$list" >"$work/reduced"
        mv "$work/reduced" "$work/$list"
    done
fi
diff -u "$work/record" "$work/tracked"
awk -F ' *[|] *' '/^\| / && $2!="Directory" {print $6}' docs/ownership.md | while read -r path; do
    if [[ $path == sdk/python/* && ! -d sdk/python ]]; then continue; fi
    [[ -f $path ]] || { echo "missing ownership check: $path" >&2; exit 1; }
done

awk -F ' *[|] *' '/^\| Entry point /{active=1;next} /^$/{active=0}
    active && /^\| / {n=split($3,a," "); for(i=1;i<=n;i++) print a[i]}' docs/capabilities.md | sort >"$work/keys"
git grep -hoE '(getenv|env_or_default|parse_u32_env)\("[A-Z0-9_]+"' -- 'native/*.c' 'native/*.h' |
    cut -d '"' -f2 | sort -u >"$work/literals"
(cd spec && PATH="$(bash ../scripts/lean_bin.sh):$PATH" lake env lean --run ../tests/ProviderSettings.lean --inventory) >"$work/providers"
# Keep duplicates across sources: a restored handwritten role must fail the diff.
sort "$work/literals" "$work/providers" >"$work/reads"
diff -u "$work/keys" "$work/reads"

# Symbol presence alone can reflect unused objects. Require a compiled reference too.
nm --defined-only "$obj" >"$work/symbols"
objdump -r "$obj" >"$work/refs"
for sym in LeanJson_parseFast LeanJson_printBytes VbmDocstore_sha256 VbmLlm_OpenAI_Embeddings_Request_encode; do
    grep -Eq "_${sym}$" "$work/symbols" && grep -Eq "_${sym}([-+]|$)" "$work/refs" || {
        echo "review VBM call path: missing $sym definition or reference" >&2; exit 1;
    }
done
# An ABI-only call does not demonstrate adoption by either engine path.
awk '/^RELOCATION RECORDS FOR / {rerank=($0 ~ /Engine_Rerank_run/); fallback=($0 ~ /Engine_Expansion_pack/)}
     rerank && /_VbmRank_(splitBatches|packRev)/ {batch=1}
     rerank && /_VbmRank_Relative_cut/ {pool=1}
     fallback && /_VbmRank_Relative_cut/ {merge=1}
     END {exit !(batch && pool && merge)}' "$work/refs" || {
    echo 'missing VBM rerank batch, pool or fallback call'; exit 1;
}
if grep -Eq 'LeanJsonSimd|VbmSimd|vbm_simd' "$work/symbols" "$work/refs"; then
    echo 'SIMD symbols detected: update the capability review with path and performance evidence.'
else
    echo 'No explicit VBM SIMD symbols detected in the engine object.'
fi
echo "ownership: $(wc -l <"$work/tracked") files, $(wc -l <"$work/reads") distinct native setting names, VBM references checked"
