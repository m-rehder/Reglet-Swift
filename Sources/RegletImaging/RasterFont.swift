import Foundation
import RegletCore
import RegletFonts
import RegletPdf

/// A PDF font as the rasterizer draws it (ADR-0053 phase 7b): how a string splits into codes, the width of each, and
/// the glyph outline a code shows, from the embedded program (TrueType, CFF, Type 1), from an installed font that
/// stands in for one that is not embedded, or from a Type 3 glyph procedure.
final class RasterFont {
    private static let maxCidMappings = 65_536

    /// Real CMaps have a handful of code space ranges; each code is matched against all of them.
    private static let maxCodespaceRanges = 256

    private static let sans = ["Helvetica", "Arial", "Liberation Sans", "Arimo", "Nimbus Sans", "Nimbus Sans L", "DejaVu Sans", "Noto Sans"]
    private static let serif = ["Times", "Times New Roman", "Liberation Serif", "Tinos", "Nimbus Roman", "DejaVu Serif", "Noto Serif"]
    private static let mono = ["Courier", "Courier New", "Liberation Mono", "Cousine", "Nimbus Mono PS", "DejaVu Sans Mono", "Noto Sans Mono"]

    typealias Glyph = (outline: RasterPath, matrix: Affine)
    private typealias Span = (low: UInt32, high: UInt32)
    private typealias CidSpan = (low: UInt32, high: UInt32, cid: Int)

    private var codespace: [(length: Int, low: UInt32, high: UInt32)] = []
    private var cidRanges: [(length: Int, low: UInt32, high: UInt32, cid: Int)] = []
    private var glyphs: [Int64: Glyph?] = [:]
    private var cidsByLength: [[CidSpan]]?
    private var codespaceByLength: [[Span]]?
    private var names = [String?](repeating: nil, count: 256)
    private var widths: (Int) -> Double? = { _ in nil }
    private var standard: PdfStandardFontMetrics?
    private var program: FontProgram?
    private var cidToGid: [UInt8]?
    private var identityCids = true
    private var substitute: TrueTypeProgram?
    private var substituteFont: TrueTypeFont?

    /// The stand-in's file, when it allows embedding (XPS embeds it).
    private var substituteData: [UInt8]?
    private var syntheticItalic = false
    private var toUnicode: PdfToUnicodeMap?

    private(set) var composite = false
    private(set) var vertical = false

    /// The vertical origin and advance of a vertical font (`/DW2`, glyph units).
    private(set) var verticalMetrics: (originY: Double, advance: Double) = (880, -1000)

    /// A Type 3 font: its glyph procedures, resources and matrix.
    private(set) var charProcs: PdfDictionary?
    private(set) var resources: PdfDictionary?
    private(set) var fontMatrix = Affine(a: 0.001, b: 0, c: 0, d: 0.001, e: 0, f: 0)

    /// Why the font's text cannot be drawn, or nil.
    private(set) var problem: String?

    /// Whether a stand-in font lacked a character it was asked for.
    private(set) var missing = false

    /// A note on how the font is drawn (a stand-in for a damaged program), or nil.
    private(set) var note: String?

    /// The operators, points and components the font's programs have read: the page's work counts them.
    var effort: Int64 { (program?.effort ?? 0) + (substitute?.effort ?? 0) }

    private init() {}

    static func broken(_ problem: String) -> RasterFont {
        let font = RasterFont()
        font.problem = problem
        return font
    }

    static func load(_ file: PdfFile, _ font: PdfDictionary, _ cache: FontCache) throws -> RasterFont {
        let result = RasterFont()
        let subtype = try file.name(font["Subtype"])
        let baseFont = try file.name(font["BaseFont"]) ?? ""
        var descriptor = try file.dictionary(font["FontDescriptor"])
        if let toUnicode = try file.getStream(font["ToUnicode"]) {
            result.toUnicode = try PdfToUnicodeMap.parse(String(decoding: try cache.decode(toUnicode), as: UTF8.self))
        }

        if subtype == "Type3" {
            result.charProcs = try file.dictionary(font["CharProcs"])
            result.resources = try file.dictionary(font["Resources"])
            if let items = try file.array(font["FontMatrix"]), items.count == 6 {
                let m = try items.map { try file.number($0) }
                if m.allSatisfy({ $0 != nil && $0!.isFinite }), abs(m[0]! * m[3]! - m[1]! * m[2]!) > 1e-12 {
                    result.fontMatrix = Affine(a: m[0]!, b: m[1]!, c: m[2]!, d: m[3]!, e: m[4]!, f: m[5]!)
                }
            }
            try result.readEncoding(file, font, symbolic: true, defaultTable: nil)
            result.widths = try PdfFontDecoder.simpleWidths(file, font)
            return result
        }

        if subtype == "Type0" {
            result.composite = true
            var descendant: PdfDictionary?
            if let descendants = try file.array(font["DescendantFonts"]), !descendants.isEmpty {
                descendant = try file.dictionary(descendants[0])
            }
            try result.readCMap(file, font["Encoding"], cache)
            result.widths = try PdfFontDecoder.cidWidths(file, font)
            if let descendant {
                descriptor = try file.dictionary(descendant["FontDescriptor"])
                if let dw2 = try file.array(descendant["DW2"]), dw2.count == 2,
                   let originY = try file.number(dw2[0]), let advance = try file.number(dw2[1]), originY.isFinite, advance.isFinite {
                    result.verticalMetrics = (originY, advance)
                }
                if let map = try file.getStream(descendant["CIDToGIDMap"]) {
                    result.cidToGid = try cache.decode(map)
                    result.identityCids = false
                }
            }
        } else {
            let flags = try descriptor.flatMap { try file.integer($0["Flags"]) } ?? 0
            let symbolic = flags & 4 != 0 && flags & 32 == 0
            try result.readEncoding(file, font, symbolic: symbolic, defaultTable: symbolic ? nil : FontEncodings.standard)
            result.widths = try PdfFontDecoder.simpleWidths(file, font)
            let bold = baseFont.range(of: "Bold", options: .caseInsensitive) != nil
            let italic = baseFont.range(of: "Italic", options: .caseInsensitive) != nil || baseFont.range(of: "Oblique", options: .caseInsensitive) != nil
            result.standard = PdfStandardFontMetrics(PdfStandardFonts.resolve(baseFont, bold, italic))
        }

        // The embedded program, else an installed font of the same family or class.
        var embedded = false
        if let descriptor {
            for key in ["FontFile2", "FontFile3", "FontFile"] {
                if let stream = try file.getStream(descriptor[key]) {
                    embedded = true
                    let length1 = clampToInt(Double(try file.integer(stream.dictionary["Length1"]) ?? 0), 0, Int(Int32.max))
                    result.program = try cache.program(stream, length1)
                    break
                }
            }
        }

        if result.program == nil {
            try result.chooseStandIn(file, cache, baseFont, descriptor)
            if result.substitute == nil {
                result.problem = embedded
                    ? "PDF raster: text in an embedded font that cannot be read is left out; no installed font stands in."
                    : "PDF raster: text in a font that is not embedded is left out; no installed font stands in."
            } else if embedded {
                result.note = "PDF raster: an embedded font that cannot be read is drawn with an installed font."
            }
        }
        return result
    }

    /// The codes of a string: the code, its CID (composite fonts) and whether word spacing applies.
    func codes(_ bytes: [UInt8]) -> [(code: Int, cid: Int, space: Bool)] {
        var codes: [(code: Int, cid: Int, space: Bool)] = []
        codes.reserveCapacity(bytes.count)
        if !composite {
            for b in bytes { codes.append((Int(b), Int(b), b == 32)) }
            return codes
        }

        var at = 0
        while at < bytes.count {
            let (length, code) = nextCode(bytes, at)
            at += length
            codes.append((Int(code), cid(code, length), length == 1 && code == 32))
        }
        return codes
    }

    /// The advance of a code in text space (1 = the font size).
    func width(_ code: Int, _ cid: Int) -> Double {
        if charProcs != nil { return (widths(code) ?? 0) * fontMatrix.a }
        var width = widths(composite ? cid : code)
        if width == nil, let standard, let point = codePoint(code) { width = standard.width(point) }
        return (width ?? 500) / 1000
    }

    /// The TrueType program XPS text can embed (ADR-0053 phase 8): the PDF's own, or an installed font standing in that
    /// allows embedding (then subset when written); nil for other fonts, which XPS draws as outlines.
    var embeddable: XpsFont? {
        if let program = program as? TrueTypeProgram { return XpsFont(data: program.fileData, standIn: nil, italic: false) }
        if program == nil, substitute != nil, let font = substituteFont, let data = substituteData {
            return XpsFont(data: data, standIn: font, italic: syntheticItalic)
        }
        return nil
    }

    /// The glyph of `embeddable` a code shows, or nil when there is none to draw.
    func glyphIndex(_ code: Int, _ cid: Int) -> Int? {
        if let program = program as? TrueTypeProgram {
            guard let index = composite ? compositeGlyph(program, cid) : simpleGlyph(program, code), index >= 0, index < program.glyphCount else { return nil }
            return index
        }

        let point = codePoint(code)
        let stand = point.flatMap { point in substituteFont.map { Int($0.glyphId(point)) } } ?? 0
        if stand == 0 {
            // As when drawn: a character the stand-in lacks is left out and reported.
            if let point, let scalar = Unicode.Scalar(UInt32(min(point, 0xFFFF))), scalar.properties.isWhitespace {
            } else {
                missing = true
            }
            return nil
        }
        return stand
    }

    /// How much a glyph of `embeddable` is stretched across: a stand-in to the width the PDF gives, as drawn.
    func stretch(_ code: Int, _ cid: Int, _ glyph: Int) -> Double {
        guard program == nil, let substitute, let font = substituteFont else { return 1 }
        let advance = Double(font.advanceWidth(UInt16(truncatingIfNeeded: glyph))) * substitute.matrix.a
        let width = self.width(code, cid)
        return advance > 0 && width > 0 ? min(max(width / advance, 0.25), 4) : 1
    }

    /// The text a code stands for (ToUnicode, else its glyph name), empty when unknown.
    func text(_ code: Int) -> String {
        if let toUnicode, let text = toUnicode.get(code) { return text }
        return codePoint(code).flatMap { Unicode.Scalar(UInt32(clamping: $0)) }.map { String(Character($0)) } ?? ""
    }

    /// The glyph name a code has in a simple font (Type 3 procedures are found by it).
    func name(_ code: Int) -> String? { code >= 0 && code < 256 ? names[code] : nil }

    /// The outline of a code and the matrix from its units to text space, or nil for nothing to draw.
    func glyph(_ code: Int, _ cid: Int) -> Glyph? {
        let key = Int64(code) << 32 | Int64(UInt32(truncatingIfNeeded: cid))
        if let known = glyphs[key] { return known }
        let found = findGlyph(code, cid)
        glyphs[key] = .some(found)
        return found
    }

    private func findGlyph(_ code: Int, _ cid: Int) -> Glyph? {
        if let program {
            let glyph = composite ? compositeGlyph(program, cid) : simpleGlyph(program, code)
            guard let index = glyph, let outline = program.outline(index) else { return nil }
            return (outline, program.matrix(of: index))
        }

        guard let substitute, let font = substituteFont else { return nil }

        // A character the stand-in lacks (or a CID with no known character) is left out and reported.
        let point = codePoint(code)
        let stand = point.map { Int(font.glyphId($0)) } ?? 0
        guard stand != 0, let shape = substitute.outline(stand) else {
            if let point, let scalar = Unicode.Scalar(UInt32(min(point, 0xFFFF))), scalar.properties.isWhitespace {
                // A blank the stand-in lacks draws nothing anyway.
            } else {
                missing = true
            }
            return nil
        }

        // The installed font is stretched to the widths the PDF gives (as poppler does), and slanted for a missing italic.
        var matrix = substitute.matrix
        let advance = Double(font.advanceWidth(UInt16(stand))) * matrix.a
        let width = self.width(code, cid)
        let stretch = advance > 0 && width > 0 ? min(max(width / advance, 0.25), 4) : 1
        matrix = Affine(a: stretch, b: 0, c: 0, d: 1, e: 0, f: 0).after(matrix)
        if syntheticItalic { matrix = Affine(a: 1, b: 0, c: 0.2, d: 1, e: 0, f: 0).after(matrix) }
        return (shape, matrix)
    }

    private func compositeGlyph(_ program: FontProgram, _ cid: Int) -> Int? {
        if program is CffProgram { return program.glyph(cid: cid) }
        guard !identityCids, let map = cidToGid else { return cid }
        return 2 * cid + 1 < map.count ? Int(map[2 * cid]) << 8 | Int(map[2 * cid + 1]) : 0
    }

    private func simpleGlyph(_ program: FontProgram, _ code: Int) -> Int? {
        let name = self.name(code)
        guard let trueType = program as? TrueTypeProgram else {
            return name.flatMap { program.glyph(name: $0) } ?? program.glyph(code: code) ?? (program is CffProgram ? program.glyph(cid: code) : nil)
        }

        // ISO 32000-1, 9.6.6.4, with the fallbacks viewers use for symbolic and cmap-less subsets.
        var glyph: Int?
        if let name, let point = Self.codePointOf(name) {
            glyph = trueType.lookup(3, 1, point) ?? trueType.lookup(3, 10, point)
        }
        if glyph == nil, let name, trueType.hasCmap(1, 0), let mac = FontEncodings.macRoman.firstIndex(of: name) {
            glyph = trueType.lookup(1, 0, mac)
        }
        if glyph == nil, let name { glyph = trueType.glyph(name: name) }
        if glyph == nil && trueType.hasCmap(3, 0) {
            glyph = trueType.lookup(3, 0, code) ?? trueType.lookup(3, 0, 0xF000 + code) ?? trueType.lookup(3, 0, 0xF100 + code) ?? trueType.lookup(3, 0, 0xF200 + code)
        }
        if glyph == nil { glyph = trueType.lookup(1, 0, code) ?? trueType.lookup(3, 1, code) ?? trueType.lookup(3, 10, code) }
        if glyph == nil && !trueType.hasCmap(3, 0) && !trueType.hasCmap(3, 1) && !trueType.hasCmap(3, 10) && !trueType.hasCmap(1, 0) {
            glyph = code
        }
        return glyph
    }

    /// The character a code stands for: from ToUnicode, else from its glyph name.
    private func codePoint(_ code: Int) -> Int? {
        if let toUnicode, let text = toUnicode.get(code), let first = text.unicodeScalars.first {
            return first.value == 0xFFFD ? nil : Int(first.value)
        }
        return name(code).flatMap(Self.codePointOf)
    }

    private static func codePointOf(_ name: String) -> Int? {
        if let point = FontEncodings.codePoints[name] { return point }
        return PdfGlyphNames.toUnicode(name)?.unicodeScalars.first.map { Int($0.value) }
    }

    /// The glyph names of a simple font: a base encoding (or the font's own) with `/Differences`.
    private func readEncoding(_ file: PdfFile, _ font: PdfDictionary, symbolic: Bool, defaultTable: [String]?) throws {
        let encoding = font["Encoding"]
        var baseName = try file.name(encoding)
        if baseName == nil, let dictionary = try file.dictionary(encoding) { baseName = try file.name(dictionary["BaseEncoding"]) }
        let table: [String]?
        switch baseName {
        case "WinAnsiEncoding": table = FontEncodings.winAnsi
        case "MacRomanEncoding": table = FontEncodings.macRoman
        case "StandardEncoding": table = FontEncodings.standard
        default: table = symbolic ? nil : defaultTable
        }

        if let table {
            for code in 0..<256 { names[code] = table[code] == ".notdef" ? nil : table[code] }
        }

        if let map = try file.dictionary(encoding), let differences = try file.array(map["Differences"]) {
            var code = 0
            for item in differences.prefix(4096) {
                if let number = try file.integer(item) {
                    code = Int(min(max(number, 0), 256))
                } else if let name = try file.name(item), code < 256 {
                    names[code] = name
                    code += 1
                }
            }
        }
    }

    /// The CMap of a composite font: Identity-H/V, or an embedded CMap's code space and CID mappings.
    private func readCMap(_ file: PdfFile, _ encoding: PdfValue?, _ cache: FontCache) throws {
        if let name = try file.name(encoding) {
            vertical = name.hasSuffix("-V")
            if name != "Identity-H" && name != "Identity-V" {
                note = "PDF raster: text in a predefined CMap other than Identity is read as two-byte codes."
            }
            return
        }

        guard let stream = try file.getStream(encoding) else { return }
        vertical = try file.integer(stream.dictionary["WMode"]) == 1
        let parser = PdfObjectParser(PdfLexer(try cache.decode(stream)))
        var operands: [PdfValue] = []
        func bytes(_ value: PdfValue) -> [UInt8]? {
            if case let .string(bytes) = value, bytes.count >= 1, bytes.count <= 4 { return bytes }
            return nil
        }
        func cid(_ value: PdfValue) -> Int? {
            if case let .integer(number) = value, number >= 0, number < 65_536 { return Int(number) }
            return nil
        }

        while parser.peek(0).kind != .endOfFile && cidRanges.count < Self.maxCidMappings {
            if parser.peek(0).kind != .keyword {
                operands.append(try parser.parseValue())
                if operands.count > 3 * Self.maxCidMappings { break }
                continue
            }

            switch parser.advance().text {
            case "endcodespacerange":
                var index = 0
                while index + 1 < operands.count {
                    if let low = bytes(operands[index]), let high = bytes(operands[index + 1]), high.count == low.count, codespace.count < Self.maxCodespaceRanges {
                        codespace.append((low.count, Self.number(low), Self.number(high)))
                    }
                    index += 2
                }
            case "endcidrange":
                var index = 0
                while index + 2 < operands.count {
                    if let low = bytes(operands[index]), let high = bytes(operands[index + 1]), let first = cid(operands[index + 2]) {
                        cidRanges.append((low.count, Self.number(low), Self.number(high), first))
                    }
                    index += 3
                }
            case "endcidchar":
                var index = 0
                while index + 1 < operands.count {
                    if let code = bytes(operands[index]), let value = cid(operands[index + 1]) {
                        let number = Self.number(code)
                        cidRanges.append((code.count, number, number, value))
                    }
                    index += 2
                }
            default:
                break
            }
            operands.removeAll(keepingCapacity: true)
        }
    }

    private static func number(_ bytes: [UInt8]) -> UInt32 { bytes.reduce(0) { $0 << 8 | UInt32($1) } }

    /// The last span that starts at or before the value (spans sorted by their first value).
    private static func search<T>(_ spans: [T], _ value: UInt32, _ low: (T) -> UInt32) -> Int {
        var from = 0, to = spans.count
        while from < to {
            let middle = (from + to) / 2
            if low(spans[middle]) <= value { from = middle + 1 } else { to = middle }
        }
        return from - 1
    }

    /// The next code: the shortest byte sequence that lies in a code space range (two bytes without one).
    private func nextCode(_ bytes: [UInt8], _ at: Int) -> (length: Int, code: UInt32) {
        if codespace.isEmpty {
            return at + 1 < bytes.count ? (2, UInt32(bytes[at]) << 8 | UInt32(bytes[at + 1])) : (1, UInt32(bytes[at]))
        }

        // By length, sorted by the first code: a code is in the last range that starts at or before it.
        if codespaceByLength == nil {
            codespaceByLength = (0...4).map { size in
                codespace.filter { $0.length == size }.map { Span($0.low, $0.high) }.sorted { $0.low < $1.low }
            }
        }
        let byLength = codespaceByLength!
        var code: UInt32 = 0
        var length = 1
        while length <= 4 && at + length <= bytes.count {
            code = code << 8 | UInt32(bytes[at + length - 1])
            let ranges = byLength[length]
            let found = Self.search(ranges, code) { $0.low }
            if found >= 0 && code <= ranges[found].high { return (length, code) }
            length += 1
        }

        // Not in any range: as many bytes as the shortest range takes (ISO 32000-1, 9.7.6.3).
        let shortest = min(byLength.firstIndex { !$0.isEmpty } ?? 1, bytes.count - at)
        code = 0
        for index in 0..<shortest { code = code << 8 | UInt32(bytes[at + index]) }
        return (shortest, code)
    }

    /// The CID of a code; CIDs are 16-bit, anything beyond is CID 0.
    private func cid(_ code: UInt32, _ length: Int) -> Int {
        let found = findCid(code, length)
        return found >= 0 && found <= 0xFFFF ? Int(found) : 0
    }

    private func findCid(_ code: UInt32, _ length: Int) -> Int64 {
        if cidRanges.isEmpty { return Int64(code) }

        // By code length, sorted by the first code: the last range that starts at or before the code.
        if cidsByLength == nil {
            cidsByLength = (0...4).map { size in
                cidRanges.filter { $0.length == size }.map { CidSpan($0.low, $0.high, $0.cid) }.sorted { $0.low < $1.low }
            }
        }
        let ranges = cidsByLength![length]
        let found = Self.search(ranges, code) { $0.low }
        guard found >= 0, code <= ranges[found].high else { return 0 }
        return Int64(ranges[found].cid) + Int64(code - ranges[found].low)
    }

    /// An installed font for one that is not embedded: the same family, else one of its class.
    private func chooseStandIn(_ file: PdfFile, _ cache: FontCache, _ baseFont: String, _ descriptor: PdfDictionary?) throws {
        let characters = Array(baseFont)
        let name = characters.count > 7 && characters[6] == "+" ? String(characters[7...]) : baseFont
        let family = String(name.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "-" || $0 == "," }).first ?? "")
        let flags = try descriptor.flatMap { try file.integer($0["Flags"]) } ?? 0
        let weight = try descriptor.flatMap { try file.number($0["FontWeight"]) }
        let angle = try descriptor.flatMap { try file.number($0["ItalicAngle"]) }
        func has(_ word: String) -> Bool { name.range(of: word, options: .caseInsensitive) != nil }
        let bold = has("Bold") || has("Black") || has("Heavy") || (weight ?? 0) >= 600 || flags & 0x40000 != 0
        let italic = has("Italic") || has("Oblique") || (angle != nil && angle! != 0) || flags & 64 != 0

        func starts(_ prefix: String) -> Bool { family.lowercased().hasPrefix(prefix.lowercased()) }
        var candidates = [family, Self.spaced(family)]
        if starts("Helvetica") || starts("Arial") {
            candidates += Self.sans
        } else if starts("Times") {
            candidates += Self.serif
        } else if starts("Courier") {
            candidates += Self.mono
        } else if family == "Symbol" {
        } else if family == "ZapfDingbats" {
            candidates.append("Zapf Dingbats")
        } else if flags & 1 != 0 {
            candidates += Self.mono
        } else if flags & 2 != 0 {
            candidates += Self.serif
        } else {
            candidates += Self.sans
        }

        for candidate in candidates where !candidate.isEmpty {
            if let match = cache.fonts.match(candidate, bold: bold, italic: italic), let program = cache.standIn(match.face) {
                substitute = program
                substituteFont = try match.face.font
                substituteData = match.face.canEmbed ? try match.face.rawData : nil
                syntheticItalic = match.syntheticItalic
                return
            }
        }
    }

    /// "TimesNewRoman" as "Times New Roman".
    private static func spaced(_ name: String) -> String {
        var result = ""
        var previous: Character?
        for character in name {
            if let previous, character.isUppercase, previous.isLowercase { result.append(" ") }
            result.append(character)
            previous = character
        }
        return result
    }
}

/// The font programs of one page, each read once however many fonts share it, and the installed fonts.
final class FontCache {
    private var programs: [ObjectIdentifier: FontProgram?] = [:]
    private var standIns: [ObjectIdentifier: TrueTypeProgram?] = [:]
    private let installed: () -> FontCollection
    let decode: (PdfStreamValue) throws -> [UInt8]

    /// The fonts for stand-ins, read when the first font needs one (the system's take a while to read).
    private(set) lazy var fonts: FontCollection = installed()

    init(_ fonts: @escaping () -> FontCollection, _ decode: @escaping (PdfStreamValue) throws -> [UInt8]) {
        installed = fonts
        self.decode = decode
    }

    func program(_ stream: PdfStreamValue, _ length1: Int) throws -> FontProgram? {
        // A stream is known by its dictionary, which the file reads once.
        let key = ObjectIdentifier(stream.dictionary)
        if let known = programs[key] { return known }
        let program = FontProgram.open(try decode(stream), length1: length1)
        programs[key] = .some(program)
        return program
    }

    func standIn(_ face: FontFace) -> TrueTypeProgram? {
        let key = ObjectIdentifier(face)
        if let known = standIns[key] { return known }
        let program = (try? TrueTypeProgram.load(face.rawData)) as? TrueTypeProgram
        standIns[key] = .some(program)
        return program
    }
}

/// A TrueType font XPS text embeds: its program's bytes, the installed font it stands in with (subset to the glyphs used
/// when written), and whether italic is simulated.
struct XpsFont {
    let data: [UInt8]
    let standIn: TrueTypeFont?
    let italic: Bool
}
