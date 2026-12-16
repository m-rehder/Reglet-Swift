import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletXml

/// ODT import (port of the .NET `OdtImportChecks`): a table of contents keeps its entries (page numbers as page
/// references to the headings), LibreOffice style names become Word's, a tenth list level does not replace the first,
/// dates keep their format, references keep their kind, and the content of nested sections and of the other indexes is
/// read.
final class OdtImportChecks: XCTestCase {
    private static let w = ImportFixChecks.w

    private static let contents =
        "<text:table-of-content text:name='Contents'><text:table-of-content-source text:outline-level='2'/><text:index-body>"
        + "<text:index-title><text:p text:style-name='Contents_20_Heading'>Contents</text:p></text:index-title>"
        + "<text:p text:style-name='P1'><text:a xlink:href='#_Toc1'>Intro<text:tab/>3</text:a></text:p>"
        + "<text:p text:style-name='Contents_20_2'><text:a xlink:href='#gone'>Detail<text:tab/>4</text:a></text:p>"
        + "</text:index-body></text:table-of-content>"
        + "<text:h text:outline-level='1'><text:bookmark-start text:name='_Toc1'/>Intro<text:bookmark-end text:name='_Toc1'/></text:h>"
        + "<text:p text:style-name='Text_20_body'>Body</text:p>"

    private static let contentsStyles =
        "<style:style style:name='Contents_20_Heading' style:display-name='Contents Heading' style:family='paragraph'/>"
        + "<style:style style:name='Contents_20_1' style:display-name='Contents 1' style:family='paragraph'/>"
        + "<style:style style:name='Contents_20_2' style:display-name='Contents 2' style:family='paragraph'/>"
        + "<style:style style:name='Text_20_body' style:display-name='Text body' style:family='paragraph'><style:paragraph-properties fo:margin-bottom='0.1in'/></style:style>"
        + "<style:style style:name='Heading_20_1' style:display-name='Heading 1' style:family='paragraph'><style:text-properties fo:font-size='16pt'/></style:style>"
        + "<style:style style:name='Footnote' style:family='paragraph'/>"

    private static let contentsAutomatic = "<style:style style:name='P1' style:family='paragraph' style:parent-style-name='Contents_20_1'/>"

    func testReadsTableOfContentsEntries() throws {
        let document = try Self.readOdt(Self.contents, Self.contentsStyles, automaticStyles: Self.contentsAutomatic)
        let tocs = document.sections[0].blocks.compactMap { $0 as? TableOfContents }
        XCTAssertEqual(tocs.count, 1)
        let toc = try XCTUnwrap(tocs.first)
        XCTAssertTrue(toc.maxLevel == 2 && toc.title == "Contents", "levels and title: \(toc.maxLevel) '\(String(describing: toc.title))'")
        let entries = try XCTUnwrap(toc.entries)
        XCTAssertEqual(entries.count, 2, "two entries")
        XCTAssertEqual(entries[0].inlines.count, 1)
        let linked = try XCTUnwrap(entries[0].inlines.first as? Hyperlink)
        let pageRefs = linked.inlines.compactMap { $0 as? PageRefField }
        XCTAssertTrue(pageRefs.count == 1 && pageRefs[0].bookmarkName == "_Toc1" && pageRefs[0].result == "3", "the page number is a page reference")
        XCTAssertEqual(entries[0].style.styleName, "Contents_20_1", "the entry keeps its contents style")
        XCTAssertEqual(entries[1].inlines.count, 1)
        let unlinked = try XCTUnwrap(entries[1].inlines.first as? Hyperlink)
        XCTAssertFalse(unlinked.inlines.contains { $0 is PageRefField }, "a link to no bookmark keeps its page number as text")
    }

    func testWritesTableOfContentsEntriesAsTheFieldResult() throws {
        let (body, styles) = try Self.docxParts(Self.readOdt(Self.contents, Self.contentsStyles, automaticStyles: Self.contentsAutomatic))
        let paragraphs = body.descendants(Self.w, "p")
        let title = paragraphs[0]
        XCTAssertTrue(Self.text(title) == "Contents" && Self.styleOf(title) == "TOCHeading", "the title: '\(Self.text(title))' \(String(describing: Self.styleOf(title)))")
        let first = paragraphs[1]
        XCTAssertTrue(Self.instructions(first).first?.contains("TOC \\o \"1-2\"") == true, "the field begins in the first entry: " + Self.instructions(first).joined(separator: " | "))
        XCTAssertTrue(Self.styleOf(first) == "TOC1" && Self.text(first) == "Intro3", "the first entry: \(String(describing: Self.styleOf(first))) '\(Self.text(first))'")
        XCTAssertTrue(Self.instructions(first).contains { $0.trimmingCharacters(in: .whitespaces) == "PAGEREF _Toc1 \\h" }, "a PAGEREF to the heading: " + Self.instructions(first).joined(separator: " | "))
        let last = paragraphs[2]
        XCTAssertTrue(Self.styleOf(last) == "TOC2" && last.descendants(Self.w, "fldChar").last?.attribute(Self.w, "fldCharType") == "end", "the field ends in the last entry")
        XCTAssertTrue(paragraphs.allSatisfy { !Self.text($0).isEmpty }, "no empty paragraph around the entries")
        let ids = styles.elements(Self.w, "style").map { $0.attribute(Self.w, "styleId") }
        XCTAssertEqual(ids.count, Set(ids).count, "every style id once: " + ids.map { $0 ?? "nil" }.joined(separator: ","))
    }

    func testReadsTheTitleRegletWrites() throws {
        let heading = Heading(.level1, TextRun(text: "Intro"))
        let written = try PortableDocument(DocumentMetadata(), Section(blocks: [TableOfContents(title: "Contents"), heading]))
        var odt: [UInt8] = []
        try OdtDocumentWriter.write(written, to: &odt)
        let tocs = try DocumentReader.read(odt, format: .odt).document.sections[0].blocks.compactMap { $0 as? TableOfContents }
        XCTAssertEqual(tocs.count, 1)
        let toc = try XCTUnwrap(tocs.first)
        XCTAssertEqual(toc.title, "Contents", "the title comes back")
        let entries = toc.entries?.map { entry in entry.inlines.compactMap { ($0 as? TextRun)?.text }.joined() } ?? []
        XCTAssertEqual(entries, ["Intro"], "the title is no entry")
    }

    func testMapsLibreOfficeStyleNames() throws {
        let (body, styles) = try Self.docxParts(Self.readOdt(Self.contents, Self.contentsStyles, automaticStyles: Self.contentsAutomatic))
        let paragraph = try XCTUnwrap(body.descendants(Self.w, "p").first { Self.text($0) == "Body" })
        XCTAssertEqual(Self.styleOf(paragraph), "BodyText", "Text body is Word's Body Text")
        let bodyText = try XCTUnwrap(styles.elements(Self.w, "style").first { $0.attribute(Self.w, "styleId") == "BodyText" })
        XCTAssertEqual(bodyText.firstElement(Self.w, "name")?.attribute(Self.w, "val"), "Body Text", "with Word's name")
        XCTAssertEqual(styles.elements(Self.w, "style").filter { $0.attribute(Self.w, "styleId") == "Heading1" }.count, 1, "Heading 1 once")
        XCTAssertEqual(styles.elements(Self.w, "style").filter { $0.attribute(Self.w, "styleId") == "FootnoteText" }.count, 1, "Footnote is FootnoteText, once")
    }

    func testKeepsWordIdsThatAreLibreOfficeNames() throws {
        // (the DOCX part runs before the ODT one, which waits for the ODT part)
        // A Word document's own Quotations and Word's Quote are two styles.
        let word = try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [
            Paragraph(TextRun(text: "Own"), style: ParagraphStyle(styleName: "Quotations")),
            Paragraph(TextRun(text: "Word's"), style: ParagraphStyle(styleName: "Quote")),
            Paragraph(TextRun(text: "Note"), style: ParagraphStyle(styleName: "Footnote")),
        ])], styles: [
            ParagraphStyle(styleName: "Quotations", italic: true),
            ParagraphStyle(styleName: "Quote", leftIndent: Length(points: 36)),
            ParagraphStyle(styleName: "Footnote", fontSize: Length(points: 8)),
        ])
        let (body, styles) = try Self.docxParts(word)
        let used = body.descendants(Self.w, "p").map(Self.styleOf)
        XCTAssertEqual(used, ["Quotations", "Quote", "Footnote"], "each paragraph keeps its own style")
        let ids = styles.elements(Self.w, "style").compactMap { $0.attribute(Self.w, "styleId") }
        XCTAssertTrue(ids.contains("Quotations") && ids.contains("Quote") && ids.contains("Footnote"),
                      "every style is written under its own id: " + ids.joined(separator: ", "))

        // From ODT, LibreOffice's Quotations is Word's Quote.
        let fromOdt = try Self.readOdt(
            "<text:p text:style-name='Quotations'>Quoted</text:p>",
            "<style:style style:name='Quotations' style:family='paragraph'><style:paragraph-properties fo:margin-left='0.4in'/></style:style>")
        let (odtBody, _) = try Self.docxParts(fromOdt)
        let paragraphs = odtBody.descendants(Self.w, "p")
        XCTAssertTrue(paragraphs.count == 1 && Self.styleOf(paragraphs[0]) == "Quote", "ODT Quotations is Quote: \(String(describing: paragraphs.first.flatMap(Self.styleOf)))")
    }

    func testSkipsListLevelsPastNine() throws {
        // LibreOffice writes ten levels; the tenth must not replace the first.
        let styles =
            "<text:list-style style:name='L1'><text:list-level-style-bullet text:level='1' text:bullet-char='\u{2022}'/>"
            + "<text:list-level-style-number text:level='2' style:num-format='a' style:num-suffix=')'/>"
            + "<text:list-level-style-number text:level='10' style:num-format='1' style:num-suffix='.'/></text:list-style>"
        let document = try Self.readOdt("<text:list text:style-name='L1'><text:list-item><text:p>Item</text:p></text:list-item></text:list>", styles)
        XCTAssertEqual(document.numbering.count, 1)
        let levels = document.numbering[0].levels
        XCTAssertEqual(levels[0].kind, .bullet, "level 1 stays a bullet")
        XCTAssertEqual(levels[1].format, .lowerLetter, "level 2 is a) b) c)")
    }

    func testKeepsDateFormats() throws {
        let automatic =
            "<number:date-style style:name='N1'><number:month/><number:text>/</number:text><number:day/><number:text>/</number:text><number:year/></number:date-style>"
            + "<number:date-style style:name='N2'><number:month number:textual='true' number:style='long'/><number:text> </number:text><number:day/>"
            + "<number:text>, </number:text><number:year number:style='long'/></number:date-style>"
            + "<number:date-style style:name='N3'><number:quarter/></number:date-style>"
        let document = try Self.readOdt(
            "<text:p><text:date style:data-style-name='N1' text:date-value='2026-10-18T08:00:00'>10/18/26</text:date></text:p>"
            + "<text:p><text:date style:data-style-name='N2' text:date-value='2026-10-18T08:00:00'>October 18, 2026</text:date></text:p>"
            + "<text:p><text:date style:data-style-name='N3' text:date-value='2026-10-18T08:00:00'>Q4</text:date></text:p>",
            automaticStyles: automatic)
        let dates = try document.sections[0].blocks.compactMap { $0 as? Paragraph }.map { paragraph in
            try XCTUnwrap(paragraph.inlines.compactMap { $0 as? DateField }.first)
        }
        XCTAssertTrue(dates[0].format == "M/d/yy" && dates[1].format == "MMMM d, yyyy" && dates[2].format == nil,
                      "pictures: \(String(describing: dates[0].format)) | \(String(describing: dates[1].format)) | \(String(describing: dates[2].format))")
        let (body, _) = try Self.docxParts(document)
        let codes = body.descendants(Self.w, "instrText").map { $0.text.trimmingCharacters(in: .whitespaces) }
        XCTAssertEqual(codes, ["DATE \\@ \"M/d/yy\"", "DATE \\@ \"MMMM d, yyyy\"", "DATE"], "the field codes")
        let shown = body.descendants(Self.w, "p").map(Self.text)
        XCTAssertTrue(shown[0] == "10/18/26" && shown[1] == "October 18, 2026", "the cached results: " + shown.joined(separator: " | "))
    }

    func testShowsDatePictures() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let value = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 14, minute: 7, second: 0)))
        // (the DOCX cached result shows the date with the picture)
        func shown(_ picture: String) throws -> String {
            let paragraphs = try Self.docxParts(PortableDocument(DocumentMetadata(), Section(Paragraph(DateField(value: value, format: picture))))).body
                .descendants(Self.w, "p")
            XCTAssertEqual(paragraphs.count, 1)
            return paragraphs.first.map(Self.text) ?? ""
        }

        for (picture, expected) in [
            ("dddd, MMMM d, yyyy", "Thursday, March 5, 2026"),
            ("h:mm am/pm", "2:07 pm"),
            ("HH:mm AM/PM", "14:07 PM"),
            ("d 'de' MMMM", "5 de March"),
            ("yyyy-MM-dd", "2026-03-05"),
            ("d", "5"),
            ("D", "5"),
            ("M", "3"),
            ("h", "2"),
            ("H", "14"),
            ("m", "7"),
            ("s", "0"),
            ("y", "26"),
        ] {
            XCTAssertEqual(try shown(picture), expected, picture)
        }
    }

    func testKeepsReferenceFormats() throws {
        let document = try Self.readOdt(
            "<text:p><text:bookmark text:name='b'/>Target</text:p>"
            + "<text:p><text:bookmark-ref text:reference-format='number' text:ref-name='b'>2</text:bookmark-ref></text:p>"
            + "<text:p><text:bookmark-ref text:reference-format='number-all-superior' text:ref-name='b'>1.2</text:bookmark-ref></text:p>"
            + "<text:p><text:bookmark-ref text:reference-format='page' text:ref-name='b'>7</text:bookmark-ref></text:p>"
            + "<text:p><text:bookmark-ref text:reference-format='chapter' text:ref-name='b'>Chapter one</text:bookmark-ref></text:p>")
        let paragraphs = Array(document.sections[0].blocks.compactMap { $0 as? Paragraph }.dropFirst())
        func single(_ paragraph: Paragraph) -> Inline? { paragraph.inlines.count == 1 ? paragraph.inlines[0] : nil }
        XCTAssertTrue((single(paragraphs[0]) as? Field).map { $0.instruction == "REF b \\r \\h" && $0.result == "2" } == true, "number is REF \\r")
        XCTAssertTrue((single(paragraphs[1]) as? Field).map { $0.instruction == "REF b \\w \\h" && $0.result == "1.2" } == true, "number-all-superior is REF \\w")
        XCTAssertTrue((single(paragraphs[2]) as? PageRefField).map { $0.bookmarkName == "b" && $0.result == "7" } == true, "page is a page reference with its number")
        XCTAssertEqual((single(paragraphs[3]) as? TextRun)?.text, "Chapter one", "a format Word has no switch for keeps its text")

        // The ODT writer writes REF \r back as a reference to the paragraph number (a model of its own: a document read
        // from ODT is written from its source XML).
        let model = try PortableDocument(DocumentMetadata(), Section(blocks: [
            Paragraph(inlines: [Bookmark(name: "b"), TextRun(text: "Target")]),
            Paragraph(Field(instruction: "REF b \\r \\h", result: "2")),
            Paragraph(Field(instruction: "REF b \\w \\h", result: "1.2")),
            Paragraph(PageRefField(bookmarkName: "b", result: "7")),
        ]))
        var odt: [UInt8] = []
        try OdtDocumentWriter.write(model, to: &odt)
        let content = try XmlPullParser.parse(try XCTUnwrap(try ZipReader(odt).read("content.xml")))
        let text = "urn:oasis:names:tc:opendocument:xmlns:text:1.0"
        let formats = content.descendants(text, "bookmark-ref").map { $0.attribute(text, "reference-format") }
        XCTAssertEqual(formats, ["number", "number-all-superior", "page"], "REF \\r and \\w are written back as numbers")
    }

    func testKeepsPageReferenceResults() throws {
        let paragraph = Paragraph(inlines: [try Bookmark(name: "b"), TextRun(text: "See page "), try PageRefField(bookmarkName: "b", result: "7")])
        var package: [UInt8] = []
        try DocxDocumentWriter.write(try PortableDocument(DocumentMetadata(), Section(paragraph)), to: &package)
        let read = try DocxDocumentReader.read(package).document
        let pageRefs = read.sections[0].blocks.compactMap { $0 as? Paragraph }.flatMap(\.inlines).compactMap { $0 as? PageRefField }
        XCTAssertEqual(pageRefs.count, 1)
        XCTAssertEqual(pageRefs.first?.result, "7", "the cached page number comes back from DOCX")
    }

    /// An encoded style name that decodes to a lone surrogate (no character) stays encoded, not a replacement character.
    func testKeepsALoneSurrogateEncoded() throws {
        let document = try Self.readOdt("<text:p text:style-name='Odd_D800_'>X</text:p>", "<style:style style:name='Odd_D800_' style:display-name='Odd_D800_' style:family='paragraph'/>")
        let names = try Self.docxParts(document).styles.descendants(Self.w, "name").compactMap { $0.attribute(Self.w, "val") }.filter { $0.hasPrefix("Odd") }
        XCTAssertEqual(names, ["Odd_D800_"], "the name stays encoded")
    }

    func testReadsNestedSectionsAndOtherIndexes() throws {
        let document = try Self.readOdt(
            "<text:section text:name='Outer'><text:p>Outer</text:p><text:section text:name='Inner'><text:p>Inner</text:p></text:section></text:section>"
            + "<text:alphabetical-index text:name='Index'><text:alphabetical-index-source/><text:index-body>"
            + "<text:index-title><text:p>Index</text:p></text:index-title><text:p>apple, 3</text:p></text:index-body></text:alphabetical-index>")
        let texts = document.sections.flatMap(\.blocks).compactMap { $0 as? Paragraph }
            .map { $0.inlines.compactMap { ($0 as? TextRun)?.text }.joined() }
        XCTAssertEqual(texts, ["Outer", "Inner", "Index", "apple, 3"], "all text is read")
    }

    // MARK: - Helpers

    private static let namespaces = " xmlns:office='urn:oasis:names:tc:opendocument:xmlns:office:1.0'"
        + " xmlns:text='urn:oasis:names:tc:opendocument:xmlns:text:1.0'"
        + " xmlns:style='urn:oasis:names:tc:opendocument:xmlns:style:1.0'"
        + " xmlns:fo='urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0'"
        + " xmlns:number='urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0'"
        + " xmlns:xlink='http://www.w3.org/1999/xlink'"

    private static func readOdt(_ bodyXml: String, _ styles: String? = nil, automaticStyles: String? = nil) throws -> PortableDocument {
        var parts = [("content.xml", "<office:document-content\(namespaces)><office:automatic-styles>\(automaticStyles ?? "")</office:automatic-styles>"
            + "<office:body><office:text>\(bodyXml)</office:text></office:body></office:document-content>")]
        if let styles {
            parts.append(("styles.xml", "<office:document-styles\(namespaces)><office:styles>\(styles)</office:styles></office:document-styles>"))
        }
        return try DocumentReader.read(ListIndentChecks.package(parts), format: .odt).document
    }

    private static func docxParts(_ document: PortableDocument) throws -> (body: XmlElement, styles: XmlElement) {
        var package: [UInt8] = []
        try DocxDocumentWriter.write(document, to: &package)
        let errors = CorpusDocxValidator.validate(package)
        XCTAssertTrue(errors.isEmpty, "valid package: " + errors.joined(separator: " | "))
        let zip = try ZipReader(package)
        func load(_ name: String) throws -> XmlElement { try XmlPullParser.parse(try XCTUnwrap(try zip.read(name))) }
        return (try load("word/document.xml"), try load("word/styles.xml"))
    }

    private static func instructions(_ paragraph: XmlElement) -> [String] { paragraph.descendants(w, "instrText").map(\.text) }

    private static func text(_ paragraph: XmlElement) -> String { ImportFixChecks.text(paragraph) }

    private static func styleOf(_ paragraph: XmlElement) -> String? { ImportFixChecks.styleOf(paragraph) }
}
