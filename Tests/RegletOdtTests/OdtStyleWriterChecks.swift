import Foundation
import XCTest
@testable import RegletCore
@testable import RegletOdt

/// Port of the ODT writer parts of the .NET `RunFormatChecks` and `NamedStyleChecks`
/// (ADR-0010, ADR-0011): spans state only what differs from the paragraph style, including
/// explicit offs; character styles are parents of the automatic text styles; an edited named
/// style reaches the paragraphs that still inherit from it. The byte-level match with .NET is
/// checked by the `styles` document of build/cross-parity.sh.
final class OdtStyleWriterChecks: XCTestCase {
    private static let namespaces =
        " xmlns:office='urn:oasis:names:tc:opendocument:xmlns:office:1.0'"
        + " xmlns:text='urn:oasis:names:tc:opendocument:xmlns:text:1.0'"
        + " xmlns:style='urn:oasis:names:tc:opendocument:xmlns:style:1.0'"
        + " xmlns:fo='urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0'"

    private func write(_ document: PortableDocument) throws -> (content: String, styles: String) {
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(document, to: &output)
        let reader = try ZipReader(output)
        func part(_ name: String) throws -> String {
            String(decoding: try XCTUnwrap(try reader.read(name)), as: UTF8.self)
        }
        return (try part("content.xml"), try part("styles.xml"))
    }

    /// The `style:style` element with the given name.
    private func style(_ xml: String, _ name: String) throws -> String {
        let start = try XCTUnwrap(xml.range(of: "style:name=\"\(name)\"")).lowerBound
        let rest = xml[start...]
        return String(rest[..<rest.range(of: "</style:style>")!.lowerBound])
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
        let (content, styles) = try write(document)

        let definition = try style(styles, "Warn")
        XCTAssertTrue(definition.contains("fo:font-weight=\"bold\""), definition)
        XCTAssertTrue(definition.contains("fo:text-transform=\"uppercase\""), definition)
        for off in ["fo:font-weight=\"normal\"", "fo:font-style=\"normal\"", "fo:text-transform=\"none\"",
                    "style:text-underline-style=\"none\""] {
            XCTAssertTrue(content.contains(off), "explicit off \(off)")
        }
    }

    func testCharacterStyleIsParentOfTheSpanStyle() throws {
        let upright = try CharacterStyle(name: "Upright", bold: false)
        let document = try PortableDocument(
            DocumentMetadata(),
            sections: [try Section(blocks: [Paragraph(inlines: [
                try TextRun(text: "x", characterStyleName: "Upright"),
            ])])],
            characterStyles: [upright])
        let (content, styles) = try write(document)
        XCTAssertTrue(try style(styles, "Upright").contains("fo:font-weight=\"normal\""))
        XCTAssertTrue(content.contains("style:family=\"text\" style:parent-style-name=\"Upright\""), content)
    }

    func testDocumentDefaultsAndExplicitZeroHeadingSpacing() throws {
        let defaults = try DocumentDefaults(
            fontFamily: "Calibri", fontSize: try Length(points: 11), textColor: try Color(hex: "202020"),
            paragraphStyle: try ParagraphStyle(alignment: .justify, spaceAfter: try Length(points: 4)))
        let heading = Heading(.level1, inlines: [TextRun(text: "H")], style: try ParagraphStyle(
            styleName: "Heading1", spaceBefore: try Length(points: 0), spaceAfter: try Length(points: 0)))
        let (content, styles) = try write(try PortableDocument(
            DocumentMetadata(), sections: [try Section(blocks: [heading])], defaults: defaults))
        XCTAssertTrue(styles.contains("fo:margin-bottom=\"4pt\" fo:widows=\"2\" fo:orphans=\"2\" fo:text-align=\"justify\""), styles)
        XCTAssertTrue(styles.contains("fo:color=\"#202020\""))
        XCTAssertTrue(content.contains("fo:margin-top=\"0pt\" fo:margin-bottom=\"0pt\""), content)
    }

    func testEditedParagraphStyleReachesParagraphs() throws {
        let source = ZipWriter()
        try source.add("content.xml", Array(("<office:document-content\(Self.namespaces)>"
            + "<office:automatic-styles><style:style style:name='P1' style:family='paragraph' style:parent-style-name='Zitat'>"
            + "<style:paragraph-properties fo:text-align='start'/></style:style></office:automatic-styles>"
            + "<office:body><office:text><text:p text:style-name='Zitat'>inherited</text:p>"
            + "<text:p text:style-name='P1'>direct</text:p></office:text></office:body></office:document-content>").utf8))
        try source.add("styles.xml", Array(("<office:document-styles\(Self.namespaces)><office:styles>"
            + "<style:style style:name='Zitat' style:family='paragraph'>"
            + "<style:paragraph-properties fo:text-align='center' fo:margin-top='12pt'/>"
            + "<style:text-properties fo:font-weight='bold'/></style:style>"
            + "</office:styles></office:document-styles>").utf8))
        let read = try OdtDocumentReader.read(source.finalize()).document

        // The user edits the style: right aligned, 12 pt before, italic instead of bold.
        let edited = read.with(styles: [try ParagraphStyle(
            styleName: "Zitat", alignment: .right, spaceBefore: try Length(points: 12), italic: true)])
        let (content, styles) = try write(edited)

        XCTAssertTrue(content.contains("<text:p text:style-name=\"Zitat\">inherited</text:p>"), content)
        let automaticName = try XCTUnwrap(
            content.range(of: #"<text:p text:style-name="([^"]+)">direct"#, options: .regularExpression)
                .map { String(content[$0]).components(separatedBy: "\"")[1] })
        XCTAssertNotEqual(automaticName, "Zitat", "direct formatting gets an automatic style")
        XCTAssertTrue(try style(content, automaticName).contains("fo:text-align=\"start\""),
                      "the direct alignment wins over the edited style")

        let zitat = try style(styles, "Zitat")
        XCTAssertTrue(zitat.contains("fo:text-align=\"end\""))
        XCTAssertTrue(zitat.contains("fo:margin-top=\"12pt\""))
        XCTAssertFalse(zitat.contains("bold"))
    }
}
