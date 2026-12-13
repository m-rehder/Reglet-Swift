import Foundation
import RegletCore

/// A font file that does not hold what its tables promise; the glyph or font is left out.
struct FontDamage: Error {}

/// An embedded font program as far as the rasterizer draws it: glyph outlines by glyph index, and the ways a PDF font
/// finds a glyph (by name, by built-in code, by CID). Outlines are in glyph units; `matrix` maps them to text space
/// (1 unit = the font size).
class FontProgram {
    /// The most glyphs a font program may hold; the formats count them in 16 bits.
    static let maxGlyphs = 65_536

    /// The points one glyph outline may have, composites and accents included.
    static let maxGlyphPoints = 65_536

    /// The most composite components one TrueType glyph may place, nested ones included.
    static let maxComponents = 1024

    private var outlines: [Int: RasterPath?] = [:]

    /// The operators, points and components read so far: the page's work counts them.
    var effort: Int64 = 0

    var matrix = Affine(a: 0.001, b: 0, c: 0, d: 0.001, e: 0, f: 0)

    var glyphCount: Int { 0 }

    /// The outline of a glyph, read once; nil when the glyph is missing or damaged.
    func outline(_ glyph: Int) -> RasterPath? {
        guard glyph >= 0 && glyph < glyphCount else { return nil }
        if let known = outlines[glyph] { return known }
        let read = try? self.read(glyph)
        outlines[glyph] = .some(read)
        return read
    }

    func read(_ glyph: Int) throws -> RasterPath? { nil }

    func glyph(name: String) -> Int? { nil }

    /// The glyph the font's own encoding gives a code (Type 1 and CFF fonts have one).
    func glyph(code: Int) -> Int? { nil }

    /// The glyph of a CID in a CID-keyed CFF font; other fonts take the CID as the glyph.
    func glyph(cid: Int) -> Int { cid }

    /// The matrix of one glyph (a CID-keyed CFF font may give each font dict its own).
    func matrix(of glyph: Int) -> Affine { matrix }

    /// Loads an sfnt (TrueType or OpenType), a bare CFF or a Type 1 program by its first bytes.
    static func open(_ data: [UInt8], length1: Int = 0) -> FontProgram? {
        guard data.count >= 4 else { return nil }
        do {
            let tag = try Bytes.u32(data, 0)
            if tag == 0x0001_0000 || tag == 0x7472_7565 || tag == 0x4F54_544F || tag == 0x7474_6366 {
                return try TrueTypeProgram.load(data)
            }
            if data[0] == 1 && data[1] == 0 {
                return try CffProgram.load(data, 0, data.count)
            }
            if data[0] == 0x80 || data[0] == UInt8(ascii: "%") {
                return try Type1Program.load(data, length1)
            }
        } catch {
        }
        return nil
    }
}

/// Big-endian reads that fail as `FontDamage`.
enum Bytes {
    static func u8(_ data: [UInt8], _ at: Int) throws -> Int {
        guard at >= 0 && at < data.count else { throw FontDamage() }
        return Int(data[at])
    }

    static func u16(_ data: [UInt8], _ at: Int) throws -> Int { (try u8(data, at) << 8) | (try u8(data, at + 1)) }

    static func s16(_ data: [UInt8], _ at: Int) throws -> Int { Int(Int16(truncatingIfNeeded: try u16(data, at))) }

    static func u32(_ data: [UInt8], _ at: Int) throws -> UInt32 { UInt32(try u16(data, at)) << 16 | UInt32(try u16(data, at + 2)) }

    static func offset(_ data: [UInt8], _ at: Int, _ size: Int) throws -> Int {
        var value: Int64 = 0
        for index in 0..<size { value = (value << 8) | Int64(try u8(data, at + index)) }
        guard value <= Int64(Int32.max) else { throw FontDamage() }
        return Int(value)
    }
}

/// An sfnt font: TrueType outlines from `glyf`, or the CFF of an OpenType font.
final class TrueTypeProgram: FontProgram {
    /// How deep composite glyphs may nest.
    private static let maxDepth = 8

    private let data: [UInt8]

    /// The font file the program was read from.
    var fileData: [UInt8] { data }
    private let glyf: Int
    private let loca: [Int]
    private var cmaps: [(platform: Int, encoding: Int, offset: Int, end: Int)] = []
    private let post: (offset: Int, length: Int)?
    private var names: [String: Int]?

    private init(_ data: [UInt8], glyf: Int, loca: [Int], unitsPerEm: Int, post: (offset: Int, length: Int)?) {
        self.data = data
        self.glyf = glyf
        self.loca = loca
        self.post = post
        super.init()
        matrix = Affine(a: 1 / Double(unitsPerEm), b: 0, c: 0, d: 1 / Double(unitsPerEm), e: 0, f: 0)
    }

    override var glyphCount: Int { loca.count - 1 }

    static func load(_ data: [UInt8]) throws -> FontProgram? {
        var start = 0
        if try Bytes.u32(data, 0) == 0x7474_6366 {
            // A collection: the first font.
            start = Int(min(try Bytes.u32(data, 12), UInt32(Int32.max)))
        }

        var tables: [String: (offset: Int, length: Int)] = [:]
        let count = try Bytes.u16(data, start + 4)
        for index in 0..<count {
            let record = start + 12 + index * 16
            guard record + 16 <= data.count else { throw FontDamage() }
            let tag = String(decoding: data[record..<record + 4], as: UTF8.self)
            let offset = try Bytes.u32(data, record + 8)
            let length = try Bytes.u32(data, record + 12)
            if offset < UInt32(data.count) {
                // A table cut short by the file keeps what is there.
                tables[tag] = (Int(offset), Int(min(length, UInt32(data.count) - offset)))
            }
        }

        if tables["glyf"] == nil, let cff = tables["CFF "] {
            return try CffProgram.load(data, cff.offset, cff.offset + cff.length)
        }
        guard let glyf = tables["glyf"], let loca = tables["loca"] else { return nil }

        var unitsPerEm = 1000
        var longOffsets = false
        if let head = tables["head"], head.length >= 54 {
            let units = try Bytes.u16(data, head.offset + 18)
            unitsPerEm = units >= 16 && units <= 16384 ? units : 1000
            longOffsets = try Bytes.s16(data, head.offset + 50) == 1
        }

        // The glyph count is what maxp says and loca can hold (PDF subsets often lack maxp).
        let entrySize = longOffsets ? 4 : 2
        let fit = loca.length / entrySize - 1
        var glyphs = fit
        if let maxp = tables["maxp"], maxp.length >= 6 { glyphs = min(try Bytes.u16(data, maxp.offset + 4), fit) }
        glyphs = min(max(glyphs, 0), maxGlyphs)
        var offsets = [Int](repeating: 0, count: glyphs + 1)
        for index in 0...glyphs {
            let value: UInt32 = longOffsets
                ? try Bytes.u32(data, loca.offset + index * 4)
                : UInt32(try Bytes.u16(data, loca.offset + index * 2)) * 2
            offsets[index] = Int(min(value, UInt32(glyf.length)))
        }

        let program = TrueTypeProgram(data, glyf: glyf.offset, loca: offsets, unitsPerEm: unitsPerEm, post: tables["post"])
        if let cmap = tables["cmap"], cmap.length >= 4 {
            let subtables = try Bytes.u16(data, cmap.offset + 2)
            for index in 0..<min(subtables, 64) {
                let record = cmap.offset + 4 + index * 8
                if record + 8 > cmap.offset + cmap.length { break }
                let offset = try Bytes.u32(data, record + 4)
                if offset < UInt32(cmap.length) {
                    program.cmaps.append((try Bytes.u16(data, record), try Bytes.u16(data, record + 2), cmap.offset + Int(offset), cmap.offset + cmap.length))
                }
            }
        }
        return program
    }

    func hasCmap(_ platform: Int, _ encoding: Int) -> Bool { cmaps.contains { $0.platform == platform && $0.encoding == encoding } }

    /// The glyph of a code in the cmap subtable of a platform and encoding, or nil.
    func lookup(_ platform: Int, _ encoding: Int, _ code: Int) -> Int? {
        for cmap in cmaps where cmap.platform == platform && cmap.encoding == encoding {
            if let glyph = try? lookupIn(cmap.offset, cmap.end, code), glyph > 0 { return glyph }
        }
        return nil
    }

    private func lookupIn(_ table: Int, _ end: Int, _ code: Int) throws -> Int? {
        switch try Bytes.u16(data, table) {
        case 0:
            return code >= 0 && code < 256 && table + 6 + code < end ? try Bytes.u8(data, table + 6 + code) : nil
        case 4:
            let segments = try Bytes.u16(data, table + 6) / 2
            let ends = table + 14
            let starts = ends + segments * 2 + 2
            let deltas = starts + segments * 2
            let ranges = deltas + segments * 2
            guard ranges + segments * 2 <= end, code >= 0, code <= 0xFFFF else { return nil }

            // The segments are sorted by their end codes: the first that ends at or after the code.
            var low = 0, high = segments
            while low < high {
                let middle = (low + high) / 2
                if try Bytes.u16(data, ends + middle * 2) < code { low = middle + 1 } else { high = middle }
            }
            guard low < segments, code >= (try Bytes.u16(data, starts + low * 2)) else { return nil }

            let first = try Bytes.u16(data, starts + low * 2)
            let delta = try Bytes.u16(data, deltas + low * 2)
            let range = try Bytes.u16(data, ranges + low * 2)
            if range == 0 { return (code + delta) & 0xFFFF }
            let at = ranges + low * 2 + range + (code - first) * 2
            let glyph = at + 2 <= end ? try Bytes.u16(data, at) : 0
            return glyph == 0 ? nil : (glyph + delta) & 0xFFFF
        case 6:
            let firstCode = try Bytes.u16(data, table + 6)
            let count = try Bytes.u16(data, table + 8)
            return code >= firstCode && code < firstCode + count ? try Bytes.u16(data, table + 10 + (code - firstCode) * 2) : nil
        case 12:
            // The groups are sorted by their first codes: the last that starts at or before the code.
            guard code >= 0 else { return nil }
            let groups = Int(min(try Bytes.u32(data, table + 12), UInt32(max(0, (end - table - 16) / 12))))
            var from = 0, to = groups
            while from < to {
                let middle = (from + to) / 2
                if try Bytes.u32(data, table + 16 + middle * 12) <= UInt32(code) { from = middle + 1 } else { to = middle }
            }
            guard from > 0 else { return nil }
            let group = table + 16 + (from - 1) * 12
            let start = try Bytes.u32(data, group)
            guard UInt32(code) <= (try Bytes.u32(data, group + 4)) else { return nil }
            let found = UInt64(try Bytes.u32(data, group + 8)) + UInt64(UInt32(code) - start)
            return found < UInt64(Self.maxGlyphs) ? Int(found) : nil
        default:
            return nil
        }
    }

    /// A glyph by its name in a `post` table of format 2.
    override func glyph(name: String) -> Int? {
        if names == nil {
            var found: [String: Int] = [:]
            try? readPostNames(&found)
            names = found
        }
        return names?[name]
    }

    private func readPostNames(_ names: inout [String: Int]) throws {
        guard let post, post.length >= 34, try Bytes.u32(data, post.offset) == 0x0002_0000 else { return }
        let declared = try Bytes.u16(data, post.offset + 32)
        let count = min(declared, glyphCount)
        var strings: [String] = []
        var at = post.offset + 34 + declared * 2
        let end = post.offset + post.length
        while at < end && strings.count < Self.maxGlyphs {
            let length = try Bytes.u8(data, at)
            if at + 1 + length > end { break }
            strings.append(String(decoding: data[at + 1..<at + 1 + length], as: UTF8.self))
            at += 1 + length
        }
        for glyph in 0..<max(count, 0) {
            let index = try Bytes.u16(data, post.offset + 34 + glyph * 2)
            let name: String? = index < 258 ? FontEncodings.macGlyphs[index] : (index - 258 < strings.count ? strings[index - 258] : nil)
            if let name, names[name] == nil { names[name] = glyph }
        }
    }

    override func read(_ glyph: Int) throws -> RasterPath? {
        let path = RasterPath()
        var points = 0
        var components = 0
        try addGlyph(path, glyph, .identity, 0, &points, &components)
        return path
    }

    private func addGlyph(_ path: RasterPath, _ glyph: Int, _ transform: Affine, _ depth: Int, _ points: inout Int, _ components: inout Int) throws {
        effort += 1
        components += 1
        guard glyph >= 0, glyph < glyphCount, depth <= Self.maxDepth, components <= Self.maxComponents else { throw FontDamage() }

        let start = loca[glyph]
        let end = loca[glyph + 1]
        if end <= start { return } // an empty glyph, a space

        var at = glyf + start
        let limit = glyf + end
        let contours = try Bytes.s16(data, at)
        if contours >= 0 {
            try addSimple(path, at, limit, contours, transform, &points)
            return
        }

        // A composite: components placed by offsets (point matching is taken as no offset) and a 2×2 transform.
        at += 10
        for _ in 0..<256 {
            let flags = try Bytes.u16(data, at)
            let index = try Bytes.u16(data, at + 2)
            at += 4
            var dx: Double, dy: Double
            if flags & 1 != 0 {
                dx = Double(try Bytes.s16(data, at))
                dy = Double(try Bytes.s16(data, at + 2))
                at += 4
            } else {
                dx = Double(Int8(truncatingIfNeeded: try Bytes.u8(data, at)))
                dy = Double(Int8(truncatingIfNeeded: try Bytes.u8(data, at + 1)))
                at += 2
            }
            if flags & 2 == 0 { (dx, dy) = (0, 0) }

            var a = 1.0, b = 0.0, c = 0.0, d = 1.0
            if flags & 8 != 0 {
                a = try f2Dot14(at)
                d = a
                at += 2
            } else if flags & 0x40 != 0 {
                a = try f2Dot14(at)
                d = try f2Dot14(at + 2)
                at += 4
            } else if flags & 0x80 != 0 {
                a = try f2Dot14(at)
                b = try f2Dot14(at + 2)
                c = try f2Dot14(at + 4)
                d = try f2Dot14(at + 6)
                at += 8
            }

            let placed = transform.after(Affine(a: a, b: b, c: c, d: d, e: dx, f: dy))
            try addGlyph(path, index, placed, depth + 1, &points, &components)
            if flags & 0x20 == 0 || at >= limit { break }
        }
    }

    private func f2Dot14(_ at: Int) throws -> Double { Double(try Bytes.s16(data, at)) / 16384 }

    private func addSimple(_ path: RasterPath, _ at: Int, _ limit: Int, _ contours: Int, _ transform: Affine, _ points: inout Int) throws {
        var ends = [Int](repeating: 0, count: contours)
        var count = 0
        for index in 0..<contours {
            ends[index] = try Bytes.u16(data, at + 10 + index * 2)
            if index > 0 && ends[index] < count { throw FontDamage() }
            count = ends[index] + 1
        }

        points += count
        effort += Int64(count)
        if points > Self.maxGlyphPoints { throw FontDamage() }

        var cursor = at + 10 + contours * 2
        cursor += 2 + (try Bytes.u16(data, cursor))
        var flags = [UInt8](repeating: 0, count: count)
        var index = 0
        while index < count {
            let flag = UInt8(try Bytes.u8(data, cursor))
            cursor += 1
            flags[index] = flag
            index += 1
            if flag & 8 != 0 {
                var repeats = try Bytes.u8(data, cursor)
                cursor += 1
                while repeats > 0 && index < count {
                    flags[index] = flag
                    index += 1
                    repeats -= 1
                }
            }
        }

        var xs = [Int](repeating: 0, count: count)
        var ys = [Int](repeating: 0, count: count)
        var value = 0
        for index in 0..<count {
            let flag = flags[index]
            if flag & 2 != 0 {
                let step = try Bytes.u8(data, cursor)
                cursor += 1
                value += flag & 0x10 != 0 ? step : -step
            } else if flag & 0x10 == 0 {
                value += try Bytes.s16(data, cursor)
                cursor += 2
            }
            xs[index] = value
        }

        value = 0
        for index in 0..<count {
            let flag = flags[index]
            if flag & 4 != 0 {
                let step = try Bytes.u8(data, cursor)
                cursor += 1
                value += flag & 0x20 != 0 ? step : -step
            } else if flag & 0x20 == 0 {
                value += try Bytes.s16(data, cursor)
                cursor += 2
            }
            ys[index] = value
        }

        if cursor > limit + 3 { throw FontDamage() }

        var first = 0
        for last in ends {
            Self.addContour(path, xs, ys, flags, first, last, transform)
            first = last + 1
        }
    }

    /// A closed contour of quadratic splines: two off-curve points imply an on-curve point between them.
    private static func addContour(_ path: RasterPath, _ xs: [Int], _ ys: [Int], _ flags: [UInt8], _ first: Int, _ last: Int, _ transform: Affine) {
        let count = last - first + 1
        if count < 2 { return }

        func point(_ index: Int) -> RasterPoint { (Double(xs[first + index % count]), Double(ys[first + index % count])) }
        func on(_ index: Int) -> Bool { flags[first + index % count] & 1 != 0 }

        // Start at an on-curve point, or between the first two off-curve points.
        var begin = (0..<count).first(where: on) ?? -1
        let start: RasterPoint
        if begin < 0 {
            let p0 = point(0), p1 = point(1)
            start = ((p0.x + p1.x) / 2, (p0.y + p1.y) / 2)
            begin = 1
        } else {
            start = point(begin)
            begin += 1
        }

        let mapped = transform.apply(start.x, start.y)
        path.moveTo(mapped.x, mapped.y)
        var current = start
        var control: RasterPoint?
        for step in 0..<count {
            let index = begin + step
            let next = point(index)
            if on(index) {
                if let c = control {
                    quad(path, current, c, next, transform)
                } else {
                    let to = transform.apply(next.x, next.y)
                    path.lineTo(to.x, to.y)
                }
                current = next
                control = nil
            } else if let c = control {
                let middle: RasterPoint = ((c.x + next.x) / 2, (c.y + next.y) / 2)
                quad(path, current, c, middle, transform)
                current = middle
                control = next
            } else {
                control = next
            }
        }

        if let c = control { quad(path, current, c, start, transform) }
        path.close()
    }

    private static func quad(_ path: RasterPath, _ from: RasterPoint, _ control: RasterPoint, _ to: RasterPoint, _ transform: Affine) {
        let c1 = transform.apply(from.x + 2.0 / 3 * (control.x - from.x), from.y + 2.0 / 3 * (control.y - from.y))
        let c2 = transform.apply(to.x + 2.0 / 3 * (control.x - to.x), to.y + 2.0 / 3 * (control.y - to.y))
        let end = transform.apply(to.x, to.y)
        path.curveTo(c1.x, c1.y, c2.x, c2.y, end.x, end.y)
    }
}

/// A CFF font (Type 2 charstrings): name-keyed with a charset and encoding, or CID-keyed with font dicts.
final class CffProgram: FontProgram {
    typealias Range = (start: Int, end: Int)

    fileprivate let data: [UInt8]
    private let charStrings: [Range]
    fileprivate let globalSubrs: [Range]
    private let localSubrs: [[Range]]
    private let fontDicts: [UInt8]
    private let charset: [Int]
    private let cid: Bool
    private let strings: [Range]
    private var encoding: [Int: Int] = [:]
    private var names: [String: Int]?
    private var cids: [Int: Int]?
    private var fdMatrices: [Affine?] = []

    private init(_ data: [UInt8], _ charStrings: [Range], _ globalSubrs: [Range], _ localSubrs: [[Range]], _ fontDicts: [UInt8], _ charset: [Int], _ cid: Bool, _ strings: [Range]) {
        self.data = data
        self.charStrings = charStrings
        self.globalSubrs = globalSubrs
        self.localSubrs = localSubrs
        self.fontDicts = fontDicts
        self.charset = charset
        self.cid = cid
        self.strings = strings
    }

    override var glyphCount: Int { charStrings.count }

    static func load(_ data: [UInt8], _ start: Int, _ end: Int) throws -> FontProgram? {
        guard end <= data.count, end - start >= 4 else { return nil }
        let header = try Bytes.u8(data, start + 2)
        let (_, afterNames) = try index(data, start + header, end)
        let (tops, afterTops) = try index(data, afterNames, end)
        let (strings, afterStrings) = try index(data, afterTops, end)
        let (globalSubrs, _) = try index(data, afterStrings, end)
        guard !tops.isEmpty else { return nil }

        let top = try dict(data, tops[0].start, tops[0].end)
        guard let charStringsAt = top[17]?.first else { return nil }
        let (charStrings, _) = try index(data, start + offset(charStringsAt), end)
        guard !charStrings.isEmpty, charStrings.count <= maxGlyphs else { return nil }

        let cid = top[1230] != nil
        var localSubrs: [[Range]]
        var fdMatrices: [Affine?] = []
        var fontDicts = [UInt8](repeating: 0, count: charStrings.count)
        if cid, let fdArrayAt = top[1236]?.first {
            // Font dicts may share a Private dict: its subroutines are read once.
            let (fds, _) = try index(data, start + offset(fdArrayAt), end)
            let dicts = try fds.prefix(256).map { try dict(data, $0.start, $0.end) }
            var shared: [[Int]: [Range]] = [:]
            localSubrs = try dicts.map { fontDict in
                let at = fontDict[18] ?? []
                let key = at.count >= 2 ? [offset(at[0]), offset(at[1])] : [-1, -1]
                if let known = shared[key] { return known }
                let read = try subrs(data, start, end, fontDict)
                shared[key] = read
                return read
            }
            fdMatrices = dicts.map { $0[1207].flatMap(matrixOf) }
            if let fdSelectAt = top[1237]?.first {
                try readFdSelect(data, start + offset(fdSelectAt), &fontDicts, localSubrs.count)
            }
        } else {
            localSubrs = [try subrs(data, start, end, top)]
        }

        let charsetOffset = top[15]?.first.map(offset) ?? 0
        let charset = try readCharset(data, start, charsetOffset, charStrings.count)
        let program = CffProgram(data, charStrings, globalSubrs, localSubrs, fontDicts, charset, cid, strings)
        let topMatrix = top[1207].flatMap(matrixOf)
        if let topMatrix { program.matrix = topMatrix }

        // A font dict's matrix applies before the top one (as FreeType reads CID fonts); without a top one it stands alone.
        program.fdMatrices = fdMatrices.map { fd in fd.map { (topMatrix ?? .identity).after($0) } }
        if !cid {
            try program.readEncoding(start, top[16]?.first.map(offset) ?? 0)
        }
        return program
    }

    private static func offset(_ value: Double) -> Int { clampToInt(value, -1, Int(Int32.max)) }

    private static func matrixOf(_ m: [Double]) -> Affine? {
        guard m.count == 6, m.allSatisfy(\.isFinite), abs(m[0] * m[3] - m[1] * m[2]) > 1e-12 else { return nil }
        return Affine(a: m[0], b: m[1], c: m[2], d: m[3], e: m[4], f: m[5])
    }

    override func matrix(of glyph: Int) -> Affine {
        guard !fdMatrices.isEmpty, glyph >= 0, glyph < fontDicts.count else { return matrix }
        return fdMatrices[min(Int(fontDicts[glyph]), fdMatrices.count - 1)] ?? matrix
    }

    private static func subrs(_ data: [UInt8], _ start: Int, _ end: Int, _ fontDict: [Int: [Double]]) throws -> [Range] {
        guard let privateAt = fontDict[18], privateAt.count >= 2 else { return [] }
        let size = offset(privateAt[0]), at = offset(privateAt[1])
        guard size >= 0, at >= 0, start + at + size <= end else { return [] }
        let privateDict = try dict(data, start + at, start + at + size)
        guard let subrsAt = privateDict[19]?.first else { return [] }
        return try index(data, start + at + offset(subrsAt), end).items
    }

    private static func readFdSelect(_ data: [UInt8], _ at: Int, _ fontDicts: inout [UInt8], _ count: Int) throws {
        let last = UInt8(max(count - 1, 0))
        switch try Bytes.u8(data, at) {
        case 0:
            for glyph in 0..<fontDicts.count { fontDicts[glyph] = min(UInt8(try Bytes.u8(data, at + 1 + glyph)), last) }
        case 3:
            let ranges = try Bytes.u16(data, at + 1)
            var reached = 0
            for index in 0..<ranges {
                // Ranges follow each other; one that goes back is damage (and could repeat the work).
                let first = max(try Bytes.u16(data, at + 3 + index * 3), reached)
                let fd = UInt8(try Bytes.u8(data, at + 5 + index * 3))
                let next = try Bytes.u16(data, at + 6 + index * 3)
                reached = max(reached, next)
                var glyph = first
                while glyph < next && glyph < fontDicts.count {
                    fontDicts[glyph] = min(fd, last)
                    glyph += 1
                }
            }
        default:
            break
        }
    }

    /// The SID (or CID) of each glyph.
    private static func readCharset(_ data: [UInt8], _ start: Int, _ offset: Int, _ glyphs: Int) throws -> [Int] {
        var charset = [Int](repeating: 0, count: glyphs)
        if offset == 0 || offset == 1 || offset == 2 {
            // ISOAdobe (and, as an approximation, the expert sets): glyph n is SID n.
            for glyph in 0..<glyphs { charset[glyph] = offset == 0 && glyph <= 228 ? glyph : 0 }
            return charset
        }

        var at = start + offset
        let format = try Bytes.u8(data, at)
        at += 1
        var next = 1
        while next < glyphs {
            if format == 0 {
                charset[next] = try Bytes.u16(data, at)
                next += 1
                at += 2
                continue
            }
            guard format == 1 || format == 2 else { break }
            let first = try Bytes.u16(data, at)
            let left = format == 1 ? try Bytes.u8(data, at + 2) : try Bytes.u16(data, at + 2)
            at += format == 1 ? 3 : 4
            var step = 0
            while step <= left && next < glyphs {
                charset[next] = first + step
                next += 1
                step += 1
            }
        }
        return charset
    }

    private func readEncoding(_ start: Int, _ offset: Int) throws {
        if offset == 0 || offset == 1 {
            // Standard (and, approximately, expert): code to name to glyph.
            for code in 0..<256 {
                let name = FontEncodings.standard[code]
                if name != ".notdef", let glyph = glyph(name: name) { encoding[code] = glyph }
            }
            return
        }

        var at = start + offset
        let format = try Bytes.u8(data, at)
        if format & 0x7F == 0 {
            let count = try Bytes.u8(data, at + 1)
            var glyph = 1
            while glyph <= count && glyph < glyphCount {
                let code = try Bytes.u8(data, at + 1 + glyph)
                if encoding[code] == nil { encoding[code] = glyph }
                glyph += 1
            }
            at += 2 + count
        } else {
            let ranges = try Bytes.u8(data, at + 1)
            var glyph = 1
            for index in 0..<ranges {
                let first = try Bytes.u8(data, at + 2 + index * 2)
                let left = try Bytes.u8(data, at + 3 + index * 2)
                var step = 0
                while step <= left && glyph < glyphCount {
                    if encoding[first + step] == nil { encoding[first + step] = glyph }
                    glyph += 1
                    step += 1
                }
            }
            at += 2 + ranges * 2
        }

        if format & 0x80 != 0 {
            let supplements = try Bytes.u8(data, at)
            for index in 0..<supplements {
                let code = try Bytes.u8(data, at + 1 + index * 3)
                if let glyph = glyph(name: string(try Bytes.u16(data, at + 2 + index * 3))) { encoding[code] = glyph }
            }
        }
    }

    private func string(_ sid: Int) -> String {
        if sid < FontEncodings.cffStrings.count { return FontEncodings.cffStrings[sid] }
        let index = sid - FontEncodings.cffStrings.count
        guard index < strings.count else { return "" }
        // Latin-1, as the .NET port reads the strings.
        return String(data[strings[index].start..<strings[index].end].map { Character(Unicode.Scalar($0)) })
    }

    override func glyph(name: String) -> Int? {
        if cid { return nil }
        if names == nil {
            var found: [String: Int] = [:]
            for glyph in 0..<charset.count {
                let key = string(charset[glyph])
                if found[key] == nil { found[key] = glyph }
            }
            names = found
        }
        return names?[name]
    }

    override func glyph(code: Int) -> Int? { encoding[code] }

    override func glyph(cid: Int) -> Int {
        guard self.cid else { return cid }
        if cids == nil {
            var found: [Int: Int] = [:]
            for glyph in 0..<charset.count where found[charset[glyph]] == nil { found[charset[glyph]] = glyph }
            cids = found
        }
        return cids?[cid] ?? 0
    }

    /// An INDEX: its items as byte ranges and where it ends.
    static func index(_ data: [UInt8], _ at: Int, _ end: Int) throws -> (items: [Range], end: Int) {
        let count = try Bytes.u16(data, at)
        if count == 0 { return ([], at + 2) }
        let size = try Bytes.u8(data, at + 2)
        guard size >= 1 && size <= 4 else { throw FontDamage() }

        let offsets = at + 3
        let base = offsets + (count + 1) * size - 1
        var items: [Range] = []
        items.reserveCapacity(count)
        var previous = try Bytes.offset(data, offsets, size)
        for index in 1...count {
            let next = try Bytes.offset(data, offsets + index * size, size)
            guard next >= previous, base + next <= end else { throw FontDamage() }
            items.append((base + previous, base + next))
            previous = next
        }
        return (items, base + previous)
    }

    /// A DICT: operands by operator (escaped operators as 1200 + the second byte).
    static func dict(_ data: [UInt8], _ start: Int, _ end: Int) throws -> [Int: [Double]] {
        var result: [Int: [Double]] = [:]
        var operands: [Double] = []
        var at = start
        while at < end {
            let b0 = try Bytes.u8(data, at)
            if b0 <= 21 {
                var op = b0
                if b0 == 12 {
                    at += 1
                    op = 1200 + (try Bytes.u8(data, at))
                }
                at += 1
                result[op] = operands
                operands.removeAll()
                continue
            }
            if operands.count > 48 { throw FontDamage() }

            switch b0 {
            case 28:
                operands.append(Double(Int16(truncatingIfNeeded: try Bytes.u16(data, at + 1))))
                at += 3
            case 29:
                operands.append(Double(Int32(bitPattern: try Bytes.u32(data, at + 1))))
                at += 5
            case 30:
                at = try real(data, at + 1, end, &operands)
            case 32...246:
                operands.append(Double(b0 - 139))
                at += 1
            case 247...250:
                operands.append(Double((b0 - 247) * 256 + (try Bytes.u8(data, at + 1)) + 108))
                at += 2
            case 251...254:
                operands.append(Double(-(b0 - 251) * 256 - (try Bytes.u8(data, at + 1)) - 108))
                at += 2
            default:
                at += 1
            }
        }
        return result
    }

    private static func real(_ data: [UInt8], _ start: Int, _ end: Int, _ operands: inout [Double]) throws -> Int {
        var text = ""
        var at = start
        while at < end && text.count < 64 {
            let b = try Bytes.u8(data, at)
            at += 1
            for nibble in [b >> 4, b & 0xF] {
                switch nibble {
                case 0...9: text.append(Character(Unicode.Scalar(UInt8(48 + nibble))))
                case 0xA: text.append(".")
                case 0xB: text.append("E")
                case 0xC: text.append("E-")
                case 0xE: text.append("-")
                case 0xF:
                    operands.append(Double(text) ?? 0)
                    return at
                default: break
                }
            }
        }
        operands.append(0)
        return at
    }

    override func read(_ glyph: Int) throws -> RasterPath? {
        let builder = OutlineBuilder()
        try run(builder, glyph, 0)
        builder.finish()
        return builder.path
    }

    fileprivate func run(_ builder: OutlineBuilder, _ glyph: Int, _ depth: Int) throws {
        // A CID font without font dicts is damage, as in .NET (whose index error drops the glyph).
        guard !localSubrs.isEmpty else { throw FontDamage() }
        let range = charStrings[glyph]
        let local = localSubrs[min(Int(fontDicts[glyph]), localSubrs.count - 1)]
        let interpreter = Type2Interpreter(font: self, builder: builder, local: local, depth: depth)
        try interpreter.execute(range.start, range.end, 0)
    }
}

/// The Type 2 charstring machine (Adobe TN 5177): outlines only; hints are skipped.
private final class Type2Interpreter {
    private let font: CffProgram
    private let builder: OutlineBuilder
    private let local: [CffProgram.Range]
    private let depth: Int
    private var stack = [Double](repeating: 0, count: 48)
    private var transient = [Double](repeating: 0, count: 32)
    private var count = 0
    private var stems = 0
    private var widthDone = false
    private var ended = false
    private var operations = 0

    init(font: CffProgram, builder: OutlineBuilder, local: [CffProgram.Range], depth: Int) {
        self.font = font
        self.builder = builder
        self.local = local
        self.depth = depth
    }

    func execute(_ start: Int, _ end: Int, _ level: Int) throws {
        guard level <= 10 else { throw FontDamage() }
        let data = font.data
        var at = start
        while at < end && !ended {
            font.effort += 1
            operations += 1
            if operations > 100_000 { throw FontDamage() }

            let b0 = Int(data[at])
            if b0 >= 32 || b0 == 28 {
                let value: Double
                if b0 == 28 {
                    value = Double(Int16(truncatingIfNeeded: try Bytes.u16(data, at + 1)))
                    at += 3
                } else if b0 <= 246 {
                    value = Double(b0 - 139)
                    at += 1
                } else if b0 <= 250 {
                    value = Double((b0 - 247) * 256 + (try Bytes.u8(data, at + 1)) + 108)
                    at += 2
                } else if b0 <= 254 {
                    value = Double(-(b0 - 251) * 256 - (try Bytes.u8(data, at + 1)) - 108)
                    at += 2
                } else {
                    value = Double(Int32(bitPattern: try Bytes.u32(data, at + 1))) / 65536
                    at += 5
                }
                try push(value)
                continue
            }

            at += 1
            switch b0 {
            case 1, 3, 18, 23: // hstem, vstem, hstemhm, vstemhm
                width(count % 2 == 1)
                stems += count / 2
                count = 0
            case 19, 20: // hintmask, cntrmask: stems before it are vstems
                width(count % 2 == 1)
                stems += count / 2
                count = 0
                at += (stems + 7) / 8
            case 21: // rmoveto
                width(count > 2)
                builder.moveBy(arg(count - 2), arg(count - 1))
                try builder.check()
                count = 0
            case 22: // hmoveto
                width(count > 1)
                builder.moveBy(arg(count - 1), 0)
                try builder.check()
                count = 0
            case 4: // vmoveto
                width(count > 1)
                builder.moveBy(0, arg(count - 1))
                try builder.check()
                count = 0
            case 5: // rlineto
                var index = 0
                while index + 1 < count {
                    builder.lineBy(stack[index], stack[index + 1])
                    index += 2
                }
                try builder.check()
                count = 0
            case 6, 7: // hlineto, vlineto: alternating
                var horizontal = b0 == 6
                for index in 0..<count {
                    builder.lineBy(horizontal ? stack[index] : 0, horizontal ? 0 : stack[index])
                    horizontal.toggle()
                }
                try builder.check()
                count = 0
            case 8: // rrcurveto
                var index = 0
                while index + 5 < count {
                    curve(index)
                    index += 6
                }
                try builder.check()
                count = 0
            case 24: // rcurveline
                var curves = 0
                while curves + 6 <= count - 2 {
                    curve(curves)
                    curves += 6
                }
                if curves + 1 < count { builder.lineBy(stack[curves], stack[curves + 1]) }
                try builder.check()
                count = 0
            case 25: // rlinecurve
                var lines = 0
                while lines + 2 <= count - 6 {
                    builder.lineBy(stack[lines], stack[lines + 1])
                    lines += 2
                }
                if lines + 5 < count { curve(lines) }
                try builder.check()
                count = 0
            case 26: // vvcurveto
                var index = 0
                var dx1 = 0.0
                if count % 4 == 1 {
                    dx1 = stack[0]
                    index = 1
                }
                while index + 3 < count {
                    builder.curveBy(dx1, stack[index], stack[index + 1], stack[index + 2], 0, stack[index + 3])
                    dx1 = 0
                    index += 4
                }
                try builder.check()
                count = 0
            case 27: // hhcurveto
                var index = 0
                var dy1 = 0.0
                if count % 4 == 1 {
                    dy1 = stack[0]
                    index = 1
                }
                while index + 3 < count {
                    builder.curveBy(stack[index], dy1, stack[index + 1], stack[index + 2], stack[index + 3], 0)
                    dy1 = 0
                    index += 4
                }
                try builder.check()
                count = 0
            case 30, 31: // vhcurveto, hvcurveto: alternating, the last may end with a free coordinate
                var horizontal = b0 == 31
                var index = 0
                while index + 3 < count {
                    let last = index + 5 == count ? stack[index + 4] : 0
                    if horizontal {
                        builder.curveBy(stack[index], 0, stack[index + 1], stack[index + 2], last, stack[index + 3])
                    } else {
                        builder.curveBy(0, stack[index], stack[index + 1], stack[index + 2], stack[index + 3], last)
                    }
                    horizontal.toggle()
                    index += 4
                }
                try builder.check()
                count = 0
            case 10: // callsubr
                try callSubr(local, level)
            case 29: // callgsubr
                try callSubr(font.globalSubrs, level)
            case 11: // return
                return
            case 14: // endchar, with four arguments an accented character (seac)
                width(count == 1 || count == 5)
                if count >= 4 {
                    let adx = arg(count - 4), ady = arg(count - 3)
                    let baseCode = clampToInt(arg(count - 2), -1, 256), accentCode = clampToInt(arg(count - 1), -1, 256)
                    try accent(baseCode, accentCode, adx, ady)
                }
                ended = true
                return
            case 12:
                try escape(try Bytes.u8(data, at))
                at += 1
            default:
                count = 0
            }
        }
    }

    private func push(_ value: Double) throws {
        guard count < stack.count else { throw FontDamage() }
        stack[count] = value
        count += 1
    }

    private func pop() throws -> Double {
        guard count > 0 else { throw FontDamage() }
        count -= 1
        return stack[count]
    }

    private func arg(_ index: Int) -> Double { index >= 0 && index < count ? stack[index] : 0 }

    /// The first operand of the first stack-clearing operator may be the advance width; it is dropped.
    private func width(_ present: Bool) {
        if !widthDone && present && count > 0 {
            for index in 0..<count - 1 { stack[index] = stack[index + 1] }
            count -= 1
        }
        widthDone = true
    }

    private func curve(_ index: Int) {
        builder.curveBy(stack[index], stack[index + 1], stack[index + 2], stack[index + 3], stack[index + 4], stack[index + 5])
    }

    private func callSubr(_ subrs: [CffProgram.Range], _ level: Int) throws {
        let bias = subrs.count < 1240 ? 107 : subrs.count < 33900 ? 1131 : 32768
        let index = clampToInt(try pop(), -(1 << 20), 1 << 20) + bias
        guard index >= 0 && index < subrs.count else { throw FontDamage() }
        try execute(subrs[index].start, subrs[index].end, level + 1)
    }

    private func accent(_ baseCode: Int, _ accentCode: Int, _ adx: Double, _ ady: Double) throws {
        guard depth == 0, baseCode >= 0, baseCode <= 255, accentCode >= 0, accentCode <= 255 else { return }
        if let baseGlyph = font.glyph(name: FontEncodings.standard[baseCode]) {
            builder.finish()
            try font.run(builder.nested(0, 0), baseGlyph, depth + 1)
        }
        if let accentGlyph = font.glyph(name: FontEncodings.standard[accentCode]) {
            builder.finish()
            try font.run(builder.nested(adx, ady), accentGlyph, depth + 1)
        }
    }

    private func binary(_ function: (Double, Double) -> Double) throws {
        let b = try pop()
        let a = try pop()
        try push(function(a, b))
    }

    private func escape(_ op: Int) throws {
        switch op {
        case 35: // flex
            if count >= 12 {
                curve(0)
                curve(6)
            }
            try builder.check()
            count = 0
        case 34: // hflex
            if count >= 7 {
                let s = stack
                builder.curveBy(s[0], 0, s[1], s[2], s[3], 0)
                builder.curveBy(s[4], 0, s[5], -s[2], s[6], 0)
            }
            try builder.check()
            count = 0
        case 36: // hflex1
            if count >= 9 {
                let s = stack
                let back: Double = -(s[1] + s[3] + s[7])
                builder.curveBy(s[0], s[1], s[2], s[3], s[4], 0)
                builder.curveBy(s[5], 0, s[6], s[7], s[8], back)
            }
            try builder.check()
            count = 0
        case 37: // flex1: the last point moves along the axis the curve travels most
            if count >= 11 {
                let s = stack
                let dx: Double = s[0] + s[2] + s[4] + s[6] + s[8]
                let dy: Double = s[1] + s[3] + s[5] + s[7] + s[9]
                builder.curveBy(s[0], s[1], s[2], s[3], s[4], s[5])
                if abs(dx) > abs(dy) {
                    builder.curveBy(s[6], s[7], s[8], s[9], s[10], -dy)
                } else {
                    builder.curveBy(s[6], s[7], s[8], s[9], -dx, s[10])
                }
            }
            try builder.check()
            count = 0
        case 3: try binary { $0 != 0 && $1 != 0 ? 1 : 0 } // and
        case 4: try binary { $0 != 0 || $1 != 0 ? 1 : 0 } // or
        case 5: try push(try pop() == 0 ? 1 : 0) // not
        case 9: try push(abs(try pop()))
        case 10: try binary { $0 + $1 }
        case 11: try binary { $0 - $1 }
        case 12: try binary { $1 == 0 ? 0 : $0 / $1 }
        case 14: try push(-(try pop()))
        case 15: try binary { $0 == $1 ? 1 : 0 }
        case 18: _ = try pop() // drop
        case 20: // put
            let slot = clampToInt(try pop(), -1, 32)
            let stored = try pop()
            if slot >= 0 && slot < 32 { transient[slot] = stored }
        case 21: // get
            let from = clampToInt(try pop(), -1, 32)
            try push(from >= 0 && from < 32 ? transient[from] : 0)
        case 22: // ifelse
            let v2 = try pop(), v1 = try pop(), s2 = try pop(), s1 = try pop()
            try push(v1 <= v2 ? s1 : s2)
        case 23: try push(0.5) // random: a fixed value keeps the output the same
        case 24: try binary { $0 * $1 }
        case 26: try push((max(try pop(), 0)).squareRoot())
        case 27: // dup
            let top = try pop()
            try push(top)
            try push(top)
        case 28: // exch
            let y = try pop(), x = try pop()
            try push(y)
            try push(x)
        case 29: // index
            let i = clampToInt(try pop(), -1, 64)
            try push(i < 0 || i >= count ? (count > 0 ? stack[count - 1] : 0) : stack[count - 1 - i])
        case 30: // roll
            let shift = clampToInt(try pop(), -(1 << 20), 1 << 20)
            let n = clampToInt(try pop(), 0, 64)
            if n > 0 && n <= count {
                let part = Array(stack[(count - n)..<count])
                for k in 0..<n { stack[count - n + (((k + shift) % n) + n) % n] = part[k] }
            }
        default:
            count = 0
        }
    }
}

/// Builds a glyph outline from relative moves, as charstrings draw; each moveto closes the figure before.
final class OutlineBuilder {
    private(set) var x = 0.0
    private(set) var y = 0.0
    private let offsetX: Double
    private let offsetY: Double
    private var open = false
    private var points = 0

    let path: RasterPath

    init() {
        path = RasterPath()
        offsetX = 0
        offsetY = 0
    }

    private init(_ path: RasterPath, _ x: Double, _ y: Double) {
        self.path = path
        offsetX = x
        offsetY = y
    }

    /// The same path, drawn from another origin (the parts of an accented character).
    func nested(_ x: Double, _ y: Double) -> OutlineBuilder { OutlineBuilder(path, x, y) }

    func setPoint(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    func moveBy(_ dx: Double, _ dy: Double) {
        finish()
        x += dx
        y += dy
        points += 1
        path.moveTo(x + offsetX, y + offsetY)
        open = true
    }

    func lineBy(_ dx: Double, _ dy: Double) {
        begin()
        x += dx
        y += dy
        points += 1
        path.lineTo(x + offsetX, y + offsetY)
    }

    func curveBy(_ dx1: Double, _ dy1: Double, _ dx2: Double, _ dy2: Double, _ dx3: Double, _ dy3: Double) {
        begin()
        let x1 = x + dx1, y1 = y + dy1
        let x2 = x1 + dx2, y2 = y1 + dy2
        x = x2 + dx3
        y = y2 + dy3
        points += 3
        path.curveTo(x1 + offsetX, y1 + offsetY, x2 + offsetX, y2 + offsetY, x + offsetX, y + offsetY)
    }

    /// Too many points for one glyph: damage (the charstring operators check after drawing).
    func check() throws {
        if points > FontProgram.maxGlyphPoints { throw FontDamage() }
    }

    func finish() {
        if open {
            path.close()
            open = false
        }
    }

    // A charstring may draw before its first moveto; it starts at the current point.
    private func begin() {
        if !open {
            path.moveTo(x + offsetX, y + offsetY)
            open = true
        }
    }
}

/// A Type 1 font (FontFile): the eexec-encrypted Private dictionary with Subrs and CharStrings.
final class Type1Program: FontProgram {
    fileprivate var charStrings: [[UInt8]] = []
    private var names: [String: Int] = [:]
    private var encoding: [Int: String] = [:]
    fileprivate var subrs: [[UInt8]?] = []
    private var lenIV = 4

    override var glyphCount: Int { charStrings.count }

    override func glyph(name: String) -> Int? { names[name] }

    override func glyph(code: Int) -> Int? { encoding[code].flatMap { names[$0] } }

    static func load(_ input: [UInt8], _ inputLength1: Int) throws -> FontProgram? {
        var data = input
        var length1 = inputLength1

        // A PFB file: segments of clear text and binary, each with a six-byte header.
        if data[0] == 0x80 {
            var joined: [UInt8] = []
            var firstLength = 0
            var at = 0
            while at + 6 <= data.count && data[at] == 0x80 && (data[at + 1] == 1 || data[at + 1] == 2) {
                let declared = Int(data[at + 2]) | Int(data[at + 3]) << 8 | Int(data[at + 4]) << 16 | Int(data[at + 5]) << 24
                let length = min(declared, data.count - at - 6)
                if data[at + 1] == 1 && firstLength == 0 { firstLength = length }
                joined.append(contentsOf: data[(at + 6)..<(at + 6 + length)])
                at += 6 + length
            }
            data = joined
            length1 = firstLength
        }

        // Searched in the bytes: as a Swift string, \r\n would be one character and offsets would shift.
        let marker = Array("eexec".utf8)
        guard data.count >= marker.count,
              let eexec = (0...(data.count - marker.count)).first(where: { data[$0..<$0 + marker.count].elementsEqual(marker) }) else { return nil }

        var binaryStart = length1 > eexec && length1 < data.count ? length1 : eexec + 5
        while binaryStart < data.count && [32, 13, 10, 9].contains(data[binaryStart]) { binaryStart += 1 }

        let program = Type1Program()
        program.readClearText(String(data[..<eexec].map { Character(Unicode.Scalar($0)) }))
        var encrypted = Array(data[min(binaryStart, data.count)...])
        if encrypted.count >= 4 && encrypted.prefix(4).allSatisfy(isHexDigit) { encrypted = fromHex(encrypted) }
        program.readPrivate(decrypt(encrypted, 55665, 4))

        // Subroutines are decrypted once; a glyph may call one thousands of times.
        program.subrs = program.subrs.map { $0.map { program.plain($0) } }
        return program.charStrings.isEmpty ? nil : program
    }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || ((byte | 0x20) >= 97 && (byte | 0x20) <= 102)
    }

    private static func fromHex(_ hex: [UInt8]) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(hex.count / 2)
        var high = -1
        for b in hex {
            let value: Int
            if b >= 48 && b <= 57 {
                value = Int(b) - 48
            } else if (b | 0x20) >= 97 && (b | 0x20) <= 102 {
                value = Int(b | 0x20) - 97 + 10
            } else {
                continue
            }
            if high < 0 {
                high = value
            } else {
                output.append(UInt8(high << 4 | value))
                high = -1
            }
        }
        return output
    }

    static func decrypt(_ data: [UInt8], _ key: Int, _ skip: Int) -> [UInt8] {
        var r = key
        var output = [UInt8](repeating: 0, count: max(data.count - skip, 0))
        for index in 0..<data.count {
            let cipher = Int(data[index])
            let plain = UInt8(truncatingIfNeeded: cipher ^ (r >> 8))
            r = ((cipher + r) &* 52845 &+ 22719) & 0xFFFF
            if index >= skip { output[index - skip] = plain }
        }
        return output
    }

    private func readClearText(_ text: String) {
        if let matrixRange = text.range(of: "/FontMatrix"),
           let open = text[matrixRange.upperBound...].firstIndex(where: { $0 == "[" || $0 == "{" }),
           let close = text[open...].firstIndex(where: { $0 == "]" || $0 == "}" }) {
            let values = text[text.index(after: open)..<close]
                .split(whereSeparator: \.isWhitespace)
                .map { Double($0) ?? .nan }
            if values.count == 6, values.allSatisfy(\.isFinite), abs(values[0] * values[3] - values[1] * values[2]) > 1e-12 {
                matrix = Affine(a: values[0], b: values[1], c: values[2], d: values[3], e: values[4], f: values[5])
            }
        }

        guard let encodingRange = text.range(of: "/Encoding") else { return }
        let rest = text[encodingRange.lowerBound...]
        if rest.hasPrefix("/Encoding StandardEncoding") {
            for code in 0..<256 where FontEncodings.standard[code] != ".notdef" { encoding[code] = FontEncodings.standard[code] }
            return
        }

        // dup <code> /<name> put, up to the readonly def that ends the array.
        let end = rest.range(of: " def")?.lowerBound ?? rest.endIndex
        let tokens = rest[..<end].split(whereSeparator: \.isWhitespace)
        var index = 0
        while index + 3 < tokens.count {
            if tokens[index] == "dup", let code = Int(tokens[index + 1]), code >= 0, code < 256,
               tokens[index + 2].hasPrefix("/"), tokens[index + 3] == "put" {
                encoding[code] = String(tokens[index + 2].dropFirst())
            }
            index += 1
        }
    }

    /// Reads /lenIV, /Subrs and /CharStrings from the decrypted Private part.
    private func readPrivate(_ data: [UInt8]) {
        func isSpace(_ b: UInt8) -> Bool { b == 32 || b == 13 || b == 10 || b == 9 }
        var at = 0
        var tokens: [String] = []
        var section = 0 // 1: Subrs, 2: CharStrings
        while at < data.count {
            if isSpace(data[at]) {
                at += 1
                continue
            }

            let start = at
            while at < data.count && !isSpace(data[at]) { at += 1 }
            let token = String(data[start..<at].map { Character(Unicode.Scalar($0)) })
            if token == "/Subrs" { section = 1 }
            if token == "/CharStrings" { section = 2 }
            if tokens.last == "/lenIV", let value = Int(token), value >= -1, value <= 16 { lenIV = value }

            // <length> RD <binary>: the binary follows one space after the RD token.
            if token == "RD" || token == "-|", let last = tokens.last, let length = Int(last), length >= 0, length <= data.count - at - 1 {
                let binary = Array(data[(at + 1)..<(at + 1 + length)])
                at += 1 + length
                if section == 1, tokens.count >= 2, let subr = Int(tokens[tokens.count - 2]), subr >= 0, subr < 65_536 {
                    while subrs.count <= subr { subrs.append(nil) }
                    subrs[subr] = binary
                } else if section == 2, tokens.count >= 2, tokens[tokens.count - 2].hasPrefix("/"), charStrings.count < Self.maxGlyphs {
                    let name = String(tokens[tokens.count - 2].dropFirst())
                    if names[name] == nil { names[name] = charStrings.count }
                    charStrings.append(binary)
                }
                tokens.removeAll()
                continue
            }

            tokens.append(token)
            if tokens.count > 8 { tokens.removeFirst() }
        }
    }

    fileprivate func plain(_ charString: [UInt8]) -> [UInt8] { lenIV < 0 ? charString : Self.decrypt(charString, 4330, lenIV) }

    override func read(_ glyph: Int) throws -> RasterPath? {
        let builder = OutlineBuilder()
        try Type1Interpreter(font: self, builder: builder, depth: 0).execute(plain(charStrings[glyph]), 0)
        builder.finish()
        return builder.path
    }
}

/// The Type 1 charstring machine (Adobe Type 1 Font Format, chapter 6) with flex and accented characters.
private final class Type1Interpreter {
    private let font: Type1Program
    private let builder: OutlineBuilder
    private let depth: Int
    private var stack = [Double](repeating: 0, count: 24)
    private var results: [Double] = []
    private var flex: [RasterPoint] = []
    private var count = 0
    private var flexing = false
    private var ended = false
    private var operations = 0
    private var flexOrigin: RasterPoint = (0, 0)

    init(font: Type1Program, builder: OutlineBuilder, depth: Int) {
        self.font = font
        self.builder = builder
        self.depth = depth
    }

    func execute(_ code: [UInt8], _ level: Int) throws {
        guard level <= 10 else { throw FontDamage() }
        var at = 0
        while at < code.count && !ended {
            font.effort += 1
            operations += 1
            if operations > 100_000 { throw FontDamage() }

            let v = Int(code[at])
            at += 1
            if v >= 32 {
                let value: Double
                if v <= 246 {
                    value = Double(v - 139)
                } else if v <= 250 {
                    value = Double((v - 247) * 256 + (try Bytes.u8(code, at)) + 108)
                    at += 1
                } else if v <= 254 {
                    value = Double(-(v - 251) * 256 - (try Bytes.u8(code, at)) - 108)
                    at += 1
                } else {
                    value = Double(Int32(bitPattern: try Bytes.u32(code, at)))
                    at += 4
                }
                try push(value)
                continue
            }

            switch v {
            case 13: // hsbw: side bearing and width; the glyph starts at the side bearing
                builder.setPoint(builder.x + arg(0), builder.y)
                count = 0
            case 9: // closepath
                builder.finish()
                count = 0
            case 21: // rmoveto
                moveBy(arg(0), arg(1))
            case 22: // hmoveto
                moveBy(arg(0), 0)
            case 4: // vmoveto
                moveBy(0, arg(0))
            case 5:
                builder.lineBy(arg(0), arg(1))
                count = 0
            case 6:
                builder.lineBy(arg(0), 0)
                count = 0
            case 7:
                builder.lineBy(0, arg(0))
                count = 0
            case 8:
                builder.curveBy(arg(0), arg(1), arg(2), arg(3), arg(4), arg(5))
                count = 0
            case 30: // vhcurveto
                builder.curveBy(0, arg(0), arg(1), arg(2), arg(3), 0)
                count = 0
            case 31: // hvcurveto
                builder.curveBy(arg(0), 0, arg(1), arg(2), 0, arg(3))
                count = 0
            case 10: // callsubr
                let index = count > 0 ? clampToInt(try pop(), -1, 1 << 20) : -1
                guard index >= 0, index < font.subrs.count, let subr = font.subrs[index] else { throw FontDamage() }
                try execute(subr, level + 1)
            case 11: // return
                return
            case 14: // endchar
                builder.finish()
                ended = true
                return
            case 12:
                try escape(try Bytes.u8(code, at))
                at += 1
            default: // hstem, vstem and the rest only hint
                count = 0
            }
            try builder.check()
        }
    }

    private func push(_ value: Double) throws {
        guard count < stack.count else { throw FontDamage() }
        stack[count] = value
        count += 1
    }

    private func pop() throws -> Double {
        guard count > 0 else { throw FontDamage() }
        count -= 1
        return stack[count]
    }

    private func arg(_ index: Int) -> Double { index < count ? stack[index] : 0 }

    private func moveBy(_ dx: Double, _ dy: Double) {
        if flexing {
            // Inside flex the moves collect the curve points.
            builder.setPoint(builder.x + dx, builder.y + dy)
            flex.append((builder.x, builder.y))
        } else {
            builder.moveBy(dx, dy)
        }
        count = 0
    }

    private func escape(_ op: Int) throws {
        switch op {
        case 6: // seac: asb adx ady bchar achar
            let asb = arg(0), adx = arg(1), ady = arg(2)
            let baseCode = clampToInt(arg(3), -1, 256), accentCode = clampToInt(arg(4), -1, 256)
            count = 0
            if depth == 0 && baseCode >= 0 && baseCode < 256 && accentCode >= 0 && accentCode < 256 {
                builder.finish()
                if let baseGlyph = font.glyph(name: FontEncodings.standard[baseCode]) {
                    try Type1Interpreter(font: font, builder: builder.nested(0, 0), depth: 1).execute(font.plain(font.charStrings[baseGlyph]), 0)
                }
                if let accentGlyph = font.glyph(name: FontEncodings.standard[accentCode]) {
                    // As FreeType places it: the accent's own side bearing applies from adx - asb.
                    try Type1Interpreter(font: font, builder: builder.nested(adx - asb, ady), depth: 1).execute(font.plain(font.charStrings[accentGlyph]), 0)
                }
            }
            ended = true
        case 7: // sbw
            builder.setPoint(builder.x + arg(0), builder.y + arg(1))
            count = 0
        case 12: // div
            if count >= 2 {
                let divisor = try pop()
                stack[count - 1] = divisor == 0 ? 0 : stack[count - 1] / divisor
            }
        case 16: // callothersubr: flex (0, 1, 2), hint replacement (3) and the rest
            let other = count > 0 ? clampToInt(try pop(), -1, 1 << 20) : -1
            let arguments = count > 0 ? min(clampToInt(try pop(), 0, 24), count) : 0
            let values = Array(stack[(count - arguments)..<count])
            count -= arguments
            if other == 1 {
                flexing = true
                flex.removeAll()
                flexOrigin = (builder.x, builder.y)
            } else if other == 0 && flexing {
                // A reference point, then the two curves' control and end points.
                flexing = false
                if flex.count >= 7 {
                    draw(1)
                    draw(4)
                }
            }
            for value in values.reversed() { results.append(value) }
        case 17: // pop
            try push(results.popLast() ?? 0)
        default: // dotsection, vstem3, hstem3, setcurrentpoint (the point is kept already)
            count = 0
        }
    }

    /// One flex curve from three collected points, drawn from where the flex began.
    private func draw(_ first: Int) {
        let start = first == 1 ? flexOrigin : flex[first - 1]
        let c1 = flex[first], c2 = flex[first + 1], end = flex[first + 2]
        builder.setPoint(start.x, start.y)
        builder.curveBy(c1.x - start.x, c1.y - start.y, c2.x - c1.x, c2.y - c1.y, end.x - c2.x, end.y - c2.y)
    }
}
