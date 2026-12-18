#!/usr/bin/env bash
# Build the embeddable native engine, with no HTTP server, CLI or Python.
# Source this script to reuse the same toolchain and flags in a client build.
set -euo pipefail
export LC_ALL=C
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NATIVE_DIR="${ROOT_DIR}/native"
ENGINE_OBJ="${1:-${NATIVE_DIR}/build/libprospecta_engine.o}"
OUT_DIR="$(dirname "$ENGINE_OBJ")"
CORE_SO="${PROSPECTA_CORE_SO:-${OUT_DIR}/libprospecta_core.so}"
OBJ_DIR="${OUT_DIR}/.engine_obj"

# Resolve pinned Lean toolchain so rpath includes Lean runtime libs when invoked outside mise shell.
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
    if [ -x "${candidate}/lean" ]; then
      export PATH="${candidate}:${PATH}"
      return 0
    fi
  done
}

_resolve_lean_bin

if [ ! -f "${CORE_SO%.so}.o" ]; then
  bash "${ROOT_DIR}/scripts/build_core.sh" "${CORE_SO}"
fi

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
  else
    echo "error: no C compiler (clang/gcc) found in PATH" >&2
    exit 1
  fi
fi

LIBPQ_CFLAGS=()
if [ -d /usr/include/postgresql ] && [ ! -f /usr/include/libpq-fe.h ]; then
  LIBPQ_CFLAGS+=(-I/usr/include/postgresql)
elif command -v pg_config >/dev/null 2>&1; then
  PG_INC="$(pg_config --includedir)"
  if [ -n "${PG_INC}" ] && [ "${PG_INC}" != "/usr/include" ]; then
    LIBPQ_CFLAGS+=(-I"${PG_INC}")
  fi
fi

CURL_CFLAGS=()
if command -v curl-config >/dev/null 2>&1; then
  read -r -a CURL_CFLAGS <<< "$(curl-config --cflags || true)"
fi


mkdir -p "${OUT_DIR}" "${OBJ_DIR}"

CFLAGS=(
  -std=c23
  -O2
  -Wall
  -Wextra
  -Werror
  -Wpedantic
  -I"${NATIVE_DIR}"
  "${LIBPQ_CFLAGS[@]}"
  "${CURL_CFLAGS[@]}"
)

ENGINE_PARTS=()
for unit in json_min pg_pool embed_client engine; do
  "${CC_BIN}" -c "${CFLAGS[@]}" -o "${OBJ_DIR}/${unit}.o" "${NATIVE_DIR}/${unit}.c"
  ENGINE_PARTS+=("${OBJ_DIR}/${unit}.o")
done
"${CC_BIN}" -r -o "$ENGINE_OBJ" "${CORE_SO%.so}.o" "${ENGINE_PARTS[@]}"
echo "built ${ENGINE_OBJ}"
