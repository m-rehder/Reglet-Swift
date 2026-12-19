# Release notes

## 1.19.0

### Tables and lists in text boxes

A text box (`DrawingShape` of kind `textBox`) holds lists and tables as well (ADR-0022 amendment). The DOCX, ODT, RTF and HTML
readers keep them; before, a table or list in a box was read as its paragraphs, as in Microsoft's letter and résumé templates
and LibreOffice's business cards. The writers write and the PDF lays them out inside the box. The label of a line or
freeform still holds paragraphs, headings and form fields only, and a box holds no box (a box or picture inside it, also in
its lists and tables, gives its blocks when read). The ODT writer writes a box with a table or list as a Writer text frame
(style parent `Frame`, outline as `fo:border`), because LibreOffice reads any other frame as a drawing shape and drops the
table; tables and lists inside boxes get their column and list styles. The DOCX reader reads a list in a box with the
document's numbering, and the RTF writer starts a list in a box at the top level.

The ODT writer writes the default room inside a text box per side (`fo:padding-left` …); LibreOffice ignores the
`fo:padding` shorthand on a frame it reads as a drawing shape, so the text touched the outline.

The DOCX reader keeps a further paragraph of a list item in the item: a paragraph without a number that has the item's text
indent and no first-line indent of its own, as Word and Reglet write it. It was read as a paragraph after the list, which
split the list. `DocxSignatureReadOptions.password` reads the signatures of an encrypted DOCX; without it such a package is
refused instead of being read as damaged.

`FormField.placeholder` is the text an empty text or choice field shows, such as "[555.555.5555]" in Microsoft's fax
template. The DOCX reader reads Word's placeholder (`w:showingPlcHdr`; Reglet's own stand-in, the tooltip or the name, is
not one) and the writer writes it; HTML reads and writes the `placeholder` attribute of a text field; the PDF draws it grey in
the empty field. ODT reports it, as ODF form fields have none. Before, the placeholder was dropped when reading.

## 1.18.0

### Documents made by Word

Found with documents made by Word (phases 13b and 13c, public domain and OGL, now fixtures): the DOCX reader uses the even-page
bands only when the settings turn them on (`w:evenAndOddHeaders`, as Word does) and gives a section without band references
the bands of the section before it; LibreOffice showed empty headers on every second page and in such sections of what
Reglet wrote. Kept source XML of an ODF 1.4 document (Word writes `draw:decorative`) is written as ODF 1.3 with
`loext:decorative`; the output was invalid. Word's `[trash]` folder is no longer carried into a written DOCX; an unchanged
document is still written back byte for byte. The plain text shows the page number a page reference shows. Generated
numbering instances in a kept `numbering.xml` go after the source's `w:num`, before Word's `w:numIdMacAtCleanup` (they came
after it, outside the schema).

### Text boxes that grow with their text

`DrawingShape.growsWithText` marks a text box whose height is the least height: it is as tall as its text needs. The readers
set it from ODT (`fo:min-height` on the text box without a frame height, `draw:auto-grow-height`, `fo:min-height` in a frame's
style), DOCX (`a:spAutoFit`, VML `mso-fit-shape-to-text`) and RTF (`fFitShapeToText`); the writers write it back, and the PDF
makes such a box as tall as its text. The ODT reader no longer estimates a grown height. Without it a growing box was written
with a fixed height, and LibreOffice cut off its last lines.

### Text box insets

`DrawingShape.textInsets` holds the space between the edge of a text box and its text. The readers set it as the source
means it (DOCX `a:bodyPr` `lIns`/`tIns`/`rIns`/`bIns` and VML `inset`, Word's defaults when missing; ODT `fo:padding`, none for
a frame without it; RTF `dxTextLeft` and the like), and DOCX, ODT, RTF and PDF write and draw it. Without it every format used
its own default, and the text of a narrow ODT frame written to DOCX wrapped and was cut off. Unset, the output is unchanged.

### LibreOffice's own templates

Found with LibreOffice's Writer templates (phase 13c, twelve of them now test fixtures): the ODT reader reads `fo:` and `svg:`
in the W3C namespaces as the ODF ones, as LibreOffice does (23 of its 75 templates declare them so, and their frames, sizes,
margins and fonts were lost); a template of styles only (no `content.xml`) is read as an empty document with a warning
instead of being refused; the DOCX reader reads a temporary content control that shows its placeholder (how LibreOffice
writes its placeholder fields) as its text in the line instead of an empty form field; the plain text writer shows the value
of a `DocVariableField`.

### Copies of signed PDFs

`PdfPageOperations` and `PdfRewriter` leave out the signatures of a signed PDF (the signature value, the catalog's `/Perms` and
`/DSS`, the AcroForm's `/SigFlags`); the signature fields stay empty. They copied the signatures, which no longer matched the
new file, so viewers reported the document as tampered with.

### ODT signatures LibreOffice accepts

ODT signatures no longer carry `dsig:version` on `document-signatures`, as LibreOffice writes them: LibreOffice verifies the
signature without the declarations of the root, so the prefix the attribute needs made it report the signature as invalid.

### Contents entries in ODT, document dates, form field values in RTF

The ODT writer writes the stored entries of a table of contents, with their numbers and page numbers, instead of building
them from the headings (contents over headings in styles of their own came back empty). The DOCX reader keeps the date that a
locked date field, a creation date or a save date shows; a plain DATE field stays today's date. The RTF writer writes the
value of a text or choice form field as text (reported once); it was dropped.

### List labels in ODT

The ODT writer keeps a list label that the text before and after the numbers and the number of levels shown cannot express
("%1/%2", or "%2)" on a lower level) in LibreOffice's `loext:num-list-format`, and legal numbering in `loext:is-legal`; the
reader reads both, as LibreOffice does. Such labels came back as "1.1" or as the level's own number, and legal numbering was
lost.

### Text boxes in RTF, damaged ODT metadata

The RTF writer writes a text box (a `DrawingShape` with content) as Word does, a shape group with its place, wrap, fill,
outline and blocks in `\shptxt`, anchored in the next paragraph; it used to leave it out and report it. Other shapes with text
are written as text boxes (reported once). The ODT reader reads a document whose `meta.xml` is damaged, without its properties,
and reports it; it used to refuse the document. A positioned area (a shape group) is written to RTF as its text boxes, each at
its place; shapes without text in it are reported. The DOCX reader no longer reads a paragraph as a heading when its style states
outline level 9 (body text) against a heading base style, as Word's "TOC Heading" does, and a paragraph's own outline level
comes before its style's.

### Faster headers and footers in PDF

A header or footer that holds links, form fields, comments, tables of contents or indexes, or fields whose value is the same
on every page is now laid out once per layout pass and reused on every page; its links and form field widgets are added again
on each page. A band taller than its third of the page no longer draws the table rows and cell lines below the cut, which
were invisible but were written on every page; a bookmark or link in that hidden part is no longer recorded. A paragraph in a
band (also one with a page number, which is laid out on every page) is wrapped only as far as it can show.

### Grid in HTML to PDF

`HtmlPdfWriter` lays out `display: grid` and `inline-grid` as css-grid-1 says instead of as blocks: tracks in lengths,
percentages, `fr`, `auto`, `min-content`, `max-content`, `minmax()` and `fit-content()`, `repeat()` with a count, `auto-fill` or
`auto-fit`, named lines and areas, the shorthands `grid-template`, `grid`, `grid-row`, `grid-column` and `grid-area`,
automatic placement by rows or columns (also `dense`) with implicit tracks, gaps, and `justify-*`, `align-*` and `place-*` for
the tracks and the items. A row moves to the next page whole when it fits there, else it breaks inside its items; forced
breaks of items apply to their row. The text keeps the order of the document. `subgrid` is reported and not applied.
`place-content`, `place-items` and `place-self` also apply to flexbox.

### Decimal tabs and words wider than their line in PDF

A decimal tab stop lines up the last "." or "," of the text after it, as .NET does; before, the text ended at the stop. A word
wider than its line is split piece by piece to the width of the line it lands on, and a piece that wraps goes whole onto the
next line, as in .NET; before, a column narrower than a letter took every letter on a line of its own.

### Arrowhead sizes and VML lines

`startArrowWidth`, `startArrowLength`, `endArrowWidth` and `endArrowLength` (`ShapeArrowSize.small`, `.medium`, `.large`) size
an arrowhead at two, three or five times the line, as Word's `w` and `len` do; DOCX reads and writes them, ODT the width of the
marker (its length follows the width; a length of its own is reported). The PDF now stops a straight line under a filled
triangle or stealth head. The DOCX reader reads a VML line (`v:line`) with its colour, width, dash and arrowheads.

### References without a target

The writers report an internal link (`#name`), a page reference or a `REF` field whose bookmark is missing, and DOCX and ODT
also one that points into a header or footer, which Word and LibreOffice cannot jump to. The reference is written as it is.
The PDF gives a bookmark that only a header or footer declares a destination on the first page the band is drawn on, so links
and page references to it work there.

### Labels on lines and connectors

A `DrawingShape` of kind `.line` or `.freeform` may now hold `content`: its label, drawn in the PDF as wide as its longest
line and centred on the middle of its bounding box, as LibreOffice draws the text of a connector. `labelHorizontalAlignment`,
`labelVerticalAlignment`, `labelOffsetX` and `labelOffsetY` place it elsewhere in the box, as LibreOffice's text area alignment
and padding do. The ODT reader reads the text of lines, connectors, measure lines, paths, polylines and polygons as the label
(it used to report the text of a line as not mapped and turned a path with text into a rectangular text box), the DOCX reader
the text of a line or a custom path. ODT writes label and placement back, DOCX the label and reports the placement as not
written. In a positioned area the HTML writer places the label as its own box, so it is no longer clipped.

### Arrowheads on lines

`DrawingShape` has `startArrow` and `endArrow` (`ShapeArrow.none`, `.triangle`, `.stealth`, `.diamond`, `.oval`, `.open`) for a
line or an open freeform. DOCX reads and writes them as `a:headEnd` and `a:tailEnd`, ODT as markers named as LibreOffice names
its own, and the PDF draws them in the outline colour, three times as wide as the line and at least 0.2 cm. They used to be
dropped when reading. The HTML writer reports them as not written.

### Text boxes from RTF

The RTF reader reads a text box (`\shp` with `\shptxt`, as Word and LibreOffice write it) as a floating `DrawingShape` of
kind `textBox` before the paragraph it is anchored in: its size, place, wrapping, fill, outline and paragraphs. It used to be
left out with a warning. A table or picture in a text box is still left out and reported; the RTF writer still leaves shapes out.

### Closer to Reglet for .NET

- **Fixed:** ODT did not write the starting page number of a section (`Section.pageNumberStart`) and reported it as left
  out; it now stands on the first paragraph or table of the section, as in Reglet for .NET.
- **Fixed:** in ODT a table inside a table cell took its percent width of the page instead of the outer table.
- **Fixed:** in the PDF a bookmark pointed at the top of its paragraph, and a bookmark alone in an empty paragraph was no target
  at all; it now points at the top of its line, as index marks and captions do.
- Link targets in the PDF are written as Reglet for .NET writes them: scheme and host in lower case, an international host as
  punycode, "/" for an empty path. A character outside the BMP in a standard font becomes two "?" as there.
- A creation date without a time zone in DOCX is local time, as in Reglet for .NET and Java.
- A justified line with a tab no longer runs over the margin: only the word gaps after its last tab widen.

### JPEGs the PDF cannot take as they are

- A CMYK JPEG in PDF/A no longer stops the PDF: it is written as RGB, the colours as the pages are drawn (PDF/A's sRGB output
  intent allows no DeviceCMYK). It used to throw `UnsupportedFeatureException`.
- A JPEG with another number of components than 1, 3 or 4, or a CMYK one in PDF/A that cannot be decoded, leaves its place empty
  with a warning, as a damaged PNG; `UnsupportedContentBehavior.Fail` refuses it.

### Pictures written once

- **Fixed:** a picture could be drawn in the place of another: the PDF writer kept its pictures by the address of a block that was
  freed after use, so a later block at that address got the earlier picture. Pictures are now kept by their bytes.
- A picture that stands twice in a document, as two `ImageBlock`s or two `<img>` with the same data, is written once into the PDF.

### CSS fallbacks in HTML

- **Fixed:** an invalid or unsupported value no longer takes away the valid one before it: `width: 300px; width: min(100%, 20em)`
  gives 300 px, as in a browser that does not know `min()`. The last value used to win before it was checked, also across rules
  and against the `style` attribute. A gradient in `background` leaves the colour before it.
- A shorthand with a wrong word (`border: 1px sold red`) is left out whole, as in a browser; a link with an invalid `color` stays blue.
- `!important` in a `style` attribute no longer makes its value invalid; it still has no priority of its own.
- `HtmlDocumentReader` keeps the value before one with a function it does not know, such as `calc()` or `rgba()`.

### Shapes and text boxes of ODT files

- Groups (`draw:g`) are read as a `PositionedArea` with their text, shapes, pictures and form fields; they were dropped.
  A group from DOCX now survives DOCX to ODT and back.
- Custom shapes (the shapes of LibreOffice's drawing toolbar) are read with their outline, equations included; so are
  polygons, polylines, connectors with their bends, and paths with relative commands. They were dropped, with their text.
  A shape with text becomes a rectangular text box, as from DOCX. Connector labels and arrowheads are not read.
- Text frames without a fixed height, the usual kind in LibreOffice (frames with a caption, for example), are read; they
  were dropped. Their height is estimated from the text.
- Empty paragraphs are kept, as from DOCX, also in cells, lists and text boxes: they were dropped, so the text below moved
  up and floating frames could overlap. The bare paragraph of an empty cell, header or footer is still left out.
- The border and the background of a text frame are read, and the fill and outline a shape takes from the defaults of the
  document. Lines that rise from left to right keep their direction; shapes moved, turned and scaled in one are placed right.

### Text boxes of DOCX and ODT files

- A picture in a text box is read, and lists, tables and boxes in it give their paragraphs (reported); they were dropped.
- An empty numbered paragraph of DOCX keeps its number.

### PDF

- Shapes and text boxes in table cells are drawn (reported and left out before), and turned shapes of a group are turned.
- A PNG with damaged data no longer stops the whole PDF (also HTML laid out with CSS, page images and XPS): its place stays
  empty and a warning names it. `unsupportedContent: .fail` refuses it as before, now with `RegletError.unsupported`.

### Fonts

- `FontCollection.fromSystem` no longer keeps every installed font in memory, about a gigabyte on macOS: a font is read when
  it is first used and stays from then on. This also applies to drawing PDF pages and writing XPS without fonts of your own.
  A font removed before its first use makes the writers throw `RegletError.font`. `fromDirectory` still loads its fonts at once.

## 1.17.0

Faults found by reading about 5,000 real files (the test files of Apache POI, the Open XML SDK and LibreOffice).

### Landscape pages

- **Fixed:** landscape pages of DOCX and ODT files were read turned twice: converted to PDF, or written again after a
  change, they came out in portrait. `Section.pageSize` of a document read is now the upright size, with
  `orientation` saying how it lies, as for documents built in code.

### Shape groups

- Groups of shapes and drawing canvases in DOCX (also those of Word 2007 and older, from which only the text boxes are
  read) are read as a `PositionedArea` with their text, shapes and pictures; they were dropped.
- **New:** a `PositionedArea` can float: `wrap`, `offsetX`, `offsetY`, the anchors and the alignments of `DrawingShape`.
  PDF, DOCX and ODT write it so; HTML keeps it in the text flow (reported).
- The lines of an invisible text box Word does not break are no longer broken and cut off. Lines that rise from left to
  right keep their direction. Two floating shapes in ODT that differ only in their alignment keep their own places.

### Reading DOCX

- Table rows and cells inside content controls (`w:sdt`) or custom XML are read; they were dropped, mostly without a
  warning. A template table whose rows all stand in content controls is no longer removed as empty.
- "Strict Open XML" documents are read (they were refused with "contains no w:body"). A changed document is written
  as an ordinary (transitional) DOCX.
- Text boxes of Word 2007 and older (VML) are read with their size, position, wrapping and colours.
- A vertically merged cell without a cell above it keeps its content, and grid columns no cell reaches no longer stop
  the table from being written to ODT, RTF and PDF.
- `w:jc` and tab stops with the value `end` are right-aligned.
- A table whose grid has fewer columns than its rows gets a width for every column; it could not be written to ODT, RTF
  and PDF.

### DOCX and RTF

- A heading as the first block of a list item (numbered headings from ODT) carries the number; it had none, and an empty
  numbered paragraph followed. A picture in the text of a note or text box no longer stops DOCX or ODT from being written.

### ODT

- A list that starts at level 2 or deeper, as Word's numbered headings do, is written and read at its level ("1.1.1"
  had become "1"). Paragraphs of a `text:list-header` are read.
- Headers and footers of the first or of left pages show in LibreOffice also when the section has no general one.
- Style names ODF does not allow ("1Char") are encoded with the name itself as display name; a field holds only text; a
  table with merged cells after a page break is written.
- A column break is written as `fo:break-before="column"` and a property field with `text:name`; both were invalid.
- The text of a rectangle is read (as a text box), and so are lists and tables in notes, as their paragraphs; text in
  other shapes is reported.
- Documents with tab stops or borders among their defaults, and changed ODT files with parts of no media type, are written.

### PDF and plain text

- CMYK JPEGs are embedded (not in PDF/A, whose output intent is sRGB).
- **Changed:** plain text also holds the text of lists, nested tables and boxes in table cells, of text boxes,
  form fields, field results and the entries of a table of contents.

### Found by comparing with the .NET library

The models both libraries read from 3,723 DOCX and ODT files and the packages they write were compared.

- **Fixed:** the result of a simple field (`w:fldSimple`) was lost when reading DOCX; property and variable names with
  spaces were cut at the first one, when reading and when writing.
- **Fixed:** links in headers, footers and notes were not links in DOCX.
- **Fixed:** a cell merged over columns and rows continued in DOCX with one cell per column instead of one of its width,
  and tables in which only a row below a merged cell reaches the last column could not be written to DOCX, ODT and PDF.
- Tables with both a percent width and column widths get the widths of the .NET library in DOCX and ODT.
- Line ends inside XML text (CR LF) are read as one line feed, as XML says.

## 1.16.1

### HTML to PDF: line breaks, clipping and page breaks

- A `<br>` directly in a flex container belongs to the text around it: `A<br>B` is one item on two lines, not items side
  by side.
- Content clipped away by `overflow` below a box's height no longer adds empty pages.
- Forced page breaks apply inside flex items: the item breaks there beside its neighbours, and what follows the
  container comes after it. `break-before` on a container's first item and `break-after` on its last are the
  container's, also through nested containers. Not applied, as before, inside table cells, floats and inline-blocks, and
  inside the items of a wrapping column.
- More than three flex containers nested on a page break: what follows them no longer stands on an earlier page.

## 1.16.0

### Flexbox in HTML to PDF

`HtmlPdfWriter` lays out `display: flex` and `inline-flex` as css-flexbox-1 says instead of as blocks: items along
a row or a column, sized with `flex-grow`, `flex-shrink` and `flex-basis` (and the `flex` shorthand),
placed with `justify-content`, `align-items`, `align-self`, `gap` and auto margins, stretched to the line, and kept
at their content's minimum width. Text directly in a container is an item of its own, and list items keep their
markers. An item that is itself a flex container lays out in the height it is stretched to, so a card's foot with
`margin-top: auto` sits at the bottom. `flex-wrap` (also `wrap-reverse`) puts the items on several lines in rows and
columns, shared out by `align-content`; `order` moves boxes while the reading order (tagged PDF) and the drawing order
stay the document's; `align-items: baseline` sets items on one baseline. A line that crosses a page break moves to the
next page whole when it fits there, else breaks inside its items, and a column breaks between and inside its items as
blocks do; `break-before` and `break-after` on items start new pages (steps 14a to 14c of the .NET library's phase 14). A link laid out as a block (`<a
style="display: block">`, or an `<a>` as a flex item) now keeps its link.

### List labels and legal numbering

`NumberingLevel.label` keeps a level's marker text: for a numbered level a pattern in which `%1` to `%9` stand for the
numbers of levels 1 to 9 (`"ARTICLE %1."`, `"Section %1.%2"`, `"(%3)"`), for a bullet level the bullet character.
`NumberingLevel.legalNumbering` is Word's legal numbering (`w:isLgl`: the numbers of the levels above in Arabic,
"Section 1.01" under "ARTICLE I"), `ListNumberFormat.decimalZero` gives 01, 02, 10. nil keeps `"%N."` and the
writer's bullets, so ordinary numbering reads and writes as before. DOCX (`w:lvlText`, `w:isLgl`, `decimalZero`) and
RTF (`\leveltext`, `\levellegal`, `\levelnfc22`) keep everything; ODT keeps the text around the numbers, the levels
shown and the bullet (ODF has no legal numbering). The PDF, RTF and plain text draw the labels, also in table cells.
Bullets Word draws from Symbol or Wingdings private-use characters become the Unicode characters they show. A level
text is cut to 255 characters when read.

### List indents as Word lays them out

`NumberingLevel.leftIndent` and `firstLineIndent` keep a level's own indents (DOCX `w:ind`, RTF `\listlevel \li\fi`,
ODT list-level margins); nil means 0.5 inch per level with a 0.25 inch hanging indent. **Changed:** the paragraphs of
a `ListItem` state their indents against the level's: a paragraph's `leftIndent` adds to the level's and a first-line
indent replaces the level's, in the DOCX, RTF, ODT and PDF writers alike. Up to 1.15 the DOCX writer took a numbered
paragraph's own left indent as its whole indent (further paragraphs of the item already added the level's). Also: a
list that names a list style (`w:numStyleLink`) takes that style's levels, Word 6 legacy numbering (`w:legacy`) keeps
what follows the number, `ParagraphStyle.markBold` makes the number bold as Word's paragraph mark does, an item that
only holds nested lists has no number of its own (DOCX, RTF, PDF), and an item goes to the list of its own level when a
list starts at a deeper level.

### Tables of contents

`TableOfContents.entries` holds the entries a document showed: the DOCX reader reads a TOC field over several
paragraphs (also with many unfinished fields, in one pass), the RTF reader one written so, the ODT reader
`text:table-of-content`. DOCX and RTF write the entries as the field's result, so a copy shows
the entries and page numbers the source showed until the field is updated. `PageRefField.result` keeps a cached page
number through DOCX, RTF and ODT. `Section.pageNumberFormat` (DOCX `w:pgNumType`, RTF `\pgnlcrm` and kin) numbers
pages i, ii, iii and the like, also in the PDF.

### Import and conversion fixes

- RTF: the style sheet's paragraph styles are kept as named styles, and paragraphs state only what differs from their
  style; a heading keeps the style it names. Character styles are written to the style sheet and referred to with `\cs`.
- `DocumentDefaults.addParagraphSpacing`: whether the space after a paragraph and the space before the next add up
  (DOCX `w:doNotUseHTMLParagraphAutoSpacing`, RTF `\htmautsp`); false is the larger of the two, as Word lays out a
  document without the setting.
- ODT: LibreOffice's names for Word's built-in styles ("Text body", "Quotations", "Contents 1") become Word's styles
  in DOCX; a Word document's own style of such a name keeps its id. A tenth list level no longer replaces the first.
- `DateField.format` keeps the date picture (DOCX `\@`, ODT date styles); bookmark references keep their number format.
- DOCX: no empty `w:tabs`; an empty tab list clears the stops of the paragraph's style.

### Character spacing reset after text

PDF: text after letter-spacing (CSS) or character spacing (Word), horizontal scaling or synthetic bold is no longer
spaced, scaled or only stroked as well; these are text state the PDF keeps past the text object, and are now reset.

### Missing glyphs in PDF/A and PDF/UA

As in the .NET library, PDF/A and PDF/UA files no longer draw the replacement glyph: text that the embedded font has
no glyph for makes the write fail with `RegletError.unsupported` (other PDFs keep drawing it and warn). Invisible
characters the font lacks (soft hyphen, zero-width space, byte order mark, control characters) are left out instead of
drawn. A Unicode line or paragraph separator (U+2028, U+2029) and `\r\n` in a text run now break the line.

## 1.15.0

### PDF/UA

`PdfWriteOptions(pdfUA: true)` claims PDF/UA-1 in the XMP metadata (`pdfuaid:part`; with PDF/A also the extension
schema PDF/A asks for). PDF/UA wants every font embedded: give the fonts in `PdfWriteOptions.fontCollection` (or
`fonts`, empty key for the default font). Text in a standard font (Helvetica, Times, Courier), which cannot be embedded,
is still written, but the file then does not claim PDF/UA and says so in a warning. A missing title or language and
images without alternative text are reported. It works for the document writer, `PdfCanvas` and `HtmlPdfWriter`
(`HtmlPdfOptions.pdf`). A metadata edit with `PdfRewriter` keeps the claim; merged or extracted pages drop it, also
from a compressed XMP, because they lose the structure tree. With `HtmlPdfWriter` register the fonts under the CSS
family names (`Times New Roman` for the default style sheet).

### Running headers in HTML to PDF

`HtmlPdfWriter` sets running headers and footers as CSS Generated Content for Paged Media says: `string-set` on an
element assigns a named string (strings, `content()` for the element's text, `attr()`, several names separated by
commas, on block, inline and row elements; a value is cut at 1,000 characters), and `string(name)` in the `content` of a
margin box shows it. `content(before)`, `content(after)` and assignments on row groups are reported and left out. The keywords
`first` (default), `start`, `last` and `first-except` choose among the assignments on a page; a page without one shows
the last value before it.

### Page size and margins per page in HTML to PDF

An `@page` rule with a selector now gives its pages their own `size` and margins: `@page :first`, `:left`, `:right`
and named pages (`@page wide { size: A4 landscape }` with `page: wide` on an element), by specificity and then in
document order. Each page holds the height of its own page area, so a first page with a taller top margin holds less;
mirrored margins for binding move the flow to each page's left margin. A named page of another width, such as a
landscape page for a wide table, lays its content out in its own width; the boxes around it continue on both sides as
over a page break. Other pages whose area is wider or narrower (a `:left` page narrower than a `:right` one) keep the
width of the page their content starts on, with a warning.

### Fixes

- PDF/A (and now PDF/UA) with fonts only for named families no longer fails at every page start: the footnote font is
  looked up only when there are footnotes.
- `HtmlPdfWriter` takes the first `<title>` in tree order as the document title, also one the parser put into the
  body (a document without `<head>`), and no longer one inside SVG, MathML or a template; `HtmlDocumentReader` skips
  those too.

## 1.14.0

The Swift port follows Reglet 1.14.0 (.NET): the conversion engine of ADR-0053, phases 1 to 10.

### Markdown and plain text

Reglet reads and writes Markdown and plain text, as a new target `RegletMarkdown` that the facade includes. Convert in
either direction with the file extension:

```swift
let read = try DocumentReader.read("README.md")
try DocumentWriter.write(read.document, toFile: "README.pdf")

try DocumentWriter.write(try DocumentReader.read("report.docx").document, toFile: "report.md")
```

- **Reading** follows CommonMark 0.31.2 (651 of the 652 examples of the spec pass) with GitHub's tables,
  strikethrough, task lists and autolinks. A thematic break (`---`) is a page break, a block quote an indented
  paragraph, a code block a paragraph in a monospaced font. Images are read from `data:` URIs only; nothing is fetched.
- **Writing** gives headings, bold, italic, strikethrough, code, links, nested and task lists, code blocks, block
  quotes, pipe tables, images as `data:` URIs and footnotes; what Markdown cannot hold (headers, footers, merged cells)
  is reported.
- **Plain text** (`.txt`) as Word reads and saves it: a line per paragraph, a form feed for a page break, list markers
  and tab-separated table cells.
- The MCP server's `create_document` now reads full Markdown (block quotes, code blocks, links, task lists) and also
  writes `.md` and `.txt`; `convert_document` and `read_document` take `.md` and `.txt`.

### Word XML (Flat OPC)

Word's "Word XML Document" (`.xml`), a DOCX package as one XML file, is read and written like DOCX
(`DocumentFormat.flatOpc`, `DocxWriteOptions.flatOpc`). `DocxFlatOpc.toDocx` and `fromDocx` convert between the two part
by part, without changing anything.

### BMP, GIF and TIFF pictures

Pictures in BMP, GIF and TIFF are read as PNG, so every writer takes them: in DOCX, ODT, HTML and Markdown sources,
and with `ImageConversion.toPng(bytes)` for your own files. A GIF gives its first frame, a TIFF its first page.

### RTF

Documents are written as RTF, with a new target `RegletRtf` that the facade includes (ADR-0053 phase 4):

```swift
try DocumentWriter.write(try DocumentReader.read("report.docx").document, toFile: "report.rtf")
```

Formatting, styles, lists, tables with merged and nested cells, pictures, links, fields, footnotes, comments, tracked
changes, headers, footers and sections come through; LibreOffice and TextEdit read them. What RTF has no form for here
(charts, equations, shapes, form fields) is reported. Reading RTF follows in a later release.

The plain text writer now numbers list items in the format and from the start of their level (`a.`, `II.`, `5.`), and
continues a list of the same numbering, as Word saves plain text; it numbered every list `1.`, `2.` before.

### PDF pages as images

A new module `RegletImaging` draws PDF pages as PNG images with Reglet's own renderer, any PDF, not only Reglet's, and
the pages of any document as Reglet lays it out as PDF (ADR-0053 phase 7):

```swift
let image = try PdfRasterizer.renderPage(pdfBytes, pageNumber: 1, options: PdfRasterOptions(resolution: 150))
try Data(image.png).write(to: URL(fileURLWithPath: "page-1.png"))

let document = try DocumentReader.read("letter.docx").document
let pages = try DocumentRasterizer.renderPages(document, options: PdfRasterOptions(resolution: 150))
```

- Shapes: filled and stroked paths with anti-aliasing, both fill rules, caps, joins, dashes and hairlines, clipping,
  form XObjects, annotation appearances (form fields, stamps), grey, RGB, CMYK, ICC-based, indexed, Lab, CalRGB and
  CalGray colours, constant opacity, the crop box and `/Rotate`.
- Text in embedded TrueType, CFF, Type 1 and Type 3 fonts, simple and composite, with the text state, all rendering
  modes (text as a clip too) and vertical writing. Fonts the PDF names but does not embed, as Helvetica, Times and
  Courier in Reglet's own PDFs, are drawn with an installed font of the same family or class, stretched to the PDF's
  widths: `PdfRasterOptions.fontCollection`, by default the system's fonts (read once); `FontCollection.empty` leaves
  such text out with a warning.
- Images (JPEG, JPEG 2000, JBIG2 and CCITT fax decoded) with their masks, shadings of all seven types, tiling patterns
  laid out as poppler lays them out, spot colours through their tint transforms, blend modes, soft masks and
  transparency groups (knockout groups too), composed as poppler draws them.
- Documents (DOCX, ODT, HTML, RTF, Markdown or built in code) through `DocumentRasterizer`: laid out by the PDF writer,
  then drawn; the writer's warnings come with the pages.
- A page has a work limit, so a crafted file cannot keep it busy.
- The MCP server has a tool for it: `render_page`, for a PDF or any document it reads.

### XPS

Documents are written as XPS, laid out as their PDF (`RegletImaging`, ADR-0053 phase 8):

```swift
let result = try XpsDocumentWriter.write(try DocumentReader.read("letter.docx").document, toFile: "letter.xps")
```

- Paths, strokes, clips and images are XPS elements; text is searchable `Glyphs` in TrueType fonts: the PDF's embedded
  fonts, or for the standard fonts an installed font, subset to the glyphs shown and stretched to the PDF's widths.
- Links, bookmarks, the outline and the document properties come along.
- What XPS cannot draw (shadings, patterns, soft masks, transparency groups) is an image at 192 dpi in its place; blend
  modes are reported.
- The MCP server's `convert_document` writes `.xps`.

### Word 97–2003 (DOC)

Word's binary `.doc` files are read, as a new module `RegletDoc` that the facade includes (ADR-0053 phase 9):

```swift
let read = try DocumentReader.read("old-letter.doc")
try DocumentWriter.write(read.document, toFile: "old-letter.docx")
```

- Text with character and paragraph formatting, styles and headings, lists, tables with merged and nested cells and
  cell shading, pictures (inline and floating; PNG, JPEG, EMF, WMF, DIB, TIFF), links and other fields with their
  result, bookmarks, footnotes and endnotes, comments, tracked changes, headers, footers, sections and the document
  properties.
- Encrypted files and Word 6.0/95 files are refused with a clear message. DOC is not written; write DOCX instead.
- The MCP server's `convert_document` and `read_document` take `.doc`.

### HTML to PDF with a CSS layout

HTML is laid out with CSS as a browser prints it, by a new module `RegletCss` that the facade does not include
(ADR-0053 phase 10), not mapped to the document model as `DocumentReader` does:

```swift
var pdf: [UInt8] = []
let result = try HtmlPdfWriter.write(try String(contentsOfFile: "note.html", encoding: .utf8), to: &pdf)
```

- Blocks and inline text with margins that collapse, padding, borders, backgrounds and rounded corners; text with its
  font, size, weight, colour, line height, alignment and justification, decorations and inline backgrounds; lists;
  images from `data:` URIs; links.
- Pages from `@page` (size and margins; A4 with 10 mm margins by default), forced page breaks, `break-inside: avoid`,
  orphans and widows; a box that breaks keeps its background on both pages.
- Tables: rows and cells (also without `<tr>` or `<tbody>`), `colspan` and `rowspan`, column widths from the content
  or given (`width`, percentages, `<col>`, `table-layout: fixed`), separated borders with spacing or collapsed borders,
  captions, cells aligned in the middle or at the bottom, and the attributes of HTML 4 (`border`, `cellpadding`,
  `cellspacing`, `align`, `valign`, `bgcolor`). Over pages a row moves whole and the header repeats on every page.
- Floats (`float`, also `align` on pictures and tables) with the text flowing around them, `clear` (also
  `<br clear>`), `inline-block` and `inline-table` on the line, and boxes that hold their floats (`overflow`,
  `display: flow-root`). Positioned boxes: `relative`, `absolute` (against the nearest positioned ancestor), `fixed`
  (on every page), `z-index`, and `overflow: hidden` clipping.
- Pages: headers and footers from the `@page` margin boxes (`@top-center` and the others) with page numbers
  (`counter(page)`, `counter(pages)`), different ones on the first, left and right pages (`:first`, `:left`, `:right`),
  and named pages (`page: chapter` starts a page whose margin boxes come from `@page chapter`).
- A tagged PDF: headings, paragraphs, lists, tables, figures (with their `alt` text) and links in the order of the
  document, for screen readers and accessibility checks; headers and footers are artifacts.
- The MCP server's `convert_document` lays HTML out this way when it writes PDF, and `render_page` draws HTML pages so.

### HTML

- `page-break-before`/`page-break-after: always` (and `break-before`/`break-after: page`) are read as page breaks, so
  the page breaks the HTML writer writes come back.

### Hardening and fixes from a code audit

- **PDF forms:** `PdfForm.fill` and `flatten` number new objects above every object of the file (a `/Size` that was
  too small let them replace existing objects), fill every field of the same name, take a check box state such as `1`
  literally before the words for "on", stay linear for long multiline values and repeated widgets, and warn when the
  file is signed or certified.
- **PDF pages as images and text extraction:** crafted JBIG2 and JPEG 2000 images, font width and ToUnicode tables,
  strokes, meshes, tiles and sampled functions are bound by the page's limits before memory is taken; a damaged
  content stream keeps what was drawn before the damage; large lossless JPEG 2000 pictures are no longer left out; a
  JPEG that ends inside a marker is kept and narrow chroma planes are upsampled as libjpeg does.
- **Pictures:** BMP, GIF and TIFF pictures of one document decode to at most a billion pixels in total; TIFF strips
  and tags and the points of an EMF or WMF record are bounded.
- **HTML:** style sheets with many at-rules or long class lists stay fast; `<a href=" ">` and positions of
  non-finite size no longer end the read with an error.
- **Markdown:** many tables, long runs of blank lines in HTML blocks and long emphasis runs stay fast; the writer keeps
  a lone carriage return, a table inside a cell, adjacent bold and italic runs and code with `|` or `\` in a cell
  intact through a round trip.
- **RTF:** link targets with a backslash and keywords with spaces survive a round trip.
- **Mail merge:** `MergeDataSource.fromXml` finds a named row element in a file with a default namespace.
- **Flat OPC:** part names with a colon are refused.
- **MCP server:** `read_workbook` takes `max_characters` (20,000 by default); `merge_pdfs`, `extract_pdf_pages` and
  `render_page` write only `.pdf` or `.png` files.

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
