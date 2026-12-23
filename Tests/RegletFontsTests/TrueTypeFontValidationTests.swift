import Foundation
import XCTest
@testable import RegletFonts

/// Malformed-input hardening for the TrueType parser, mirroring the .NET
/// `MalformedInputChecks` intent.
final class TrueTypeFontValidationTests: XCTestCase {
    func testTruncatedTableDirectory() {
        // sfnt header claims 5 tables but the file ends immediately.
        var font = [UInt8](repeating: 0, count: 12)
        font[4] = 0; font[5] = 5
        XCTAssertThrowsError(try FontFace.load(font))
    }

    func testTableOutsideFile() {
        var font = SyntheticTrueTypeFont.build([("head", [UInt8](repeating: 0, count: 54))])
        // Point the head table's offset far beyond the file.
        font[12 + 8] = 0xFF
        font[12 + 9] = 0xFF
        font[12 + 10] = 0xFF
        font[12 + 11] = 0xFF
        XCTAssertThrowsError(try FontFace.load(font))
    }

    func testCmapFormat12GroupOverflow() {
        // A format 12 group whose glyph range would exceed UInt16.
        var cmap = [UInt8](repeating: 0, count: 52)
        writeU16(&cmap, 2, 1)
        writeU16(&cmap, 4, 3)
        writeU16(&cmap, 6, 10)
        writeU32(&cmap, 8, 12)
        writeU16(&cmap, 12, 12)
        writeU32(&cmap, 16, 40)
        writeU32(&cmap, 24, 1)
        writeU32(&cmap, 28, 0x100)
        writeU32(&cmap, 32, 0x10FFFF)
        writeU32(&cmap, 36, 0xFFFF)
        let font = SyntheticTrueTypeFont.build([
            ("head", SyntheticTrueTypeFont.head(unitsPerEm: 1000, xMin: 0, yMin: 0, xMax: 1, yMax: 1)),
            ("hhea", SyntheticTrueTypeFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: 1)),
            ("maxp", SyntheticTrueTypeFont.maxp(numGlyphs: 1)),
            ("hmtx", SyntheticTrueTypeFont.hmtx([(500, 0)])),
            ("cmap", cmap),
        ])
        XCTAssertThrowsError(try FontFace.load(font))
    }

    func testCmapFormat4Segments() throws {
        // '0'–'9' → 10–19 by the delta, 'A'–'C' → 3, 0, 5 by the glyph array, U+0410–U+0412 → 20–22, then the 0xFFFF segment.
        let words: [UInt16] = [
            0, 1, 3, 1, 0, 12, // one subtable at offset 12
            4, 54, 0, 8, 0, 0, 0,
            0x39, 0x43, 0x412, 0xFFFF, 0,
            0x30, 0x41, 0x410, 0xFFFF,
            UInt16(bitPattern: 10 - 0x30), 0, UInt16(bitPattern: 20 - 0x410), 1,
            0, 6, 0, 0,
            3, 0, 5,
        ]
        let font = try TrueTypeFont.load(SyntheticTrueTypeFont.build([
            ("head", SyntheticTrueTypeFont.head(unitsPerEm: 1000, xMin: 0, yMin: 0, xMax: 1, yMax: 1)),
            ("hhea", SyntheticTrueTypeFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: 1)),
            ("maxp", SyntheticTrueTypeFont.maxp(numGlyphs: 23)),
            ("hmtx", SyntheticTrueTypeFont.hmtx([(500, 0)])),
            ("cmap", words.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }),
        ]))
        var expected = (0..<10).map { (0x30 + $0, UInt16(10 + $0)) }
        expected += [(0x41, 3), (0x43, 5), (0x410, 20), (0x411, 21), (0x412, 22)]
        let mappings = font.enumerateMappings()
        XCTAssertEqual(mappings.map(\.codePoint), expected.map(\.0))
        XCTAssertEqual(mappings.map(\.glyphId), expected.map(\.1))
        // A single lookup gives the same for every code point, in the gaps and outside the plane too.
        let glyphs = Dictionary(uniqueKeysWithValues: expected)
        for codePoint in -1...0x10001 {
            XCTAssertEqual(font.glyphId(codePoint), glyphs[codePoint] ?? 0, "U+\(String(codePoint, radix: 16))")
        }
    }

    func testHmtxTooShort() {
        let font = SyntheticTrueTypeFont.build([
            ("head", SyntheticTrueTypeFont.head(unitsPerEm: 1000, xMin: 0, yMin: 0, xMax: 1, yMax: 1)),
            ("hhea", SyntheticTrueTypeFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: 100)),
            ("maxp", SyntheticTrueTypeFont.maxp(numGlyphs: 100)),
            ("hmtx", [0, 0, 0, 0]),
            ("cmap", SyntheticTrueTypeFont.cmap12([(65, 1)])),
        ])
        XCTAssertThrowsError(try FontFace.load(font))
    }

    func testInvalidUnitsPerEm() {
        var head = SyntheticTrueTypeFont.head(unitsPerEm: 8, xMin: 0, yMin: 0, xMax: 1, yMax: 1)
        head[0] = 0
        let font = SyntheticTrueTypeFont.build([
            ("head", head),
            ("hhea", SyntheticTrueTypeFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: 1)),
            ("maxp", SyntheticTrueTypeFont.maxp(numGlyphs: 1)),
            ("hmtx", SyntheticTrueTypeFont.hmtx([(500, 0)])),
            ("cmap", SyntheticTrueTypeFont.cmap12([(65, 1)])),
        ])
        XCTAssertThrowsError(try FontFace.load(font))
    }

    func testUnknownSfntVersion() {
        let font = SyntheticTrueTypeFont.build(version: 0xDEAD_BEEF, [("head", [UInt8](repeating: 0, count: 54))])
        XCTAssertThrowsError(try FontFace.load(font))
    }

    func testTtcRejected() {
        let font = SyntheticTrueTypeFont.build(version: 0x7474_6366, [("head", [UInt8](repeating: 0, count: 54))])
        XCTAssertThrowsError(try FontFace.load(font))
    }

    func testMalformedReturnsFontErrorNotCrash() {
        // Arbitrary bytes must never crash the parser.
        for seed in 0..<50 {
            var bytes = [UInt8](repeating: 0, count: 200)
            var state = UInt32(truncatingIfNeeded: seed &* 2_654_435_761 &+ 1)
            for index in bytes.indices {
                state = state &* 1_664_525 &+ 1_013_904_223
                bytes[index] = UInt8((state >> 24) & 0xFF)
            }
            // Keep a valid sfnt magic so parsing proceeds past the version check.
            bytes[0] = 0; bytes[1] = 1; bytes[2] = 0; bytes[3] = 0
            _ = try? FontFace.load(bytes)
        }
    }

    private func writeU16(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 1] = UInt8(value & 0xFF)
    }

    private func writeU32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        bytes[offset] = UInt8((value >> 24) & 0xFF)
        bytes[offset + 1] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 3] = UInt8(value & 0xFF)
    }
}
