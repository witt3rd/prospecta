#!/usr/bin/env bash
# Build libprospecta_core.so from pinned Lean ProspectaSpec.FFI.* modules + native C23 shim.
# Usage: bash scripts/build_core.sh [output_path]
# Default output: native/build/libprospecta_core.so
set -euo pipefail
export LC_ALL=C

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SPEC_DIR="${ROOT_DIR}/spec"
NATIVE_DIR="${ROOT_DIR}/native"
OUT_SO="${1:-${NATIVE_DIR}/build/libprospecta_core.so}"
OUT_DIR="$(dirname "${OUT_SO}")"

# Resolve pinned Lean toolchain even when invoked under mise shims without an active dir config.
_resolve_lean_bin() {
  local lean_cmd
  lean_cmd="$(command -v lean 2>/dev/null || true)"
  if [ -n "${lean_cmd}" ]; then
    local resolved
    resolved="$(readlink -f "${lean_cmd}" 2>/dev/null || echo "${lean_cmd}")"
    if [[ "${lean_cmd}" != *"/shims/"* ]] && [ "$(basename "${resolved}")" != "mise" ]; then
      return 0
    fi
  fi

  local lean_ver
  lean_ver="$(sed -n 's#^leanprover/lean4:v\?##p' "${ROOT_DIR}/spec/lean-toolchain" | tr -d '[:space:]')"
  local candidate
  for candidate in     "${HOME:-/home/dt}/.local/share/mise/installs/github-leanprover-lean4/${lean_ver}/bin"     "/home/dt/.local/share/mise/installs/github-leanprover-lean4/${lean_ver}/bin"     "${HOME:-/home/dt}/.elan/toolchains/leanprover--lean4---${lean_ver}/bin"; do
    if [ -x "${candidate}/lean" ] && [ -x "${candidate}/lake" ]; then
      export PATH="${candidate}:${PATH}"
      return 0
    fi
  done

  if command -v mise >/dev/null 2>&1; then
    local mise_dir
    mise_dir="$(mise where github:leanprover/lean4@${lean_ver} 2>/dev/null || true)"
    if [ -n "${mise_dir}" ] && [ -x "${mise_dir}/bin/lean" ]; then
      export PATH="${mise_dir}/bin:${PATH}"
      return 0
    fi
  fi
}

_resolve_lean_bin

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

EXTRA_C_FLAGS=()
if [ -d "${LEAN_INC}/clang" ] && [[ "${CC_BIN}" == "${LEAN_PREFIX}/"* ]]; then
  EXTRA_C_FLAGS+=(-isystem "${LEAN_INC}/clang")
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
# Only the transitive production imports of the embedding codec, never proofs.
C_FILES=("${ROOT_DIR}/vendor/vbm-memory/.lake/build/ir/VbmMemory/Scope.c"
         "${ROOT_DIR}/vendor/vbm-docstore/.lake/build/ir/VbmDocstore/"{Types,Delta}.c
         "${VBM_JSON_IR_DIR}/LeanJson/"{Policy,Value,Print,Grammar,Reference,Parse,Tape,PrintBytes}.c
         "${VBM_LLM_IR_DIR}/VbmLlm/"{Fault,Wire,OpenAI/Response,OpenAI/Request,OpenAI/Embeddings}.c)
if [ -f "${SPEC_DIR}/.lake/build/ir/ProspectaSpec.c" ]; then
  C_FILES+=("${SPEC_DIR}/.lake/build/ir/ProspectaSpec.c")
fi
while IFS= read -r c_file; do
  C_FILES+=("${c_file}")
# A prior differential run builds the checker executable in the same IR tree.
# Its entry point must not become part of either the CLI or the server.
done < <(find "${SPEC_DIR}/.lake/build/ir/ProspectaSpec" -name '*.c' ! -name 'CheckMain.c' | sort)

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
    "${CC_BIN}" -c -fPIC -O2 "${EXTRA_C_FLAGS[@]}" -isystem "${LEAN_INC}" -o "${obj}" "${c_file}" &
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

# Use the compiler's actual engine ABI, not a second list of Lean signatures.
awk '/^LEAN_EXPORT .* prospecta_lean_engine_[a-z_]+\(.*\);$/ {sub(/^LEAN_EXPORT /,"extern "); print}' \
  "${SPEC_DIR}/.lake/build/ir/ProspectaSpec/FFI/Engine.c" > "${OBJ_DIR}/engine_exports.h"

# Compile C23 native shim with strict warning flags
for shim in prospecta_core_shim json_view; do
  SHIM_OBJ="${OBJ_DIR}/${shim}.o"
  "${CC_BIN}" -c -std=c23 -fPIC -O2 -Wall -Wextra -Werror -Wpedantic "${EXTRA_C_FLAGS[@]}" -I"${NATIVE_DIR}" -isystem "${LEAN_INC}" -I"${OBJ_DIR}" -o "${SHIM_OBJ}" "${NATIVE_DIR}/${shim}.c"
  OBJS+=("${SHIM_OBJ}")
done

# Keep the exact same compiled core for native executables, without a DT_NEEDED
# on libleanshared (its bundled OpenSSL interposes on the host TLS stack).
"${CC_BIN}" -r -o "${OUT_SO%.so}.o" "${OBJS[@]}"

# Python and standalone FFI consumers still need the shared library.
"${CC_BIN}" -shared -fPIC   -Wl,-rpath,"${LEAN_LIB}"   -L"${LEAN_LIB}"   -lleanshared -lInit_shared   -lpthread -lm -ldl   -o "${OUT_SO}"   "${OBJS[@]}"

echo "built ${OUT_SO}"
