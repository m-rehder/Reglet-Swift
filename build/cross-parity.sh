#!/usr/bin/env bash
#
# Phase 30: cross-parity job. Writes the same document with the Swift port and
# with the .NET reference and compares the packages:
#   - DOCX/ODT: every XML/rels part must be byte-identical.
#   - PDF: the object graph must be structurally identical (normalised for the
#     DEFLATE byte streams, which differ because the Swift compressor is a
#     different implementation).
#
# The .NET side is optional: without `dotnet` or without the reference repository
# the job is skipped (exit 0) so CI on a machine without the reference stays green.
#
# Usage:  build/cross-parity.sh
# Environment:
#   REGLET_REFERENCE   path to the .NET repository
#                            (default: ../Reglet next to this repository)
#
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

reference="${REGLET_REFERENCE:-$(cd "$root/.." && pwd)/Reglet}"

if ! command -v dotnet >/dev/null 2>&1; then
  echo "Cross-parity skipped: dotnet is not installed."
  exit 0
fi

if ! command -v python3 >/dev/null 2>&1; then
  echo "Cross-parity skipped: python3 is not installed."
  exit 0
fi

if [ ! -f "$reference/Reglet.sln" ]; then
  echo "Cross-parity skipped: reference repository not found at $reference."
  echo "         Set REGLET_REFERENCE to override."
  exit 0
fi

work="$(mktemp -d)"
trap '[ -n "${KEEP_WORK:-}" ] && echo "work: $work" || rm -rf "$work"' EXIT

echo "== Swift output =="
swift build -c release
swift run -c release ParityWriter "$work/swift"

echo "== .NET reference output =="
mkdir -p "$work/ref"
# A throwaway project that references the reference libraries. The parity
# helper is copied verbatim (it uses the identical Reglet API). The path
# is substituted with Python so special characters in it cannot break the file.
REFERENCE="$reference" TEMPLATE="$root/tools/parity/P.csproj.template" OUTPUT="$work/ref/P.csproj" \
  python3 -c 'import os; p=open(os.environ["TEMPLATE"]).read(); open(os.environ["OUTPUT"],"w").write(p.replace("__REFERENCE__", os.environ["REFERENCE"]))'
cp "$root/tools/parity/DotNetReference.cs" "$work/ref/Program.cs"
(cd "$work/ref" && dotnet run -c Release -- "$work/ref/out") >/dev/null

echo "== Compare =="
python3 "$root/build/parity_compare.py" "$work/swift" "$work/ref/out"
