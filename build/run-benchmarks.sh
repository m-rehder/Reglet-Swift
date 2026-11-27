#!/usr/bin/env bash
#
# Phase 30 (analogue of the .NET phase U): performance/memory sanity. Builds the
# package in release and runs the benchmark scenarios, comparing them against the
# thresholds in build/benchmarks.txt. An exceedance aborts with exit code 1.
#
# Usage:  build/run-benchmarks.sh
#
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

swift build -c release
swift run -c release Benchmarks
