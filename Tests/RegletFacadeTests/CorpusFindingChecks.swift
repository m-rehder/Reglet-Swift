import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletPdf
import RegletValidation
import RegletImaging

/// Faults found with real Word and LibreOffice files (Apache POI, Open-XML-SDK, LibreOffice): each one in its smallest
/// form. Port of the .NET `CorpusFindingChecks`.
final class CorpusFindingChecks: XCTestCase {
    private static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let odf = "xmlns:office='urn:oasis:names:tc:opendocument:xmlns:office:1.0' xmlns:text='urn:oasis:names:tc:opendocument:xmlns:text:1.0'"
        + " xmlns:draw='urn:oasis:names:tc:opendocument:xmlns:drawing:1.0' xmlns:svg='urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0'"
        + " xmlns:style='urn:oasis:names:tc:opendocument:xmlns:style:1.0' xmlns:table='urn:oasis:names:tc:opendocument:xmlns:table:1.0'"
        + " xmlns:fo='urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0'"

    private func pt(_ points: Double) throws -> Length { try Length(points: points) }
    private func run(_ text: String) -> Paragraph { Paragraph(TextRun(text: text)) }
    private func p(_ text: String) -> String { "<w:p><w:r><w:t>\(text)</w:t></w:r></w:p>" }
    private func cell(_ text: String, _ properties: String = "") -> String { "<w:tc><w:tcPr>\(properties)</w:tcPr>\(p(text))</w:tc>" }
    private func control(_ content: String) -> String { "<w:sdt><w:sdtPr/><w:sdtContent>\(content)</w:sdtContent></w:sdt>" }

    private func readDocx(_ xml: String) throws -> ReadResult {
        try DocumentReader.read(ListIndentChecks.package([("word/document.xml", xml)]), format: .docx)
    }

    private func docx(_ body: String) throws -> PortableDocument {
        try readDocx("<w:document xmlns:w='\(Self.w)'><w:body>\(body)</w:body></w:document>").document
    }

    private func readOdt(_ body: String, defaults: String = "") throws -> ReadResult {
        let styles = "<office:automatic-styles><style:style style:name='g' style:family='graphic'><style:graphic-properties style:wrap='run-through' style:run-through='foreground' style:horizontal-pos='from-left' style:horizontal-rel='page'/></style:style>"
            + "<style:style style:name='s' style:family='graphic'><style:graphic-properties draw:fill='solid' draw:fill-color='#ff0000'/></style:style>"
            + "<style:style style:name='f' style:family='graphic'><style:graphic-properties fo:border='2pt dashed #0000ff' fo:background-color='#00ff00'/></style:style></office:automatic-styles>"
        return try DocumentReader.read(ListIndentChecks.package([
            ("styles.xml", "<office:document-styles \(Self.odf)><office:styles>\(defaults)</office:styles></office:document-styles>"),
            ("content.xml", "<office:document-content \(Self.odf)>\(styles)<office:body><office:text>\(body)</office:text></office:body></office:document-content>"),
        ]), format: .odt)
    }

    private func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocumentWriter.write(document, to: &output, format: format)
        return output
    }

    private func through(_ document: PortableDocument, _ format: DocumentFormat) throws -> PortableDocument {
        try DocumentReader.read(write(document, format), format: format).document
    }

    private func text(_ document: PortableDocument) throws -> String { String(decoding: try write(document, .text), as: UTF8.self) }
    private func entry(_ package: [UInt8], _ name: String) throws -> String { try ListIndentChecks.entry(package, name) }

    private func assertValid(_ package: [UInt8], _ what: String, line: UInt = #line) throws {
        XCTAssertEqual(try DocumentValidator.validate(package).errors.prefix(3).map { "\($0)" }, [], what, line: line)
    }

    /// The blocks in a document with the numbering definition "N" (1, 1.1, 1.1.1).
    private func lists(_ blocks: [Block]) throws -> PortableDocument {
        let levels = try ["%1", "%1.%2", "%1.%2.%3"].map { try NumberingLevel(kind: .number, label: $0) }
        return try PortableDocument(
            DocumentMetadata(), sections: [Section(blocks: blocks)], numbering: [NumberingDefinition(name: "N", levels: levels)])
    }

    private func item(_ text: String, _ level: Int) throws -> ListBlock {
        try ListBlock(numberingName: "N", items: [ListItem(run(text))], nestingLevel: level)
    }

    func testReadsRowsAndCellsInContentControls() throws {
        let read = try docx("<w:tbl><w:tblGrid><w:gridCol w:w='2000'/><w:gridCol w:w='2000'/></w:tblGrid><w:tr>\(cell("a"))\(control(cell("b")))</w:tr>"
            + control("<w:tr>\(cell("c"))<w:customXml>\(cell("d"))</w:customXml></w:tr>") + "</w:tbl>")
        XCTAssertEqual((read.sections[0].blocks[0] as? TableBlock)?.rows.map(\.cells.count), [2, 2])
        XCTAssertEqual(try text(read), "a\tb\nc\td\n")
    }

    /// A continued merge with nothing above it keeps its cell; a real one is still covered.
    func testReadsOrphanMergesAndSurplusGridColumns() throws {
        let read = try docx("<w:tbl><w:tblGrid><w:gridCol w:w='2000'/><w:gridCol w:w='2000'/><w:gridCol w:w='900'/></w:tblGrid>"
            + "<w:tr>\(cell("a", "<w:vMerge/>"))\(cell("b", "<w:vMerge w:val='restart'/>"))</w:tr>"
            + "<w:tr>\(cell("", "<w:vMerge/>"))\(cell("", "<w:vMerge/>"))</w:tr></w:tbl>")
        let table = try XCTUnwrap(read.sections[0].blocks[0] as? TableBlock)
        XCTAssertEqual(table.rows.map { $0.cells.map(\.rowSpan) }, [[2, 2], []])
        XCTAssertEqual(table.columnWidths?.count, 2, "a grid column without cells is left out")
        for format in [DocumentFormat.odt, .rtf, .pdf] { XCTAssertFalse(try write(read, format).isEmpty, "\(format)") }

        // A column only rows below a merged cell reach, and a grid that is too short and too wide.
        let short = try docx("<w:tbl><w:tblGrid><w:gridCol w:w='20000'/></w:tblGrid><w:tr>\(cell("a", "<w:vMerge w:val='restart'/>"))\(cell("b"))</w:tr>"
            + "<w:tr>\(cell("", "<w:vMerge/>"))\(cell("c"))\(cell("d"))</w:tr></w:tbl>")
        XCTAssertEqual((short.sections[0].blocks[0] as? TableBlock)?.columnWidths?.count, 3, "every column has a width")
        for format in [DocumentFormat.odt, .pdf] { XCTAssertFalse(try write(short, format).isEmpty, "\(format)") }
    }

    func testReadsStrictDocuments() throws {
        let read = try readDocx("<w:document xmlns:w='http://purl.oclc.org/ooxml/wordprocessingml/main' w:conformance='strict'><w:body>"
            + "<w:p><w:pPr><w:ind w:start='36pt'/><w:jc w:val='end'/></w:pPr><w:r><w:rPr><w:sz w:val='14pt'/></w:rPr><w:t>Strict</w:t></w:r></w:p>"
            + "<w:tbl><w:tblPr><w:tblW w:w='50%' w:type='pct'/></w:tblPr><w:tblGrid><w:gridCol w:w='100pt'/></w:tblGrid><w:tr>\(cell("x"))</w:tr></w:tbl>"
            + "</w:body></w:document>").document
        let paragraph = try XCTUnwrap(read.sections[0].blocks[0] as? Paragraph), table = try XCTUnwrap(read.sections[0].blocks[1] as? TableBlock)
        XCTAssertEqual(paragraph.style.leftIndent?.points, 36)
        XCTAssertEqual(paragraph.style.alignment, .right)
        XCTAssertEqual((paragraph.inlines[0] as? TextRun)?.fontSize?.points, 14, "a strict font size counts half points")
        XCTAssertEqual(table.widthPercent, 50)
        XCTAssertEqual(table.columnWidths?[0].points, 100)
        XCTAssertFalse(try entry(write(read, .docx), "word/document.xml").contains("purl.oclc.org"), "written as transitional")
    }

    func testReadsVmlTextBoxes() throws {
        func box(_ attributes: String) -> String {
            "<w:p><w:r><w:pict xmlns:v='urn:schemas-microsoft-com:vml' xmlns:w10='urn:schemas-microsoft-com:office:word'><v:shape \(attributes)>"
                + "<v:textbox><w:txbxContent>\(p("In the box"))</w:txbxContent></v:textbox><w10:wrap type='square'/></v:shape></w:pict></w:r></w:p>"
        }
        let shapes = try docx(box("style='position:absolute;margin-left:10pt;margin-top:1in;width:200pt;height:50pt;mso-position-horizontal-relative:page' fillcolor='#9bbb59 [3206]' stroked='f'"))
            .sections[0].blocks.compactMap { $0 as? DrawingShape }
        XCTAssertEqual(shapes.count, 1)
        let shape = try XCTUnwrap(shapes.first)
        XCTAssertTrue(shape.kind == .textBox && shape.width.points == 200 && shape.height.points == 50 && shape.wrap == .square)
        XCTAssertTrue(shape.offsetX?.points == 10 && shape.offsetY?.points == 72 && shape.horizontalRelativeTo == .page, "position")
        XCTAssertEqual(shape.fill, try Color(hex: "9BBB59"))
        XCTAssertTrue(shape.outline == nil && shape.content?.count == 1)

        // In a table cell Word places it against the cell.
        let table = try XCTUnwrap(docx("<w:tbl><w:tr><w:tc>" + box("style='position:absolute;width:9pt;height:9pt;mso-position-horizontal-relative:page;mso-position-vertical-relative:page'")
            + "</w:tc></w:tr></w:tbl>").sections[0].blocks[0] as? TableBlock)
        let inCell = try XCTUnwrap(table.rows[0].cells[0].blocks.compactMap { $0 as? DrawingShape }.first)
        XCTAssertTrue(inCell.horizontalRelativeTo == .column && inCell.verticalRelativeTo == .paragraph)

        // Without a usable size it is reported as before, not guessed.
        let odd = try readDocx("<w:document xmlns:w='\(Self.w)'><w:body>\(box("style='width:x;height:'"))</w:body></w:document>")
        XCTAssertFalse(odd.warnings.isEmpty)
        XCTAssertFalse(odd.document.sections[0].blocks.contains { $0 is DrawingShape })
    }

    /// Word's headings number like this: every paragraph a list of its own at its level.
    func testWritesOdtListsAtTheirLevel() throws {
        let document = try lists([item("a", 1), item("b", 2), item("c", 2), item("d", 3), item("e", 1), item("f", 2)])
        let expected = "1\ta\n\t1.1\tb\n\t1.2\tc\n\t\t1.2.1\td\n2\te\n\t2.1\tf\n"
        XCTAssertEqual(try text(document), expected)
        let odt = try write(document, .odt)
        let read = try DocumentReader.read(odt, format: .odt).document
        XCTAssertEqual(try text(read), expected)
        XCTAssertEqual(read.sections[0].blocks.map { ($0 as? ListBlock)?.nestingLevel }, [1, 2, 2, 3, 1, 2])
        try assertValid(odt, "ODT lists")

        // A numbered level whose label shows no number (old Word lists with "*").
        let star = try PortableDocument(
            DocumentMetadata(), sections: [Section(blocks: [item("a", 1)])],
            numbering: [NumberingDefinition(name: "N", levels: [NumberingLevel(kind: .number, label: "*")])])
        XCTAssertEqual(try text(through(star, .odt)), "*\ta\n")
    }

    /// A list in a cell of a table in a list starts anew.
    func testReadsOdtListsInCellsOfListsFromLevelOne() throws {
        let table = try TableBlock(rows: [TableRow(cells: [TableCell(blocks: [item("in", 1)])])])
        let document = try lists([ListBlock(numberingName: "N", items: [ListItem(blocks: [run("out"), table])])])
        let outer = try XCTUnwrap(through(document, .odt).sections[0].blocks.first as? ListBlock)
        let read = try XCTUnwrap(outer.items[0].blocks.compactMap { $0 as? TableBlock }.first)
        XCTAssertEqual((read.rows[0].cells[0].blocks.first as? ListBlock)?.nestingLevel, 1)
    }

    func testReadsOdtListHeaders() throws {
        let blocks = try readOdt("<text:list><text:list-header><text:p>No number</text:p></text:list-header>"
            + "<text:list-item><text:p>One</text:p></text:list-item></text:list>").document.sections[0].blocks
        XCTAssertEqual(blocks.count, 2)
        XCTAssertTrue(blocks[0] is Paragraph)
        XCTAssertEqual((blocks[1] as? ListBlock)?.items.count, 1)
    }

    func testWritesValidOdtNamesBandsAndFields() throws {
        let style = try ParagraphStyle(styleName: "1 st")
        let section = try Section(
            blocks: [
                Paragraph(TextRun(text: "Styled", characterStyleName: "1Char"), style: style),
                Paragraph(inlines: [Bookmark(name: "Target"), TextRun(text: "t"), BookmarkEnd(name: "Target"), Field(instruction: "REF Target", result: "two words")]),
            ],
            firstHeader: HeaderFooter(run("First")), evenFooter: HeaderFooter(run("Even")))
        let odt = try write(
            PortableDocument(DocumentMetadata(), sections: [section], styles: [style], characterStyles: [CharacterStyle(name: "1Char", bold: true)]), .odt)
        try assertValid(odt, "ODT names, bands and fields")
        let styles = try entry(odt, "styles.xml")
        XCTAssertTrue(styles.contains("style:name=\"_31_Char\" style:display-name=\"1Char\""), "the display name is the name itself")
        XCTAssertTrue(styles.contains("<style:header style:display=\"false\""), "LibreOffice needs the general band")
        let read = try DocumentReader.read(odt, format: .odt).document.sections[0]
        XCTAssertTrue(read.header == nil && read.firstHeader != nil && read.footer == nil && read.evenFooter != nil, "the empty general band is not read")
        XCTAssertEqual(((read.blocks[0] as? Paragraph)?.inlines.first as? TextRun)?.characterStyleName, "_31_Char")
    }

    /// The table after a page break carries a style of its own, whose width counted cells instead of columns.
    func testWritesOdtTableBreaksWithSpans() throws {
        let table = try TableBlock(
            rows: [TableRow(cells: [TableCell(blocks: [run("a")], columnSpan: 2), TableCell("b")])], columnWidths: [pt(50), pt(60), pt(70)])
        try assertValid(write(PortableDocument(DocumentMetadata(), Section(blocks: [run("x"), PageBreak(), table])), .odt), "ODT table after a break")
    }

    func testWritesCmykJpeg() throws {
        // The size header of a four-component JPEG is enough: the PDF takes the data as it is.
        func document(adobe: Bool) throws -> PortableDocument {
            let marker: [UInt8] = adobe ? [0xFF, 0xEE, 0, 14] + Array("Adobe".utf8) + [0, 100, 0, 0, 0, 0, 2] : []
            let frame: [UInt8] = [0xFF, 0xC0, 0, 20, 8, 0, 4, 0, 4, 4, 1, 0x11, 0, 2, 0x11, 0, 3, 0x11, 0, 4, 0x11, 0, 0xFF, 0xD9]
            return try PortableDocument(DocumentMetadata(), Section(blocks: [ImageBlock([0xFF, 0xD8] + marker + frame, mediaType: .jpeg)]))
        }
        XCTAssertTrue(ListIndentChecks.latin1(try write(document(adobe: false), .pdf)).contains("/DeviceCMYK /BitsPerComponent"))
        XCTAssertTrue(ListIndentChecks.latin1(try write(document(adobe: true), .pdf)).contains("/DeviceCMYK /Decode [1 0 1 0 1 0 1 0]"), "Adobe's CMYK is inverted")

        // PDF/A allows no DeviceCMYK with its sRGB output intent: the picture becomes RGB as the page is drawn.
        func written(_ jpeg: [UInt8], pdfA: Bool, fail: Bool = false) throws -> (pdf: [UInt8], warnings: [String]) {
            var options = PdfWriteOptions()
            if pdfA { options.pdfA = .pdfA2b }
            if fail { options.unsupportedContent = .fail }
            var output: [UInt8] = []
            let result = try PdfDocumentWriter.write(
                PortableDocument(DocumentMetadata(), Section(blocks: [ImageBlock(jpeg, mediaType: .jpeg)])), to: &output, options: options)
            return (output, result.warnings.map(\.message))
        }
        func png(_ pdf: [UInt8]) throws -> [UInt8] { try PdfRasterizer.renderPage(pdf, pageNumber: 1, options: PdfRasterOptions(resolution: 72)).png }
        let cmyk = [UInt8](try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/jpeg/cmyk.jpg")))
        let pdfA = try written(cmyk, pdfA: true)
        let text = ListIndentChecks.latin1(pdfA.pdf)
        let same = try png(pdfA.pdf) == png(written(cmyk, pdfA: false).pdf)
        XCTAssertTrue(!text.contains("/DeviceCMYK") && text.contains("/Width 61 /Height 45 /ColorSpace /DeviceRGB") && pdfA.warnings.isEmpty && same,
            "A CMYK JPEG in PDF/A is drawn as without PDF/A")

        // A JPEG of two components, or a CMYK one in PDF/A that cannot be decoded, leaves its place empty and is reported.
        let two: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC0, 0, 14, 8, 0, 4, 0, 4, 2, 1, 0x11, 0, 2, 0x11, 0, 0xFF, 0xD9]
        for (jpeg, pdfA) in [(two, false), (try document(adobe: false).sections[0].blocks.compactMap { $0 as? ImageBlock }[0].data, true)] {
            let left = try written(jpeg, pdfA: pdfA)
            XCTAssertTrue(left.warnings.contains { $0.hasPrefix("PDF: a JPEG image is left out") }
                && ListIndentChecks.latin1(left.pdf).contains("/Subtype /Form /BBox [0 0 1 1]"), "a JPEG that cannot be written is left out: \(left.warnings)")
            XCTAssertThrowsError(try written(jpeg, pdfA: pdfA, fail: true), "fail refuses a JPEG that cannot be written") {
                guard case RegletError.unsupported = $0 else { return XCTFail("\($0)") }
            }
        }
    }

    /// A paragraph with tab stops and formatting of its own over a named style kept only the named style in ODT (.NET 33a6315).
    func testKeepsFormattingWithTabStops() throws {
        func tabs() throws -> ParagraphStyle { try ParagraphStyle(tabStops: [try TabStop(position: try Length(points: 100), alignment: .right)]) }
        XCTAssertTrue(try tabs() == tabs() && tabs().hashValue == tabs().hashValue && tabs() != (try ParagraphStyle(tabStops: [])), "equal tab stops, equal styles")
        let document = try PortableDocument(
            DocumentMetadata(), sections: [Section(blocks: [Paragraph(inlines: [TextRun(text: "centred")], style: tabs().with(styleName: "Mine").with(alignment: .center))])],
            styles: [tabs().with(styleName: "Mine")])
        let docx = try DocumentReader.read(try write(document, .docx), format: .docx).document
        let odt = try DocumentReader.read(try write(docx, .odt), format: .odt).document
        XCTAssertEqual((odt.sections[0].blocks[0] as? Paragraph)?.style.alignment, .center, "the alignment is kept")
    }

    func testWritesPlainTextOfCellsAndBoxes() throws {
        let inner = try TableBlock(rows: [TableRow(cells: [TableCell("in"), TableCell("ner")])])
        let document = try lists([
            TableBlock(rows: [TableRow(cells: [TableCell(blocks: [run("cell"), item("one", 1), inner]), TableCell("next")])]),
            DrawingShape(.textBox, width: pt(90), height: pt(30), content: [run("box")]),
            FormField(.text, name: "name", value: "value"),
            Paragraph(inlines: [TextRun(text: "see "), Field(instruction: "REF x", result: "result")]),
        ])
        XCTAssertEqual(try text(document), "cell 1 one in ner\tnext\nbox\nvalue\nsee result\n")
    }

    func testWritesPicturesAndLinksInBoxesAndNotes() throws {
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        let picture = try ImageBlock([UInt8](png), mediaType: .png, width: pt(10), height: pt(10))
        let box = try DrawingShape(.textBox, width: pt(90), height: pt(60), content: [Paragraph(inlines: [TextRun(text: "x"), InlineImage(picture)])])
        let note = Footnote(Paragraph(inlines: [TextRun(text: "n"), InlineImage(picture), try Hyperlink(target: "https://example.com/", inlines: [TextRun(text: "l")])]))
        for format in [DocumentFormat.docx, .odt] {
            try assertValid(write(lists([box]), format), "a picture in a text box as \(format)")
            try assertValid(write(lists([Paragraph(inlines: [TextRun(text: "x"), note])]), format), "a picture in a note as \(format)")
        }
        let relationships = try entry(write(lists([Paragraph(inlines: [note])]), .docx), "word/_rels/footnotes.xml.rels")
        XCTAssertTrue(relationships.contains("https://example.com/") && relationships.contains("media/"), relationships)
    }

    /// A heading as the first block of an item carries the number (it had none, and an empty numbered paragraph followed).
    func testWritesNumberedHeadings() throws {
        let document = try lists([ListBlock(numberingName: "N", items: ["One", "Two"].map { ListItem(Heading(.level1, inlines: [TextRun(text: $0)])) })])
        let package = try write(document, .docx)
        XCTAssertEqual(try text(DocumentReader.read(package, format: .docx).document), "1\tOne\n2\tTwo\n")
        let xml = try entry(package, "word/document.xml")
        XCTAssertEqual(xml.components(separatedBy: "<w:numPr>").count, 3)
        XCTAssertEqual(xml.components(separatedBy: "<w:p>").count, 3, "no empty numbered paragraph")
        XCTAssertEqual(try text(through(document, .rtf)), "1\tOne\n2\tTwo\n")
    }

    func testWritesOdtColumnBreaksPropertiesAndTabDefaults() throws {
        let section = try Section(blocks: [run("a"), ColumnBreak(), Paragraph(DocPropertyField(name: "Project"))], textColumns: 2)
        let odt = try write(PortableDocument(DocumentMetadata(customProperties: ["Project": "R"]), section), .odt)
        try assertValid(odt, "ODT column break and property field")
        let blocks = try DocumentReader.read(odt, format: .odt).document.sections[0].blocks
        XCTAssertEqual(blocks.count, 3)
        XCTAssertTrue(blocks[1] is ColumnBreak)
        XCTAssertEqual(((blocks[2] as? Paragraph)?.inlines.first as? DocPropertyField)?.name, "Project")

        // Tab stops among the document defaults are child elements; attributes written after them failed.
        let defaults = try DocumentDefaults(fontFamily: "Arial", fontSize: pt(11), paragraphStyle: ParagraphStyle(tabStops: [TabStop(position: pt(90))]))
        try assertValid(write(PortableDocument(DocumentMetadata(), sections: [Section(blocks: [run("x")])], defaults: defaults), .odt), "ODT tab defaults")
    }

    /// Word's "TOC Heading" is based on "heading 1" but states outline level 9 (body text): read as a heading, an ODT table
    /// of contents listed its own title (.NET cc12610). A paragraph's own outline level comes before its style's.
    func testReadsBodyOutlineLevelAsBodyText() throws {
        let styles = "<w:styles xmlns:w='\(Self.w)'>"
            + "<w:style w:type='paragraph' w:styleId='Heading1'><w:name w:val='heading 1'/><w:pPr><w:outlineLvl w:val='0'/></w:pPr></w:style>"
            + "<w:style w:type='paragraph' w:styleId='TOCHeading'><w:name w:val='TOC Heading'/><w:basedOn w:val='Heading1'/><w:pPr><w:outlineLvl w:val='9'/></w:pPr></w:style>"
            + "</w:styles>"
        let body = "<w:document xmlns:w='\(Self.w)'><w:body>"
            + "<w:p><w:pPr><w:pStyle w:val='TOCHeading'/></w:pPr><w:r><w:t>Contents</w:t></w:r></w:p>"
            + "<w:p><w:pPr><w:pStyle w:val='Heading1'/></w:pPr><w:r><w:t>Chapter</w:t></w:r></w:p>"
            + "<w:p><w:pPr><w:pStyle w:val='Heading1'/><w:outlineLvl w:val='9'/></w:pPr><w:r><w:t>Plain</w:t></w:r></w:p>"
            + "<w:p><w:pPr><w:outlineLvl w:val='1'/></w:pPr><w:r><w:t>Direct</w:t></w:r></w:p></w:body></w:document>"
        let rels = "<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'>"
            + "<Relationship Id='rS' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles' Target='styles.xml'/></Relationships>"
        let blocks = try DocumentReader.read(ListIndentChecks.package([
            ("word/document.xml", body), ("word/styles.xml", styles), ("word/_rels/document.xml.rels", rels),
        ]), format: .docx).document.sections[0].blocks
        let kinds = blocks.map { ($0 as? Heading).map { "H\($0.level.rawValue)" } ?? String(describing: type(of: $0)) }
        XCTAssertEqual(kinds, ["Paragraph", "H1", "Paragraph", "H2"])
    }

    /// The ODT writer built the entries of a table of contents from the Heading blocks and dropped the stored ones
    /// (.NET 3e7887a): contents over headings in styles of their own came back empty, numbers and page numbers were lost.
    func testWritesOdtContentsEntries() throws {
        let document = try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [
            TableOfContents(title: "Contents", entries: [Paragraph(TextRun(text: "1\tChapter in its own style\t5")), Paragraph(TextRun(text: "2\tSecond\t9"))]),
            run("Chapter in its own style"),
        ])])
        let back = try DocumentReader.read(write(document, .odt), format: .odt).document
        let toc = try XCTUnwrap(back.sections[0].blocks.compactMap { $0 as? TableOfContents }.first)
        XCTAssertEqual((toc.entries ?? []).map { $0.inlines.compactMap { ($0 as? TextRun)?.text }.joined() },
                       ["1\tChapter in its own style\t5", "2\tSecond\t9"])
    }

    /// A creation or save date, and a locked date, were read as today's date: the date they show was dropped (.NET 75c87c9).
    func testKeepsShownDocumentDates() throws {
        func field(_ code: String, _ shown: String, locked: Bool = false) -> String {
            "<w:r><w:fldChar w:fldCharType='begin'\(locked ? " w:fldLock='1'" : "")/></w:r><w:r><w:instrText>\(code)</w:instrText></w:r>"
                + "<w:r><w:fldChar w:fldCharType='separate'/></w:r><w:r><w:t>\(shown)</w:t></w:r><w:r><w:fldChar w:fldCharType='end'/></w:r>"
        }
        let paragraph = try XCTUnwrap(try docx("<w:p>" + field("CREATEDATE \\@ \"dd.MM.yy\"", "01.02.20")
            + field("DATE \\@ \"dd.MM.yy\"", "05.01.19", locked: true) + field("DATE \\@ \"dd.MM.yy\"", "07.03.21") + "</w:p>").sections[0].blocks[0] as? Paragraph)
        let inlines = paragraph.inlines
        XCTAssertEqual(inlines.count, 3)
        XCTAssertEqual((inlines[0] as? Field)?.result, "01.02.20")
        XCTAssertEqual((inlines[1] as? Field)?.result, "05.01.19")
        XCTAssertTrue(inlines.last is DateField, "DATE stays today's: \(inlines)")
    }

    /// LibreOffice's tdf112122.odt: a meta.xml cut off after its first tag refused the whole document (.NET 6164c66).
    func testReadsOdtWithDamagedMeta() throws {
        let source = try ZipReader(write(lists([item("kept", 1)]), .odt))
        let changed = ZipWriter()
        for part in source.allEntries {
            let data = part.name == "meta.xml" ? Array("<office:document-meta".utf8) : try XCTUnwrap(try source.read(part.name))
            try changed.add(part.name, data)
        }
        let read = try DocumentReader.read(changed.finalize(), format: .odt)
        XCTAssertTrue(String(decoding: try write(read.document, .text), as: UTF8.self).contains("kept"), "an ODT with a damaged meta.xml is read")
        XCTAssertTrue(read.warnings.contains { $0.message.contains("meta.xml") }, "the damaged meta.xml is reported")
    }

    func testKeepsOdtPartsWithoutMediaType() throws {
        let source = try ZipReader(write(lists([item("a", 1)]), .odt))
        let changed = ZipWriter()
        for part in source.allEntries {
            var data = try XCTUnwrap(try source.read(part.name))
            if part.name == "META-INF/manifest.xml" {
                data = Array(String(decoding: data, as: UTF8.self).replacingOccurrences(
                    of: "</manifest:manifest>",
                    with: "<manifest:file-entry manifest:full-path=\"extra.bin\" manifest:media-type=\"\"/></manifest:manifest>").utf8)
            }
            try changed.add(part.name, data)
        }
        try changed.add("extra.bin", [1])
        let read = try DocumentReader.read(changed.finalize(), format: .odt).document
        XCTAssertEqual(try ZipReader(write(read, .odt)).read("extra.bin"), [1])
    }

    func testReadsOdtTextInShapesAndNoteLists() throws {
        let read = try readOdt("<text:p>x<draw:rect svg:width='90pt' svg:height='60pt'><text:p>in shape</text:p></draw:rect>"
            + "<text:note text:note-class='footnote'><text:note-citation>1</text:note-citation><text:note-body><text:list><text:list-item>"
            + "<text:p>in list</text:p></text:list-item></text:list></text:note-body></text:note></text:p>")
        let blocks = read.document.sections[0].blocks
        let shape = try XCTUnwrap(blocks.compactMap { $0 as? DrawingShape }.first)
        XCTAssertEqual(shape.kind, .textBox)
        XCTAssertEqual(((shape.content?.first as? Paragraph)?.inlines.first as? TextRun)?.text, "in shape")
        let note = try XCTUnwrap(blocks.compactMap { $0 as? Paragraph }.flatMap(\.inlines).compactMap { $0 as? Footnote }.first)
        XCTAssertEqual(note.blocks.map { (($0 as? Paragraph)?.inlines.first as? TextRun)?.text }, ["in list"])
        XCTAssertTrue(read.warnings.contains { $0.message.contains("list or table in a note") })
    }

    private func assertItem(
        _ shape: DrawingShape, _ x: Double, _ y: Double, _ width: Double, _ height: Double, _ text: String, line: UInt = #line
    ) {
        for (value, expected) in [(shape.offsetX, x), (shape.offsetY, y), (shape.width, width), (shape.height, height)] {
            XCTAssertEqual(value?.points ?? 0, expected, accuracy: 0.01, text, line: line)
        }
        XCTAssertEqual(((shape.content?.first as? Paragraph)?.inlines.first as? TextRun)?.text, text, line: line)
        XCTAssertEqual(shape.wrap, ImageWrap.none, line: line)
    }

    private func shape(_ x: Int, _ y: Int, _ text: String, alignment: String? = nil) -> String {
        let pPr = alignment.map { "<w:pPr><w:jc w:val='\($0)'/></w:pPr>" } ?? ""
        return "<wps:wsp><wps:spPr><a:xfrm><a:off x='\(x)' y='\(y)'/><a:ext cx='1270000' cy='635000'/></a:xfrm><a:prstGeom prst='rect'/></wps:spPr><wps:txbx><w:txbxContent>"
            + "<w:p>\(pPr)<w:r><w:t>\(text)</w:t></w:r></w:p></w:txbxContent></wps:txbx>\(alignment == nil ? "" : "<wps:bodyPr wrap='none'/>")</wps:wsp>"
    }

    /// A group drawn at half its own coordinates; the nested group moves and doubles its member again.
    private func group(_ first: String) -> String {
        "<a:graphic><a:graphicData uri='http://schemas.microsoft.com/office/word/2010/wordprocessingGroup'><wpg:wgp><wpg:cNvGrpSpPr/>"
            + "<wpg:grpSpPr><a:xfrm><a:off x='0' y='0'/><a:ext cx='2540000' cy='2540000'/><a:chOff x='1270000' y='0'/><a:chExt cx='5080000' cy='5080000'/></a:xfrm></wpg:grpSpPr>"
            + first
            + "<wpg:grpSp><wpg:grpSpPr><a:xfrm><a:off x='1270000' y='2540000'/><a:ext cx='2540000' cy='1270000'/><a:chOff x='0' y='0'/><a:chExt cx='1270000' cy='635000'/></a:xfrm></wpg:grpSpPr>"
            + shape(0, 0, "two") + "</wpg:grpSp></wpg:wgp></a:graphicData></a:graphic>"
    }

    private func drawing(_ inner: String) -> String {
        "<w:p><w:r><w:drawing xmlns:a='http://schemas.openxmlformats.org/drawingml/2006/main' xmlns:wp='http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing'"
            + " xmlns:wps='http://schemas.microsoft.com/office/word/2010/wordprocessingShape' xmlns:wpg='http://schemas.microsoft.com/office/word/2010/wordprocessingGroup'>\(inner)</w:drawing></w:r></w:p>"
    }

    private static let extent = "<wp:extent cx='2540000' cy='2540000'/>"

    func testReadsShapeGroups() throws {
        let one = shape(2540000, 1270000, "one")
        let inline = try docx(drawing("<wp:inline>\(Self.extent)\(group(one))</wp:inline>"))
        XCTAssertEqual(inline.sections[0].blocks.count, 1)
        let area = try XCTUnwrap(inline.sections[0].blocks[0] as? PositionedArea)
        XCTAssertEqual(area.width.points, 200, accuracy: 0.1)
        XCTAssertEqual(area.items.count, 2)
        assertItem(area.items[0], 50, 50, 50, 25, "one")
        assertItem(area.items[1], 0, 100, 100, 50, "two")
        for format in [DocumentFormat.docx, .odt] { try assertValid(write(lists([area]), format), "a shape group as \(format)") }

        // Lines that are not broken in Word need a wider box; centred text grows to both sides, up to the group's edge.
        for alignment in ["left", "center"] {
            let unbroken = shape(2540000, 1270000, "10,000,000", alignment: alignment)
            let box = try XCTUnwrap(docx(drawing("<wp:inline>\(Self.extent)\(group(unbroken))</wp:inline>")).sections[0].blocks[0] as? PositionedArea).items[0]
            XCTAssertGreaterThanOrEqual(box.width.points, 75, alignment)
            let left = try XCTUnwrap(box.offsetX).points
            XCTAssertEqual(alignment == "left" ? left : left + box.width.points / 2, alignment == "left" ? 50 : 75, accuracy: 0.01)
        }
    }

    func testFloatingGroupsKeepTheirPlace() throws {
        let floating = try docx(drawing("<wp:anchor behindDoc='0'><wp:positionH relativeFrom='page'><wp:posOffset>127000</wp:posOffset></wp:positionH>"
            + "<wp:positionV relativeFrom='margin'><wp:align>bottom</wp:align></wp:positionV>\(Self.extent)<wp:wrapNone/>\(group(shape(2540000, 1270000, "one")))</wp:anchor>"))
        func assertFloats(_ document: PortableDocument, line: UInt = #line) throws {
            let area = try XCTUnwrap(document.sections[0].blocks[0] as? PositionedArea, line: line)
            XCTAssertTrue(area.wrap == .inFront && area.horizontalRelativeTo == .page && area.verticalRelativeTo == .margin
                && area.verticalAlignment == .bottom, line: line)
            XCTAssertEqual(area.offsetX?.points ?? 0, 10, accuracy: 0.01, line: line)
            assertItem(area.items[0], 50, 50, 50, 25, "one", line: line)
            assertItem(area.items[1], 0, 100, 100, 50, "two", line: line)
        }
        try assertFloats(floating)
        let written = try lists([floating.sections[0].blocks[0], run("x")])
        let package = try write(written, .docx)
        try assertValid(package, "a floating area as DOCX")
        try assertFloats(DocumentReader.read(package, format: .docx).document)
        let odt = try write(written, .odt)
        try assertValid(odt, "a floating area as ODT")
        let content = try entry(odt, "content.xml")
        XCTAssertTrue(content.contains("style:vertical-pos=\"bottom\"") && content.contains("text:anchor-type=\"paragraph\""))

        // In the PDF it takes no room in the text flow.
        func baseline(_ blocks: [Block]) throws -> String {
            var html: [UInt8] = []
            try PdfDocumentWriter.writeHtml(lists(blocks), to: &html)
            let page = String(decoding: html, as: UTF8.self)
            let match = try XCTUnwrap(page.range(of: #" y="[-\d.]+"[^>]*>last<"#, options: .regularExpression))
            return String(page[match].prefix(while: { $0 != ">" }).split(separator: "\"")[1])
        }
        XCTAssertEqual(try baseline([floating.sections[0].blocks[0], run("last")]), try baseline([try DrawingShape(
            .rectangle, width: pt(10), height: pt(10), wrap: .inFront), run("last")]), "like any floating shape")
    }

    func testReadsVmlGroupsAndRisingLines() throws {
        let vml = "<w:p><w:r><w:pict xmlns:v='urn:schemas-microsoft-com:vml'><v:group style='position:absolute;margin-left:10pt;margin-top:20pt;width:200pt;height:100pt' coordorigin='100,0' coordsize='400,200'>"
            + "<v:rect style='position:absolute;left:200;top:100;width:100;height:50'><v:textbox><w:txbxContent>\(p("old"))</w:txbxContent></v:textbox></v:rect></v:group></w:pict></w:r></w:p>"
        let area = try XCTUnwrap(docx(vml).sections[0].blocks[0] as? PositionedArea)
        XCTAssertTrue(area.wrap == .inFront && area.items.count == 1)
        XCTAssertEqual(area.offsetX?.points ?? 0, 10, accuracy: 0.01)
        XCTAssertEqual(area.offsetY?.points ?? 0, 20, accuracy: 0.01)
        assertItem(area.items[0], 50, 50, 50, 25, "old")

        let line = drawing("<wp:inline>\(Self.extent)<a:graphic><a:graphicData uri='http://schemas.microsoft.com/office/word/2010/wordprocessingShape'>"
            + "<wps:wsp><wps:spPr><a:xfrm flipV='1'/><a:prstGeom prst='line'/></wps:spPr></wps:wsp></a:graphicData></a:graphic></wp:inline>")
        let rising = try XCTUnwrap(docx(line).sections[0].blocks[0] as? DrawingShape)
        XCTAssertEqual(rising.path?.map(\.y.points), [200, 0])
    }

    /// Found by comparing the models of both readers over the corpus.
    func testReadsFieldResultsQuotedNamesAndLineEnds() throws {
        let inlines = try XCTUnwrap(docx("<w:p><w:fldSimple w:instr=' STYLEREF x '><w:r><w:t>shown</w:t></w:r></w:fldSimple>"
            + "<w:fldSimple w:instr=' DOCPROPERTY &quot;Two \\&quot;words&quot; '><w:r><w:t>v</w:t></w:r></w:fldSimple>"
            + "<w:r><w:t>a\r\nb&#13;\rc</w:t></w:r></w:p>").sections[0].blocks[0] as? Paragraph).inlines
        XCTAssertEqual((inlines[0] as? Field)?.result, "shown")
        XCTAssertEqual((inlines[1] as? DocPropertyField)?.name, "Two \"words")
        XCTAssertEqual((inlines[2] as? TextRun)?.text.unicodeScalars.map(\.value), [97, 10, 98, 13, 10, 99])
    }

    /// Found by comparing the packages of both writers over the corpus.
    func testWritesBandLinksFieldNamesAndMergedSpansInDocx() throws {
        let link = try Hyperlink(target: "https://example.com/", inlines: [TextRun(text: "l")])
        let table = try TableBlock(rows: [
            TableRow(cells: [TableCell(blocks: [run("wide")], columnSpan: 2, rowSpan: 2), TableCell("b")]), TableRow(cells: [TableCell("c")]),
        ])
        let section = try Section(
            blocks: [Paragraph(DocPropertyField(name: "Two \"words")), table], header: HeaderFooter(Paragraph(link)))
        let package = try write(PortableDocument(DocumentMetadata(), section), .docx)
        try assertValid(package, "links in bands and merged cells")
        XCTAssertTrue(try entry(package, "word/_rels/header1.xml.rels").contains("https://example.com/"))
        XCTAssertEqual(try entry(package, "word/document.xml").components(separatedBy: "<w:gridSpan w:val=\"2\"").count, 3)
        let read = try DocumentReader.read(package, format: .docx).document.sections[0]
        XCTAssertEqual(((read.blocks[0] as? Paragraph)?.inlines.first as? DocPropertyField)?.name, "Two \"words")
        XCTAssertEqual(((read.header?.blocks.first as? Paragraph)?.inlines.first as? Hyperlink)?.target, "https://example.com/")
    }

    private func odtShape(_ element: String, defaults: String = "") throws -> DrawingShape {
        try XCTUnwrap(readOdt("<text:p>\(element)</text:p>", defaults: defaults).document.sections[0].blocks.compactMap { $0 as? DrawingShape }.first)
    }

    func testReadsOdtShapeGroups() throws {
        let members = "<draw:custom-shape draw:style-name='s' svg:x='30pt' svg:y='50pt' svg:width='90pt' svg:height='40pt'><text:p>one</text:p>"
            + "<draw:enhanced-geometry draw:type='rectangle' draw:enhanced-path='M 0 0'/></draw:custom-shape>"
            + "<draw:g><draw:line svg:x1='10pt' svg:y1='90pt' svg:x2='40pt' svg:y2='20pt'/>"
            + "<draw:rect svg:width='20pt' svg:height='10pt' draw:transform='rotate (-1.5707963) translate (110pt 60pt)'/></draw:g>"
        func group(_ anchor: String) throws -> ReadResult {
            try readOdt("<text:p>x</text:p><text:p><draw:g draw:style-name='g' text:anchor-type='\(anchor)'><svg:title>alt</svg:title>\(members)</draw:g></text:p>")
        }
        func area(_ document: PortableDocument) throws -> PositionedArea {
            try XCTUnwrap(document.sections[0].blocks.compactMap { $0 as? PositionedArea }.first)
        }
        // The area is the box around the members (10 to 120 pt, 20 to 90 pt); the nested group is flattened.
        func assertHolds(_ area: PositionedArea, line: UInt = #line) {
            XCTAssertEqual(area.width.points, 110, accuracy: 0.1, line: line)
            XCTAssertEqual(area.height.points, 70, accuracy: 0.1, line: line)
            XCTAssertEqual(area.altText, "alt", line: line)
            XCTAssertEqual(area.items.map(\.kind), [.textBox, .freeform, .rectangle], line: line)
            for (item, place) in zip(area.items, [(20.0, 30.0), (0, 0), (85, 45)]) {
                XCTAssertEqual(item.offsetX?.points ?? 0, place.0, accuracy: 0.1, line: line)
                XCTAssertEqual(item.offsetY?.points ?? 0, place.1, accuracy: 0.1, line: line)
            }
            XCTAssertEqual(area.items.first?.fill?.description, "#FF0000", line: line)
            XCTAssertEqual(area.items.last?.rotation ?? 0, 90, accuracy: 0.1, line: line)
        }

        let inline = try area(group("as-char").document)
        XCTAssertEqual(inline.wrap, .none)
        assertHolds(inline)
        let read = try group("paragraph")
        let floating = try area(read.document)
        XCTAssertEqual(floating.wrap, .inFront)
        XCTAssertEqual(floating.horizontalRelativeTo, .page)
        XCTAssertEqual(floating.offsetX?.points ?? 0, 10, accuracy: 0.1)
        XCTAssertEqual(floating.offsetY?.points ?? 0, 20, accuracy: 0.1)
        XCTAssertEqual(read.warnings.map(\.message), [])
        assertHolds(floating)

        let field = try DrawingShape(.textBox, width: pt(40), height: pt(20), content: [FormField(.text, name: "name")])
        let mixed = try PositionedArea(width: pt(100), height: pt(50), items: [field])
        for format in [DocumentFormat.docx, .odt] {
            let package = try write(lists([run("x"), floating, mixed]), format)
            try assertValid(package, "An ODT group as \(format)")
            let again = try DocumentReader.read(package, format: format).document.sections[0].blocks.compactMap { $0 as? PositionedArea }
            XCTAssertEqual(again.count, 2)
            assertHolds(again[0])
        }
    }

    func testReadsOdtOutlines() throws {
        func custom(_ path: String, _ more: String = "", _ equations: String = "") throws -> DrawingShape {
            try odtShape("<draw:custom-shape draw:style-name='s' svg:width='100pt' svg:height='50pt'><draw:enhanced-geometry svg:viewBox='0 0 200 100' \(more) draw:enhanced-path='\(path)'>\(equations)</draw:enhanced-geometry></draw:custom-shape>")
        }
        func steps(_ shape: DrawingShape) -> String {
            func n(_ length: Length) -> String { String(Int(length.points.rounded())) }
            return (shape.path ?? []).map { step in
                switch step.command {
                case .close: return "Z"
                case .cubicTo: return "C" + [step.x1, step.y1, step.x2, step.y2, step.x, step.y].map(n).joined(separator: ",")
                case .moveTo: return "M\(n(step.x)),\(n(step.y))"
                case .lineTo: return "L\(n(step.x)),\(n(step.y))"
                }
            }.joined(separator: " ")
        }

        let equations = "<draw:equation draw:name='a' draw:formula='$0 *2+-(right-190)'/><draw:equation draw:name='b' draw:formula='if(?a -50,min(?a ,80),0)/2'/>"
        XCTAssertEqual(steps(try custom("M ?a 0 L right ?b left bottom Z N", "draw:modifiers='40'", equations)), "M35,0 L100,18 L0,50 Z")
        XCTAssertEqual(steps(try custom("M 0 0 L 40 20 N", "draw:mirror-horizontal='true'")), "M100,0 L80,10")
        XCTAssertEqual(steps(try custom("M 0 100 X 100 0 N")), "M0,50 C28,50,50,28,50,0")
        XCTAssertEqual(steps(try custom("U 100 50 100 50 0 90 N")), "M100,25 C100,39,78,50,50,50")
        XCTAssertEqual(steps(try custom("V 0 0 200 100 200 50 100 100 N")), "M100,25 C100,39,78,50,50,50")
        XCTAssertNotNil(try custom("M 0 0 L 40 20 N").fill)
        XCTAssertNil(try custom("M 0 0 L 40 20 F N").fill)
        XCTAssertEqual(steps(try odtShape("<draw:path svg:width='10pt' svg:height='10pt' svg:viewBox='0 0 10 10' svg:d='m1 1l2 0h1v2c0 1 1 2 2 2s1-1 1-2z'/>")),
                       "M1,1 L3,1 L4,1 L4,3 C4,4,5,5,6,5 C7,5,7,4,7,3 Z")
        XCTAssertEqual(steps(try odtShape("<draw:polygon svg:width='10pt' svg:height='10pt' svg:viewBox='0 0 100 100' draw:points='0,0 100,0 50,100'/>")), "M0,0 L10,0 L5,10 Z")

        // The way of a connector counts in hundredths of a millimetre from its start (1 pt = 35.28).
        let connector = try odtShape("<draw:connector text:anchor-type='paragraph' svg:x1='100pt' svg:y1='50pt' svg:x2='60pt' svg:y2='90pt' svg:d='M3528 1764v706h-1411v705'/>")
        XCTAssertEqual(steps(connector), "M40,0 L40,20 L0,20 L0,40")
        XCTAssertEqual(connector.offsetX?.points ?? 0, 60, accuracy: 0.1)
        XCTAssertEqual(connector.offsetY?.points ?? 0, 50, accuracy: 0.1)

        // An equation that refers to itself, a path with an unknown command and nesting without end are reported, not followed.
        for (path, formula) in [("M ?a 0 L 1 1 N", "?a +1"), ("M 0 0 G 1 1 1 1 N", "1"), ("M ?a 0 L 1 1 N", String(repeating: "(", count: 100_000)),
                                ("U 0 0 1 1 0 ?a N", "1e300*1e300")] {
            let read = try readOdt("<text:p>x<draw:custom-shape svg:width='100pt' svg:height='50pt'><draw:enhanced-geometry svg:viewBox='0 0 200 100' draw:enhanced-path='\(path)'><draw:equation draw:name='a' draw:formula='\(formula)'/></draw:enhanced-geometry></draw:custom-shape></text:p>")
            XCTAssertEqual(read.document.sections[0].blocks.count, 1)
            XCTAssertTrue(read.warnings.contains { $0.message.contains("outline of a shape") })
        }
        // Sizes no file means: a report or a shape, never a trap.
        for value in ["1e308pt", "-1e308pt", "nan", "0pt"] {
            _ = try readOdt("<text:p><draw:g><draw:rect svg:x='\(value)' svg:width='\(value)' svg:height='1e308pt' draw:transform='scale(1e300) rotate(1) translate(\(value) 1pt)'/><draw:line svg:x1='\(value)' svg:y1='1e308pt' svg:x2='-1e308pt' svg:y2='1pt'/></draw:g></text:p>")
        }
    }

    /// An empty paragraph is a line, as from DOCX; one that only holds a drawing that is not mapped and the bare one of an
    /// empty cell are not.
    func testReadsEmptyOdtParagraphs() throws {
        func cell(_ content: String) -> String { "<table:table-cell>\(content)</table:table-cell>" }
        let blocks = try readOdt("<text:p>a</text:p><text:p/><text:p text:style-name='Standard'><text:soft-page-break/></text:p><text:p><draw:caption/></text:p>"
            + "<table:table><table:table-column table:number-columns-repeated='3'/><table:table-row>"
            + cell("<text:p/>") + cell("<text:p text:style-name='Standard'/>") + cell("<text:p>b</text:p><text:p/>")
            + "</table:table-row></table:table>").document.sections[0].blocks
        XCTAssertEqual(blocks.map { ($0 as? Paragraph)?.inlines.count }, [1, 0, 0, nil])
        XCTAssertEqual((blocks.last as? TableBlock)?.rows[0].cells.map(\.blocks.count), [0, 1, 2])
        for format in [DocumentFormat.docx, .odt] {
            XCTAssertEqual(try through(lists(blocks), format).sections[0].blocks.filter { $0 is Paragraph }.count, 3, "\(format)")
            // An empty numbered paragraph has its number, as in Word.
            let list = try lists([ListBlock(numberingName: "N", items: [ListItem(run("x")), ListItem(Paragraph(inlines: []))])])
            XCTAssertEqual(try text(through(list, format)), try text(list), "\(format)")
        }
    }

    func testReadsGrowingOdtFrames() throws {
        // A frame of LibreOffice states its least height; a table in it stays a table.
        let words = Array(repeating: "word", count: 40).joined(separator: " ")
        let read = try readOdt("<text:p>x<draw:frame svg:width='100pt'><draw:text-box fo:min-height='20pt'><text:p>\(words)</text:p>"
            + "<table:table><table:table-column/><table:table-row><table:table-cell><text:p>cell</text:p></table:table-cell></table:table-row></table:table>"
            + "</draw:text-box></draw:frame></text:p><text:p>y<draw:frame><draw:text-box fo:min-height='90pt' fo:min-width='1pt'><text:p>short</text:p></draw:text-box></draw:frame></text:p>")
        let boxes = read.document.sections[0].blocks.compactMap { $0 as? DrawingShape }
        XCTAssertEqual(boxes.count, 2)
        XCTAssertEqual(boxes[0].width.points, 100, accuracy: 0.1)
        // The least height stays the height; the box grows with its text (it was an estimate of the grown height).
        XCTAssertEqual(boxes[0].height.points, 20, accuracy: 0.1)
        XCTAssertTrue(boxes[0].growsWithText && boxes[1].growsWithText)
        XCTAssertEqual(boxes[0].content?.count, 2)
        let cell = (boxes[0].content?.last as? TableBlock)?.rows.first?.cells.first?.blocks.first as? Paragraph
        XCTAssertEqual((cell?.inlines.first as? TextRun)?.text, "cell")
        XCTAssertTrue((25...60).contains(boxes[1].width.points))
        XCTAssertEqual(boxes[1].height.points, 90, accuracy: 0.1)
        let zero = try readOdt("<text:p>x<draw:frame svg:width='100pt'><draw:text-box fo:min-height='0cm'><text:p>grows from nothing</text:p></draw:text-box></draw:frame></text:p>")
        let grown = try XCTUnwrap(zero.document.sections[0].blocks.compactMap { $0 as? DrawingShape }.first, "\(zero.warnings)")
        XCTAssertTrue(grown.growsWithText && grown.height.points > 0, "a frame with a least height of zero is read")
        XCTAssertFalse(read.warnings.contains { $0.message.contains("inside a text box") }, "a table in a frame is no longer reported")

        // A frame in a list item in a frame (LibreOffice's letter template tdf131621): the inner frame gives its paragraphs,
        // so every format keeps the address; RTF dropped it, as a text box holds no box.
        let nested = try readOdt("<text:p>x<draw:frame svg:width='100pt' svg:height='80pt'><draw:text-box><text:list><text:list-item>"
            + "<text:p><draw:frame svg:width='60pt' svg:height='20pt'><draw:text-box><text:p>Detmolder Str.</text:p></draw:text-box></draw:frame></text:p>"
            + "</text:list-item></text:list></draw:text-box></draw:frame></text:p>").document
        let outer = try XCTUnwrap(nested.sections[0].blocks.compactMap { $0 as? DrawingShape }.first)
        let address = ((outer.content?.first as? ListBlock)?.items.first?.blocks.first as? Paragraph)?.inlines.first as? TextRun
        XCTAssertTrue(outer.content?.count == 1 && address?.text == "Detmolder Str.", "a frame in a list item of a frame gives its paragraphs")
        for format in [DocumentFormat.docx, .odt, .rtf] {
            XCTAssertTrue(try text(through(nested, format)).contains("Detmolder Str."), "\(format) keeps the text of a list in a box")
        }
        XCTAssertThrowsError(try DrawingShape(.textBox, width: pt(10), height: pt(10), content: [
            ListBlock(numberingName: "N", items: [ListItem(DrawingShape(.textBox, width: pt(5), height: pt(5), content: [run("in")]))])
        ]), "a text box holds no box, not even in a list item")

        // The border and the background of a frame; the colours of a shape among the defaults.
        let frame = try odtShape("<draw:frame draw:style-name='f' svg:width='50pt' svg:height='50pt'><draw:text-box><text:p>x</text:p></draw:text-box></draw:frame>")
        XCTAssertEqual(frame.fill?.description, "#00FF00")
        XCTAssertEqual(frame.outline?.description, "#0000FF")
        XCTAssertEqual(frame.outlineWidth.points, 2)
        XCTAssertEqual(frame.dash, .dash)
        let plain = try odtShape(
            "<draw:rect svg:width='50pt' svg:height='50pt'/>",
            defaults: "<style:default-style style:family='graphic'><style:graphic-properties draw:fill-color='#123456' svg:stroke-color='#654321'/></style:default-style>")
        XCTAssertEqual(plain.fill?.description, "#123456")
        XCTAssertEqual(plain.outline?.description, "#654321")
    }

    /// Shapes in a table cell and turned shapes in a group are drawn in the PDF.
    func testDrawsShapesInCellsAndTurnedShapesInGroups() throws {
        func box(_ rotation: Double) throws -> DrawingShape {
            try DrawingShape(.textBox, width: pt(50), height: pt(20), content: [run("turned")], outline: .black, rotation: rotation)
        }
        func inCell(_ shape: DrawingShape) throws -> Int {
            try write(lists([TableBlock(rows: [TableRow(cells: [TableCell(blocks: [shape])])])]), .pdf).count
        }
        func inArea(_ shape: DrawingShape) throws -> Int {
            try write(lists([PositionedArea(width: pt(90), height: pt(90), items: [shape])]), .pdf).count
        }
        XCTAssertGreaterThan(try inCell(box(0)), try inCell(DrawingShape(.rectangle, width: pt(50), height: pt(20))))
        XCTAssertGreaterThan(try inArea(box(30)), try inArea(box(0)))
    }

    /// Coordinates no file means end in a report or a document, never in a trap.
    func testHostileGroupsDoNotTrap() throws {
        let huge = "9223372036854775807"
        for value in [huge, "-" + huge, "1"] {
            let nested = (0..<40).reduce("<wps:wsp><wps:spPr><a:xfrm><a:off x='\(value)' y='0'/><a:ext cx='\(value)' cy='5'/></a:xfrm><a:prstGeom prst='rect'/></wps:spPr></wps:wsp>") { inner, _ in
                "<wpg:grpSp><wpg:grpSpPr><a:xfrm><a:off x='\(value)' y='\(value)'/><a:ext cx='\(huge)' cy='\(huge)'/><a:chOff x='\(value)' y='0'/><a:chExt cx='1' cy='1'/></a:xfrm></wpg:grpSpPr>\(inner)</wpg:grpSp>"
            }
            _ = try docx(drawing("<wp:inline>\(Self.extent)<a:graphic><a:graphicData><wpg:wgp>\(nested)</wpg:wgp></a:graphicData></a:graphic></wp:inline>"))
        }
    }

    /// The page lies in the file as it is printed; the model keeps it upright with an orientation.
    func testReadsLandscapePages() throws {
        let landscape = try docx("<w:p/><w:sectPr><w:pgSz w:w='16838' w:h='11906' w:orient='landscape'/></w:sectPr>")
        for format in [DocumentFormat.docx, .odt, .rtf] {
            let section = try through(PortableDocument(DocumentMetadata(), landscape.sections[0]), format).sections[0]
            XCTAssertEqual(section.orientation, .landscape, "\(format)")
            XCTAssertEqual(section.pageSize.width.points, 595.3, accuracy: 0.1, "\(format)")
            XCTAssertEqual(section.pageSize.height.points, 841.9, accuracy: 0.1, "\(format)")
        }
        XCTAssertTrue(ListIndentChecks.latin1(try write(landscape, .pdf)).contains("/MediaBox [0 0 841.9 595.3"))
    }

    /// Phase 13c, LibreOffice's own templates (.NET 25e91b0, 47c68af).
    func testReadsLibreOfficeTemplates() throws {
        // A template of styles only has no content.xml (it was refused) ...
        let empty = try DocumentReader.read(ListIndentChecks.package([
            ("mimetype", "application/vnd.oasis.opendocument.text-template"),
            ("styles.xml", "<office:document-styles xmlns:office='urn:oasis:names:tc:opendocument:xmlns:office:1.0' office:version='1.3'/>"),
        ]), format: .odt)
        XCTAssertEqual(empty.document.sections.count, 1)
        XCTAssertTrue(empty.warnings.contains { $0.message.contains("no content.xml") }, "\(empty.warnings)")

        // ... a placeholder LibreOffice writes into DOCX became an empty form field; it is its text in the line ...
        let paragraph = try XCTUnwrap(try docx("<w:p><w:r><w:t xml:space='preserve'>To </w:t></w:r><w:sdt><w:sdtPr><w:temporary/><w:showingPlcHdr/><w:text/></w:sdtPr>"
            + "<w:sdtContent><w:r><w:t>Recipient's name</w:t></w:r></w:sdtContent></w:sdt></w:p>").sections[0].blocks.first as? Paragraph)
        XCTAssertEqual(paragraph.inlines.compactMap { ($0 as? TextRun)?.text }.joined(), "To Recipient's name")

        // ... the plain text shows the value of a document variable, as the PDF does ...
        let variables = try PortableDocument(DocumentMetadata(variables: ["Kind": "Important!"]), Section(blocks: [Paragraph(inlines: [try DocVariableField(name: "Kind")])]))
        XCTAssertTrue(try text(variables).contains("Important!"))
        // ... and the page number a page reference shows (Word's contents).
        let contents = try PortableDocument(DocumentMetadata(), Section(blocks: [Paragraph(inlines: [TextRun(text: "Chapter\t"), try PageRefField(bookmarkName: "_Toc1", result: "7")])]))
        XCTAssertTrue(try text(contents).contains("Chapter\t7"))

        // ... and older templates declare svg: and fo: with the W3C namespaces; their frames had no place and were dropped.
        let frame = "<draw:frame text:anchor-type='page' svg:x='2cm' svg:y='5cm' svg:width='10cm'><draw:text-box fo:min-height='1cm'><text:p>Important!</text:p></draw:text-box></draw:frame>"
        let aliased = try DocumentReader.read(ListIndentChecks.package([
            ("styles.xml", "<office:document-styles xmlns:office='urn:oasis:names:tc:opendocument:xmlns:office:1.0'/>"),
            ("content.xml", "<office:document-content xmlns:office='urn:oasis:names:tc:opendocument:xmlns:office:1.0' xmlns:text='urn:oasis:names:tc:opendocument:xmlns:text:1.0'"
                + " xmlns:draw='urn:oasis:names:tc:opendocument:xmlns:drawing:1.0' xmlns:svg='http://www.w3.org/2000/svg' xmlns:fo='http://www.w3.org/1999/XSL/Format'>"
                + "<office:body><office:text>\(frame)</office:text></office:body></office:document-content>"),
        ]), format: .odt).document
        let shape = try XCTUnwrap(aliased.sections[0].blocks.compactMap { $0 as? DrawingShape }.first, "\(aliased.sections[0].blocks)")
        XCTAssertEqual(shape.offsetX?.points ?? 0, 56.69, accuracy: 0.1)
        XCTAssertEqual(shape.width.points, 283.46, accuracy: 0.1)
    }

    /// Phases 13b and 13c: real documents of other applications — LibreOffice's Writer templates (fixtures/libreoffice-templates,
    /// MPL 2.0) and documents made with Word (fixtures/word-documents, public domain or OGL). Each is read without an unmapped
    /// drawing object, written to every format (DOCX and ODT valid), and the words of its plain text survive DOCX and ODT;
    /// the Word PDFs are rewritten and a page extracted with their text intact.
    func testLibreOfficeTemplates() throws {
        func folder(_ name: String) throws -> URL { try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "fixtures")) }
        let all = try ["libreoffice-templates", "word-documents"].flatMap { try FileManager.default.contentsOfDirectory(at: try folder($0), includingPropertiesForKeys: nil) }
        let files = all.filter { ["odt", "docx"].contains($0.pathExtension) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertGreaterThanOrEqual(files.count, 15)
        // Word's own bibliography part (customXml, b:Sources Version) is outside the schema already in the source; it is kept as is.
        func errors(_ package: [UInt8]) throws -> [String] {
            try DocumentValidator.validate(package).errors.map { "\($0)" }.filter { !($0.contains("customXml/") && $0.contains("bibliography")) }.prefix(3).map { $0 }
        }
        func words(_ text: String) -> [String: Int] {
            var counts: [String: Int] = [:]
            for word in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" }) { counts[String(word), default: 0] += 1 }
            return counts
        }
        for file in files {
            let name = file.lastPathComponent
            let source = Array(try Data(contentsOf: file))
            let read = try DocumentReader.read(source, format: file.pathExtension == "odt" ? .odt : .docx)
            XCTAssertFalse(read.warnings.contains { $0.message.contains("drawing object") }, "\(name): \(read.warnings)")
            let expected = words(try text(read.document))
            // A copy is no longer the unchanged instance: it is written from the model and the kept source parts, valid.
            if file.pathExtension == "docx" {
                XCTAssertEqual(try errors(try write(read.document.with(metadata: read.document.metadata), .docx)), [], "\(name): a changed copy is a valid DOCX")
            }
            for format in [DocumentFormat.docx, .odt, .rtf, .pdf, .html, .markdown] {
                let written = try write(read.document, format)
                guard format == .docx || format == .odt else { continue }
                // An unchanged document is written back byte for byte (AF07): it is what the source application wrote.
                if written != source { XCTAssertEqual(try errors(written), [], "\(name) -> \(format) is valid") }
                let back = words(try text(try DocumentReader.read(written, format: format).document))
                let lost = expected.filter { (back[$0.key] ?? 0) < $0.value }.map(\.key).sorted()
                XCTAssertEqual(lost, [], "\(name) -> \(format)")
            }
        }

        let pdfs = all.filter { $0.pathExtension == "pdf" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertEqual(pdfs.count, 2)
        for file in pdfs {
            let bytes = Array(try Data(contentsOf: file))
            let expected = words(try text(try DocumentReader.read(bytes, format: .pdf).document))
            let back = words(try text(try DocumentReader.read(try PdfRewriter.rewrite(bytes), format: .pdf).document))
            XCTAssertTrue(expected.allSatisfy { (back[$0.key] ?? 0) >= $0.value }, "\(file.lastPathComponent): the rewritten PDF keeps its text")
            let first = try PdfPageOperations.extract(bytes, fromPage: 1, toPage: 1)
            XCTAssertEqual(try DocumentReader.read(first, format: .pdf).document.sections.count, 1, "\(file.lastPathComponent): the first page is extracted")
        }
    }

    /// A Word template (fixtures/word-documents, OGL; .NET a7ec507): every section names an even header, but the settings do
    /// not turn on even pages, so Word shows the default header on all pages; the middle section names no header and shows
    /// the one before it. LibreOffice showed an empty header on every second page of what Reglet wrote, and none in it.
    func testReadsWordBandsAsWordShowsThem() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "impact-assessment-template-2023-reforms", withExtension: "docx", subdirectory: "fixtures/word-documents"))
        let sections = try DocumentReader.read(Array(try Data(contentsOf: url)), format: .docx).document.sections
        func bandText(_ band: HeaderFooter?) -> String {
            (band?.blocks ?? []).compactMap { $0 as? Paragraph }.flatMap(\.inlines).compactMap { ($0 as? TextRun)?.text }.joined()
        }
        XCTAssertEqual(sections.count, 3)
        XCTAssertTrue(sections.allSatisfy { $0.evenHeader == nil && $0.evenFooter == nil }, "without w:evenAndOddHeaders no even-page bands")
        XCTAssertTrue(bandText(sections[1].header).contains("final stage impact assessment"), bandText(sections[1].header))
    }

    /// Phase 13c (.NET ab73390, port of DrawingShapeChecks.KeepsTextInsets): the room between the edge of a text box and its
    /// text. Without it every format took its own default, and LibreOffice cut off the text of a narrow ODT frame written to
    /// DOCX (Word's 0.1 in a side instead of none).
    func testKeepsTextInsets() throws {
        func box(_ text: String, insets: PageMargins? = nil) throws -> DrawingShape {
            try DrawingShape(.textBox, width: Length(points: 200), height: Length(points: 60), content: [Paragraph(inlines: [TextRun(text: text)])],
                             outline: .black, wrap: .inFront, offsetX: Length(points: 10), offsetY: Length(points: 20), textInsets: insets)
        }
        func shape(_ bytes: [UInt8], _ format: DocumentFormat) throws -> DrawingShape {
            try XCTUnwrap(try DocumentReader.read(bytes, format: format).document.sections[0].blocks.compactMap { $0 as? DrawingShape }.first)
        }
        func near(_ length: Length?, _ points: Double) -> Bool { abs((length?.points ?? -99) - points) < 0.05 }
        let insets = try PageMargins(top: Length(points: 1), right: Length(points: 2), bottom: Length(points: 3), left: Length(points: 4))
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: [try box("Inset", insets: insets)]))
        for format in [DocumentFormat.docx, .odt, .rtf] {
            let read = try shape(try write(document, format), format).textInsets
            XCTAssertTrue(near(read?.top, 1) && near(read?.right, 2) && near(read?.bottom, 3) && near(read?.left, 4), "\(format): \(String(describing: read))")
        }

        // What the source means without a value: Word's defaults in DOCX, none for an ODT frame.
        let plain = try PortableDocument(DocumentMetadata(), Section(blocks: [try box("Plain")]))
        let word = try shape(try write(plain, .docx), .docx).textInsets
        XCTAssertTrue(near(word?.left, 7.2) && near(word?.top, 3.6), "\(String(describing: word))")
        let odt = try write(plain, .odt)
        // The default room is written per side: LibreOffice ignores the fo:padding shorthand on a frame it reads as a drawing
        // shape, so the text touched the outline.
        let written = try entry(odt, "content.xml")
        XCTAssertTrue(written.contains("fo:padding-left=\"0.14cm\"") && !written.contains("fo:padding="), "ODT writes the default room of a box per side")
        let content = written.replacing(#/fo:padding-(left|right|top|bottom)="0.14cm"/#, with: "")
        let source = try ZipReader(odt)
        let changed = ZipWriter()
        for part in source.allEntries {
            _ = try changed.add(part.name, part.name == "content.xml" ? Array(content.utf8) : try XCTUnwrap(try source.read(part.name)))
        }
        let frame = try shape(changed.finalize(), .odt).textInsets
        XCTAssertTrue(near(frame?.left, 0) && near(frame?.top, 0), "\(String(describing: frame))")

        // The PDF lays the text out inside the insets.
        XCTAssertFalse(try write(document, .pdf).isEmpty)
    }

    /// .NET bcce23c: Word's placeholder ("[555.555.5555]" in Microsoft's fax template) is what an empty field shows; it was
    /// dropped when reading, so every other format showed an empty field.
    func testKeepsPlaceholdersOfFormFields() throws {
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: [FormField(.text, name: "Phone", placeholder: "[555.555.5555]")]))
        for format in [DocumentFormat.docx, .html] {
            let read = try XCTUnwrap(try through(document, format).sections.flatMap(\.blocks).compactMap { $0 as? FormField }.first)
            XCTAssertEqual(read.placeholder, "[555.555.5555]", "\(format)")
            XCTAssertNil(read.value, "\(format): the placeholder is not a value")
        }

        // Reglet's own stand-in for an empty field (its name) is no placeholder.
        let plain = try PortableDocument(DocumentMetadata(), Section(blocks: [FormField(.text, name: "Phone")]))
        XCTAssertNil(try through(plain, .docx).sections[0].blocks.compactMap { $0 as? FormField }.first?.placeholder)

        // The PDF draws it grey in the empty field; ODT has no place for it and says so.
        func png(_ source: PortableDocument) throws -> [UInt8] {
            try PdfRasterizer.renderPage(try write(source, .pdf), pageNumber: 1, options: PdfRasterOptions(resolution: 72)).png
        }
        XCTAssertNotEqual(try png(document), try png(plain), "PDF: the empty field shows its placeholder")
        var output: [UInt8] = []
        let result = try DocumentWriter.write(document, to: &output, format: .odt)
        XCTAssertTrue(result.warnings.contains { $0.message.contains("placeholder") }, "ODT reports that the placeholder is not written")
    }

    /// .NET 2198646: a further paragraph of a list item has no number and the item's text indent (Word's own way, and
    /// Reglet's); it was read as a paragraph after the list, so the item lost it and the list was split.
    func testKeepsFurtherParagraphsOfListItemsInDocx() throws {
        let document = try lists([
            ListBlock(numberingName: "N", items: [ListItem(blocks: [run("One"), run("More")]), ListItem(run("Two"))]), run("After"),
        ])
        let blocks = try through(document, .docx).sections[0].blocks
        let list = try XCTUnwrap(blocks.first as? ListBlock, "\(blocks)")
        XCTAssertEqual(blocks.count, 2)
        XCTAssertTrue(blocks[1] is Paragraph)
        XCTAssertEqual(list.items.map(\.blocks.count), [2, 1])
        let more = try XCTUnwrap(list.items[0].blocks[1] as? Paragraph)
        XCTAssertEqual((more.inlines.first as? TextRun)?.text, "More")
        XCTAssertNil(more.style.leftIndent)

        // A paragraph after the list with an indent of its own stays outside.
        let quote = Paragraph(TextRun(text: "Quote"), style: ParagraphStyle().copy { $0.leftIndent = try? Length(points: 72) })
        let indented = try lists([ListBlock(numberingName: "N", items: [ListItem(run("One"))]), quote])
        let read = try through(indented, .docx).sections[0].blocks
        XCTAssertTrue(read.count == 2 && read[0] is ListBlock && read[1] is Paragraph, "\(read)")
    }

    /// .NET a940eb0 (port of DrawingShapeChecks.HoldsTablesAndLists): a text box holds lists and tables (Word's own templates
    /// such as EquityLetter.dotx and LibreOffice's business cards put tables in boxes); they were read as their paragraphs.
    func testHoldsTablesAndLists() throws {
        let table = try TableBlock(rows: [TableRow(cells: [TableCell("Name"), TableCell("Ada")]), TableRow(cells: [TableCell("Phone"), TableCell("123")])])
        let list = try ListBlock(numberingName: "B", items: [ListItem(run("First")), ListItem(run("Second"))])
        let content: [Block] = [run("Card"), table, list]
        let box = try DrawingShape(.textBox, width: pt(200), height: pt(120), content: content, outline: Color(r: 200, g: 0, b: 0), wrap: .square)
        let numbering = [try NumberingDefinition(name: "B", levels: [NumberingLevel(kind: .bullet)])]
        let document = try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [box, run("After")])], numbering: numbering)
        for format in [DocumentFormat.docx, .odt, .rtf, .html] {
            // HTML writes boxes in a positioned area only.
            let source = format != .html ? document : try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [
                PositionedArea(width: pt(220), height: pt(140), items: [DrawingShape(.textBox, width: pt(200), height: pt(120), content: content)])
            ])], numbering: numbering)
            let bytes = try write(source, format)
            if format == .docx || format == .odt { try assertValid(bytes, "\(format): a box with a table is valid") }
            let blocks = try DocumentReader.read(bytes, format: format).document.sections.flatMap(\.blocks)
            let back = blocks.compactMap { $0 as? DrawingShape }.first
                ?? blocks.compactMap { $0 as? PositionedArea }.flatMap(\.items).first
            let tables = back?.content?.compactMap { $0 as? TableBlock } ?? []
            let lists = back?.content?.compactMap { $0 as? ListBlock } ?? []
            XCTAssertTrue(tables.count == 1 && tables[0].rows.count == 2 && tables[0].rows[1].cells.count == 2
                && lists.count == 1 && lists[0].items.count == 2,
                "\(format) keeps the table and the list of a text box: \(back?.content?.map { "\(type(of: $0))" } ?? [])")
            if format == .odt {
                // A Writer text frame (parent "Frame"): LibreOffice reads any other frame as a drawing shape and drops the
                // table. Its outline is the frame's border; the column styles are laid out across the box and declared.
                let xml = try entry(bytes, "content.xml")
                XCTAssertTrue(try entry(bytes, "styles.xml").contains("style:name=\"Frame\"")
                    && xml.contains("style:parent-style-name=\"Frame\"") && xml.contains("fo:border=\"0.035cm solid #C80000\""),
                    "ODT: the box is a text frame with its outline as border")
                let used = Set(xml.matches(of: #/table:style-name="(co[^"]+)"/#).map { String($0.1) })
                XCTAssertFalse(used.isEmpty)
                XCTAssertTrue(used.allSatisfy { xml.contains("style:name=\"\($0)\"") }, "ODT: the column styles of a table in a box are declared")
                XCTAssertEqual(back?.outline, Color(r: 200, g: 0, b: 0), "ODT: the outline of the frame is read back")
            }
        }

        // The PDF lays the table out inside the box.
        let pdf = try DocumentReader.read(try write(document, .pdf), format: .pdf).document
        let words = try text(pdf)
        XCTAssertTrue(words.contains("Phone") && words.contains("Second"), "The PDF draws the table and the list of the box: \(words)")
        XCTAssertThrowsError(try DrawingShape(.line, width: pt(100), height: .zero, content: [table]), "A label holds no table.")
    }

    /// Phase 13c (.NET ded9306, port of DrawingShapeChecks.GrowsWithText): a box that grows with its text (ODT fo:min-height,
    /// DOCX a:spAutoFit) was written with a fixed height, and LibreOffice cut off its last lines.
    func testGrowsWithText() throws {
        func box(grows: Bool) throws -> DrawingShape {
            try DrawingShape(.textBox, width: Length(points: 100), height: Length(points: 10),
                             content: (1...6).map { Paragraph(inlines: [TextRun(text: "Line \($0)")]) },
                             textInsets: try PageMargins(.zero), growsWithText: grows)
        }
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: [try box(grows: true)]))
        for format in [DocumentFormat.docx, .odt, .rtf] {
            let back = try XCTUnwrap(try DocumentReader.read(try write(document, format), format: format).document.sections[0].blocks
                .compactMap { $0 as? DrawingShape }.first)
            XCTAssertTrue(back.growsWithText, "\(format)")
            XCTAssertEqual(back.height.points, 10, accuracy: 0.05, "\(format) keeps the least height")
        }

        // The PDF draws all six lines; clipped at 10 pt it showed one (the text is in the page either way, so the picture tells).
        func png(_ grows: Bool) throws -> [UInt8] {
            let pdf = try write(try PortableDocument(DocumentMetadata(), Section(blocks: [try box(grows: grows)])), .pdf)
            return try PdfRasterizer.renderPage(pdf, pageNumber: 1, options: PdfRasterOptions(resolution: 72)).png
        }
        XCTAssertNotEqual(try png(true), try png(false), "The PDF draws more of a box that grows with its text.")
    }
}
