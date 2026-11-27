import Foundation
import XCTest
@testable import RegletFonts

/// Builds synthetic sfnt structures for the TrueType tests, mirroring the .NET
/// `SyntheticTrueTypeFont` used by the compatibility suite.
enum SyntheticTrueTypeFont {
    static func build(_ tables: [(tag: String, data: [UInt8])]) -> [UInt8] {
        build(version: 0x0001_0000, tables)
    }

    static func build(version: UInt32, _ tables: [(tag: String, data: [UInt8])]) -> [UInt8] {
        var font = [UInt8](repeating: 0, count: 12 + tables.count * 16)
        writeU32(&font, 0, version)
        writeU16(&font, 4, UInt16(tables.count))

        var offset = 12 + tables.count * 16
        font.append(contentsOf: [UInt8](repeating: 0, count: tables.reduce(0) { $0 + $1.data.count }))
        for (index, table) in tables.enumerated() {
            let record = 12 + index * 16
            let tag = Array(table.tag.utf8)
            for byte in 0..<4 { font[record + byte] = tag[byte] }
            writeU32(&font, record + 8, UInt32(offset))
            writeU32(&font, record + 12, UInt32(table.data.count))
            for (byteIndex, byte) in table.data.enumerated() { font[offset + byteIndex] = byte }
            offset += table.data.count
        }
        return font
    }

    static func head(unitsPerEm: Int, xMin: Int16, yMin: Int16, xMax: Int16, yMax: Int16) -> [UInt8] {
        var head = [UInt8](repeating: 0, count: 54)
        writeU16(&head, 18, UInt16(unitsPerEm))
        writeI16(&head, 36, xMin)
        writeI16(&head, 38, yMin)
        writeI16(&head, 40, xMax)
        writeI16(&head, 42, yMax)
        return head
    }

    static func hhea(ascender: Int16, descender: Int16, lineGap: Int16, numberOfHMetrics: UInt16) -> [UInt8] {
        var hhea = [UInt8](repeating: 0, count: 36)
        writeI16(&hhea, 4, ascender)
        writeI16(&hhea, 6, descender)
        writeI16(&hhea, 8, lineGap)
        writeU16(&hhea, 34, numberOfHMetrics)
        return hhea
    }

    static func maxp(numGlyphs: UInt16) -> [UInt8] {
        var maxp = [UInt8](repeating: 0, count: 6)
        writeU16(&maxp, 4, numGlyphs)
        return maxp
    }

    static func hmtx(_ metrics: [(advance: UInt16, lsb: Int16)]) -> [UInt8] {
        var hmtx = [UInt8](repeating: 0, count: metrics.count * 4)
        for (index, metric) in metrics.enumerated() {
            writeU16(&hmtx, index * 4, metric.advance)
            writeI16(&hmtx, index * 4 + 2, metric.lsb)
        }
        return hmtx
    }

    static func cmap12(_ mappings: [(code: Int, glyph: UInt16)]) -> [UInt8] {
        let ordered = mappings.sorted { $0.code < $1.code }
        var cmap = [UInt8](repeating: 0, count: 28 + ordered.count * 12)
        writeU16(&cmap, 2, 1)
        writeU16(&cmap, 4, 3)
        writeU16(&cmap, 6, 10)
        writeU32(&cmap, 8, 12)
        writeU16(&cmap, 12, 12)
        writeU32(&cmap, 16, UInt32(16 + ordered.count * 12))
        writeU32(&cmap, 24, UInt32(ordered.count))
        for (index, mapping) in ordered.enumerated() {
            let group = 28 + index * 12
            writeU32(&cmap, group, UInt32(mapping.code))
            writeU32(&cmap, group + 4, UInt32(mapping.code))
            writeU32(&cmap, group + 8, UInt32(mapping.glyph))
        }
        return cmap
    }

    private static func writeU16(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 1] = UInt8(value & 0xFF)
    }

    private static func writeI16(_ bytes: inout [UInt8], _ offset: Int, _ value: Int16) {
        writeU16(&bytes, offset, UInt16(bitPattern: value))
    }

    private static func writeU32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        bytes[offset] = UInt8((value >> 24) & 0xFF)
        bytes[offset + 1] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 3] = UInt8(value & 0xFF)
    }
}

/// Builds a complete glyf-based font with 40 empty glyphs. cmap format 12:
/// 'A'–'D' → 3–6, '0'–'9' → 10–19, '.' → 20, '•' → 21.
enum SyntheticFont {
    static let glyphCount = 40

    static func build(
        family: String,
        style: String,
        weight: Int = 400,
        fsSelection: UInt16 = 0x40,
        fsType: UInt16 = 0,
        withOs2: Bool = true,
        os2Length: Int = 78
    ) -> [UInt8] {
        var head = SyntheticTrueTypeFont.head(unitsPerEm: 1000, xMin: 0, yMin: -200, xMax: 600, yMax: 800)
        head[50] = 0
        head[51] = 1 // indexToLocFormat = long

        let metrics = Array(repeating: (advance: UInt16(500), lsb: Int16(0)), count: glyphCount)
        var mappings: [(code: Int, glyph: UInt16)] = [
            (Int(UInt8(ascii: "A")), 3), (Int(UInt8(ascii: "B")), 4),
            (Int(UInt8(ascii: "C")), 5), (Int(UInt8(ascii: "D")), 6),
            (Int(UInt8(ascii: ".")), 20), (0x2022, 21),
        ]
        for digit in 0..<10 {
            mappings.append((Int(UInt8(ascii: "0")) + digit, UInt16(10 + digit)))
        }

        var tables: [(tag: String, data: [UInt8])] = [
            ("head", head),
            ("hhea", SyntheticTrueTypeFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: UInt16(glyphCount))),
            ("maxp", SyntheticTrueTypeFont.maxp(numGlyphs: UInt16(glyphCount))),
            ("hmtx", SyntheticTrueTypeFont.hmtx(metrics)),
            ("name", names(family: family, style: style)),
            ("cmap", SyntheticTrueTypeFont.cmap12(mappings)),
        ]

        if withOs2 {
            var os2 = [UInt8](repeating: 0, count: os2Length)
            if os2Length >= 64 {
                writeU16(&os2, 4, UInt16(weight))
                writeU16(&os2, 8, fsType)
                writeU16(&os2, 62, fsSelection)
            }
            tables.append(("OS/2", os2))
        }

        return SyntheticTrueTypeFont.build(tables)
    }

    static func withVersion(_ version: UInt32) -> [UInt8] {
        SyntheticTrueTypeFont.build(version: version, [("head", [UInt8](repeating: 0, count: 54))])
    }

    private static func names(family: String, style: String) -> [UInt8] {
        let postScript = family.replacingOccurrences(of: " ", with: "")
            + (style == "Regular" ? "" : "-" + style.replacingOccurrences(of: " ", with: ""))
        let entries: [(id: UInt16, text: [UInt8])] = [
            (1, utf16BE(family)),
            (2, utf16BE(style)),
            (6, utf16BE(postScript)),
        ]
        let storageOffset = 6 + entries.count * 12
        var span = [UInt8](repeating: 0, count: storageOffset)
        writeU16(&span, 2, UInt16(entries.count))
        writeU16(&span, 4, UInt16(storageOffset))

        var stringOffset = 0
        for (index, entry) in entries.enumerated() {
            let record = 6 + index * 12
            writeU16(&span, record, 3)
            writeU16(&span, record + 2, 1)
            writeU16(&span, record + 4, 0x409)
            writeU16(&span, record + 6, entry.id)
            writeU16(&span, record + 8, UInt16(entry.text.count))
            writeU16(&span, record + 10, UInt16(stringOffset))
            stringOffset += entry.text.count
        }
        return span + entries.flatMap(\.text)
    }

    private static func utf16BE(_ text: String) -> [UInt8] {
        var result = [UInt8]()
        for unit in text.utf16 {
            result.append(UInt8((unit >> 8) & 0xFF))
            result.append(UInt8(unit & 0xFF))
        }
        return result
    }

    private static func writeU16(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 1] = UInt8(value & 0xFF)
    }
}
