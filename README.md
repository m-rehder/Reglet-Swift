# Reglet for Swift

Reglet is a cross-platform Swift package that creates, reads and converts **DOCX**, **ODT**, **PDF**, **HTML**,
**Markdown**, **RTF** and plain text documents, reads Word 97–2003 (**DOC**), writes and reads **workbooks** for Excel (XLSX) and
LibreOffice Calc (ODS), validates these files and fills existing PDF forms. Optional modules lay out **HTML with CSS** as
a browser prints it (`RegletCss`), draw PDF pages and documents as **PNG images** and write **XPS** (`RegletImaging`) —
all using nothing but the Swift standard library and Foundation.

This package is a port of [**Reglet for .NET**](https://github.com/m-rehder/Reglet), version 1.19.0. The .NET
original is the reference for behaviour: DOCX and ODT files written by both are byte-identical, PDFs structurally
identical, and the readers give the same model.

## What it can do

| Area | Features |
| --- | --- |
| Text | Character and paragraph formatting, named styles, lists, links and bookmarks, right-to-left scripts, hyphenation |
| Layout | Page sizes and margins, sections, headers and footers, columns, footnotes and endnotes, table of contents, fields |
| Tables | Column widths (absolute, in percent of the table, fixed past the margin, or by content), widths up to 600 %, merged cells, shading, borders or none, cell padding per axis, table indent, rows kept on one page, repeating header rows, nested tables |
| Graphics | Pictures (PNG, JPEG, SVG; BMP, GIF and TIFF read as PNG, EMF and WMF as SVG; in the flow, floating or in a line of text), shapes and text boxes (floating, anchored to the page, margin or paragraph; with lists and tables inside), positioned areas with text and shapes at fixed places in the flow, editable charts, barcodes and QR codes, flow diagrams, formulas |
| Collaboration | Comments with replies, tracked changes |
| Automation | Find and replace, templates with placeholders and repeating rows, mail merge from CSV, JSON, XML or Excel |
| PDF | Embedded fonts with an East Asian font and fallback fonts for characters the named font lacks, PDF/A, a PDF/UA claim on request, encryption, digital signatures (incl. PAdES), form fields (written, and existing forms read, filled and flattened with `PdfForm`), watermarks, merge and split, text extraction, structure recovery (PDF to DOCX), pages drawn at fixed coordinates with text measurement (`PdfCanvas`), inspection of fonts and images for tests, pages drawn as PNG images with their text, images, shadings, patterns and transparency, and any document's pages as the PDF lays them out (`RegletImaging`) |
| Page images | PDF pages, of any PDF, and documents as PNG images with Reglet's own renderer: paths, text in embedded or installed fonts, images (JPEG, JPEG 2000, JBIG2, CCITT fax), shadings, patterns, transparency, form fields and annotations (`PdfRasterizer`, `DocumentRasterizer`, `RegletImaging`, ADR-0053) |
| XPS | Any document written as XPS with the PDF's page layout: vector paths, searchable text in embedded TrueType fonts, images, links, bookmarks and the outline (`XpsDocumentWriter`, `RegletImaging`, ADR-0053) |
| DOC | Word 97–2003 files read into the same model: formatting, styles, lists, tables with merged and nested cells, pictures, fields, notes, comments, tracked changes, headers, footers and sections; encrypted and Word 95 files are refused; not written (`DocDocumentReader`, `RegletDoc`, ADR-0053) |
| HTML | Simple editable HTML in and out (`<style>` rules by type, class and id applied; `HtmlDocumentReader.toXhtml` turns HTML 4 into XHTML; form controls as fillable form fields; tables read as a browser shows them, with percent column widths; page number fields read from `<span data-field="page">`); a page-faithful preview with the PDF's layout and embedded fonts, as a page or a fragment for a host page |
| HTML to PDF | HTML laid out with CSS as a browser prints it, not mapped to the document model: blocks and inline text with margins that collapse, padding, borders, backgrounds and rounded corners, text alignment and justification, line height, decorations, lists, images from `data:` URIs, `@page` size and margins, page breaks with orphans, widows and `break-inside: avoid`; tables with spans, automatic and fixed column widths, separated or collapsed borders and the header repeated on every page; floats with text around them, `clear`, `inline-block`; flexbox (`flex-grow`, `flex-shrink`, `flex-basis`, `justify-content`, `align-items` with baselines, `gap`, auto margins, rows and columns, `flex-wrap` with `align-content`, `order`, breaking across pages); grid (`fr`, `minmax()`, `repeat()` with `auto-fill` and `auto-fit`, named lines and areas, automatic placement, alignment, rows breaking across pages); relative, absolute and fixed positioning with `z-index`, `overflow` clipping; `@page` margin boxes with page numbers and running headers (`string-set`, `string()`), `:first`, `:left`, `:right` and named pages, each with its own size and margins; a tagged PDF (headings, paragraphs, lists, tables, figures, links), PDF/UA on request (`HtmlPdfWriter`, `RegletCss`, ADR-0053) |
| Markdown and text | Markdown in and out: CommonMark (651 of the 652 spec examples) with GitHub tables, strikethrough, task lists and autolinks; read the way HTML is read, written with emphasis, links, lists, code blocks, quotes, pipe tables and images as `data:` URIs. Plain text as Word reads and saves it: a line per paragraph, list markers, tab-separated cells (`RegletMarkdown`, ADR-0053) |
| Word XML | Flat OPC (Word's "Word XML Document", `.xml`): read and written like DOCX, or converted to and from DOCX part by part (`DocxFlatOpc`) |
| RTF | Rich Text Format written from and read into the same model: formatting, styles, lists, tables with merged and nested cells, pictures, links, fields, footnotes, comments, tracked changes, headers, footers and sections; checked with Word, LibreOffice and TextEdit; RTF from LibreOffice, TextEdit, WordPad-style lists and Word-style tables is read (`RegletRtf`, ADR-0053) |
| Security | Encrypted DOCX and ODT, signed DOCX and ODT, limits against malicious input |
| Validation | `DocumentValidator` checks DOCX, XLSX, ODT/ODS and PDF files for what Word, Excel, LibreOffice and PDF readers reject: package structure, content types and relationships, the ECMA-376 schemas with Office's markup compatibility, ODF mimetype, manifest and the ODF 1.3/1.4 RELAX NG schemas, PDF cross-references, page tree, content streams and fonts; findings with part and line (`RegletValidation`) |
| AI agents | An MCP server (`reglet-mcp`, package `reglet-mcp`) gives agents ten tools: create documents from Markdown (DOCX, ODT, PDF, HTML, Markdown, text, RTF), convert (also to XPS), read, fill templates, validate, create and read workbooks (XLSX or ODS), merge and split PDFs, draw a page as an image; files only inside the directories it is given (see [`apps/reglet-mcp`](apps/reglet-mcp/README.md); macOS 13+ or Linux; unlike the library it depends on the MCP Swift SDK) |
| Workbooks | Excel (XLSX) workbooks written and read (`RegletXlsx`): sheets, text, numbers, dates, rich text, formulas recalculated on open, number formats, fonts, fills, borders, alignment, merged cells, column widths and row heights, images, page setup with fit to page, print area and repeated rows; values formatted as Excel shows them. The same workbook as ODS for LibreOffice Calc (`RegletOds`: written and read with values, rich text, formulas, number formats, styles, merged cells, geometry, images and page setup) |

The exact state of every feature per format is in the [feature matrix](https://github.com/m-rehder/Reglet/blob/main/docs/feature-matrix.md).

## Formats

| Format | Extension | Normative basis |
| --- | --- | --- |
| WordprocessingML (DOCX) | `.docx` | ECMA-376 (Office Open XML) |
| OpenDocument Text (ODT) | `.odt` | OASIS OpenDocument 1.3 |
| Portable Document Format (PDF) | `.pdf` | ISO 32000-1 (PDF 1.7), PDF/A-2/3 |
| HTML | `.html` | HTML5 |
| Markdown | `.md` | CommonMark 0.31.2 with GFM tables, strikethrough, task lists, autolinks (`RegletMarkdown`) |
| Word XML (Flat OPC) | `.xml` | A DOCX package as one XML file (`DocxFlatOpc`) |
| Plain text | `.txt` | UTF-8 (reads UTF-16 with a byte order mark and Windows-1252 too) |
| Rich Text Format (RTF) | `.rtf` | RTF 1.9.1, read and written (`RegletRtf`) |
| SpreadsheetML (XLSX) | `.xlsx` | ECMA-376 (`RegletXlsx`) |
| OpenDocument Spreadsheet (ODS) | `.ods` | ODF 1.3 (`RegletOds`) |

Each format is written and read. Reading takes the content into the model; it does not convert foreign files
pixel-exactly.

## Standalone definition

**Standalone** means for Reglet: at runtime no third-party programs, Office
installations, browsers or external processes are required. Specifically:

- **no installed Office client** (Microsoft Word or similar),
- **no LibreOffice and no OpenOffice**,
- **no browser and no rendering engine**,
- **no external process**,
- **no native platform libraries** beyond the Swift standard library and Foundation.

All writers produce their bytes themselves: DOCX, ODT, XLSX and ODS with their own ZIP and XML
writer, PDF with its own syntax writer, HTML, Markdown, plain text and RTF as text.

## Platforms

macOS 12+ and Linux are production platforms. The package is `swift-tools-version:5.9` and is
built as a single SwiftPM package with no external dependencies.

| Area | Status |
| --- | --- |
| macOS | Production platform |
| Linux | Production platform |
| iOS/tvOS/watchOS | follows when Foundation differences allow it |
| Windows (Swift) | not promised (documented deviation from .NET) |

## Installation

Add the package as a SwiftPM dependency (local path or Git URL) and depend on the product(s)
you need: `Reglet` (facade), `RegletCore`, `RegletFonts`, `RegletOdt`, `RegletDocx`, `RegletPdf`, `RegletHtml`,
`RegletMarkdown`, `RegletRtf`, `RegletDoc` (Word 97–2003 read), `RegletHyphenation`, `RegletImaging` (PDF pages and documents as images, documents as XPS), `RegletCss` (HTML to PDF with a CSS layout), and for workbooks and validation `RegletXlsx`, `RegletOds` and `RegletValidation`:

```swift
.package(url: "https://github.com/m-rehder/Reglet-Swift.git", from: "1.19.0")
```

## Five-minute example

```swift
import Reglet
import RegletCore

let document = try PortableDocumentBuilder()
    .metadata(title: "Monthly report", author: "Example Ltd")
    .page(size: .a4, margins: .normal)
    .heading("September 2026", level: 1)
    .paragraph { p in _ = p.text("Status: ").bold("ready") }
    .bulletList("Windows", "macOS", "Linux")
    .table { t in t.header("Metric", "Value").row("Documents", "42") }
    .build()

try DocumentWriter.write(document, toFile: "report.docx")
try DocumentWriter.write(document, toFile: "report.odt")
try DocumentWriter.write(document, toFile: "report.pdf")
```

An equivalent example is verified as a compile-time test (`FacadeChecks.testReadmeExample`).

## Format options

`DocumentWriter.write(_:toFile:)` picks the format from the file extension; for byte output it
is given explicitly. The format-specific options are passed to the matching overload
(`DocxWriteOptions`, `OdtWriteOptions`, `PdfWriteOptions`, `HtmlWriteOptions`), so the compiler already ensures
that format and options match:

- `unsupportedContent` (`.warn`/`.fail`): unsupported features are collected as warnings or
  reported as errors — never silent data loss.
- `invalidXmlCharacters` (`.replace`/`.fail`): handling of characters that XML 1.0 forbids.
- `limits` (`ResourceLimits`): limits for image size, blocks, table cells, text length.
- `collectMetrics`: collects `WriteResult.metrics` (duration, pages, bytes); default `false`.
- `streamNonSeekableOutput`: also writes directly to a non-seekable target without building the
  output completely in memory.

For Unicode in PDF the caller provides TrueType fonts (glyf-based `.ttf`, or one font of a `.ttc` collection with
`FontFace.loadFile(path, familyName:)`). With a
`FontCollection` real bold/italic files are embedded per family; missing styles are reproduced
synthetically:

```swift
import RegletFonts
import RegletPdf

var collection = FontCollection.empty
collection = try collection.add(try FontFace.loadFile("NotoSans-Regular.ttf"))
collection = try collection.add(try FontFace.loadFile("NotoSans-Bold.ttf"))
collection = try collection.addDefault(try FontFace.loadFile("NotoSans-Regular.ttf"))

var options = PdfWriteOptions()
options.fontCollection = collection
try DocumentWriter.write(document, toFile: "report.pdf", options: options)
```

`FontFace` validates the file on load and reports family, style, embedding rights and missing
characters. The simpler variant `PdfWriteOptions.fonts` (family → bytes, synthetic styles) is
retained. `write` returns a `WriteResult` with the collected warnings.

## Templates

A DOCX template supplies the design and named placeholders `{{Name}}`. When writing, the
template's package is adopted and `word/document.xml` is patched; styles, headers/footers and
other parts are preserved:

```swift
import Foundation

let bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: "letterhead.docx")))
let template = try DocumentTemplate.fromBytes(bytes)
    .body("Content")                    // the document's paragraphs land here
    .bindText("Date", "2026-09-27")

var options = DocxWriteOptions()
options.template = template
try DocumentWriter.write(document, toFile: "letter.docx", options: options)
```

The same applies to ODT via `OdtWriteOptions.template` (patch of `content.xml`). For PDF,
`PdfWriteOptions.pageTemplate` instead defines headers/footers, watermarks and page frames
from the model.

A placeholder that stands alone in a paragraph is replaced by the bound blocks (headings,
lists, tables, images); a placeholder inside a paragraph by inline text. The paragraph and run
styles at the placeholder apply as the basis for the inserted content. If the body placeholder
is missing, the content is appended at the end; unbound placeholders remain and are reported.
Placeholders in headers and footers are bound as well; DOCX `MERGEFIELD`s are filled too.

## Reading

The readers take existing files into the model:

```swift
let result = try DocumentReader.read("report.docx")
print(result.document.sections.count, "section(s),", result.warnings.count, "warning(s)")
```

`DocumentReader.read(_:)` derives the format from the extension; `read(_:format:)` takes bytes
and an explicit `DocumentFormat`. `readPdfPages(_:)` extracts the text of each PDF page.

## Mail merge

`MailMerge.merge(template:rows:directory:format:)` binds a DOCX/ODT template with data rows
and writes one document per row (`merge-001.docx`, …). PDF is reported as unsupported. The rows come
from `MergeDataSource.fromCsvFile`, `fromJsonFile`, `fromXmlFile(_:rowElement:)` or
`fromExcelFile` (optionally with `namedRange:`), and the same from bytes.

## Limitations

- **Reading** takes the content into the model; what the model does not hold is reported as a warning, and a
  template's unknown parts survive a write.
- **No pixel-identical** rendering between Word, LibreOffice and PDF.
- **PDF:** no page breaks or notes in headers/footers (they are reported); images as PNG,
  grayscale/RGB/CMYK JPEG (no CMYK in PDF/A) and SVG (a documented subset).
- **DOCX and ODT:** no page breaks in headers/footers.
- Details and the exact state per feature: the [feature matrix](https://github.com/m-rehder/Reglet/blob/main/docs/feature-matrix.md)
  of the .NET library, where each feature also notes its Swift port.

## Examples

Runnable SPM executables live under [`examples/`](examples/):

```
swift run MinimalExample ./out
swift run FullExample ./out
swift run Samples --out ./out          # both suites
swift run Samples gembox --out ./out   # only the GemBox suite
swift run Samples reglet --out ./out   # a positioned area and an OpenDocument spreadsheet
```

`MinimalExample` writes a small document, `FullExample` uses much of the feature set and
prints warnings. `Samples` rebuilds the portable examples from the PDFsharp and GemBox example
repositories (suites `pdfsharp` and `gembox`); the suite `reglet` adds examples of Reglet's own gallery: a form head
as a positioned area and a workbook as an OpenDocument spreadsheet.

## Contributing and security

Contributions, review and quality gates are governed by [`CONTRIBUTING.md`](CONTRIBUTING.md);
the reporting path for security vulnerabilities and the supported versions are described in
[`SECURITY.md`](SECURITY.md). The release process (SemVer, changelog) is documented in
[`docs/versioning.md`](docs/versioning.md).

The PDF/A test uses `verapdf` automatically when its CLI is on `PATH`. Set
`REGLET_VERAPDF` to an executable path to use another installation.

## Support

Reglet is free and stays free. If it saves you time, you can [buy me a coffee on Ko-fi](https://ko-fi.com/mrehder).

## License

Reglet is under the **MIT license** (see [`LICENSE`](LICENSE)).

## Zero dependency

The shipped targets use only the Swift standard library and Foundation and contain no package
or native references. The promise is described in [`ZERO-DEPENDENCY.md`](ZERO-DEPENDENCY.md)
and recorded machine-readably in [`build/zero-dependency.json`](build/zero-dependency.json).
Font files are not shipped; if the caller provides a font, its license is the caller's
responsibility.
