import Foundation
import XCTest
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf

/// Floating images and shapes anchored to the page or margin, aligned instead of offset (ADR-0038;
/// port of the .NET `FloatAnchorChecks`).
final class FloatAnchorChecks: XCTestCase {
    private func logo() throws -> ImageBlock {
        try ImageBlock(
            TestPng.rgb(40, 20), mediaType: .png, width: try Length(points: 80), height: try Length(points: 40),
            wrap: .inFront, offsetY: try Length(millimeters: 15), horizontalRelativeTo: .page, verticalRelativeTo: .page,
            horizontalAlignment: .right)
    }

    /// The `a b c d e f cm /ImN Do` matrix of the first image on the first page.
    private func imageMatrix(_ blocks: [Block]) throws -> [Double] {
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks)])
        var pdf: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &pdf)
        let content = PdfStreams.decompressEach(pdf).first { $0.contains(" Do") } ?? ""
        let pattern = try NSRegularExpression(pattern: #"([-\d. ]+) cm\s*/Im\d+ Do"#)
        let match = try XCTUnwrap(pattern.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)))
        return content[Range(match.range(at: 1), in: content)!].split(separator: " ").compactMap { Double($0) }
    }

    func testPageAnchoredImageIgnoresTheParagraph() throws {
        let first = try imageMatrix([try logo(), Paragraph(TextRun(text: "Text"))])
        let later = try imageMatrix([
            Paragraph(TextRun(text: "One")), Paragraph(TextRun(text: "Two")), Paragraph(TextRun(text: "Three")), try logo(),
        ])
        XCTAssertEqual(first, later, "the page-anchored image lands at the same place")
        // A4 is 595.28 x 841.89 pt: right-aligned to the page edge, 15 mm (42.52 pt) below its top.
        XCTAssertEqual(first.count, 6)
        XCTAssertEqual(first[4], 595.28 - 80, accuracy: 0.05)
        XCTAssertEqual(first[5], 841.89 - 42.52 - 40, accuracy: 0.05)
    }

    func testAlignsWithinTheMargin() throws {
        let centered = try ImageBlock(
            TestPng.rgb(4, 4), mediaType: .png, width: try Length(points: 100), height: try Length(points: 50),
            wrap: .behind, horizontalRelativeTo: .margin, verticalRelativeTo: .margin,
            horizontalAlignment: .center, verticalAlignment: .bottom)
        let numbers = try imageMatrix([Paragraph(TextRun(text: "Text")), centered])
        // Normal margins are 1 inch: centred between them, its bottom on the bottom margin.
        XCTAssertEqual(numbers[4], (595.28 - 100) / 2, accuracy: 0.05)
        XCTAssertEqual(numbers[5], 72, accuracy: 0.05)
    }

    func testTopAndBottomPageObjectMovesTextOnlyWhenCovered() throws {
        // A page-relative top-and-bottom object at the bottom of the page leaves the text where it is.
        let low = try ImageBlock(
            TestPng.rgb(4, 4), mediaType: .png, width: try Length(points: 50), height: try Length(points: 50),
            wrap: .topAndBottom, verticalRelativeTo: .page, verticalAlignment: .bottom)
        let document = try PortableDocument(DocumentMetadata(), sections: [
            try Section(blocks: [low, Paragraph(TextRun(text: "After"))]),
        ])
        var pdf: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &pdf)
        // Only the object's own (empty) anchor paragraph takes a line, as in Word.
        let plain = try PortableDocument(DocumentMetadata(), sections: [
            try Section(blocks: [Paragraph(inlines: []), Paragraph(TextRun(text: "After"))]),
        ])
        var plainPdf: [UInt8] = []
        _ = try PdfDocumentWriter.write(plain, to: &plainPdf)
        func firstMove(_ data: [UInt8]) -> String? {
            let content = PdfStreams.decompressEach(data).first { $0.contains(" Td") } ?? ""
            return content.range(of: #"-?[\d.]+ -?[\d.]+ Td"#, options: .regularExpression).map { String(content[$0]) }
        }
        XCTAssertEqual(firstMove(pdf), firstMove(plainPdf))
    }

    private func sample() throws -> PortableDocument {
        let shape = try DrawingShape(
            .rectangle, width: try Length(points: 50), height: try Length(points: 20), wrap: .square,
            offsetX: try Length(points: 30), horizontalRelativeTo: .margin, verticalRelativeTo: .margin,
            verticalAlignment: .center)
        return try PortableDocument(DocumentMetadata(), sections: [
            try Section(blocks: [Paragraph(TextRun(text: "Text")), try logo(), shape]),
        ])
    }

    private func checkRead(_ result: ReadResult, _ format: String) throws {
        XCTAssertFalse(result.warnings.contains { $0.message.contains("position") }, "\(format): \(result.warnings.map(\.message))")
        let blocks = result.document.sections[0].blocks
        let image = try XCTUnwrap(blocks.compactMap { $0 as? ImageBlock }.first, format)
        XCTAssertEqual(image.horizontalRelativeTo, .page, format)
        XCTAssertEqual(image.horizontalAlignment, .right, format)
        XCTAssertEqual(image.verticalRelativeTo, .page, format)
        XCTAssertNil(image.verticalAlignment, format)
        XCTAssertEqual(try XCTUnwrap(image.offsetY).to(.millimeters), 15, accuracy: 0.05, format)
        let shape = try XCTUnwrap(blocks.compactMap { $0 as? DrawingShape }.first, format)
        XCTAssertEqual(shape.horizontalRelativeTo, .margin, format)
        XCTAssertNil(shape.horizontalAlignment, format)
        XCTAssertEqual(shape.verticalRelativeTo, .margin, format)
        XCTAssertEqual(shape.verticalAlignment, .center, format)
        XCTAssertEqual(try XCTUnwrap(shape.offsetX).points, 30, accuracy: 0.05, format)
    }

    func testRoundTripsThroughDocx() throws {
        var docx: [UInt8] = []
        _ = try DocxDocumentWriter.write(try sample(), to: &docx)
        let xml = String(decoding: try XCTUnwrap(try ZipReader(docx).read("word/document.xml")), as: UTF8.self)
        XCTAssertTrue(xml.contains(#"<wp:positionH relativeFrom="page"><wp:align>right</wp:align></wp:positionH>"#))
        XCTAssertTrue(xml.contains(#"<wp:positionV relativeFrom="margin"><wp:align>center</wp:align></wp:positionV>"#))
        try checkRead(try DocxDocumentReader.read(docx), "DOCX")
    }

    func testRoundTripsThroughOdt() throws {
        var odt: [UInt8] = []
        _ = try OdtDocumentWriter.write(try sample(), to: &odt)
        try checkRead(try OdtDocumentReader.read(odt), "ODT")
    }

    /// Two shapes that look alike but are placed differently need two graphic styles (.NET shares one).
    func testDifferentlyPlacedShapesGetTheirOwnOdtStyle() throws {
        let width = try Length(points: 50), height = try Length(points: 20)
        let plain = try DrawingShape(.rectangle, width: width, height: height, wrap: .square)
        let right = try DrawingShape(.rectangle, width: width, height: height, wrap: .square,
                                     horizontalRelativeTo: .page, horizontalAlignment: .right)
        var odt: [UInt8] = []
        _ = try OdtDocumentWriter.write(
            try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [plain, right])]), to: &odt)
        let read = try OdtDocumentReader.read(odt).document.sections[0].blocks.compactMap { $0 as? DrawingShape }
        XCTAssertEqual(read.map(\.horizontalAlignment), [nil, .right])
    }
}
