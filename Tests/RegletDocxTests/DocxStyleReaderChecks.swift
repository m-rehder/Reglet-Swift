import Foundation
import XCTest
@testable import RegletCore
@testable import RegletDocx

/// Port of the DOCX reader parts of the .NET `CharacterStyleChecks`, `NamedStyleChecks` and the
/// tri-state checks (ADR-0010 to ADR-0018): formatting is read with "not set" kept apart from an
/// explicit off, styles are resolved over `w:basedOn`, and the defaults come from `w:docDefaults`.
final class DocxStyleReaderChecks: XCTestCase {
    private let w = DocxConstants.wordprocessingML

    private func read(styles: String, body: String) throws -> PortableDocument {
        let writer = ZipWriter()
        try writer.add("word/document.xml", Array(
            "<w:document xmlns:w='\(w)'><w:body>\(body)</w:body></w:document>".utf8))
        try writer.add("word/styles.xml", Array("<w:styles xmlns:w='\(w)'>\(styles)</w:styles>".utf8))
        return try DocxDocumentReader.read(writer.finalize()).document
    }

    private func paragraphs(_ document: PortableDocument) -> [Paragraph] {
        document.sections[0].blocks.compactMap { $0 as? Paragraph }
    }

    private func firstRun(_ paragraph: Paragraph) -> TextRun { paragraph.inlines.first as! TextRun }

    func testReadsCharacterStyleInheritance() throws {
        let document = try read(
            styles: "<w:style w:type='character' w:styleId='Basis'><w:rPr><w:b/><w:color w:val='00AA00'/></w:rPr></w:style>"
                + "<w:style w:type='character' w:styleId='Abgeleitet'><w:basedOn w:val='Basis'/>"
                + "<w:rPr><w:i/><w:caps/></w:rPr></w:style>",
            body: "<w:p><w:r><w:rPr><w:rStyle w:val='Abgeleitet'/></w:rPr><w:t>Text</w:t></w:r></w:p>")
        let derived = try XCTUnwrap(document.characterStyles.first { $0.name == "Abgeleitet" })
        XCTAssertEqual(derived.bold, true, "inherited")
        XCTAssertEqual(derived.italic, true)
        XCTAssertEqual(derived.allCaps, true)
        XCTAssertEqual(derived.color?.description, "#00AA00")
        XCTAssertNil(derived.underline, "not set")
        XCTAssertEqual(firstRun(paragraphs(document)[0]).characterStyleName, "Abgeleitet")
    }

    func testReadsExtendedRunProperties() throws {
        let document = try read(styles: "", body: "<w:p><w:r><w:rPr>"
            + "<w:b w:val='0'/><w:u w:val='wave' w:color='123456'/><w:dstrike/><w:shd w:fill='ABCDEF'/>"
            + "<w:spacing w:val='-20'/><w:w w:val='85'/><w:kern w:val='20'/><w:position w:val='4'/>"
            + "<w:vertAlign w:val='baseline'/><w:smallCaps w:val='false'/>"
            + "<w:bdr w:val='dashed' w:sz='8' w:color='112233'/></w:rPr><w:t>x</w:t></w:r></w:p>")
        let run = firstRun(paragraphs(document)[0])
        XCTAssertEqual(run.bold, false, "an explicit off stays false")
        XCTAssertNil(run.italic, "absent stays not set")
        XCTAssertEqual(run.underlineStyle, .wave)
        XCTAssertEqual(run.underlineColor?.description, "#123456")
        XCTAssertEqual(run.strikethrough, .double)
        XCTAssertEqual(run.background?.description, "#ABCDEF")
        XCTAssertEqual(run.characterSpacing?.points, -1)
        XCTAssertEqual(run.horizontalScaling, 85)
        XCTAssertEqual(run.kerning?.points, 10)
        XCTAssertEqual(run.position?.points, 2)
        XCTAssertEqual(run.baseline, .normal, "an explicit baseline")
        XCTAssertEqual(run.smallCaps, false)
        XCTAssertEqual(run.border?.style, .dashed)
        XCTAssertEqual(run.border?.width.points, 1)
    }

    func testKeepsExplicitParagraphOffs() throws {
        let document = try read(
            styles: "<w:style w:type='paragraph' w:styleId='Rahmen'><w:pPr><w:keepNext/>"
                + "<w:pBdr><w:top w:val='single' w:sz='4'/></w:pBdr><w:tabs><w:tab w:val='left' w:pos='720'/></w:tabs>"
                + "</w:pPr></w:style>",
            body: "<w:p><w:pPr><w:pStyle w:val='Rahmen'/><w:keepNext w:val='0'/><w:pBdr><w:top w:val='nil'/></w:pBdr>"
                + "<w:tabs><w:tab w:val='clear' w:pos='720'/></w:tabs><w:spacing w:after='0'/></w:pPr><w:r><w:t>a</w:t></w:r></w:p>"
                + "<w:p><w:r><w:t>b</w:t></w:r></w:p>")
        let styled = paragraphs(document)[0].style
        XCTAssertEqual(styled.keepWithNext, false, "an explicit off beats the style")
        XCTAssertEqual(styled.borders, ParagraphBorders.none, "w:val=nil clears the inherited border (ADR-0016)")
        XCTAssertEqual(styled.tabStops, [], "a clear entry removes the inherited stop")
        XCTAssertEqual(styled.spaceAfter, .zero, "an explicit 0 is kept")
        let plain = paragraphs(document)[1].style
        XCTAssertNil(plain.keepWithNext)
        XCTAssertNil(plain.borders)
        XCTAssertNil(plain.spaceAfter)
        XCTAssertNil(plain.alignment)
    }

    func testReadsParagraphDefaultsUnderStylesAndOwnFormatting() throws {
        let document = try read(
            styles: "<w:docDefaults><w:pPrDefault><w:pPr>"
                + "<w:jc w:val='center'/><w:spacing w:after='240' w:line='276' w:lineRule='auto'/>"
                + "</w:pPr></w:pPrDefault></w:docDefaults>"
                + "<w:style w:type='paragraph' w:styleId='Rechts'><w:pPr><w:jc w:val='right'/></w:pPr></w:style>",
            body: "<w:p><w:r><w:t>Standard</w:t></w:r></w:p>"
                + "<w:p><w:pPr><w:jc w:val='right'/></w:pPr><w:r><w:t>Rechts</w:t></w:r></w:p>"
                + "<w:p><w:pPr><w:pStyle w:val='Rechts'/></w:pPr><w:r><w:t>Stil</w:t></w:r></w:p>")
        XCTAssertEqual(document.defaults.paragraphStyle.alignment, .center)
        XCTAssertEqual(document.defaults.paragraphStyle.spaceAfter?.points, 12)
        XCTAssertEqual(document.defaults.paragraphStyle.lineSpacing?.rule, .multiple)
        let blocks = paragraphs(document)
        XCTAssertEqual(blocks[0].style.alignment, .center, "the default applies")
        XCTAssertEqual(blocks[0].style.spaceAfter?.points, 12)
        XCTAssertEqual(blocks[1].style.alignment, .right, "the own alignment wins")
        XCTAssertEqual(blocks[2].style.alignment, .right, "the style wins over the defaults")
        XCTAssertEqual(blocks[2].style.styleName, "Rechts", "the reference to a kept style stays")
        XCTAssertEqual(blocks[2].sourceStyleBase?.alignment, .right, "the inherited base is kept (ADR-0011)")
        XCTAssertNil(blocks[0].sourceStyleBase, "a paragraph without a style has no base")
    }

    func testWritersOwnDefaultsAreNotDocumentFormatting() throws {
        let document = try read(
            styles: "<w:docDefaults><w:pPrDefault><w:pPr><w:spacing w:after='120' w:line='240' w:lineRule='auto'/>"
                + "</w:pPr></w:pPrDefault></w:docDefaults>",
            body: "<w:p><w:r><w:t>x</w:t></w:r></w:p>")
        XCTAssertEqual(document.defaults.paragraphStyle, .default, "6 pt after and single spacing are the writer's own")
    }

    func testReadsDocumentRunDefaults() throws {
        let document = try read(
            styles: "<w:docDefaults><w:rPrDefault><w:rPr>"
                + "<w:rFonts w:ascii='Georgia'/><w:sz w:val='26'/><w:color w:val='112233'/>"
                + "</w:rPr></w:rPrDefault></w:docDefaults>",
            body: "<w:p><w:r><w:t>Text</w:t></w:r></w:p>")
        XCTAssertEqual(document.defaults.fontFamily, "Georgia")
        XCTAssertEqual(document.defaults.fontSize.points, 13)
        XCTAssertEqual(document.defaults.textColor.description, "#112233")
    }

    func testReadsNamedStylesWithRunFormattingAndLinks() throws {
        let document = try read(
            styles: "<w:style w:type='paragraph' w:styleId='Normal'><w:pPr><w:jc w:val='both'/></w:pPr></w:style>"
                + "<w:style w:type='paragraph' w:styleId='Zitat'><w:basedOn w:val='Basis'/><w:link w:val='ZitatZeichen'/>"
                + "<w:rPr><w:i/></w:rPr></w:style>"
                + "<w:style w:type='paragraph' w:styleId='Basis'><w:pPr><w:ind w:left='720'/></w:pPr><w:rPr><w:b/></w:rPr></w:style>"
                + "<w:style w:type='paragraph' w:styleId='Lose'><w:link w:val='Fehlt'/></w:style>"
                + "<w:style w:type='character' w:styleId='ZitatZeichen'><w:link w:val='Zitat'/><w:rPr><w:i/></w:rPr></w:style>",
            body: "<w:p><w:pPr><w:pStyle w:val='Zitat'/></w:pPr><w:r><w:t>x</w:t></w:r></w:p>")
        XCTAssertNil(document.styles.first { $0.styleName == "Normal" }, "a built-in style is not read")
        let quote = try XCTUnwrap(document.styles.first { $0.styleName == "Zitat" })
        XCTAssertEqual(quote.leftIndent?.points, 36, "inherited over w:basedOn")
        XCTAssertEqual(quote.bold, true, "inherited run formatting")
        XCTAssertEqual(quote.italic, true, "own run formatting")
        XCTAssertEqual(quote.linkedStyleName, "ZitatZeichen")
        XCTAssertNil(document.styles.first { $0.styleName == "Lose" }?.linkedStyleName,
                     "a link to a style that is not in the model is dropped")
        XCTAssertEqual(document.characterStyles.first?.linkedStyleName, "Zitat")
        XCTAssertEqual(document.sourceStyles, document.styles)
        let paragraph = paragraphs(document)[0]
        XCTAssertEqual(paragraph.style.italic, true, "the run formatting stays on the paragraph style")
        XCTAssertNil(firstRun(paragraph).italic, "the run carries only its own formatting")
    }
}

extension DocxStyleReaderChecks {
    func testLongBasedOnChainDoesNotOverflowStack() throws {
        // A long w:basedOn chain is not bounded by XML nesting; resolution must stay iterative.
        let count = 20_000
        var styles = ""
        for index in 0..<count {
            styles += "<w:style w:type='paragraph' w:styleId='S\(index)'><w:basedOn w:val='S\(index + 1)'/></w:style>"
        }
        styles += "<w:style w:type='paragraph' w:styleId='S\(count)'><w:pPr><w:jc w:val='center'/></w:pPr></w:style>"
        let document = try read(styles: styles, body: "<w:p><w:pPr><w:pStyle w:val='S0'/></w:pPr><w:r><w:t>x</w:t></w:r></w:p>")
        XCTAssertEqual(paragraphs(document)[0].style.alignment, .center, "inherited over the whole chain")
    }
}
