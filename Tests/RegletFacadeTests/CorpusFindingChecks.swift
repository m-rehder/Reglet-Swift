import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletPdf
import RegletValidation

/// Faults found with real Word and LibreOffice files (Apache POI, Open-XML-SDK, LibreOffice): each one in its smallest
/// form. Port of the .NET `CorpusFindingChecks`.
final class CorpusFindingChecks: XCTestCase {
    private static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let odf = "xmlns:office='urn:oasis:names:tc:opendocument:xmlns:office:1.0' xmlns:text='urn:oasis:names:tc:opendocument:xmlns:text:1.0'"
        + " xmlns:draw='urn:oasis:names:tc:opendocument:xmlns:drawing:1.0' xmlns:svg='urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0'"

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

    private func readOdt(_ body: String) throws -> ReadResult {
        try DocumentReader.read(ListIndentChecks.package([("content.xml",
            "<office:document-content \(Self.odf)><office:body><office:text>\(body)</office:text></office:body></office:document-content>")]), format: .odt)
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
        var options = PdfWriteOptions()
        options.pdfA = .pdfA2b
        var output: [UInt8] = []
        XCTAssertThrowsError(try PdfDocumentWriter.write(document(adobe: false), to: &output, options: options), "PDF/A has an sRGB output intent") {
            guard case RegletError.unsupported = $0 else { return XCTFail("\($0)") }
        }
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
}
