import Foundation
import XCTest
@testable import RegletCore
@testable import RegletOdt

/// Port of the ODT reader parts of the .NET `CharacterStyleChecks` and `NamedStyleChecks` and the
/// tri-state checks (ADR-0010 to ADR-0018).
final class OdtStyleReaderChecks: XCTestCase {
    private static let namespaces =
        " xmlns:office='urn:oasis:names:tc:opendocument:xmlns:office:1.0'"
        + " xmlns:text='urn:oasis:names:tc:opendocument:xmlns:text:1.0'"
        + " xmlns:style='urn:oasis:names:tc:opendocument:xmlns:style:1.0'"
        + " xmlns:fo='urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0'"

    private func read(styles: String, automaticStyles: String = "", body: String = "<text:p>Text</text:p>") throws -> PortableDocument {
        let writer = ZipWriter()
        try writer.add("content.xml", Array(("<office:document-content\(Self.namespaces)>"
            + "<office:automatic-styles>\(automaticStyles)</office:automatic-styles>"
            + "<office:body><office:text>\(body)</office:text></office:body></office:document-content>").utf8))
        try writer.add("styles.xml", Array("<office:document-styles\(Self.namespaces)>\(styles)</office:document-styles>".utf8))
        return try OdtDocumentReader.read(writer.finalize()).document
    }

    func testReadsCharacterStyleInheritance() throws {
        let document = try read(styles: "<office:styles>"
            + "<style:style style:name='Basis' style:family='text'>"
            + "<style:text-properties fo:font-weight='bold' fo:color='#00AA00'/></style:style>"
            + "<style:style style:name='Abgeleitet' style:family='text' style:parent-style-name='Basis'>"
            + "<style:text-properties fo:font-style='italic' fo:color='#CC0000'/></style:style>"
            + "</office:styles>")
        let derived = try XCTUnwrap(document.characterStyles.first { $0.name == "Abgeleitet" })
        XCTAssertEqual(derived.bold, true, "inherited")
        XCTAssertEqual(derived.italic, true)
        XCTAssertEqual(derived.color?.description, "#CC0000", "the own color wins")
    }

    func testReadsNamedTextStylesAsReferences() throws {
        let document = try read(
            styles: "<office:styles>"
                + "<style:style style:name='Emphasis' style:family='text'>"
                + "<style:text-properties fo:font-weight='bold' fo:font-style='italic' fo:color='#CC0000' fo:font-size='14pt'/>"
                + "</style:style>"
                + "<style:style style:name='Spezial' style:family='text'>"
                + "<style:text-properties style:text-line-through-style='solid' style:text-position='super'"
                + " fo:text-transform='uppercase' fo:font-variant='small-caps' text:display='none'/>"
                + "</style:style></office:styles>",
            automaticStyles: "<style:style style:name='T1' style:family='text' style:parent-style-name='Emphasis'/>"
                + "<style:style style:name='T2' style:family='text' style:text-style-name='Emphasis'/>",
            body: "<text:p><text:span text:style-name='T1'>indirekt</text:span>"
                + "<text:span text:style-name='T2'>alt</text:span>"
                + "<text:span text:style-name='Emphasis'>direkt</text:span>"
                + "<text:span text:style-name='Spezial'>speziell</text:span></text:p>")
        XCTAssertEqual(document.characterStyles.map(\.name), ["Emphasis", "Spezial"])
        let emphasis = document.characterStyles[0]
        XCTAssertEqual(emphasis.bold, true)
        XCTAssertEqual(emphasis.fontSize?.points, 14)
        let special = document.characterStyles[1]
        XCTAssertEqual(special.strikethrough, .single)
        XCTAssertEqual(special.baseline, .superscript)
        XCTAssertEqual(special.allCaps, true)
        XCTAssertEqual(special.smallCaps, true)
        XCTAssertEqual(special.hidden, true)
        let runs = (document.sections[0].blocks[0] as! Paragraph).inlines.compactMap { $0 as? TextRun }
        XCTAssertEqual(runs.map(\.characterStyleName), ["Emphasis", "Emphasis", "Emphasis", "Spezial"])
        // Only the reference: the formatting belongs to the style, so a later edit reaches the run.
        XCTAssertNotEqual(runs[2].bold, true)
        XCTAssertNotEqual(runs[2].italic, true)
    }

    func testReadsParagraphDefaults() throws {
        let document = try read(
            styles: "<office:styles>"
                + "<style:default-style style:family='paragraph'><style:paragraph-properties "
                + "fo:margin-bottom='12pt' fo:text-align='center'/></style:default-style>"
                + "<style:style style:name='Rechts' style:family='paragraph'>"
                + "<style:paragraph-properties fo:text-align='right'/></style:style>"
                + "</office:styles>",
            body: "<text:p>Standard</text:p><text:p text:style-name='Rechts'>Rechts</text:p>"
                + "<text:h text:outline-level='1'>Titel</text:h>"
                + "<text:h text:outline-level='2' text:style-name='Heading2'>Untertitel</text:h>")
        XCTAssertEqual(document.defaults.paragraphStyle.alignment, .center)
        XCTAssertEqual(document.defaults.paragraphStyle.spaceAfter?.points, 12)
        let blocks = document.sections[0].blocks
        XCTAssertEqual((blocks[0] as! Paragraph).style.alignment, .center)
        XCTAssertEqual((blocks[0] as! Paragraph).style.spaceAfter?.points, 12)
        let styled = blocks[1] as! Paragraph
        XCTAssertEqual(styled.style.alignment, .right, "the own alignment wins")
        XCTAssertEqual(styled.style.spaceAfter?.points, 12, "the style keeps the default spacing")
        XCTAssertEqual(styled.style.styleName, "Rechts", "the reference to a kept style stays")
        XCTAssertEqual(styled.sourceStyleBase?.alignment, .right, "the inherited base is kept (ADR-0011)")
        XCTAssertEqual((blocks[2] as! Heading).style.alignment, .center, "a heading keeps the default")
        XCTAssertEqual((blocks[3] as! Heading).style.alignment, .center, "also with an excluded built-in style")
    }

    func testWritersOwnDefaultsAreNotDocumentFormatting() throws {
        let document = try read(styles: "<office:styles><style:default-style style:family='paragraph'>"
            + "<style:paragraph-properties fo:margin-bottom='6pt'/></style:default-style></office:styles>")
        XCTAssertNil((document.sections[0].blocks[0] as! Paragraph).style.spaceAfter)
        XCTAssertEqual(document.defaults.paragraphStyle, .default)
    }

    func testReadsDocumentRunDefaults() throws {
        let document = try read(styles: "<office:styles><style:default-style style:family='paragraph'>"
            + "<style:text-properties fo:font-family='\"Georgia\", serif' fo:font-size='13pt' fo:color='#112233'/>"
            + "</style:default-style></office:styles>")
        XCTAssertEqual(document.defaults.fontFamily, "Georgia")
        XCTAssertEqual(document.defaults.fontSize.points, 13)
        XCTAssertEqual(document.defaults.textColor.description, "#112233")
    }

    func testKeepsExplicitOffsAndReadsFullParagraphFormat() throws {
        let document = try read(
            styles: "<office:styles><style:style style:name='Basis' style:family='paragraph'>"
                + "<style:paragraph-properties fo:keep-with-next='always' fo:border-top='0.5pt solid #000000'"
                + " fo:line-height='14pt'/><style:text-properties fo:font-weight='bold'/></style:style></office:styles>",
            automaticStyles: "<style:style style:name='P1' style:family='paragraph' style:parent-style-name='Basis'>"
                + "<style:paragraph-properties fo:keep-with-next='auto' fo:border-top='none' fo:margin-left='1cm'>"
                + "<style:tab-stops><style:tab-stop style:position='2cm' style:type='right' style:leader-text='.'/></style:tab-stops>"
                + "</style:paragraph-properties></style:style>",
            body: "<text:p text:style-name='P1'>a</text:p><text:p text:style-name='Basis'>b</text:p>")
        let direct = (document.sections[0].blocks[0] as! Paragraph).style
        XCTAssertEqual(direct.keepWithNext, false, "auto is an explicit off")
        XCTAssertEqual(direct.borders, ParagraphBorders.none, "border none clears the inherited border")
        XCTAssertEqual(direct.lineSpacing?.rule, .exactly, "a length is an exact height")
        XCTAssertEqual(direct.bold, true, "the run formatting of the parent style")
        // PR #3 (.NET NamedStyleOf): an automatic style stands for the named style it is made from.
        XCTAssertEqual(direct.styleName, "Basis", "an automatic style keeps its named parent as the reference")
        let tab = try XCTUnwrap(direct.tabStops?.first)
        XCTAssertEqual(tab.position.points, (try Length(centimeters: 3)).points, accuracy: 1e-9,
                       "ODF counts from the indent, the model from the margin")
        XCTAssertEqual(tab.alignment, .right)
        XCTAssertEqual(tab.leader, .dot)
        let named = (document.sections[0].blocks[1] as! Paragraph).style
        XCTAssertEqual(named.keepWithNext, true)
        XCTAssertEqual(named.styleName, "Basis")
        let style = try XCTUnwrap(document.styles.first { $0.styleName == "Basis" })
        XCTAssertEqual(style.bold, true, "the named style keeps its run formatting")
        XCTAssertEqual(document.sourceStyles, document.styles)
    }
}
