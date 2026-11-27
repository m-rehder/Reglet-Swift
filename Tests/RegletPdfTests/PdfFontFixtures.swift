import Foundation

/// Minimal synthetic sfnt builder for the PDF font tests. Mirrors the .NET
/// `SyntheticTrueTypeFont` used by the compatibility suite. Kept local to the PDF
/// test target because test targets cannot import each other.
enum PdfSyntheticTrueTypeFont {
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

    static func writeU16(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 1] = UInt8(value & 0xFF)
    }

    static func writeI16(_ bytes: inout [UInt8], _ offset: Int, _ value: Int16) {
        writeU16(&bytes, offset, UInt16(bitPattern: value))
    }

    /// The .NET `SyntheticTrueTypeFont.Name` (Windows/Unicode name ID 6).
    static func name(_ postScriptName: String) -> [UInt8] {
        var text: [UInt8] = []
        for unit in postScriptName.utf16 {
            text.append(UInt8((unit >> 8) & 0xFF))
            text.append(UInt8(unit & 0xFF))
        }
        var name = [UInt8](repeating: 0, count: 18 + text.count)
        writeU16(&name, 2, 1)
        writeU16(&name, 4, 18)
        writeU16(&name, 6, 3)
        writeU16(&name, 8, 1)
        writeU16(&name, 10, 0x409)
        writeU16(&name, 12, 6)
        writeU16(&name, 14, UInt16(text.count))
        writeU16(&name, 16, 0)
        for (index, byte) in text.enumerated() { name[18 + index] = byte }
        return name
    }

    /// The .NET `SyntheticTrueTypeFont.Cmap4`: 'A'–'A' → glyph 3.
    static func cmap4() -> [UInt8] {
        var cmap = [UInt8](repeating: 0, count: 46)
        writeU16(&cmap, 2, 1)
        writeU16(&cmap, 4, 3)
        writeU16(&cmap, 6, 1)
        writeU32(&cmap, 8, 12)
        writeU16(&cmap, 12, 4)
        writeU16(&cmap, 14, 34)
        writeU16(&cmap, 18, 4)
        writeU16(&cmap, 26, UInt16(UInt8(ascii: "A")))
        writeU16(&cmap, 28, 0xFFFF)
        writeU16(&cmap, 32, UInt16(UInt8(ascii: "A")))
        writeU16(&cmap, 34, 0xFFFF)
        writeU16(&cmap, 38, 1)
        writeU16(&cmap, 40, 4)
        writeU16(&cmap, 44, 3)
        return cmap
    }

    static func writeU32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        bytes[offset] = UInt8((value >> 24) & 0xFF)
        bytes[offset + 1] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 3] = UInt8(value & 0xFF)
    }
}

/// Builds a complete glyf-based font with 40 empty glyphs. cmap format 12:
/// 'A'–'D' → 3–6, '0'–'9' → 10–19, '.' → 20, '•' → 21.
enum PdfSyntheticFont {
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
        // Glyph 0 is empty, the others are 12 bytes each (header without contours); loca in long format.
        let glyf = [UInt8](repeating: 0, count: (glyphCount - 1) * 12)
        var loca = [UInt8](repeating: 0, count: (glyphCount + 1) * 4)
        for index in 1...glyphCount {
            SyntheticWrite.u32(&loca, index * 4, UInt32((index - 1) * 12))
        }

        var head = PdfSyntheticTrueTypeFont.head(unitsPerEm: 1000, xMin: 0, yMin: -200, xMax: 600, yMax: 800)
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
            ("hhea", PdfSyntheticTrueTypeFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: UInt16(glyphCount))),
            ("maxp", PdfSyntheticTrueTypeFont.maxp(numGlyphs: UInt16(glyphCount))),
            ("hmtx", PdfSyntheticTrueTypeFont.hmtx(metrics)),
            ("name", names(family: family, style: style)),
            ("cmap", PdfSyntheticTrueTypeFont.cmap12(mappings)),
            ("glyf", glyf),
            ("loca", loca),
        ]

        if withOs2 {
            var os2 = [UInt8](repeating: 0, count: os2Length)
            if os2Length >= 64 {
                SyntheticWrite.u16(&os2, 4, UInt16(weight))
                SyntheticWrite.u16(&os2, 8, fsType)
                SyntheticWrite.u16(&os2, 62, fsSelection)
            }
            tables.append(("OS/2", os2))
        }

        return PdfSyntheticTrueTypeFont.build(tables)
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
        PdfSyntheticTrueTypeFont.writeU16(&span, 2, UInt16(entries.count))
        PdfSyntheticTrueTypeFont.writeU16(&span, 4, UInt16(storageOffset))

        var stringOffset = 0
        for (index, entry) in entries.enumerated() {
            let record = 6 + index * 12
            PdfSyntheticTrueTypeFont.writeU16(&span, record, 3)
            PdfSyntheticTrueTypeFont.writeU16(&span, record + 2, 1)
            PdfSyntheticTrueTypeFont.writeU16(&span, record + 4, 0x409)
            PdfSyntheticTrueTypeFont.writeU16(&span, record + 6, entry.id)
            PdfSyntheticTrueTypeFont.writeU16(&span, record + 8, UInt16(entry.text.count))
            PdfSyntheticTrueTypeFont.writeU16(&span, record + 10, UInt16(stringOffset))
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
}

/// A tiny synthetic font covering only "Hallo" (glyphs 3–6) for the PDF/A
/// checks. cmap format 12: H=3, a=4, l=5, o=6.
enum PdfHalloFont {
    static func build() -> [UInt8] {
        build(name: "PdfATest", [
            (Int(UInt8(ascii: "H")), 3), (Int(UInt8(ascii: "a")), 4),
            (Int(UInt8(ascii: "l")), 5), (Int(UInt8(ascii: "o")), 6),
        ])
    }

    /// A small font with its own name and character map (glyph ids 1 to 6).
    static func build(name family: String, _ characters: [(code: Int, glyph: UInt16)], codePages: UInt32? = nil) -> [UInt8] {
        let count = 7
        var glyf: [UInt8] = []
        var offsets: [UInt32] = [0]
        for _ in 0..<count {
            glyf.append(contentsOf: [UInt8](repeating: 0, count: 10))
            while glyf.count % 4 != 0 { glyf.append(0) }
            offsets.append(UInt32(glyf.count))
        }

        var loca = [UInt8](repeating: 0, count: offsets.count * 4)
        for (index, offset) in offsets.enumerated() {
            SyntheticWrite.u32(&loca, index * 4, offset)
        }

        var head = PdfSyntheticTrueTypeFont.head(unitsPerEm: 1000, xMin: 0, yMin: 0, xMax: 500, yMax: 800)
        SyntheticWrite.u16(&head, 50, 1) // indexToLocFormat = long
        let metrics = Array(repeating: (advance: UInt16(500), lsb: Int16(0)), count: count)
        var tables: [(tag: String, data: [UInt8])] = [
            ("head", head),
            ("hhea", PdfSyntheticTrueTypeFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: UInt16(count))),
            ("maxp", PdfSyntheticTrueTypeFont.maxp(numGlyphs: UInt16(count))),
            ("hmtx", PdfSyntheticTrueTypeFont.hmtx(metrics)),
            ("name", name(family)),
            ("cmap", PdfSyntheticTrueTypeFont.cmap12(characters)),
            ("glyf", glyf),
            ("loca", loca),
        ]
        if let codePages {
            // OS/2 version 1: Windows ascent 900, descent 300 and the code pages.
            var os2 = [UInt8](repeating: 0, count: 86)
            SyntheticWrite.u16(&os2, 0, 1)
            SyntheticWrite.u16(&os2, 4, 400)
            SyntheticWrite.u16(&os2, 74, 900)
            SyntheticWrite.u16(&os2, 76, 300)
            SyntheticWrite.u32(&os2, 78, codePages)
            tables.append(("OS/2", os2))
        }
        return PdfSyntheticTrueTypeFont.build(tables)
    }

    private static func name(_ family: String) -> [UInt8] {
        let entries: [(id: UInt16, text: [UInt8])] = [
            (1, utf16BE(family)), (2, utf16BE("Regular")), (6, utf16BE(family)),
        ]
        let storageOffset = 6 + entries.count * 12
        var span = [UInt8](repeating: 0, count: storageOffset)
        PdfSyntheticTrueTypeFont.writeU16(&span, 2, UInt16(entries.count))
        PdfSyntheticTrueTypeFont.writeU16(&span, 4, UInt16(storageOffset))
        var stringOffset = 0
        for (index, entry) in entries.enumerated() {
            let record = 6 + index * 12
            PdfSyntheticTrueTypeFont.writeU16(&span, record, 3)
            PdfSyntheticTrueTypeFont.writeU16(&span, record + 2, 1)
            PdfSyntheticTrueTypeFont.writeU16(&span, record + 4, 0x409)
            PdfSyntheticTrueTypeFont.writeU16(&span, record + 6, entry.id)
            PdfSyntheticTrueTypeFont.writeU16(&span, record + 8, UInt16(entry.text.count))
            PdfSyntheticTrueTypeFont.writeU16(&span, record + 10, UInt16(stringOffset))
            stringOffset += entry.text.count
        }
        return span + entries.flatMap(\.text)
    }

    private static func utf16BE(_ text: String) -> [UInt8] {
        var result: [UInt8] = []
        for unit in text.utf16 {
            result.append(UInt8((unit >> 8) & 0xFF))
            result.append(UInt8(unit & 0xFF))
        }
        return result
    }
}

/// Byte helpers for building font tables in the fixtures.
enum SyntheticWrite {
    static func u16(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 1] = UInt8(value & 0xFF)
    }

    static func u32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        bytes[offset] = UInt8((value >> 24) & 0xFF)
        bytes[offset + 1] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 3] = UInt8(value & 0xFF)
    }
}
