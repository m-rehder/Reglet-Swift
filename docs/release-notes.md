# Release notes

## 1.7.18

Fixes on top of 1.7.17; it still follows Reglet 1.7.17 (.NET).

### Security

- MCP server: a chain of symbolic links (`a → sub/x`, `sub → ../outside`) or a path spelled in different case could
  reach files outside the allowed roots. The path policy now resolves link chains as a whole (at most 40 links, also
  for loops) and compares paths with their spelling on disk.

### Fixed

- Linux: with swift-corelibs Foundation 6.0, PDF pages lost their images (the page resources stayed empty because
  ISO Latin-1 decoding returned nil); the content is now mapped to Latin-1 by hand.
- Linux: an embedded SVG whose base64 data decodes to nothing is refused as invalid.
- Bidi: a bracket forced to L or R by LRO/RLO is no longer paired (BD14/BD15), as in Reglet (.NET); all cases of the
  bidi character conformance test pass.

### CI

- Linux on Swift 6.0 with the zero-dependency check and the examples; the MCP server on Linux; a job that compares the
  output with the .NET reference and validates PDF/A-2b with veraPDF 1.30.4. The PDF/A tests use Liberation Sans on
  Linux.

## 1.7.17

The Swift port follows Reglet 1.7.17 (.NET): every change since 1.0.0 is ported, including the readers (DOCX, ODT,
PDF, HTML), comments and tracked changes, charts, barcodes, form fields, formulas, signatures, workbooks, East Asian
fonts with fallback fonts, TrueType collections and Word's table, line and widow rules. It builds and tests on macOS and Linux. See the
[.NET release notes](https://github.com/m-rehder/Reglet/blob/main/docs/release-notes.md) for the changes in detail.

## 1.0.0

First release: a 1:1-functional port of the .NET library Reglet to SwiftPM.

### Added

- **Model and facade:** format-neutral, immutable document model
  (`RegletCore`) with builders, primitives, blocks, sections, headers/footers,
  fields, tables, images, limits and XML sanitising; the `Reglet` facade
  (`DocumentWriter`, `DocumentReader`, `DocumentFormat`, `MailMerge`).
- **Writers:** DOCX (ECMA-376) and ODT (ODF 1.3) with an own ZIP/XML writer; PDF
  (ISO 32000-1) with an own syntax writer, layout engine and standard-14 fonts.
- **PDF depth:** TrueType embedding/subsetting, text shaping (GSUB/GPOS) and bidi
  (UAX #9), encryption (R6/AES-256 write, R2–R6 read), PDF/A-2b/3b and tagged
  PDF/PDF-UA structure.
- **Readers:** DOCX (O02), ODT (O03) and PDF text extraction (O04), including
  preservation (open+save byte-identical, body-unchanged patching, per-block carry-over).
- **Templates and mail merge:** file-based DOCX/ODT templates (`{{Name}}`, conditions,
  row repetition) and `MailMerge`; model-based PDF page templates (header/footer,
  watermark, frame).
- **Conversion:** DOCX↔ODT and PDF text → DOCX/ODT via the model, with a round-trip
  corpus gate.
- **Zero dependency:** Swift standard library and Foundation only; manifest
  `build/zero-dependency.json`.
- **Documentation and examples:** `README.md`, `ZERO-DEPENDENCY.md`,
  `CONTRIBUTING.md`, `SECURITY.md`, `docs/feature-matrix.md`, `docs/versioning.md`;
  runnable SPM executables under `examples/` (Minimal, Full, Samples).

### Gates

`swift build -c release` (warnings-free), `swift test`, `build/check-zero-dependency.sh`,
`build/run-examples.sh`, `build/run-benchmarks.sh`, `build/api-surface.sh` and
`build/cross-parity.sh` (against the .NET reference, skipped without `dotnet`).
