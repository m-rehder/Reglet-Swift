import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx
@testable import RegletPdf
@testable import RegletRtf

/// An RTF copy of a manual table of contents (port of the .NET `ContentsTemplateChecks`): a DOCX of headings and numbered
/// entries with dotted right tabs, numbered in lower Roman, is laid out by Word as the DOCX is. The section's page numbers
/// keep their start and format (`Section.pageNumberFormat`, DOCX `w:pgNumType`, RTF `\pgnlcrm`). A heading style the
/// document defines is what it says: what it leaves unset is off or zero, not the writers' heading defaults. A list entry
/// under Word's default level indents keeps the level's hanging indent and its own zero spacing, and the tab after its
/// number goes to the hanging indent (RTF `\noindnmbrts`), not to the dotted tab at the end of the line.
final class ContentsTemplateChecks: XCTestCase {
    // A heading 2 as a contents template defines it: 12 pt, no bold, no space.
    private static let headingStyle =
        "<w:style w:type='paragraph' w:styleId='Heading2'><w:name w:val='heading 2'/><w:basedOn w:val='Standard'/>"
        + "<w:pPr><w:spacing w:after='0' w:line='240' w:lineRule='auto'/><w:outlineLvl w:val='1'/></w:pPr>"
        + "<w:rPr><w:sz w:val='24'/></w:rPr></w:style>"

    func testKeepsThePageNumbering() throws {
        let document = try ListIndentChecks.readDocx(
            "<w:p><w:r><w:t>Contents</w:t></w:r></w:p>"
            + "<w:sectPr><w:pgSz w:w='12240' w:h='15840'/><w:pgNumType w:fmt='lowerRoman' w:start='3'/></w:sectPr>")
        let section = document.sections[0]
        XCTAssertTrue(section.pageNumberFormat == .lowerRoman && section.pageNumberStart == 3,
                      "DOCX: the page numbering read: \(String(describing: section.pageNumberFormat)) \(String(describing: section.pageNumberStart))")

        // (the DOCX and PDF checks run before the RTF ones, which wait for the RTF part)
        let xml = try ListIndentChecks.part(document, "word/document.xml")
        XCTAssertNotNil(xml.range(of: #"<w:pgNumType w:fmt="lowerRoman" w:start="3""#, options: .regularExpression), "DOCX: the page numbering written")

        let footed = try document.with(sections: [Section(
            blocks: section.blocks, pageSize: section.pageSize, orientation: section.orientation, margins: section.margins,
            footer: HeaderFooter(blocks: [Paragraph(inlines: [TextRun(text: "Page "), PageNumberField()])]),
            pageNumberStart: section.pageNumberStart, pageNumberFormat: section.pageNumberFormat)])
        var pdf: [UInt8] = []
        try PdfDocumentWriter.write(footed, to: &pdf)
        let text = try PdfDocumentReader.readPageTexts(pdf).joined(separator: "\n")
        XCTAssertTrue(text.contains("Page iii"), "PDF: the page number as the section shows it: " + text)

        let rtf = try ListIndentChecks.writeRtf(document)
        XCTAssertTrue(rtf.contains("\\pgnrestart\\pgnstarts3\\pgnlcrm"), "RTF: the page numbering written")
        let back = try ListIndentChecks.readRtf(rtf).sections[0]
        XCTAssertTrue(back.pageNumberFormat == .lowerRoman && back.pageNumberStart == 3,
                      "RTF: the page numbering read: \(String(describing: back.pageNumberFormat)) \(String(describing: back.pageNumberStart))")
    }

    func testHeadingsAreAsTheirStyleSays() throws {
        let document = try ListIndentChecks.readDocx("<w:p><w:pPr><w:pStyle w:val='Heading2'/></w:pPr><w:r><w:t>ABSTRACT</w:t></w:r></w:p>", Self.headingStyle)
        let headings = document.sections[0].blocks.compactMap { $0 as? Heading }
        XCTAssertEqual(headings.count, 1)
        let heading = try XCTUnwrap(headings.first)
        XCTAssertTrue(heading.style.bold == false && heading.style.spaceBefore?.points == 0 && heading.style.keepWithNext == false,
                      "the style's heading: \(String(describing: heading.style.bold)) \(String(describing: heading.style.spaceBefore)) \(String(describing: heading.style.keepWithNext))")

        let paragraph = ListIndentChecks.paragraphOf(try ListIndentChecks.writeRtf(document), "ABSTRACT")
        XCTAssertTrue(paragraph.range(of: #"\\b(?![a-z])"#, options: .regularExpression) == nil && !paragraph.contains("\\sb")
                      && !paragraph.contains("\\keepn"), "RTF: not bold, no space before, not kept: " + paragraph)
    }

    func testEntriesKeepTheLevelsHangingAndTheirSpacing() throws {
        let document = try ListIndentChecks.readDocx(
            "<w:p><w:pPr><w:pStyle w:val='ListParagraph'/><w:numPr><w:ilvl w:val='0'/><w:numId w:val='6'/></w:numPr>"
            + "<w:tabs><w:tab w:val='right' w:leader='dot' w:pos='9101'/></w:tabs><w:spacing w:after='0'/></w:pPr>"
            + "<w:r><w:t>INTRODUCTION</w:t></w:r><w:r><w:tab/><w:t>1</w:t></w:r></w:p>")
        let lists = document.sections[0].blocks.compactMap { $0 as? ListBlock }
        XCTAssertEqual(lists.count, 1)
        let paragraphs = try XCTUnwrap(lists.first).items[0].blocks.compactMap { $0 as? Paragraph }
        XCTAssertEqual(paragraphs.count, 1)
        let item = try XCTUnwrap(paragraphs.first).style
        XCTAssertTrue(item.firstLineIndent == nil && item.spaceAfter?.points == 0,
                      "the level's hanging and the entry's zero spacing: \(String(describing: item.firstLineIndent)) \(String(describing: item.spaceAfter))")
        let level = try XCTUnwrap(document.numbering.first { $0.name == "Numbering6" }).levels[0]
        XCTAssertTrue(level.leftIndent == nil && level.firstLineIndent == nil, "the default level indents are unset")

        let rtf = try ListIndentChecks.writeRtf(document)
        let paragraph = ListIndentChecks.paragraphOf(rtf, "INTRODUCTION")
        XCTAssertTrue(paragraph.contains("\\li720\\fi-360\\sa0"), "RTF: the entry's indents and spacing: " + paragraph)
        XCTAssertTrue(rtf.contains("\\noindnmbrts"), "RTF: the number's tab goes to the hanging indent")
    }
}
