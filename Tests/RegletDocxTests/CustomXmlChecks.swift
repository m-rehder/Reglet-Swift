import XCTest
@testable import RegletCore
@testable import RegletDocx

/// Custom XML parts (port of the .NET `CustomXmlChecks`).
final class CustomXmlChecks: XCTestCase {
    func testRejectsInvalidParts() {
        XCTAssertThrowsError(try CustomXmlPart(xml: "<a>"))
        XCTAssertThrowsError(try CustomXmlPart(xml: " "))
        XCTAssertThrowsError(try CustomXmlPart(xml: "<a/>", itemId: "not a guid"))
    }

    func testRoundTripsDocx() throws {
        let parts = [
            try CustomXmlPart(xml: "<data xmlns=\"urn:t\"><name>Ä &amp; Ö</name></data>", itemId: "{11111111-2222-3333-4444-555555555555}"),
            try CustomXmlPart(xml: "<other/>"),
        ]
        let document = try PortableDocument(
            DocumentMetadata(title: "T", customXmlParts: parts), Section(blocks: [Paragraph(TextRun(text: "Body"))]))
        var first: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &first)
        var second: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &second)
        XCTAssertEqual(first, second)

        let read = try XCTUnwrap(DocxDocumentReader.read(first).document.metadata.customXmlParts)
        XCTAssertEqual(read.count, 2)
        XCTAssertEqual(read[0].xml, parts[0].xml)
        XCTAssertEqual(read[0].itemId, "{11111111-2222-3333-4444-555555555555}")
        // The id derived from the content is the one the .NET writer derives.
        XCTAssertEqual(read[1].itemId, "{720EEC5F-38E0-0A82-855F-D86FF9F187AD}")
    }
}
