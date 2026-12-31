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

LEAN_BIN="$(bash "${ROOT_DIR}/scripts/lean_bin.sh")"
export PATH="${LEAN_BIN}:${PATH}"

case ${2:-process} in
  process) CORE_OBJ="${CORE_SO%.so}.o" ;;
  service) CORE_OBJ="${CORE_SO%.so}.service.o" ;;
  *) echo 'unknown engine binding' >&2; exit 2 ;;
esac
# The private dispatch tags and their generated cases must come from the
# same Engine module. Never reuse bindings from before a tag edit.
if [[ ! -f $CORE_OBJ || $ROOT_DIR/VERSION -nt $CORE_OBJ || $ROOT_DIR/spec/lean-toolchain -nt $CORE_OBJ ||
      $ROOT_DIR/spec/ExportHeader.lean -nt $CORE_OBJ || $ROOT_DIR/spec/ProspectaSpec/FFI/Engine.lean -nt $CORE_OBJ ||
      $ROOT_DIR/spec/.lake/build/ir/ProspectaSpec/FFI/Engine.c -nt $CORE_OBJ ]]; then
  bash "${ROOT_DIR}/scripts/build_core.sh" --native "${CORE_SO}"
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
  -ffunction-sections -fdata-sections
  -O2
  -Wall
  -Wextra
  -Werror
  -Wpedantic
  -I"${NATIVE_DIR}"
  "${LIBPQ_CFLAGS[@]}"
  "${CURL_CFLAGS[@]}"
)

# Generate only ABI marshalling data/code. The shared core has no curl dependency;
# the native host links the borrowed-record adapter beside its constructor.
(cd "$ROOT_DIR/spec" && lake env lean --run FactoryBinding.lean \
  .lake/build/ir/ProspectaSpec/FFI/Embeddings.c) >"$OBJ_DIR/factory.c"
(cd "$ROOT_DIR/spec" && lake env lean --run EngineBinding.lean "$NATIVE_DIR/engine.c" \
  .lake/build/ir/ProspectaSpec/FFI/Engine.c) >"$OBJ_DIR/engine.c"
"$CC_BIN" -c "${CFLAGS[@]}" -isystem "$(lean --print-prefix)/include" \
  -o "$OBJ_DIR/factory.o" "$OBJ_DIR/factory.c"
"$CC_BIN" -c "${CFLAGS[@]}" -isystem "$(lean --print-prefix)/include" \
  -o "$OBJ_DIR/engine.o" "$OBJ_DIR/engine.c"
ENGINE_PARTS=("$OBJ_DIR/factory.o" "$OBJ_DIR/engine.o")
for unit in json_min pg_pool pg_migrate embed_client ep_retain_crypto; do
  "${CC_BIN}" -c "${CFLAGS[@]}" -o "${OBJ_DIR}/${unit}.o" "${NATIVE_DIR}/${unit}.c"
  ENGINE_PARTS+=("${OBJ_DIR}/${unit}.o")
done
"${CC_BIN}" -r -o "$ENGINE_OBJ" "$CORE_OBJ" "${ENGINE_PARTS[@]}"
echo "built ${ENGINE_OBJ}"
