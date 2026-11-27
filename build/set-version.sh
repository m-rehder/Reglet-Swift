#!/usr/bin/env bash
#
# Phase 30 (V03): sets the version in the changelog section header. The Swift
# package itself carries no version field; the release version is the Git tag
# (`vX.Y.Z`) and the changelog section. Accepts SemVer (MAJOR.MINOR.PATCH with an
# optional suffix).
#
# Usage:  build/set-version.sh X.Y.Z
#
set -euo pipefail

version="${1:-}"
if [ -z "$version" ]; then
  echo "Usage: build/set-version.sh X.Y.Z" >&2
  exit 1
fi

if ! printf '%s' "$version" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$'; then
  echo "ERROR: '$version' is not a valid SemVer version." >&2
  exit 1
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

notes="docs/release-notes.md"
if ! grep -qxF "## Unreleased" "$notes"; then
  echo "ERROR: no '## Unreleased' section in $notes; nothing to rename." >&2
  exit 1
fi
if grep -qxF "## $version" "$notes"; then
  echo "ERROR: a '## $version' section already exists in $notes." >&2
  exit 1
fi

perl -0pi -e 's{^## Unreleased$}{## '"$version"'}m' "$notes"

echo "Version set to $version ($notes)."
