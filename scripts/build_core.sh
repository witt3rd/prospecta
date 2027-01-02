#!/usr/bin/env bash
# Usage: bash scripts/build_core.sh [--native] [output_path]
# Both modes build the hosted and service objects. Only the compatibility
# build (default) also links the stepped libprospecta_core.so.
set -euo pipefail
export LC_ALL=C

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SPEC_DIR="${ROOT_DIR}/spec"
NATIVE_DIR="${ROOT_DIR}/native"
native_only=false
if [[ ${1:-} == --native ]]; then native_only=true; shift; fi
OUT_SO="${1:-${NATIVE_DIR}/build/libprospecta_core.so}"
OUT_DIR="$(dirname "${OUT_SO}")"

LEAN_BIN="$(bash "${ROOT_DIR}/scripts/lean_bin.sh")"
export PATH="${LEAN_BIN}:${PATH}"

if ! command -v lean >/dev/null 2>&1; then
  echo "error: lean not found in PATH" >&2
  exit 1
fi
if ! command -v lake >/dev/null 2>&1; then
  echo "error: lake not found in PATH" >&2
  exit 1
fi

LEAN_PREFIX="$(lean --print-prefix)"
LEAN_INC="${LEAN_PREFIX}/include"
LEAN_LIB="${LEAN_PREFIX}/lib/lean"

# Prefer system C compiler over Lean's bundled bare clang (which lacks resource-dir headers unless -isystem include/clang is passed).
CC_BIN="${CC:-}"
if [ -z "${CC_BIN}" ]; then
  if [ -x /usr/bin/clang ]; then
    CC_BIN="/usr/bin/clang"
  elif [ -x /usr/bin/gcc ]; then
    CC_BIN="/usr/bin/gcc"
  elif command -v clang >/dev/null 2>&1; then
    CC_BIN="$(command -v clang)"
  elif command -v gcc >/dev/null 2>&1; then
    CC_BIN="$(command -v gcc)"
  elif command -v leanc >/dev/null 2>&1; then
    CC_BIN="$(command -v leanc)"
  else
    echo "error: no C compiler (clang/gcc/leanc) found in PATH" >&2
    exit 1
  fi
fi

# Let the final executable link discard unused generated functions and data,
# including the compatibility forwarders compiled with the host bindings.
CORE_FLAGS=(-std=c23 -fPIC -O2 -ffunction-sections -fdata-sections)
if [ -d "${LEAN_INC}/clang" ] && [[ "${CC_BIN}" == "${LEAN_PREFIX}/"* ]]; then
  CORE_FLAGS+=(-isystem "${LEAN_INC}/clang")
fi

# Build all ProspectaSpec.FFI.* modules currently present under spec/ProspectaSpec/FFI/.
FFI_MODULES=()
while IFS= read -r lean_file; do
  rel="${lean_file#${SPEC_DIR}/}"
  mod="${rel%.lean}"
  mod="${mod//\//.}"
  FFI_MODULES+=("${mod}")
done < <(find "${SPEC_DIR}/ProspectaSpec/FFI" -maxdepth 1 -name '*.lean' | sort)

if [ "${#FFI_MODULES[@]}" -eq 0 ]; then
  echo "error: no Lean FFI modules found under ${SPEC_DIR}/ProspectaSpec/FFI" >&2
  exit 1
fi

(
  cd "${SPEC_DIR}"
  lake build ProspectaSpec "${FFI_MODULES[@]}"
)

# Collect generated C files for ProspectaSpec (root + core + FFI modules) and vbm-json LeanJson.Compat
VBM_JSON_IR_DIR="${ROOT_DIR}/vendor/vbm-json/.lake/build/ir"
VBM_LLM_IR_DIR="${ROOT_DIR}/vendor/vbm-llm/.lake/build/ir"
# Link only the runtime leaves of the vendored libraries, not their proof suites.
C_FILES=("${ROOT_DIR}/vendor/vbm-rank/.lake/build/ir/VbmRank/"{Batch,Relative}.c
         "${ROOT_DIR}/vendor/vbm-memory/.lake/build/ir/VbmMemory/"{Scope,Authority,Privacy,Procedural}.c
         "${ROOT_DIR}/vendor/vbm-docstore/.lake/build/ir/VbmDocstore/"{Types,Delta,Store,Access}.c
         "${VBM_JSON_IR_DIR}/LeanJson/"{Policy,Value,Print,Grammar,Reference,Parse,Tape,PrintBytes}.c
         "${VBM_LLM_IR_DIR}/VbmLlm/"{Fault,Wire,OpenAI/Response,OpenAI/Request,OpenAI/Embeddings}.c)
# Lake still checks the proof barrel ProspectaSpec.lean and Scorecut.Proofs.
# Neither is a host entry point. Linking their initializers would pull in the
# proof-only VbmRankProofs imports even though all its terms erase.
while IFS= read -r c_file; do
  # Lake leaves generated C behind when a Lean module moves or is retired.
  rel="${c_file#${SPEC_DIR}/.lake/build/ir/}"
  [[ -f "$SPEC_DIR/${rel%.c}.lean" && $rel != ProspectaSpec/Scorecut/Proofs.c ]] || continue
  C_FILES+=("${c_file}")
done < <(find "${SPEC_DIR}/.lake/build/ir/ProspectaSpec" -name '*.c' | sort)

if [ -f "${VBM_JSON_IR_DIR}/LeanJson/Compat.c" ]; then
  C_FILES+=("${VBM_JSON_IR_DIR}/LeanJson/Compat.c")
fi
if [ -d "${VBM_JSON_IR_DIR}/LeanJson/Compat" ]; then
  while IFS= read -r c_file; do
    C_FILES+=("${c_file}")
  done < <(find "${VBM_JSON_IR_DIR}/LeanJson/Compat" -name '*.c' | sort)
fi

if [ "${#C_FILES[@]}" -eq 0 ]; then
  echo "error: no generated Lean C files found in ${SPEC_DIR}/.lake/build/ir/ProspectaSpec" >&2
  exit 1
fi

mkdir -p "${OUT_DIR}"
OBJ_DIR="${OUT_DIR}/.obj"
mkdir -p "${OBJ_DIR}"

JOBS="$(nproc 2>/dev/null || echo 4)"
if [ "${JOBS}" -gt 4 ]; then
  JOBS=4
fi

OBJS=()
PIDS=()
for c_file in "${C_FILES[@]}"; do
  if [[ "${c_file}" == "${VBM_JSON_IR_DIR}/"* ]]; then
    rel_c="vbm_json/${c_file#${VBM_JSON_IR_DIR}/}"
  elif [[ "${c_file}" == "${VBM_LLM_IR_DIR}/"* ]]; then
    rel_c="vbm_llm/${c_file#${VBM_LLM_IR_DIR}/}"
  elif [[ "${c_file}" == "${ROOT_DIR}/vendor/"* ]]; then
    rel_c="${c_file#${ROOT_DIR}/vendor/}"
  else
    rel_c="${c_file#${SPEC_DIR}/.lake/build/ir/}"
  fi
  obj_name="${rel_c//\//__}"
  obj="${OBJ_DIR}/${obj_name%.c}.o"
  OBJS+=("${obj}")
  if [ ! -f "${obj}" ] || [ "${c_file}" -nt "${obj}" ] || [ "${0}" -nt "${obj}" ]; then
    "${CC_BIN}" -c "${CORE_FLAGS[@]}" -isystem "${LEAN_INC}" -o "${obj}" "${c_file}" &
    PIDS+=("$!")
    if [ "${#PIDS[@]}" -ge "${JOBS}" ]; then
      for pid in "${PIDS[@]}"; do
        wait "${pid}"
      done
      PIDS=()
    fi
  fi
done
for pid in "${PIDS[@]}"; do
  wait "${pid}"
done

# Only modules from this build, never stale IR files from retired modules.
lean --run "$SPEC_DIR/ExportHeader.lean" --bindings "$OBJ_DIR/bindings.c" "$SPEC_DIR" "${FFI_MODULES[@]}" >"$OBJ_DIR/engine_exports.h"

# One Lean core, three host bindings. Select entry and receipt symbols. Compile
# against the declarations extracted above so mismatched signatures fail.
compile_adapter() {
  local source=$1 output=$2; shift 2
  "${CC_BIN}" -c "${CORE_FLAGS[@]}" -Wall -Wextra -Werror -Wpedantic \
    -I"${NATIVE_DIR}" -isystem "${LEAN_INC}" -I"${OBJ_DIR}" "$@" -o "$OBJ_DIR/$output.o" "$source"
}
compile_adapter "$NATIVE_DIR/json_view.c" json_view -include lean/lean.h -include "$OBJ_DIR/engine_exports.h"
OBJS+=("$OBJ_DIR/json_view.o")
for binding in hosted service; do
  compile_adapter "$OBJ_DIR/bindings.c" "$binding" "-Dprospecta_lean_engine_start=prospecta_lean_engine_start_$binding" \
    -Dprospecta_lean_engine_advance=prospecta_lean_engine_advance_hosted
done

# Native executables bind the process host and avoid libleanshared (OpenSSL interposition).
"${CC_BIN}" -r -o "${OUT_SO%.so}.o" "${OBJS[@]}" "$OBJ_DIR/hosted.o"
"${CC_BIN}" -r -o "${OUT_SO%.so}.service.o" "${OBJS[@]}" "$OBJ_DIR/service.o"
if $native_only; then exit 0; fi
compile_adapter "$OBJ_DIR/bindings.c" stepped
OBJS+=("$OBJ_DIR/stepped.o")

# Python and standalone FFI consumers still need the shared library.
"${CC_BIN}" -shared -fPIC   -Wl,-rpath,"${LEAN_LIB}"   -L"${LEAN_LIB}"   -lleanshared -lInit_shared   -lpthread -lm -ldl   -o "${OUT_SO}"   "${OBJS[@]}"

echo "built ${OUT_SO}"
