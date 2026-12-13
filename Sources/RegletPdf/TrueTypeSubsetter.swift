import Foundation
import RegletCore
import RegletFonts

/// Reduces a glyf-based TrueType font to the glyphs that were actually drawn
/// (phase P, P05). The glyph IDs are retained: unused glyphs keep their slot with
/// an empty outline, so the content streams (Identity-H, CIDToGIDMap /Identity)
/// need no remapping and fonts with layout tables (GSUB/GPOS) can be reduced as
/// well — the shaping already happened when the glyph IDs were written. The
/// layout tables themselves are not needed in the PDF and dropped.
///
/// Subsetting is an optimization and must never damage a document. The call
/// therefore returns `nil` if the structure is unexpected, if there is no saving
/// or if the check of the result fails; in these cases the complete file is
/// embedded.
package enum TrueTypeSubsetter {
    private static let retainedTables = ["name", "OS/2", "cvt ", "fpgm", "prep", "gasp"]

    /// Builds the reduced font file, or `nil` if the complete font must be embedded.
    package static func trySubset(_ font: TrueTypeFont, _ usedGlyphs: Set<UInt16>) -> [UInt8]? {
        for tag in ["glyf", "loca", "head", "hhea", "hmtx", "maxp"] {
            if font.table(tag) == nil { return nil }
        }

        guard let glyf = font.table("glyf"), let head = font.table("head") else { return nil }
        if head.length < 54 { return nil }

        let data = font.rawData
        guard let offsets = tryReadGlyphOffsets(font, data) else { return nil }

        guard let used = collectUsedGlyphs(
            font, data, offsets, glyf.offset, glyf.length, usedGlyphs) else { return nil }

        let (glyfTable, loca) = buildGlyf(data, offsets, glyf.offset, used)
        var tables: [String: [UInt8]] = [
            "glyf": glyfTable,
            "loca": loca,
            "head": buildHead(data, head.offset),
            "hhea": copy(font, data, "hhea"),
            "hmtx": copy(font, data, "hmtx"),
            "maxp": copy(font, data, "maxp"),
            "cmap": buildCmap(font, used),
            "post": buildPost(),
        ]

        for tag in retainedTables where font.table(tag) != nil {
            tables[tag] = copy(font, data, tag)
        }

        let result = assemble(tables)
        if result.count >= data.count {
            return nil // no saving
        }

        // validate the result: same glyph count and metrics for every used glyph.
        do {
            let check = try TrueTypeFont.load(result)
            if check.numGlyphs != font.numGlyphs || check.unitsPerEm != font.unitsPerEm {
                return nil
            }
            for glyph in used where check.advanceWidth(UInt16(glyph)) != font.advanceWidth(UInt16(glyph)) {
                return nil
            }
        } catch let error as FontParseError {
            _ = error
            return nil
        } catch {
            return nil
        }

        return result
    }

    private static func copy(_ font: TrueTypeFont, _ data: [UInt8], _ tag: String) -> [UInt8] {
        guard let table = font.table(tag) else { return [] }
        return Array(data[table.offset..<(table.offset + table.length)])
    }

    private static func tryReadGlyphOffsets(_ font: TrueTypeFont, _ data: [UInt8]) -> [Int]? {
        guard let loca = font.table("loca"), let head = font.table("head") else { return nil }

        let count = font.numGlyphs + 1
        let longFormat = readI16(data, head.offset + 50) != 0
        let entrySize = longFormat ? 4 : 2
        if loca.length < count * entrySize { return nil }

        var result = [Int](repeating: 0, count: count)
        for index in 0..<count {
            result[index] = longFormat
                ? Int(readU32(data, loca.offset + index * 4))
                : Int(readU16(data, loca.offset + index * 2)) * 2
        }

        for index in 0..<(count - 1) where result[index] > result[index + 1] {
            return nil
        }

        return result
    }

    private static func collectUsedGlyphs(
        _ font: TrueTypeFont, _ data: [UInt8], _ offsets: [Int], _ glyfOffset: Int,
        _ glyfLength: Int, _ usedGlyphs: Set<UInt16>
    ) -> Set<Int>? {
        var used: Set<Int> = [0]
        for glyph in usedGlyphs where Int(glyph) < font.numGlyphs {
            used.insert(Int(glyph))
        }

        // Composite glyphs: include the referenced components.
        var pending = Array(used)
        var seen = used
        while let glyph = pending.popLast() {
            if glyph >= offsets.count - 1 { return nil }

            let start = glyfOffset + offsets[glyph]
            let end = glyfOffset + offsets[glyph + 1]
            if end > glyfOffset + glyfLength || start > end { return nil }

            for component in readComponents(data, start, end) {
                if component >= font.numGlyphs { return nil }
                if seen.insert(component).inserted {
                    used.insert(component)
                    pending.append(component)
                }
            }
        }

        return used
    }

    private static func readComponents(_ data: [UInt8], _ start: Int, _ end: Int) -> [Int] {
        var result: [Int] = []
        if start + 10 > end || readI16(data, start) >= 0 { return result }

        var position = start + 10
        while position + 4 <= end {
            let flags = readU16(data, position)
            let glyphIndex = readU16(data, position + 2)
            result.append(Int(glyphIndex))
            position += 4
            position += (flags & 0x0001) != 0 ? 4 : 2
            if (flags & 0x0008) != 0 {
                position += 2
            } else if (flags & 0x0040) != 0 {
                position += 4
            } else if (flags & 0x0080) != 0 {
                position += 8
            }

            if (flags & 0x0020) == 0 { break }
        }
        return result
    }

    /// glyf/loca with the original glyph IDs; unused glyphs get an empty outline.
    private static func buildGlyf(
        _ data: [UInt8], _ offsets: [Int], _ glyfOffset: Int, _ used: Set<Int>
    ) -> ([UInt8], [UInt8]) {
        let count = offsets.count - 1
        var glyf: [UInt8] = []
        var loca = [UInt8](repeating: 0, count: (count + 1) * 4)
        for glyph in 0..<count {
            writeU32(&loca, glyph * 4, UInt32(glyf.count))
            if used.contains(glyph) {
                let start = glyfOffset + offsets[glyph]
                let end = glyfOffset + offsets[glyph + 1]
                glyf.append(contentsOf: data[start..<end])
                while glyf.count % 4 != 0 { glyf.append(0) }
            }
        }

        writeU32(&loca, count * 4, UInt32(glyf.count))
        return (glyf, loca)
    }

    private static func buildHead(_ data: [UInt8], _ headOffset: Int) -> [UInt8] {
        var head = Array(data[headOffset..<(headOffset + 54)])
        writeU32(&head, 8, 0) // checksumAdjustment
        writeI16(&head, 50, 1) // indexToLocFormat = long
        writeI16(&head, 52, 0) // glyphDataFormat
        return head
    }

    /// A cmap limited to the used glyphs (the PDF addresses glyphs by ID; the
    /// cmap keeps the font valid).
    private static func buildCmap(_ font: TrueTypeFont, _ used: Set<Int>) -> [UInt8] {
        var bmp: [Int: UInt16] = [:]
        var supplementary: [Int: UInt16] = [:]
        for (codePoint, glyph) in font.enumerateMappings() {
            if glyph == 0 || !used.contains(Int(glyph)) || (0xD800...0xDFFF).contains(codePoint) {
                continue
            }
            if codePoint < 0xFFFF {
                if bmp[codePoint] == nil { bmp[codePoint] = glyph }
            } else if supplementary[codePoint] == nil {
                supplementary[codePoint] = glyph
            }
        }

        let format4 = buildFormat4(bmp)
        let format12 = supplementary.isEmpty ? nil : buildFormat12(bmp, supplementary)

        var records: [(platform: UInt16, encoding: UInt16, table: [UInt8])] = []
        if let format12 { records.append((3, 10, format12)) }
        records.append((3, 1, format4))

        let headerSize = 4 + records.count * 8
        let total = headerSize + records.reduce(0) { $0 + $1.table.count }
        var cmap = [UInt8](repeating: 0, count: total)
        writeU16(&cmap, 2, UInt16(records.count))
        var position = headerSize
        for (index, record) in records.enumerated() {
            let offset = 4 + index * 8
            writeU16(&cmap, offset, record.platform)
            writeU16(&cmap, offset + 2, record.encoding)
            writeU32(&cmap, offset + 4, UInt32(position))
            for (byteIndex, byte) in record.table.enumerated() { cmap[position + byteIndex] = byte }
            position += record.table.count
        }

        return cmap
    }

    /// cmap format 4: runs of consecutive codes with consecutive glyphs share a segment.
    private static func buildFormat4(_ bmp: [Int: UInt16]) -> [UInt8] {
        var segments: [(start: Int, end: Int, glyph: UInt16)] = []
        for (code, glyph) in bmp.sorted(by: { $0.key < $1.key }) {
            if let last = segments.last, code == last.end + 1,
               Int(glyph) == Int(last.glyph) + (code - last.start) {
                segments[segments.count - 1] = (last.start, code, last.glyph)
            } else {
                segments.append((code, code, glyph))
            }
        }

        // The subtable length is a 16-bit value; a larger mapping stays in format 12 only.
        if 16 + (segments.count + 1) * 8 > Int(UInt16.max) {
            segments.removeAll()
        }

        let segCount = segments.count + 1
        let length = 16 + segCount * 8
        var format4 = [UInt8](repeating: 0, count: length)

        writeU16(&format4, 0, 4)
        writeU16(&format4, 2, UInt16(length))
        writeU16(&format4, 6, UInt16(segCount * 2))

        var power = 1
        var selector = 0
        while power * 2 <= segCount {
            power *= 2
            selector += 1
        }

        writeU16(&format4, 8, UInt16(power * 2))
        writeU16(&format4, 10, UInt16(selector))
        writeU16(&format4, 12, UInt16(segCount * 2 - power * 2))

        let endBase = 14
        let startBase = endBase + segCount * 2 + 2
        let deltaBase = startBase + segCount * 2
        for (index, segment) in segments.enumerated() {
            writeU16(&format4, endBase + index * 2, UInt16(segment.end))
            writeU16(&format4, startBase + index * 2, UInt16(segment.start))
            writeI16(&format4, deltaBase + index * 2, Int16(bitPattern: segment.glyph &- UInt16(segment.start)))
        }

        let lastIndex = segments.count
        writeU16(&format4, endBase + lastIndex * 2, 0xFFFF)
        writeU16(&format4, startBase + lastIndex * 2, 0xFFFF)
        writeI16(&format4, deltaBase + lastIndex * 2, 1)
        return format4
    }

    private static func buildFormat12(_ bmp: [Int: UInt16], _ supplementary: [Int: UInt16]) -> [UInt8] {
        var all = bmp
        for (code, glyph) in supplementary { all[code] = glyph }

        var groups: [(start: Int, end: Int, startGlyph: UInt16)] = []
        for (code, glyph) in all.sorted(by: { $0.key < $1.key }) {
            if let previous = groups.last,
               code == previous.end + 1,
               Int(glyph) == Int(previous.startGlyph) + (previous.end - previous.start) + 1 {
                groups[groups.count - 1] = (previous.start, code, previous.startGlyph)
                continue
            }
            groups.append((code, code, glyph))
        }

        var format12 = [UInt8](repeating: 0, count: 16 + groups.count * 12)
        writeU16(&format12, 0, 12)
        writeU16(&format12, 2, 0)
        writeU32(&format12, 4, UInt32(format12.count))
        writeU32(&format12, 8, 0)
        writeU32(&format12, 12, UInt32(groups.count))
        for (index, group) in groups.enumerated() {
            let offset = 16 + index * 12
            writeU32(&format12, offset, UInt32(group.start))
            writeU32(&format12, offset + 4, UInt32(group.end))
            writeU32(&format12, offset + 8, UInt32(group.startGlyph))
        }

        return format12
    }

    private static func buildPost() -> [UInt8] {
        var post = [UInt8](repeating: 0, count: 32)
        writeU32(&post, 0, 0x0003_0000)
        return post
    }

    private static func assemble(_ tables: [String: [UInt8]]) -> [UInt8] {
        let sorted = tables.sorted { $0.key < $1.key }
        let count = sorted.count

        let headerSize = 12 + count * 16
        var offset = headerSize
        var offsets = [Int](repeating: 0, count: count)
        for index in 0..<count {
            offsets[index] = offset
            offset += (sorted[index].value.count + 3) & ~3
        }

        var font = [UInt8](repeating: 0, count: offset)
        writeU32(&font, 0, 0x0001_0000)
        writeU16(&font, 4, UInt16(count))

        var power = 1
        var selector = 0
        while power * 2 <= count {
            power *= 2
            selector += 1
        }

        writeU16(&font, 6, UInt16(power * 16))
        writeU16(&font, 8, UInt16(selector))
        writeU16(&font, 10, UInt16(count * 16 - power * 16))

        for (index, table) in sorted.enumerated() {
            let record = 12 + index * 16
            let tag = Array(table.key.utf8)
            for character in 0..<4 { font[record + character] = tag[character] }

            let checksum = checksum(table.value)
            writeU32(&font, record + 4, checksum)
            writeU32(&font, record + 8, UInt32(offsets[index]))
            writeU32(&font, record + 12, UInt32(table.value.count))
            for (byteIndex, byte) in table.value.enumerated() { font[offsets[index] + byteIndex] = byte }
        }

        // head.checksumAdjustment = 0xB1B0AFBA − checksum of the whole file (computed with
        // the adjustment set to 0; the head table's directory checksum also excludes it).
        let adjustment = 0xB1B0_AFBA &- checksum(font)
        if let headIndex = sorted.firstIndex(where: { $0.key == "head" }) {
            writeU32(&font, offsets[headIndex] + 8, adjustment)
        }

        return font
    }

    private static func checksum(_ table: [UInt8]) -> UInt32 {
        var sum: UInt32 = 0
        let padded = (table.count + 3) & ~3
        var index = 0
        while index < padded {
            var value: UInt32 = 0
            for byte in 0..<4 {
                value <<= 8
                if index + byte < table.count {
                    value |= UInt32(table[index + byte])
                }
            }
            sum = sum &+ value
            index += 4
        }
        return sum
    }

    // MARK: - Byte helpers

    private static func readU16(_ data: [UInt8], _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= data.count else { return 0 }
        return UInt16(data[offset]) << 8 | UInt16(data[offset + 1])
    }

    private static func readI16(_ data: [UInt8], _ offset: Int) -> Int {
        Int(Int16(bitPattern: readU16(data, offset)))
    }

    private static func readU32(_ data: [UInt8], _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        return UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16
            | UInt32(data[offset + 2]) << 8 | UInt32(data[offset + 3])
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
