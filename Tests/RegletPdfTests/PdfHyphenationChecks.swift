import XCTest
@testable import RegletCore
@testable import RegletPdf
import RegletHyphenation

/// Port of the PDF part of the .NET `HyphenationChecks` (BJ01): soft hyphens are break
/// opportunities, patterns insert them.
final class PdfHyphenationChecks: XCTestCase {
    private func content(_ text: String, _ options: PdfWriteOptions = .default) throws -> String {
        // A narrow page: the word does not fit on one line.
        let section = try Section(
            blocks: [Paragraph(TextRun(text: text))],
            pageSize: PageSize(width: Length(points: 60), height: Length(points: 200)),
            margins: PageMargins(Length(points: 10)))
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(PortableDocument(DocumentMetadata(), section), to: &output, options: options)
        return PdfStreams.decompress(output)
    }

    func testBreaksAtSoftHyphen() throws {
        let text = try content("Extra\u{00AD}ordinarily")
        XCTAssertTrue(text.contains("(-) Tj"), "The hyphen is drawn at the break.")
        XCTAssertTrue(text.contains("(Extra) Tj"))
        XCTAssertFalse(text.contains("\u{00AD}") || text.contains("\\255"), "No soft hyphen is drawn.")
    }

    func testDrawsNoHyphenWhenTheWordFits() throws {
        let section = try Section(blocks: [Paragraph(TextRun(text: "Extra\u{00AD}ordinarily"))])
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(PortableDocument(DocumentMetadata(), section), to: &output)
        XCTAssertFalse(PdfStreams.decompress(output).contains("(-) Tj"))
    }

    func testBreaksWithPatterns() throws {
        XCTAssertFalse(try content("hyphenation").contains("(-) Tj"), "Without patterns the word is not hyphenated.")
        let options = PdfWriteOptions(hyphenation: HyphenationPatterns.parse("hy3ph\n"))
        XCTAssertTrue(try content("hyphenation", options).contains("(-) Tj"))
    }

    func testBreaksAPdfWithTheShippedPatterns() throws {
        let section = try Section(
            blocks: [Paragraph(TextRun(text: "Silbentrennung"))],
            pageSize: PageSize(width: Length(points: 70), height: Length(points: 200)),
            margins: PageMargins(Length(points: 10)))
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(
            PortableDocument(DocumentMetadata(), section), to: &output,
            options: PdfWriteOptions(hyphenation: try HyphenationLanguages.load("de")))
        let content = PdfStreams.decompress(output)
        let hyphen = try XCTUnwrap(content.range(of: "(-) Tj"))
        // The break point after "tren" leaves no room for the hyphen: the break moves to "Silben-".
        let ben = try XCTUnwrap(content.range(of: "(ben) Tj"))
        let tren = try XCTUnwrap(content.range(of: "(tren) Tj"))
        XCTAssertTrue(ben.lowerBound < hyphen.lowerBound && tren.lowerBound > hyphen.lowerBound)
    }
}
