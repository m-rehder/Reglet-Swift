import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf

/// Comments (ADR-0026), port of the .NET `CommentChecks`.
final class CommentChecks: XCTestCase {
    private let stamp = Date(timeIntervalSince1970: 1_794_994_200) // 2026-11-18T09:30:00Z

    func sample() throws -> PortableDocument {
        let thread = try Comment(
            id: 0, author: "Ann", paragraphs: ["First & <more>", "Second\tline"], initials: "A", date: stamp,
            resolved: true, replies: [try Comment(id: 1, author: "Bob", text: "Agreed", date: stamp.addingTimeInterval(3600))])
        return try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Paragraph(inlines: [TextRun(text: "a "), thread, TextRun(text: "marked"), try CommentEnd(id: 0), TextRun(text: " b")]),
            Paragraph(inlines: [try Comment(id: 2, author: "Cy", text: "Spans", date: stamp), TextRun(text: "one")]),
            Paragraph(inlines: [TextRun(text: "two"), try CommentEnd(id: 2)]),
            Paragraph(inlines: [TextRun(text: "c"), try Comment(id: 3, author: "Di", text: "Point"), TextRun(text: "d")]),
        ])])
    }

    private func inlines(_ document: PortableDocument) -> [Inline] {
        document.sections[0].blocks.compactMap { $0 as? Paragraph }.flatMap(\.inlines)
    }

    private func part(_ package: [UInt8], _ name: String) throws -> String {
        let bytes = try XCTUnwrap(try ZipReader(package).read(name), "Part missing: \(name)")
        return String(decoding: bytes, as: UTF8.self)
    }

    private func count(_ text: String, _ needle: String) -> Int { text.components(separatedBy: needle).count - 1 }

    private func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> (bytes: [UInt8], warnings: [String]) {
        var output: [UInt8] = []
        let result = try DocumentWriter.write(document, to: &output, format: format)
        return (output, result.warnings.map(\.message))
    }

    /// The comment scan did not look into hyperlinks, unlike the revision scan (.NET 8a180c2).
    func testWritesCommentInHyperlink() throws {
        let link = try Hyperlink(target: "https://example.com", inlines: [
            try Comment(id: 0, author: "Ann", paragraphs: ["x"]), TextRun(text: "link"), try CommentEnd(id: 0),
        ])
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [Paragraph(inlines: [link])])])
        let docx = try write(document, .docx)
        XCTAssertEqual(docx.warnings, [])
        XCTAssertEqual(count(try part(docx.bytes, "word/comments.xml"), "<w:comment "), 1)
        let read = inlines(try DocumentReader.read(docx.bytes, format: .docx).document)
        let all = read + read.compactMap { $0 as? Hyperlink }.flatMap(\.inlines)
        XCTAssertEqual(all.filter { $0 is Comment }.count, 1, "DOCX: the comment in a hyperlink is read back")
        let odt = try write(document, .odt)
        XCTAssertEqual(odt.warnings, [])
        XCTAssertEqual(count(try part(odt.bytes, "content.xml"), "<office:annotation "), 1)
    }

    func testRejectsInvalidComments() throws {
        XCTAssertThrowsError(try Comment(id: -1, author: "Ann", text: "t"))
        XCTAssertThrowsError(try Comment(id: 0, author: "", text: "t"))
        XCTAssertThrowsError(try Comment(id: 0, author: "Ann", paragraphs: []))
        XCTAssertThrowsError(try CommentEnd(id: -1))
        let nested = try Comment(id: 2, author: "Bob", text: "r", replies: [try Comment(id: 3, author: "Cy", text: "rr")])
        XCTAssertThrowsError(try Comment(id: 1, author: "Ann", text: "t", replies: [nested]))
        XCTAssertThrowsError(try Comment(id: 1, author: "Ann", text: "t", replies: [try Comment(id: 1, author: "Bob", text: "r")]))
    }

    func testDocxWritesAndReads() throws {
        let (bytes, warnings) = try write(sample(), .docx)
        XCTAssertEqual(warnings, [])
        let comments = try part(bytes, "word/comments.xml")
        XCTAssertEqual(count(comments, "<w:comment "), 4)
        XCTAssertTrue(comments.contains("w:date=\"2026-11-18T09:30:00Z\"") && comments.contains("First &amp; &lt;more&gt;"))
        let extended = try part(bytes, "word/commentsExtended.xml")
        XCTAssertTrue(extended.contains("paraIdParent") && extended.contains("w15:done=\"1\""))
        let body = try part(bytes, "word/document.xml")
        XCTAssertEqual(count(body, "<w:commentRangeStart"), 4)
        XCTAssertEqual(count(body, "<w:commentReference"), 4)

        let read = try DocumentReader.read(bytes, format: .docx)
        XCTAssertEqual(read.warnings.count, 0)
        let found = inlines(read.document)
        let starts = found.compactMap { $0 as? Comment }
        XCTAssertEqual(starts.count, 3)
        XCTAssertEqual(starts[0].author, "Ann")
        XCTAssertEqual(starts[0].date, stamp)
        XCTAssertTrue(starts[0].resolved)
        XCTAssertEqual(starts[0].replies.map(\.author), ["Bob"])
        XCTAssertEqual(starts[0].paragraphs, ["First & <more>", "Second\tline"])
        let kinds = found.compactMap { inline -> String? in
            if let c = inline as? Comment { return "S\(c.id)" }
            if let e = inline as? CommentEnd { return "E\(e.id)" }
            return nil
        }
        XCTAssertEqual(kinds, ["S0", "E0", "S2", "E2", "S3"])

        // A second round trip is clean and a removed comment leaves nothing behind.
        let again = try write(read.document, .docx)
        XCTAssertEqual(again.warnings, [])
        let plain = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [Paragraph(TextRun(text: "t"))])])
        let none = try ZipReader(try write(plain, .docx).bytes)
        XCTAssertNil(try none.read("word/comments.xml"))
    }

    func testOdtWritesAndReads() throws {
        let (bytes, warnings) = try write(sample(), .odt)
        XCTAssertEqual(warnings, [])
        let content = try part(bytes, "content.xml")
        XCTAssertEqual(count(content, "<office:annotation "), 4)
        XCTAssertEqual(count(content, "<office:annotation-end "), 3)
        XCTAssertTrue(content.contains(">2026-11-18T09:30:00</dc:date>") && content.contains("loext:resolved=\"true\""))
        XCTAssertLessThan(
            try XCTUnwrap(content.range(of: "Agreed")).lowerBound,
            try XCTUnwrap(content.range(of: ">Ann</dc:creator>")).lowerBound)

        let read = try DocumentReader.read(bytes, format: .odt)
        XCTAssertEqual(read.warnings.count, 0)
        let found = inlines(read.document)
        let starts = found.compactMap { $0 as? Comment }
        XCTAssertEqual(starts.map(\.author), ["Ann", "Cy", "Di"])
        XCTAssertEqual(starts[0].replies.first?.date, stamp.addingTimeInterval(3600))
        XCTAssertEqual(found.compactMap { $0 as? CommentEnd }.count, 2)
        XCTAssertEqual(try write(read.document, .odt).warnings, [])
    }

    func testReportsCommentsItCannotWrite() throws {
        let footer = HeaderFooter(Paragraph(inlines: [try Comment(id: 0, author: "Ann", text: "x"), TextRun(text: "f")]))
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(
            blocks: [Paragraph(inlines: [TextRun(text: "t"), try CommentEnd(id: 7)])], footer: footer)])
        let docx = try write(document, .docx).warnings.joined(separator: "|")
        XCTAssertTrue(docx.contains("comment in a header, footer or note") && docx.contains("end of the comment 7 has no start"), docx)
        let odt = try write(document, .odt).warnings.joined(separator: "|")
        XCTAssertTrue(odt.contains("comment in a header, footer or note"), odt)
    }

    func testPdfNotes() throws {
        func pdf(_ document: PortableDocument, _ mode: PdfCommentMode) throws -> (notes: [PdfAnnotation], warnings: [String]) {
            var output: [UInt8] = []
            let result = try PdfDocumentWriter.write(document, to: &output, options: PdfWriteOptions(comments: mode))
            return (try PdfDocumentReader.readAnnotations(output), result.warnings.map(\.message))
        }
        XCTAssertEqual(try pdf(sample(), .none).notes.count, 0)
        let (notes, warnings) = try pdf(sample(), .annotations)
        XCTAssertEqual(warnings, [])
        XCTAssertEqual(notes.map(\.author), ["Ann", "Cy", "Di"])
        XCTAssertEqual(notes[0].content, "First & <more>\nSecond\tline\nBob: Agreed")
        XCTAssertTrue(notes[1].y < notes[0].y && notes[2].y < notes[1].y)

        let footer = HeaderFooter(Paragraph(inlines: [try Comment(id: 0, author: "Ann", text: "x"), TextRun(text: "f")]))
        let banded = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [Paragraph(TextRun(text: "t"))], footer: footer)])
        let reported = try pdf(banded, .annotations)
        XCTAssertTrue(reported.warnings.contains { $0.contains("comment in a header, footer or note") })
        XCTAssertEqual(reported.notes.count, 0)
    }
}
