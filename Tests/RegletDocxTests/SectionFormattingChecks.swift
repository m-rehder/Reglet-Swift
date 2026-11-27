import XCTest
@testable import RegletCore
import RegletDocx

final class SectionFormattingChecks: XCTestCase {
    func testWritesAndReadsSectionProperties() throws {
        let border = try ParagraphBorder(width: Length(points: 2), color: Color(hex: "FF0000"))
        let section = try Section(blocks: [Paragraph(TextRun(text: "Text"))],
            textColumns: 2, lineNumbering: LineNumbering(countBy: 2), startType: .oddPage,
            pageBorders: PageBorders(top: border, offset: Length(points: 12)))
        let document = try PortableDocument(DocumentMetadata(), section)
        var bytes: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &bytes)
        let xml = String(decoding: try XCTUnwrap(ZipReader(bytes).read("word/document.xml")), as: UTF8.self)
        XCTAssertTrue(xml.contains("w:val=\"oddPage\""))
        XCTAssertTrue(xml.contains("w:countBy=\"2\""))
        XCTAssertTrue(xml.contains("w:color=\"FF0000\""))
        let read = try DocxDocumentReader.read(bytes).document.sections[0]
        XCTAssertEqual(read.startType, .oddPage)
        XCTAssertEqual(read.textColumns, 2)
        XCTAssertEqual(read.pageBorders?.top, border)
        XCTAssertEqual(read.pageBorders?.offset?.points, 12)
    }
}
