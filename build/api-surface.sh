#!/usr/bin/env bash
#
# Phase 30 (E09): API surface freeze for version 1.0.
#
# Dumps the public API of the shipped targets and compares it against the
# frozen baseline build/api-surface.txt. Any drift fails unless the change is
# accepted deliberately:
#
#   build/api-surface.sh                          # verify
#   UPDATE_API_SURFACE=1 build/api-surface.sh     # accept the current surface
#
# Requires a release build (`swift build -c release`) and the Swift toolchain.
#
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

exec python3 "$root/build/api-surface.py"
