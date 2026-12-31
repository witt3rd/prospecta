#!/usr/bin/env bash
# Link the local Lean client separately so no filesystem command enters the server.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_BIN="${1:-${ROOT_DIR}/native/build/prospecta-cli}"
source "$ROOT_DIR/scripts/build_engine.sh" "$(dirname "$OUT_BIN")/libprospecta_engine.o"
OBJ_DIR="$OUT_DIR/.cli_obj"
mkdir -p "$OBJ_DIR"
(cd "$ROOT_DIR/spec" && lake build ProspectaCli)
client="$ROOT_DIR/spec/.lake/build/ir/ProspectaCli.c"
inc="$(lean --print-prefix)/include"
awk '/^LEAN_EXPORT lean_object\* (prospecta_cli_run\(.*\);|initialize_ProspectaSpec_ProspectaCli\(.*\) \{)$/ {
       sub(/^LEAN_EXPORT /,"extern "); sub(/ \{$/,";"); print
     }
     /^lean_object\* prospecta_cli_invoke\(.*\);$/ {print}' "$client" > "$OBJ_DIR/cli_exports.h"
client_flags=(-std=c23 -O2 -ffunction-sections -fdata-sections -I"$inc")
"$CC_BIN" "${client_flags[@]}" -c "$client" -o "$OBJ_DIR/client.o"
OBJS=("$OBJ_DIR/client.o")
for unit in Globals Bank Memory Database Backup Sweep Evaluate Import; do
  "$CC_BIN" "${client_flags[@]}" -c "${client%.c}/$unit.c" -o "$OBJ_DIR/$unit.o"
  OBJS+=("$OBJ_DIR/$unit.o")
done
bootstrap="$OBJ_DIR/prospecta_cli_main.c"
(cd "$ROOT_DIR/spec" && lake env lean --run CliBinding.lean "$NATIVE_DIR/prospecta_cli_main.c" "$client") >"$bootstrap"
for src in "$NATIVE_DIR/cli_http.c" "$NATIVE_DIR/cli_migrate.c" "$bootstrap"; do
  obj="$OBJ_DIR/$(basename "$src" .c).o"
  "$CC_BIN" -c "${CFLAGS[@]}" -isystem "$inc" -I"$OBJ_DIR" -o "$obj" "$src"
  OBJS+=("$obj")
done
bash "$ROOT_DIR/scripts/link_native.sh" "$CC_BIN" "$OUT_BIN" "$ENGINE_OBJ" "${OBJS[@]}"
if command -v strip >/dev/null 2>&1; then strip --strip-unneeded "$OUT_BIN"; fi
echo "built $OUT_BIN"
