import Foundation
import XCTest
@testable import RegletCore
@testable import RegletDocx

/// Port of the DOCX writer parts of the .NET `RunFormatChecks` and `NamedStyleChecks`
/// (ADR-0010, ADR-0011): a paragraph keeps its style reference and states only its direct
/// formatting, runs state only what differs from the style, and an edited style reaches the
/// paragraphs that still inherit from it. The byte-level match with .NET is checked by the
/// `styles` document of build/cross-parity.sh.
final class DocxStyleWriterChecks: XCTestCase {
    private let w = DocxConstants.wordprocessingML

    private func write(_ document: PortableDocument) throws -> (body: String, styles: String) {
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &output)
        let reader = try ZipReader(output)
        func part(_ name: String) throws -> String {
            String(decoding: try XCTUnwrap(try reader.read(name)), as: UTF8.self)
        }
        return (try part("word/document.xml"), try part("word/styles.xml"))
    }

    /// The `w:p` elements of the body that carry text.
    private func paragraphs(_ body: String) -> [String] {
        body.components(separatedBy: "<w:p>").dropFirst().filter { $0.contains("<w:t") }
    }

    private func style(_ styles: String, _ id: String) -> String {
        let start = styles.range(of: "w:styleId=\"\(id)\"")!.lowerBound
        let rest = styles[start...]
        return String(rest[..<rest.range(of: "</w:style>")!.lowerBound])
    }

    func testWritesStyleRunFormattingAndExplicitOffs() throws {
        let warn = try ParagraphStyle(
            styleName: "Warn", bold: true, italic: true, underlineStyle: .single, allCaps: true)
        let document = try PortableDocument(
            DocumentMetadata(),
            sections: [try Section(blocks: [Paragraph(inlines: [
                TextRun(text: "plain "),
                try TextRun(text: "upright", bold: false, italic: false,
                            underlineStyle: TextUnderlineStyle.none, allCaps: false),
            ], style: warn)])],
            styles: [warn])
        let (body, styles) = try write(document)

        let definition = style(styles, "Warn")
        XCTAssertTrue(definition.contains("<w:b /><w:i /><w:caps />"), definition)
        let written = paragraphs(body)
        XCTAssertTrue(written[0].contains("<w:pStyle w:val=\"Warn\" />"))
        XCTAssertFalse(written[0].contains("<w:rPr><w:b />"), "the run does not repeat the style")
        for off in ["<w:b w:val=\"0\" />", "<w:i w:val=\"0\" />", "<w:caps w:val=\"0\" />", "<w:u w:val=\"none\" />"] {
            XCTAssertTrue(written[0].contains(off), "explicit off \(off)")
        }
    }

    func testWritesCharacterStylesAndReferences() throws {
        let upright = try CharacterStyle(name: "Upright", linkedStyleName: "Plain", bold: false)
        let document = try PortableDocument(
            DocumentMetadata(),
            sections: [try Section(blocks: [Paragraph(inlines: [
                try TextRun(text: "x", characterStyleName: "Upright"),
            ])])],
            characterStyles: [upright])
        let (body, styles) = try write(document)
        let definition = style(styles, "Upright")
        XCTAssertTrue(styles.contains("<w:style w:type=\"character\" w:styleId=\"Upright\">"))
        XCTAssertTrue(definition.contains("<w:link w:val=\"Plain\" />"))
        XCTAssertTrue(definition.contains("<w:b w:val=\"0\" />"))
        XCTAssertTrue(body.contains("<w:rStyle w:val=\"Upright\" />"))
    }

    func testHeadingWithExplicitZeroSpacingKeepsIt() throws {
        let heading = Heading(.level1, inlines: [TextRun(text: "H")], style: try ParagraphStyle(
            styleName: "Heading1", spaceBefore: try Length(points: 0), spaceAfter: try Length(points: 0)))
        let (body, _) = try write(try PortableDocument(DocumentMetadata(), try Section(heading)))
        XCTAssertTrue(body.contains("<w:spacing w:before=\"0\" w:after=\"0\" />"), body)
    }

    func testEditedParagraphStyleReachesParagraphs() throws {
        let source = ZipWriter()
        try source.add("word/document.xml", Array((
            "<w:document xmlns:w='\(w)'><w:body>"
                + "<w:p><w:pPr><w:pStyle w:val='Zitat'/></w:pPr><w:r><w:t>inherited</w:t></w:r></w:p>"
                + "<w:p><w:pPr><w:pStyle w:val='Zitat'/><w:jc w:val='left'/></w:pPr><w:r><w:t>direct</w:t></w:r></w:p>"
                + "</w:body></w:document>").utf8))
        try source.add("word/styles.xml", Array((
            "<w:styles xmlns:w='\(w)'><w:style w:type='paragraph' w:styleId='Zitat'>"
                + "<w:pPr><w:jc w:val='center'/><w:spacing w:before='240'/></w:pPr><w:rPr><w:b/></w:rPr>"
                + "</w:style></w:styles>").utf8))
        let read = try DocxDocumentReader.read(source.finalize()).document

        // The user edits the style: right aligned, 12 pt before, italic instead of bold.
        let edited = read.with(styles: [try ParagraphStyle(
            styleName: "Zitat", alignment: .right, spaceBefore: try Length(points: 12), italic: true)])
        let (body, styles) = try write(edited)

        let written = paragraphs(body)
        XCTAssertEqual(written.count, 2)
        XCTAssertTrue(written.allSatisfy { $0.contains("<w:pStyle w:val=\"Zitat\" />") })
        XCTAssertFalse(written[0].contains("<w:jc"), "the inherited alignment is not repeated")
        XCTAssertFalse(written[0].contains("<w:spacing"), "the inherited spacing is not repeated")
        XCTAssertTrue(written[1].contains("<w:jc w:val=\"left\" />"), "the direct alignment wins")
        XCTAssertFalse(body.contains("<w:b "), "the no-longer-bold style is not written as direct bold")

        let zitat = style(styles, "Zitat")
        XCTAssertTrue(zitat.contains("<w:jc w:val=\"right\" />"))
        XCTAssertTrue(zitat.contains("w:before=\"240\""))
        XCTAssertFalse(zitat.contains("<w:b "))
    }
}
