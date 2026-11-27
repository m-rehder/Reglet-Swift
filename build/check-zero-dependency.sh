#!/usr/bin/env bash
#
# Zero-dependency check against the machine-checkable statement
# build/zero-dependency.json.
#
# Checks:
#   1. The target list in the manifest matches the directories under Sources/.
#   2. Package.swift declares no external package or binary target dependency.
#   3. No bundled binary or font files lie under Sources/.
#
# Usage:  build/check-zero-dependency.sh
#
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
manifest="$root/build/zero-dependency.json"
status=0

if [ ! -f "$manifest" ]; then
  echo "ERROR: manifest missing: build/zero-dependency.json"
  exit 1
fi

declared="$(grep -oE '"Sources/[^"]+"' "$manifest" | tr -d '"' | sort || true)"
actual="$(cd "$root" && find Sources -mindepth 1 -maxdepth 1 -type d | sort)"

if [ "$declared" != "$actual" ]; then
  echo "ERROR: manifest and actual targets under Sources/ differ:"
  diff <(printf '%s\n' "$declared") <(printf '%s\n' "$actual") || true
  status=1
fi

# Package.swift must not reference any external package or binary target. The
# forbidden call patterns are read from the manifest so the statement and the
# check cannot drift apart.
while IFS= read -r pattern; do
  [ -z "$pattern" ] && continue
  if grep -nF "$pattern" "$root/Package.swift" >/dev/null 2>&1; then
    echo "ERROR: Package.swift contains a forbidden reference '${pattern}':"
    grep -nF "$pattern" "$root/Package.swift" || true
    status=1
  fi
done < <(grep -oE '"\.(package|binaryTarget)\(' "$manifest" | tr -d '"' || true)

bundled_files="$(cd "$root" && find Sources -type f \
  \( -iname '*.dll' -o -iname '*.so' -o -iname '*.dylib' -o -iname '*.a' -o -iname '*.lib' \
     -o -iname '*.ttf' -o -iname '*.otf' -o -iname '*.ttc' -o -iname '*.woff' -o -iname '*.woff2' \) \
  -print)"

if [ -n "$bundled_files" ]; then
  echo "ERROR: bundled binary/font file(s) under Sources/:"
  echo "$bundled_files"
  status=1
fi

if [ "$status" -eq 0 ]; then
  echo "Zero-Dependency OK (manifest build/zero-dependency.json respected)."
fi

exit "$status"
