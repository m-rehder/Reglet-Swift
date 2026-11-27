import Foundation

/// Synthetic TrueType font with GSUB/GPOS/GDEF layout tables for the shaping
/// tests. Mirrors the .NET `ShapingChecks` helpers so the same font bytes can be
/// fed to both writers. Kept local to the PDF test target.
enum PdfShapingFixture {
    // MARK: - Synthetic layout tables (port of the .NET OtBuilder)

    final class OtBuilder {
        var bytes: [UInt8] = []
        var position: Int { bytes.count }

        @discardableResult func u16(_ value: Int) -> Int {
            let position = bytes.count
            bytes.append(UInt8((value >> 8) & 0xFF))
            bytes.append(UInt8(value & 0xFF))
            return position
        }

        func i16(_ value: Int16) { u16(Int(value)) }

        func u32(_ value: Int) {
            bytes.append(UInt8((value >> 24) & 0xFF))
            bytes.append(UInt8((value >> 16) & 0xFF))
            bytes.append(UInt8((value >> 8) & 0xFF))
            bytes.append(UInt8(value & 0xFF))
        }

        func tag(_ value: String) { bytes.append(contentsOf: Array(value.utf8)) }
        func data(_ value: [UInt8]) { bytes.append(contentsOf: value) }

        func patch(_ position: Int, _ value: Int) {
            bytes[position] = UInt8((value >> 8) & 0xFF)
            bytes[position + 1] = UInt8(value & 0xFF)
        }
    }

    /// A GSUB/GPOS table with a script, a feature and a lookup.
    static func layoutTable(
        script: String, feature: String, lookupType: Int, lookupData: [UInt8]
    ) -> [UInt8] {
        let b = OtBuilder()
        b.u32(0x0001_0000)
        let pScript = b.u16(0)
        let pFeature = b.u16(0)
        let pLookup = b.u16(0)

        b.patch(pScript, b.position)
        let scriptList = b.position
        b.u16(1)
        b.tag(script)
        let pScriptOff = b.u16(0)
        b.patch(pScriptOff, b.position - scriptList)

        let scriptTable = b.position
        let pDefault = b.u16(0)
        b.u16(0)
        b.patch(pDefault, b.position - scriptTable)

        b.u16(0)
        b.u16(0xFFFF)
        b.u16(1)
        b.u16(0)

        b.patch(pFeature, b.position)
        let featureList = b.position
        b.u16(1)
        b.tag(feature)
        let pFeatureOff = b.u16(0)
        b.patch(pFeatureOff, b.position - featureList)

        b.u16(0)
        b.u16(1)
        b.u16(0)

        b.patch(pLookup, b.position)
        let lookupList = b.position
        b.u16(1)
        let pLookupOff = b.u16(0)
        b.patch(pLookupOff, b.position - lookupList)

        let lookup = b.position
        b.u16(lookupType)
        b.u16(0)
        b.u16(1)
        let pSubtable = b.u16(0)
        b.patch(pSubtable, b.position - lookup)
        b.data(lookupData)
        return b.bytes
    }

    /// LigatureSubst (GSUB 4) for exactly one pair.
    static func ligatureSubtable(first: Int, second: Int, ligature: Int) -> [UInt8] {
        let b = OtBuilder()
        let subtable = b.position
        b.u16(1)
        let pCoverage = b.u16(0)
        b.u16(1)
        let pSet = b.u16(0)
        b.patch(pCoverage, b.position - subtable)
        b.u16(1)
        b.u16(1)
        b.u16(first)
        b.patch(pSet, b.position - subtable)

        let set = b.position
        b.u16(1)
        let pLigature = b.u16(0)
        b.patch(pLigature, b.position - set)
        b.u16(ligature)
        b.u16(2)
        b.u16(second)
        return b.bytes
    }

    /// SingleSubst (GSUB 1, format 2) for exactly one glyph.
    static func singleSubtable(from: Int, to: Int) -> [UInt8] {
        let b = OtBuilder()
        let subtable = b.position
        b.u16(2)
        let pCoverage = b.u16(0)
        b.u16(1)
        b.u16(to)
        b.patch(pCoverage, b.position - subtable)
        b.u16(1)
        b.u16(1)
        b.u16(from)
        return b.bytes
    }

    /// cmap format 12 with individual code point/glyph groups.
    static func cmap12Mapped(_ mappings: (code: Int, glyph: Int)...) -> [UInt8] {
        cmap12Mapped(mappings)
    }

    static func cmap12Mapped(_ mappings: [(code: Int, glyph: Int)]) -> [UInt8] {
        let ordered = mappings.sorted { $0.code < $1.code }
        let b = OtBuilder()
        b.u16(0)
        b.u16(1)
        b.u16(3)
        b.u16(10)
        b.u32(12)
        b.u16(12)
        b.u16(0)
        b.u32(16 + ordered.count * 12)
        b.u32(0)
        b.u32(ordered.count)
        for mapping in ordered {
            b.u32(mapping.code)
            b.u32(mapping.code)
            b.u32(mapping.glyph)
        }
        return b.bytes
    }

    /// PairPos (GPOS 2, format 1) for exactly one pair.
    static func pairPosSubtable(first: Int, second: Int, xAdvance: Int16, xPlacement: Int16) -> [UInt8] {
        let b = OtBuilder()
        let subtable = b.position
        b.u16(1)
        let pCoverage = b.u16(0)
        b.u16(0x0005)
        b.u16(0x0000)
        b.u16(1)
        let pPairSet = b.u16(0)
        b.patch(pCoverage, b.position - subtable)
        b.u16(1)
        b.u16(1)
        b.u16(first)
        b.patch(pPairSet, b.position - subtable)

        b.u16(1)
        b.u16(second)
        b.i16(xPlacement)
        b.i16(xAdvance)
        return b.bytes
    }

    /// GDEF with a GlyphClassDef (format 1) of glyph/class pairs.
    static func gdef(_ classes: (glyph: Int, class: Int)...) -> [UInt8] {
        gdef(classes)
    }

    static func gdef(_ classes: [(glyph: Int, class: Int)]) -> [UInt8] {
        let b = OtBuilder()
        b.u16(1)
        b.u16(0)
        let pClassDef = b.u16(0)
        b.u16(0)
        b.u16(0)
        b.u16(0)
        b.patch(pClassDef, b.position)

        let maxGlyph = classes.map(\.glyph).max() ?? 0
        b.u16(1)
        b.u16(0)
        b.u16(maxGlyph + 1)
        for glyph in 0...maxGlyph {
            let entry = classes.first { $0.glyph == glyph }
            b.u16(entry?.class ?? 0)
        }
        return b.bytes
    }

    /// The 6-glyph shaping font (hmtx: A/B/C=500, f=600, i=300, ligature=700).
    static func font(
        gsub: [UInt8]? = nil, gpos: [UInt8]? = nil, gdef: [UInt8]? = nil, cmap: [UInt8]? = nil
    ) -> [UInt8] {
        var tables: [(tag: String, data: [UInt8])] = [
            ("head", PdfSyntheticTrueTypeFont.head(unitsPerEm: 1000, xMin: 0, yMin: 0, xMax: 500, yMax: 800)),
            ("hhea", PdfSyntheticTrueTypeFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: 6)),
            ("maxp", PdfSyntheticTrueTypeFont.maxp(numGlyphs: 6)),
            ("hmtx", PdfSyntheticTrueTypeFont.hmtx([
                (500, 0), (500, 0), (500, 0), (600, 0), (300, 0), (700, 0),
            ])),
            ("name", name("ShapingTest")),
            ("cmap", cmap ?? PdfSyntheticTrueTypeFont.cmap12([(Int(UInt8(ascii: "A")), 3)])),
        ]
        if let gsub { tables.append(("GSUB", gsub)) }
        if let gpos { tables.append(("GPOS", gpos)) }
        if let gdef { tables.append(("GDEF", gdef)) }
        return PdfSyntheticTrueTypeFont.build(tables)
    }

    /// The "fi" ligature font used by the .NET parity test (f=3, i=4 → ligature 5).
    static func ligatureFont() -> [UInt8] {
        font(
            gsub: layoutTable(
                script: "latn", feature: "liga", lookupType: 4,
                lookupData: ligatureSubtable(first: 3, second: 4, ligature: 5)),
            cmap: cmap12Mapped(
                (Int(UInt8(ascii: "f")), 3), (Int(UInt8(ascii: "i")), 4),
                (Int(UInt8(ascii: "A")), 3)))
    }

    static func name(_ postScript: String) -> [UInt8] {
        let text = Array(postScript.utf16.flatMap { [UInt8(($0 >> 8) & 0xFF), UInt8($0 & 0xFF)] })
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
}
