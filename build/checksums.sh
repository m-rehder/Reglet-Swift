#!/usr/bin/env bash
#
# Phase 30 (L10): produces checksums for the release artifacts under
# artifacts/packages (a source archive and the release notes) and verifies them.
#
# Usage:  build/checksums.sh
#
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

if command -v sha256sum >/dev/null 2>&1; then
  hash() { sha256sum "$@"; }
  check() { sha256sum --check --quiet "$@"; }
elif command -v shasum >/dev/null 2>&1; then
  hash() { shasum -a 256 "$@"; }
  check() { shasum -a 256 --check --quiet "$@"; }
else
  echo "Neither sha256sum nor shasum found." >&2
  exit 1
fi

cd artifacts/packages
files=()
while IFS= read -r -d '' file; do
  files+=("${file#./}")
done < <(find . -maxdepth 1 -type f ! -name 'SHA256SUMS' ! -name 'RELEASE-NOTES.md' -print0)
if [ ${#files[@]} -eq 0 ]; then
  echo "No packages under artifacts/packages; run build/release.sh first." >&2
  exit 1
fi

hash "${files[@]}" > SHA256SUMS
check SHA256SUMS
echo "Checksums OK (${#files[@]} files, artifacts/packages/SHA256SUMS)."
