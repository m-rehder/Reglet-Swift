import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf

/// PDF ports of .NET NoteChecks: reference-page placement, table slices and continuations.
final class PdfFootnoteChecks: XCTestCase {
    private func section(_ blocks: [Block], startType: SectionStartType = .nextPage) throws -> Section {
        try Section(blocks: blocks,
                    pageSize: PageSize(width: Length(points: 220), height: Length(points: 120)),
                    margins: PageMargins(Length(points: 10)), startType: startType)
    }

    private func write(_ sections: [Section]) throws -> [UInt8] {
        var bytes: [UInt8] = []
        _ = try PdfDocumentWriter.write(PortableDocument(DocumentMetadata(), sections: sections), to: &bytes)
        return bytes
    }

    private func reference(_ text: String = "MARKERWORD", note: String = "NOTEWORD") -> Paragraph {
        Paragraph(inlines: [TextRun(text: text), Footnote(Paragraph(TextRun(text: note)))])
    }

    private func table(_ blocks: [Block]) throws -> TableBlock {
        try TableBlock(rows: [TableRow(cells: [TableCell(blocks: blocks)])])
    }

    func testFootnoteFollowsReferenceLine() throws {
        for count in 2...8 {
            let filler: [Block] = (0..<count).map { _ in Paragraph(TextRun(text: "Filler")) }
            let pages = try PdfDocumentReader.readPageTexts(write([section(filler + [reference()])]))
            XCTAssertTrue(pages.contains { $0.contains("MARKERWORD") && $0.contains("NOTEWORD") })
        }
        let pages = try PdfDocumentReader.readPageTexts(write([section([
            reference(String(repeating: "filler ", count: 120) + "MARKERWORD"),
        ])]))
        XCTAssertGreaterThan(pages.count, 1)
        XCTAssertTrue(pages.contains { $0.contains("MARKERWORD") && $0.contains("NOTEWORD") })
    }

    func testTableAndNestedTableNotesFollowPlacedSlice() throws {
        for nested in [false, true] {
            var rows = try (0..<20).map { _ in try TableRow(cells: [TableCell("Filler")]) }
            let block: Block = try nested ? table([reference()]) : reference()
            rows.append(try TableRow(cells: [TableCell(blocks: [block])]))
            let pages = try PdfDocumentReader.readPageTexts(write([section([TableBlock(rows: rows)])]))
            XCTAssertGreaterThan(pages.count, 1)
            XCTAssertTrue(pages.contains { $0.contains("MARKERWORD") && $0.contains("NOTEWORD") })
        }
        let split = try table([reference(String(repeating: "filler ", count: 100) + "MARKERWORD")])
        let pages = try PdfDocumentReader.readPageTexts(write([section([split])]))
        XCTAssertGreaterThan(pages.count, 1)
        XCTAssertTrue(pages.contains { $0.contains("MARKERWORD") && $0.contains("NOTEWORD") })
    }

    func testRepeatedHeadersDoNotRepeatNotes() throws {
        for nested in [false, true] {
            let block: Block = try nested ? table([reference()]) : reference()
            let header = try TableRow(cells: [TableCell(blocks: [block])], isHeader: true)
            let rows = [header] + (try (0..<20).map { _ in try TableRow(cells: [TableCell("Filler")]) })
            let pages = try PdfDocumentReader.readPageTexts(write([section([TableBlock(rows: rows)])]))
            XCTAssertGreaterThan(pages.count, 1)
            XCTAssertTrue(try XCTUnwrap(pages.last).contains("MARKERWORD"))
            XCTAssertEqual(pages.filter { $0.contains("NOTEWORD") }.count, 1)
            XCTAssertTrue(pages[0].contains("NOTEWORD"))
        }
    }

    func testLongNotesContinueWithoutLossBeforeLaterNotesAndSections() throws {
        let words = (0..<180).map { "word\($0)" }
        let text = "STARTNOTE " + words.joined(separator: " ") + " ENDNOTE"
        for inTable in [false, true] {
            let block: Block = try inTable ? table([reference(note: text)]) : reference(note: text)
            let first = try section([block])
            let pages = try PdfDocumentReader.readPageTexts(write([first]))
            XCTAssertGreaterThan(pages.count, 2)
            XCTAssertTrue(pages[0].contains("MARKERWORD") && pages[0].contains("STARTNOTE"))
            XCTAssertTrue(try XCTUnwrap(pages.last).contains("ENDNOTE"))
            let all = pages.joined(separator: " ")
            for word in words {
                let regex = try NSRegularExpression(pattern: "\\b" + word + "\\b")
                XCTAssertEqual(regex.numberOfMatches(in: all, range: NSRange(all.startIndex..., in: all)), 1)
            }
            let nextNote = try PdfDocumentReader.readPageTexts(write([section([block, reference("NEXTREFERENCE", note: "NEXTNOTE")])]))
            XCTAssertTrue(nextNote.contains { $0.contains("NEXTREFERENCE") && $0.contains("NEXTNOTE") })
            XCTAssertLessThanOrEqual(try XCTUnwrap(nextNote.firstIndex { $0.contains("ENDNOTE") }),
                                     try XCTUnwrap(nextNote.firstIndex { $0.contains("NEXTNOTE") }))
            let nextSection = try PdfDocumentReader.readPageTexts(write([first, section([Paragraph(TextRun(text: "NEXTSECTION"))])]))
            XCTAssertLessThan(try XCTUnwrap(nextSection.firstIndex { $0.contains("ENDNOTE") }),
                              try XCTUnwrap(nextSection.firstIndex { $0.contains("NEXTSECTION") }))
        }
    }

    func testTwoLongNotesStartOnReferencePage() throws {
        let text = String(repeating: "word ", count: 250)
        let paragraph = Paragraph(inlines: [TextRun(text: "BOTHREFERENCES"),
            Footnote(Paragraph(TextRun(text: "FIRSTSTART " + text + " FIRSTEND"))),
            Footnote(Paragraph(TextRun(text: "SECONDSTART " + text + " SECONDEND")))])
        let pages = try PdfDocumentReader.readPageTexts(write([section([paragraph])]))
        XCTAssertTrue(pages[0].contains("BOTHREFERENCES"))
        XCTAssertTrue(pages[0].contains("FIRSTSTART") && pages[0].contains("SECONDSTART"))
        XCTAssertTrue(try XCTUnwrap(pages.last).contains("SECONDEND"))
    }

    func testContinuousSectionKeepsReservedFootnoteArea() throws {
        let bytes = try write([section([reference()]), section([Paragraph(TextRun(text: "BODYAFTER"))], startType: .continuous)])
        let content = PdfStreams.decompress(bytes)
        let regex = try NSRegularExpression(pattern: #"[0-9.]+ ([0-9.]+) Td\n\(1\. NOTEWORD\) Tj"#)
        let match = try XCTUnwrap(regex.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(Double(content[Range(match.range(at: 1), in: content)!])), 10)
    }

    func testDiscardedNestedLayoutDoesNotConsumeNoteNumbers() throws {
        var rows = try (0..<20).map { _ in try TableRow(cells: [TableCell("Filler")]) }
        rows.append(try TableRow(cells: [TableCell(blocks: [Paragraph(inlines: [
            TextRun(text: "MARKERWORD"), Footnote(Paragraph(TextRun(text: "NOTEWORD"))),
            Footnote(blocks: [Paragraph(TextRun(text: "ENDNOTEWORD"))], kind: .endnote),
        ])])]))
        let nested = try TableBlock(rows: rows)
        let bytes = try write([section([table([nested])])])
        let pages = try PdfDocumentReader.readPageTexts(bytes)
        XCTAssertTrue(pages.contains { $0.contains("MARKERWORD") && $0.contains("NOTEWORD") })
        let content = PdfStreams.decompress(bytes)
        XCTAssertTrue(content.contains("(1. NOTEWORD)"))
        XCTAssertEqual(content.components(separatedBy: "ENDNOTEWORD").count - 1, 1)
    }

    func testLongWordsHiddenTextAndBookmarkInFootnote() throws {
        let word = String(repeating: "W", count: 300)
        let note = Footnote(Paragraph(inlines: [try Bookmark(name: "NoteTarget"),
            TextRun(text: word), try TextRun(text: "SECRET", hidden: true)]))
        let bytes = try write([section([Paragraph(inlines: [TextRun(text: "Reference"), note])])])
        let content = PdfStreams.decompress(bytes)
        let regex = try NSRegularExpression(pattern: #"\((?:1\. )?(W+)\) Tj"#)
        let pieces = regex.matches(in: content, range: NSRange(content.startIndex..., in: content))
            .map { String(content[Range($0.range(at: 1), in: content)!]) }
        XCTAssertGreaterThan(pieces.count, 1)
        XCTAssertEqual(pieces.joined(), word)
        XCTAssertTrue(pieces.allSatisfy { $0.count < 80 })
        XCTAssertFalse(content.contains("SECRET"))
        XCTAssertTrue(latin1(bytes).contains("(NoteTarget)"))
    }
}
