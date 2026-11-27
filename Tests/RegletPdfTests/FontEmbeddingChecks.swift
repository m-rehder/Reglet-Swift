import Foundation
import XCTest
@testable import RegletCore
@testable import RegletDocx
import RegletFonts
import RegletOdt
import RegletXml

/// Embedding fonts in DOCX and ODT (port of the .NET `FontEmbeddingChecks`).
final class FontEmbeddingChecks: XCTestCase {
    /// A small font with a few empty glyphs and the family name "Hallo Sans".
    private func fontBytes() -> [UInt8] {
        let count = 6
        var glyf: [UInt8] = []
        var offsets: [UInt32] = [0]
        for _ in 0..<count {
            glyf.append(contentsOf: [UInt8](repeating: 0, count: 10))
            while glyf.count % 4 != 0 { glyf.append(0) }
            offsets.append(UInt32(glyf.count))
        }
        var loca = [UInt8](repeating: 0, count: offsets.count * 4)
        for (index, offset) in offsets.enumerated() { SyntheticWrite.u32(&loca, index * 4, offset) }
        var head = PdfSyntheticTrueTypeFont.head(unitsPerEm: 1000, xMin: 0, yMin: 0, xMax: 500, yMax: 800)
        head[50] = 0
        head[51] = 1
        let text = Array("Hallo Sans".utf16.flatMap { [UInt8(($0 >> 8) & 0xFF), UInt8($0 & 0xFF)] })
        var name = [UInt8](repeating: 0, count: 6 + 12)
        PdfSyntheticTrueTypeFont.writeU16(&name, 2, 1)
        PdfSyntheticTrueTypeFont.writeU16(&name, 4, 18)
        PdfSyntheticTrueTypeFont.writeU16(&name, 6, 3)
        PdfSyntheticTrueTypeFont.writeU16(&name, 8, 1)
        PdfSyntheticTrueTypeFont.writeU16(&name, 10, 0x409)
        PdfSyntheticTrueTypeFont.writeU16(&name, 12, 1)
        PdfSyntheticTrueTypeFont.writeU16(&name, 14, UInt16(text.count))
        PdfSyntheticTrueTypeFont.writeU16(&name, 16, 0)
        let metrics = [(advance: UInt16, lsb: Int16)](repeating: (500, 0), count: count)
        return PdfSyntheticTrueTypeFont.build([
            ("head", head),
            ("hhea", PdfSyntheticTrueTypeFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: UInt16(count))),
            ("maxp", PdfSyntheticTrueTypeFont.maxp(numGlyphs: UInt16(count))),
            ("hmtx", PdfSyntheticTrueTypeFont.hmtx(metrics)),
            ("name", name + text),
            ("cmap", PdfSyntheticTrueTypeFont.cmap12([(Int(UInt8(ascii: "H")), 3)])),
            ("glyf", glyf),
            ("loca", loca),
        ])
    }

    private func sample() throws -> (document: PortableDocument, fonts: FontCollection, bytes: [UInt8]) {
        let bytes = fontBytes()
        let fonts = try FontCollection.empty.add("Hallo Sans", FontFace.load(bytes))
        let document = try PortableDocument(
            DocumentMetadata(),
            Section(blocks: [Paragraph(TextRun(text: "Hallo", fontFamily: "Hallo Sans"))]))
        return (document, fonts, bytes)
    }

    private func entry(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(package).read(name)), as: UTF8.self)
    }

    func testObfuscationIsItsOwnInverse() {
        let data = (0..<100).map { UInt8($0) }
        let key = MD5Key.sample
        let once = DocxFontEmbedding.obfuscate(data, key)
        XCTAssertNotEqual(Array(once[0..<32]), Array(data[0..<32]))
        XCTAssertEqual(Array(once[32...]), Array(data[32...]))
        XCTAssertEqual(DocxFontEmbedding.obfuscate(once, key), data)
    }

    func testEmbedsInDocx() throws {
        let (document, fonts, bytes) = try sample()
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &output, options: DocxWriteOptions(embeddedFonts: fonts))
        let table = try entry(output, "word/fontTable.xml")
        XCTAssertTrue(table.contains("w:name=\"Hallo Sans\"") && table.contains("embedRegular"))
        XCTAssertTrue(try entry(output, "word/settings.xml").contains("embedTrueTypeFonts"))
        XCTAssertTrue(try entry(output, "[Content_Types].xml").contains("obfuscatedFont"))
        XCTAssertTrue(try entry(output, "word/_rels/fontTable.xml.rels").contains("fonts/font1.odttf"))
        // The stored file de-obfuscates to the font with the GUID of w:fontKey.
        let range = try XCTUnwrap(table.range(of: "fontKey=\"\\{[^\"]+\\}\"", options: .regularExpression))
        let braced = table[range].dropFirst("fontKey=\"".count).dropLast()
        let hex = braced.filter { $0.isHexDigit }
        let stored = try XCTUnwrap(try ZipReader(output).read("word/fonts/font1.odttf"))
        // Undo the XOR with the key bytes derived from the written GUID string.
        var key = [UInt8](repeating: 0, count: 16)
        let digits = Array(hex)
        for index in 0..<16 { key[15 - index] = UInt8(String(digits[index * 2..<index * 2 + 2]), radix: 16)! }
        var plain = stored
        for index in 0..<32 { plain[index] ^= key[index % 16] }
        XCTAssertEqual(plain, bytes)
    }

    func testEmbedsInOdt() throws {
        let (document, fonts, bytes) = try sample()
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(document, to: &output, options: OdtWriteOptions(embeddedFonts: fonts))
        XCTAssertTrue(try entry(output, "content.xml").contains("Fonts/font1.ttf"))
        XCTAssertTrue(try entry(output, "META-INF/manifest.xml").contains("full-path=\"Fonts/font1.ttf\""))
        XCTAssertEqual(try ZipReader(output).read("Fonts/font1.ttf"), bytes)
    }

    func testWritesNothingWithoutFonts() throws {
        let (document, _, _) = try sample()
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &output)
        XCTAssertNil(try ZipReader(output).read("word/fontTable.xml"))
    }
}

private enum MD5Key {
    static let sample: [UInt8] = [0x44, 0x33, 0x22, 0x11, 0x66, 0x55, 0x88, 0x77, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF, 0x00]
}
