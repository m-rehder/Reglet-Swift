import Foundation
import XCTest
import RegletCore
import RegletFonts
@testable import RegletPdf

/// Port of the .NET `FontChecks` compatibility suite (phase N11): real bold/italic
/// variants in PDF, synthetic fallbacks, embedding rights. The fonts are synthetic.
final class PdfFontChecks: XCTestCase {
    private struct PdfBytes {
        let text: String
        let content: String
        let streams: [[UInt8]]
    }

    /// Writes a PDF and unpacks all FlateDecode streams (content and fonts).
    private func writePdf(_ document: PortableDocument, _ options: PdfWriteOptions) throws -> PdfBytes {
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &output, options: options)
        let text = latin1(output)

        var streams: [[UInt8]] = []
        var position = 0
        let startMarker = Array("stream\n".utf8)
        let endMarker = Array("\nendstream".utf8)
        while let streamStart = find(output, startMarker, position) {
            let start = streamStart + startMarker.count
            guard let end = find(output, endMarker, start) else { break }
            position = end + endMarker.count
            if let decoded = try? PdfStreamCompressor.decompress(Array(output[start..<end])) {
                streams.append(decoded)
            }
        }

        let content = streams.map { latin1($0) }.joined(separator: "\n")
        return PdfBytes(text: text, content: content, streams: streams)
    }

    private func find(_ data: [UInt8], _ needle: [UInt8], _ from: Int) -> Int? {
        guard !needle.isEmpty, data.count >= needle.count else { return nil }
        var index = max(0, from)
        while index + needle.count <= data.count {
            if Array(data[index..<(index + needle.count)]) == needle { return index }
            index += 1
        }
        return nil
    }

    // MARK: - Checks

    func testEmbedsRealBoldVariant() throws {
        let collection = try FontCollection.empty
            .add(FontFace.load(PdfSyntheticFont.build(family: "Probe", style: "Regular")))
            .add(FontFace.load(PdfSyntheticFont.build(
                family: "Probe", style: "Bold", weight: 700, fsSelection: 0x20)))
        let document = try PortableDocumentBuilder()
            .paragraph { try $0.span("AB", fontFamily: "Probe"); try $0.span("BA", bold: true, fontFamily: "Probe") }
            .build()

        let pdf = try writePdf(document, PdfWriteOptions(fontCollection: collection))
        XCTAssertEqual(pdf.text.components(separatedBy: "/FontFile2 ").count - 1, 2,
                       "Normal and bold file are embedded separately.")
        XCTAssertTrue(pdf.text.range(of: #"/FontName /([A-Z]{6}\+)?Probe-Bold "#, options: .regularExpression) != nil,
                      "The bold file is embedded.")
        XCTAssertFalse(pdf.content.contains(" Tr\n"), "No synthetic bold when a bold file is present.")
    }

    func testSynthesizesOnlyMissingStyle() throws {
        let collection = try FontCollection.empty
            .add(FontFace.load(PdfSyntheticFont.build(family: "Probe", style: "Regular")))
            .add(FontFace.load(PdfSyntheticFont.build(
                family: "Probe", style: "Bold", weight: 700, fsSelection: 0x20)))
        let document = try PortableDocumentBuilder()
            .paragraph { try $0.span("AB", bold: true, italic: true, fontFamily: "Probe") }
            .build()

        let pdf = try writePdf(document, PdfWriteOptions(fontCollection: collection))
        XCTAssertFalse(pdf.content.contains(" Tr\n"), "Bold comes from the file.")
        XCTAssertTrue(pdf.content.contains(" 0 1 0 0 cm"), "Italic is synthetically slanted.")
    }

    func testLegacyFontsStaySynthetic() throws {
        let document = try PortableDocumentBuilder()
            .paragraph { try $0.span("AB", bold: true, fontFamily: "Probe") }
            .build()
        let pdf = try writePdf(
            document,
            PdfWriteOptions(fonts: ["Probe": PdfSyntheticFont.build(family: "Probe", style: "Regular")]))
        XCTAssertTrue(pdf.content.contains("2 Tr\n"), "Fonts (one file per family): bold stays synthetic.")
    }

    func testRejectsFamilyInBothOptions() throws {
        let document = try PortableDocumentBuilder().paragraph("AB").build()
        let options = PdfWriteOptions(
            fonts: ["probe": PdfSyntheticFont.build(family: "Probe", style: "Regular")],
            fontCollection: try FontCollection.empty.add(
                FontFace.load(PdfSyntheticFont.build(family: "Probe", style: "Regular"))))
        XCTAssertThrowsError(try writePdf(document, options)) { error in
            guard case RegletError.validation = error else {
                return XCTFail("expected validation, got \(error)")
            }
        }
    }

    func testReportsRestrictedFont() throws {
        let collection = try FontCollection.empty.add(
            FontFace.load(PdfSyntheticFont.build(family: "Probe", style: "Regular", fsType: 0x0002)))
        let document = try PortableDocumentBuilder()
            .paragraph { try $0.span("AB", fontFamily: "Probe") }
            .build()

        var output: [UInt8] = []
        let result = try PdfDocumentWriter.write(
            document, to: &output, options: PdfWriteOptions(fontCollection: collection))
        XCTAssertTrue(result.warnings.contains { $0.message.contains("fsType") },
                      "A restricted license is warned about.")
        XCTAssertFalse(latin1(output).contains("/FontFile2"),
                       "A font whose license forbids embedding is not embedded.")

        var failOptions = PdfWriteOptions(fontCollection: collection)
        failOptions.unsupportedContent = .fail
        XCTAssertThrowsError(try PdfDocumentWriter.write(document, to: &output, options: failOptions)) { error in
            guard case RegletError.unsupported = error else {
                return XCTFail("expected unsupported, got \(error)")
            }
        }

        // A restricted font the document does not ask for (one of many in a font directory) is not reported, also not
        // in fail mode; a restricted bold style is reported when bold text of the family is drawn with its regular style.
        let unused = try PortableDocumentBuilder().paragraph { try $0.span("AB") }.build()
        XCTAssertTrue(try PdfDocumentWriter.write(unused, to: &output, options: failOptions).warnings.isEmpty)
        let mixed = try FontCollection.empty
            .add(FontFace.load(PdfSyntheticFont.build(family: "Mix", style: "Regular")))
            .add(FontFace.load(PdfSyntheticFont.build(family: "Mix", style: "Bold", weight: 700, fsSelection: 0x20, fsType: 0x0002)))
        let regular = try PortableDocumentBuilder().paragraph { try $0.span("AB", fontFamily: "Mix") }.build()
        XCTAssertTrue(try PdfDocumentWriter.write(regular, to: &output, options: PdfWriteOptions(fontCollection: mixed)).warnings.isEmpty)
        let bold = try PortableDocumentBuilder()
            .paragraph { try $0.span("AB", bold: true, fontFamily: "Mix") }
            .paragraph { try $0.span("CD", bold: true, fontFamily: "Mix") }
            .build()
        let boldResult = try PdfDocumentWriter.write(bold, to: &output, options: PdfWriteOptions(fontCollection: mixed))
        XCTAssertEqual(boldResult.warnings.filter { $0.message.contains("fsType") }.count, 1)
    }

    func testKeepsFullFontWhenSubsettingIsForbidden() throws {
        let fontData = PdfSyntheticFont.build(family: "Probe", style: "Regular", fsType: 0x0100)
        let document = try PortableDocumentBuilder()
            .paragraph { try $0.span("A", fontFamily: "Probe") }
            .build()
        let pdf = try writePdf(
            document,
            PdfWriteOptions(fontCollection: try FontCollection.empty.add(FontFace.load(fontData))))
        XCTAssertTrue(pdf.streams.contains { $0 == fontData },
                      "fsType bit 8: the font is embedded completely.")
    }

    func testSubsetKeepsDefaultFontAndHeadingGlyphs() throws {
        let blocks: [Block] = [
            Heading(.level1, inlines: [TextRun(text: "A")]),
            Paragraph(inlines: [TextRun(text: "B")]),
            Paragraph(inlines: [try TextRun(text: "C", fontFamily: "Named")]),
            Heading(.level2, inlines: [try TextRun(text: "D", fontFamily: "Named")]),
            TestLists.bullet([ListItem(Paragraph(inlines: [TextRun(text: "B")]))]),
        ]
        let document = try PortableDocument(
            DocumentMetadata(), sections: [try Section(blocks: blocks)], numbering: TestLists.all)

        let pdf = try writePdf(
            document,
            PdfWriteOptions(fontCollection: try FontCollection.empty.addDefault(
                FontFace.load(PdfSyntheticFont.build(family: "Probe", style: "Regular")))))
        let subsets = pdf.streams.compactMap { try? TrueTypeFont.load($0) }
        XCTAssertEqual(subsets.count, 1)
        let subset = try XCTUnwrap(subsets.first)
        XCTAssertNotEqual(subset.glyphId(Int(UInt8(ascii: "A"))), 0)
        XCTAssertNotEqual(subset.glyphId(Int(UInt8(ascii: "B"))), 0)
        XCTAssertNotEqual(subset.glyphId(0x2022), 0,
                          "The embedded subset of the default font contains text, heading and marker glyphs.")
    }
}
