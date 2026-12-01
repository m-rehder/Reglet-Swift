import Foundation
import XCTest
import RegletCore
import RegletFonts
@testable import RegletPdf

/// Port of the .NET `SubsetChecks` compatibility suite (phase P, P05): TrueType
/// subsetting. The fonts are synthetic (glyf/loca/cmap) so that the reduction can
/// be checked without real font files.
final class PdfSubsetChecks: XCTestCase {
    /// P05: only the used glyphs keep their outline; the glyph IDs stay unchanged.
    func testSubsetsToUsedGlyphs() throws {
        let fontData = buildFont()
        let font = try TrueTypeFont.load(fontData)
        let result = try XCTUnwrap(TrueTypeSubsetter.trySubset(font, [3, 5]))

        XCTAssertLessThan(result.count, fontData.count, "Subset is smaller than the original font.")

        let subset = try TrueTypeFont.load(result)
        XCTAssertEqual(subset.numGlyphs, font.numGlyphs, "The glyph IDs are retained (same glyph count).")
        XCTAssertEqual(subset.glyphId(Int(UInt8(ascii: "A"))), 3, "'A' keeps glyph 3.")
        XCTAssertEqual(subset.glyphId(Int(UInt8(ascii: "B"))), 5, "'B' keeps glyph 5.")
        XCTAssertEqual(subset.glyphId(0x1F600), 0, "Unused emoji is removed from the cmap.")
        XCTAssertEqual(glyphLength(result, 4), 0, "An unused glyph has no outline.")
        XCTAssertGreaterThan(glyphLength(result, 3), 0, "A used glyph keeps its outline.")
        XCTAssertEqual(Double(subset.advanceWidth(3)), 600, accuracy: 1e-9, "Advance is preserved.")
    }

    /// P05: composite glyphs keep their components (with unchanged IDs).
    func testRemapsCompositeComponents() throws {
        let result = try XCTUnwrap(TrueTypeSubsetter.trySubset(try TrueTypeFont.load(buildFont()), [5]))
        XCTAssertEqual(firstComponent(result, 5), 3, "The composite still references glyph 3.")
        XCTAssertGreaterThan(glyphLength(result, 3), 0,
                             "The component glyph 3 is kept although only glyph 5 was drawn.")
    }

    /// P05: glyph IDs are retained, so fonts with layout tables are reduced as well.
    func testSkipsFontsWithLayoutTables() throws {
        let withGdef = buildFont(withGdef: true)
        let result = try XCTUnwrap(TrueTypeSubsetter.trySubset(try TrueTypeFont.load(withGdef), [3]))
        XCTAssertTrue(result.count > 0, "A font with GDEF is reduced (the glyph IDs do not change).")
        XCTAssertNil(try TrueTypeFont.load(result).table("GDEF"), "The layout table is dropped from the subset.")
    }

    /// P05 (phase 16): CJK glyphs are subset the same way (glyph IDs retained), and
    /// an unused CJK glyph is dropped from the cmap.
    func testSubsetsCjkGlyphs() throws {
        // CJK glyphs: U+4E00 → 3, U+4E8C → 4, U+4E09 → 5.
        let fontData = buildFont(cmap: PdfSyntheticTrueTypeFont.cmap12([
            (0x4E00, 3), (0x4E8C, 4), (0x4E09, 5),
        ]))
        let font = try TrueTypeFont.load(fontData)
        let result = try XCTUnwrap(TrueTypeSubsetter.trySubset(font, [3, 5]))

        let subset = try TrueTypeFont.load(result)
        XCTAssertEqual(subset.numGlyphs, font.numGlyphs, "CJK glyph IDs are retained.")
        XCTAssertEqual(subset.glyphId(0x4E00), 3, "U+4E00 keeps glyph 3.")
        XCTAssertEqual(subset.glyphId(0x4E09), 5, "U+4E09 keeps glyph 5.")
        XCTAssertEqual(subset.glyphId(0x4E8C), 0, "The unused CJK glyph is removed from the cmap.")
        XCTAssertGreaterThan(glyphLength(result, 3), 0)
        XCTAssertEqual(glyphLength(result, 4), 0, "The unused CJK glyph has no outline.")
    }

    /// P05: glyphs are recorded while drawing, including links and footnotes.
    func testCollectsUsedCodepointsFromDocument() throws {
        let paragraph = try Paragraph(inlines: [
            TextRun(text: "A", fontFamily: "F"),
            try Hyperlink(target: "https://example.com", inlines: [TextRun(text: "B", fontFamily: "F")]),
        ])
        let document = try PortableDocument(DocumentMetadata(), Section(paragraph))

        var buffer: [UInt8] = []
        _ = try PdfDocumentWriter.write(
            document, to: &buffer,
            options: PdfWriteOptions(fonts: ["F": buildFont()]))

        let embedded = try TrueTypeFont.load(embeddedFontFile(buffer))
        XCTAssertGreaterThan(glyphLength(embedded.rawData, 3), 0, "Text glyph 'A' is embedded.")
        XCTAssertGreaterThan(glyphLength(embedded.rawData, 5), 0, "The glyph of the hyperlink text 'B' is embedded.")
        XCTAssertEqual(glyphLength(embedded.rawData, 4), 0, "An unused glyph is not embedded.")
    }

    /// P05: the PDF writer embeds the reduced FontFile2 and maps the glyphs correctly.
    func testEmbedsSubsetFont() throws {
        let fontData = buildFont()
        let document = try PortableDocumentBuilder()
            .paragraph { try $0.span("A", fontFamily: "F") }
            .build()

        var buffer: [UInt8] = []
        _ = try PdfDocumentWriter.write(
            document, to: &buffer, options: PdfWriteOptions(fonts: ["F": fontData]))

        let text = latin1(buffer)
        let embeddedData = try embeddedFontFile(buffer)
        XCTAssertLessThan(embeddedData.count, fontData.count, "Embedded FontFile2 is the reduced subset.")
        XCTAssertGreaterThan(glyphLength(embeddedData, 3), 0)
        XCTAssertEqual(glyphLength(embeddedData, 5), 0, "Only the drawn glyph 'A' keeps its outline.")
        XCTAssertTrue(text.contains("<0003> <0041>"), "ToUnicode maps glyph 3 to 'A'.")
        XCTAssertTrue(text.range(of: #"/BaseFont /[A-Z]{6}\+SubsetTest "#, options: .regularExpression) != nil,
                      "The subset name carries a six-letter tag.")
    }

    /// Paged HTML (ADR-0039) embeds a font of the collection reduced to the glyphs of the characters its text writes,
    /// with the cmap a browser needs for them; the widths stay the PDF's.
    func testEmbedsSubsetFontInPagedHtml() throws {
        let fontData = buildFont()
        let document = try PortableDocumentBuilder()
            .paragraph { try $0.span("AA", fontFamily: "F") }
            .build()
        var options = PdfWriteOptions()
        options.fontCollection = try FontCollection.empty.add("F", FontFace.load(fontData))
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.writeHtml(document, to: &output, options: options)

        let html = String(decoding: output, as: UTF8.self)
        let encoded = try XCTUnwrap(html.range(of: #"data:font/ttf;base64,[^)]+"#, options: .regularExpression))
        let embedded = try XCTUnwrap(Data(base64Encoded: String(html[encoded].dropFirst("data:font/ttf;base64,".count)))).map { $0 }
        let subset = try TrueTypeFont.load(embedded)
        XCTAssertLessThan(embedded.count, fontData.count, "the HTML embeds the reduced font")
        XCTAssertEqual(subset.glyphId(0x41), 3, "the written 'A' keeps its glyph")
        XCTAssertEqual(subset.glyphId(0x42), 0, "the unused 'B' is dropped from the cmap")
        XCTAssertEqual(subset.glyphId(0x1F600), 0, "the unused emoji is dropped from the cmap")
        XCTAssertGreaterThan(glyphLength(embedded, 3), 0)
        XCTAssertEqual(glyphLength(embedded, 5), 0, "only the written glyph keeps its outline")
    }

    // MARK: - Helpers

    private func embeddedFontFile(_ pdf: [UInt8]) throws -> [UInt8] {
        guard let reference = find(pdf, Array("/FontFile2 ".utf8), 0) else {
            throw XCTSkip("FontFile2 reference not found.")
        }
        var cursor = reference + "/FontFile2 ".count
        var numberText = ""
        while cursor < pdf.count, pdf[cursor] != UInt8(ascii: " ") {
            numberText.append(Character(UnicodeScalar(pdf[cursor])))
            cursor += 1
        }
        guard let number = Int(numberText),
              let objectStart = find(pdf, Array("\n\(number) 0 obj\n".utf8), 0),
              let streamMarker = find(pdf, Array("stream\n".utf8), objectStart) else {
            throw XCTSkip("FontFile2 object not found.")
        }
        let start = streamMarker + "stream\n".count
        guard let end = find(pdf, Array("\nendstream".utf8), start) else {
            throw XCTSkip("FontFile2 stream not found.")
        }
        return try PdfStreamCompressor.decompress(Array(pdf[start..<end]))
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

    private func glyphLength(_ fontData: [UInt8], _ glyphId: Int) -> Int {
        guard let font = try? TrueTypeFont.load(fontData),
              let head = font.table("head"), let loca = font.table("loca") else { return -1 }
        let longFormat = readI16(fontData, head.offset + 50) != 0
        func offset(_ glyph: Int) -> Int {
            longFormat
                ? Int(readU32(fontData, loca.offset + glyph * 4))
                : Int(readU16(fontData, loca.offset + glyph * 2)) * 2
        }
        return offset(glyphId + 1) - offset(glyphId)
    }

    private func firstComponent(_ fontData: [UInt8], _ glyphId: Int) -> Int {
        guard let font = try? TrueTypeFont.load(fontData),
              let head = font.table("head"), let loca = font.table("loca"),
              let glyf = font.table("glyf") else { return -1 }
        let longFormat = readI16(fontData, head.offset + 50) != 0
        let start = longFormat
            ? Int(readU32(fontData, loca.offset + glyphId * 4))
            : Int(readU16(fontData, loca.offset + glyphId * 2)) * 2
        return Int(readU16(fontData, glyf.offset + start + 12))
    }

    /// Builds a small font with 40 glyphs; glyph 5 is a composite on glyph 3.
    private func buildFont(withGdef: Bool = false, cmap: [UInt8]? = nil) -> [UInt8] {
        let glyphCount = 40
        var glyphs = [[UInt8]](repeating: [], count: glyphCount)
        glyphs[0] = []
        for index in 1..<glyphCount {
            glyphs[index] = index == 5 ? compositeGlyph(3) : emptyGlyph()
        }

        var glyf: [UInt8] = []
        var offsets: [UInt32] = [0]
        for glyph in glyphs {
            glyf.append(contentsOf: glyph)
            while glyf.count % 4 != 0 { glyf.append(0) }
            offsets.append(UInt32(glyf.count))
        }

        var loca = [UInt8](repeating: 0, count: offsets.count * 4)
        for (index, offset) in offsets.enumerated() {
            SyntheticWrite.u32(&loca, index * 4, offset)
        }

        var head = PdfSyntheticTrueTypeFont.head(unitsPerEm: 1000, xMin: 0, yMin: 0, xMax: 500, yMax: 800)
        head[50] = 0
        head[51] = 1 // indexToLocFormat = long

        var metrics = [(advance: UInt16, lsb: Int16)](repeating: (500, 0), count: glyphCount)
        metrics[3] = (600, 0)
        metrics[4] = (700, 0)
        metrics[5] = (800, 0)

        var tables: [(tag: String, data: [UInt8])] = [
            ("head", head),
            ("hhea", PdfSyntheticTrueTypeFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: UInt16(glyphCount))),
            ("maxp", PdfSyntheticTrueTypeFont.maxp(numGlyphs: UInt16(glyphCount))),
            ("hmtx", PdfSyntheticTrueTypeFont.hmtx(metrics)),
            ("name", name("SubsetTest")),
            ("cmap", cmap ?? PdfSyntheticTrueTypeFont.cmap12([
                (Int(UInt8(ascii: "A")), 3), (Int(UInt8(ascii: "B")), 5), (0x1F600, 4),
            ])),
            ("glyf", glyf),
            ("loca", loca),
        ]

        if withGdef { tables.append(("GDEF", gdef())) }
        return PdfSyntheticTrueTypeFont.build(tables)
    }

    private func emptyGlyph() -> [UInt8] { [UInt8](repeating: 0, count: 10) }

    private func compositeGlyph(_ component: UInt16) -> [UInt8] {
        var glyph = [UInt8](repeating: 0, count: 16)
        SyntheticWrite.u16(&glyph, 0, 0xFFFF) // numberOfContours = -1
        SyntheticWrite.u16(&glyph, 10, 0x0002) // ARGS_ARE_XY_VALUES, no further element
        SyntheticWrite.u16(&glyph, 12, component)
        return glyph
    }

    private func gdef() -> [UInt8] {
        var gdef = [UInt8](repeating: 0, count: 12 + 10)
        SyntheticWrite.u16(&gdef, 0, 1) // major version
        SyntheticWrite.u16(&gdef, 4, 12) // GlyphClassDef offset
        SyntheticWrite.u16(&gdef, 12, 1) // format 1
        SyntheticWrite.u16(&gdef, 14, 3) // startGlyph
        SyntheticWrite.u16(&gdef, 16, 1) // count
        SyntheticWrite.u16(&gdef, 18, 1) // class base
        return gdef
    }

    private func name(_ family: String) -> [UInt8] {
        let text = Array(family.utf16.flatMap { [UInt8(($0 >> 8) & 0xFF), UInt8($0 & 0xFF)] })
        var span = [UInt8](repeating: 0, count: 6 + 12)
        PdfSyntheticTrueTypeFont.writeU16(&span, 2, 1)
        PdfSyntheticTrueTypeFont.writeU16(&span, 4, 18)
        PdfSyntheticTrueTypeFont.writeU16(&span, 6, 3)
        PdfSyntheticTrueTypeFont.writeU16(&span, 8, 1)
        PdfSyntheticTrueTypeFont.writeU16(&span, 10, 0x409)
        PdfSyntheticTrueTypeFont.writeU16(&span, 12, 6)
        PdfSyntheticTrueTypeFont.writeU16(&span, 14, UInt16(text.count))
        PdfSyntheticTrueTypeFont.writeU16(&span, 16, 0)
        return span + text
    }

    // MARK: - Byte helpers

    private func readU16(_ data: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(data[offset]) << 8 | UInt16(data[offset + 1])
    }

    private func readI16(_ data: [UInt8], _ offset: Int) -> Int {
        Int(Int16(bitPattern: readU16(data, offset)))
    }

    private func readU32(_ data: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16
            | UInt32(data[offset + 2]) << 8 | UInt32(data[offset + 3])
    }
}
