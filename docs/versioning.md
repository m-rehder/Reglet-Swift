# Versioning and changelog

## Scheme

Reglet (Swift) follows **SemVer** (`MAJOR.MINOR.PATCH`):

- **MAJOR** for incompatible changes of the public API.
- **MINOR** for backward-compatible features.
- **PATCH** for backward-compatible fixes.

Pre-release versions carry a suffix (`1.0.0-rc.1`).

## Maintaining the version

The package version is derived from the Git tag of the release (`v1.0.0`). A SwiftPM consumer
pins it via the dependency requirement. `build/set-version.sh X.Y.Z` renames the `## Unreleased`
changelog section to the release version.

## API freeze (E09)

The public API surface of the shipped targets is frozen in `build/api-surface.txt` (775 symbols
at version 1.0). `build/api-surface.sh` dumps the current surface with
`swift-symbolgraph-extract` and diffs it against the baseline; any drift fails. A deliberate
API change is accepted with `UPDATE_API_SURFACE=1 build/api-surface.sh` after review.

## Changelog

The changelog lives in [release-notes.md](release-notes.md). During development changes are
collected under `## Unreleased`; at release the section is renamed to `## X.Y.Z`.

## Release process

1. `build/set-version.sh X.Y.Z` renames the `## Unreleased` changelog section to `## X.Y.Z`.
2. `build/release.sh X.Y.Z` builds, tests, runs all gates
   (`check-zero-dependency`, `run-examples`, `run-benchmarks`, `api-surface`, `cross-parity`),
   produces a versioned source archive and the release notes, and writes
   `artifacts/packages/SHA256SUMS` (`build/checksums.sh`).
3. Tag `vX.Y.Z` and push; the release workflow runs `build/release.sh` and publishes the
   release with the archive and checksums.

## Zero-dependency audit

Every release confirms the zero-dependency statement via
`build/check-zero-dependency.sh`; it must be green.
