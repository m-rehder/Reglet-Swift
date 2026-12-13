import Foundation
import RegletCore

/// A length as CSS gives it before layout: points, a percentage of the containing block, or `auto` (as .NET `CssLength`).
struct CssLength: Equatable {
    enum Kind { case points, percent, auto, none }

    let value: Double
    let kind: Kind

    static let zero = CssLength(value: 0, kind: .points)
    static let auto = CssLength(value: 0, kind: .auto)
    static let none = CssLength(value: 0, kind: .none)

    static func points(_ value: Double) -> CssLength { CssLength(value: value, kind: .points) }

    var isAuto: Bool { kind == .auto }
    var isNone: Bool { kind == .none }

    /// The length in points; a percentage of `reference`, auto and none as `fallback`. Nested percentages multiply; the
    /// result stays within the largest length, so no infinity reaches the PDF.
    func resolve(_ reference: Double, fallback: Double = 0) -> Double {
        switch kind {
        case .points: return value
        case .percent: return min(max(value * reference / 100, -CssValues.maxLength), CssValues.maxLength)
        default: return fallback
        }
    }
}

/// Parsing of CSS values: lengths, colours and the words of a value.
enum CssValues {
    /// CSS pixels per point: 96 pixels per inch.
    static let pixel = 0.75

    /// The largest length in points (about a kilometre).
    static let maxLength = 2_800_000.0

    // The named colours of CSS Color 4, as name and hex value.
    private static let namedColors =
        "aliceblue f0f8ff antiquewhite faebd7 aqua 00ffff aquamarine 7fffd4 azure f0ffff beige f5f5dc bisque ffe4c4 black 000000 " +
        "blanchedalmond ffebcd blue 0000ff blueviolet 8a2be2 brown a52a2a burlywood deb887 cadetblue 5f9ea0 chartreuse 7fff00 " +
        "chocolate d2691e coral ff7f50 cornflowerblue 6495ed cornsilk fff8dc crimson dc143c cyan 00ffff darkblue 00008b " +
        "darkcyan 008b8b darkgoldenrod b8860b darkgray a9a9a9 darkgreen 006400 darkgrey a9a9a9 darkkhaki bdb76b darkmagenta 8b008b " +
        "darkolivegreen 556b2f darkorange ff8c00 darkorchid 9932cc darkred 8b0000 darksalmon e9967a darkseagreen 8fbc8f " +
        "darkslateblue 483d8b darkslategray 2f4f4f darkslategrey 2f4f4f darkturquoise 00ced1 darkviolet 9400d3 deeppink ff1493 " +
        "deepskyblue 00bfff dimgray 696969 dimgrey 696969 dodgerblue 1e90ff firebrick b22222 floralwhite fffaf0 forestgreen 228b22 " +
        "fuchsia ff00ff gainsboro dcdcdc ghostwhite f8f8ff gold ffd700 goldenrod daa520 gray 808080 green 008000 greenyellow adff2f " +
        "grey 808080 honeydew f0fff0 hotpink ff69b4 indianred cd5c5c indigo 4b0082 ivory fffff0 khaki f0e68c lavender e6e6fa " +
        "lavenderblush fff0f5 lawngreen 7cfc00 lemonchiffon fffacd lightblue add8e6 lightcoral f08080 lightcyan e0ffff " +
        "lightgoldenrodyellow fafad2 lightgray d3d3d3 lightgreen 90ee90 lightgrey d3d3d3 lightpink ffb6c1 lightsalmon ffa07a " +
        "lightseagreen 20b2aa lightskyblue 87cefa lightslategray 778899 lightslategrey 778899 lightsteelblue b0c4de " +
        "lightyellow ffffe0 lime 00ff00 limegreen 32cd32 linen faf0e6 magenta ff00ff maroon 800000 mediumaquamarine 66cdaa " +
        "mediumblue 0000cd mediumorchid ba55d3 mediumpurple 9370db mediumseagreen 3cb371 mediumslateblue 7b68ee " +
        "mediumspringgreen 00fa9a mediumturquoise 48d1cc mediumvioletred c71585 midnightblue 191970 mintcream f5fffa " +
        "mistyrose ffe4e1 moccasin ffe4b5 navajowhite ffdead navy 000080 oldlace fdf5e6 olive 808000 olivedrab 6b8e23 " +
        "orange ffa500 orangered ff4500 orchid da70d6 palegoldenrod eee8aa palegreen 98fb98 paleturquoise afeeee " +
        "palevioletred db7093 papayawhip ffefd5 peachpuff ffdab9 peru cd853f pink ffc0cb plum dda0dd powderblue b0e0e6 " +
        "purple 800080 rebeccapurple 663399 red ff0000 rosybrown bc8f8f royalblue 4169e1 saddlebrown 8b4513 salmon fa8072 " +
        "sandybrown f4a460 seagreen 2e8b57 seashell fff5ee sienna a0522d silver c0c0c0 skyblue 87ceeb slateblue 6a5acd " +
        "slategray 708090 slategrey 708090 snow fffafa springgreen 00ff7f steelblue 4682b4 tan d2b48c teal 008080 thistle d8bfd8 " +
        "tomato ff6347 turquoise 40e0d0 violet ee82ee wheat f5deb3 white ffffff whitesmoke f5f5f5 yellow ffff00 yellowgreen 9acd32"

    private static let named: [String: Color] = {
        let words = namedColors.split(separator: " ").map(String.init)
        var result: [String: Color] = [:]
        var i = 0
        while i + 1 < words.count {
            let rgb = Int(words[i + 1], radix: 16) ?? 0
            result[words[i]] = Color(r: UInt8(rgb >> 16), g: UInt8((rgb >> 8) & 0xFF), b: UInt8(rgb & 0xFF))
            i += 2
        }
        return result
    }()

    /// The text without white space at both ends.
    static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// A plain number (a line-height factor, a font weight).
    static func number(_ value: String) -> Double? {
        let text = trim(value)
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && ($0.isNumber || "+-.eE".contains($0)) }),
              let number = Double(text), number.isFinite else { return nil }
        return number
    }

    /// A length: px, pt, pc, in, cm, mm, q, em, rem, ex and ch (half an em), a percentage, or 0 without a unit. Nil when
    /// the value is no length.
    static func length(_ value: String, _ fontSize: Double, _ rootFontSize: Double) -> CssLength? {
        let text = Array(trim(value).lowercased())
        let word = String(text)
        if word == "auto" { return CssLength.auto }
        if word == "none" { return CssLength.none }
        var end = 0
        while end < text.count {
            let c = text[end]
            if c.isASCII && c.isNumber || c == "." || c == "-" || c == "+" {
                end += 1
            } else if c == "e" && end > 0 && end + 1 < text.count && (text[end + 1].isASCII && text[end + 1].isNumber || text[end + 1] == "-" || text[end + 1] == "+") {
                end += 1
            } else {
                break
            }
        }
        guard end > 0, let number = Double(String(text[0..<end])), number.isFinite else { return nil }
        let factor: Double?
        switch String(text[end...]) {
        case "px": factor = pixel
        case "pt": factor = 1
        case "pc": factor = 12
        case "in": factor = 72
        case "cm": factor = 72 / 2.54
        case "mm": factor = 72 / 25.4
        case "q": factor = 72 / 101.6
        case "em": factor = fontSize
        case "rem": factor = rootFontSize
        case "ex", "ch": factor = fontSize / 2
        case "%": factor = nil
        case "" where number == 0: factor = 1
        default: return nil
        }
        guard let factor else { return CssLength(value: min(max(number, -100_000), 100_000), kind: .percent) }

        // Lengths beyond a kilometre in either direction are cut there, so arithmetic with them stays finite.
        let points = number * factor
        return points.isFinite ? .points(min(max(points, -maxLength), maxLength)) : nil
    }

    /// A colour: a name, `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, `rgb()`, `rgba()`, `hsl()` or `hsla()`. `transparent` and
    /// a colour of alpha 0 are valid and give nil; the alpha of other colours is left out. Nil for the outer optional when
    /// the value is no colour.
    static func color(_ value: String) -> Color?? {
        let text = trim(value)
        let lowered = text.lowercased()
        if lowered == "transparent" { return .some(nil) }
        if let named = named[lowered] { return .some(named) }
        if text.hasPrefix("#") {
            var hex = String(text.dropFirst())
            if hex.count == 3 || hex.count == 4 { hex = hex.map { String(repeating: $0, count: 2) }.joined() }
            guard hex.count == 6 || hex.count == 8, hex.allSatisfy(\.isHexDigit), var value = UInt32(hex, radix: 16) else { return nil }
            if hex.count == 8 {
                if value & 0xFF == 0 { return .some(nil) }
                value >>= 8
            }
            return .some(Color(r: UInt8(value >> 16), g: UInt8((value >> 8) & 0xFF), b: UInt8(value & 0xFF)))
        }
        guard let open = text.firstIndex(of: "("), text.hasSuffix(")") else { return nil }
        let function = trim(String(text[..<open])).lowercased()
        let inner = text[text.index(after: open)..<text.index(before: text.endIndex)]
        let parts = inner.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).map { trim(String($0)) }.filter { !$0.isEmpty }
        guard parts.count == 3 || parts.count == 4 else { return nil }
        if parts.count == 4, let alpha = component(parts[3], 1), alpha <= 0 { return .some(nil) }
        if function == "rgb" || function == "rgba" {
            let channels = parts.prefix(3).map { component($0, 255) }
            guard channels.allSatisfy({ $0 != nil }) else { return nil }
            return .some(Color(r: byte(channels[0]!), g: byte(channels[1]!), b: byte(channels[2]!)))
        }
        if function == "hsl" || function == "hsla" {
            let hueText = parts[0].lowercased().hasSuffix("deg") ? String(parts[0].dropLast(3)) : parts[0]
            guard let hue = number(hueText), let saturation = component(parts[1], 1), let lightness = component(parts[2], 1) else { return nil }
            let (r, g, b) = hsl(hue, min(max(saturation, 0), 1), min(max(lightness, 0), 1))
            return .some(Color(r: byte(r * 255), g: byte(g * 255), b: byte(b * 255)))
        }
        return nil
    }

    /// A colour channel: a number of `scale`, or a percentage of it.
    private static func component(_ text: String, _ scale: Double) -> Double? {
        text.hasSuffix("%") ? number(String(text.dropLast())).map { $0 * scale / 100 } : number(text)
    }

    private static func byte(_ value: Double) -> UInt8 { UInt8(min(max(value.rounded(.toNearestOrAwayFromZero), 0), 255)) }

    private static func hsl(_ hue: Double, _ saturation: Double, _ lightness: Double) -> (Double, Double, Double) {
        let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360
        let q = lightness < 0.5 ? lightness * (1 + saturation) : lightness + saturation - lightness * saturation
        let p = 2 * lightness - q
        func channel(_ t0: Double) -> Double {
            let t = t0 < 0 ? t0 + 1 : t0 > 1 ? t0 - 1 : t0
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        return (channel(h + 1.0 / 3), channel(h), channel(h - 1.0 / 3))
    }

    /// The words of a value, a parenthesised function kept as one word (`1px solid rgb(0, 0, 0)`).
    static func words(_ value: String) -> [String] {
        var words: [String] = []
        var depth = 0
        var current = ""
        var inWord = false
        for c in value {
            if c.isWhitespace && depth == 0 {
                if inWord { words.append(current); current = ""; inWord = false }
                continue
            }
            inWord = true
            current.append(c)
            if c == "(" { depth += 1 } else if c == ")" && depth > 0 { depth -= 1 }
        }
        if inWord { words.append(current) }
        return words
    }
}
