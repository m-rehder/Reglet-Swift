import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx
@testable import RegletRtf

/// A Word table of contents copied to RTF (port of the .NET `TocCopyChecks`): the TOC field Word writes opens in the
/// first entry and closes in the last, so the reader keeps every entry (the first included) with its page number; the
/// RTF writer puts the entries inside the field's result, and a link to a bookmark carries an empty data field, without
/// which Word rebuilds the link while it reads the file and every page number shows 1. The entries keep the Hyperlink
/// character style by name (Word does not show it in a table of contents, but does show the same formatting given
/// directly), the paragraph where the field closes states its formatting again, and the spacing between paragraphs keeps
/// the source's rule (`w:doNotUseHTMLParagraphAutoSpacing`, RTF `\htmautsp`).
final class TocCopyChecks: XCTestCase {
    private static func entry(_ bookmark: String, _ text: String, _ page: String) -> String {
        "<w:hyperlink w:anchor='\(bookmark)' w:history='1'><w:r><w:rPr><w:rStyle w:val='Hyperlink'/></w:rPr><w:t>\(text)</w:t></w:r><w:r><w:tab/></w:r>"
            + "<w:r><w:fldChar w:fldCharType='begin'/></w:r><w:r><w:instrText xml:space='preserve'> PAGEREF \(bookmark) \\h </w:instrText></w:r>"
            + "<w:r><w:fldChar w:fldCharType='separate'/></w:r><w:r><w:t>\(page)</w:t></w:r><w:r><w:fldChar w:fldCharType='end'/></w:r></w:hyperlink>"
    }

    private static let tocBody =
        "<w:p><w:pPr><w:pStyle w:val='TOC1'/></w:pPr>"
        + "<w:r><w:fldChar w:fldCharType='begin'/></w:r><w:r><w:instrText xml:space='preserve'> TOC \\o \"1-2\" \\h \\z \\u </w:instrText></w:r><w:r><w:fldChar w:fldCharType='separate'/></w:r>"
        + entry("_Toc1", "Intro", "3") + "</w:p>"
        + "<w:p><w:pPr><w:pStyle w:val='TOC2'/></w:pPr>" + entry("_Toc2", "Detail", "4") + "</w:p>"
        + "<w:p><w:r><w:fldChar w:fldCharType='end'/></w:r></w:p>"
        + "<w:p><w:pPr><w:pStyle w:val='Heading1'/></w:pPr><w:bookmarkStart w:id='1' w:name='_Toc1'/><w:r><w:t>Intro</w:t></w:r><w:bookmarkEnd w:id='1'/></w:p>"
        + "<w:p><w:pPr><w:pStyle w:val='Heading2'/></w:pPr><w:bookmarkStart w:id='2' w:name='_Toc2'/><w:r><w:t>Detail</w:t></w:r><w:bookmarkEnd w:id='2'/></w:p>"
        + "<w:p><w:r><w:t>Body text</w:t></w:r></w:p>"

    // As Word writes it when the document has no paragraph after the table of contents: the field ends in the last
    // entry, here an indented one.
    private static let endInLastEntry =
        "<w:p><w:pPr><w:pStyle w:val='TOC1'/></w:pPr>"
        + "<w:r><w:fldChar w:fldCharType='begin'/></w:r><w:r><w:instrText xml:space='preserve'> TOC \\o \"1-2\" \\h \\z \\u </w:instrText></w:r><w:r><w:fldChar w:fldCharType='separate'/></w:r>"
        + entry("_Toc1", "Intro", "3") + "</w:p>"
        + "<w:p><w:pPr><w:pStyle w:val='TOC2'/><w:ind w:left='440'/></w:pPr>" + entry("_Toc2", "Detail", "4") + "<w:r><w:fldChar w:fldCharType='end'/></w:r></w:p>"
        + "<w:p><w:pPr><w:pStyle w:val='Heading1'/></w:pPr><w:bookmarkStart w:id='1' w:name='_Toc1'/><w:r><w:t>Intro</w:t></w:r><w:bookmarkEnd w:id='1'/></w:p>"
        + "<w:p><w:pPr><w:pStyle w:val='Heading2'/></w:pPr><w:bookmarkStart w:id='2' w:name='_Toc2'/><w:r><w:t>Detail</w:t></w:r><w:bookmarkEnd w:id='2'/></w:p>"

    private static let addsSpacing = "<w:compat><w:doNotUseHTMLParagraphAutoSpacing/><w:compatSetting w:name='compatibilityMode' w:uri='http://schemas.microsoft.com/office/word' w:val='15'/></w:compat>"

    func testReadsATableOfContentsOverParagraphs() throws {
        let blocks = try Self.readDocx(Self.tocBody).sections[0].blocks
        let tocs = blocks.compactMap { $0 as? TableOfContents }
        XCTAssertEqual(tocs.count, 1)
        let toc = try XCTUnwrap(tocs.first)
        XCTAssertEqual(toc.maxLevel, 2, "levels")
        let entries = try XCTUnwrap(toc.entries)
        XCTAssertEqual(entries.count, 2, "both entries, the first included")
        let pages = try entries.map { entry in
            try XCTUnwrap(entry.inlines.compactMap { $0 as? Hyperlink }.first?.inlines.compactMap { $0 as? PageRefField }.first)
        }
        XCTAssertTrue(pages[0].bookmarkName == "_Toc1" && pages[0].result == "3" && pages[1].result == "4",
                      "page references keep their numbers: \(pages[0].bookmarkName) \(String(describing: pages[0].result)) \(String(describing: pages[1].result))")
        XCTAssertTrue(Self.text(entries[0]).hasPrefix("Intro"), "the first entry's text: " + Self.text(entries[0]))
        XCTAssertTrue(blocks.contains { ($0 as? Paragraph).map(Self.text) == "Body text" }, "the text after the table of contents is still read")
    }

    /// A field end written straight into the paragraph (not in a run, as no Word writes it) is read, not thrown on.
    func testReadsAnEndOutsideARun() throws {
        let body = Self.tocBody.replacingOccurrences(of: "<w:p><w:r><w:fldChar w:fldCharType='end'/></w:r></w:p>", with: "<w:p><w:fldChar w:fldCharType='end'/></w:p>")
        let blocks = try Self.readDocx(body).sections[0].blocks
        XCTAssertTrue(blocks.contains { ($0 as? Paragraph).map(Self.text) == "Body text" }, "the text after the table of contents is read")
    }

    func testKeepsTheRestOfAnUnfinishedField() throws {
        // A TOC field that never ends is not a table of contents: its paragraphs are read as they are.
        let body = Self.tocBody.replacingOccurrences(of: "<w:p><w:r><w:fldChar w:fldCharType='end'/></w:r></w:p>", with: "")
        let blocks = try Self.readDocx(body).sections[0].blocks
        XCTAssertFalse(blocks.contains { $0 is TableOfContents }, "no table of contents from an unfinished field")
        XCTAssertTrue(blocks.contains { ($0 as? Paragraph).map(Self.text) == "Body text" }, "nothing is lost after an unfinished field")
    }

    func testReadsManyUnfinishedFieldsInLinearTime() throws {
        // Each paragraph opens a TOC field that never ends (a hostile file): finding where tables of contents end must
        // not scan forward from every one of them (32,000 took 27 s before).
        let open = "<w:p><w:r><w:fldChar w:fldCharType='begin'/></w:r><w:r><w:instrText xml:space='preserve'> TOC \\o </w:instrText></w:r>"
            + "<w:r><w:fldChar w:fldCharType='separate'/></w:r><w:r><w:t>x</w:t></w:r></w:p>"
        let body = String(repeating: open, count: 32_000)
        let started = Date()
        let blocks = try Self.readDocx(body).sections[0].blocks
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertTrue(!blocks.contains { $0 is TableOfContents } && blocks.filter { $0 is Paragraph }.count == 32_000,
                      "the unfinished fields' paragraphs as they are: \(blocks.count)")
        // Linear: 8,000, 16,000 and 32,000 fields take 0.7, 1.4 and 2.8 s on a Mac in a debug build, a shared macOS CI
        // runner about twice that; scanning forward from every field would take far longer.
        XCTAssertLessThan(elapsed, 20, "read in linear time: \(elapsed) s")
    }

    func testWritesRtfEntriesInsideTheField() throws {
        let rtf = try ListIndentChecks.writeRtf(Self.readDocx(Self.tocBody))
        let toc = rtf.range(of: #"{\field{\*\fldinst TOC \\o"#)
        let first = try XCTUnwrap(rtf.range(of: "Intro"))
        XCTAssertTrue(toc != nil && first.lowerBound > toc!.lowerBound, "the TOC field opens before the first entry")
        let link = rtf.range(of: #"HYPERLINK \\l "_Toc1""#)
        XCTAssertTrue(link.map { rtf[$0.lowerBound...].hasPrefix(#"HYPERLINK \\l "_Toc1"{\*\datafield }"#) } == true,
                      "a bookmark link carries an empty data field: " + (link.map { String(rtf[$0.lowerBound...].prefix(60)) } ?? "no link"))
        let detail = try XCTUnwrap(rtf.range(of: "Detail"))
        let heading = rtf.range(of: "Intro", range: detail.upperBound..<rtf.endIndex)
        XCTAssertTrue(detail.lowerBound > first.lowerBound && heading != nil, "the entries come before the headings")
    }

    func testNamesTheHyperlinkStyle() throws {
        let rtf = try ListIndentChecks.writeRtf(Self.readDocx(Self.tocBody))
        let expression = try NSRegularExpression(pattern: #"\{\\\*\\cs(\d+)\\additive[^{}]*\\ul[^{}]* Hyperlink;\}"#)
        let definition = try XCTUnwrap(expression.firstMatch(in: rtf, range: NSRange(rtf.startIndex..., in: rtf)),
                                       "the stylesheet defines the Hyperlink character style")
        let number = String(rtf[Range(definition.range(at: 1), in: rtf)!])
        let entry = try XCTUnwrap(rtf.range(of: "Intro"))
        let run = try XCTUnwrap(rtf.range(of: #"{\plain"#, options: .backwards, range: rtf.startIndex..<entry.lowerBound))
        XCTAssertTrue(rtf[run.lowerBound..<entry.lowerBound].contains("\\cs" + number + "\\"),
                      "the entry's run names the style: " + rtf[run.lowerBound..<entry.lowerBound])
    }

    func testRestatesTheParagraphWhereTheFieldCloses() throws {
        let rtf = try ListIndentChecks.writeRtf(Self.readDocx(Self.endInLastEntry))
        let detail = try XCTUnwrap(rtf.range(of: "Detail"))
        let mark = try XCTUnwrap(rtf.range(of: "\\par\n", range: detail.lowerBound..<rtf.endIndex))
        let tail = String(rtf[detail.lowerBound..<mark.lowerBound])
        let close = tail.range(of: #"}}\pard\plain"#)
        XCTAssertTrue(close.flatMap { tail.range(of: "\\li440", range: $0.upperBound..<tail.endIndex) } != nil,
                      "after the field closes the last entry states its indent again: " + tail)
    }

    func testKeepsTheParagraphSpacingRule() throws {
        let larger = try Self.readDocx(Self.tocBody)
        let adds = try Self.readDocx(Self.tocBody, settings: Self.addsSpacing)
        // (the DOCX checks run before the RTF ones, which wait for the RTF part)
        XCTAssertFalse(larger.defaults.addParagraphSpacing, "a DOCX without the setting: the larger space")
        XCTAssertTrue(adds.defaults.addParagraphSpacing, "a DOCX with w:doNotUseHTMLParagraphAutoSpacing: the spaces add up")
        XCTAssertTrue(try Self.settings(adds).contains("doNotUseHTMLParagraphAutoSpacing"), "a rewrite keeps the setting")
        let changed = adds.with(defaults: adds.defaults.with(addParagraphSpacing: false))
        XCTAssertFalse(try Self.settings(changed).contains("doNotUseHTMLParagraphAutoSpacing"), "a rewrite with the rule changed drops it")
        XCTAssertTrue(try ListIndentChecks.writeRtf(larger).contains("\\htmautsp"), "a DOCX without the setting: \\htmautsp")
        XCTAssertFalse(try ListIndentChecks.writeRtf(adds).contains("\\htmautsp"), "a DOCX with the setting: no \\htmautsp")
    }

    func testReadsTheRtfParagraphSpacingRule() throws {
        XCTAssertFalse(try ListIndentChecks.readRtf(#"{\rtf1\ansi\htmautsp\pard Text\par}"#).defaults.addParagraphSpacing, "\\htmautsp: the larger space")
        XCTAssertTrue(try ListIndentChecks.readRtf(#"{\rtf1\ansi\pard Text\par}"#).defaults.addParagraphSpacing, "without \\htmautsp the spaces add up, as in Word")
    }

    func testWritesTheParagraphSpacingRuleToDocx() throws {
        let built = try PortableDocument(DocumentMetadata(), Section(Paragraph(inlines: [TextRun(text: "Text")])))
        XCTAssertFalse(try Self.settings(built).contains("doNotUseHTMLParagraphAutoSpacing"), "by default no setting (the larger space)")
        let adds = built.with(defaults: built.defaults.with(addParagraphSpacing: true))
        let settings = try Self.settings(adds)
        XCTAssertNotNil(settings.range(of: "<w:compat><w:doNotUseHTMLParagraphAutoSpacing ?/>", options: .regularExpression), "the setting, first in w:compat: " + settings)
    }

    func testReadsTheRtfEntriesBack() throws {
        let read = try ListIndentChecks.readRtf(ListIndentChecks.writeRtf(Self.readDocx(Self.tocBody)))
        let blocks = read.sections.flatMap(\.blocks)
        let tocs = blocks.compactMap { $0 as? TableOfContents }
        let toc = try XCTUnwrap(tocs.count == 1 ? tocs[0] : nil,
                                "the RTF reads back a table of contents: " + blocks.map { String(describing: type(of: $0)) }.joined(separator: ", "))
        let entries = toc.entries ?? []
        XCTAssertTrue(entries.count == 2 && Self.text(entries[0]).hasPrefix("Intro") && Self.text(entries[1]).hasPrefix("Detail"),
                      "its entries: " + entries.map(Self.text).joined(separator: " | "))
        let pages = entries.flatMap { Self.flatten($0.inlines) }.compactMap { $0 as? PageRefField }
        XCTAssertTrue(pages.count == 2 && pages[0].result == "3" && pages[1].result == "4",
                      "the entries' page numbers survive the round trip: " + pages.map { $0.result ?? "nil" }.joined(separator: ","))
        XCTAssertTrue(blocks.compactMap { $0 as? Paragraph }.allSatisfy { !Self.flatten($0.inlines).contains { $0 is PageRefField } }, "no entry is left outside it")
    }

    // MARK: - Helpers

    private static func flatten(_ inlines: [Inline]) -> [Inline] {
        inlines.flatMap { inline -> [Inline] in
            if let link = inline as? Hyperlink { return [inline] + flatten(link.inlines) }
            return [inline]
        }
    }

    private static func text(_ paragraph: Paragraph) -> String {
        flatten(paragraph.inlines).compactMap { ($0 as? TextRun)?.text }.joined()
    }

    /// The settings part of the document written to DOCX (a valid package).
    private static func settings(_ document: PortableDocument) throws -> String {
        var package: [UInt8] = []
        try DocxDocumentWriter.write(document, to: &package)
        let errors = CorpusDocxValidator.validate(package)
        XCTAssertTrue(errors.isEmpty, "valid package: " + errors.joined(separator: " | "))
        return try ListIndentChecks.entry(package, "word/settings.xml")
    }

    private static func readDocx(_ body: String, settings: String? = nil) throws -> PortableDocument {
        var parts: [(String, String)] = [
            ("[Content_Types].xml", "<Types xmlns='http://schemas.openxmlformats.org/package/2006/content-types'>"
                + "<Default Extension='rels' ContentType='application/vnd.openxmlformats-package.relationships+xml'/>"
                + "<Default Extension='xml' ContentType='application/xml'/>"
                + "<Override PartName='/word/document.xml' ContentType='application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml'/>"
                + "<Override PartName='/word/styles.xml' ContentType='application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml'/>"
                + (settings == nil ? "" : "<Override PartName='/word/settings.xml' ContentType='application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml'/>")
                + "</Types>"),
            ("_rels/.rels", "<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'>"
                + "<Relationship Id='rId1' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument' Target='word/document.xml'/></Relationships>"),
            ("word/_rels/document.xml.rels", "<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'>"
                + "<Relationship Id='rId1' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles' Target='styles.xml'/>"
                + (settings == nil ? "" : "<Relationship Id='rId2' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings' Target='settings.xml'/>")
                + "</Relationships>"),
            ("word/styles.xml", "<w:styles xmlns:w='http://schemas.openxmlformats.org/wordprocessingml/2006/main'>"
                + "<w:style w:type='character' w:styleId='Hyperlink'><w:name w:val='Hyperlink'/><w:rPr><w:color w:val='0000FF'/><w:u w:val='single'/></w:rPr></w:style></w:styles>"),
        ]
        if let settings {
            parts.append(("word/settings.xml", "<w:settings xmlns:w='http://schemas.openxmlformats.org/wordprocessingml/2006/main'>" + settings + "</w:settings>"))
        }
        parts.append(("word/document.xml", "<w:document xmlns:w='http://schemas.openxmlformats.org/wordprocessingml/2006/main'><w:body>" + body + "</w:body></w:document>"))
        return try DocxDocumentReader.read(ListIndentChecks.package(parts)).document
    }
}
