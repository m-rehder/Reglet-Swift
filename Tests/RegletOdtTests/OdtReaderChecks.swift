import Foundation
import XCTest
@testable import RegletCore
@testable import RegletOdt
import RegletXml

/// Port of the ODT parts of the .NET `ReaderChecks` and `MalformedInputChecks`
/// compatibility suites. The DOCX checks live with their own target.
final class OdtReaderChecks: XCTestCase {
    func testGeneralFieldAndBookmarkRangeRoundTrip() throws {
        let first = Paragraph(inlines: [try Bookmark(name: "Range"), TextRun(text: "hello")])
        let second = Paragraph(inlines: [TextRun(text: "world"), try BookmarkEnd(name: "Range"), try Field(instruction: "REF Range")])
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: [first, second]))
        let result = try read(document).document.sections[0].blocks.compactMap { $0 as? Paragraph }
        XCTAssertEqual((result[0].inlines.first as? Bookmark)?.name, "Range")
        XCTAssertEqual((result[1].inlines.first { $0 is BookmarkEnd } as? BookmarkEnd)?.name, "Range")
        let field = try XCTUnwrap(result[1].inlines.first { $0 is Field } as? Field)
        XCTAssertEqual(field.instruction, "REF Range \\h")
        XCTAssertEqual(field.result, "")
    }

    func testChangedBlockKeepsCrossParagraphBookmarkValid() throws {
        let original = try PortableDocument(DocumentMetadata(), Section(blocks: [
            Paragraph(inlines: [try Bookmark(name: "Range"), TextRun(text: "first")]),
            Paragraph(inlines: [TextRun(text: "old"), try BookmarkEnd(name: "Range")]),
        ]))
        let source = try read(original).document
        let edited = try source.with(sections: [Section(blocks: [source.sections[0].blocks[0],
            Paragraph(inlines: [TextRun(text: "new"), try BookmarkEnd(name: "Range")])])])
        let paragraphs = try read(edited).document.sections[0].blocks.compactMap { $0 as? Paragraph }
        XCTAssertEqual((paragraphs[0].inlines.first as? Bookmark)?.name, "Range")
        XCTAssertEqual((paragraphs[1].inlines.last as? BookmarkEnd)?.name, "Range")
    }

    func testUnsupportedGeneralFieldReportsLoss() throws {
        let document = try PortableDocument(DocumentMetadata(), Section(Paragraph(try Field(instruction: "UNKNOWN", result: "cached"))))
        let output = try OdtDocumentWriter.run(document)
        XCTAssertTrue(output.result.warnings.contains { $0.message.contains("UNKNOWN") })
        var options = OdtWriteOptions()
        options.unsupportedContent = .fail
        XCTAssertThrowsError(try OdtDocumentWriter.run(document, options: options))
    }
    private let office = OdtNamespaces.office
    private let text = OdtNamespaces.text
    private let style = OdtNamespaces.style

    // MARK: - Helpers

    private func write(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(document, to: &output)
        return output
    }

    private func read(_ document: PortableDocument) throws -> ReadResult {
        try OdtDocumentReader.read(try write(document))
    }

    private func plainText(_ block: Block) -> String {
        switch block {
        case let paragraph as Paragraph:
            return paragraph.inlines.compactMap { ($0 as? TextRun)?.text }.joined()
        case let heading as Heading:
            return heading.inlines.compactMap { ($0 as? TextRun)?.text }.joined()
        default:
            return ""
        }
    }

    private func textRuns(_ block: Block) -> [TextRun] {
        switch block {
        case let paragraph as Paragraph: return paragraph.inlines.compactMap { $0 as? TextRun }
        case let heading as Heading: return heading.inlines.compactMap { $0 as? TextRun }
        default: return []
        }
    }

    func testReadsTableLayoutRoundTrip() throws {
        let red = try Color(hex: "C00000")
        let table = try TableBlock(rows: [
            TableRow(cells: [TableCell(blocks: [Paragraph(TextRun(text: "breit"))], columnSpan: 2, background: red), TableCell("c")],
                     isHeader: true, height: Length(points: 30), heightRule: .exactly),
            TableRow(cells: [TableCell("a"), TableCell("b"), TableCell("x")], height: Length(points: 20), heightRule: .atLeast),
        ], columnWidths: [Length(points: 100), Length(points: 80), Length(points: 60)],
           border: ParagraphBorder(style: .single, width: Length(points: 1.5)), cellPadding: Length(points: 4))
        let half = try TableBlock(rows: [TableRow(cells: [TableCell("halb")])], widthPercent: 50)
        let tables = try read(PortableDocument(DocumentMetadata(), Section(blocks: [table, half]))).document
            .sections[0].blocks.compactMap { $0 as? TableBlock }
        let first = try XCTUnwrap(tables.first)
        XCTAssertEqual(try XCTUnwrap(first.columnWidths).map { ($0.points * 10).rounded() / 10 }, [100, 80, 60])
        XCTAssertEqual(first.rows[0].heightRule, .exactly)
        XCTAssertEqual(try XCTUnwrap(first.rows[0].height?.points), 30, accuracy: 0.05)
        XCTAssertEqual(first.rows[1].heightRule, .atLeast)
        XCTAssertEqual(first.cellPadding.map { ($0.points * 10).rounded() / 10 }, 4)
        XCTAssertNotNil(first.border)
        XCTAssertEqual(try XCTUnwrap(tables.last?.widthPercent), 50, accuracy: 0.001)
    }

    func testResolvesRelativeColumnsAndRepeats() throws {
        // Two relative columns (1* and 3*) of a table at 50 % of a 400 pt text area.
        let styles = "<style:style style:name='T' style:family='table'><style:table-properties style:rel-width='50%'/></style:style>"
            + "<style:style style:name='C1' style:family='table-column'><style:table-column-properties style:rel-column-width='1*'/></style:style>"
            + "<style:style style:name='C3' style:family='table-column'><style:table-column-properties style:rel-column-width='3*'/></style:style>"
        let body = "<table:table table:style-name='T'><table:table-column table:style-name='C1'/><table:table-column table:style-name='C3'/>"
            + "<table:table-row table:number-rows-repeated='3'><table:table-cell table:number-columns-repeated='2'><text:p>x</text:p></table:table-cell></table:table-row>"
            + "</table:table>"
        let result = try OdtDocumentReader.read(buildPackage(body, automaticStyles: styles))
        let table = try XCTUnwrap(result.document.sections[0].blocks.first as? TableBlock)
        XCTAssertEqual(table.rows.count, 3)
        XCTAssertEqual(table.rows[0].cells.count, 2)
        let available = PageSize.a4.width.points - PageMargins.normal.left.points - PageMargins.normal.right.points
        let widths = try XCTUnwrap(table.columnWidths).map(\.points)
        XCTAssertEqual(widths[0], available * 0.5 * 0.25, accuracy: 0.01)
        XCTAssertEqual(widths[1], available * 0.5 * 0.75, accuracy: 0.01)

        let excessive = "<table:table><table:table-row table:number-rows-repeated='99999999'><table:table-cell/></table:table-row></table:table>"
        XCTAssertThrowsError(try OdtDocumentReader.read(buildPackage(excessive)))
    }

    func testReadsAnchoredImagesRoundTrip() throws {
        var blocks: [Block] = []
        for wrap: ImageWrap in [.square, .topAndBottom, .through, .behind, .inFront] {
            blocks.append(try ImageBlock(rgbPng(8, 4), mediaType: .png, altText: "Bild",
                                         width: Length(points: 80), height: Length(points: 40),
                                         crop: wrap == .square ? ImageCrop(left: 0.1, top: 0, right: 0.2, bottom: 0) : nil,
                                         wrap: wrap, offsetX: Length(points: 20), offsetY: Length(points: 10)))
        }
        let images = try read(PortableDocument(DocumentMetadata(), Section(blocks: blocks))).document
            .sections[0].blocks.compactMap { $0 as? ImageBlock }
        // ODF has no through wrap of its own: it is written as run-through behind the text.
        XCTAssertEqual(images.map(\.wrap), [.square, .topAndBottom, .behind, .behind, .inFront])
        XCTAssertEqual(images[0].altText, "Bild")
        XCTAssertEqual(try XCTUnwrap(images[0].offsetX?.points), 20, accuracy: 0.05)
        let crop = try XCTUnwrap(images[0].crop)
        XCTAssertEqual(crop.left, 0.1, accuracy: 0.001)
        XCTAssertEqual(crop.right, 0.2, accuracy: 0.001)
    }

    func testReadsForeignInlineDetails() throws {
        let body = "<text:p>"
            + "<text:a xlink:href='javascript:alert(1)'>böse</text:a><text:a xlink:href='https://example.com'>gut</text:a>"
            + "<text:date text:date-value='2026-11-12T09:49:09.090785812'>12.11.26</text:date>"
            + "<text:chapter>Kapitel</text:chapter>"
            + "<draw:custom-shape draw:name='Pfeil'/>"
            + "<office:annotation><dc:creator> Anna </dc:creator><text:p>Notiz</text:p></office:annotation>"
            + "</text:p>"
        let result = try OdtDocumentReader.read(buildPackage(body))
        let inlines = try XCTUnwrap(result.document.sections[0].blocks.first as? Paragraph).inlines
        XCTAssertEqual(inlines.compactMap { ($0 as? Hyperlink)?.target }, ["https://example.com"])
        XCTAssertTrue(inlines.contains { ($0 as? TextRun)?.text.contains("böse") == true })
        let date = try XCTUnwrap(inlines.compactMap { $0 as? DateField }.first?.value)
        XCTAssertEqual(date.timeIntervalSince1970.truncatingRemainder(dividingBy: 1), 0.0908, accuracy: 0.001)
        let messages = Set(result.warnings.map(\.message))
        XCTAssertTrue(messages.contains("ODT: a hyperlink with a disallowed target is read as text."))
        XCTAssertTrue(messages.contains("ODT: the field 'text:chapter' is not mapped when reading; its text is kept."))
        XCTAssertTrue(messages.contains("ODT: the drawing object 'draw:custom-shape' ('Pfeil') is not mapped when reading."))
        // A comment is modelled (ADR-0026): it is read, not reported.
        XCTAssertEqual(inlines.compactMap { ($0 as? Comment)?.author }, ["Anna"])
        XCTAssertFalse(messages.contains { $0.contains("comment") })
    }

    func testKeepsEmptyBandsAndNoteParagraphStyles() throws {
        let note = Footnote(blocks: [Paragraph(TextRun(text: "Notiz"))])
        let section = try Section(blocks: [Paragraph(inlines: [TextRun(text: "Text"), note])],
                                  header: HeaderFooter(blocks: [Paragraph(TextRun(text: "Kopf"))]))
        let read = try read(PortableDocument(DocumentMetadata(), section)).document
        let paragraph = try XCTUnwrap(read.sections[0].blocks.first as? Paragraph)
        let readNote = try XCTUnwrap(paragraph.inlines.compactMap { $0 as? Footnote }.first)
        XCTAssertNotNil((readNote.blocks.first as? Paragraph)?.style, "A note paragraph keeps the format of its own style.")

        let styles = "<office:master-styles><style:master-page style:name='Standard'>"
            + "<style:header style:display='false'><text:p>verborgen</text:p></style:header></style:master-page></office:master-styles>"
        let hidden = try OdtDocumentReader.read(buildPackage("<text:p>x</text:p>", stylesBody: styles)).document
        let header = try XCTUnwrap(hidden.sections[0].header, "An existing band element is a band.")
        XCTAssertTrue(header.blocks.isEmpty, "A hidden band has no content.")
    }

    /// Builds a minimal ODT package (content.xml + optional styles.xml) for
    /// synthetic checks.
    private func buildPackage(_ contentBody: String, stylesBody: String? = nil, automaticStyles: String = "") throws -> [UInt8] {
        let writer = ZipWriter()
        try writer.add("mimetype", Array(OdtNamespaces.mimeType.utf8), store: true)
        let content = "<office:document-content xmlns:office='\(office)'"
            + " xmlns:text='\(text)'"
            + " xmlns:table='\(OdtNamespaces.table)'"
            + " xmlns:style='\(style)'"
            + " xmlns:fo='\(OdtNamespaces.fo)'"
            + " xmlns:draw='\(OdtNamespaces.draw)'"
            + " xmlns:svg='\(OdtNamespaces.svg)'"
            + " xmlns:meta='\(OdtNamespaces.meta)'"
            + " xmlns:dc='\(OdtNamespaces.dublinCore)'"
            + " xmlns:xlink='\(OdtNamespaces.xlink)'>"
            + "<office:automatic-styles>\(automaticStyles)</office:automatic-styles>"
            + "<office:body><office:text>\(contentBody)</office:text></office:body>"
            + "</office:document-content>"
        try writer.add("content.xml", Array(content.utf8))
        if let stylesBody {
            let styles = "<office:document-styles xmlns:office='\(office)'"
                + " xmlns:style='\(style)' xmlns:fo='\(OdtNamespaces.fo)'"
                + " xmlns:text='\(text)'>\(stylesBody)</office:document-styles>"
            try writer.add("styles.xml", Array(styles.utf8))
        }
        return writer.finalize()
    }

    private func rgbPng(_ width: Int, _ height: Int) -> [UInt8] {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var ihdr = [UInt8](repeating: 0, count: 13)
        ihdr[0] = UInt8((width >> 24) & 0xFF); ihdr[1] = UInt8((width >> 16) & 0xFF)
        ihdr[2] = UInt8((width >> 8) & 0xFF); ihdr[3] = UInt8(width & 0xFF)
        ihdr[4] = UInt8((height >> 24) & 0xFF); ihdr[5] = UInt8((height >> 16) & 0xFF)
        ihdr[6] = UInt8((height >> 8) & 0xFF); ihdr[7] = UInt8(height & 0xFF)
        ihdr[8] = 8; ihdr[9] = 2
        appendChunk(&bytes, "IHDR", ihdr)
        appendChunk(&bytes, "IEND", [])
        return bytes
    }

    private func appendChunk(_ target: inout [UInt8], _ type: String, _ data: [UInt8]) {
        let length = data.count
        target.append(UInt8((length >> 24) & 0xFF)); target.append(UInt8((length >> 16) & 0xFF))
        target.append(UInt8((length >> 8) & 0xFF)); target.append(UInt8(length & 0xFF))
        target.append(contentsOf: Array(type.utf8))
        target.append(contentsOf: data)
        target.append(contentsOf: [0, 0, 0, 0])
    }

    // MARK: - O01/O03

    func testReturnsReadResultAndKeepsInputUntouched() throws {
        let package = try write(try PortableDocumentBuilder().paragraph("Text").build())
        let copy = package
        _ = try OdtDocumentReader.read(package)
        XCTAssertEqual(package, copy)
    }

    func testReadsMetadata() throws {
        let document = try PortableDocumentBuilder()
            .metadata(
                title: "Title", author: "Autor", subject: "Betreff",
                keywords: ["one", "two"], language: "de-DE",
                created: Date(timeIntervalSince1970: 1_790_000_000))
            .paragraph("x")
            .build()

        let metadata = try read(document).document.metadata
        XCTAssertEqual(metadata.title, "Title")
        XCTAssertEqual(metadata.author, "Autor")
        XCTAssertEqual(metadata.subject, "Betreff")
        XCTAssertEqual(metadata.language, "de-DE")
        XCTAssertEqual(metadata.keywords, ["one", "two"])
        XCTAssertEqual(
            metadata.created?.timeIntervalSince1970 ?? 0, 1_790_000_000, accuracy: 0.001)
    }

    func testReadsBlocksListsAndTables() throws {
        let document = try PortableDocumentBuilder()
            .heading("Heading", level: 1)
            .paragraph { p in
                _ = try p.text("Normal ").bold("fett").text(" ").span("kursiv", italic: true)
            }
            .bulletList("one", "two")
            .numberedList("first", "second")
            .table { t in t.header("A", "B").row("1", "2") }
            .build()

        let model = try read(document).document
        let blocks = model.sections[0].blocks
        XCTAssertEqual((blocks[0] as? Heading)?.level, .level1)
        XCTAssertGreaterThanOrEqual((blocks[1] as? Paragraph)?.inlines.count ?? 0, 3)
        XCTAssertEqual(TestLists.kind(model, blocks[2]), .bullet)
        XCTAssertEqual((blocks[2] as? ListBlock)?.items.count, 2)
        XCTAssertEqual(TestLists.kind(model, blocks[3]), .number)
        let table = blocks[4] as? TableBlock
        XCTAssertEqual(table?.rows.count, 2)
        XCTAssertEqual(table?.rows[0].isHeader, true)

        let runs = textRuns(blocks[1])
        XCTAssertTrue(runs.contains { $0.text == "fett" && ($0.bold == true) })
        XCTAssertTrue(runs.contains { $0.text == "kursiv" && ($0.italic == true) })
    }

    func testReadsParagraphFormatting() throws {
        var style = ParagraphStyle.default
        style = style.with(alignment: .center)
        style = try style.with(spaceBefore: Length(points: 6))
        style = try style.with(spaceAfter: Length(points: 3))
        style = style.with(leftIndent: try Length(points: 12))

        let document = try PortableDocument(
            DocumentMetadata(),
            try Section(Paragraph(inlines: [TextRun(text: "x")], style: style)))
        let paragraph = try read(document).document.sections[0].blocks[0] as! Paragraph

        XCTAssertEqual(paragraph.style.alignment, .center)
        XCTAssertEqual((paragraph.style.leftIndent ?? .zero).points, 12, accuracy: 0.01)
        XCTAssertEqual((paragraph.style.spaceBefore ?? .zero).points, 6, accuracy: 0.01)
        XCTAssertEqual((paragraph.style.spaceAfter ?? .zero).points, 3, accuracy: 0.01)
    }

    func testReadsImage() throws {
        let bytes = rgbPng(2, 2)
        let document = try PortableDocument(DocumentMetadata(), Section(
            try ImageBlock(
                bytes, mediaType: .png,
                width: try Length(points: 50), height: try Length(points: 40))))

        let result = try read(document)
        let image = result.document.sections
            .flatMap { $0.blocks }.compactMap { $0 as? ImageBlock }.first
        XCTAssertNotNil(image)
        XCTAssertEqual(image?.mediaType, .png)
        XCTAssertEqual(image?.data, bytes)
    }

    func testReadsHeaderFooter() throws {
        let section = try Section(
            blocks: [Paragraph(inlines: [TextRun(text: "body")])],
            header: HeaderFooter(Paragraph(inlines: [TextRun(text: "head")])),
            footer: HeaderFooter(Paragraph(inlines: [TextRun(text: "foot")])))
        let document = try PortableDocument(DocumentMetadata(), sections: [section])

        let readSection = try read(document).document.sections[0]
        XCTAssertTrue(
            readSection.header?.blocks.contains { plainText($0).contains("head") } ?? false)
        XCTAssertTrue(
            readSection.footer?.blocks.contains { plainText($0).contains("foot") } ?? false)
    }

    func testReadsFormattedRunWithSpaces() throws {
        let document = try PortableDocumentBuilder()
            .paragraph { p in
                _ = try p.bold("hello world").span("bold italic", bold: true, italic: true)
            }
            .build()

        let inlines = (try read(document).document.sections[0].blocks[0] as! Paragraph).inlines
        XCTAssertTrue(inlines.compactMap { $0 as? TextRun }.contains {
            $0.text == "hello world" && ($0.bold == true)
        })
        XCTAssertTrue(inlines.compactMap { $0 as? TextRun }.contains {
            $0.text == "bold italic" && $0.bold == true && $0.italic == true
        })
    }

    func testReadsSectionPageLayouts() throws {
        let document = try PortableDocument(
            DocumentMetadata(),
            sections: [
                try Section(blocks: [Paragraph(TextRun(text: "A"))], pageSize: .a4),
                try Section(blocks: [Paragraph(TextRun(text: "B"))], pageSize: .letter),
            ])

        let sections = try read(document).document.sections
        XCTAssertEqual(sections.count, 2)
        XCTAssertEqual(sections[0].pageSize.width.points, PageSize.a4.width.points, accuracy: 0.01)
        XCTAssertEqual(
            sections[1].pageSize.width.points, PageSize.letter.width.points, accuracy: 0.01)
    }

    /// O03: foreign ODTs can inherit the master page of a section via
    /// `style:parent-style-name`. The resolution follows the chain via
    /// content.xml and styles.xml.
    func testReadsSectionMasterPageViaParentStyle() throws {
        let contentBody = "<office:automatic-styles>"
            + "<style:style style:name='Break1' style:family='paragraph' style:master-page-name='Standard'/>"
            + "<style:style style:name='Break2' style:family='paragraph' style:parent-style-name='BaseBreak'/>"
            + "</office:automatic-styles>"
            + "<office:body><office:text>"
            + "<text:section text:name='S1' text:style-name='Sect1'>"
            + "<text:p text:style-name='Break1'>A</text:p></text:section>"
            + "<text:section text:name='S2' text:style-name='Sect2'>"
            + "<text:p text:style-name='Break2'>B</text:p></text:section>"
            + "</office:text></office:body>"
        // Note: automatic-styles must be inside office:document-content, before
        // office:body; the synthetic builder puts the body first, so use a raw
        // package here.

        let writer = ZipWriter()
        try writer.add("mimetype", Array(OdtNamespaces.mimeType.utf8), store: true)
        let content = "<office:document-content xmlns:office='\(office)'"
            + " xmlns:text='\(text)' xmlns:style='\(style)' xmlns:fo='\(OdtNamespaces.fo)'>"
            + contentBody
            + "</office:document-content>"
        try writer.add("content.xml", Array(content.utf8))
        let styles = "<office:document-styles xmlns:office='\(office)'"
            + " xmlns:style='\(style)' xmlns:fo='\(OdtNamespaces.fo)'>"
            + "<office:styles>"
            + "<style:style style:name='BaseBreak' style:family='paragraph' style:master-page-name='Standard2'/>"
            + "</office:styles>"
            + "<office:automatic-styles>"
            + "<style:page-layout style:name='pm1'><style:page-layout-properties"
            + " fo:page-width='595.28pt' fo:page-height='841.89pt' fo:margin-top='72pt'"
            + " fo:margin-right='72pt' fo:margin-bottom='72pt' fo:margin-left='72pt'/></style:page-layout>"
            + "<style:page-layout style:name='pm2'><style:page-layout-properties"
            + " fo:page-width='612pt' fo:page-height='792pt' fo:margin-top='72pt'"
            + " fo:margin-right='72pt' fo:margin-bottom='72pt' fo:margin-left='72pt'/></style:page-layout>"
            + "</office:automatic-styles>"
            + "<office:master-styles>"
            + "<style:master-page style:name='Standard' style:page-layout-name='pm1'/>"
            + "<style:master-page style:name='Standard2' style:page-layout-name='pm2'/>"
            + "</office:master-styles>"
            + "</office:document-styles>"
        try writer.add("styles.xml", Array(styles.utf8))

        let sections = try OdtDocumentReader.read(writer.finalize()).document.sections
        XCTAssertEqual(sections.count, 2)
        XCTAssertEqual(sections[0].pageSize.width.points, 595.28, accuracy: 0.1)
        XCTAssertEqual(sections[1].pageSize.width.points, 612, accuracy: 0.1)
    }

    // MARK: - Malformed input / roundtrip

    func testGarbageInputRaisesValidation() throws {
        let garbage = Array("this is not a document".utf8)
        XCTAssertThrowsError(try OdtDocumentReader.read(garbage)) { error in
            guard case RegletError.validation = error else {
                return XCTFail("Expected .validation, got \(error)")
            }
        }
    }

    func testMissingContentRaisesValidation() throws {
        // Without content.xml and styles.xml the package holds no document (with styles.xml it is an empty template).
        let writer = ZipWriter()
        try writer.add("meta.xml", Array("<a/>".utf8))
        XCTAssertThrowsError(try OdtDocumentReader.read(writer.finalize())) { error in
            guard case RegletError.validation = error else {
                return XCTFail("Expected .validation, got \(error)")
            }
        }
    }

    func testWithoutSectionsIsRead() throws {
        // LibreOffice puts content directly into office:text, without
        // text:section.
        let package = try buildPackage(
            "<text:h text:outline-level='1'>Title</text:h><text:p>Paragraph</text:p>")
        let result = try OdtDocumentReader.read(package)
        let blocks = result.document.sections[0].blocks
        XCTAssertTrue(blocks[0] is Heading)
        XCTAssertTrue(blocks[1] is Paragraph)
    }

    func testHugeSpaceCountIsRejected() throws {
        let package = try buildPackage("<text:p>a<text:s text:c='2000000000'/>b</text:p>")
        XCTAssertThrowsError(try OdtDocumentReader.read(package)) { error in
            guard case let RegletError.validation(message) = error,
                  message.contains("limit") else {
                return XCTFail("Expected a limit validation error, got \(error)")
            }
        }
    }

    func testSpaceCountAtIntMaxDoesNotTrap() throws {
        // `Int.max` characters after existing text must be rejected, not
        // overflow the running count.
        let package = try buildPackage(
            "<text:p>a<text:s text:c='9223372036854775807'/>b</text:p>")
        XCTAssertThrowsError(try OdtDocumentReader.read(package)) { error in
            guard case RegletError.validation = error else {
                return XCTFail("Expected .validation, got \(error)")
            }
        }
    }

    func testLongParentStyleChainDoesNotOverflowStack() throws {
        // A long `style:parent-style-name` chain is not bounded by XML nesting;
        // resolution must stay iterative.
        let count = 20_000
        var definitions = ""
        for index in 0..<count {
            definitions += "<style:style style:name='S\(index)' style:family='paragraph'"
                + " style:parent-style-name='S\(index + 1)'/>"
        }
        let body = "<style:style style:name='S\(count)' style:family='paragraph'/>"
        let contentBody = "<office:automatic-styles>\(definitions)\(body)</office:automatic-styles>"
            + "<office:body><office:text><text:p text:style-name='S0'>x</text:p>"
            + "</office:text></office:body>"
        let package = try buildRawPackage(contentBody)
        let result = try OdtDocumentReader.read(package)
        XCTAssertEqual(plainText(result.document.sections[0].blocks[0]), "x")
    }

    /// Builds a raw content.xml where the body content is inserted verbatim
    /// (so automatic-styles can precede office:body).
    private func buildRawPackage(_ contentBody: String) throws -> [UInt8] {
        let writer = ZipWriter()
        try writer.add("mimetype", Array(OdtNamespaces.mimeType.utf8), store: true)
        let content = "<office:document-content xmlns:office='\(office)'"
            + " xmlns:text='\(text)' xmlns:table='\(OdtNamespaces.table)'"
            + " xmlns:style='\(style)' xmlns:fo='\(OdtNamespaces.fo)'"
            + " xmlns:draw='\(OdtNamespaces.draw)' xmlns:svg='\(OdtNamespaces.svg)'"
            + " xmlns:meta='\(OdtNamespaces.meta)' xmlns:dc='\(OdtNamespaces.dublinCore)'"
            + " xmlns:xlink='\(OdtNamespaces.xlink)'>\(contentBody)</office:document-content>"
        try writer.add("content.xml", Array(content.utf8))
        return writer.finalize()
    }

    func testAnnotationsAndImagesAreNotInlined() throws {
        let package = try buildPackage(
            "<text:p>Body<office:annotation><text:p>Comment</text:p></office:annotation>"
                + "<draw:frame><draw:image/></draw:frame>"
                + "<text:a>link<text:s text:c='2'/>text</text:a></text:p>")
        let result = try OdtDocumentReader.read(package)
        XCTAssertEqual(plainText(result.document.sections[0].blocks[0]), "Bodylink  text")
        XCTAssertTrue(result.warnings.contains { $0.message.contains("image") })
        let comments = (result.document.sections[0].blocks[0] as? Paragraph)?.inlines.compactMap { $0 as? Comment } ?? []
        XCTAssertEqual(comments.map(\.paragraphs), [["Comment"]])
        XCTAssertFalse(result.warnings.contains { $0.message.contains("comment") })
    }

    func testCancellationIsHonored() throws {
        let package = try write(try PortableDocumentBuilder().paragraph("Text").build())
        XCTAssertThrowsError(try OdtDocumentReader.read(package, isCancelled: { true }))
    }

    func testRoundTripViaSourcePreservation() throws {
        let original = try write(try PortableDocumentBuilder().paragraph("Hallo").build())
        let read = try OdtDocumentReader.read(original)
        // The reader marks the document pristine; ODT preservation is not yet
        // ported, but the source package is carried over.
        XCTAssertEqual(read.document.sourcePackage, original)
    }

    func testFuzzRandomBytesDoesNotCrash() throws {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let count = Int.random(in: 0...512, using: &generator)
            let bytes = (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
            do {
                _ = try OdtDocumentReader.read(bytes)
            } catch is RegletError {
                // Expected for malformed input.
            } catch {
                XCTFail("Unexpected error type \(error) for random input.")
            }
        }
    }
}
