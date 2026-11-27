import Foundation
import XCTest
import RegletCore
import Reglet
import RegletDocx

/// Port of the .NET `RoundTripChecks` (O05) and the conversion checks from
/// `ConversionChecks` (AC03/AC04/AC05). Write → read → write → read must yield a
/// semantically equal content model (stability); layout is not compared, only
/// content. Comparison uses `DocumentComparer` (AF01).
final class RoundTripChecks: XCTestCase {
    // MARK: - O05: stability

    func testRoundTripsStablyForEachFormat() throws {
        // As in .NET: PDF reading is heuristic (inserted spaces carry no formatting).
        for format in [DocumentFormat.docx, .odt] {
            let source = try buildDocument(includeParagraphStyles: true)
            let first = try writeRead(source, format)
            let second = try writeRead(first, format)
            requireEqual(first, second, "\(format): the second read deviates from the first.")
        }
    }

    /// DOCX maps the source losslessly for the covered subset.
    func testDocxMatchesSource() throws {
        let source = try buildDocument(includeParagraphStyles: true)
        let read = try writeRead(source, .docx)
        requireEqual(source, read, "DOCX: the read result deviates from the source.",
                     allowed: Self.tableLayoutPaths + Self.headingStylePaths)
    }

    /// ODT maps the source losslessly for the text-focused subset (without
    /// paragraph formatting the ODT reader does not read).
    func testOdtMatchesSource() throws {
        let source = try buildDocument(includeParagraphStyles: false)
        let read = try writeRead(source, .odt)
        requireEqual(source, read, "ODT: the read result deviates from the source.",
                     allowed: Self.tableLayoutPaths + Self.headingStylePaths)
    }

    // MARK: - AC03/AC04: conversion over the model

    func testConvertsDocxToOdt() throws {
        let read = try DocumentReader.read(try write(sourceDocument(), .docx), format: .docx)
        let content = try readPart(try write(read.document, .odt), "content.xml")
        XCTAssertTrue(content.contains("Title"), "AC03: DOCX→ODT heading.")
        XCTAssertTrue(content.contains("Bodytext"), "AC03: DOCX→ODT paragraph.")
    }

    func testConvertsOdtToDocx() throws {
        let read = try DocumentReader.read(try write(sourceDocument(), .odt), format: .odt)
        let body = try readPart(try write(read.document, .docx), "word/document.xml")
        XCTAssertTrue(body.contains("Title"), "AC03: ODT→DOCX heading.")
        XCTAssertTrue(body.contains("Bodytext"), "AC03: ODT→DOCX paragraph.")
    }

    func testConvertsPdfToDocx() throws {
        let read = try DocumentReader.read(try write(sourceDocument(), .pdf), format: .pdf)
        let body = try readPart(try write(read.document, .docx), "word/document.xml")
        XCTAssertTrue(body.contains("Bodytext"), "AC04: PDF→DOCX text.")
    }

    // MARK: - AC02: unknown parts survive a template-based conversion

    /// AC02: a template with an unknown package part survives the binding — the
    /// part is copied byte-identically and only `word/document.xml` changes.
    func testPreservesUnknownParts() throws {
        var bytes = try write(
            try PortableDocumentBuilder().paragraph("Hi {{Name}}").build(), .docx)
        XCTAssertFalse(CorpusPackages.containsEntry(bytes, "custom/extra.txt"))

        bytes = try CorpusPackages.addPart(bytes, "custom/extra.txt", Array("preserved".utf8))
        XCTAssertTrue(CorpusPackages.containsEntry(bytes, "custom/extra.txt"),
                      "AC02: template contains the extra part.")

        let template = try DocumentTemplate.fromBytes(bytes).bindText("Name", "Ada")
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [])])
        var options = DocxWriteOptions()
        options.template = template
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &output, options: options)

        let body = try readPart(output, "word/document.xml")
        XCTAssertTrue(body.contains("Ada"), "AC02: placeholder bound.")
        XCTAssertTrue(CorpusPackages.containsEntry(output, "custom/extra.txt"),
                      "AC02: unknown part preserved.")
    }

    // MARK: - AC05: PDF page texts

    func testExtractsPdfPages() throws {
        let document = try PortableDocument(
            DocumentMetadata(),
            Section(blocks: [
                Paragraph(TextRun(text: "Pageone")),
                PageBreak(),
                Paragraph(TextRun(text: "Pagetwo")),
            ]))
        let pages = try DocumentReader.readPdfPages(try write(document, .pdf))
        XCTAssertEqual(pages.count, 2, "AC05: two pages.")
        XCTAssertTrue(pages[0].contains("Pageone"), "AC05: first page text.")
        XCTAssertTrue(pages[1].contains("Pagetwo"), "AC05: second page text.")
    }

    func testSeparatesPdfPageLines() throws {
        let document = try PortableDocument(
            DocumentMetadata(),
            Section(blocks: [
                Paragraph(TextRun(text: "Lineone")),
                Paragraph(TextRun(text: "Linetwo")),
            ]))
        let pages = try DocumentReader.readPdfPages(try write(document, .pdf))
        XCTAssertEqual(pages.count, 1, "AC05: one page with two lines.")
        XCTAssertTrue(pages[0].contains("Lineone\nLinetwo"),
                      "AC05: lines separated by a newline, got: \(pages[0].replacingOccurrences(of: "\n", with: "\\n"))")
    }

    // MARK: - Helpers

    private func sourceDocument() throws -> PortableDocument {
        try PortableDocumentBuilder().heading("Title", level: 1).paragraph("Bodytext").build()
    }

    private func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocumentWriter.write(document, to: &output, format: format)
        return output
    }

    private func writeRead(_ document: PortableDocument, _ format: DocumentFormat) throws -> PortableDocument {
        try DocumentReader.read(try write(document, format), format: format).document
    }

    private func readPart(_ package: [UInt8], _ name: String) throws -> String {
        let reader = try ZipReader(package)
        guard let bytes = try reader.read(name) else {
            throw RegletError.validation("Part missing: \(name)")
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Uses only features that both readers cover: metadata, several sections,
    /// heading, formatted runs (including spaces in spans), lists, table, page
    /// break and page number field. Page dimensions are integral in points so
    /// that twips/pt rounding makes no difference.
    private func buildDocument(includeParagraphStyles: Bool) throws -> PortableDocument {
        let metadata = DocumentMetadata(
            title: "Title",
            author: "Autor",
            subject: "Betreff",
            keywords: ["one", "two"],
            language: "de-DE",
            created: Date(timeIntervalSince1970: 1_790_000_000))

        let styled = Paragraph(inlines: [
            TextRun(text: "Normal "),
            try TextRun(text: "fett", bold: true),
            try TextRun(
                text: " kursiv ", italic: true,
                fontFamily: "Arial", fontSize: Length(points: 14)),
            try TextRun(text: "u", underline: true),
        ], style: includeParagraphStyles ? try ParagraphStyle(
            alignment: .justify,
            spaceBefore: Length(points: 12),
            spaceAfter: Length(points: 8),
            leftIndent: Length(points: 24),
            rightIndent: Length(points: 6)) : .default)

        let table = try TableBlock(rows: [
            try TableRow(cells: [TableCell("A"), TableCell("B")], isHeader: true),
            try TableRow(cells: [TableCell("1"), TableCell("2")]),
        ])

        let section1 = try Section(
            blocks: [
                Heading(.level1, inlines: [TextRun(text: "Title")]),
                styled,
                TestLists.bullet([
                    ListItem(Paragraph(TextRun(text: "a"))),
                    ListItem(Paragraph(TextRun(text: "b"))),
                ]),
                TestLists.number([
                    ListItem(Paragraph(TextRun(text: "1"))),
                    ListItem(Paragraph(TextRun(text: "2"))),
                ]),
                table,
                PageBreak(),
            ],
            pageSize: .letter,
            orientation: .portrait,
            margins: .normal)

        let section2 = try Section(
            blocks: [
                Paragraph(inlines: [TextRun(text: "Page "), PageNumberField()]),
            ],
            pageSize: try PageSize(width: Length(points: 600), height: Length(points: 800)),
            orientation: .portrait,
            margins: .normal)

        return try PortableDocument(metadata, sections: [section1, section2], numbering: TestLists.all)
    }

    /// The table layout the formats materialize in every table (AJ01). As in .NET the paths are
    /// matched as substrings, so `.Style` also covers the heading style the file's built-in heading
    /// style provides.
    private static let tableLayoutPaths = [
        ".Border", ".CellPadding", ".ColumnWidths", ".WidthPercent", ".Style", ".Padding",
    ]

    /// The heading typography stands in the built-in heading style of the file.
    private static let headingStylePaths = [
        "(Heading).Inlines[0](TextRun).Bold",
        "(Heading).Inlines[0](TextRun).FontSize",
    ]

    private func requireEqual(
        _ expected: PortableDocument, _ actual: PortableDocument, _ context: String,
        allowed: [String] = []
    ) {
        let differences = DocumentComparer.compare(expected, actual).filter { difference in
            !allowed.contains { difference.path.contains($0) }
        }
        guard differences.isEmpty else {
            XCTFail(context + "\n--- differences ---\n"
                + differences.map { "\($0)" }.joined(separator: "\n"))
            return
        }
    }
}
