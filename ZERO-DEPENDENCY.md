# Zero-dependency statement

Reglet (Swift) is built using nothing but the Swift standard library and Foundation. No
shipped target contains an external package dependency, a native library, a binary target or a
bundled font file. At runtime no Office programs, browsers or external processes are started.

## Shipped targets

- `Sources/RegletCore`
- `Sources/RegletXml`
- `Sources/RegletCrypto`
- `Sources/RegletFonts`
- `Sources/RegletOdt`
- `Sources/RegletDocx`
- `Sources/RegletPdf`
- `Sources/RegletImaging`
- `Sources/RegletHtml`
- `Sources/RegletMarkdown`
- `Sources/RegletRtf`
- `Sources/RegletDoc`
- `Sources/RegletCss`
- `Sources/RegletHyphenation`
- `Sources/RegletXlsx`
- `Sources/RegletOds`
- `Sources/RegletValidation`
- `Sources/Reglet` (facade)

`RegletHyphenation` and `RegletValidation` bundle text resources (TeX hyphenation patterns, the
ECMA-376 and ODF schemas), each under its `THIRD-PARTY-NOTICES.md`. The MCP server under
`apps/reglet-mcp` is a separate package with its own dependencies (the MCP Swift SDK) and is not
covered by this statement.

The internal targets `RegletXml` and `RegletCrypto` have no public product; they
provide the XML pull parser and the cryptographic primitives that the writers and readers need
(analogous to the .NET original, which relies only on the BCL).

## Machine-readable statement

The statement lives at a fixed location: `build/zero-dependency.json`. It lists the shipped
targets and forbids additional package/native references as well as bundled font files.

## Verification

`build/check-zero-dependency.sh` checks that the target list in the manifest matches the
directories under `Sources/`, that `Package.swift` declares no external package dependency,
and that no binary or font files lie under `Sources/`.

```
build/check-zero-dependency.sh
```

## Fonts

No font files are shipped. If a caller provides a TrueType file for Unicode, the license of
that file is the caller's sole responsibility. `FontFace` shows the embedding rights stored in
the file (OS/2 `fsType`); the PDF writer reports fonts that must not be embedded.
