import XCTest
@testable import RegletCore
@testable import RegletDocx
import RegletOdt
@testable import RegletPdf
import RegletXml

/// Alignment tabs (`w:ptab`; port of the .NET `AlignmentTabChecks`): the model rules, DOCX read and
/// write, and the tab stops ODT and PDF get.
final class AlignmentTabChecks: XCTestCase {
    private func document() throws -> PortableDocument {
        let footer = Paragraph(inlines: [
            TextRun(text: "links"),
            try AlignmentTab(alignment: .center),
            TextRun(text: "Mitte"),
            try AlignmentTab(alignment: .right, leader: .dot, relativeTo: .margin),
            TextRun(text: "rechts"),
        ])
        let body = Paragraph(
            inlines: [TextRun(text: "Kapitel"), try AlignmentTab(alignment: .right, relativeTo: .indent),
                      TextRun(text: "7")],
            style: try ParagraphStyle().with(leftIndent: Length(points: 36)).with(rightIndent: Length(points: 18)))
        return try PortableDocument(DocumentMetadata(), Section(blocks: [body], footer: HeaderFooter(footer)))
    }

    private func part(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(package).read(name)), as: UTF8.self)
    }

    func testRejectsInvalidTabs() {
        XCTAssertThrowsError(try AlignmentTab(alignment: .decimal))
    }

    func testRoundTripsDocx() throws {
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(try document(), to: &output)
        let footerXml = try part(output, "word/footer1.xml")
        for expected in ["w:alignment=\"center\"", "w:alignment=\"right\"", "w:leader=\"dot\"", "w:relativeTo=\"margin\""] {
            XCTAssertTrue(footerXml.contains(expected), "\(expected) in \(footerXml)")
        }
        XCTAssertTrue(try part(output, "word/document.xml").contains("w:relativeTo=\"indent\""))

        let read = try DocxDocumentReader.read(output)
        XCTAssertFalse(read.warnings.contains { $0.message.lowercased().contains("alignment tab") })
        let footer = try XCTUnwrap(read.document.sections[0].footer?.blocks.first as? Paragraph)
        let tabs = footer.inlines.compactMap { $0 as? AlignmentTab }
        XCTAssertEqual(tabs.map(\.alignment), [.center, .right])
        XCTAssertEqual(tabs[1].leader, .dot)
        XCTAssertEqual(tabs[1].relativeTo, .margin)
        XCTAssertEqual(footer.inlines.map { ($0 as? TextRun)?.text ?? "|" }, ["links", "|", "Mitte", "|", "rechts"])
        let body = try XCTUnwrap(read.document.sections[0].blocks.first as? Paragraph)
        XCTAssertEqual(body.inlines.compactMap { $0 as? AlignmentTab }.first?.relativeTo, .indent)
    }

    func testWritesTabStopsInOdt() throws {
        var output: [UInt8] = []
        let result = try OdtDocumentWriter.write(try document(), to: &output)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        // A4 with 1 inch margins: 595.276 - 144 = 451.276 pt of text.
        let styles = try part(output, "styles.xml")
        XCTAssertTrue(styles.contains("style:position=\"225.64pt\"") && styles.contains("style:type=\"center\""), styles)
        XCTAssertTrue(styles.contains("style:position=\"451.28pt\"") && styles.contains("style:type=\"right\"")
                      && styles.contains("style:leader-text=\".\""))
        XCTAssertEqual(styles.components(separatedBy: "<text:tab").count, 3)
        XCTAssertTrue(try part(output, "content.xml").contains("style:position=\"397.28pt\""))
    }

    func testRendersPdf() throws {
        var output: [UInt8] = []
        let result = try PdfDocumentWriter.write(try document(), to: &output)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let text = try PdfDocumentReader.readPageTexts(output).joined(separator: "\n")
        XCTAssertTrue(text.contains("links") && text.contains("rechts") && text.contains("Kapitel"), text)
    }
}
