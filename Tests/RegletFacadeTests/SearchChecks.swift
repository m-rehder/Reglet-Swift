import Foundation
import XCTest
@testable import RegletCore
import Reglet
@testable import RegletDocx

/// Port of the .NET `SearchChecks` (phase AH): `DocumentSearch` finds the occurrences and
/// returns a new document with the replacements.
final class SearchChecks: XCTestCase {
    private func document() throws -> PortableDocument {
        let list = TestLists.bullet([ListItem(Paragraph(TextRun(text: "Preisliste ohne MwSt")))])
        let table = try TableBlock(rows: [TableRow(cells: [TableCell("Rechnung")])])
        return try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [
            Heading(.level1, inlines: [TextRun(text: "Rechnung 2026")]),
            Paragraph(TextRun(text: "Die Rechnung enthält MwSt.")),
            list, table,
        ])], numbering: TestLists.all)
    }

    /// Each tree rebuild in .NET copied the table by hand and dropped the corner radius (66bbd6e).
    func testKeepsTableProperties() throws {
        let cell = try TableCell(blocks: [Paragraph(TextRun(text: "Invoice"))])
        let table = try TableBlock(rows: [try TableRow(cells: [cell])], cornerRadius: try Length(points: 6))
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [table])])
        let replaced = try DocumentSearch.replace(document, TextQuery("Invoice"), with: "Receipt")
        let copy = try XCTUnwrap(replaced.sections[0].blocks[0] as? TableBlock)
        XCTAssertFalse(copy === table, "the table is rebuilt")
        XCTAssertEqual(copy.cornerRadius, try Length(points: 6))
    }

    func testFindsOccurrences() throws {
        let matches = try DocumentSearch.find(document(), TextQuery("Rechnung"))
        XCTAssertEqual(matches.count, 3)
        XCTAssertEqual(matches[0].sectionIndex, 0)
        XCTAssertEqual(matches[0].index, 0)
        XCTAssertEqual(matches[0].text, "Rechnung")
        XCTAssertTrue(matches[1].block is Paragraph)
        XCTAssertTrue(matches[2].block is Paragraph, "the paragraph in the table cell")
        XCTAssertEqual(matches[1].index, 4)
    }

    func testReplacesTextAndKeepsTheOriginal() throws {
        let original = try document()
        let replaced = try DocumentSearch.replace(original, TextQuery("Rechnung"), with: "Beleg")
        XCTAssertEqual(try DocumentSearch.find(replaced, TextQuery("Rechnung")).count, 0)
        XCTAssertEqual(try DocumentSearch.find(replaced, TextQuery("Beleg")).count, 3)
        XCTAssertEqual(try DocumentSearch.find(original, TextQuery("Rechnung")).count, 3)
        XCTAssertTrue(try DocumentSearch.replace(original, TextQuery("fehlt"), with: "x") === original,
                      "Nothing found: the same document comes back.")
    }

    func testKeepsFormatting() throws {
        let source = try PortableDocument(DocumentMetadata(), Section(Paragraph(inlines: [
            try TextRun(text: "vor ", bold: true), TextRun(text: "nach"),
        ])))
        let replaced = try DocumentSearch.replace(source, TextQuery("nach"), with: "neu")
        let runs = (replaced.sections[0].blocks[0] as! Paragraph).inlines.compactMap { $0 as? TextRun }
        XCTAssertEqual(runs.map(\.text), ["vor ", "neu"])
        XCTAssertEqual(runs[0].bold, true)
        XCTAssertNotEqual(runs[1].bold, true)
    }

    func testKeepsCharacterStyleWhenSplittingRuns() throws {
        let source = try PortableDocument(
            DocumentMetadata(),
            sections: [Section(Paragraph(try TextRun(text: "before old after", characterStyleName: "Emphasis")))],
            characterStyles: [try CharacterStyle(name: "Emphasis", italic: true)])
        let replaced = try DocumentSearch.replace(source, TextQuery("old"), with: "new")
        let runs = (replaced.sections[0].blocks[0] as! Paragraph).inlines.compactMap { $0 as? TextRun }
        XCTAssertEqual(runs.count, 3)
        XCTAssertTrue(runs.allSatisfy { $0.characterStyleName == "Emphasis" })
        for format in [DocumentFormat.docx, .odt] {
            var output: [UInt8] = []
            _ = try DocumentWriter.write(replaced, to: &output, format: format)
            let read = try DocumentReader.read(output, format: format).document
            let readRuns = (read.sections[0].blocks[0] as! Paragraph).inlines.compactMap { $0 as? TextRun }
            XCTAssertFalse(readRuns.isEmpty)
            XCTAssertTrue(readRuns.allSatisfy { $0.characterStyleName == "Emphasis" }, "\(format)")
        }
    }

    func testSearchesNestedBlocksAndHeaders() throws {
        let nested = try TableBlock(rows: [TableRow(cells: [TableCell("old nested")])])
        let source = try PortableDocument(DocumentMetadata(), sections: [Section(
            blocks: [TestLists.number([ListItem(blocks: [Paragraph(inlines: [TextRun(text: "a "), TextRun(text: "b")]), nested])])],
            header: HeaderFooter(blocks: [Paragraph(TextRun(text: "old header"))]))], numbering: TestLists.all)
        XCTAssertEqual(try DocumentSearch.find(source, TextQuery("b")).count, 1)
        XCTAssertEqual(try DocumentSearch.find(source, TextQuery("old")).count, 2)
        let replaced = try DocumentSearch.replace(source, TextQuery("old"), with: "new")
        XCTAssertEqual(try DocumentSearch.find(replaced, TextQuery("old")).count, 0)
        XCTAssertEqual(try DocumentSearch.find(replaced, TextQuery("new")).count, 2)
    }

    func testHonoursQueryOptions() throws {
        let source = try PortableDocument(DocumentMetadata(), Section(Paragraph(TextRun(text: "Rechnung rechnungen RECHNUNG"))))
        XCTAssertEqual(try DocumentSearch.find(source, TextQuery("rechnung")).count, 3)
        XCTAssertEqual(try DocumentSearch.find(source, TextQuery("rechnung", matchCase: true)).count, 1)
        XCTAssertEqual(try DocumentSearch.find(source, TextQuery("rechnung", wholeWord: true)).count, 2)
        XCTAssertEqual(try DocumentSearch.find(source, TextQuery("Rechn(u)?ng", isRegex: true)).count, 3)
        XCTAssertThrowsError(try TextQuery("  "))
        XCTAssertThrowsError(try DocumentSearch.find(source, TextQuery("(", isRegex: true)))
    }

    func testLimitsRegexTime() throws {
        let source = try PortableDocument(DocumentMetadata(), Section(Paragraph(TextRun(text: String(repeating: "a", count: 40) + "!"))))
        let query = try TextQuery("(a+)+$", isRegex: true)
        let start = Date()
        XCTAssertThrowsError(try DocumentSearch.find(source, query)) { error in
            guard case RegletError.validation = error else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try DocumentSearch.replace(source, query, with: "x"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
    }

    func testHonoursCancellation() throws {
        XCTAssertThrowsError(try DocumentSearch.find(document(), TextQuery("Rechnung"), isCancelled: { true }))
        XCTAssertThrowsError(try DocumentSearch.replace(document(), TextQuery("Rechnung", isRegex: true), with: "x", isCancelled: { true }))
    }

    func testWritesReplacedDocument() throws {
        let replaced = try DocumentSearch.replace(document(), TextQuery("Rechnung"), with: "Beleg")
        var output: [UInt8] = []
        _ = try DocumentWriter.write(replaced, to: &output, format: .docx)
        let body = String(decoding: try XCTUnwrap(try ZipReader(output).read("word/document.xml")), as: UTF8.self)
        XCTAssertTrue(body.contains("Beleg"))
        XCTAssertFalse(body.contains("Rechnung"))
    }
}
