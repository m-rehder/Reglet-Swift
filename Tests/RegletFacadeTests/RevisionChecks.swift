import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf

/// Revisions (ADR-0027), port of the .NET `RevisionChecks`.
final class RevisionChecks: XCTestCase {
    private let stamp = Date(timeIntervalSince1970: 1_794_994_200) // 2026-11-18T09:30:00Z

    private func change(_ id: Int, _ kind: TrackedChangeKind, _ author: String, date: Date? = nil) throws -> TrackedChange {
        try TrackedChange(id: id, kind: kind, author: author, date: date)
    }

    func sample() throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Paragraph(inlines: [
                TextRun(text: "a "), try change(0, .insertion, "Ann", date: stamp), TextRun(text: "new"), try TrackedChangeEnd(id: 0),
                TextRun(text: " b "), try change(1, .deletion, "Bob", date: stamp), TextRun(text: "old"), try TrackedChangeEnd(id: 1),
                TextRun(text: " c"),
            ]),
            Paragraph(inlines: [TextRun(text: "x "), try change(2, .deletion, "Ann", date: stamp), TextRun(text: "gone")]),
            Paragraph(inlines: [TextRun(text: "too"), try TrackedChangeEnd(id: 2), TextRun(text: " y")]),
        ])])
    }

    private func text(_ document: PortableDocument) -> String {
        document.sections[0].blocks.compactMap { $0 as? Paragraph }
            .map { $0.inlines.compactMap { ($0 as? TextRun)?.text }.joined() }.joined(separator: "|")
    }

    private func shape(_ document: PortableDocument) -> String {
        func one(_ inline: Inline) -> String {
            switch inline {
            case let run as TextRun: return run.text
            case let c as TrackedChange: return "<\(c.kind == .insertion ? "ins" : "del"):\(c.author)>"
            case is TrackedChangeEnd: return "</>"
            case let link as Hyperlink: return "{" + link.inlines.map(one).joined() + "}"
            default: return "?"
            }
        }
        return document.sections[0].blocks.compactMap { $0 as? Paragraph }
            .map { $0.inlines.map(one).joined() }.joined(separator: "|")
    }

    private func markers(_ document: PortableDocument) -> [Inline] {
        document.sections[0].blocks.compactMap { $0 as? Paragraph }.flatMap(\.inlines)
            .filter { $0 is TrackedChange || $0 is TrackedChangeEnd }
    }

    private func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> (bytes: [UInt8], warnings: [String]) {
        var output: [UInt8] = []
        let result = try DocumentWriter.write(document, to: &output, format: format)
        return (output, result.warnings.map(\.message))
    }

    private func part(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(package).read(name), "Part missing: \(name)"), as: UTF8.self)
    }

    private func count(_ text: String, _ needle: String) -> Int { text.components(separatedBy: needle).count - 1 }

    func testRejectsInvalidChanges() throws {
        XCTAssertThrowsError(try change(-1, .insertion, "Ann"))
        XCTAssertThrowsError(try change(0, .insertion, ""))
        XCTAssertThrowsError(try TrackedChangeEnd(id: -1))
    }

    func testAcceptsAndRejects() throws {
        let accepted = try DocumentRevisions.acceptAll(sample())
        XCTAssertEqual(text(accepted), "a new b  c|x | y")
        XCTAssertTrue(markers(accepted).isEmpty)
        let rejected = try DocumentRevisions.rejectAll(sample())
        XCTAssertEqual(text(rejected), "a  b old c|x gone|too y")
        XCTAssertTrue(markers(rejected).isEmpty)
        let one = try DocumentRevisions.accept(sample(), id: 1)
        XCTAssertEqual(text(one), "a new b  c|x gone|too y")
        XCTAssertEqual(markers(one).compactMap { ($0 as? TrackedChange)?.id }, [0, 2])
        XCTAssertTrue(text(try DocumentRevisions.reject(sample(), id: 0)).hasPrefix("a  b old c"))

        // A comment and a nested change inside accepted-deleted text vanish with it, with their ends.
        let nested = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Paragraph(inlines: [
                try change(0, .deletion, "Ann"), TextRun(text: "a"), try Comment(id: 5, author: "Cy", text: "note"),
                TextRun(text: "b"), try change(1, .insertion, "Bob"), TextRun(text: "c"),
            ]),
            Paragraph(inlines: [
                TextRun(text: "d"), try CommentEnd(id: 5), try TrackedChangeEnd(id: 1), try TrackedChangeEnd(id: 0), TextRun(text: "e"),
            ]),
        ])])
        let inlines = try DocumentRevisions.acceptAll(nested).sections[0].blocks.compactMap { $0 as? Paragraph }.flatMap(\.inlines)
        XCTAssertEqual(inlines.count, 1)
        XCTAssertEqual((inlines.first as? TextRun)?.text, "e")
    }

    func testDocx() throws {
        let (bytes, warnings) = try write(sample(), .docx)
        XCTAssertEqual(warnings, [])
        let body = try part(bytes, "word/document.xml")
        XCTAssertEqual(count(body, "<w:ins "), 1)
        XCTAssertEqual(count(body, "<w:del "), 3)
        XCTAssertEqual(count(body, "<w:delText"), 3)
        XCTAssertTrue(body.contains("w:date=\"2026-11-18T09:30:00Z\""))

        let read = try DocumentReader.read(bytes, format: .docx)
        XCTAssertEqual(read.warnings.count, 0)
        XCTAssertEqual(shape(read.document), "a <ins:Ann>new</> b <del:Bob>old</> c|x <del:Ann>gone</>|<del:Ann>too</> y")
        XCTAssertEqual(try write(read.document, .docx).warnings, [])
        let again = try DocumentReader.read(try write(read.document, .docx).bytes, format: .docx)
        XCTAssertEqual(shape(again.document), shape(read.document))

        // A change across a hyperlink is cut at its border.
        let across = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [Paragraph(inlines: [
            try change(0, .insertion, "Ann"), TextRun(text: "a"),
            try Hyperlink(target: "https://example.com", inlines: [TextRun(text: "link"), try change(1, .deletion, "Bob"), TextRun(text: "gone")]),
            try TrackedChangeEnd(id: 0), TextRun(text: "b"), try TrackedChangeEnd(id: 1),
        ])])])
        let linked = try write(across, .docx)
        XCTAssertEqual(linked.warnings, [])
        let linkShape = shape(try DocumentReader.read(linked.bytes, format: .docx).document)
        XCTAssertEqual(
            linkShape.replacingOccurrences(of: "<ins:Ann>", with: "").replacingOccurrences(of: "<del:Bob>", with: "")
                .replacingOccurrences(of: "</>", with: ""),
            "a{linkgone}b")
    }

    func testOdt() throws {
        let (bytes, warnings) = try write(sample(), .odt)
        XCTAssertEqual(warnings, [])
        let content = try part(bytes, "content.xml")
        XCTAssertEqual(count(content, "<text:changed-region "), 4)
        XCTAssertEqual(count(content, "<text:insertion>"), 1)
        XCTAssertEqual(count(content, "<text:deletion>"), 3)
        XCTAssertTrue(content.contains(">2026-11-18T09:30:00</dc:date>"))
        let regionsEnd = try XCTUnwrap(content.range(of: "</text:tracked-changes>")).upperBound
        let body = String(content[regionsEnd...])
        XCTAssertFalse(body.contains("old") || body.contains("gone") || body.contains("too"))

        let read = try DocumentReader.read(bytes, format: .odt)
        XCTAssertEqual(read.warnings.count, 0)
        XCTAssertEqual(shape(read.document), "a <ins:Ann>new</> b <del:Bob>old</> c|x <del:Ann>gone</>|<del:Ann>too</> y")
        XCTAssertEqual(try write(read.document, .odt).warnings, [])

        // An insertion across two paragraphs keeps its range.
        let across = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Paragraph(inlines: [TextRun(text: "a"), try change(0, .insertion, "Ann"), TextRun(text: "b")]),
            Paragraph(inlines: [TextRun(text: "c"), try TrackedChangeEnd(id: 0), TextRun(text: "d")]),
        ])])
        let split = try write(across, .odt).bytes
        XCTAssertEqual(count(try part(split, "content.xml"), "<text:changed-region "), 1)
        XCTAssertEqual(shape(try DocumentReader.read(split, format: .odt).document), "a<ins:Ann>b|c</>d")
    }

    func testReportsWhatItCannotWrite() throws {
        let footer = HeaderFooter(Paragraph(inlines: [try change(0, .insertion, "Ann"), TextRun(text: "f"), try TrackedChangeEnd(id: 0)]))
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(
            blocks: [Paragraph(inlines: [TextRun(text: "t"), try TrackedChangeEnd(id: 7), try change(1, .deletion, "Bob"), TextRun(text: "x")])],
            footer: footer)])
        for format in [DocumentFormat.docx, .odt] {
            let messages = try write(document, format).warnings.joined(separator: "|")
            XCTAssertTrue(messages.contains("tracked change in a header, footer or note"), messages)
            XCTAssertTrue(messages.contains("end of the tracked change 7 has no start"), messages)
            XCTAssertTrue(messages.contains("tracked change 1 has no end"), messages)
        }
    }

    func testPdfModes() throws {
        func pdf(_ mode: PdfRevisionMode) throws -> (text: String, bytes: [UInt8]) {
            var output: [UInt8] = []
            let result = try PdfDocumentWriter.write(try sample(), to: &output, options: PdfWriteOptions(revisions: mode))
            XCTAssertEqual(result.warnings.count, 0)
            return (try PdfDocumentReader.readPageTexts(output).joined(separator: "\n"), output)
        }
        let final = try pdf(.final)
        XCTAssertTrue(final.text.contains("new") && !final.text.contains("old") && !final.text.contains("gone") && !final.text.contains("too"))
        let original = try pdf(.original)
        XCTAssertTrue(!original.text.contains("new") && original.text.contains("old") && original.text.contains("gone"))
        let markup = try pdf(.markup)
        XCTAssertTrue(markup.text.contains("new") && markup.text.contains("old") && markup.text.contains("gone") && markup.text.contains("too"))
        XCTAssertNotEqual(markup.bytes, final.bytes)
    }
}
