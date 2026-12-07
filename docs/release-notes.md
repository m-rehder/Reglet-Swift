# Release notes

## 1.13.1

The Swift port follows Reglet 1.13.1 (.NET).

### Faster PDF and paged HTML

- A document with a table of contents, a page count ("page x of y") or page references was laid out three times and
  is now laid out twice: the last counting pass becomes the document once its numbers are stable.
- Text without right-to-left letters skips the bidi algorithm, numbers are formatted without `Decimal`, and the
  pictures a page draws are found by scanning its bytes instead of a regular expression over the whole page.
- A 4,000-row table with "page x of y" went from 6.1 s to 2.1 s as PDF.
- `WriteOptions.progress` also counts pages: the PDF writer reports each page as it starts (`"page"`, the total is the
  page count of the previous layout pass, 0 while unknown), paged HTML each page it paints (`"html page"`).

### Fixes

- A chart with very long category labels is drawn quickly: the labels were shortened one character at a time.

## 1.13.0

The Swift port follows Reglet 1.13.0 (.NET).

### Fill existing PDF forms

Reglet now reads, fills and flattens PDF forms it did not write: tax forms, applications, LibreOffice or Acrobat
forms (ADR-0052).

```swift
import RegletPdf

let source = try [UInt8](Data(contentsOf: URL(fileURLWithPath: "application.pdf")))
for field in try PdfForm.read(source).fields { print("\(field.name) (\(field.kind)) = \(field.value ?? "")") }

var filled: [UInt8] = []
try PdfForm.fill(source, to: &filled, values: ["Name": "Ada Lovelace", "Country": "UK", "Agree": "true"])
try Data(filled).write(to: URL(fileURLWithPath: "filled.pdf"))
```

- **Read:** every field with its full name, kind, value, options, flags and page.
- **Fill:** text, check boxes, radio buttons, drop-downs and list boxes (several entries too), comb fields. Reglet
  draws the appearances itself, so every viewer shows the values. The result is an incremental update: the original
  bytes stay, and so does a signature over them.
- **Flatten:** draws the fields into the pages and removes them, all or by name. Signature fields stay.
- **Any script:** values Helvetica cannot show (Greek, Cyrillic, Chinese, Arabic…) are drawn in an embedded font
  subset of `PdfFormFillOptions.fonts`.
- **Encrypted forms:** opened with `PdfFormFillOptions.password` (RC4, AES-128, AES-256); the update uses the form's
  own key, and the form's permissions hold.
- **Reported, not guessed:** XFA forms, JavaScript calculations, unknown field names and values that are no option.

### Form fields in HTML

- HTML form controls are form fields (ADR-0051): `input` (text, check box, radio), `select` and `textarea` are read
  as `FormField` and written back, with name, value, options, limits, tool tip and size.
- A text box may hold form fields; a box of a positioned area that holds only a field places the PDF field exactly
  there.

### Form fields in PDF and ODT

- PDF/UA: form fields are tagged (a `Form` element in the reading order), also in table cells, text boxes, headers
  and footers.
- A field in a header or footer is one field with a widget on every page, instead of a duplicate name from page 2 on.
- ODT: multi-line text fields carry the property LibreOffice needs to show and export them on several lines.

### HTML

- `HtmlDocumentReader.toXhtml(_:)` takes bytes too: read in the character set their meta tag names (Windows-1252,
  ISO-8859-1, UTF-16), written as XHTML in UTF-8.

## 1.12.1

The Swift port follows Reglet 1.12.1 (.NET).

### HTML: limits against crafted style sheets

- Small crafted documents no longer hold up the HTML reader or exhaust its memory, as in Reglet (.NET): a long style
  sheet without semicolons, a long `class` attribute against many class rules, and a rule with many declarations
  matching many elements (at most 2 million copies, beyond that the style sheet is left out with a warning). Repeated
  declarations and rules without declarations no longer cost time in proportion to their number squared.
- `HtmlDocumentReader.toXhtml(_:)` escapes the `>` of `]]>` in a style sheet, which XML does not allow in text.

## 1.12.0

The Swift port follows Reglet 1.12.0 (.NET).

### HTML: style sheets and print layout

- The HTML reader applies the rules of `<style>` elements (ADR-0049): type, `*`, `.class` and `#id` selectors, their
  compounds, the descendant and child combinators, ordered by specificity with the `style` attribute last. Rules for
  print and all media apply, screen-only ones do not. Unsupported selectors are reported and left out; limits keep large
  or crafted style sheets from slowing the reader.
- `margin` on paragraphs and headings is their space before and after; headings keep their element's alignment and
  indent. `table-layout: fixed` keeps the given or equal column widths; an absolute table width is a share of the text
  width, at most all of it.
- `HtmlDocumentReader.toXhtml(_:)` (ADR-0050) writes any HTML, HTML 4 included, as XHTML an XML parser reads.

### PDF tables

- In a table sized by its content, cells spanning several columns widen those columns to their text; a table whose text
  stood only in such cells got columns as narrow as their padding. Tables with merged cells may wrap differently than in
  1.11; a long unbroken value in a merged cell still breaks inside instead of squeezing other columns.

## 1.11.0

The Swift port follows Reglet 1.11.0 (.NET).

### Positioned areas

- `PositionedArea` (ADR-0048), as in Reglet (.NET): a block of fixed size in the flow whose shapes and text boxes are
  placed by their offsets, for forms with a fixed grid. PDF places the text exactly (no inset) and moves on by exactly
  the area's height; DOCX and ODT write a group, HTML `position:absolute` boxes, which the HTML reader reads back.
- The HTML reader reads CSS lengths in `mm`, `cm` and `in`.

## 1.10.1

The Swift port follows Reglet 1.10.1 (.NET), which contains everything of 1.10.0.

### Paged HTML

- Fonts of the `FontCollection` are embedded as the subset of the characters the pages write with them, as in the PDF
  and as in Reglet (.NET), instead of the whole file (a face whose license forbids subsetting stays whole). A short
  document in Arial and Arial Bold came to over twelve times its PDF and now comes to about twice it, fonts included.

## 1.10.0

The Swift port follows Reglet 1.10.0 (.NET).

### Paged HTML

- Much smaller output, as in Reglet (.NET): the text of a line in one style is one SVG `text` instead of one per word
  and space, with font, size and color as a class of the document instead of inline on every element, and upright
  text placed by `x` and `y`. A document of plain paragraphs comes to about the size of its PDF (before some twenty
  times). Every text still ends where it ends in the PDF; selection, search and copy keep the reading order.

## 1.9.1

The Swift port follows Reglet 1.9.1 (.NET).

### Fixes

- Paged HTML (`writeHtml`): bold and italic text in the standard fonts (Helvetica, Times, Courier) is drawn with its own
  width. It was measured with the regular font's widths, so a browser squeezed a bold word and left a gap after it; the
  PDF itself was right. Text read from PDFs whose standard fonts have no width table gets the right widths too.

## 1.9.0

The Swift port follows Reglet 1.9.0 (.NET).

### Workbooks (ODS)

- New target `RegletOds` ([ADR-0047](https://github.com/m-rehder/Reglet/blob/main/docs/decisions/ADR-0047-ods-workbooks.md), step 1), as in Reglet (.NET): `OdsWorkbookWriter` writes a `Workbook` as ODS for
  LibreOffice Calc — text, rich text, numbers, dates, booleans, cell styles, merged ranges, column widths and row
  heights, formulas translated to OpenFormula (LibreOffice calculates them on load), number formats as ODF data styles,
  images anchored at cells and the page setup. The XML is byte-identical with the .NET writer. `OdsWorkbookReader`
  reads ODS workbooks back, also the files LibreOffice saves. The MCP server's `create_workbook` and `read_workbook` accept `.ods`.

### XLSX

- Functions Excel added from 2010 on (`CONCAT`, `IFS`, `XLOOKUP`, `FILTER`, …) are written with Excel's `_xlfn.` prefix,
  as in Reglet (.NET); the reader removes it.
- ODS formulas: functions whose ODF name differs from Excel's are translated both ways (`FORMULATEXT` is ODF's
  `FORMULA`, `SKEW.P` `SKEWP`, Excel's old statistics functions `LEGACY.*`), and 99 functions get `COM.MICROSOFT.`, as
  LibreOffice saves them.
- `CellFormatter` shows fractions with a fixed denominator of two or more digits (`# ?/100`) right, and a slash in
  quotes or after a backslash is no fraction.
- The reader reads merges of whole rows and columns (`1:1048576`, as LibreOffice saves a merge of the whole sheet) and
  hidden rows (height 0); the writer marks a row of height 0 `hidden="1"`, which LibreOffice needs.
- Shared formulas: names with non-ASCII letters (`Umsätze2024`) and nested structured references stay as they are.

### Hardening and fixes (audit)

- The ODS reader bounds what small hostile files make it do (cells from repeated rows, text length, digit counts);
  NaN and infinite values drop the value, not the file.
- The ODS writer checks widths and heights as for XLSX, stores equal image data once, writes merged ranges as repeated
  covered cells and reports number formats ODF cannot show.
- HTML: a page field's font no longer resizes the text around it; a column width below 0.1 % is none.
- `FontCollection.fromDirectory` throws when not one font file can be read.

## 1.8.0

The Swift port follows Reglet 1.8.0 (.NET).

### HTML

- Tables are read as a browser shows them: without a `border` attribute (or with `border="0"`) a table has no grid,
  and columns are sized by their content (`autoFit`). Percent widths are read from `<col>`/`<colgroup>` or the cells of
  the first row (`width` attribute or `style="width:…"`); columns without a width share the rest, and widths that do
  not fit the table are ignored and reported. A table's own percent `width` becomes its width. Pixel widths are still
  ignored. HTML→ODT reports once that ODT has no column widths by content.
- A paragraph right after a table gets the paragraph spacing before it.
- `<span data-field="page">` and `<span data-field="pages">` are read as page number and page count fields; the
  paragraph takes the font size and family around its first field.

### Fonts

- `FontCollection.fromDirectory` no longer fails when several fonts claim the same family and style (Light, Condensed
  and Regular of one macOS `.ttc`): the weight closest to 400 (700 for bold) wins, then a plain style name, then the
  first file. Fonts it cannot use (CFF outlines, corrupted files) are skipped; only an unreadable directory throws.

### PDF

- A font whose license forbids embedding (OS/2 fsType) is reported only when text asks for its family and gets another
  font because of it, once per font; before, every such font of the collection was reported.
- A table column sized to its longest word (AutoFit) could split that word through rounding; the column now keeps
  0.01 pt of slack.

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
