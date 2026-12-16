import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf
@testable import RegletRtf

/// Hostile values the Swift port of PR #3 trapped on where .NET throws or copes (Swift traps on overflow, ranges with
/// lower > upper and invalid lengths): each must read, write or throw, never crash.
final class PortHardeningChecks: XCTestCase {
    private static func pdf(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        try PdfDocumentWriter.write(document, to: &output)
        return output
    }

    private static func nested(_ depth: Int) throws -> ListBlock {
        var list = try ListBlock(numberingName: "n", items: [ListItem(Paragraph(TextRun(text: "d")))])
        for _ in 1..<depth { list = try ListBlock(numberingName: "n", items: [ListItem(blocks: [Paragraph(TextRun(text: "p")), list])]) }
        return list
    }

    func testHugePageStartIsIgnored() throws {
        // .NET reads w:start as a 32-bit number; a larger one would overflow the page arithmetic.
        let document = try ListIndentChecks.readDocx(
            "<w:p><w:r><w:t>a</w:t></w:r></w:p><w:p><w:r><w:br w:type='page'/></w:r></w:p>"
            + "<w:p><w:fldSimple w:instr='PAGE'><w:r><w:t>2</w:t></w:r></w:fldSimple></w:p>"
            + "<w:sectPr><w:pgNumType w:start='9223372036854775807'/></w:sectPr>")
        XCTAssertNil(document.sections[0].pageNumberStart)
        XCTAssertFalse(try Self.pdf(document).isEmpty)
    }

    func testHugeLevelIndentIsWritten() throws {
        let level = try NumberingLevel(leftIndent: Length(points: 5e18))
        let document = try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [ListBlock(numberingName: "n", items: [ListItem(Paragraph(TextRun(text: "x")))])])],
                                            numbering: [NumberingDefinition(name: "n", levels: [level])])
        var output: [UInt8] = []
        try DocxDocumentWriter.write(document, to: &output)
        XCTAssertFalse(output.isEmpty)
    }

    func testTenNestedListsInTheBodyAndACell() throws {
        let numbering = [try NumberingDefinition(name: "n", levels: [NumberingLevel()])]
        let body = try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [Self.nested(10)])], numbering: numbering)
        XCTAssertFalse(try Self.pdf(body).isEmpty)
        let table = try TableBlock(rows: [TableRow(cells: [TableCell(blocks: [Self.nested(10)])])])
        let cell = try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [table])], numbering: numbering)
        XCTAssertFalse(try Self.pdf(cell).isEmpty)
    }

    func testInfiniteIndentThrows() throws {
        let ns = " xmlns:office='urn:oasis:names:tc:opendocument:xmlns:office:1.0' xmlns:text='urn:oasis:names:tc:opendocument:xmlns:text:1.0'"
            + " xmlns:style='urn:oasis:names:tc:opendocument:xmlns:style:1.0' xmlns:fo='urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0'"
        let automatic = "<style:style style:name='P1' style:family='paragraph'><style:paragraph-properties fo:margin-left='1.7e308pt'/></style:style>"
            + "<text:list-style style:name='L1'><text:list-level-style-number text:level='1' style:num-format='1'>"
            + "<style:list-level-properties text:list-level-position-and-space-mode='label-alignment'>"
            + "<style:list-level-label-alignment fo:margin-left='-1.7e308pt' fo:text-indent='-18pt'/></style:list-level-properties>"
            + "</text:list-level-style-number></text:list-style>"
        let body = "<text:list text:style-name='L1'><text:list-item><text:p text:style-name='P1'>x</text:p></text:list-item></text:list>"
        let package = try ListIndentChecks.package([("content.xml",
            "<office:document-content\(ns)><office:automatic-styles>\(automatic)</office:automatic-styles><office:body><office:text>\(body)</office:text></office:body></office:document-content>")])
        // .NET throws ArgumentOutOfRangeException; Swift throws too, it must not trap.
        _ = try? DocumentReader.read(package, format: .odt)
        let wide = try NumberingLevel(leftIndent: Length(points: 1e308))
        let list = try ListBlock(numberingName: "n", items: [ListItem(Paragraph(TextRun(text: "x"), style: ParagraphStyle(leftIndent: Length(points: 1e308))))])
        let document = try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [list])], numbering: [NumberingDefinition(name: "n", levels: [wide])])
        var output: [UInt8] = []
        XCTAssertThrowsError(try DocxDocumentWriter.write(document, to: &output))
        XCTAssertThrowsError(try RtfDocumentWriter.write(document, to: &output))
    }

    func testHugeListStartCounts() throws {
        // The readers take list starts as 32-bit numbers (.NET's int); counting on from the largest must not overflow.
        let level = try NumberingLevel(start: Int(Int32.max))
        let list = try ListBlock(numberingName: "n", items: [ListItem(Paragraph(TextRun(text: "a"))), ListItem(Paragraph(TextRun(text: "b")))])
        let document = try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [list])], numbering: [NumberingDefinition(name: "n", levels: [level])])
        XCTAssertFalse(try Self.pdf(document).isEmpty)
    }

    func testRunTurnsOffTheStylesBorder() throws {
        let rtf = #"{\rtf1\ansi{\fonttbl{\f0 Arial;}}{\stylesheet{\s1\chbrdr\brdrs\brdrw10 Boxed;}}\pard\s1\plain Text\par}"#
        let document = try RtfDocumentReader.read(Array(rtf.utf8)).document
        let run = try XCTUnwrap((document.sections[0].blocks.first as? Paragraph)?.inlines.first as? TextRun)
        XCTAssertEqual(run.border, ParagraphBorder.none)
    }
}
