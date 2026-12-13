import RegletCore

/// Walks a grpprl: each sprm with the position and length of its operand (MS-DOC 2.2.5).
enum Sprms {
    static func read(_ grpprl: [UInt8]) -> [(sprm: Int, offset: Int, length: Int)] {
        var result: [(sprm: Int, offset: Int, length: Int)] = []
        var at = 0
        while at + 2 <= grpprl.count {
            let sprm = Int(grpprl[at]) | Int(grpprl[at + 1]) << 8
            at += 2
            var length: Int
            switch sprm >> 13 {
            case 0, 1: length = 1
            case 2, 4, 5: length = 2
            case 3: length = 4
            case 7: length = 3
            default:
                if at >= grpprl.count { return result }
                if sprm == 0xD608 || sprm == 0xD606 {
                    // sprmTDefTable: a two-byte count of the bytes after it, plus one.
                    if at + 2 > grpprl.count { return result }
                    length = 2 + max((Int(grpprl[at]) | Int(grpprl[at + 1]) << 8) - 1, 0)
                } else if sprm == 0xC615, grpprl[at] == 255, at + 1 < grpprl.count {
                    // sprmPChgTabs too long for its count byte: the deleted and the added tabs give its size.
                    let deleted = Int(grpprl[at + 1])
                    let added = at + 2 + deleted * 4 < grpprl.count ? Int(grpprl[at + 2 + deleted * 4]) : 0
                    length = 3 + deleted * 4 + added * 3
                } else {
                    length = 1 + Int(grpprl[at])
                }
            }
            if at + length > grpprl.count { return result }
            result.append((sprm, at, length))
            at += length
        }
        return result
    }

    /// The operand of a variable sprm without its count byte.
    static func variable(_ grpprl: [UInt8], _ offset: Int, _ length: Int) -> [UInt8] {
        length > 1 ? Array(grpprl[(offset + 1)..<(offset + length)]) : []
    }

    /// Four bytes at an offset, or fewer where the grpprl ends.
    static func four(_ grpprl: [UInt8], _ offset: Int) -> [UInt8] { Array(grpprl[offset..<min(offset + 4, grpprl.count)]) }

    static func short(_ grpprl: [UInt8], _ offset: Int) -> Int { Int(Int16(truncatingIfNeeded: (try? DocFile.u16(grpprl, offset)) ?? 0)) }

    static func word(_ grpprl: [UInt8], _ offset: Int) -> Int { (try? DocFile.u16(grpprl, offset)) ?? 0 }

    static func int(_ grpprl: [UInt8], _ offset: Int) -> Int { (try? DocFile.i32(grpprl, offset)) ?? 0 }
}

/// A border (BRC or BRC80): its line, width in eighths of a point and colour (nil: automatic).
struct DocBorder {
    let type: Int
    let eighths: Int
    let color: Int?

    var isVisible: Bool { type != 0 && type != 255 && eighths != 255 }

    /// A BRC80 (4 bytes): width, type, colour index, flags.
    static func from80(_ brc: [UInt8]) -> DocBorder? {
        guard brc.count >= 4, !(brc[0] == 0xFF && brc[1] == 0xFF && brc[2] == 0xFF && brc[3] == 0xFF) else { return nil }
        return DocBorder(type: Int(brc[1]), eighths: Int(brc[0]), color: DocColors.fromIco(Int(brc[2])))
    }

    /// A BRC (8 bytes): colour, width, type, flags.
    static func from(_ brc: [UInt8]) -> DocBorder? {
        guard brc.count >= 8, !(brc[4] == 0xFF && brc[5] == 0xFF) else { return nil }
        return DocBorder(type: Int(brc[5]), eighths: Int(brc[4]), color: DocColors.fromColorRef(brc))
    }
}

/// Word's colours: the 16 indexed ones and COLORREFs, as 0xRRGGBB (nil: automatic).
enum DocColors {
    private static let indexed = [
        0x000000, 0x0000FF, 0x00FFFF, 0x00FF00, 0xFF00FF, 0xFF0000, 0xFFFF00, 0xFFFFFF,
        0x000080, 0x008080, 0x008000, 0x800080, 0x800000, 0x808000, 0x808080, 0xC0C0C0,
    ]

    static func fromIco(_ ico: Int) -> Int? { ico >= 1 && ico <= 16 ? indexed[ico - 1] : nil }

    /// A COLORREF: red, green, blue and 0xFF for automatic.
    static func fromColorRef(_ value: [UInt8], _ offset: Int = 0) -> Int? {
        guard offset >= 0, value.count >= offset + 4, value[offset + 3] != 0xFF else { return nil }
        return Int(value[offset]) << 16 | Int(value[offset + 1]) << 8 | Int(value[offset + 2])
    }

    /// The background colour of a SHD (10 bytes: foreground, background, pattern); nil when clear.
    static func fromShd(_ shd: [UInt8]) -> Int? {
        guard shd.count >= 10 else { return nil }
        let pattern = Int(shd[8]) | Int(shd[9]) << 8
        let background = fromColorRef(shd, 4)
        switch pattern {
        case 1: return fromColorRef(shd) ?? 0x000000
        case 0xFFFF: return nil
        default: return background
        }
    }

    /// The background colour of a SHD80 (2 bytes: foreground and background index, pattern).
    static func fromShd80(_ shd: Int) -> Int? {
        let (foreground, background, pattern) = (shd & 0x1F, (shd >> 5) & 0x1F, shd >> 10)
        return pattern == 1 ? fromIco(foreground) ?? 0x000000 : fromIco(background)
    }
}

/// Character properties (CHP), as far as the reader writes them.
struct Chp {
    var bold = false, italic = false, strike = false, doubleStrike = false, outline = false, shadow = false
    var smallCaps = false, caps = false, hidden = false, emboss = false, imprint = false
    var special = false, fieldData = false, inserted = false, deleted = false
    var underline = 0, halfPoints = 20, position = 0, superscript = 0, spacing = 0, scale = 100, font = 0
    var highlight = 0, pictureFc = -1, insertAuthor = 0, deleteAuthor = 0, insertDate = 0, deleteDate = 0
    var color: Int?, background: Int?
    var symbol: (font: Int, character: UInt16)?

    /// Applies the character sprms of a grpprl; toggles take their "as the style" values from `style`.
    mutating func apply(_ grpprl: [UInt8], _ style: Chp, _ characterStyle: (Int) -> Chp?) {
        var reference = style
        for (sprm, at, length) in Sprms.read(grpprl) where (sprm >> 10) & 7 == 2 {
            func toggle(_ value: Bool) -> Bool {
                switch grpprl[at] {
                case 0: return false
                case 1: return true
                case 0x80: return value
                case 0x81: return !value
                default: return true
                }
            }
            switch sprm {
            case 0x0835: bold = toggle(reference.bold)
            case 0x0836: italic = toggle(reference.italic)
            case 0x0837: strike = toggle(reference.strike)
            case 0x2A53: doubleStrike = grpprl[at] != 0
            case 0x0838: outline = toggle(reference.outline)
            case 0x0839: shadow = toggle(reference.shadow)
            case 0x083A: smallCaps = toggle(reference.smallCaps)
            case 0x083B: caps = toggle(reference.caps)
            case 0x083C: hidden = toggle(reference.hidden)
            case 0x0858: emboss = toggle(reference.emboss)
            case 0x0854: imprint = toggle(reference.imprint)
            case 0x2A3E: underline = Int(grpprl[at])
            case 0x4A43: halfPoints = min(max(Sprms.short(grpprl, at), 2), 3276)
            case 0x4845: position = Sprms.short(grpprl, at)
            case 0x2A48: superscript = Int(grpprl[at])
            case 0x8840: spacing = Sprms.short(grpprl, at)
            case 0x4852: scale = min(max(Sprms.short(grpprl, at), 1), 600)
            case 0x2A42: color = DocColors.fromIco(Int(grpprl[at]))
            case 0x6870: color = DocColors.fromColorRef(Sprms.four(grpprl, at))
            case 0x2A0C: highlight = Int(grpprl[at])
            case 0x4866: background = DocColors.fromShd80(Sprms.word(grpprl, at))
            case 0xCA71: background = DocColors.fromShd(Sprms.variable(grpprl, at, length))
            case 0x4A4F: font = Sprms.word(grpprl, at)
            case 0x0855: special = grpprl[at] != 0
            case 0x0806: fieldData = grpprl[at] != 0
            case 0x6A03: pictureFc = Sprms.int(grpprl, at)
            case 0x6A09: symbol = (Sprms.word(grpprl, at), UInt16(Sprms.word(grpprl, at + 2)))
            case 0x0801: inserted = grpprl[at] != 0
            case 0x4804: insertAuthor = Sprms.word(grpprl, at)
            case 0x6805: insertDate = Sprms.int(grpprl, at)
            case 0x0800: deleted = grpprl[at] != 0
            case 0x4863: deleteAuthor = Sprms.word(grpprl, at)
            case 0x6864: deleteDate = Sprms.int(grpprl, at)
            case 0x4A30:
                // A character style: its properties under the direct ones that follow.
                if let applied = characterStyle(Sprms.word(grpprl, at)) {
                    copyFormatting(applied)
                    reference = applied
                }
            case 0x2A33:
                copyFormatting(reference)
            default:
                break
            }
        }
    }

    /// Takes over the formatting of another CHP, not the special marks of a run.
    mutating func copyFormatting(_ other: Chp) {
        (bold, italic, strike, doubleStrike, outline, shadow, smallCaps, caps, hidden) =
            (other.bold, other.italic, other.strike, other.doubleStrike, other.outline, other.shadow, other.smallCaps, other.caps, other.hidden)
        (emboss, imprint, underline, halfPoints, position, superscript, spacing, scale) =
            (other.emboss, other.imprint, other.underline, other.halfPoints, other.position, other.superscript, other.spacing, other.scale)
        (font, highlight, color, background) = (other.font, other.highlight, other.color, other.background)
    }
}

/// Paragraph properties (PAP), with the row of a table row's end mark.
struct Pap {
    var style = 0, alignment = 0, left = 0, right = 0, firstLine = 0, before = 0, after = 0, line = 240, outline = 9
    var list = 0, level = 0, depth = 0
    var multipleLines = true, keep = false, keepNext = false, pageBreakBefore = false, widowControl = true
    var rightToLeft = false, inTable = false, rowEnd = false, innerCell = false, innerRowEnd = false
    var top: DocBorder?, leftBorder: DocBorder?, bottom: DocBorder?, rightBorder: DocBorder?
    var background: Int?
    var tabs: [(position: Int, kind: Int, leader: Int)] = []

    private static let maxTabs = 64

    /// Applies the paragraph sprms of a grpprl.
    mutating func apply(_ grpprl: [UInt8]) {
        for (sprm, at, length) in Sprms.read(grpprl) {
            switch sprm {
            case 0x4600: style = Sprms.word(grpprl, at)
            case 0x2403, 0x2461: alignment = Int(grpprl[at])
            case 0x2405: keep = grpprl[at] != 0
            case 0x2406: keepNext = grpprl[at] != 0
            case 0x2407: pageBreakBefore = grpprl[at] != 0
            case 0x2431: widowControl = grpprl[at] != 0
            case 0x260A: level = min(Int(grpprl[at]), 8)
            case 0x460B: list = Sprms.short(grpprl, at)
            case 0x840E, 0x845D: right = Sprms.short(grpprl, at)
            case 0x840F, 0x845E: left = Sprms.short(grpprl, at)
            case 0x8411, 0x8460: firstLine = Sprms.short(grpprl, at)
            case 0x6412: (line, multipleLines) = (Sprms.short(grpprl, at), Sprms.short(grpprl, at + 2) != 0)
            case 0xA413: before = Sprms.word(grpprl, at)
            case 0xA414: after = Sprms.word(grpprl, at)
            case 0x2416: inTable = grpprl[at] != 0
            case 0x2417: rowEnd = grpprl[at] != 0
            case 0x6649: depth = min(max(Sprms.int(grpprl, at), 0), 64)
            case 0x664A: depth = min(max(depth + Sprms.int(grpprl, at), 0), 64)
            case 0x244B: innerCell = grpprl[at] != 0
            case 0x244C: innerRowEnd = grpprl[at] != 0
            case 0x2640: outline = Int(grpprl[at])
            case 0x2441: rightToLeft = grpprl[at] != 0
            case 0x6424: top = DocBorder.from80(Sprms.four(grpprl, at))
            case 0x6425: leftBorder = DocBorder.from80(Sprms.four(grpprl, at))
            case 0x6426: bottom = DocBorder.from80(Sprms.four(grpprl, at))
            case 0x6427: rightBorder = DocBorder.from80(Sprms.four(grpprl, at))
            case 0xC64E: top = DocBorder.from(Sprms.variable(grpprl, at, length))
            case 0xC64F: leftBorder = DocBorder.from(Sprms.variable(grpprl, at, length))
            case 0xC650: bottom = DocBorder.from(Sprms.variable(grpprl, at, length))
            case 0xC651: rightBorder = DocBorder.from(Sprms.variable(grpprl, at, length))
            case 0x442D: background = DocColors.fromShd80(Sprms.word(grpprl, at))
            case 0xC64D: background = DocColors.fromShd(Sprms.variable(grpprl, at, length))
            case 0xC60D, 0xC615: changeTabs(Sprms.variable(grpprl, at, length), withReach: sprm == 0xC615)
            default:
                break
            }
        }
    }

    /// sprmPChgTabsPapx and sprmPChgTabs: tab stops deleted, then added (in the second, each deletion with a reach).
    private mutating func changeTabs(_ operand: [UInt8], withReach: Bool) {
        guard !operand.isEmpty else { return }
        let deleted = Int(operand[0])
        var at = 1
        var removed: [Int] = []
        var index = 0
        while index < deleted, at + index * 2 + 2 <= operand.count {
            removed.append(Sprms.short(operand, at + index * 2))
            index += 1
        }
        at += deleted * (withReach ? 4 : 2)
        tabs.removeAll { removed.contains($0.position) }
        guard at < operand.count else { return }
        let added = Int(operand[at])
        at += 1
        index = 0
        while index < added, at + added * 2 + index < operand.count {
            let position = Sprms.short(operand, at + index * 2)
            let descriptor = Int(operand[at + added * 2 + index])
            tabs.removeAll { $0.position == position }
            if tabs.count >= Self.maxTabs { break } // Word's own limit; more would only slow the reader down
            tabs.append((position, descriptor & 0x07, (descriptor >> 3) & 0x07))
            index += 1
        }
        tabs.sort { $0.position < $1.position }
    }
}

/// Section properties (SEP).
struct Sep {
    var breakKind = 2, width = 12240, height = 15840, left = 1800, right = 1800, top = 1440, bottom = 1440
    var header = 720, footer = 720, columns = 1, columnSpace = 720, pageStart = 1
    var lineModulus = 0, lineDistance = 0, lineStart = 1, lineRestart = 0
    var landscape = false, titlePage = false, restartPages = false

    mutating func apply(_ grpprl: [UInt8]) {
        for (sprm, at, _) in Sprms.read(grpprl) {
            switch sprm {
            case 0x3009: breakKind = Int(grpprl[at])
            case 0xB01F: width = Sprms.word(grpprl, at)
            case 0xB020: height = Sprms.word(grpprl, at)
            case 0xB021: left = Sprms.word(grpprl, at)
            case 0xB022: right = Sprms.word(grpprl, at)
            case 0x9023: top = abs(Sprms.short(grpprl, at))
            case 0x9024: bottom = abs(Sprms.short(grpprl, at))
            case 0xB017: header = Sprms.word(grpprl, at)
            case 0xB018: footer = Sprms.word(grpprl, at)
            case 0x301D: landscape = grpprl[at] == 2
            case 0x500B: columns = min(max(Sprms.word(grpprl, at) + 1, 1), 45)
            case 0x900C: columnSpace = Sprms.word(grpprl, at)
            case 0x300A: titlePage = grpprl[at] != 0
            case 0x3011: restartPages = grpprl[at] != 0
            case 0x501C: pageStart = Sprms.word(grpprl, at)
            case 0x7044: pageStart = Sprms.int(grpprl, at)
            case 0x5015: lineModulus = Sprms.word(grpprl, at)
            case 0x9016: lineDistance = Sprms.short(grpprl, at)
            case 0x501B: lineStart = Sprms.word(grpprl, at) + 1
            case 0x3013: lineRestart = Int(grpprl[at])
            default: break
            }
        }
    }
}
