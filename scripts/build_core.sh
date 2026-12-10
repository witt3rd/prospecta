#!/usr/bin/env bash
# Build libprospecta_core.so from Lean 4.35 ProspectaSpec.FFI.* modules + native C23 shim.
# Usage: bash scripts/build_core.sh [output_path]
# Default output: native/build/libprospecta_core.so
set -euo pipefail
export LC_ALL=C

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SPEC_DIR="${ROOT_DIR}/spec"
NATIVE_DIR="${ROOT_DIR}/native"
OUT_SO="${1:-${NATIVE_DIR}/build/libprospecta_core.so}"
OUT_DIR="$(dirname "${OUT_SO}")"

# Resolve system C compiler BEFORE adding Lean's bin dir (which bundles a freestanding clang).
CC_BIN="${CC:-}"
if [ -z "${CC_BIN}" ]; then
  if command -v clang >/dev/null 2>&1; then
    CC_BIN="$(command -v clang)"
  elif command -v gcc >/dev/null 2>&1; then
    CC_BIN="$(command -v gcc)"
  elif [ -x /usr/bin/clang ]; then
    CC_BIN="/usr/bin/clang"
  elif [ -x /usr/bin/gcc ]; then
    CC_BIN="/usr/bin/gcc"
  else
    echo "error: no C compiler (clang/gcc) found in PATH" >&2
    exit 1
  fi
fi

# Resolve Lean 4.35 toolchain: bypass mise shims when no mise version is active in cwd/env.
_is_real_lean() {
  local p="$1"
  [ -x "${p}" ] || return 1
  case "${p}" in
    */shims/*) return 1 ;;
  esac
  local resolved
  resolved="$(readlink -f "${p}" 2>/dev/null || echo "${p}")"
  [ "$(basename "${resolved}")" != "mise" ] || return 1
  "${p}" --version >/dev/null 2>&1
}

LEAN_CUR="$(command -v lean 2>/dev/null || true)"
if [ -z "${LEAN_CUR}" ] || ! _is_real_lean "${LEAN_CUR}"; then
  for cand in     "${HOME}/.local/share/mise/installs/github-leanprover-lean4/4.35.0/bin"     "/home/dt/.local/share/mise/installs/github-leanprover-lean4/4.35.0/bin"     "${HOME}/.elan/toolchains/leanprover--lean4---4.35.0/bin"; do
    if [ -x "${cand}/lean" ] && [ -x "${cand}/lake" ]; then
      export PATH="${cand}:${PATH}"
      break
    fi
  done
fi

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
  lake build "${FFI_MODULES[@]}"
)

# Collect generated C files for ProspectaSpec (core + FFI modules)
C_FILES=()
while IFS= read -r c_file; do
  C_FILES+=("${c_file}")
done < <(find "${SPEC_DIR}/.lake/build/ir/ProspectaSpec" -name '*.c' | sort)

if [ "${#C_FILES[@]}" -eq 0 ]; then
  echo "error: no generated Lean C files found in ${SPEC_DIR}/.lake/build/ir/ProspectaSpec" >&2
  exit 1
fi

mkdir -p "${OUT_DIR}"
OBJ_DIR="$(mktemp -d)"
trap 'rm -rf "${OBJ_DIR}"' EXIT

OBJS=()
idx=0
for c_file in "${C_FILES[@]}"; do
  obj="${OBJ_DIR}/lean_${idx}.o"
  "${CC_BIN}" -c -fPIC -O2 -isystem "${LEAN_INC}" -o "${obj}" "${c_file}"
  OBJS+=("${obj}")
  idx=$((idx + 1))
done

# Compile C23 native shim with strict warning flags
SHIM_OBJ="${OBJ_DIR}/prospecta_core_shim.o"
"${CC_BIN}" -c -std=c23 -fPIC -O2 -Wall -Wextra -Werror -Wpedantic   -I"${NATIVE_DIR}" -isystem "${LEAN_INC}"   -o "${SHIM_OBJ}" "${NATIVE_DIR}/prospecta_core_shim.c"
OBJS+=("${SHIM_OBJ}")

# Link shared library against Lean runtime shared libraries with rpath
"${CC_BIN}" -shared -fPIC   -Wl,-rpath,"${LEAN_LIB}"   -L"${LEAN_LIB}"   -lleanshared -lInit_shared   -lpthread -lm -ldl   -o "${OUT_SO}"   "${OBJS[@]}"

echo "built ${OUT_SO}"
