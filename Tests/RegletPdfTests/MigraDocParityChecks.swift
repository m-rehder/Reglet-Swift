import Foundation
import XCTest
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf

/// M1–M5 (ADR-0040; port of the .NET `MigraDocParityChecks`): page fields take the paragraph's font,
/// a line's least height comes from its paragraph, a floating image can do without its anchor line,
/// and cells take horizontal and vertical padding apart, beside a table indent.
final class MigraDocParityChecks: XCTestCase {
    private struct Piece {
        let size, x, y: Double
        let text: String
    }

    /// The text pieces of the first page: font size, x, baseline and text.
    private func pieces(_ document: PortableDocument) throws -> [Piece] {
        var pdf: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &pdf)
        let content = PdfStreams.decompressEach(pdf).first { $0.contains(" Tj") } ?? ""
        let regex = try NSRegularExpression(pattern: #"/F\d+ ([\d.]+) Tf\s*(-?[\d.]+) (-?[\d.]+) Td\s*\(([^)]*)\) Tj"#)
        return regex.matches(in: content, range: NSRange(content.startIndex..., in: content)).map { match in
            func group(_ index: Int) -> String { String(content[Range(match.range(at: index), in: content)!]) }
            return Piece(size: Double(group(1))!, x: Double(group(2))!, y: Double(group(3))!, text: group(4))
        }
    }

    private func defaults(_ size: Double) throws -> DocumentDefaults {
        try DocumentDefaults(fontFamily: DocumentDefaults.default.fontFamily, fontSize: Length(points: size))
    }

    private func document(_ defaults: DocumentDefaults, _ section: Section) throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), sections: [section], defaults: defaults)
    }

    private func y(_ pieces: [Piece], _ text: String) throws -> Double {
        try XCTUnwrap(pieces.first { $0.text == text }, text).y
    }

    func testPageFieldsTakeTheParagraphFont() throws {
        let style = try ParagraphStyle(alignment: .right, fontSize: Length(points: 10))
        let table = try TableBlock(rows: [try TableRow(cells: [
            try TableCell(blocks: [Paragraph(TextRun(text: "Left"))]),
            try TableCell(blocks: [Paragraph(inlines: [PageNumberField(), TextRun(text: " von "), PageCountField()], style: style)]),
        ])])
        let drawn = try pieces(try document(try defaults(1), try Section(
            blocks: [Paragraph(TextRun(text: "Body"))], header: HeaderFooter(blocks: [table]))))
        let von = try XCTUnwrap(drawn.firstIndex { $0.text == "von" })
        XCTAssertGreaterThan(von, 1)
        let number = drawn[von - 2], count = drawn[von + 2]
        XCTAssertEqual([number.text, count.text], ["1", "1"])
        XCTAssertEqual([number.size, count.size], [10, 10], "both fields are 10 pt")
        // Helvetica: "1" is 5.56 pt wide at 10 pt, the space 2.78 pt.
        XCTAssertEqual(drawn[von].x - number.x, 5.56 + 2.78, accuracy: 0.05, "' von ' follows the page number")
        // A4 451.28 pt of content, the right cell padding 5.4 pt.
        XCTAssertEqual(count.x + 5.56, 72 + 451.28 - 5.4, accuracy: 0.05, "the count ends at the right edge of the cell")
    }

    func testCellLineHeightComesFromTheParagraph() throws {
        func pitch(_ documentSize: Double) throws -> Double {
            let nine = try ParagraphStyle(fontSize: Length(points: 9))
            let rows = try ["A", "B"].map { try TableRow(cells: [try TableCell(blocks: [Paragraph(inlines: [TextRun(text: $0)], style: nine)])]) }
            let drawn = try self.pieces(try document(try defaults(documentSize), try Section(blocks: [try TableBlock(rows: rows)])))
            return try y(drawn, "A") - y(drawn, "B")
        }
        let nine = try pitch(9)
        XCTAssertEqual(try pitch(10), nine, accuracy: 0.01, "a 9 pt row is as high under a 10 pt document")
        XCTAssertEqual(try pitch(1), nine, accuracy: 0.01, "and under a 1 pt document")
    }

    func testEmptyParagraphTakesItsRunsSize() throws {
        func gap(_ spacer: [Inline], styleSize: Double? = nil, documentSize: Double = 11) throws -> Double {
            let tight = try ParagraphStyle(spaceAfter: .zero)
            let spacerStyle = try ParagraphStyle(spaceAfter: .zero, fontSize: styleSize.map { try Length(points: $0) })
            let drawn = try self.pieces(try document(try defaults(documentSize), try Section(blocks: [
                Paragraph(inlines: [TextRun(text: "x")], style: tight),
                Paragraph(inlines: spacer, style: spacerStyle),
                Paragraph(TextRun(text: "y")),
            ])))
            return try y(drawn, "x") - y(drawn, "y")
        }
        let twenty = try Length(points: 20)
        let reference = try gap([try TextRun(text: "\u{00A0}", fontSize: twenty)])
        // As in Word, an empty run has no height: the paragraph mark sizes the line (1.7.3).
        XCTAssertEqual(try gap([try TextRun(text: "", fontSize: twenty)]), try gap([]), accuracy: 0.01,
                       "an empty 20 pt run leaves the paragraph at its mark's size")
        XCTAssertEqual(try gap([], styleSize: 20), reference, accuracy: 0.01,
                       "a 20 pt paragraph mark gives a 20 pt line, as a no-break space does")
        XCTAssertEqual(try gap([], styleSize: 20, documentSize: 1),
                       try gap([try TextRun(text: "\u{00A0}", fontSize: twenty)], documentSize: 1), accuracy: 0.01,
                       "an empty paragraph takes its style's size, not the document's")
    }

    func testFloatingImageWithoutAnchorLine() throws {
        func logo(_ takesLine: Bool) throws -> ImageBlock {
            try ImageBlock(
                TestPng.rgb(4, 4), mediaType: .png, width: Length(points: 60), height: Length(points: 30), wrap: .inFront,
                horizontalRelativeTo: .margin, horizontalAlignment: .right, takesAnchorLine: takesLine)
        }
        func headerBaseline(_ header: [Block]) throws -> Double {
            let section = try Section(
                blocks: [Paragraph(TextRun(text: "Body"))],
                header: HeaderFooter(blocks: header + [Paragraph(TextRun(text: "HEADERTEXT"))]))
            return try y(try pieces(try document(.default, section)), "HEADERTEXT")
        }
        let plain = try headerBaseline([])
        XCTAssertEqual(try headerBaseline([try logo(false)]), plain, accuracy: 0.01, "without its anchor line the text stays")
        XCTAssertLessThan(try headerBaseline([try logo(true)]), plain - 5, "with its anchor line the text moves down a line")

        let floating = try document(.default, try Section(blocks: [try logo(false), Paragraph(TextRun(text: "Text"))]))
        var output: [UInt8] = []
        let docx = try DocxDocumentWriter.write(floating, to: &output)
        XCTAssertTrue(docx.warnings.contains { $0.message.contains("without an anchor line") }, "DOCX reports the paragraph it keeps")
        let odt = try OdtDocumentWriter.write(floating, to: &output)
        XCTAssertTrue(odt.warnings.contains { $0.message.contains("without an anchor line") }, "ODT reports the paragraph it keeps")
    }

    func testCellPaddingPerAxisAndTableIndent() throws {
        let padding = try Length(millimeters: 1.2)
        func table() throws -> TableBlock {
            try TableBlock(
                rows: [try TableRow(cells: [
                    try TableCell(blocks: [Paragraph(TextRun(text: "FIRST"))]),
                    try TableCell(blocks: [Paragraph(TextRun(text: "SECOND"))]),
                ])],
                cellPaddingHorizontal: padding, cellPaddingVertical: .zero, leftIndent: try Length(points: -padding.points))
        }
        let top = Paragraph(inlines: [TextRun(text: "TOP")], style: try ParagraphStyle(spaceAfter: .zero))
        let indented = try pieces(try document(.default, try Section(blocks: [top, try table()])))
        XCTAssertEqual(try XCTUnwrap(indented.first { $0.text == "FIRST" }).x, 72, accuracy: 0.01, "the first column's text stands at the margin")
        let padded = try TableBlock(rows: [try TableRow(cells: [try TableCell(blocks: [Paragraph(TextRun(text: "FIRST"))])])], cellPadding: padding)
        let plainPieces = try pieces(try document(.default, try Section(blocks: [top, padded])))
        let gap = try y(indented, "TOP") - y(indented, "FIRST")
        let paddedGap = try y(plainPieces, "TOP") - y(plainPieces, "FIRST")
        XCTAssertEqual(paddedGap - gap, padding.points, accuracy: 0.01, "no vertical padding above the text")

        let cell = try TableCell(blocks: [Paragraph(TextRun(text: "C"))], paddingHorizontal: Length(points: 2), paddingVertical: Length(points: 1))
        let axes = TableLayout.cellPadding(try table(), cell)
        XCTAssertEqual([axes.horizontal.points, axes.vertical.points], [2, 1], "a cell's axis padding wins over the table's")
        let uniform = TableLayout.cellPadding(try table(), try TableCell(blocks: [], padding: Length(points: 3)))
        XCTAssertEqual([uniform.horizontal.points, uniform.vertical.points], [3, 3], "a cell's uniform padding wins over the table's axes")

        let tableDocument = try document(.default, try Section(blocks: [try table()]))
        var docx: [UInt8] = []
        _ = try DocxDocumentWriter.write(tableDocument, to: &docx)
        try checkRead(try DocxDocumentReader.read(docx).document, "DOCX")
        var odt: [UInt8] = []
        _ = try OdtDocumentWriter.write(tableDocument, to: &odt)
        try checkRead(try OdtDocumentReader.read(odt).document, "ODT")

        func checkRead(_ read: PortableDocument, _ format: String) throws {
            let table = try XCTUnwrap(read.sections[0].blocks.compactMap { $0 as? TableBlock }.first, format)
            XCTAssertNil(table.cellPadding, format)
            XCTAssertEqual(try XCTUnwrap(table.cellPaddingHorizontal, format).points, padding.points, accuracy: 0.05, format)
            XCTAssertEqual(try XCTUnwrap(table.cellPaddingVertical, format).points, 0, accuracy: 0.05, format)
            XCTAssertEqual(try XCTUnwrap(table.leftIndent, format).points, -padding.points, accuracy: 0.05, format)
        }
    }
}
