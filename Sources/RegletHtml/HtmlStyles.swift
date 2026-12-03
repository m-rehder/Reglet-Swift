import Foundation
import RegletCore

/// The character formatting while walking the tree.
struct HtmlFormat: Equatable {
    var bold = false
    var italic = false
    var underline = false
    var strike = false
    var baseline: TextBaseline?
    var color: Color?
    var background: Color?
    var family: String?
    var size: Double?
    var preformatted = false
}

/// The few CSS properties and legacy attributes the HTML reader understands (ADR-0032).
enum HtmlStyles {
    private static let named: [String: Color] = [
        "black": Color(r: 0, g: 0, b: 0), "white": Color(r: 255, g: 255, b: 255), "red": Color(r: 255, g: 0, b: 0),
        "green": Color(r: 0, g: 128, b: 0), "blue": Color(r: 0, g: 0, b: 255), "yellow": Color(r: 255, g: 255, b: 0),
        "gray": Color(r: 128, g: 128, b: 128), "grey": Color(r: 128, g: 128, b: 128), "silver": Color(r: 192, g: 192, b: 192),
        "maroon": Color(r: 128, g: 0, b: 0), "purple": Color(r: 128, g: 0, b: 128), "fuchsia": Color(r: 255, g: 0, b: 255),
        "lime": Color(r: 0, g: 255, b: 0), "olive": Color(r: 128, g: 128, b: 0), "navy": Color(r: 0, g: 0, b: 128),
        "teal": Color(r: 0, g: 128, b: 128), "aqua": Color(r: 0, g: 255, b: 255), "orange": Color(r: 255, g: 165, b: 0),
    ]

    private static let fontSizes: [Double] = [8, 10, 12, 14, 18, 24, 36]

    static func trim(_ s: String) -> String {
        let units = Array(s.utf16)
        var a = 0
        var b = units.count
        while a < b && HtmlChars.isWhiteSpace(units[a]) { a += 1 }
        while b > a && HtmlChars.isWhiteSpace(units[b - 1]) { b -= 1 }
        return String(decoding: units[a..<b], as: UTF16.self)
    }

    /// `double.TryParse(NumberStyles.Float, InvariantCulture)` for the plain decimal notation.
    static func parseDouble(_ s: String) -> Double? {
        let t = trim(s)
        guard !t.isEmpty, t.unicodeScalars.allSatisfy({ "0123456789+-.eE".unicodeScalars.contains($0) }) else { return nil }
        return Double(t)
    }

    /// `int.TryParse(NumberStyles.None)`: ASCII digits only.
    static func parseDigits(_ s: String?) -> Int? {
        guard let s, !s.isEmpty, s.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let v = Int(s), v <= Int(Int32.max) else { return nil }
        return v
    }

    static func declarations(_ style: String?) -> [String: String] {
        var result: [String: String] = [:]
        guard let style, !trim(style).isEmpty else { return result }
        for part in style.split(separator: ";", omittingEmptySubsequences: false) {
            let p = String(part)
            if let colon = p.firstIndex(of: ":"), colon != p.startIndex {
                result[trim(String(p[..<colon])).lowercased()] = trim(String(p[p.index(after: colon)...]))
            }
        }
        return result
    }

    static func parseColor(_ value: String?) -> Color? {
        guard let value, !trim(value).isEmpty else { return nil }
        let text = trim(value)
        if let c = named[text.lowercased()] { return c }
        if text.hasPrefix("#") {
            var hex = Array(text.dropFirst())
            if hex.count == 3 { hex = hex.flatMap { [$0, $0] } }
            guard hex.count == 6, hex.allSatisfy({ $0.isHexDigit }), let rgb = Int(String(hex), radix: 16) else { return nil }
            return Color(r: UInt8(rgb >> 16), g: UInt8((rgb >> 8) & 0xFF), b: UInt8(rgb & 0xFF))
        }
        if text.lowercased().hasPrefix("rgb(") && text.hasSuffix(")") {
            let parts = text.dropFirst(4).dropLast().split(separator: ",", omittingEmptySubsequences: false)
            if parts.count == 3 {
                let values = parts.map { parseDigits(trim(String($0))) }
                if values.allSatisfy({ $0 != nil }) {
                    let v = values.map { UInt8(min(max($0!, 0), 255)) }
                    return Color(r: v[0], g: v[1], b: v[2])
                }
            }
        }
        return nil
    }

    /// A length in points (pt, px, em, %, mm, cm, in; px without a unit); em and percent are measured against `reference`.
    static func parseLength(_ value: String?, _ reference: Double) -> Double? {
        guard let value, !trim(value).isEmpty else { return nil }
        let text = trim(value).lowercased()
        let factor: Double
        let number: String
        if text.hasSuffix("pt") {
            (factor, number) = (1, String(text.dropLast(2)))
        } else if text.hasSuffix("px") {
            (factor, number) = (0.75, String(text.dropLast(2)))
        } else if text.hasSuffix("em") {
            (factor, number) = (reference, String(text.dropLast(2)))
        } else if text.hasSuffix("%") {
            (factor, number) = (reference / 100, String(text.dropLast(1)))
        } else if text.hasSuffix("mm") {
            (factor, number) = (72 / 25.4, String(text.dropLast(2)))
        } else if text.hasSuffix("cm") {
            (factor, number) = (72 / 2.54, String(text.dropLast(2)))
        } else if text.hasSuffix("in") {
            (factor, number) = (72, String(text.dropLast(2)))
        } else {
            (factor, number) = (0.75, text)
        }
        guard let amount = parseDouble(number), (amount * factor).isFinite else { return nil }
        return amount * factor
    }

    static func firstFamily(_ value: String) -> String? {
        let first = trim(String(value.split(separator: ",", omittingEmptySubsequences: false).first ?? ""))
        let stripped = first.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return stripped.isEmpty ? nil : stripped
    }

    static func apply(_ format: HtmlFormat, _ element: HtmlNode, _ baseSize: Double) -> HtmlFormat {
        var result = format
        switch element.name {
        case "b", "strong": result.bold = true
        case "i", "em", "cite", "dfn", "var": result.italic = true
        case "u", "ins": result.underline = true
        case "s", "strike", "del": result.strike = true
        case "sup": result.baseline = .superscript
        case "sub": result.baseline = .subscript
        case "code", "kbd", "samp", "tt": result.family = "Courier New"
        case "mark": result.background = Color(r: 255, g: 255, b: 0)
        case "font":
            if let c = parseColor(element.attribute("color")) { result.color = c }
            if let face = element.attribute("face"), !trim(face).isEmpty, let family = firstFamily(face) {
                result.family = family
            }
            if let size = parseDigits(element.attribute("size")), size >= 1, size <= 7 {
                result.size = fontSizes[size - 1]
            }
        default: break
        }

        let style = declarations(element.attribute("style"))
        if style.isEmpty { return result }

        if let color = style["color"], let parsed = parseColor(color) { result.color = parsed }
        if let background = style["background-color"] ?? style["background"], let c = parseColor(background) {
            result.background = c
        }
        if let fontSize = style["font-size"], let points = parseLength(fontSize, result.size ?? baseSize), points > 1, points < 1000 {
            result.size = (points * 100).rounded(.toNearestOrEven) / 100
        }
        if let family = style["font-family"], let first = firstFamily(family) { result.family = first }
        if let weight = style["font-weight"] {
            let w = weight.lowercased()
            result.bold = w == "bold" || w == "bolder" || (parseDigits(weight).map { $0 >= 600 } ?? false)
        }
        if let fontStyle = style["font-style"] {
            let f = fontStyle.lowercased()
            result.italic = f == "italic" || f == "oblique"
        }
        if let decoration = style["text-decoration"] ?? style["text-decoration-line"] {
            let d = decoration.lowercased()
            result.underline = d.contains("underline") || (result.underline && !d.contains("none"))
            result.strike = d.contains("line-through") || (result.strike && !d.contains("none"))
        }
        return result
    }

    static func alignment(of element: HtmlNode) -> TextAlignment? {
        let value = declarations(element.attribute("style"))["text-align"] ?? element.attribute("align")
        switch value.map({ trim($0).lowercased() }) {
        case "center": return .center
        case "right": return .right
        case "justify": return .justify
        case "left": return .left
        default: return nil
        }
    }

    static func background(of element: HtmlNode) -> Color? {
        let style = declarations(element.attribute("style"))
        return parseColor(style["background-color"] ?? style["background"] ?? element.attribute("bgcolor"))
    }

    /// The top, bottom and left margin of an element in points, from `margin` (one to four values, as in CSS) and
    /// `margin-top`/`-bottom`/`-left`, which win; nil where none is given or the value is not a length (`auto`,
    /// percentages). Negative margins count as 0; em is measured against `fontSize`.
    static func margins(_ element: HtmlNode, _ fontSize: Double) -> (top: Double?, bottom: Double?, left: Double?) {
        let style = declarations(element.attribute("style"))
        // A percent margin is of the containing block's width, which the reader does not know; it is left out.
        func length(_ value: String?) -> Double? {
            guard let value, !trim(value).hasSuffix("%"), let points = parseLength(value, fontSize), points < 5000 else { return nil }
            return max(0, points)
        }
        let parts = style["margin"].map { $0.split(whereSeparator: { $0.isWhitespace }).map(String.init) } ?? []
        func part(_ indexes: Int...) -> String? { indexes.first { $0 < parts.count }.map { parts[$0] } }
        let top = length(style["margin-top"] ?? part(0))
        let bottom = length(style["margin-bottom"] ?? (parts.count >= 3 ? parts[2] : part(0)))
        let left = length(style["margin-left"] ?? (parts.count == 4 ? parts[3] : part(1, 0)))
        return (top, bottom, left)
    }

    /// The paragraph style a block element asks for (alignment, left margin); nil when it asks for none.
    static func paragraph(of element: HtmlNode, _ outer: ParagraphStyle?) -> ParagraphStyle? {
        let alignment = alignment(of: element)
        let margin = margins(element, 11).left
        if alignment == nil && (margin == nil || margin! <= 0) { return outer }

        var style = outer ?? ParagraphStyle.default
        if let a = alignment { style.alignment = a }
        if let m = margin, m > 0, m < 5000 {
            style.leftIndent = try? Length(points: (style.leftIndent?.points ?? 0) + m)
        }
        return style
    }
}
