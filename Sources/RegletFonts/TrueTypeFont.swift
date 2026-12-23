import Foundation
// A minimal, dependency-free TrueType parser (glyf-based). Reads the offset
// table, the table directory and the metrics from head, hhea, maxp and hmtx,
// the names from name, and style plus embedding rights from OS/2 and head.
// CFF/OTTO is rejected; a font of a collection (TTC) is first cut out of it (`collectionMembers`).

import RegletCore

/// Errors from font parsing, mapped to `RegletError` by the public API.
package enum FontParseError: Error {
    /// The font file is malformed or uses an unsupported sfnt version.
    case malformed(String)
    /// The font uses an unsupported layout (CFF, collection, missing cmap).
    case unsupported(String)
    /// The font data is outside the allowed bounds.
    case outOfRange(String)
}

/// A parsed TrueType font. Internal; the public entry point is `FontFace`.
package final class TrueTypeFont {
    private static let sfntTrueType: UInt32 = 0x0001_0000
    private static let sfntAppleTrue: UInt32 = 0x7472_7565
    private static let sfntCff: UInt32 = 0x4F54_544F // 'OTTO'
    private static let sfntCollection: UInt32 = 0x7474_6366 // 'ttcf'

    private var data: [UInt8]
    private let tables: [String: (offset: Int, length: Int)]
    private let hmtxOffset: Int
    private let numberOfHMetrics: Int
    private let cmapOffset: Int
    private let cmapFormat: Int
    private let cmapEnd: Int

    package let unitsPerEm: Int
    package let numGlyphs: Int
    package let ascender: Int
    package let descender: Int
    package let lineGap: Int
    package let xMin: Int
    package let yMin: Int
    package let xMax: Int
    package let yMax: Int
    package let postScriptName: String
    /// Family name (name ID 16, otherwise 1; failing that the PostScript name).
    package let familyName: String
    /// Style name, e.g. "Bold Italic" (name ID 17, otherwise 2; else "Regular").
    package let subfamilyName: String
    /// Weight per OS/2 `usWeightClass` (400 = normal, 700 = bold).
    package let weightClass: Int
    /// Bold style (OS/2 fsSelection BOLD, head.macStyle or weight ≥ 600).
    package let isBold: Bool
    /// Italic or oblique style (OS/2 fsSelection ITALIC/OBLIQUE or head.macStyle).
    package let isItalic: Bool
    /// Embedding rights per OS/2 `fsType` (0 if the table is missing: installable).
    package let embeddingFlags: UInt16
    /// OS/2 `usWinAscent` and `usWinDescent` (both positive), or 0 when the table lacks them.
    package let winAscent: Int
    /// See `winAscent`.
    package let winDescent: Int
    /// Whether the font is for East Asian text: its OS/2 `ulCodePageRange1` names a Japanese, Chinese or Korean code
    /// page (bits 17 to 21).
    package let isEastAsian: Bool

    package var tableTags: [String] { Array(tables.keys) }

    init(data: [UInt8], tables: [String: (offset: Int, length: Int)]) throws {
        self.data = data
        self.tables = tables

        let head = try Self.require(tables, "head")
        let hhea = try Self.require(tables, "hhea")
        let maxp = try Self.require(tables, "maxp")
        let hmtx = try Self.require(tables, "hmtx")
        try Self.requireLength(head, "head", 54)
        try Self.requireLength(hhea, "hhea", 36)
        try Self.requireLength(maxp, "maxp", 6)

        let metricsCount = Int(Self.readU16(data, hhea.offset + 34))
        if hmtx.length < metricsCount * 4 {
            throw FontParseError.malformed(
                "Table 'hmtx' is too short for the horizontal metrics.")
        }

        let unitsPerEm = Int(Self.readU16(data, head.offset + 18))
        guard (16...16384).contains(unitsPerEm) else {
            throw FontParseError.malformed(
                "unitsPerEm \(unitsPerEm) is outside the valid range 16-16384.")
        }
        self.unitsPerEm = unitsPerEm

        xMin = Int(Self.readI16(data, head.offset + 36))
        yMin = Int(Self.readI16(data, head.offset + 38))
        xMax = Int(Self.readI16(data, head.offset + 40))
        yMax = Int(Self.readI16(data, head.offset + 42))

        ascender = Int(Self.readI16(data, hhea.offset + 4))
        descender = Int(Self.readI16(data, hhea.offset + 6))
        lineGap = Int(Self.readI16(data, hhea.offset + 8))
        numberOfHMetrics = metricsCount

        numGlyphs = Int(Self.readU16(data, maxp.offset + 4))
        hmtxOffset = hmtx.offset

        let names: [Int: String]
        if let nameTable = tables["name"] {
            names = try Self.readNames(data, nameTable)
        } else {
            names = [:]
        }
        postScriptName = names[6] ?? "EmbeddedFont"
        familyName = names[16] ?? names[1] ?? postScriptName
        subfamilyName = names[17] ?? names[2] ?? "Regular"

        let macStyle = Int(Self.readU16(data, head.offset + 44))
        var fsSelection = 0
        var weight = (macStyle & 0x1) != 0 ? 700 : 400
        var embedding: UInt16 = 0
        var windows = (0, 0)
        var eastAsian = false
        if let os2 = tables["OS/2"] {
            // Version 0 is 78 bytes long; it is read up to fsSelection (offset 62).
            try Self.requireLength(os2, "OS/2", 64)
            weight = Int(Self.readU16(data, os2.offset + 4))
            embedding = Self.readU16(data, os2.offset + 8)
            fsSelection = Int(Self.readU16(data, os2.offset + 62))
            if os2.length >= 78 {
                windows = (Int(Self.readU16(data, os2.offset + 74)), Int(Self.readU16(data, os2.offset + 76)))
            }
            // Version 1 adds the code page ranges.
            if os2.length >= 86, Self.readU16(data, os2.offset) >= 1 {
                eastAsian = Self.readU32(data, os2.offset + 78) & 0x003E_0000 != 0
            }
        }
        weightClass = weight
        embeddingFlags = embedding
        (winAscent, winDescent) = windows
        isEastAsian = eastAsian

        isBold = (fsSelection & 0x20) != 0 || (macStyle & 0x1) != 0 || weightClass >= 600
        isItalic = (fsSelection & 0x201) != 0 || (macStyle & 0x2) != 0

        let cmap = try Self.require(tables, "cmap")
        (cmapOffset, cmapFormat) = try Self.selectCmap(data, cmap)
        cmapEnd = cmap.offset + cmap.length
    }

    /// Raw data of the font file (for OpenType layout evaluation).
    package var rawData: [UInt8] { data }

    /// Keeps only what the font says about itself; its glyphs are then all 0. For a font nobody else holds yet.
    func dropData() { data = [] }

    /// Looks up a table's raw range.
    package func table(_ tag: String) -> (offset: Int, length: Int)? { tables[tag] }

    /// Maps a Unicode code point to a glyph ID via the cmap.
    package func glyphId(_ codePoint: Int) -> UInt16 {
        if cmapFormat == 12 { return lookupFormat12(codePoint) }

        // The segments are sorted by their end; a binary search finds the first that does not end before the code point.
        var segment = 0
        var high = Int(Self.readU16(data, cmapOffset + 6)) / 2
        while segment < high {
            let middle = (segment + high) / 2
            if Int(Self.readU16(data, cmapOffset + 14 + middle * 2)) < codePoint {
                segment = middle + 1
            } else {
                high = middle
            }
        }
        return lookupFormat4(codePoint, from: &segment)
    }

    /// Enumerates all (code point, glyph) pairs of the cmap.
    package func enumerateMappings() -> [(codePoint: Int, glyphId: UInt16)] {
        var result: [(codePoint: Int, glyphId: UInt16)] = []
        if cmapFormat == 12 {
            let groupCount = Int(Self.readU32(data, cmapOffset + 12))
            for groupIndex in 0..<groupCount {
                let group = cmapOffset + 16 + groupIndex * 12
                let start = Int(Self.readU32(data, group))
                let end = Int(Self.readU32(data, group + 4))
                let startGlyph = Int(Self.readU32(data, group + 8))
                for codePoint in start...end {
                    result.append((codePoint, UInt16(startGlyph + (codePoint - start))))
                }
            }
            return result
        }
        var segment = 0 // the segment of a code point never lies before that of the previous one
        for codePoint in 0...0xFFFF {
            let glyph = lookupFormat4(codePoint, from: &segment)
            if glyph != 0 {
                result.append((codePoint, glyph))
            }
        }
        return result
    }

    /// The advance width of a glyph in font units.
    package func advanceWidth(_ glyphId: UInt16) -> Int {
        guard numberOfHMetrics > 0 else { return 0 }
        let index = Int(glyphId) < numberOfHMetrics ? Int(glyphId) : numberOfHMetrics - 1
        return Int(Self.readU16(data, hmtxOffset + index * 4))
    }

    /// Parses the font whose offset table starts at `start`: 0 for a font file, the offset of a font in a collection
    /// (its table offsets count from the start of the collection) to read it there without a copy.
    package static func load(_ data: [UInt8], start: Int = 0) throws -> TrueTypeFont {
        guard start >= 0, start <= data.count - 12 else {
            throw FontParseError.malformed("File is too short for an sfnt structure.")
        }

        let version = readU32(data, start)
        switch version {
        case sfntCff:
            throw FontParseError.unsupported(
                "CFF-based OpenType fonts (OTTO) are not supported in version 1.")
        case sfntCollection:
            throw FontParseError.unsupported(
                "A TrueType collection (ttcf) holds several fonts: load one of them by its family name or from the list of the collection.")
        case sfntTrueType, sfntAppleTrue:
            break
        default:
            throw FontParseError.malformed(
                "Unknown sfnt version 0x\(String(version, radix: 16, uppercase: true)).")
        }

        let numTables = Int(readU16(data, start + 4))
        let directoryEnd = start + 12 + numTables * 16
        guard directoryEnd <= data.count else {
            throw FontParseError.malformed(
                "Table directory extends beyond the end of the file.")
        }

        var tables = [String: (offset: Int, length: Int)]()
        for index in 0..<numTables {
            let record = start + 12 + index * 16
            guard record + 16 <= data.count else {
                throw FontParseError.malformed("Truncated table directory.")
            }
            let tag = String(decoding: data[record..<(record + 4)], as: UTF8.self)
            let offset = Int(readU32(data, record + 8))
            let length = Int(readU32(data, record + 12))
            guard offset >= 0, length >= 0, offset + length <= data.count else {
                throw FontParseError.malformed("Table '\(tag)' is outside the file.")
            }
            tables[tag] = (offset, length)
        }

        return try TrueTypeFont(data: data, tables: tables)
    }

    /// The fonts a collection holds at most; real ones hold a few dozen.
    package static let maxCollectionFonts = 1024

    /// The start of each font of a TrueType collection (`ttcf`), or nil for a file that is not one.
    package static func collectionOffsets(_ data: [UInt8]) throws -> [Int]? {
        guard data.count >= 12, readU32(data, 0) == sfntCollection else { return nil }
        let count = Int(readU32(data, 8))
        guard count > 0, count <= maxCollectionFonts, 12 + count * 4 <= data.count else {
            throw FontParseError.malformed(
                "The collection header lists \(count) fonts; a collection holds 1 to \(maxCollectionFonts) within its file.")
        }
        return try (0..<count).map { index in
            let start = Int(readU32(data, 12 + index * 4))
            guard start <= data.count - 12 else { throw FontParseError.malformed("A font of the collection lies outside the file.") }
            return start
        }
    }

    /// The fonts of a file as standalone sfnt files: a TrueType collection gives one per font, each with only its own
    /// tables, so that only the chosen font is embedded; any other file is its only font.
    package static func collectionMembers(_ data: [UInt8]) throws -> [[UInt8]] {
        guard let offsets = try collectionOffsets(data) else { return [data] }
        return try offsets.map { try extractMember(data, $0) }
    }

    /// Copies one font of a collection, whose table offsets count from the start of the collection, into a file of
    /// its own.
    package static func extractMember(_ data: [UInt8], _ offset: Int) throws -> [UInt8] {
        let tables = try memberTables(data, offset)
        let directory = 12 + tables.count * 16
        var result = [UInt8](repeating: 0, count: tables.reduce(directory) { $0 + (($1.length + 3) & ~3) })
        result.replaceSubrange(0..<12, with: data[offset..<(offset + 12)])
        var position = directory
        for (index, table) in tables.enumerated() {
            let target = 12 + index * 16
            result.replaceSubrange(target..<(target + 8), with: data[table.record..<(table.record + 8)])
            for (shift, value) in [(0, UInt32(position)), (4, UInt32(table.length))] {
                for byte in 0..<4 { result[target + 8 + shift + byte] = UInt8((value >> UInt32(24 - byte * 8)) & 0xFF) }
            }
            result.replaceSubrange(position..<(position + table.length), with: data[table.offset..<(table.offset + table.length)])
            position += (table.length + 3) & ~3
        }
        return result
    }

    /// The tables of one font of a collection. Together they cannot be larger than the file: a font whose records all
    /// point at one large table would otherwise take that many copies of it.
    static func memberTables(_ data: [UInt8], _ offset: Int) throws -> [(record: Int, offset: Int, length: Int)] {
        let numTables = Int(readU16(data, offset + 4))
        let directory = 12 + numTables * 16
        guard offset + directory <= data.count else {
            throw FontParseError.malformed("The table directory of a font of the collection lies outside the file.")
        }
        var tables: [(record: Int, offset: Int, length: Int)] = []
        var size = directory
        for table in 0..<numTables {
            let record = offset + 12 + table * 16
            let tableOffset = Int(readU32(data, record + 8))
            let length = Int(readU32(data, record + 12))
            guard tableOffset + length <= data.count else {
                let tag = String(decoding: data[record..<(record + 4)], as: UTF8.self)
                throw FontParseError.malformed("Table '\(tag)' of a font of the collection lies outside the file.")
            }
            tables.append((record, tableOffset, length))
            size += (length + 3) & ~3
            guard size <= data.count + directory else {
                throw FontParseError.malformed("The tables of a font of the collection are larger than the file.")
            }
        }
        return tables
    }

    private static func require(
        _ tables: [String: (offset: Int, length: Int)], _ tag: String
    ) throws -> (offset: Int, length: Int) {
        guard let table = tables[tag] else {
            throw FontParseError.malformed("Required table '\(tag)' is missing.")
        }
        return table
    }

    private static func requireLength(
        _ table: (offset: Int, length: Int), _ tag: String, _ minimum: Int
    ) throws {
        guard table.length >= minimum else {
            throw FontParseError.malformed("Table '\(tag)' is too short.")
        }
    }

    /// Reads the name entries. Windows Unicode entries (platform 3) in US English
    /// are preferred, then arbitrary Unicode entries, then Mac Roman.
    private static func readNames(
        _ data: [UInt8], _ name: (offset: Int, length: Int)
    ) throws -> [Int: String] {
        try requireLength(name, "name", 6)
        let baseOffset = name.offset
        let count = Int(readU16(data, baseOffset + 2))
        let storageOffset = Int(readU16(data, baseOffset + 4))
        guard 6 + count * 12 <= name.length, storageOffset <= name.length else {
            throw FontParseError.malformed("Table 'name' contains invalid offsets.")
        }

        let storage = baseOffset + storageOffset
        var best = [Int: (rank: Int, value: String)]()

        for index in 0..<count {
            let record = baseOffset + 6 + index * 12
            let platformId = readU16(data, record)
            let languageId = readU16(data, record + 4)
            let nameId = Int(readU16(data, record + 6))
            guard [1, 2, 6, 16, 17].contains(nameId) else { continue }

            let length = Int(readU16(data, record + 8))
            let offset = Int(readU16(data, record + 10))
            guard Int(storageOffset) + offset + length <= name.length else {
                throw FontParseError.malformed("A name extends beyond the 'name' table.")
            }

            let rank: Int
            switch platformId {
            case 3 where languageId == 0x409: rank = 0
            case 3, 0: rank = 1
            case 1: rank = 2
            default: rank = -1
            }
            if rank < 0 || (best[nameId].map { $0.rank <= rank } ?? false) { continue }

            if platformId != 1 && length % 2 != 0 {
                throw FontParseError.malformed("A UTF-16 name has an odd byte count.")
            }

            let start = storage + offset
            let value = platformId == 1
                ? String(decoding: data[start..<(start + length)], as: UTF8.self)
                : decodeUTF16BE(data, start, length)
            if !value.isEmpty {
                best[nameId] = (rank, value)
            }
        }

        return best.mapValues { $0.value }
    }

    private static func selectCmap(
        _ data: [UInt8], _ cmap: (offset: Int, length: Int)
    ) throws -> (offset: Int, format: Int) {
        try requireLength(cmap, "cmap", 4)
        let baseOffset = cmap.offset
        let count = Int(readU16(data, baseOffset + 2))
        guard 4 + count * 8 <= cmap.length else {
            throw FontParseError.malformed("The cmap directory extends beyond the table.")
        }

        var format4: Int?
        var format12: Int?

        for index in 0..<count {
            let record = baseOffset + 4 + index * 8
            let platformId = readU16(data, record)
            let relativeOffset = Int(readU32(data, record + 4))
            guard relativeOffset <= cmap.length - 2 else {
                throw FontParseError.malformed("A cmap subtable is outside the table.")
            }

            let subtable = baseOffset + relativeOffset
            let format = Int(readU16(data, subtable))

            if format == 12 {
                guard relativeOffset <= cmap.length - 16 else {
                    throw FontParseError.malformed("cmap format 12 subtable is too short.")
                }
                let subtableLength = Int(readU32(data, subtable + 4))
                let groupCount = Int(readU32(data, subtable + 12))
                guard subtableLength <= cmap.length - relativeOffset,
                      16 + groupCount * 12 <= subtableLength else {
                    throw FontParseError.malformed("cmap format 12 subtable is invalid.")
                }
                for groupIndex in 0..<groupCount {
                    let group = subtable + 16 + groupIndex * 12
                    let start = readU32(data, group)
                    let end = readU32(data, group + 4)
                    let startGlyph = readU32(data, group + 8)
                    if start > end || end > 0x10FFFF
                        || Int64(startGlyph) + Int64(end) - Int64(start) > Int64(UInt16.max) {
                        throw FontParseError.malformed(
                            "cmap format 12 group contains invalid code points or glyphs.")
                    }
                }
                if format12 == nil { format12 = subtable }
            } else if format == 4 && (platformId == 0 || platformId == 3) {
                guard relativeOffset <= cmap.length - 16 else {
                    throw FontParseError.malformed("cmap format 4 subtable is too short.")
                }
                let subtableLength = Int(readU16(data, subtable + 2))
                let segmentBytes = Int(readU16(data, subtable + 6))
                guard subtableLength <= cmap.length - relativeOffset,
                      subtableLength >= 16, segmentBytes != 0, segmentBytes % 2 == 0,
                      16 + segmentBytes / 2 * 8 <= subtableLength else {
                    throw FontParseError.malformed("cmap format 4 subtable is invalid.")
                }
                if format4 == nil { format4 = subtable }
            }
        }

        if let twelve = format12 { return (twelve, 12) }
        if let four = format4 { return (four, 4) }
        throw FontParseError.unsupported("No cmap subtable in format 4 or 12 found.")
    }

    /// The glyph of the code point; the search starts at `segment` and leaves the segment found there.
    private func lookupFormat4(_ codePoint: Int, from segment: inout Int) -> UInt16 {
        guard (0...0xFFFF).contains(codePoint) else { return 0 }

        let segCount = Int(Self.readU16(data, cmapOffset + 6)) / 2
        let endBase = cmapOffset + 14
        let startBase = endBase + segCount * 2 + 2
        let deltaBase = startBase + segCount * 2
        let rangeBase = deltaBase + segCount * 2

        while segment < segCount {
            let index = segment
            let end = Int(Self.readU16(data, endBase + index * 2))
            if codePoint > end {
                segment += 1
                continue
            }
            let start = Int(Self.readU16(data, startBase + index * 2))
            if codePoint < start { return 0 }

            let delta = Int(Self.readI16(data, deltaBase + index * 2))
            let rangeOffset = Int(Self.readU16(data, rangeBase + index * 2))
            if rangeOffset == 0 {
                return UInt16((codePoint + delta) & 0xFFFF)
            }

            // idRangeOffset is relative to its own field.
            let glyphAddress = rangeBase + index * 2 + rangeOffset + (codePoint - start) * 2
            if glyphAddress + 2 > cmapEnd { return 0 }
            let glyph = Int(Self.readU16(data, glyphAddress))
            return glyph == 0 ? 0 : UInt16((glyph + delta) & 0xFFFF)
        }
        return 0
    }

    private func lookupFormat12(_ codePoint: Int) -> UInt16 {
        let groupCount = Int(Self.readU32(data, cmapOffset + 12))
        let groupsBase = cmapOffset + 16

        var low = 0
        var high = groupCount - 1
        while low <= high {
            let mid = (low + high) / 2
            let group = groupsBase + mid * 12
            let start = Int(Self.readU32(data, group))
            let end = Int(Self.readU32(data, group + 4))
            if codePoint < start {
                high = mid - 1
            } else if codePoint > end {
                low = mid + 1
            } else {
                let startGlyph = Int(Self.readU32(data, group + 8))
                return UInt16(startGlyph + (codePoint - start))
            }
        }
        return 0
    }

    // MARK: - Byte helpers

    private static func readU16(_ data: [UInt8], _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= data.count else { return 0 }
        return UInt16(data[offset]) << 8 | UInt16(data[offset + 1])
    }

    private static func readI16(_ data: [UInt8], _ offset: Int) -> Int16 {
        Int16(bitPattern: readU16(data, offset))
    }

    private static func readU32(_ data: [UInt8], _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        return UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16
            | UInt32(data[offset + 2]) << 8 | UInt32(data[offset + 3])
    }

    private static func decodeUTF16BE(_ data: [UInt8], _ start: Int, _ length: Int) -> String {
        var scalars = String.UnicodeScalarView()
        var index = start
        let end = start + length
        while index + 1 < end {
            let unit = UInt16(data[index]) << 8 | UInt16(data[index + 1])
            scalars.append(contentsOf: String(decoding: [unit], as: UTF16.self).unicodeScalars)
            index += 2
        }
        return String(scalars)
    }
}
