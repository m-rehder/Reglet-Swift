import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf
@testable import RegletRtf
@testable import RegletXml

/// List paragraphs keep the place Word gives them (port of the .NET `ListIndentChecks`). A list level has indents of its
/// own (`NumberingLevel.leftIndent`, `NumberingLevel.firstLineIndent`), read from DOCX `w:lvl/w:pPr/w:ind`, RTF
/// `\listlevel` and ODT list level properties and written to all three; a list paragraph's own indent is stated against
/// its level's (its left indent adds to the level's, its first-line indent replaces it) and the DOCX reader works it out
/// as Word lays it out (the paragraph's `w:ind` over the level's over the style's). A list paragraph keeps its other
/// formatting (spacing, alignment, the bold of its mark, which its number has). Word 6's numbering (`w:legacy`) puts the
/// text right after the number when it has no legacy indent, as Word lays it out; a definition that only names a list
/// style (`w:numStyleLink`) has that style's levels. A paragraph without a style has the document's default paragraph
/// style.
final class ListIndentChecks: XCTestCase {

    private static let styles =
        "<w:docDefaults><w:pPrDefault><w:pPr><w:spacing w:after='160' w:line='278' w:lineRule='auto'/></w:pPr></w:pPrDefault></w:docDefaults>"
        + "<w:style w:type='paragraph' w:default='1' w:styleId='Standard'><w:name w:val='Normal'/>"
        + "<w:pPr><w:spacing w:after='0' w:line='240' w:lineRule='auto'/><w:jc w:val='both'/></w:pPr>"
        + "<w:rPr><w:rFonts w:ascii='Times New Roman' w:hAnsi='Times New Roman'/></w:rPr></w:style>"
        + "<w:style w:type='paragraph' w:styleId='ListParagraph'><w:name w:val='List Paragraph'/><w:basedOn w:val='Standard'/>"
        + "<w:pPr><w:ind w:left='720'/><w:contextualSpacing/></w:pPr></w:style>"
        + "<w:style w:type='paragraph' w:styleId='LawParagraph'><w:name w:val='Law Paragraph'/><w:basedOn w:val='Standard'/>"
        + "<w:pPr><w:ind w:left='780' w:hanging='420'/></w:pPr></w:style>"

    // numId 1: a level with its own indent (1080, hanging 360); 2: Word 6's numbering without a legacy indent; 3: with
    // one; 4: a definition that names the list style 'Harvard', defined by abstractNum 5 (upper Roman, 1440/720); 6:
    // Word's default indents (720, hanging 360), as a manual table of contents has.
    private static let numbering =
        "<w:abstractNum w:abstractNumId='1'><w:lvl w:ilvl='0'><w:start w:val='1'/><w:numFmt w:val='decimal'/><w:lvlText w:val='%1.'/>"
        + "<w:pPr><w:ind w:left='1080' w:hanging='360'/></w:pPr></w:lvl></w:abstractNum>"
        + "<w:abstractNum w:abstractNumId='2'><w:lvl w:ilvl='0'><w:start w:val='1'/><w:numFmt w:val='decimal'/><w:lvlText w:val='%1.'/>"
        + "<w:legacy w:legacy='1' w:legacySpace='0' w:legacyIndent='0'/></w:lvl></w:abstractNum>"
        + "<w:abstractNum w:abstractNumId='3'><w:lvl w:ilvl='0'><w:start w:val='1'/><w:numFmt w:val='decimal'/><w:lvlText w:val='%1.'/>"
        + "<w:legacy w:legacy='1' w:legacySpace='0' w:legacyIndent='360'/></w:lvl></w:abstractNum>"
        + "<w:abstractNum w:abstractNumId='4'><w:numStyleLink w:val='Harvard'/></w:abstractNum>"
        + "<w:abstractNum w:abstractNumId='5'><w:styleLink w:val='Harvard'/><w:lvl w:ilvl='0'><w:start w:val='1'/><w:numFmt w:val='upperRoman'/>"
        + "<w:lvlText w:val='%1.'/><w:pPr><w:ind w:left='1440' w:hanging='720'/></w:pPr></w:lvl></w:abstractNum>"
        + "<w:num w:numId='1'><w:abstractNumId w:val='1'/></w:num><w:num w:numId='2'><w:abstractNumId w:val='2'/></w:num>"
        + "<w:abstractNum w:abstractNumId='6'><w:lvl w:ilvl='0'><w:start w:val='1'/><w:numFmt w:val='decimal'/><w:lvlText w:val='%1.'/>"
        + "<w:pPr><w:ind w:left='720' w:hanging='360'/></w:pPr></w:lvl></w:abstractNum>"
        + "<w:num w:numId='3'><w:abstractNumId w:val='3'/></w:num><w:num w:numId='4'><w:abstractNumId w:val='4'/></w:num>"
        + "<w:num w:numId='6'><w:abstractNumId w:val='6'/></w:num>"

    private func item(_ numId: Int, _ text: String, style: String = "ListParagraph", more: String = "", mark: String = "") -> String {
        "<w:p><w:pPr><w:pStyle w:val='\(style)'/><w:numPr><w:ilvl w:val='0'/><w:numId w:val='\(numId)'/></w:numPr>\(more)"
            + (mark.isEmpty ? "" : "<w:rPr>\(mark)</w:rPr>")
            + "</w:pPr><w:r><w:t>\(text)</w:t></w:r></w:p>"
    }

    func testUnstyledParagraphsHaveTheDefaultStyle() throws {
        let paragraph = try XCTUnwrap(Self.readDocx("<w:p><w:r><w:t>Plain</w:t></w:r></w:p>").sections[0].blocks.compactMap { $0 as? Paragraph }.first)
        XCTAssertEqual(paragraph.style.fontFamily, "Times New Roman", "the default style's font")
        XCTAssertTrue(paragraph.style.spaceAfter?.points == 0 && paragraph.style.alignment == .justify,
                      "the default style's spacing and alignment: \(String(describing: paragraph.style.spaceAfter)) \(String(describing: paragraph.style.alignment))")
        let rtf = try Self.writeRtf(Self.readDocx("<w:p><w:r><w:t>Plain</w:t></w:r></w:p>"))
        let plain = try XCTUnwrap(rtf.range(of: "Plain"))
        let start = try XCTUnwrap(rtf.range(of: "\\pard", options: .backwards, range: rtf.startIndex..<plain.lowerBound))
        XCTAssertTrue(rtf[start.lowerBound..<plain.lowerBound].contains("\\sa0"), "RTF: no space after")
    }

    func testReadsTheLevelsIndents() throws {
        let document = try Self.readDocx(item(1, "One") + item(2, "Two"))
        let own = try XCTUnwrap(document.numbering.first { $0.name == "Numbering1" }).levels[0]
        XCTAssertTrue(own.leftIndent?.points == 54 && own.firstLineIndent?.points == -18, "the level's own indent: \(String(describing: own.leftIndent)) \(String(describing: own.firstLineIndent))")
        let none = try XCTUnwrap(document.numbering.first { $0.name == "Numbering2" }).levels[0]
        XCTAssertTrue(none.leftIndent == nil && none.firstLineIndent == nil, "a level without w:ind sets none")
        XCTAssertEqual(none.suffix, .nothing, "Word 6's numbering without a legacy indent: nothing after the number")
    }

    func testListParagraphsKeepWordsIndent() throws {
        let items = Self.items(try Self.readDocx(item(1, "Level") + item(1, "Own", more: "<w:ind w:left='0'/>") + item(1, "First", more: "<w:ind w:firstLine='0'/>")))
        XCTAssertTrue(items[0].leftIndent == nil && items[0].firstLineIndent == nil, "the level's indent wins over the style's: \(String(describing: items[0].leftIndent)) \(String(describing: items[0].firstLineIndent))")
        XCTAssertTrue(items[1].leftIndent?.points == -54 && items[1].firstLineIndent == nil, "the paragraph's own wins, stated against the level's: \(String(describing: items[1].leftIndent)) \(String(describing: items[1].firstLineIndent))")
        XCTAssertTrue(items[2].leftIndent == nil && items[2].firstLineIndent?.points == 0, "an own first-line indent: \(String(describing: items[2].leftIndent)) \(String(describing: items[2].firstLineIndent))")
    }

    func testWritesTheIndentsToRtf() throws {
        let rtf = try Self.writeRtf(Self.readDocx(item(1, "Level") + item(1, "Own", more: "<w:ind w:left='0'/>")))
        XCTAssertNotNil(rtf.range(of: #"\{\\listlevel[^{}]*\{\\leveltext[^}]*\}\{\\levelnumbers[^}]*\}\\fi-360\\li1080\}"#, options: .regularExpression), "the level's indent in the list table")
        XCTAssertTrue(Self.paragraphOf(rtf, "Level").contains("\\li1080\\fi-360"), "the paragraph at the level: " + Self.paragraphOf(rtf, "Level"))
        XCTAssertTrue(Self.paragraphOf(rtf, "Own").contains("\\li0") && Self.paragraphOf(rtf, "Own").contains("\\fi-360"), "the paragraph's own: " + Self.paragraphOf(rtf, "Own"))
    }

    func testListParagraphsKeepTheirFormatting() throws {
        let item = Self.items(try Self.readDocx(self.item(1, "Spaced", more: "<w:spacing w:after='120'/><w:contextualSpacing w:val='0'/>")))[0]
        XCTAssertTrue(item.spaceAfter?.points == 6 && item.alignment == .justify && item.lineSpacing?.factor == 1,
                      "the paragraph's spacing and its style's alignment: \(String(describing: item.spaceAfter)) \(String(describing: item.alignment)) \(String(describing: item.lineSpacing))")
    }

    func testContextualSpacingIsLeftToTheList() throws {
        let item = Self.items(try Self.readDocx(self.item(1, "Close", more: "<w:spacing w:after='200'/>")))[0]
        XCTAssertTrue(item.spaceAfter == nil && item.spaceBefore == nil, "w:contextualSpacing: the list's own spacing: \(String(describing: item.spaceAfter))")
    }

    func testLegacyNumberingFollowsTheNumber() throws {
        let document = try Self.readDocx(item(2, "Formation", more: "<w:ind w:left='0'/>"))
        let item = Self.items(document)[0]
        XCTAssertTrue(item.leftIndent?.points == -36 && item.firstLineIndent?.points == 0, "no indent: \(String(describing: item.leftIndent)) \(String(describing: item.firstLineIndent))")
        let rtf = try Self.writeRtf(document)
        XCTAssertTrue(rtf.contains("\\levelfollow2"), "nothing follows the number")
        let paragraph = Self.paragraphOf(rtf, "Formation")
        XCTAssertTrue(paragraph.contains("\\li0") && paragraph.contains("\\fi0"), "a zero indent is stated: " + paragraph)
        XCTAssertTrue(paragraph.contains(" 1.}"), "the number text without a tab: " + paragraph)
    }

    func testLegacyIndentLeavesTheStylesHanging() throws {
        let document = try Self.readDocx(item(3, "Statute", style: "LawParagraph"))
        let level = try XCTUnwrap(document.numbering.first { $0.name == "Numbering3" }).levels[0]
        XCTAssertTrue(level.suffix == .tab && level.firstLineIndent == nil, "a legacy indent: a tab after the number, no indent of the level's")
        let paragraph = Self.paragraphOf(try Self.writeRtf(document), "Statute")
        XCTAssertTrue(paragraph.contains("\\li780") && paragraph.contains("\\fi-420"), "the style's hanging, as Word: " + paragraph)
    }

    func testFollowsTheListStyleLink() throws {
        let document = try Self.readDocx(item(4, "Roman"))
        let level = try XCTUnwrap(document.numbering.first { $0.name == "Numbering4" }).levels[0]
        XCTAssertTrue(level.format == .upperRoman && level.leftIndent?.points == 72 && level.firstLineIndent?.points == -36,
                      "the list style's level: \(level.format) \(String(describing: level.leftIndent)) \(String(describing: level.firstLineIndent))")
    }

    func testTheNumberHasTheMarksBold() throws {
        let document = try Self.readDocx(item(1, "Bold", mark: "<w:b/><w:sz w:val='20'/>"))
        XCTAssertEqual(Self.items(document)[0].markBold, true, "the mark is bold")
        // (the DOCX check runs before the RTF one, which waits for the RTF part)
        let body = try Self.part(document, "word/document.xml")
        let properties = try XCTUnwrap(body.range(of: "<w:pPr>").flatMap { open in body.range(of: "</w:pPr>").map { body[open.lowerBound..<$0.lowerBound] } })
        XCTAssertNotNil(properties.range(of: "<w:rPr>.*<w:b ?/>.*</w:rPr>", options: .regularExpression), "DOCX keeps the mark's bold: " + properties)
        let paragraph = Self.paragraphOf(try Self.writeRtf(document), "Bold")
        XCTAssertNotNil(paragraph.range(of: #"\{\\listtext\\pard\\plain[^ ]*\\fs20\\b 1\.\\tab\}"#, options: .regularExpression), "the number in the mark's size and bold: " + paragraph)
    }

    func testWritesTheIndentsToDocx() throws {
        let document = try Self.readDocx(item(1, "Level") + item(1, "Own", more: "<w:ind w:left='0'/>"))
        let numbering = try Self.part(document, "word/numbering.xml")
        XCTAssertNotNil(numbering.range(of: #"<w:ind w:left="1080" w:hanging="360" ?/>"#, options: .regularExpression), "the level's indent: " + numbering)
        let body = try Self.part(document, "word/document.xml")
        var own = String(body[..<body.range(of: "Own")!.lowerBound])
        own = String(own[own.range(of: "<w:p>", options: .backwards)!.lowerBound...])
        XCTAssertNotNil(own.range(of: #"<w:ind w:left="0" ?/>"#, options: .regularExpression), "the paragraph's whole indent: " + own)
        let back = Self.items(try DocxDocumentReader.read(Self.docx(document)).document)
        XCTAssertTrue(back[1].leftIndent?.points == -54 && back[0].leftIndent == nil, "read back: \(String(describing: back[1].leftIndent))")
    }

    func testReadsTheRtfIndentsBack() throws {
        let read = try Self.readRtf(Self.writeRtf(Self.readDocx(item(1, "Level") + item(1, "Own", more: "<w:ind w:left='0'/>"))))
        let level = read.numbering[0].levels[0]
        XCTAssertTrue(level.leftIndent?.points == 54 && level.firstLineIndent?.points == -18, "the level's indent: \(String(describing: level.leftIndent)) \(String(describing: level.firstLineIndent))")
        let items = Self.items(read)
        XCTAssertTrue(items[0].leftIndent == nil && items[0].firstLineIndent == nil && items[1].leftIndent?.points == -54,
                      "the paragraphs against the level: \(String(describing: items[0].leftIndent)) \(String(describing: items[0].firstLineIndent)) \(String(describing: items[1].leftIndent))")
    }

    func testReadsWordsLegacyRtf() throws {
        // As Word writes Word 6's numbering: \levelold with its space and indent, the paragraph's own indent.
        let read = try Self.readRtf(#"{\rtf1\ansi{\*\listtable{\list\listtemplateid1\listsimple{\listlevel\levelnfc0\levelfollow0\levelstartat1\levelold\levelspace0\levelindent0"#
            + #"{\leveltext\'02\'00.;}{\levelnumbers\'01;}}\listid7}}{\*\listoverridetable{\listoverride\listid7\listoverridecount0\ls1}}"#
            + #"\pard\li0\ls1 Formation\par}"#)
        let level = read.numbering[0].levels[0]
        XCTAssertTrue(level.suffix == .nothing && level.leftIndent == nil, "nothing after the number: \(level.suffix) \(String(describing: level.leftIndent))")
        let item = Self.items(read)[0]
        XCTAssertTrue(item.leftIndent?.points == -36 && item.firstLineIndent?.points == 0, "the paragraph at 0: \(String(describing: item.leftIndent)) \(String(describing: item.firstLineIndent))")
    }

    func testOdtStatesWholeIndents() throws {
        let document = try Self.readDocx(item(1, "Level") + item(1, "Own", more: "<w:ind w:left='0'/>"))
        var package: [UInt8] = []
        try OdtDocumentWriter.write(document, to: &package)
        let zip = try ZipReader(package)
        let xml = try ["content.xml", "styles.xml"].map { String(decoding: try zip.read($0) ?? [], as: UTF8.self) }.joined()
        XCTAssertNotNil(xml.range(of: #"<style:list-level-label-alignment [^>]*fo:text-indent="-18pt" fo:margin-left="54pt""#, options: .regularExpression), "the level's indent")
        XCTAssertTrue(xml.contains("fo:margin-left=\"0pt\""), "the paragraph's whole indent")
        let items = Self.items(try OdtDocumentReader.read(package).document)
        XCTAssertTrue(items[0].leftIndent == nil && items[1].leftIndent?.points == -54, "read back against the level: \(String(describing: items[0].leftIndent)) \(String(describing: items[1].leftIndent))")
    }

    func testWritesAPdf() throws {
        // The PDF draws each item's number before its text: nothing follows the legacy number, Harvard's is upper Roman.
        let document = try Self.readDocx(item(2, "Formation", more: "<w:ind w:left='0'/>") + item(1, "Level") + item(4, "Harvard"))
        var pdf: [UInt8] = []
        try PdfDocumentWriter.write(document, to: &pdf)
        ListLabelChecks.requireInOrder(ListLabelChecks.pdfText(pdf), ["1.", "Formation", "1.", "Level", "I.", "Harvard"], "the PDF")
    }

    // MARK: - Helpers (used by the other checks of PR #3 as well)

    static func items(_ document: PortableDocument) -> [ParagraphStyle] {
        document.sections.flatMap(\.blocks).compactMap { $0 as? ListBlock }
            .flatMap(\.items).compactMap { item in item.blocks.compactMap { $0 as? Paragraph }.first?.style }
    }

    /// The RTF of the paragraph that holds `text`, from its \pard to the text.
    static func paragraphOf(_ rtf: String, _ text: String) -> String {
        // (a paragraph starts on a line of its own; the \pard of its \listtext does not)
        guard let at = rtf.range(of: text),
              let start = rtf.range(of: "\n\\pard\\plain", options: .backwards, range: rtf.startIndex..<at.lowerBound) else { return "" }
        return String(rtf[rtf.index(after: start.lowerBound)..<at.lowerBound])
    }

    static func latin1(_ bytes: [UInt8]) -> String { String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) })) }

    static func writeRtf(_ document: PortableDocument) throws -> String {
        var output: [UInt8] = []
        _ = try RtfDocumentWriter.write(document, to: &output)
        return latin1(output)
    }

    static func readRtf(_ rtf: String) throws -> PortableDocument {
        try RtfDocumentReader.read(rtf.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }).document
    }

    /// The document written to DOCX by the writer itself (without the source package it would copy from), a valid package.
    static func docx(_ document: PortableDocument) throws -> [UInt8] {
        let fresh = try PortableDocument(
            document.metadata, sections: document.sections, defaults: document.defaults, styles: document.styles,
            characterStyles: document.characterStyles, numbering: document.numbering)
        var package: [UInt8] = []
        try DocxDocumentWriter.write(fresh, to: &package)
        let errors = CorpusDocxValidator.validate(package)
        XCTAssertTrue(errors.isEmpty, "valid package: " + errors.joined(separator: " | "))
        return package
    }

    static func entry(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(package).read(name)), as: UTF8.self)
    }

    static func part(_ document: PortableDocument, _ name: String) throws -> String { try entry(docx(document), name) }

    /// A zip package of the given parts.
    static func package(_ parts: [(String, String)]) throws -> [UInt8] {
        let zip = ZipWriter()
        for (name, xml) in parts { try zip.add(name, Array(xml.utf8)) }
        return zip.finalize()
    }

    /// A DOCX of `body` with this suite's styles (and `moreStyles`) and numbering, read.
    static func readDocx(_ body: String, _ moreStyles: String = "") throws -> PortableDocument {
        let w = "xmlns:w='http://schemas.openxmlformats.org/wordprocessingml/2006/main'"
        let package = try package([
            ("[Content_Types].xml", "<Types xmlns='http://schemas.openxmlformats.org/package/2006/content-types'>"
                + "<Default Extension='rels' ContentType='application/vnd.openxmlformats-package.relationships+xml'/>"
                + "<Default Extension='xml' ContentType='application/xml'/>"
                + "<Override PartName='/word/document.xml' ContentType='application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml'/>"
                + "<Override PartName='/word/styles.xml' ContentType='application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml'/>"
                + "<Override PartName='/word/numbering.xml' ContentType='application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml'/>"
                + "</Types>"),
            ("_rels/.rels", "<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'>"
                + "<Relationship Id='rId1' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument' Target='word/document.xml'/></Relationships>"),
            ("word/_rels/document.xml.rels", "<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'>"
                + "<Relationship Id='rId1' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles' Target='styles.xml'/>"
                + "<Relationship Id='rId2' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering' Target='numbering.xml'/>"
                + "</Relationships>"),
            ("word/styles.xml", "<w:styles \(w)>\(styles)\(moreStyles)</w:styles>"),
            ("word/numbering.xml", "<w:numbering \(w)>\(numbering)</w:numbering>"),
            ("word/document.xml", "<w:document \(w)><w:body>\(body)</w:body></w:document>"),
        ])
        return try DocxDocumentReader.read(package).document
    }
}
