import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx
@testable import RegletMarkdown
@testable import RegletRtf
@testable import RegletXml

/// Import fixes (port of the .NET `ImportFixChecks`): RTF paragraph styles stay named styles, an explicit empty tab list
/// writes no empty w:tabs, and a list item that only holds a nested list (as Word writes deeper ODT levels) writes no
/// empty numbered paragraph.
final class ImportFixChecks: XCTestCase {
    static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

    private static let styledRtf =
        #"{\rtf1\ansi\deff0{\fonttbl{\f0 Calibri;}{\f1 Cambria;}}"#
        + #"{\stylesheet{\s0\f0\fs22 Normal;}{\s1\sb240\sa60\keepn\outlinelevel0\b\f1\fs28 heading 1;}{\s2\qj\li360\f0\fs22 Body Text 2;}}"#
        + #"\pard\plain\s1\sb240\sa60\keepn\outlinelevel0\b\f1\fs28 Title {\b0 plain}\par"#
        + #"\pard\plain\s2\qj\li360\f0\fs22 Body\par"#
        + #"\pard\plain\s2\qc\li360\f0\fs22 Centred\par"#
        + #"\pard\plain\f0\fs22 Plain\par}"#

    func testKeepsRtfParagraphStyles() throws {
        let document = try ListIndentChecks.readRtf(Self.styledRtf)
        let blocks = document.sections[0].blocks

        let headings = blocks.compactMap { $0 as? Heading }
        XCTAssertEqual(headings.count, 1)
        let heading = try XCTUnwrap(headings.first)
        XCTAssertEqual(heading.style.styleName, "Heading1", "the heading names its style")
        XCTAssertTrue(heading.style.spaceBefore == nil && heading.style.keepWithNext == nil, "the heading carries no formatting of its style")
        let runs = heading.inlines.compactMap { $0 as? TextRun }
        XCTAssertTrue(runs[0].bold == nil && runs[0].fontSize == nil && runs[0].fontFamily == nil, "a run as its style states nothing")
        XCTAssertEqual(runs.first { $0.text == "plain" }?.bold, false, "not bold in a bold heading is said")

        let paragraphs = blocks.compactMap { $0 as? Paragraph }
        XCTAssertEqual(paragraphs[0].style.styleName, "BodyText2", "Body Text 2 becomes BodyText2")
        XCTAssertTrue(paragraphs[0].style.alignment == nil && paragraphs[0].style.leftIndent == nil, "the style's alignment and indent are not repeated")
        XCTAssertTrue(paragraphs[1].style.styleName == "BodyText2" && paragraphs[1].style.alignment == .center, "what differs from the style is kept")
        XCTAssertNil(paragraphs[2].style.styleName, "Normal names no style")

        let styles = Dictionary(document.styles.map { ($0.styleName!, $0) }, uniquingKeysWith: { first, _ in first })
        XCTAssertTrue(styles.count == 2 && styles["Normal"] == nil, "the style sheet's styles but Normal: " + styles.keys.sorted().joined(separator: ", "))
        let headingStyle = try XCTUnwrap(styles["Heading1"])
        XCTAssertTrue(headingStyle.bold == true && headingStyle.fontSize?.points == 14 && headingStyle.fontFamily == "Cambria", "the heading style's run formatting")
        XCTAssertTrue(headingStyle.spaceBefore?.points == 12 && headingStyle.keepWithNext == true, "the heading style's paragraph formatting")
        XCTAssertTrue(styles["BodyText2"]?.alignment == .justify && styles["BodyText2"]?.leftIndent?.points == 18, "the body style's formatting")
    }

    func testKeepsRtfStylesInDocx() throws {
        let body = try Self.documentXml(ListIndentChecks.readRtf(Self.styledRtf))
        let paragraphs = body.descendants(Self.w, "p")
        let title = try XCTUnwrap(paragraphs.first { Self.text($0).hasPrefix("Title") })
        XCTAssertEqual(Self.styleOf(title), "Heading1", "the DOCX heading has pStyle Heading1")
        XCTAssertNil(title.descendants(Self.w, "r").first?.firstElement(Self.w, "rPr")?.firstElement(Self.w, "b"), "the heading's text is bold through its style, not directly")
        XCTAssertEqual(paragraphs.first { Self.text($0) == "Body" }.flatMap(Self.styleOf), "BodyText2", "the body paragraph has pStyle BodyText2")
    }

    /// A paragraph or run that turns off what its style turns on says so, rather than inheriting the style's.
    func testTurnsOffWhatTheStyleTurnsOn() throws {
        let document = try ListIndentChecks.readRtf(#"{\rtf1\ansi\deff0{\fonttbl{\f0 Calibri;}}"#
            + #"{\stylesheet{\s0\f0\fs22 Normal;}{\s2\nowidctlpar\tx720\brdrb\brdrs\brdrw10\super\expndtw20\charscalex80\up4 Body Text 2;}}"#
            + #"\pard\plain\s2\widctlpar\f0\fs22 {\nosupersub\expndtw0\charscalex100\up0 plain}\par}"#)
        let paragraph = try XCTUnwrap(document.sections[0].blocks.compactMap { $0 as? Paragraph }.first)
        XCTAssertEqual(paragraph.style.styleName, "BodyText2", "the paragraph names its style")
        XCTAssertEqual(paragraph.style.widowControl, true, "widow control on against a style without")
        XCTAssertEqual(paragraph.style.tabStops?.count, 0, "no tabs against a style with tabs")
        XCTAssertEqual(paragraph.style.borders, ParagraphBorders.none, "no borders against a style with borders")
        let run = try XCTUnwrap(paragraph.inlines.compactMap { $0 as? TextRun }.first)
        XCTAssertTrue(run.baseline == .normal && run.characterSpacing?.points == 0 && run.horizontalScaling == 100 && run.position?.points == 0,
                      "the run turns off the style's superscript, spacing, scaling and position")
    }

    func testKeepsACustomHeadingStyle() throws {
        // A heading made by a custom style: the outline level is the style's, the runs state nothing of their own.
        let document = try ListIndentChecks.readRtf(#"{\rtf1\ansi\deff0{\fonttbl{\f0 Calibri;}}"#
            + #"{\stylesheet{\s0\f0\fs22 Normal;}{\s15\outlinelevel0\i\f0\fs40 Chapter Title;}}"#
            + #"\pard\plain\s15\outlinelevel0\i\f0\fs40 Beginnings\par\pard\plain\f0\fs22 Text\par}"#)
        let headings = document.sections[0].blocks.compactMap { $0 as? Heading }
        XCTAssertEqual(headings.count, 1)
        let heading = try XCTUnwrap(headings.first)
        XCTAssertEqual(heading.level, .level1, "the outline level makes a first-level heading")
        XCTAssertEqual(heading.style.styleName, "ChapterTitle", "the heading keeps its own style")
        let runs = heading.inlines.compactMap { $0 as? TextRun }
        XCTAssertTrue(runs.count == 1 && runs[0].italic == nil && runs[0].fontSize == nil, "the run states nothing of its style")
        let style = try XCTUnwrap(document.styles.first { $0.styleName == "ChapterTitle" })
        XCTAssertTrue(style.italic == true && style.fontSize?.points == 20, "the style is italic, 20 pt")

        let title = try XCTUnwrap(Self.documentXml(document).descendants(Self.w, "p").first)
        XCTAssertEqual(Self.styleOf(title), "ChapterTitle", "the DOCX heading has pStyle ChapterTitle")
    }

    func testWritesNoEmptyTabs() throws {
        let paragraph = Paragraph(TextRun(text: "No tabs"), style: try ParagraphStyle(tabStops: []))
        let body = try Self.documentXml(PortableDocument(DocumentMetadata(), Section(paragraph)))
        XCTAssertTrue(body.descendants(Self.w, "tabs").isEmpty, "an empty tab list with nothing to clear writes no w:tabs")
    }

    func testClearsTabsOfTheNamedStyle() throws {
        let tabbed = try ParagraphStyle(styleName: "Tabbed", tabStops: [TabStop(position: Length(points: 72), alignment: .left, leader: .none)])
        let paragraph = Paragraph(TextRun(text: "Cleared"), style: try ParagraphStyle(styleName: "Tabbed", tabStops: []))
        let body = try Self.documentXml(PortableDocument(DocumentMetadata(), sections: [Section(paragraph)], styles: [tabbed]))
        let paragraphs = body.descendants(Self.w, "p")
        XCTAssertEqual(paragraphs.count, 1)
        let tabs = paragraphs.first?.descendants(Self.w, "tabs") ?? []
        XCTAssertEqual(tabs.count, 1, "an empty tab list clears the named style's stops")
        let tab = try XCTUnwrap(tabs.first?.elements(Self.w, "tab"))
        XCTAssertTrue(tab.count == 1 && tab[0].attribute(Self.w, "val") == "clear" && tab[0].attribute(Self.w, "pos") == "1440", "w:tab val=clear at 1440")
    }

    func testWritesNoEmptyItemBeforeANestedList() throws {
        let definition = try NumberingDefinition(name: "Nested", levels: [
            NumberingLevel(kind: .number),
            NumberingLevel(kind: .number, format: .lowerLetter),
        ])
        let inner = try ListBlock(numberingName: "Nested", items: [ListItem(Paragraph(TextRun(text: "Inner")))])
        let outer = try ListBlock(numberingName: "Nested", items: [ListItem(Paragraph(TextRun(text: "First"))), ListItem(inner), ListItem(Paragraph(TextRun(text: "Second")))])
        let document = try PortableDocument(DocumentMetadata(), sections: [Section(outer)], numbering: [definition])
        let body = try Self.documentXml(document)
        let numbered = body.descendants(Self.w, "p").filter { !$0.descendants(Self.w, "numPr").isEmpty }.map(Self.text)
        XCTAssertEqual(numbered, ["First", "Inner", "Second"], "only the items with text are numbered")

        // RTF too: no empty numbered paragraph, so the item after the nested list is 2.
        var rtf: [UInt8] = []
        _ = try RtfDocumentWriter.write(document, to: &rtf)
        let read = try RtfDocumentReader.read(rtf).document
        var text: [UInt8] = []
        try TextDocumentWriter.write(read, to: &text)
        let lines = String(decoding: text, as: UTF8.self).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        XCTAssertEqual(lines, ["1.\tFirst", "a.\tInner", "2.\tSecond"], "RTF numbers")
    }

    func testReadsWordOdtNestedLists() throws {
        // Word writes a level 3 item so: each outer level is a list item holding only the next list.
        let odtBody =
            "<text:list text:style-name='L1'><text:list-item><text:p>One</text:p></text:list-item>"
            + "<text:list-item><text:list><text:list-item><text:list><text:list-item><text:p>Deep</text:p></text:list-item>"
            + "</text:list></text:list-item></text:list></text:list-item>"
            + "<text:list-item><text:p>Two</text:p></text:list-item></text:list>"
        let body = try Self.documentXml(Self.readOdt(odtBody))
        let numbered = body.descendants(Self.w, "p").filter { !$0.descendants(Self.w, "numPr").isEmpty }
        XCTAssertEqual(numbered.map(Self.text), ["One", "Deep", "Two"], "no empty numbered paragraphs")
        let levels = numbered.map { $0.descendants(Self.w, "ilvl").first?.attribute(Self.w, "val") }
        XCTAssertEqual(levels, ["0", "2", "0"], "Deep sits at level 3")
    }

    func testKeepsLevelsOfAListStartingDeeper() throws {
        // The list opens at level 2 (Word does so under an unnumbered heading): two level 3 items stay side by side.
        let rtf = #"{\rtf1\ansi{\*\listtable{\list{\listlevel\levelnfc0{\leveltext\'02\'00.;}}{\listlevel\levelnfc4{\leveltext\'02\'01.;}}"#
            + #"{\listlevel\levelnfc2{\leveltext\'02\'02.;}}\listid1}}{\*\listoverridetable{\listoverride\listid1\ls1}}"#
            + #"\pard\ls1\ilvl1 Bee\par\pard\ls1\ilvl2 First\par\pard\ls1\ilvl2 Second\par\pard\ls1\ilvl1 Sea\par}"#
        let document = try ListIndentChecks.readRtf(rtf)
        let body = try Self.documentXml(document)
        let numbered = body.descendants(Self.w, "p").filter { !$0.descendants(Self.w, "numPr").isEmpty }
        let levels = numbered.map { Self.text($0) + ":" + ($0.descendants(Self.w, "ilvl").first?.attribute(Self.w, "val") ?? "") }
        XCTAssertEqual(levels, ["Bee:1", "First:2", "Second:2", "Sea:1"], "each item at its own level")
        var text: [UInt8] = []
        try TextDocumentWriter.write(document, to: &text)
        let written = String(decoding: text, as: UTF8.self)
        XCTAssertTrue(written.contains("ii.") && written.contains("b."), "Second is ii. and Sea is b.: " + written)
    }

    // MARK: - Helpers

    private static func readOdt(_ bodyXml: String) throws -> PortableDocument {
        let namespaces = " xmlns:office='urn:oasis:names:tc:opendocument:xmlns:office:1.0'"
            + " xmlns:text='urn:oasis:names:tc:opendocument:xmlns:text:1.0'"
            + " xmlns:style='urn:oasis:names:tc:opendocument:xmlns:style:1.0'"
        let package = try ListIndentChecks.package([
            ("content.xml", "<office:document-content\(namespaces)><office:body><office:text>\(bodyXml)</office:text></office:body></office:document-content>"),
        ])
        return try DocumentReader.read(package, format: .odt).document
    }

    /// `word/document.xml` of the document written to DOCX (a valid package).
    static func documentXml(_ document: PortableDocument) throws -> XmlElement {
        var package: [UInt8] = []
        try DocxDocumentWriter.write(document, to: &package)
        let errors = CorpusDocxValidator.validate(package)
        XCTAssertTrue(errors.isEmpty, "valid package: " + errors.joined(separator: " | "))
        return try XmlPullParser.parse(try XCTUnwrap(try ZipReader(package).read("word/document.xml")))
    }

    static func text(_ paragraph: XmlElement) -> String { paragraph.descendants(w, "t").map(\.text).joined() }

    static func styleOf(_ paragraph: XmlElement) -> String? {
        paragraph.firstElement(w, "pPr")?.firstElement(w, "pStyle")?.attribute(w, "val")
    }
}
