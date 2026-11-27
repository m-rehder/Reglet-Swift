# Feature matrix version 1 (Swift)

This matrix documents how each public feature is implemented in the three formats of the
**Swift** port. It mirrors the matrix of the .NET original
(`Reglet/docs/feature-matrix.md`), which remains the binding reference; the Swift port is
verified against it by byte/object-graph parity tests.

Legend:
- **supported** – the feature is mapped directly in the respective format.
- **approximated** – the feature is mapped in spirit, but not exactly.
- **unsupported** – the feature is not mapped (produces a warning or error depending on the
  option, see [Fallback behavior](#fallback-behavior)).

## Document and pages

| Feature | DOCX | ODT | PDF |
| --- | --- | --- | --- |
| Metadata (title, author, subject, keywords) | supported | supported | supported |
| Language (`language`) | supported | supported | supported |
| Creation time (`created`) | supported | supported | supported |
| Custom properties | supported | supported | unsupported |
| Content statistics (`PortableDocument.statistics()`, AE02) | supported | supported | supported |
| Write progress (`WriteOptions.progress`, AE01) | supported | supported | supported |
| Write protection (`w:documentProtection`, AD03) | supported | unsupported | unsupported |
| Encryption (PDF standard security handler, AD02) | unsupported | unsupported | supported (writes R6/AES-256, reads R2–R6; `PdfWriteOptions.encryption`/`PdfReadOptions.password`) |
| Paper size (A4/Letter/A3/A5/Legal, arbitrary) | supported | supported | supported |
| Orientation portrait/landscape | supported | supported | supported |
| Page margins | supported | supported | supported |
| Several sections with their own layout | supported | supported | supported |
| Header/footer with page number | supported | supported | supported |
| Header/footer: first/even pages | supported | unsupported (reported) | supported |
| Starting page number per section | supported | unsupported (reported) | supported |
| Headings, lists, tables in the header/footer | supported | supported | supported (artifacts; a band may take at most a third of the page) |
| Images in the header/footer | supported | supported | supported |
| Header/footer position (0.5 in from the sheet edge) | supported | supported | supported |
| Page breaks in the header/footer | unsupported | unsupported | unsupported |

## Text structure

| Feature | DOCX | ODT | PDF |
| --- | --- | --- | --- |
| Paragraphs | supported | supported | supported |
| Headings 1–6 | supported | supported | approximated (bold + size, no outline level) |
| Heading not alone at the end of a page | supported | supported | supported |
| Alignment left/center/right | supported | supported | supported |
| Justification | supported | supported | supported (paragraphs; cell content stays left) |
| Paragraph spacing before/after | supported | supported (via automatic styles) | supported |
| Indents (left/right/first line) | supported | supported (via automatic styles) | supported |
| Bold, italic | supported | supported | supported (standard fonts with real variants; embedded fonts with real variants from `FontCollection`, missing variants synthetic) |
| Underline | supported | supported | supported (line 0.1 em below the baseline) |
| Underline style and color | supported | supported | approximated (single/double/dotted/dashed; wave is drawn solid) |
| Strikethrough (single/double) | supported | supported | supported |
| Superscript/subscript (`baseline`) | supported | supported | approximated (baseline shift; no automatic reduction) |
| Casing (`allCaps`/`smallCaps`) | supported | supported | approximated (SmallCaps reduced to 80 %) |
| Character background/highlight | supported (as shading) | supported | supported |
| Kerning | supported (threshold) | supported | approximated (shaping of embedded fonts; standard fonts without kerning) |
| Character spacing | supported | supported | supported (`Tc`) |
| Horizontal scaling | supported | supported | supported (`Tz`) |
| Baseline shift (`position`) | supported | supported | supported |
| Line spacing (multiple/atLeast/exact) | supported | supported | supported |
| Paragraph borders | supported | supported | supported (individual lines) |
| Paragraph shading | supported | supported | supported |
| `keepNext`/`keepTogether`/`pageBreakBefore` | supported | supported | approximated (page break and keep-together; `keepNext` as with headings) |
| Tab stops (position/alignment/leader) | supported | supported | supported (left/right/center/decimal, leaders) |
| Paragraph direction RTL | supported (`w:bidi`) | supported (`writing-mode`) | approximated (base direction from the content per UAX #9) |
| Text columns | supported | supported | supported (2–12 columns) |
| Column break | supported | supported | supported |
| Font family | supported | supported | approximated (standard or embedded font) |
| Font size, color | supported | supported | supported |
| Page number field in the document text | supported | supported | supported |
| Total page count/date field | supported | supported | supported (total page count via an extra layout pass) |
| Hyperlinks | supported (external relationship; `#bookmark` as `w:anchor`) | supported (`text:a`) | supported (`/Annots` `/Link`: `/URI` action as 7-bit ASCII, `#bookmark` as a named destination) |
| Bookmarks / PDF outline | supported (`w:bookmarkStart`) | supported (`text:bookmark`) | supported (`/Outlines`, named destinations) |
| Table of contents | supported (`TOC` field) | supported (`text:table-of-content`) | supported (dot leaders, right-aligned page numbers from a layout pass, entries link to their heading) |
| Footnotes and endnotes | supported (`w:footnote`/`w:endnote`) | supported (`text:note`) | supported (footnotes at the page end, endnotes at the document end) |

## Lists and tables

| Feature | DOCX | ODT | PDF |
| --- | --- | --- | --- |
| Bullet and numbered lists (start value and number format configurable) | supported | supported | supported |
| Lists: color/format per level | supported (AJ04, the color and the weight of the number) | supported (AJ04, the color and the weight of the number) | supported (AJ04, the color and the weight of the number) |
| Lists: one definition continues across separate lists (OF-B02) | supported (one `w:numId` per definition) | supported (`xml:id` + `text:continue-list`) | supported (counter per definition and level) |
| List nesting (several levels) | supported | supported | supported (36 pt indent and bullet •/◦/▪ per level; WinAnsi standard fonts keep •) |
| Tables: rows, cells, header rows | supported | supported | supported (leading header rows repeat on continuation pages as artifacts) |
| Tables: lists, images and nested tables in cells | supported | supported | supported (lists as marked lines; images scaled to the cell; a nested table taller than a page or nested deeper than four levels is drawn as text, warning) |
| Tables: column widths | supported | supported | supported |
| Tables: cell alignment | supported | supported | supported |
| Tables: borders (0.5 pt, outer and inner) | supported | supported | supported |
| Tables: cell spacing (fixed default, see units) | supported | supported | supported |
| Tables: column span (`columnSpan`) | supported | supported | supported |
| Tables: row span (`rowSpan`) | supported (`w:vMerge`) | supported (`table:number-rows-spanned`) | supported (continuation cells) |
| Tables: row height | supported | supported | supported |
| Tables: vertical cell alignment | supported | supported | supported |
| Tables: cell background | supported | supported | supported |
| Tables: custom cell borders/padding | supported | supported | supported |
| Tables: width in percent | supported | supported | supported |
| Tables: custom borders (style/width/color) | supported | supported | supported |
| Tables: named styles, header/banded backgrounds | supported (`w:tblStyle`, `w:tblStylePr`) | supported (materialized in cell styles) | supported |

## Images and control

| Feature | DOCX | ODT | PDF |
| --- | --- | --- | --- |
| PNG | supported | supported | supported (1/2/4/8/16 bit, Adam7 interlacing; transparency as `/SMask`; 16 bit reduced to 8 bit) |
| JPEG | supported | supported | supported (grayscale and RGB) |
| Alternative text | supported | supported (`svg:title`/`svg:desc`) | supported (marked content `/Span /Alt`) |
| Scaling original/fit width/contain | supported | supported | supported |
| Images: crop | supported (`a:srcRect`) | supported (`fo:clip`) | supported (clipping path) |
| Images: floating with wrap | supported (`wp:anchor`) | supported (`draw:frame` wrap) | supported (`square` wrap, width reserved) |
| SVG images | unsupported (reported) | supported (`image/svg+xml`) | unsupported (reported) |
| Page breaks | supported | supported | supported |

## Reading and round trip (milestone E)

Reading existing files reads a subset into the content model. Layout is not preserved; a
lossless round trip remains expressly excluded (boundary O06).

| Aspect | DOCX | ODT | PDF |
| --- | --- | --- | --- |
| Paragraphs, headings, formatted text | readable (O02) | readable (O03) | – |
| Paragraph formatting (alignment, spacing, indents) | readable (O02) | readable (O03) | – |
| Lists and tables | readable (O02) | readable (O03) | – |
| Color and weight of the number of a list | readable (AJ04) | readable (AJ04) | – |
| Sections, page number field, page break | readable (O02) | readable (O03) | – |
| Metadata (title, author, language, timestamps) | readable (O02) | readable (O03) | – |
| Image extraction | – | – | – |
| Text extraction (ToUnicode/CMap) | – | – | readable (O04) |

Warnings when reading: unmappable content is reported instead of swallowed. DOCX reads nested
lists by `w:ilvl` and reports a dangling numbering id, headers/footers, images and embedded objects, as well as page breaks
in headings and list items; ODT reports headers/footers, images and comments. Each message
appears once per document. Empty paragraphs are not adopted.

**DOCX runs when reading:** hyperlinks are read as `Hyperlink` (with the external relationship
`r:id` target), tracked insertions (`w:ins`), content controls (`w:sdt`) and simple fields are
read as runs, deleted text (`w:del`) is not. `w:tab` and `w:br` become `\t` and `\n`. A hard
page break in the middle of a normal paragraph splits it into two paragraphs with a page break
between them. PAGE fields become the page number field; their cached result is dropped.
`NUMPAGES`, `DATE`, `DOCPROPERTY`, `DOCVARIABLE` and `PAGEREF` become the matching field
inlines; other fields supply their result as text.

**ODT when reading:** `text:note` becomes a `Footnote` (footnote/endnote), and
`text:page-number`, `text:page-count`, `text:date`, `text:user-defined`, `text:user-field-get`
and `text:bookmark-ref` become their typed field inlines (`PageNumberField`, `PageCountField`,
`DateField`, `DocPropertyField`, `DocVariableField`, `PageRefField`); the cached result is
dropped.

**ODT without sections:** content that (as with LibreOffice) sits directly in `office:text`
instead of in a `text:section` forms its own section.

**Round trip (O05/O06):** read → write → read yields semantically equal content for the covered
subset (checked in `RoundTripChecks`). A *lossless* round trip remains expressly excluded:
layout is lost when reading.

**PDF text extraction (O04):** text is extracted from the content streams and decoded via the
ToUnicode CMap (Type0/Identity-H) or WinAnsi (simple fonts). Classic xref tables, xref streams
and object streams (PDF 1.5+ including `/Prev` chains and hybrid references) are supported, as
well as the filters FlateDecode, LZWDecode, ASCII85Decode, ASCIIHexDecode and RunLengthDecode
including `/DecodeParms` predictor (TIFF and PNG). Image filters (DCT/JPX/CCITT) are not
decoded. Text is grouped heuristically into paragraphs (heading/body via font size, columns via
x gaps); layout, images and vectors are not reconstructed. Metadata comes from the Info
dictionary; the page size from the MediaBox. Encrypted PDFs are decrypted with the user or
owner password (`PdfReadOptions.password`; R2–R4 with RC4/AES-128 and V5/R5–R6 with AES-256).

**DOCX preservation (AF05/AF07/AF09):** the DOCX reader keeps the source package on the model.
An **unmodified** document (open+save) is written back **byte-identically**. A document whose
**sections were not touched** (edited only via metadata) adopts the original package and
patches only `docProps/core.xml` and `word/settings.xml` — the body and all unmodelled XML stay
byte-identical. A document with a **changed body** is regenerated, but every package part the
writer does not generate itself (comments, theme, glossary, embeddings, unknown custom parts)
is carried over byte-identically, and if the source had content the reader could not model a
warning is reported instead of losing it silently. Unmodelled content *inside*
`word/document.xml` is preserved for open+save, body-unchanged edits and — in a changed body —
for top-level blocks that are unchanged (reference identity) and reference only surviving
definitions and relationships (AF06). A source `word/styles.xml`, `word/numbering.xml` and
`word/settings.xml` are adopted and merged (AF08).

**ODT preservation (AF11):** the ODT reader also keeps its source package; an unmodified ODT is
written back **byte-identically** (open+save). When the body is changed, every package part the
ODT writer does not generate itself is carried over byte-identically and listed in the
regenerated manifest. A metadata-only ODT edit adopts the original package and patches only
`meta.xml`. In a changed single-section body, reference-unchanged ODT blocks that reference no
automatic/named style and no link are re-emitted verbatim (AF12/AF13); named styles and page
layouts are preserved by adopting the source `styles.xml` when the section layout is unchanged.
A source `settings.xml` is kept verbatim on a changed-body rewrite (AF13). The preservation
paths are gated on the source format being the same as the writer's, so a DOCX→ODT (or
ODT→DOCX) conversion regenerates.

## Complex scripts and bidirectional text

With **embedded TrueType fonts** the PDF writer shapes text itself; standard fonts (WinAnsi)
remain unchanged. DOCX and ODT leave shaping to the target program (Word, LibreOffice), which
applies the necessary layout tables itself.

| Aspect | PDF (embedded fonts) | DOCX / ODT |
| --- | --- | --- |
| GSUB ligatures (`liga`, `rlig`) | applied (P02) | target program |
| Arabic contextual forms (`isol`/`init`/`medi`/`fina`) | applied (P03) | target program |
| GPOS kerning | applied (P02) | target program |
| Bidi / UAX #9 | runs ordered in the correct direction (P04) | target program |
| CJK font subsetting | applied (P05, only without layout tables) | – |

**Bidi (P04):** the resolution follows UAX #9 with a class table generated from UCD 16.0.0.
Against `BidiCharacterTest.txt`, all cases without explicit direction control characters pass.

## Accessibility (phase Q)

Tagged PDF as well as style and language information in DOCX and ODT.

| Aspect | PDF | DOCX | ODT |
| --- | --- | --- | --- |
| Structure tree (`/StructTreeRoot`) | yes (Q01) | – (structure from styles) | – (structure from styles) |
| Roles `P`/`H1`–`H6`/`Table`/`TR`/`TH`/`TD`/`Figure` | yes (Q01) | heading styles | outline level |
| Alternative texts | `/Alt` on the `Figure` | `wp:docPr descr` | `svg:title`/`svg:desc` |
| Header rows (`TH`) | yes | `w:tblHeader` | `table:table-header-rows` |
| Language | `/Lang` + XMP | `w:lang` + `dc:language` | `fo:language`/`fo:country` + `dc:language` |
| Document metadata | `/MarkInfo`, `/ViewerPreferences`, XMP | core properties | meta |
| Headers/footers | `/Artifact` | – | – |

**PDF/UA (Q02):** display title, language, alternative texts, reading order and tagged PDF
structure are set. Full PDF/UA conformance (e.g. `pdfuaid:part`, `Table` `/Headers`) is not
assured; the audit (Q05) checks the structure offline, not with an external PDF/UA validator.

## PDF/A archive formats (phase R)

Optional via `PdfWriteOptions.pdfA` (`PdfAConformance.none`/`pdfA2b`/`pdfA3b`). The standard
output remains unchanged.

| Component | PDF/A-2b | PDF/A-3b |
| --- | --- | --- |
| Embedded fonts (mandatory) | yes | yes |
| OutputIntent with ICC profile | yes | yes |
| Document ID in the trailer (`/ID`) | yes | yes |
| XMP with `pdfaid:part`/`conformance` | yes | yes |
| Attachments (`/EmbeddedFile`, `/AF`) | – (rejected) | yes |

**Embedded fonts:** in PDF/A mode every standard font triggers an unsupported-feature error. A
standard font can be provided via the key `""` in `PdfWriteOptions.fonts` or via
`FontCollection.addDefault`.

**ICC profile:** if `PdfWriteOptions.iccProfile` is missing, a minimal sRGB profile is generated
at runtime (no binary file in the repository).

**Encryption:** PDF/A requires unencrypted files, so `PdfWriteOptions.pdfA` and
`PdfWriteOptions.encryption` cannot be combined (an `invalidArgument` error is raised).

## Templates (phase S)

Templates supply the design and named placeholders `{{Name}}` from an existing DOCX/ODT file;
content bound in `DocumentTemplate` (inline or as blocks) is inserted when writing, the
template's styles are preserved. For PDF, `PageTemplate` bundles header/footer, watermark and
page frame (model-based).

| Aspect | DOCX | ODT | PDF |
| --- | --- | --- | --- |
| File-based template (`DocumentTemplate`) | supported (S02) | supported (S03) | – |
| Table row repetition (`repeatRows`, AB03) | supported | supported | – |
| Bind placeholders, preserve styles | supported (S02) | supported (S03) | – |
| Page template (`PageTemplate`: header/footer, watermark, frame) | – | – | supported (S04) |
| Mail merge: bind data rows, one file per row | supported (`MailMerge`, AB) | supported | – (PDF uses page templates) |
| Mail merge: conditional regions (`{{If Name}}`…`{{EndIf}}`), empty bindings | supported | supported | – |

Conversion works via the model (phase AC): a read document can be written to another format
(DOCX↔ODT, and PDF text → DOCX/ODT). Unknown package parts of a template survive the write
(preservation, AC02).

## Barcodes, form fields, charts (ADR-0023 to ADR-0025)

The .NET matrix describes the features in full.
DOCX and ODT parts are byte-identical to .NET and the PDF is structurally identical (cross-parity
documents `barcodes`, `forms`, `charts`).

| Feature | DOCX | ODT | PDF |
| --- | --- | --- | --- |
| Barcodes (`Barcode.create`: Code 128, EAN-13/-8, QR levels L/M/Q/H) | supported (a `DrawingShape`; path steps hash-identical to .NET) | supported (same) | supported (same) |
| Form fields: text, multi-line, drop-down, check box, radio button | supported (`w:sdt`; a radio button is a check box with a `pd-radio:` tag and reported; a date control stays text; `Required` and `MaxLength` reported) | supported (`form:*` with `draw:control`, real radio groups, no `form:control-implementation`; `Required` and `FontSize` reported) | supported (AcroForm widgets with appearance streams, also in PDF/A-2b and next to a signature field; checked with veraPDF and PDFKit) |
| Form fields in a header/footer | unsupported (reported) | unsupported (reported) | unsupported (reported) |
| Charts: column, bar, line, area, pie, scatter (stacked, axis titles, legend) | supported (`word/charts/chartN.xml`, literals, no workbook; scaled to the cell width) | supported (`Object N/content.xml` with a local table) | supported (own vector rendering, 1-2-5 scale, figure with alt text; PDF/A-2b checked with veraPDF) |
| Charts in a header/footer | unsupported (reported) | unsupported (reported) | unsupported (reported) |
| Reading charts into the model (`Chart`) | supported (`c:chart` part: bar/column, line, area, pie, scatter with literal or cached values; series colors, titles, axis titles and limits, legend, stacked; Word and LibreOffice files; other plot types, combinations and 3-D are reported) | supported (`draw:object` chart with its local table; the cell ranges of the series; LibreOffice files too) | – |
| Reading existing AcroForms, flattening | – | – | not planned (own decision in .NET) |

## Permanent boundaries (as in .NET)

The following "unsupported" rows are deliberate, permanent boundaries and not open gaps:

- **Page breaks in headers/footers** (all formats).
- **PDF headers/footers**: only paragraphs with text; headings, lists, tables and images as well
  as text markup are not rendered there (warning). ODT and DOCX write this content completely.

## Not yet ported (Swift)

The following .NET features (phases AF15–AF17) are not part of the Swift port's phase plan and
are not implemented; they would require a follow-up phase:

- `PdfRewriter.Rewrite` (AF15): copies a PDF's whole reachable catalog graph so outlines, name
  trees, metadata and forms survive; optionally replaces Info/XMP.
- `PdfPageOperations.Extract`/`Merge` (AF16/AF17): page extraction/merge with carried-over
  metadata, outlines and name trees.

Everything else from the .NET feature matrix is ported and covered by parity tests.

## Fallback behavior (I09/I10)

Unsupported features are never silently swallowed. The behavior is controlled via
`WriteOptions.unsupportedContent`:

| Value | Behavior |
| --- | --- |
| `warn` (default) | The feature is omitted and a `WriteWarning` is collected. |
| `fail` | `write` throws `RegletError.unsupported`. |

`write` returns a `WriteResult` with all collected warnings (`result.warnings`).

## Notes

- **PDF justification** applies to paragraphs in the body: the extra width is distributed evenly
  across the word gaps, the last line stays left-aligned. Paragraphs in table cells continue to
  follow the cell alignment (justification stays left there).
- **Generic font names:** `serif`, `sans-serif` and `monospace` are written in DOCX and ODT as
  Times New Roman, Arial and Courier New; ODT additionally carries the category
  (`style:font-family-generic`). PDF maps the same categories to Times, Helvetica and Courier.
  All other names are adopted unchanged.
- **Nested tables** are valid DOCX and are rendered by Word and LibreOffice; Apple Pages imports
  them as text (a Pages limitation).
- **Units:** lengths are canonical points (1/72 inch); see the .NET `docs/units.md` for the
  fixed conversion table.
