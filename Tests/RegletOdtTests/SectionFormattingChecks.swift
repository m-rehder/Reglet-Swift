import XCTest
@testable import RegletCore
import RegletOdt

final class SectionFormattingChecks: XCTestCase {
    func testWritesSectionFormattingAndReadsBorder() throws {
        let border = try ParagraphBorder(width: Length(points: 2), color: Color(hex: "FF0000"))
        let first = try Section(blocks: [Paragraph(TextRun(text: "Erster"))],
                                firstHeader: HeaderFooter(Paragraph(TextRun(text: "Erster Kopf"))),
                                evenFooter: HeaderFooter(Paragraph(TextRun(text: "Gerader Fuss"))),
                                lineNumbering: LineNumbering(countBy: 2), pageBorders: PageBorders(top: border))
        let second = try Section(blocks: [Paragraph(TextRun(text: "Zweiter"))], startType: .continuous)
        var bytes: [UInt8] = []
        _ = try OdtDocumentWriter.write(PortableDocument(DocumentMetadata(), sections: [first, second]), to: &bytes)
        let zip = try ZipReader(bytes)
        let styles = String(decoding: try XCTUnwrap(zip.read("styles.xml")), as: UTF8.self)
        let content = String(decoding: try XCTUnwrap(zip.read("content.xml")), as: UTF8.self)
        XCTAssertTrue(styles.contains("text:increment=\"2\""))
        XCTAssertTrue(styles.contains("fo:border-top=\"2pt solid #FF0000\""))
        XCTAssertTrue(styles.contains("style:header-first"))
        XCTAssertTrue(styles.contains("style:footer-left"))
        XCTAssertFalse(content.contains("text:style-name=\"SectBreak2\""))
        let read = try OdtDocumentReader.read(bytes).document
        XCTAssertEqual(read.sections[0].pageBorders?.top, border)
        XCTAssertNotNil(read.sections[0].firstHeader)
        XCTAssertNotNil(read.sections[0].evenFooter)
    }

    /// The starting page number of the first section stands on its first paragraph, without a page break; the one of a later
    /// section on its section break (as .NET).
    func testWritesPageNumberStarts() throws {
        let first = try Section(blocks: [Paragraph(TextRun(text: "Body"))], pageNumberStart: 5)
        let second = try Section(blocks: [Paragraph(TextRun(text: "Next"))], pageNumberStart: 9)
        var bytes: [UInt8] = []
        let result = try OdtDocumentWriter.write(PortableDocument(DocumentMetadata(), sections: [first, second]), to: &bytes)
        let content = String(decoding: try XCTUnwrap(try ZipReader(bytes).read("content.xml")), as: UTF8.self)
        XCTAssertTrue(content.contains("<style:paragraph-properties style:page-number=\"5\""), content)
        XCTAssertTrue(content.contains("fo:break-before=\"page\" style:page-number=\"9\""), content)
        XCTAssertFalse(result.warnings.contains { $0.message.contains("starting page number") })

        // Without a block that can carry it, it is reported.
        var empty: [UInt8] = []
        let lost = try OdtDocumentWriter.write(PortableDocument(DocumentMetadata(), sections: [Section(blocks: [PageBreak()], pageNumberStart: 5)]), to: &empty)
        XCTAssertTrue(lost.warnings.contains { $0.message.contains("starting page number of the first section") })
    }

    func testChangedBordersAreNotHiddenByPreservedStyles() throws {
        let original = try PortableDocumentBuilder().paragraph("Text").build()
        var bytes: [UInt8] = []
        _ = try OdtDocumentWriter.write(original, to: &bytes)
        let read = try OdtDocumentReader.read(bytes).document
        let border = try ParagraphBorder(width: Length(points: 2))
        let changed = try read.with(sections: [Section(blocks: read.sections[0].blocks,
                                                          pageBorders: PageBorders(top: border))])
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(changed, to: &output)
        let styles = String(decoding: try XCTUnwrap(ZipReader(output).read("styles.xml")), as: UTF8.self)
        XCTAssertTrue(styles.contains("fo:border-top=\"2pt solid #000000\""))
    }
}
