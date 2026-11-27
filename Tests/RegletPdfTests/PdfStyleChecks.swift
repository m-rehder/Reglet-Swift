import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf

/// Port of the PDF parts of the .NET `RunFormatChecks` and `NamedStyleChecks` (ADR-0010,
/// ADR-0011): a run inherits the run formatting of its paragraph style, a character style
/// overrides it, the run wins; an edited named style reaches the paragraphs that inherit from
/// it; the document defaults apply to a document built from the model.
final class PdfStyleChecks: XCTestCase {
    private func write(_ document: PortableDocument) throws -> (raw: String, content: String) {
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &output)
        return (latin1(output), PdfStreams.decompress(output))
    }

    private func warn() throws -> ParagraphStyle {
        try ParagraphStyle(
            styleName: "Warn", bold: true, italic: true, textColor: try Color(hex: "FF0000"),
            fontSize: try Length(points: 13))
    }

    func testRunsInheritTheStyleAndStateOffs() throws {
        let style = try warn()
        let document = try PortableDocument(
            DocumentMetadata(),
            sections: [try Section(blocks: [Paragraph(inlines: [
                TextRun(text: "plain "),
                try TextRun(text: "upright", bold: false, italic: false),
            ], style: style)])],
            styles: [style])
        let (raw, content) = try write(document)
        XCTAssertTrue(raw.contains("/BaseFont /Helvetica-BoldOblique"), "the style makes the run bold and italic")
        XCTAssertTrue(raw.contains("/BaseFont /Helvetica "), "the explicit offs make the run upright")
        XCTAssertTrue(content.contains("1 0 0 rg"), "the run takes the color of the style")
        XCTAssertTrue(content.contains("/F1 13 Tf") || content.contains(" 13 Tf"), "the size of the style")
    }

    func testCharacterStyleOverridesTheParagraphStyle() throws {
        let style = try warn()
        let document = try PortableDocument(
            DocumentMetadata(),
            sections: [try Section(blocks: [Paragraph(inlines: [
                try TextRun(text: "x", characterStyleName: "Upright"),
            ], style: style)])],
            styles: [style],
            characterStyles: [try CharacterStyle(name: "Upright", bold: false)])
        let (raw, _) = try write(document)
        XCTAssertTrue(raw.contains("/BaseFont /Helvetica-Oblique"), "bold off from the character style")
        XCTAssertFalse(raw.contains("/BaseFont /Helvetica-BoldOblique"))
    }

    func testEditedStyleReachesInheritingParagraphs() throws {
        let source = try ParagraphStyle(styleName: "Zitat", bold: true)
        let paragraph = Paragraph(inlines: [TextRun(text: "inherited")], style: source, sourceStyleBase: source)
        let document = try PortableDocument(
            DocumentMetadata(), sections: [try Section(blocks: [paragraph])],
            styles: [try ParagraphStyle(styleName: "Zitat", italic: true)])
            .with(sourceStyles: [source])
        let (raw, _) = try write(document)
        XCTAssertTrue(raw.contains("/BaseFont /Helvetica-Oblique"), "the edited style makes the run italic")
        XCTAssertFalse(raw.contains("Helvetica-Bold"), "the no-longer-bold style is not applied")
    }

    func testDocumentDefaultsApplyToTheModel() throws {
        let defaults = try DocumentDefaults(
            fontFamily: "Calibri", fontSize: try Length(points: 11), textColor: try Color(hex: "202020"))
        let (_, content) = try write(try PortableDocument(
            DocumentMetadata(), sections: [try Section(blocks: [Paragraph(TextRun(text: "x"))])],
            defaults: defaults))
        XCTAssertTrue(content.contains("0.125 0.125 0.125 rg"), "the document text color")
    }

    func testRightToLeftParagraphMirrorsStartAndMarkerText() throws {
        XCTAssertEqual(PdfBlockRenderer.visualText("1.", rightToLeft: true), ".1")
        XCTAssertEqual(PdfBlockRenderer.visualText("1)", rightToLeft: true), "(1")

        let rtl = try ParagraphStyle(rightToLeft: true)
        let document = try PortableDocument(
            DocumentMetadata(), sections: [Section(blocks: [Paragraph(inlines: [TextRun(text: "abc")], style: rtl)])])
        let (_, content) = try write(document)
        let positions = content.split(separator: "\n").compactMap { line -> Double? in
            guard line.hasSuffix(" Td"), let first = line.split(separator: " ").first else { return nil }
            return Double(first)
        }
        XCTAssertTrue(positions.contains { $0 > 300 }, "RTL start aligns to the content box's right edge")
    }
}
