#!/usr/bin/env bash
# Tier 1: the fast gate every landing must pass locally (target < 60 s):
# the Python suite without Postgres-backed tests (conftest.py skips them when PROSPECTA_TIER1=1).
export LC_ALL=C
set -euo pipefail
cd "$(dirname "$0")/.."
bash tests/native_boundary.sh
bash tests/native_service.sh
PROSPECTA_TIER1=1 uv run --extra dev python -m pytest -q -p no:cacheprovider
