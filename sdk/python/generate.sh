#!/usr/bin/env bash
# Maintainer only. Installation and use require neither Lake nor the source tree.
set -euo pipefail
cd "$(dirname "$0")/../../spec"
export PATH="$(bash ../scripts/lean_bin.sh):$PATH"
lake build ProspectaSpec.Engine.Routes >&2
lake env lean --run ../sdk/python/Generate.lean
