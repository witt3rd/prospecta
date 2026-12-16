#!/usr/bin/env bash
# Build the bare-metal prospecta-serve binary (zero Python runtime) against libprospecta_core.so,
# libpq, libcurl, pthread, and math.
# Usage: bash scripts/build_serve.sh [output_path]
# Default output: native/build/prospecta-serve
set -euo pipefail
export LC_ALL=C

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
NATIVE_DIR="${ROOT_DIR}/native"
OUT_BIN="${1:-${NATIVE_DIR}/build/prospecta-serve}"
OUT_DIR="$(dirname "${OUT_BIN}")"
CORE_SO="${PROSPECTA_CORE_SO:-${OUT_DIR}/libprospecta_core.so}"
OBJ_DIR="${OUT_DIR}/.serve_obj"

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

if [ ! -f "${CORE_SO}" ]; then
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

LEAN_RPATH_FLAGS=()
if command -v lean >/dev/null 2>&1; then
  LEAN_LIB="$(lean --print-prefix)/lib/lean"
  if [ -d "${LEAN_LIB}" ]; then
    LEAN_RPATH_FLAGS+=("-Wl,-rpath,${LEAN_LIB}")
  fi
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

SRCS=(
  "${NATIVE_DIR}/json_min.c"
  "${NATIVE_DIR}/pg_pool.c"
  "${NATIVE_DIR}/pg_migrate.c"
  "${NATIVE_DIR}/pg_migrate_post.c"
  "${NATIVE_DIR}/embed_client.c"
  "${NATIVE_DIR}/http_server.c"
  "${NATIVE_DIR}/ep_dream_feedback.c"
  "${NATIVE_DIR}/ep_retain_crypto.c"
  "${NATIVE_DIR}/ep_retain_db.c"
  "${NATIVE_DIR}/ep_banks.c"
  "${NATIVE_DIR}/ep_retain.c"
  "${NATIVE_DIR}/ep_lookup.c"
  "${NATIVE_DIR}/ep_parity.c"
  "${NATIVE_DIR}/prospecta_serve_main.c"
)

OBJS=()
for src in "${SRCS[@]}"; do
  base="$(basename "${src}" .c)"
  obj="${OBJ_DIR}/${base}.o"
  "${CC_BIN}" -c "${CFLAGS[@]}" -o "${obj}" "${src}"
  OBJS+=("${obj}")
done

CORE_DIR="$(cd "$(dirname "${CORE_SO}")" && pwd)"
CORE_BASE="$(basename "${CORE_SO}")"
CORE_LIB_NAME="${CORE_BASE#lib}"
CORE_LIB_NAME="${CORE_LIB_NAME%.so}"

"${CC_BIN}"   -O2   -Wl,-rpath,'$ORIGIN'   -Wl,-rpath,"${CORE_DIR}"   "${LEAN_RPATH_FLAGS[@]}"   -L"${CORE_DIR}"   -o "${OUT_BIN}"   "${OBJS[@]}"   -l"${CORE_LIB_NAME}"   -lpq   -lcurl   -lpthread   -lm   -ldl

if command -v strip >/dev/null 2>&1; then
  strip --strip-unneeded "${OUT_BIN}" 2>/dev/null || true
fi

echo "built ${OUT_BIN}"
