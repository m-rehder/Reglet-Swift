#!/usr/bin/env bash
#
# Phase 30 (V02): release process for the Swift package. Checks the changelog,
# builds, tests, runs the gates, produces a versioned source archive with the
# release notes and checksums.
#
# Usage:  build/release.sh X.Y.Z
#
set -euo pipefail

version="${1:-}"
if [ -z "$version" ]; then
  echo "Usage: build/release.sh X.Y.Z" >&2
  exit 1
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

if [ -n "$(git status --porcelain 2>/dev/null)" ]; then
  echo "WARNING: working tree is not clean; the release contains uncommitted changes." >&2
fi

echo "== Check changelog =="
build/release-notes.sh "$version" > /dev/null

echo "== Build and tests =="
swift build -c release
swift test

echo "== Gates =="
build/check-zero-dependency.sh
build/run-examples.sh
build/run-benchmarks.sh
build/api-surface.sh
build/cross-parity.sh

echo "== Package =="
rm -rf artifacts/packages
mkdir -p artifacts/packages
name="Reglet-$version"
git archive --format=tar.gz --prefix="$name/" -o "artifacts/packages/$name.tar.gz" HEAD
build/release-notes.sh "$version" > "artifacts/packages/RELEASE-NOTES.md"

echo "== Checksums (L10) =="
build/checksums.sh

echo "Release $version done (artifacts/packages)."
