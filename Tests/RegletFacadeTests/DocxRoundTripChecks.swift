import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx

/// Model → DOCX → model for what the reader used to lose (port of the .NET `DocxRoundTripChecks`): the padding of a single
/// cell, the alignment of a picture-only paragraph, empty paragraphs, an empty first-page footer, and a paragraph font
/// that Word stores on the mark and on every run. Also: stray and unclosed condition markers leave no empty paragraph.
final class DocxRoundTripChecks: XCTestCase {
    private let png = Array(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!)

    private func roundTrip(_ sections: [Section]) throws -> PortableDocument {
        var bytes: [UInt8] = []
        _ = try DocxDocumentWriter.write(try PortableDocument(DocumentMetadata(), sections: sections), to: &bytes)
        return try DocxDocumentReader.read(bytes).document
    }

    private func points(_ value: Double) throws -> Length { try Length(points: value) }

    func testCellPaddingSurvives() throws {
        let own = try TableCell(blocks: [Paragraph(TextRun(text: "own"))], padding: points(1.2))
        let axes = try TableCell(blocks: [Paragraph(TextRun(text: "axes"))], paddingHorizontal: points(2), paddingVertical: points(1))
        let table = try TableBlock(rows: [try TableRow(cells: [own, axes, TableCell("plain")])])
        let tablePadded = try TableBlock(rows: [try TableRow(cells: [TableCell("a"), TableCell("b")])], cellPadding: points(4))
        let read = try roundTrip([try Section(blocks: [table, tablePadded])]).sections[0].blocks.compactMap { $0 as? TableBlock }
        let cells = read[0].rows[0].cells
        XCTAssertEqual(cells[0].padding, try points(1.2), "a cell's own padding is read back")
        XCTAssertEqual(cells[1].paddingHorizontal, try points(2))
        XCTAssertEqual(cells[1].paddingVertical, try points(1), "padding per axis is read back")
        XCTAssertTrue(cells[2].padding == nil && cells[2].paddingHorizontal == nil, "a cell without its own padding gets none")
        XCTAssertEqual(read[1].cellPadding, try points(4))
        XCTAssertTrue(read[1].rows[0].cells.allSatisfy { $0.padding == nil && $0.paddingHorizontal == nil },
                      "the table's padding, repeated on each cell by the writer, stays on the table")
    }

    func testAlignedPictureStaysInItsParagraph() throws {
        let logo = Paragraph(inlines: [try InlineImage(png, mediaType: .png, width: points(40), height: points(20))],
                             style: try ParagraphStyle(alignment: .right))
        let section = try Section(blocks: [Paragraph(TextRun(text: "Body"))], header: HeaderFooter(logo))
        let header = try XCTUnwrap(try roundTrip([section]).sections[0].header?.blocks.first)
        let paragraph = try XCTUnwrap(header as? Paragraph, "a right-aligned picture stays in its paragraph")
        XCTAssertEqual(paragraph.style.alignment, .right)
        XCTAssertTrue(paragraph.inlines.count == 1 && paragraph.inlines[0] is InlineImage)
        let block = try roundTrip([try Section(blocks: [try ImageBlock(png, mediaType: .png)])]).sections[0].blocks
        XCTAssertTrue(block.count == 1 && block[0] is ImageBlock, "a picture without alignment is still an image block")
    }

    func testEmptyParagraphsSurvive() throws {
        let small = try ParagraphStyle(fontSize: points(8))
        let nested = try TableBlock(rows: [try TableRow(cells: [TableCell("inner")])])
        let table = try TableBlock(rows: [try TableRow(cells: [
            try TableCell(blocks: [Paragraph(inlines: [], style: small)]), try TableCell(blocks: []), try TableCell(blocks: [nested]),
        ])])
        let first = try Section(
            blocks: [Paragraph(TextRun(text: "Before")), Paragraph(inlines: [], style: small), Paragraph(TextRun(text: "After")), table],
            footer: HeaderFooter(try TableBlock(rows: [try TableRow(cells: [TableCell("F")])])))
        let read = try roundTrip([first, try Section(blocks: [Paragraph(TextRun(text: "Next section"))])])
        let blocks = read.sections[0].blocks
        guard blocks.count == 4 else { return XCTFail("an empty paragraph in the text keeps its place: \(blocks.map { type(of: $0) })") }
        let empty = try XCTUnwrap(blocks[1] as? Paragraph, "an empty paragraph in the text keeps its place")
        XCTAssertTrue(empty.inlines.isEmpty)
        XCTAssertEqual(empty.style.fontSize, try points(8), "and its size")
        let cells = try XCTUnwrap(blocks[3] as? TableBlock).rows[0].cells
        guard cells.count == 3 else { return XCTFail("three cells") }
        let inCell = try XCTUnwrap(cells[0].blocks.first as? Paragraph, "an empty paragraph in a cell is read back")
        XCTAssertEqual(inCell.style.fontSize, try points(8))
        XCTAssertTrue(cells[1].blocks.isEmpty, "a cell without blocks stays empty")
        XCTAssertTrue(cells[2].blocks.count == 1 && cells[2].blocks[0] is TableBlock, "the paragraph closing a cell after a table is no block")
        let footer = try XCTUnwrap(read.sections[0].footer).blocks
        XCTAssertTrue(footer.count == 1 && footer[0] is TableBlock, "the paragraph without height after a footer table is no block")
        XCTAssertTrue(read.sections.count == 2 && read.sections[1].blocks.count == 1, "a section boundary adds no paragraph")
    }

    func testEmptyFirstFooterSurvives() throws {
        let section = try Section(
            blocks: [Paragraph(TextRun(text: "Body"))], footer: HeaderFooter(Paragraph(TextRun(text: "Page footer"))),
            firstFooter: HeaderFooter(blocks: []))
        let read = try roundTrip([section]).sections[0]
        XCTAssertEqual(read.firstFooter?.blocks.count, 0, "an empty first-page footer stays (no footer on page 1)")
        XCTAssertEqual(read.footer?.blocks.count, 1)
        XCTAssertNil(try roundTrip([try Section(blocks: [Paragraph(TextRun(text: "Body"))])]).sections[0].firstFooter)
    }

    func testParagraphFontComesBack() throws {
        let style = try ParagraphStyle(alignment: .center, fontFamily: "Arial", fontSize: points(8))
        let footer = Paragraph(inlines: [TextRun(text: "Page "), PageNumberField(), TextRun(text: " of "), PageCountField()], style: style)
        let read = try XCTUnwrap(try roundTrip([try Section(blocks: [Paragraph(TextRun(text: "Body"))], footer: HeaderFooter(footer))])
            .sections[0].footer?.blocks.first as? Paragraph)
        XCTAssertEqual(read.style.fontFamily, "Arial", "the paragraph font comes back as the paragraph's")
        XCTAssertEqual(read.style.fontSize, try points(8))
        XCTAssertNil(read.style.markFontFamily)
        XCTAssertNil(read.style.markFontSize)
        XCTAssertTrue(read.inlines.compactMap { $0 as? TextRun }.allSatisfy { $0.fontFamily == nil && $0.fontSize == nil },
                      "the runs no longer carry it one by one")

        // Runs with their own size beside a field: the field runs carry the paragraph's size, so the paragraph gets it back.
        let nine = try points(9)
        let calculation = Paragraph(
            inlines: [try TextRun(text: "Seite ", fontSize: nine), PageNumberField(), try TextRun(text: " / ", fontSize: nine),
                      PageCountField(), TextRun(text: " ")],
            style: try ParagraphStyle(fontFamily: "Arial", fontSize: points(8)))
        let readCalculation = try XCTUnwrap(try roundTrip([try Section(blocks: [Paragraph(TextRun(text: "Body"))], footer: HeaderFooter(calculation))])
            .sections[0].footer?.blocks.first as? Paragraph)
        XCTAssertEqual(readCalculation.style.fontSize, try points(8), "mixed run sizes beside fields: the paragraph keeps 8 pt")
        XCTAssertEqual(readCalculation.style.fontFamily, "Arial")
        XCTAssertNil(readCalculation.style.markFontSize)
        let calculationRuns = readCalculation.inlines.compactMap { $0 as? TextRun }
        XCTAssertEqual(calculationRuns.map(\.fontSize), [nine, nine, nil], "the 9 pt runs keep theirs, the plain run leaves 8 pt to the paragraph")

        let mixed = Paragraph(inlines: [try TextRun(text: "big", fontSize: points(20))], style: try ParagraphStyle(markFontSize: points(30)))
        let readMixed = try XCTUnwrap(try roundTrip([try Section(blocks: [mixed])]).sections[0].blocks.first as? Paragraph)
        XCTAssertEqual(readMixed.style.markFontSize, try points(30), "a mark that differs from the runs stays the mark")
        XCTAssertNil(readMixed.style.fontSize)
        XCTAssertEqual((readMixed.inlines.first as? TextRun)?.fontSize, try points(20))
    }

    func testTableWithoutBorderSurvives() throws {
        let plain = try TableBlock(rows: [try TableRow(cells: [TableCell("none")])], border: ParagraphBorder.none)
        let thick = try TableBlock(rows: [try TableRow(cells: [TableCell("thick")])], border: try ParagraphBorder(style: .single, width: points(2)))
        let plainDefault = try TableBlock(rows: [try TableRow(cells: [TableCell("default")])])
        let read = try roundTrip([try Section(blocks: [plain, thick, plainDefault])]).sections[0].blocks.compactMap { $0 as? TableBlock }
        guard read.count == 3 else { return XCTFail("three tables") }
        XCTAssertEqual(read[0].border, ParagraphBorder.none, "a table without a border is read back without one")
        XCTAssertEqual(read[1].border?.style, .single)
        XCTAssertEqual(read[1].border?.width, try points(2), "a table's own border is read back")
        XCTAssertNotEqual(read[2].border, ParagraphBorder.none, "a table with the default grid keeps a visible border")
    }

    func testStrayAndUnclosedConditionMarkersLeaveNoParagraph() throws {
        let lines = ["{{If:yes}}", "A", "{{If:no}}", "B", "{{EndIf}}", "C", "{{EndIf}}", "{{EndIf}}", "{{If:open}}", "D"]
        var source: [UInt8] = []
        _ = try DocxDocumentWriter.write(
            try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: lines.map { Paragraph(TextRun(text: $0)) })]), to: &source)
        var options = DocxWriteOptions()
        options.template = try DocumentTemplate.fromBytes(source).condition("yes", true).condition("no", false)
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [])]), to: &output, options: options)
        let text = try DocxDocumentReader.read(output).document.sections[0].blocks.compactMap { $0 as? Paragraph }
            .map { $0.inlines.compactMap { ($0 as? TextRun)?.text }.joined() }.joined(separator: "|")
        XCTAssertEqual(text, "A|C|D", "nested, stray and unclosed conditions")
    }
}
