#!/usr/bin/env bash
# Link the generated core and minimal Lean runtime into the executable. Never
# use -L for the toolchain's parent lib dir: it also contains libssl/libcrypto.
set -euo pipefail
cc=$1 out=$2 core=$3
shift 3
lib="$(lean --print-prefix)/lib/lean"
"$cc" -o "$out" "$@" "$core" -Wl,--gc-sections,--exclude-libs,ALL \
  -Wl,--start-group "$lib"/lib{Init,Std,leancpp,leanrt,cadical}.a \
  "$lib"/../lib{c++,c++abi,uv,gmp}.a -Wl,--end-group \
  -lpq -lcurl -lpthread -lm -ldl
