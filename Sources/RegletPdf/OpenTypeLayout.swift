import Foundation
import RegletCore
import RegletFonts

/// Validating reader of the OpenType layout tables `GSUB`, `GPOS` and `GDEF`
/// (phase P, P01). Supports the lookup types needed for text shaping:
/// GSUB 1 (single), 4 (ligature) and GPOS 1 (single), 2 (pair) and 4 (mark base),
/// each including extension lookups (GSUB 7, GPOS 9).
///
/// The parser works exclusively on the font's raw data and reports damaged tables
/// as `RegletError.font` instead of silently failing.
final class OpenTypeLayout {
    static let scriptLatin = tag("latn")
    static let scriptArabic = tag("arab")
    static let scriptHebrew = tag("hebr")
    static let scriptDefault = tag("DFLT")

    static let featureLiga = tag("liga")
    static let featureRlig = tag("rlig")
    static let featureKern = tag("kern")
    static let featureIsol = tag("isol")
    static let featureInit = tag("init")
    static let featureMedi = tag("medi")
    static let featureFina = tag("fina")

    private static let emptyLookups: [Int] = []

    private let data: [UInt8]
    private let gsub: LayoutTable?
    private let gpos: LayoutTable?
    private let glyphClasses: [UInt16]?
    private let glyphClassCount: Int

    private init(
        data: [UInt8], gsub: LayoutTable?, gpos: LayoutTable?, glyphClasses: [UInt16]?,
        glyphClassCount: Int
    ) {
        self.data = data
        self.gsub = gsub
        self.gpos = gpos
        self.glyphClasses = glyphClasses
        self.glyphClassCount = glyphClassCount
    }

    /// True if a GSUB table is present and valid.
    var hasGsub: Bool { gsub != nil }
    /// True if a GPOS table is present and valid.
    var hasGpos: Bool { gpos != nil }
    /// True if a GDEF table with glyph classes is present.
    var hasGlyphClasses: Bool { glyphClasses != nil }

    /// Loads the layout tables of a font. Returns `nil` if none of the tables is
    /// present; throws `RegletError.font` for damaged tables.
    static func tryCreate(_ font: TrueTypeFont) throws -> OpenTypeLayout? {
        let data = font.rawData
        var gsub: LayoutTable?
        var gpos: LayoutTable?
        if let table = font.table("GSUB") {
            gsub = try LayoutTable.parse(data, table.offset, table.length, "GSUB")
        }
        if let table = font.table("GPOS") {
            gpos = try LayoutTable.parse(data, table.offset, table.length, "GPOS")
        }
        var glyphClasses: [UInt16]?
        var classCount = 0
        if let table = font.table("GDEF") {
            glyphClasses = try parseGlyphClasses(data, table.offset, table.length, &classCount)
        }

        if gsub == nil, gpos == nil, glyphClasses == nil {
            return nil
        }

        return OpenTypeLayout(
            data: data, gsub: gsub, gpos: gpos, glyphClasses: glyphClasses, glyphClassCount: classCount)
    }

    /// GDEF glyph class (1 base, 2 ligature, 3 mark, 4 component; 0 no class).
    func glyphClass(_ glyph: UInt16) -> Int {
        guard let glyphClasses, Int(glyph) < glyphClassCount else { return 0 }
        return Int(glyphClasses[Int(glyph)])
    }

    /// Lookup indices of a feature for a script (in application order).
    func featureLookups(gpos: Bool, _ scriptTag: UInt32, _ featureTag: UInt32) -> [Int] {
        guard let table = gpos ? self.gpos : gsub else { return Self.emptyLookups }

        let featureIndices = table.scriptFeatureIndices(data, scriptTag)
        var lookups: [Int]?
        for featureIndex in featureIndices {
            if featureIndex < 0 || featureIndex >= table.features.count { continue }
            let feature = table.features[featureIndex]
            if feature.tag != featureTag { continue }

            let count = u16(feature.offset + 2, table.limit, "Feature")
            if lookups == nil { lookups = []; lookups!.reserveCapacity(count) }
            for i in 0..<count {
                lookups!.append(u16(feature.offset + 4 + i * 2, table.limit, "Feature-Lookup"))
            }
        }

        return lookups ?? Self.emptyLookups
    }

    /// Applies a single substitution (GSUB 1).
    func trySingleSubstitute(_ lookupIndex: Int, _ glyph: UInt16) -> UInt16? {
        guard let table = gsub,
              let (lookupOffset, lookupType) = tryGetLookup(table, lookupIndex) else { return nil }

        let count = u16(lookupOffset + 4, table.limit, "Lookup")
        for i in 0..<count {
            let subtable = u16(lookupOffset + 6 + i * 2, table.limit, "Lookup-Subtabelle")
            let (type, offset) = resolveSubtable(table.limit, lookupOffset + subtable, lookupType, gpos: false)
            guard type == 1 else { continue }
            let coverageOffset = u16(offset + 2, table.limit, "SingleSubst")
            guard let index = tryCoverageIndex(offset + coverageOffset, table.limit, glyph) else { continue }

            let format = u16(offset, table.limit, "SingleSubst")
            if format == 2 {
                return UInt16(truncatingIfNeeded: u16(offset + 6 + index * 2, table.limit, "SingleSubst-Glyphe"))
            }
            let delta = i16(offset + 4, table.limit, "SingleSubst-Delta")
            return UInt16(truncatingIfNeeded: Int(glyph) &+ Int(delta))
        }
        return nil
    }

    /// Searches for a ligature (GSUB 4) whose components match the glyphs at
    /// `start`. Returns the ligature glyph and the total number of used glyphs
    /// including the first.
    func tryLigature(_ glyphs: [UInt16], _ start: Int, _ lookupIndex: Int) -> (ligature: UInt16, components: Int)? {
        guard let table = gsub,
              let (lookupOffset, lookupType) = tryGetLookup(table, lookupIndex) else { return nil }

        let count = u16(lookupOffset + 4, table.limit, "Lookup")
        for i in 0..<count {
            let subtable = u16(lookupOffset + 6 + i * 2, table.limit, "Lookup-Subtabelle")
            let (type, offset) = resolveSubtable(table.limit, lookupOffset + subtable, lookupType, gpos: false)
            guard type == 4 else { continue }

            let coverage = offset + u16(offset + 2, table.limit, "LigatureSubst")
            guard let coverageIndex = tryCoverageIndex(coverage, table.limit, glyphs[start]) else { continue }

            let setCount = u16(offset + 4, table.limit, "LigatureSet")
            guard coverageIndex < setCount else { continue }

            let set = offset + u16(offset + 6 + coverageIndex * 2, table.limit, "LigatureSet")
            let ligatureCount = u16(set, table.limit, "LigatureSet")
            for ligatureIndex in 0..<ligatureCount {
                let candidate = set + u16(set + 2 + ligatureIndex * 2, table.limit, "Ligatur")
                let ligature = u16(candidate, table.limit, "Ligatur")
                let components = u16(candidate + 2, table.limit, "Ligatur")
                if components == 0 || start + components > glyphs.count { continue }

                var matches = true
                for component in 1..<components {
                    if u16(candidate + 2 + component * 2, table.limit, "Ligatur-Komponente") != Int(glyphs[start + component]) {
                        matches = false
                        break
                    }
                }

                if matches {
                    return (UInt16(truncatingIfNeeded: ligature), components)
                }
            }
        }
        return nil
    }

    /// Applies a kerning pair adjustment (GPOS 2). Values in font units.
    func tryKern(_ lookupIndex: Int, _ first: UInt16, _ second: UInt16) -> (xAdvance: Double, xPlacement: Double)? {
        guard let table = gpos,
              let (lookupOffset, lookupType) = tryGetLookup(table, lookupIndex) else { return nil }

        let count = u16(lookupOffset + 4, table.limit, "Lookup")
        for i in 0..<count {
            let subtable = u16(lookupOffset + 6 + i * 2, table.limit, "Lookup-Subtabelle")
            let (type, offset) = resolveSubtable(table.limit, lookupOffset + subtable, lookupType, gpos: true)
            guard type == 2,
                  let value = tryPairAdjustment(offset, first, second) else { continue }
            return value
        }
        return nil
    }

    /// Applies mark positioning over a base glyph (GPOS 4).
    func tryMarkBase(_ lookupIndex: Int, _ mark: UInt16, _ baseGlyph: UInt16) -> (dx: Double, dy: Double)? {
        guard let table = gpos,
              let (lookupOffset, lookupType) = tryGetLookup(table, lookupIndex) else { return nil }

        let count = u16(lookupOffset + 4, table.limit, "Lookup")
        for i in 0..<count {
            let subtable = u16(lookupOffset + 6 + i * 2, table.limit, "Lookup-Subtabelle")
            let (type, offset) = resolveSubtable(table.limit, lookupOffset + subtable, lookupType, gpos: true)
            guard type == 4,
                  let value = tryMarkToBase(offset, mark, baseGlyph) else { continue }
            return value
        }
        return nil
    }

    private func tryPairAdjustment(_ subtable: Int, _ first: UInt16, _ second: UInt16) -> (xAdvance: Double, xPlacement: Double)? {
        let limit = gpos!.limit
        let format = u16(subtable, limit, "PairPos")
        let coverage = subtable + u16(subtable + 2, limit, "PairPos")
        guard let coverageIndex = tryCoverageIndex(coverage, limit, first) else { return nil }

        let valueFormat1 = u16(subtable + 4, limit, "PairPos")
        let valueFormat2 = u16(subtable + 6, limit, "PairPos")

        if format == 1 {
            let pairSetCount = u16(subtable + 8, limit, "PairPos")
            guard coverageIndex < pairSetCount else { return nil }

            let pairSet = subtable + u16(subtable + 10 + coverageIndex * 2, limit, "PairSet")
            let pairValueCount = u16(pairSet, limit, "PairSet")
            let valueSize = valueSize(valueFormat1) + valueSize(valueFormat2)
            var position = pairSet + 2
            for _ in 0..<pairValueCount {
                if u16(position, limit, "PairValue") == Int(second) {
                    let value = readValueRecord(position + 2, limit, valueFormat1)
                    return (value.xAdvance, value.xPlacement)
                }
                position += 2 + valueSize
            }
            return nil
        }

        guard format == 2 else { return nil }

        let classDef1 = subtable + u16(subtable + 8, limit, "PairPos")
        let classDef2 = subtable + u16(subtable + 10, limit, "PairPos")
        let class1Count = u16(subtable + 12, limit, "PairPos")
        let class2Count = u16(subtable + 14, limit, "PairPos")
        let class1 = getClass(classDef1, limit, first)
        let class2 = getClass(classDef2, limit, second)
        guard class1 < class1Count, class2 < class2Count else { return nil }

        let recordSize = valueSize(valueFormat1) + valueSize(valueFormat2)
        let record = subtable + 16 + (class1 * class2Count + class2) * recordSize
        let pairValue = readValueRecord(record, limit, valueFormat1)
        return (pairValue.xAdvance, pairValue.xPlacement)
    }

    private func tryMarkToBase(_ subtable: Int, _ mark: UInt16, _ baseGlyph: UInt16) -> (dx: Double, dy: Double)? {
        let limit = gpos!.limit
        let markCoverage = subtable + u16(subtable + 2, limit, "MarkBasePos")
        let baseCoverage = subtable + u16(subtable + 4, limit, "MarkBasePos")
        let markClassCount = u16(subtable + 6, limit, "MarkBasePos")
        let markArray = subtable + u16(subtable + 8, limit, "MarkBasePos")
        let baseArray = subtable + u16(subtable + 10, limit, "MarkBasePos")

        guard let markIndex = tryCoverageIndex(markCoverage, limit, mark),
              let baseIndex = tryCoverageIndex(baseCoverage, limit, baseGlyph) else { return nil }

        let markClass = u16(markArray + 2 + markIndex * 4, limit, "MarkArray")
        let markAnchorOffset = u16(markArray + 2 + markIndex * 4 + 2, limit, "MarkArray")
        let baseAnchorOffset = u16(baseArray + 2 + (baseIndex * markClassCount + markClass) * 2, limit, "BaseArray")

        let markAnchor = readAnchor(markArray + markAnchorOffset, limit)
        let baseAnchor = readAnchor(baseArray + baseAnchorOffset, limit)
        return (baseAnchor.x - markAnchor.x, baseAnchor.y - markAnchor.y)
    }

    private func tryGetLookup(_ table: LayoutTable, _ lookupIndex: Int) -> (offset: Int, type: Int)? {
        guard lookupIndex >= 0, lookupIndex < table.lookups.count else { return nil }
        let lookupOffset = table.lookups[lookupIndex]
        return (lookupOffset, u16(lookupOffset, table.limit, "Lookup"))
    }

    private func resolveSubtable(_ limit: Int, _ subtable: Int, _ lookupType: Int, gpos: Bool) -> (type: Int, offset: Int) {
        let extensionType = gpos ? 9 : 7
        if lookupType != extensionType {
            return (lookupType, subtable)
        }
        let type = u16(subtable + 2, limit, "Extension-Lookup")
        let offset = Int(u32(subtable + 4, limit, "Extension-Lookup"))
        return (type, subtable + offset)
    }

    private func tryCoverageIndex(_ coverage: Int, _ limit: Int, _ glyph: UInt16) -> Int? {
        if coverage == 0 { return nil }
        let format = u16(coverage, limit, "Coverage")
        if format == 1 {
            let count = u16(coverage + 2, limit, "Coverage")
            for i in 0..<count where u16(coverage + 4 + i * 2, limit, "Coverage-Glyphe") == Int(glyph) {
                return i
            }
            return nil
        }

        guard format == 2 else {
            return nil // unsupported coverage format: no match
        }

        let rangeCount = u16(coverage + 2, limit, "Coverage")
        for i in 0..<rangeCount {
            let range = coverage + 4 + i * 6
            let start = u16(range, limit, "Coverage-Bereich")
            let end = u16(range + 2, limit, "Coverage-Bereich")
            if Int(glyph) >= start && Int(glyph) <= end {
                return u16(range + 4, limit, "Coverage-Bereich") + (Int(glyph) - start)
            }
        }
        return nil
    }

    private func getClass(_ classDef: Int, _ limit: Int, _ glyph: UInt16) -> Int {
        if classDef == 0 { return 0 }
        let format = u16(classDef, limit, "ClassDef")
        if format == 1 {
            let start = u16(classDef + 2, limit, "ClassDef")
            let count = u16(classDef + 4, limit, "ClassDef")
            return Int(glyph) >= start && Int(glyph) < start + count
                ? u16(classDef + 6 + (Int(glyph) - start) * 2, limit, "ClassDef")
                : 0
        }

        guard format == 2 else {
            return 0 // unsupported class definition: no class
        }

        let rangeCount = u16(classDef + 2, limit, "ClassDef")
        for i in 0..<rangeCount {
            let range = classDef + 4 + i * 6
            let start = u16(range, limit, "ClassDef-Bereich")
            let end = u16(range + 2, limit, "ClassDef-Bereich")
            if Int(glyph) >= start && Int(glyph) <= end {
                return u16(range + 4, limit, "ClassDef-Bereich")
            }
        }
        return 0
    }

    private func readAnchor(_ anchor: Int, _ limit: Int) -> (x: Double, y: Double) {
        let format = u16(anchor, limit, "Anchor")
        guard (1...3).contains(format) else {
            return (0, 0) // unsupported anchor format
        }
        return (Double(i16(anchor + 2, limit, "Anchor")), Double(i16(anchor + 4, limit, "Anchor")))
    }

    private func readValueRecord(
        _ offset: Int, _ limit: Int, _ format: Int
    ) -> (xPlacement: Double, yPlacement: Double, xAdvance: Double, yAdvance: Double) {
        var xPlacement = 0.0, yPlacement = 0.0, xAdvance = 0.0, yAdvance = 0.0
        var position = offset
        if (format & 0x0001) != 0 { xPlacement = Double(i16(position, limit, "ValueRecord")); position += 2 }
        if (format & 0x0002) != 0 { yPlacement = Double(i16(position, limit, "ValueRecord")); position += 2 }
        if (format & 0x0004) != 0 { xAdvance = Double(i16(position, limit, "ValueRecord")); position += 2 }
        if (format & 0x0008) != 0 { yAdvance = Double(i16(position, limit, "ValueRecord")); position += 2 }

        // Device offsets (0x10..0x80) are not evaluated but occupy 2 bytes each.
        var bit = 0x0010
        while bit <= 0x0080 {
            if (format & bit) != 0 { position += 2 }
            bit <<= 1
        }

        return (xPlacement, yPlacement, xAdvance, yAdvance)
    }

    private func valueSize(_ format: Int) -> Int {
        var size = 0
        var bit = 0x0001
        while bit <= 0x0080 {
            if (format & bit) != 0 { size += 2 }
            bit <<= 1
        }
        return size
    }

    private static func parseGlyphClasses(
        _ data: [UInt8], _ offset: Int, _ length: Int, _ classCount: inout Int
    ) throws -> [UInt16]? {
        classCount = 0
        guard length >= 12 else {
            throw RegletError.font("GDEF is too short.")
        }

        let limit = offset + length
        let classDefOffset = try OpenTypeLayout.readU16(data, offset + 4, limit, "GDEF")
        if classDefOffset == 0 { return nil }

        let classDef = offset + Int(classDefOffset)
        let format = try OpenTypeLayout.readU16(data, classDef, limit, "GDEF-GlyphClassDef")
        var classes: [Int: UInt16] = [:]
        var maxGlyph = -1

        if format == 1 {
            let start = Int(try OpenTypeLayout.readU16(data, classDef + 2, limit, "GDEF-GlyphClassDef"))
            let count = Int(try OpenTypeLayout.readU16(data, classDef + 4, limit, "GDEF-GlyphClassDef"))
            for i in 0..<count {
                let glyph = start + i
                classes[glyph] = try OpenTypeLayout.readU16(data, classDef + 6 + i * 2, limit, "GDEF-GlyphClassDef")
                maxGlyph = max(maxGlyph, glyph)
            }
        } else if format == 2 {
            let rangeCount = Int(try OpenTypeLayout.readU16(data, classDef + 2, limit, "GDEF-GlyphClassDef"))
            for i in 0..<rangeCount {
                let range = classDef + 4 + i * 6
                let start = Int(try OpenTypeLayout.readU16(data, range, limit, "GDEF-GlyphClassDef"))
                let end = Int(try OpenTypeLayout.readU16(data, range + 2, limit, "GDEF-GlyphClassDef"))
                let value = try OpenTypeLayout.readU16(data, range + 4, limit, "GDEF-GlyphClassDef")
                if start <= end {
                    for glyph in start...end {
                        classes[glyph] = value
                    }
                }
                maxGlyph = max(maxGlyph, end)
            }
        } else {
            throw RegletError.font("GDEF GlyphClassDef format \(format) is not supported.")
        }

        classCount = maxGlyph + 1
        var result = [UInt16](repeating: 0, count: classCount)
        for (glyph, value) in classes {
            result[glyph] = value
        }
        return result
    }

    /// `'latn'` → 0x6C61746E.
    static func tag(_ value: String) -> UInt32 {
        let bytes = Array(value.utf8)
        return UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
    }

    static func tagToString(_ tag: UInt32) -> String {
        String([
            Character(UnicodeScalar(UInt8((tag >> 24) & 0xFF))),
            Character(UnicodeScalar(UInt8((tag >> 16) & 0xFF))),
            Character(UnicodeScalar(UInt8((tag >> 8) & 0xFF))),
            Character(UnicodeScalar(UInt8(tag & 0xFF))),
        ])
    }

    private static func malformed(_ what: String) -> RegletError {
        .font("OpenType layout is invalid: \(what) outside the table.")
    }

    /// Apply-time readers never trap on foreign data: an access outside the table
    /// (or an unsupported sub-format) yields no match instead. Structural damage is
    /// reported by `tryCreate`; the shape of every lookup is validated there.
    private func u16(_ offset: Int, _ limit: Int, _ what: String) -> Int {
        guard offset >= 0, limit >= offset + 2, data.count >= offset + 2 else { return 0 }
        return Int(data[offset]) << 8 | Int(data[offset + 1])
    }

    private func i16(_ offset: Int, _ limit: Int, _ what: String) -> Int16 {
        Int16(bitPattern: UInt16(truncatingIfNeeded: u16(offset, limit, what)))
    }

    private func u32(_ offset: Int, _ limit: Int, _ what: String) -> UInt32 {
        guard offset >= 0, limit >= offset + 4, data.count >= offset + 4 else { return 0 }
        return UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16
            | UInt32(data[offset + 2]) << 8 | UInt32(data[offset + 3])
    }

    private static func readU16(_ data: [UInt8], _ offset: Int, _ limit: Int, _ what: String) throws -> UInt16 {
        guard offset >= 0, limit >= offset + 2, data.count >= offset + 2 else {
            throw Self.malformed(what)
        }
        return UInt16(data[offset]) << 8 | UInt16(data[offset + 1])
    }

    /// Script, feature and lookup directory of a GSUB/GPOS table.
    private final class LayoutTable {
        let scripts: [(tag: UInt32, offset: Int)]
        let features: [(tag: UInt32, offset: Int)]
        let lookups: [Int]
        let limit: Int

        private init(
            scripts: [(tag: UInt32, offset: Int)], features: [(tag: UInt32, offset: Int)],
            lookups: [Int], limit: Int
        ) {
            self.scripts = scripts
            self.features = features
            self.lookups = lookups
            self.limit = limit
        }

        static func parse(_ data: [UInt8], _ offset: Int, _ length: Int, _ tag: String) throws -> LayoutTable {
            guard length >= 10 else {
                throw RegletError.font("Table '\(tag)' is too short.")
            }

            let limit = offset + length
            let major = try readU16(data, offset, limit, tag)
            guard major == 1 else {
                throw RegletError.font("Table '\(tag)' has unknown version \(major).")
            }

            let scriptList = offset + Int(try readU16(data, offset + 4, limit, tag))
            let featureList = offset + Int(try readU16(data, offset + 6, limit, tag))
            let lookupList = offset + Int(try readU16(data, offset + 8, limit, tag))

            let scripts = try readRecords(data, scriptList, limit, tag, "ScriptList")
            let features = try readRecords(data, featureList, limit, tag, "FeatureList")
            let lookups = try readOffsets(data, lookupList, limit, tag, "LookupList")
            let result = LayoutTable(scripts: scripts, features: features, lookups: lookups, limit: limit)
            try result.validate(data, tag)
            return result
        }

        /// Lookup indices of a script's default LangSys (with DFLT fallback).
        func scriptFeatureIndices(_ data: [UInt8], _ scriptTag: UInt32) -> [Int] {
            guard let script = findScript(scriptTag) else { return [] }

            let scriptOffset = script.offset
            let defaultLangSys = (try? OpenTypeLayout.readU16(data, scriptOffset, limit, "Script")) ?? 0
            let langSysCount = (try? OpenTypeLayout.readU16(data, scriptOffset + 2, limit, "Script")) ?? 0
            let langSys = defaultLangSys != 0
                ? scriptOffset + Int(defaultLangSys)
                : langSysCount > 0
                    ? scriptOffset + Int((try? OpenTypeLayout.readU16(data, scriptOffset + 8, limit, "LangSys")) ?? 0)
                    : 0
            guard langSys != 0 else { return [] }

            let required = (try? OpenTypeLayout.readU16(data, langSys + 2, limit, "LangSys")) ?? 0xFFFF
            let count = Int((try? OpenTypeLayout.readU16(data, langSys + 4, limit, "LangSys")) ?? 0)
            var indices: [Int] = []
            indices.reserveCapacity(count + 1)
            if required != 0xFFFF {
                indices.append(Int(required))
            }
            for i in 0..<count {
                if let value = try? OpenTypeLayout.readU16(data, langSys + 6 + i * 2, limit, "LangSys") {
                    indices.append(Int(value))
                }
            }
            return indices
        }

        private func findScript(_ scriptTag: UInt32) -> (tag: UInt32, offset: Int)? {
            var first: (tag: UInt32, offset: Int)?
            var fallback: (tag: UInt32, offset: Int)?
            for script in scripts {
                if first == nil { first = script }
                if script.tag == scriptTag { return script }
                if script.tag == OpenTypeLayout.scriptDefault { fallback = script }
            }
            return fallback ?? first
        }

        private func validate(_ data: [UInt8], _ tag: String) throws {
            for feature in features {
                _ = try OpenTypeLayout.readU16(data, feature.offset + 2, limit, tag + " Feature")
            }
            for lookup in lookups {
                let type = try OpenTypeLayout.readU16(data, lookup, limit, tag + " Lookup")
                let subtableCount = Int(try OpenTypeLayout.readU16(data, lookup + 4, limit, tag + " Lookup"))
                for i in 0..<subtableCount {
                    let subtable = lookup + Int(try OpenTypeLayout.readU16(
                        data, lookup + 6 + i * 2, limit, tag + " Lookup"))
                    try validateSubtable(data, subtable, Int(type), tag)
                }
            }
        }

        private func validateSubtable(_ data: [UInt8], _ subtable: Int, _ type: Int, _ tag: String) throws {
            _ = try OpenTypeLayout.readU16(data, subtable, limit, tag + " Subtable")
            if (tag == "GSUB" && type == 7) || (tag == "GPOS" && type == 9) {
                guard subtable + 8 <= limit else { throw OpenTypeLayout.malformed(tag + " Extension") }
                let extensionOffset = Int(UInt32(data[subtable + 4]) << 24 | UInt32(data[subtable + 5]) << 16
                    | UInt32(data[subtable + 6]) << 8 | UInt32(data[subtable + 7]))
                _ = try OpenTypeLayout.readU16(data, subtable + extensionOffset, limit, tag + " Extension")
            }
        }

        private static func readRecords(
            _ data: [UInt8], _ list: Int, _ limit: Int, _ tag: String, _ what: String
        ) throws -> [(tag: UInt32, offset: Int)] {
            let count = Int(try OpenTypeLayout.readU16(data, list, limit, tag + " " + what))
            var records: [(tag: UInt32, offset: Int)] = []
            records.reserveCapacity(count)
            for i in 0..<count {
                let record = list + 2 + i * 6
                let scriptTag = UInt32(try OpenTypeLayout.readU16(data, record, limit, tag)) << 16
                    | UInt32(try OpenTypeLayout.readU16(data, record + 2, limit, tag))
                records.append((
                    scriptTag,
                    list + Int(try OpenTypeLayout.readU16(data, record + 4, limit, tag))))
            }
            return records
        }

        private static func readOffsets(
            _ data: [UInt8], _ list: Int, _ limit: Int, _ tag: String, _ what: String
        ) throws -> [Int] {
            let count = Int(try OpenTypeLayout.readU16(data, list, limit, tag + " " + what))
            var offsets: [Int] = []
            offsets.reserveCapacity(count)
            for i in 0..<count {
                offsets.append(list + Int(try OpenTypeLayout.readU16(data, list + 2 + i * 2, limit, tag + " " + what)))
            }
            return offsets
        }

        static func readU16(_ data: [UInt8], _ offset: Int, _ limit: Int, _ what: String) throws -> UInt16 {
            try OpenTypeLayout.readU16(data, offset, limit, what)
        }
    }
}
