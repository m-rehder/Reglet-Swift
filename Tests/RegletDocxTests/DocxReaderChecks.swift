import Foundation
import XCTest
@testable import RegletCore
@testable import RegletDocx
import RegletXml

/// Port of the DOCX parts of the .NET `ReaderChecks` and `MalformedInputChecks`
/// compatibility suites. The ODT/PDF checks live with their own targets.
final class DocxReaderChecks: XCTestCase {
    func testGeneralFieldAndBookmarkRangeRoundTrip() throws {
        let first = Paragraph(inlines: [try Bookmark(name: "Range"), TextRun(text: "hello")])
        let second = Paragraph(inlines: [TextRun(text: "world"), try BookmarkEnd(name: "Range"), try Field(instruction: "REF Range")])
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: [first, second]))
        let result = try read(document).document.sections[0].blocks.compactMap { $0 as? Paragraph }
        XCTAssertEqual((result[0].inlines.first as? Bookmark)?.name, "Range")
        XCTAssertEqual((result[1].inlines.first { $0 is BookmarkEnd } as? BookmarkEnd)?.name, "Range")
        let field = try XCTUnwrap(result[1].inlines.first { $0 is Field } as? Field)
        XCTAssertEqual(field.instruction, "REF Range")
        XCTAssertEqual(field.result, "hello world")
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

    func testComplexFieldKeepsCachedTabsAndNestedResults() throws {
        let xml = """
        <w:p><w:r><w:fldChar w:fldCharType='begin'/><w:instrText> IF 1 = 1 yes no </w:instrText><w:fldChar w:fldCharType='separate'/></w:r>
        <w:r><w:t>before</w:t><w:tab/></w:r>
        <w:r><w:fldChar w:fldCharType='begin'/><w:instrText> SEQ Inner </w:instrText><w:fldChar w:fldCharType='separate'/><w:t>2</w:t><w:fldChar w:fldCharType='end'/></w:r>
        <w:r><w:t>after</w:t><w:fldChar w:fldCharType='end'/></w:r></w:p>
        """
        let document = try DocxDocumentReader.read(buildPackage(xml)).document
        let paragraph = try XCTUnwrap(document.sections[0].blocks.first as? Paragraph)
        let field = try XCTUnwrap(paragraph.inlines.first as? Field)
        XCTAssertEqual(field.result, "before\t2after")
    }

    func testNewBookmarkIdDoesNotCollideWithPreservedBlock() throws {
        let original = try PortableDocument(DocumentMetadata(), Section(blocks: [
            Paragraph(inlines: [try Bookmark(name: "Old"), TextRun(text: "first")]),
            Paragraph(TextRun(text: "old")),
        ]))
        let source = try read(original).document
        let edited = try source.with(sections: [Section(blocks: [source.sections[0].blocks[0],
            Paragraph(inlines: [try Bookmark(name: "old"), TextRun(text: "new")])])])
        let package = try ZipReader(write(edited))
        let xml = try TemplatePackage.loadXml(XCTUnwrap(package.read("word/document.xml")))
        let ids = xml.descendants().filter { $0.name == XmlName(namespace: w, localName: "bookmarkStart") }
            .compactMap { $0.attribute(w, "id") }
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(Set(ids).count, 2)
        XCTAssertTrue(xml.descendants().contains { $0.attribute(w, "name") == "old_2" })
    }

    func testGeneralFieldInstructionRespectsXmlCharacterPolicy() throws {
        let document = try PortableDocument(DocumentMetadata(), Section(Paragraph(try Field(instruction: "QUOTE bad\u{1}"))))
        let bytes = try write(document)
        let package = try ZipReader(bytes)
        let xml = String(decoding: try XCTUnwrap(package.read("word/document.xml")), as: UTF8.self)
        XCTAssertTrue(xml.contains("bad\u{FFFD}"))
        let options = DocxWriteOptions(options: WriteOptions(invalidXmlCharacters: .fail))
        XCTAssertThrowsError(try DocxDocumentWriter.run(document, options: options))
    }

    func testBookmarkNamesRemainDistinctAndLinksUseWrittenNames() throws {
        let inlines: [Inline] = [try Bookmark(name: "A B"), try Bookmark(name: "A_B"), try Bookmark(name: "_hidden"),
                                 try Hyperlink(target: "#A_B", text: "jump"), try PageRefField(bookmarkName: "A_B")]
        let document = try PortableDocument(DocumentMetadata(), Section(Paragraph(inlines: inlines)))
        let package = try ZipReader(write(document))
        let xml = String(decoding: try XCTUnwrap(package.read("word/document.xml")), as: UTF8.self)
        XCTAssertTrue(xml.contains("w:name=\"A_B\""))
        XCTAssertTrue(xml.contains("w:name=\"A_B_2\""))
        XCTAssertTrue(xml.contains("w:name=\"_hidden\""))
        XCTAssertTrue(xml.contains("w:anchor=\"A_B_2\""))
        XCTAssertTrue(xml.contains("PAGEREF A_B_2"))
    }
    // MARK: - Helpers

    private func write(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &output)
        return output
    }

    private func read(_ document: PortableDocument) throws -> ReadResult {
        try DocxDocumentReader.read(try write(document))
    }

    private func plainText(_ result: ReadResult) -> String {
        result.document.sections.flatMap { $0.blocks }.map(plainText).joined(separator: " ")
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

    /// Builds an 8-bit RGB PNG without compression concerns (the readers use
    /// the raw bytes for the media part).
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

    /// Builds a minimal DOCX package for synthetic body-parse checks.
    private func buildPackage(
        _ bodyXml: String, extraParts: [(String, String)] = []
    ) throws -> [UInt8] {
        let writer = ZipWriter()
        let document = "<w:document xmlns:w='\(DocxConstants.wordprocessingML)'>"
            + "<w:body>\(bodyXml)</w:body></w:document>"
        try writer.add("word/document.xml", Array(document.utf8))
        for (path, xml) in extraParts {
            try writer.add(path, Array(xml.utf8))
        }
        return writer.finalize()
    }

    private let w = DocxConstants.wordprocessingML

    // MARK: - O01/O02

    func testReturnsReadResultAndKeepsInputUntouched() throws {
        let document = try PortableDocumentBuilder().paragraph("Text").build()
        let package = try write(document)
        let copy = package
        _ = try DocxDocumentReader.read(package)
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
        // The same instant, regardless of the time zone offset.
        XCTAssertEqual(
            metadata.created?.timeIntervalSince1970 ?? 0, 1_790_000_000, accuracy: 0.001)
    }

    func testReadsBlocks() throws {
        let document = try PortableDocumentBuilder()
            .metadata(title: "B")
            .paragraph { p in
                try p.text("Normal ").bold("fett").text(" ")
                    .span("kursiv", italic: true, fontSize: try Length(points: 14))
            }
            .pageBreak()
            .paragraph("Ende")
            .build()

        let blocks = try read(document).document.sections[0].blocks
        XCTAssertEqual(blocks.count, 3)
        XCTAssertTrue(blocks[1] is PageBreak)

        let inlines = (blocks[0] as! Paragraph).inlines
        XCTAssertEqual(inlines.count, 4)
        XCTAssertEqual((inlines[0] as? TextRun)?.text, "Normal ")
        XCTAssertEqual((inlines[1] as? TextRun)?.text, "fett")
        XCTAssertEqual((inlines[1] as? TextRun)?.bold, true)
        XCTAssertEqual((inlines[3] as? TextRun)?.text, "kursiv")
        XCTAssertEqual((inlines[3] as? TextRun)?.italic, true)
        XCTAssertEqual((inlines[3] as? TextRun)?.fontSize?.points, 14)
    }

    func testReadsListsAndTables() throws {
        let document = try PortableDocumentBuilder()
            .bulletList("one", "two")
            .numberedList("first", "second")
            .table { t in
                t.header("A", "B").row("1", "2")
                    .columnWidths([try Length(centimeters: 3), try Length(centimeters: 5)])
            }
            .build()

        let model = try read(document).document
        let blocks = model.sections[0].blocks
        XCTAssertEqual(blocks.count, 3)
        let bullet = blocks[0] as? ListBlock
        XCTAssertEqual(TestLists.kind(model, bullet), .bullet)
        XCTAssertEqual(bullet?.items.count, 2)
        let numbered = blocks[1] as? ListBlock
        XCTAssertEqual(TestLists.kind(model, numbered), .number)
        XCTAssertEqual(numbered?.items.count, 2)
        let table = blocks[2] as? TableBlock
        XCTAssertNotNil(table)
        XCTAssertEqual(table?.rows.count, 2)
        XCTAssertEqual(table?.rows[0].isHeader, true)
        let cell = table?.rows[0].cells[0].blocks[0] as? Paragraph
        XCTAssertEqual(cell?.inlines.count, 1)
        XCTAssertEqual((cell?.inlines[0] as? TextRun)?.text, "A")
    }

    func testReadsPageBreakAndField() throws {
        let document = try PortableDocument(
            DocumentMetadata(),
            sections: [
                try Section(Paragraph(TextRun(text: "Page "))),
                try Section(Paragraph(inlines: [TextRun(text: "Blatt "), PageNumberField()])),
            ])
        let read = try read(document)
        XCTAssertEqual(read.document.sections.count, 2)
        let second = read.document.sections[1].blocks[0] as? Paragraph
        XCTAssertEqual(second?.inlines.count, 2)
        XCTAssertTrue(second?.inlines[1] is PageNumberField)
    }

    func testReadsParagraphSpacingAndIndents() throws {
        let document = try PortableDocumentBuilder()
            .paragraph { p in
                p.text("Paragraph").alignment(.justify)
                _ = try p.spaceBefore(try Length(points: 12))
                _ = try p.spaceAfter(try Length(points: 8))
                _ = p.leftIndent(try Length(points: 24))
                _ = p.rightIndent(try Length(points: 6))
            }
            .build()

        let style = (try read(document).document.sections[0].blocks[0] as! Paragraph).style
        XCTAssertEqual((style.spaceBefore ?? .zero).points, 12)
        XCTAssertEqual((style.spaceAfter ?? .zero).points, 8)
        XCTAssertEqual((style.leftIndent ?? .zero).points, 24)
        XCTAssertEqual((style.rightIndent ?? .zero).points, 6)
        XCTAssertEqual(style.alignment, .justify)
    }

    func testReadsHeaderVariants() throws {
        let firstHeader = HeaderFooter(Paragraph(inlines: [TextRun(text: "first")]))
        let evenFooter = HeaderFooter(Paragraph(inlines: [TextRun(text: "even")]))
        let section = try Section(
            blocks: [Paragraph(inlines: [TextRun(text: "body")])],
            firstHeader: firstHeader, evenFooter: evenFooter)
        let document = try PortableDocument(DocumentMetadata(), sections: [section])

        let readSection = try read(document).document.sections[0]
        XCTAssertEqual(textRuns(readSection.firstHeader?.blocks.first ?? PageBreak()).first?.text, "first")
        XCTAssertEqual(textRuns(readSection.evenFooter?.blocks.first ?? PageBreak()).first?.text, "even")
    }

    func testReadsImage() throws {
        let bytes = rgbPng(2, 2)
        let document = try PortableDocument(DocumentMetadata(), sections: [
            try Section(ImageBlock(
                bytes, mediaType: .png,
                width: try Length(points: 50), height: try Length(points: 40))),
        ])

        let image = try read(document).document.sections
            .flatMap { $0.blocks }.compactMap { $0 as? ImageBlock }.first
        XCTAssertNotNil(image)
        XCTAssertEqual(image?.mediaType, .png)
        XCTAssertEqual(image?.data, bytes)
    }

    // MARK: - Malformed input / Word-typical structures

    func testReadsTextInRunContainersAndBreaks() throws {
        let body = "<w:p><w:r><w:t xml:space='preserve'>Visit </w:t></w:r>"
            + "<w:hyperlink><w:r><w:t>example.com</w:t></w:r></w:hyperlink>"
            + "<w:ins><w:r><w:t xml:space='preserve'> now</w:t></w:r></w:ins>"
            + "<w:del><w:r><w:delText>gone</w:delText></w:r></w:del></w:p>"
            + "<w:p><w:r><w:br w:type='page'/><w:t>After break</w:t></w:r></w:p>"
            + "<w:p><w:r><w:t>a</w:t><w:tab/><w:t>b</w:t><w:br/><w:t>c</w:t><w:drawing/></w:r></w:p>"
            + "<w:sdt><w:sdtContent><w:p><w:r><w:t>In control</w:t></w:r></w:p></w:sdtContent></w:sdt>"

        let result = try DocxDocumentReader.read(try buildPackage(body))
        let blocks = result.document.sections[0].blocks
        XCTAssertEqual(blocks.count, 5)
        // The deletion is a tracked change (ADR-0027): its text is read between the markers.
        XCTAssertEqual(plainText(blocks[0]), "Visit example.com nowgone")
        XCTAssertTrue(blocks[1] is PageBreak)
        XCTAssertEqual(plainText(blocks[2]), "After break")
        XCTAssertEqual(plainText(blocks[3]), "a\tb\nc")
        XCTAssertEqual(plainText(blocks[4]), "In control")
        XCTAssertTrue(result.warnings.contains { $0.message.contains("drawing") })
    }

    func testPageFieldWithCachedResultIsNotDuplicated() throws {
        let body = "<w:p><w:r><w:t xml:space='preserve'>Page </w:t></w:r>"
            + "<w:r><w:fldChar w:fldCharType='begin'/></w:r><w:r><w:instrText> PAGE </w:instrText></w:r>"
            + "<w:r><w:fldChar w:fldCharType='separate'/></w:r><w:r><w:t>1</w:t></w:r>"
            + "<w:r><w:fldChar w:fldCharType='end'/></w:r>"
            + "<w:r><w:t xml:space='preserve'> of </w:t></w:r>"
            + "<w:r><w:fldChar w:fldCharType='begin'/></w:r><w:r><w:instrText> NUMPAGES </w:instrText></w:r>"
            + "<w:r><w:fldChar w:fldCharType='separate'/></w:r><w:r><w:t>5</w:t></w:r>"
            + "<w:r><w:fldChar w:fldCharType='end'/></w:r></w:p>"

        let result = try DocxDocumentReader.read(try buildPackage(body))
        let inlines = (result.document.sections[0].blocks[0] as! Paragraph).inlines
        XCTAssertEqual(inlines.filter { $0 is PageNumberField }.count, 1)
        XCTAssertEqual(inlines.filter { $0 is PageCountField }.count, 1)
        XCTAssertEqual(plainText(result.document.sections[0].blocks[0]), "Page  of ")
    }

    func testFlatListHasNoNestingWarning() throws {
        let document = try PortableDocumentBuilder().bulletList("a", "b", "c").build()
        let result = try read(document)
        XCTAssertTrue(result.warnings.isEmpty)
        let list = result.document.sections[0].blocks.first as? ListBlock
        XCTAssertEqual(list?.items.count, 3)
    }

    func testDuplicateNumIdIsTolerated() throws {
        let numbering = "<w:numbering xmlns:w='\(w)'>"
            + "<w:abstractNum w:abstractNumId='0'><w:lvl w:ilvl='0'><w:numFmt w:val='bullet'/></w:lvl></w:abstractNum>"
            + "<w:num w:numId='1'><w:abstractNumId w:val='0'/></w:num>"
            + "<w:num w:numId='1'><w:abstractNumId w:val='0'/></w:num></w:numbering>"
        let body = "<w:p><w:pPr><w:numPr><w:ilvl w:val='0'/><w:numId w:val='1'/></w:numPr></w:pPr>"
            + "<w:r><w:t>x</w:t></w:r></w:p>"

        let result = try DocxDocumentReader.read(
            try buildPackage(body, extraParts: [("word/numbering.xml", numbering)]))
        let list = result.document.sections[0].blocks.first as? ListBlock
        XCTAssertEqual(TestLists.kind(result.document, list), .bullet)
    }

    func testNumberingWithTenLevelsIsRead() throws {
        let levels = (0..<10).map { level in
            "<w:lvl w:ilvl='\(level)'><w:numFmt w:val='\(level == 9 ? "bullet" : "decimal")'/></w:lvl>"
        }.joined()
        let numbering = "<w:numbering xmlns:w='\(w)'><w:abstractNum w:abstractNumId='0'>\(levels)</w:abstractNum>"
            + "<w:num w:numId='1'><w:abstractNumId w:val='0'/></w:num></w:numbering>"
        let body = "<w:p><w:pPr><w:numPr><w:ilvl w:val='0'/><w:numId w:val='1'/></w:numPr></w:pPr>"
            + "<w:r><w:t>x</w:t></w:r></w:p>"

        let result = try DocxDocumentReader.read(
            try buildPackage(body, extraParts: [("word/numbering.xml", numbering)]))
        XCTAssertEqual(result.document.numbering.count, 1)
        XCTAssertTrue(result.document.numbering[0].levels.allSatisfy { $0.kind == .number },
                      "a definition with ten levels is read; the tenth is dropped")
    }

    func testGarbageInputRaisesValidation() throws {
        let garbage = Array("this is not a document".utf8)
        XCTAssertThrowsError(try DocxDocumentReader.read(garbage)) { error in
            guard case RegletError.validation = error else {
                return XCTFail("Expected .validation, got \(error)")
            }
        }
    }

    func testReadsTableLayout() throws {
        // Port of the .NET table import (AJ01): widths, borders, padding, spans, heights, cells.
        let red = try Color(hex: "C00000")
        let none = try ParagraphBorder(style: .none)
        let table = try TableBlock(rows: [
            TableRow(cells: [TableCell(blocks: [Paragraph(TextRun(text: "breit"))], columnSpan: 2, background: red), TableCell("c")],
                     isHeader: true, height: Length(points: 30), heightRule: .exactly),
            TableRow(cells: [TableCell(blocks: [Paragraph(TextRun(text: "hoch"))], verticalAlignment: .center, rowSpan: 2,
                                       borders: ParagraphBorders(top: ParagraphBorder(style: .double, width: Length(points: 1), color: red), left: none)),
                             TableCell("b"), TableCell("x")],
                     height: Length(points: 20), heightRule: .atLeast),
            TableRow(cells: [TableCell(blocks: [Paragraph(TextRun(text: "e"))], verticalAlignment: .bottom), TableCell("f")]),
        ], columnWidths: [Length(points: 100), Length(points: 80), Length(points: 60)],
           border: ParagraphBorder(style: .single, width: Length(points: 1.5)), cellPadding: Length(points: 4))
        let half = try TableBlock(rows: [TableRow(cells: [TableCell("halb")])], widthPercent: 50)
        let read = try read(PortableDocument(DocumentMetadata(), Section(blocks: [table, half]))).document
        let tables = read.sections[0].blocks.compactMap { $0 as? TableBlock }
        let first = try XCTUnwrap(tables.first)
        XCTAssertEqual(first.columnWidths?.map(\.points), [100, 80, 60])
        XCTAssertEqual(first.border?.width.points, 1.5)
        XCTAssertEqual(first.cellPadding?.points, 4)
        XCTAssertEqual(first.rows[0].isHeader, true)
        XCTAssertEqual(first.rows[0].height?.points, 30)
        XCTAssertEqual(first.rows[0].heightRule, .exactly)
        XCTAssertEqual(first.rows[1].heightRule, .atLeast)
        XCTAssertEqual(first.rows[0].cells[0].columnSpan, 2)
        XCTAssertEqual(first.rows[0].cells[0].background, red)
        let tall = first.rows[1].cells[0]
        XCTAssertEqual(tall.rowSpan, 2)
        XCTAssertEqual(tall.verticalAlignment, .center)
        XCTAssertEqual(tall.borders?.top?.style, .double)
        XCTAssertEqual(tall.borders?.left?.style, BorderStyle.none, "An explicit border-off stays.")
        XCTAssertEqual(first.rows[2].cells.count, 2, "The continued cell of the row span is not a cell of its own.")
        XCTAssertEqual(first.rows[2].cells[0].verticalAlignment, .bottom)
        XCTAssertEqual(try XCTUnwrap(tables.last?.widthPercent), 50, accuracy: 0.001)
    }

    func testReadsAnchoredImages() throws {
        var blocks: [Block] = []
        for wrap: ImageWrap in [.square, .topAndBottom, .through, .behind, .inFront] {
            blocks.append(try ImageBlock(rgbPng(8, 4), mediaType: .png, crop: wrap == .square ? ImageCrop(left: 0.1, top: 0, right: 0.2, bottom: 0) : nil,
                                         wrap: wrap, offsetX: Length(points: 20), offsetY: Length(points: 10)))
        }
        let read = try read(PortableDocument(DocumentMetadata(), Section(blocks: blocks)))
        let images = read.document.sections[0].blocks.compactMap { $0 as? ImageBlock }
        XCTAssertEqual(images.map(\.wrap), [.square, .topAndBottom, .through, .behind, .inFront])
        XCTAssertEqual(images[0].offsetX?.points, 20)
        XCTAssertEqual(images[0].offsetY?.points, 10)
        XCTAssertEqual(images[0].crop, ImageCrop(left: 0.1, top: 0, right: 0.2, bottom: 0))
        XCTAssertNil(images[1].crop)
    }

    func testFiltersLinkTargetsAndReportsUnmappedContent() throws {
        let body = """
            <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
            xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><w:body><w:p>\
            <w:hyperlink r:id="rId1"><w:r><w:t>gefährlich</w:t></w:r></w:hyperlink>\
            <w:hyperlink r:id="rId2"><w:r><w:t>gut</w:t></w:r></w:hyperlink>\
            <w:commentRangeStart w:id="1"/><w:r><w:t>kommentiert</w:t></w:r><w:commentRangeEnd w:id="1"/>\
            <w:del w:id="2" w:author="A"><w:r><w:delText>weg</w:delText></w:r></w:del>\
            <w:r><w:object><o:OLEObject xmlns:o="urn:schemas-microsoft-com:office:office" ProgID="Excel.Sheet.12"/></w:object></w:r>\
            </w:p></w:body></w:document>
            """
        let rels = """
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
            <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="javascript:alert(1)" TargetMode="External"/>\
            <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://example.com" TargetMode="External"/>\
            </Relationships>
            """
        let writer = ZipWriter()
        try writer.add("word/document.xml", Array(body.utf8))
        try writer.add("word/_rels/document.xml.rels", Array(rels.utf8))
        let result = try DocxDocumentReader.read(writer.finalize())
        let inlines = (result.document.sections[0].blocks[0] as! Paragraph).inlines
        XCTAssertEqual(inlines.compactMap { ($0 as? Hyperlink)?.target }, ["https://example.com"])
        XCTAssertTrue(inlines.contains { ($0 as? TextRun)?.text == "gefährlich" }, "The text of a filtered link stays.")
        XCTAssertTrue(inlines.contains { ($0 as? TrackedChange)?.kind == .deletion }, "The deletion is a tracked change.")
        let messages = Set(result.warnings.map(\.message))
        XCTAssertTrue(messages.contains("DOCX: a hyperlink with a disallowed target is read as text."))
        XCTAssertTrue(messages.contains("DOCX: a comment is not mapped when reading; its anchor is lost when the body changes."))
        XCTAssertFalse(messages.contains { $0.contains("tracked change") }, "A tracked deletion is modelled, not reported.")
        // An OLE object without a data part (ADR-0029) is named by its program id and left out.
        XCTAssertTrue(messages.contains { $0.contains("'Excel.Sheet.12'") && $0.contains("no data part") })
    }

    func testLinkTargetFilter() {
        for allowed in ["https://a.b", "HTTP://a", "mailto:x@y", "#mark", "docs/a.docx", "a?b:c"] {
            XCTAssertTrue(ReaderGuard.isAllowedLinkTarget(allowed), allowed)
        }
        for rejected in ["javascript:alert(1)", " java\tscript:x", "file:///etc", "//server/share", "\\\\server\\share", "smb:x",
                         "javascript:\u{301}alert(1)", ":x"] {
            XCTAssertFalse(ReaderGuard.isAllowedLinkTarget(rejected), rejected)
        }
    }

    func testMissingDocumentPartRaisesValidation() throws {
        let writer = ZipWriter()
        try writer.add("word/styles.xml", Array("<a/>".utf8))
        let package = writer.finalize()
        XCTAssertThrowsError(try DocxDocumentReader.read(package)) { error in
            guard case RegletError.validation = error else {
                return XCTFail("Expected .validation, got \(error)")
            }
        }
    }

    func testMalformedXmlRaisesValidation() throws {
        let writer = ZipWriter()
        try writer.add("word/document.xml", Array("<w:document".utf8))
        let package = writer.finalize()
        XCTAssertThrowsError(try DocxDocumentReader.read(package)) { error in
            guard case RegletError.validation = error else {
                return XCTFail("Expected .validation, got \(error)")
            }
        }
    }

    func testCancellationIsHonored() throws {
        let document = try PortableDocumentBuilder().paragraph("Text").build()
        let package = try write(document)
        XCTAssertThrowsError(try DocxDocumentReader.read(package, isCancelled: { true }))
    }

    func testHostileSizesAndValuesDoNotTrap() throws {
        // Enormous twip/size/page values must not overflow or trap; the reader
        // either reads a clamped value or rejects the document.
        let body = "<w:p><w:pPr><w:spacing w:before='99999999999999999999' w:after='-1'/>"
            + "<w:ind w:left='1e300' w:right='-99999999999999999999' w:firstLine='nan'/></w:pPr>"
            + "<w:r><w:rPr><w:sz w:val='inf'/></w:rPr><w:t>x</w:t></w:r></w:p>"
            + "<w:sectPr><w:pgSz w:w='99999999999999999999' w:h='-5'/>"
            + "<w:pgMar w:top='1e300' w:left='-99999999999999999999'/></w:sectPr>"

        // Either a validation error or a sanitised document; never a crash.
        do {
            let result = try DocxDocumentReader.read(try buildPackage(body))
            _ = result.document.sections[0].pageSize
        } catch {
            guard case RegletError.validation = error else {
                return XCTFail("Expected .validation, got \(error)")
            }
        }
    }

    func testFuzzRandomBytesDoesNotCrash() throws {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let count = Int.random(in: 0...512, using: &generator)
            let bytes = (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
            do {
                _ = try DocxDocumentReader.read(bytes)
            } catch is RegletError {
                // Expected for malformed input.
            } catch {
                XCTFail("Unexpected error type \(error) for random input.")
            }
        }
    }

    func testNonAsciiHexColorDoesNotTrap() throws {
        // Fullwidth digits report `isHexDigit == true` in Swift; a naive
        // implementation would trap in `Color(hex:)`'s forced `Int(_:)`.
        let body = "<w:p><w:r><w:rPr><w:color w:val='ＦＦ００ＡＢ'/></w:rPr>"
            + "<w:t>x</w:t></w:r></w:p>"
        let result = try DocxDocumentReader.read(try buildPackage(body))
        let run = textRuns(result.document.sections[0].blocks[0]).first
        XCTAssertNil(run?.color)
    }

    func testEmptyExternalHyperlinkTargetDoesNotCrash() throws {
        let rels = "<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'>"
            + "<Relationship Id='rId9' Type='\(DocxConstants.hyperlinkRelationship)' "
            + "Target='' TargetMode='External'/></Relationships>"
        let body = "<w:p><w:hyperlink r:id='rId9' xmlns:r='\(DocxConstants.relationships)'>"
            + "<w:r><w:t>text</w:t></w:r></w:hyperlink></w:p>"
        // The empty target is read as plain text instead of crashing.
        let result = try DocxDocumentReader.read(try buildPackage(
            body, extraParts: [("word/_rels/document.xml.rels", rels)]))
        XCTAssertEqual(plainText(result.document.sections[0].blocks[0]), "text")
    }
}
