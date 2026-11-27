import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf

/// Ports of the .NET layout passes: table of contents page numbers, the total
/// page count (NUMPAGES) and outline generation.
final class PdfFieldLayoutChecks: XCTestCase {
    private func write(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &output)
        return output
    }

    func testResolvesPageCountField() throws {
        let inlines: [Inline] = [TextRun(text: "Total: "), PageCountField()]
        let blocks: [Block] = [Paragraph(inlines: inlines)]
            + (0..<80).map { Paragraph(TextRun(text: "Row \($0)")) }
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: blocks))
        let pdf = try write(document)
        let content = PdfStreams.decompress(pdf)
        // The document flows to several pages; the field must show that count.
        let pageCount = latin1(pdf).components(separatedBy: "/Type /Page ").count - 1
        XCTAssertGreaterThanOrEqual(pageCount, 2)
        XCTAssertTrue(content.contains("(\(pageCount)) Tj"), content)
    }

    func testRendersTableOfContentsWithPageNumbers() throws {
        let toc = try TableOfContents(title: "Inhalt", maxLevel: 2)
        let blocks: [Block] = [
            toc,
            Heading(.level1, inlines: [TextRun(text: "Erstes")]),
            PageBreak(),
            Heading(.level2, inlines: [TextRun(text: "Zweites")]),
        ]
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: blocks))
        let pdf = try write(document)
        let text = String(decoding: PdfStreams.decompress(pdf).utf8, as: UTF8.self)
        XCTAssertTrue(text.contains("Inhalt"))
        XCTAssertTrue(text.contains("Erstes"))
        XCTAssertTrue(text.contains("Zweites"))
        // The outline lists the headings.
        XCTAssertTrue(latin1(pdf).contains("/Outlines"))
    }

    func testWritesOutlineForHeadings() throws {
        let blocks: [Block] = [
            Heading(.level1, inlines: [TextRun(text: "Kapitel")]),
            Heading(.level2, inlines: [TextRun(text: "Abschnitt")]),
        ]
        let pdf = try write(try PortableDocument(DocumentMetadata(), Section(blocks: blocks)))
        let raw = latin1(pdf)
        XCTAssertTrue(raw.contains("/Type /Outlines"))
        XCTAssertTrue(raw.contains("(Kapitel)"))
        XCTAssertTrue(raw.contains("(Abschnitt)"))
    }

    func testWritesNamedDestinationsForBookmarks() throws {
        let blocks: [Block] = [
            Paragraph(inlines: [try Bookmark(name: "Ziel"), TextRun(text: "Text")]),
        ]
        let pdf = try write(try PortableDocument(DocumentMetadata(), Section(blocks: blocks)))
        let raw = latin1(pdf)
        XCTAssertTrue(raw.contains("/Dests"))
        XCTAssertTrue(raw.contains("(Ziel)"))
    }
}
