import XCTest
@testable import RegletCore
@testable import RegletDocx
import RegletOdt
@testable import RegletPdf
import RegletXml

/// The table of figures and the alphabetical index (port of the .NET `FigureIndexChecks`).
final class FigureIndexChecks: XCTestCase {
    private func caption(_ label: String, _ number: Int, _ text: String) throws -> Paragraph {
        Paragraph(inlines: [
            TextRun(text: label + " "), try Field(instruction: "SEQ \(label) \\* ARABIC", result: String(number)),
            TextRun(text: ": " + text),
        ])
    }

    private func mark(_ text: String, _ entry: IndexEntry) throws -> Paragraph {
        Paragraph(inlines: [TextRun(text: text), entry])
    }

    private func document() throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), Section(blocks: [
            try TableOfFigures(title: "Figures"),
            AlphabeticalIndex(title: "Index"),
            PageBreak(),
            try caption("Figure", 1, "First picture"),
            try mark("Apples grow.", try IndexEntry(text: "Apple")),
            try mark("Pears too.", try IndexEntry(text: "Fruit", subText: "Pear")),
            PageBreak(),
            try caption("Figure", 2, "Second picture"),
            try caption("Table", 1, "A table"),
            try mark("Apples again.", try IndexEntry(text: "Apple")),
            try mark("Oranges.", try IndexEntry(text: "Ärger \"quoted\": text")),
        ]))
    }

    private func entry(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(package).read(name)), as: UTF8.self)
    }

    func testRejectsInvalidValues() {
        XCTAssertThrowsError(try TableOfFigures(label: ""))
        XCTAssertThrowsError(try TableOfFigures(label: "Fig\"ure"))
        XCTAssertThrowsError(try IndexEntry(text: " "))
        XCTAssertThrowsError(try IndexEntry(text: "a", subText: "b\nc"))
    }

    func testWritesDocx() throws {
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(try document(), to: &output)
        let body = try entry(output, "word/document.xml")
        XCTAssertTrue(body.contains("TOC \\h \\z \\c \"Figure\""))
        XCTAssertTrue(body.contains("First picture"))
        XCTAssertEqual(body.components(separatedBy: "A table").count - 1, 1, "a caption of another label is not listed")
        XCTAssertTrue(body.contains("INDEX \\h"))
        XCTAssertTrue(body.contains(" XE \"Apple\" "))
        XCTAssertTrue(body.contains(" XE \"Fruit:Pear\" "))
        XCTAssertTrue(body.contains("XE \"Ärger \\\"quoted\\\"\\: text\""))
        XCTAssertTrue(body.contains("<w:vanish"))
        XCTAssertLessThanOrEqual(body.components(separatedBy: ">Apple<").count - 1, 1)
    }

    func testWritesOdt() throws {
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(try document(), to: &output)
        let content = try entry(output, "content.xml")
        XCTAssertTrue(content.contains("<text:illustration-index "))
        XCTAssertTrue(content.contains("text:caption-sequence-name=\"Figure\""))
        XCTAssertTrue(content.contains("<text:alphabetical-index "))
        XCTAssertTrue(content.contains("<text:alphabetical-index-mark text:string-value=\"Apple\""))
        XCTAssertTrue(content.contains("text:string-value=\"Pear\" text:key1=\"Fruit\""))
        XCTAssertTrue(content.contains("First picture"))

        let tables = try PortableDocument(DocumentMetadata(), Section(blocks: [
            try TableOfFigures(label: "Table"), try caption("Table", 1, "A table"),
        ]))
        var tableOutput: [UInt8] = []
        _ = try OdtDocumentWriter.write(tables, to: &tableOutput)
        let tableContent = try entry(tableOutput, "content.xml")
        XCTAssertTrue(tableContent.contains("<text:table-index ") && tableContent.contains("<text:table-index-source "))
    }

    func testRendersPdfFigureListAndIndex() throws {
        var output: [UInt8] = []
        let result = try PdfDocumentWriter.write(try document(), to: &output)
        let pages = try PdfDocumentReader.readPageTexts(output)
        XCTAssertEqual(pages.count, 3)
        let first = pages[0]
        XCTAssertTrue(first.contains("Figure 1: First picture") && first.contains("Figure 2: Second picture"))
        XCTAssertFalse(first.contains("A table"))
        let lines = first.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertTrue(lines.contains { $0.contains("First picture") && $0.hasSuffix("2") })
        XCTAssertTrue(lines.contains { $0.contains("Second picture") && $0.hasSuffix("3") })
        XCTAssertTrue(result.warnings.isEmpty)

        XCTAssertTrue(lines.contains("Apple, 2, 3"), lines.joined(separator: "|"))
        XCTAssertTrue(lines.contains("Fruit") && lines.contains("Pear, 2"))
        let a = try XCTUnwrap(lines.firstIndex(of: "A")), apple = try XCTUnwrap(lines.firstIndex(of: "Apple, 2, 3"))
        let f = try XCTUnwrap(lines.firstIndex(of: "F")), anger = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("Ärger") })
        XCTAssertTrue(a < apple && apple < f)
        XCTAssertTrue(a < anger)
    }

    func testReadingWithoutError() throws {
        var docx: [UInt8] = []
        _ = try DocxDocumentWriter.write(try document(), to: &docx)
        XCTAssertFalse(try DocxDocumentReader.read(docx).document.sections.isEmpty)
        var odt: [UInt8] = []
        _ = try OdtDocumentWriter.write(try document(), to: &odt)
        XCTAssertFalse(try OdtDocumentReader.read(odt).document.sections.isEmpty)
    }
}
