#!/usr/bin/env bash
# Build the HTTP client of the standalone engine. No interpreter is required.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_BIN="${1:-${ROOT_DIR}/native/build/prospecta-serve}"
source "${ROOT_DIR}/scripts/build_engine.sh" "$(dirname "$OUT_BIN")/libprospecta_service_engine.o" service
OBJ_DIR="${OUT_DIR}/.serve_obj"
mkdir -p "$OBJ_DIR"

# Compile the host with its generated settings binding and static help.
bootstrap="$OBJ_DIR/prospecta_serve_main.c"
(cd "$ROOT_DIR/spec" && lake env lean --run ServiceHelp.lean "$NATIVE_DIR/prospecta_serve_main.c" \
    .lake/build/ir/ProspectaSpec/FFI/Engine.c) >"$bootstrap"
CFLAGS+=(-isystem "$(lean --print-prefix)/include")

SRCS=(
  "${NATIVE_DIR}/http_server.c"
  "${NATIVE_DIR}/ep_dream_feedback.c"
  "${NATIVE_DIR}/ep_banks.c"
  "${NATIVE_DIR}/ep_retain.c"
  "${NATIVE_DIR}/ep_lookup.c"
  "${NATIVE_DIR}/ep_parity.c"
  "$bootstrap"
)

OBJS=()
for src in "${SRCS[@]}"; do
  base="$(basename "${src}" .c)"
  obj="${OBJ_DIR}/${base}.o"
  "${CC_BIN}" -c "${CFLAGS[@]}" -o "${obj}" "${src}"
  OBJS+=("${obj}")
done

bash "${ROOT_DIR}/scripts/link_native.sh" "$CC_BIN" "$OUT_BIN" "$ENGINE_OBJ" "${OBJS[@]}"

if command -v strip >/dev/null 2>&1; then
  strip --strip-unneeded "${OUT_BIN}" 2>/dev/null || true
fi

echo "built ${OUT_BIN}"
