import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletPdf

/// Positioned areas (ADR-0048): items at fixed places in a block of fixed height, in every writer and the HTML reader.
/// Port of the .NET `PositionedAreaChecks`.
final class PositionedAreaChecks: XCTestCase {
    private func p(_ points: Double) throws -> Length { try Length(points: points) }

    private func box(_ text: String, _ x: Double, _ y: Double, _ width: Double = 100, _ height: Double = 20) throws
        -> DrawingShape {
        try DrawingShape(.textBox, width: p(width), height: p(height), content: [Paragraph(TextRun(text: text))],
                         offsetX: p(x), offsetY: p(y))
    }

    private func sample() throws -> PositionedArea {
        try PositionedArea(width: p(400), height: p(100), items: [
            box("Alpha", 0, 0),
            box("Beta", 200, 50),
            DrawingShape(.rectangle, width: p(50), height: p(10), fill: Color(r: 232, g: 238, b: 244),
                         outline: Color(r: 0, g: 0, b: 0), offsetX: p(0), offsetY: p(80)),
            DrawingShape(.line, width: p(120), height: p(0), outline: Color(r: 0, g: 0, b: 0),
                         offsetX: p(250), offsetY: p(95)),
        ])
    }

    private func document(withArea: Bool = true) throws -> PortableDocument {
        let blocks: [Block] = withArea
            ? [Paragraph(TextRun(text: "Before")), try sample(), Paragraph(TextRun(text: "After"))]
            : [Paragraph(TextRun(text: "Before")), Paragraph(TextRun(text: "After"))]
        return try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks)])
    }

    private func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocumentWriter.write(document, to: &output, format: format)
        return output
    }

    private func part(_ bytes: [UInt8], _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(bytes).read(name)), as: UTF8.self)
    }

    private func count(_ text: String, _ pattern: String) throws -> Int {
        try NSRegularExpression(pattern: pattern).numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    func testRejectsInvalidAreas() throws {
        XCTAssertThrowsError(try PositionedArea(width: p(0), height: p(10), items: []), "a width of zero")
        XCTAssertThrowsError(try PositionedArea(width: p(10), height: p(-1), items: []), "a negative height")
        XCTAssertThrowsError(try PositionedArea(width: p(10), height: p(10), items: [box("x", -1, 0)]), "a negative offset")
        let tooMany = try (0...PositionedArea.maxItems).map { _ in try box("x", 0, 0) }
        XCTAssertThrowsError(try PositionedArea(width: p(10), height: p(10), items: tooMany), "too many items")
        XCTAssertTrue(try PositionedArea(width: p(10), height: p(10), items: []).items.isEmpty, "an empty area is allowed")
    }

    /// The text of the items lands at their offsets (no inset), and the area takes exactly its height.
    func testPdfPlacesItemsExactly() throws {
        let with = try positions(document())
        let without = try positions(document(withArea: false))
        let alpha = try XCTUnwrap(with["Alpha"]), beta = try XCTUnwrap(with["Beta"]), before = try XCTUnwrap(with["Before"])
        XCTAssertEqual(alpha.x, before.x, accuracy: 0.01, "the first item starts at the area's left edge")
        XCTAssertEqual(beta.x - alpha.x, 200, accuracy: 0.01, "the second item is 200 pt right")
        XCTAssertEqual(beta.y - alpha.y, 50, accuracy: 0.01, "the second item is 50 pt down")
        XCTAssertEqual(try XCTUnwrap(with["After"]).y - (try XCTUnwrap(without["After"])).y, 100, accuracy: 0.01,
                       "the area takes exactly its height")

        let texts = try PdfDocumentReader.readPageTexts(write(document(), .pdf))
        XCTAssertEqual(texts.count, 1)
        XCTAssertTrue(texts[0].contains("Alpha") && texts[0].contains("Beta"), "the text is in the PDF")
    }

    /// The left edge and baseline of each word in the paged HTML, which takes them from the PDF.
    private func positions(_ document: PortableDocument) throws -> [String: (x: Double, y: Double)] {
        var output: [UInt8] = []
        try PdfDocumentWriter.writeHtml(document, to: &output)
        let html = String(decoding: output, as: UTF8.self)
        let regex = try NSRegularExpression(pattern: #"<text[^>]* x="([-\d.]+)" y="([-\d.]+)"[^>]*>([^<]+)</text>"#)
        var positions: [String: (x: Double, y: Double)] = [:]
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            let group = { (i: Int) in String(html[Range(match.range(at: i), in: html)!]) }
            let word = group(3).trimmingCharacters(in: .whitespaces)
            if positions[word] == nil { positions[word] = (Double(group(1))!, Double(group(2))!) }
        }
        for word in ["Before", "After"] {
            XCTAssertNotNil(positions[word], "\"\(word)\" in the paged HTML: \(positions.keys.sorted())")
        }
        return positions
    }

    func testDocxAndOdtWriteAGroup() throws {
        let xml = try part(write(document(), .docx), "word/document.xml")
        XCTAssertTrue(xml.contains("<wpg:wgp") && xml.contains("name=\"Area "), "DOCX: a group named as an area")
        XCTAssertEqual(try count(xml, "<wps:wsp[ >]"), 4, "DOCX: four shapes")
        XCTAssertTrue(xml.contains("lIns=\"0\"") && xml.contains("w:after=\"0\""), "DOCX: no text inset, no space after the area")
        XCTAssertTrue(xml.contains("Alpha") && xml.contains("Beta"), "DOCX: the text")

        let content = try part(write(document(), .odt), "content.xml")
        XCTAssertTrue(content.contains("<draw:g ") && content.contains("Beta"), "ODT: a group with the text")
    }

    func testHtmlWritesAndReadsTheArea() throws {
        let html = String(decoding: try write(document(), .html), as: UTF8.self)
        XCTAssertTrue(html.contains("<div class=\"area\" style=\"position:relative;width:400pt;height:100pt\">"), "HTML: the area: " + html)
        XCTAssertTrue(html.contains("left:200pt;top:50pt;width:100pt;height:20pt"), "HTML: the second item at its place")
        XCTAssertTrue(html.contains("border-top:1pt solid #000000"), "HTML: the line as a border")

        let read = try DocumentReader.read(Array(html.utf8), format: .html).document.sections[0].blocks
        let areas = read.compactMap { $0 as? PositionedArea }
        XCTAssertEqual(areas.count, 1)
        let area = try XCTUnwrap(areas.first)
        XCTAssertEqual(area.width.points, 400)
        XCTAssertEqual(area.height.points, 100)
        XCTAssertEqual(area.items.count, 4)
        let beta = area.items[1]
        XCTAssertEqual(beta.kind, .textBox)
        XCTAssertEqual(beta.offsetX?.points, 200)
        XCTAssertEqual(beta.offsetY?.points, 50)
        XCTAssertEqual(beta.width.points, 100)
        XCTAssertEqual(beta.height.points, 20)
        let paragraph = try XCTUnwrap(beta.content?.first as? Paragraph)
        XCTAssertEqual(paragraph.inlines.compactMap { ($0 as? TextRun)?.text }, ["Beta"], "the text box keeps its text")
        XCTAssertEqual(area.items[2].kind, .rectangle)
        XCTAssertEqual(area.items[2].fill, Color(r: 232, g: 238, b: 244))
        XCTAssertEqual(area.items[2].outline, Color(r: 0, g: 0, b: 0))
        XCTAssertEqual(area.items[3].kind, .line)
        XCTAssertEqual(area.items[3].width.points, 120)
        XCTAssertEqual(read.filter { $0 is Paragraph }.count, 2, "the paragraphs around the area stay paragraphs")
    }

    func testHtmlReadsMillimetres() throws {
        let html = """
            <html><body>
            <div style="position:relative;width:170mm;height:30mm">
              <p style="position:absolute;left:10mm;top:5mm;width:50mm;height:6mm">Window address</p>
              <div style="position:absolute;left:100mm;top:0;width:60mm;height:20mm;border:0.5pt solid #333333"><p>Invoice</p><p><b>Number</b></p></div>
            </div>
            <p style="margin-left:1cm">Indented by a centimetre</p>
            </body></html>
            """
        let blocks = try DocumentReader.read(Array(html.utf8), format: .html).document.sections[0].blocks
        let area = try XCTUnwrap(blocks.compactMap { $0 as? PositionedArea }.first)
        func mm(_ millimetres: Double) -> Double { millimetres * 72 / 25.4 }
        XCTAssertEqual(area.width.points, mm(170), accuracy: 0.01)
        XCTAssertEqual(area.height.points, mm(30), accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(area.items[0].offsetX).points, mm(10), accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(area.items[0].offsetY).points, mm(5), accuracy: 0.01)
        XCTAssertEqual(area.items[0].width.points, mm(50), accuracy: 0.01)
        XCTAssertEqual(area.items[1].content?.count, 2, "a box with two paragraphs")
        XCTAssertEqual(area.items[1].outlineWidth.points, 0.5)
        XCTAssertEqual(area.items[1].outline, Color(r: 0x33, g: 0x33, b: 0x33))
        let paragraphs = blocks.compactMap { $0 as? Paragraph }
        XCTAssertEqual(paragraphs.count, 1)
        XCTAssertEqual(paragraphs.first?.style.leftIndent?.points ?? 0, mm(10), accuracy: 0.01, "cm works outside areas too")
    }
}
