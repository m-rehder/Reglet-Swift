import Foundation
import RegletCore
import RegletXml

/// The attributes of shapes as Word 2007 and older write them (VML, in `w:pict`).
enum DocxVml {
    static let namespace = "urn:schemas-microsoft-com:vml"
    private static let word = "urn:schemas-microsoft-com:office:word"
    private static let office = "urn:schemas-microsoft-com:office:office"

    /// Whether an attribute switches something off.
    static func isOff(_ value: String?) -> Bool { value == "f" || value == "false" || value == "0" }

    /// The declarations of the `style` attribute, the names in lower case.
    static func style(_ shape: XmlElement) -> [String: String] {
        var style: [String: String] = [:]
        for declaration in (shape.attribute("", "style") ?? "").split(separator: ";") {
            guard let colon = declaration.firstIndex(of: ":"), colon > declaration.startIndex else { continue }
            style[declaration[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] =
                declaration[declaration.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return style
    }

    static func wrap(_ shape: XmlElement, _ style: [String: String]) -> ImageWrap {
        guard style["position"] == "absolute" else { return .none }
        switch shape.firstElement(word, "wrap")?.attribute("", "type") {
        case "square": return .square
        case "topAndBottom": return .topAndBottom
        case "tight", "through": return .through
        default: return style["z-index"]?.hasPrefix("-") == true ? .behind : .inFront
        }
    }

    /// Word places a box in a table cell against the cell, whatever its position names, unless that is switched off.
    static func placement(_ shape: XmlElement, _ style: [String: String], inTableCell: Bool) -> FloatPlacement {
        let inCell = inTableCell && !isOff(shape.attribute(office, "allowincell"))
        var result = FloatPlacement()
        if !inCell {
            switch style["mso-position-horizontal-relative"] {
            case "page": result.horizontalRelativeTo = .page
            case "margin": result.horizontalRelativeTo = .margin
            case "char": result.horizontalRelativeTo = .character
            default: break
            }
            switch style["mso-position-vertical-relative"] {
            case "page": result.verticalRelativeTo = .page
            case "margin": result.verticalRelativeTo = .margin
            case "line": result.verticalRelativeTo = .line
            default: break
            }
        }
        guard style["position"] == "absolute" else { return result }
        switch style["mso-position-horizontal"] {
        case "left": result.horizontalAlignment = .left
        case "center": result.horizontalAlignment = .center
        case "right": result.horizontalAlignment = .right
        default: break
        }
        switch style["mso-position-vertical"] {
        case "top": result.verticalAlignment = .top
        case "center": result.verticalAlignment = .center
        case "bottom": result.verticalAlignment = .bottom
        default: break
        }
        result.offsetX = length(style["margin-left"]).flatMap { try? Length(points: $0) }
        result.offsetY = length(style["margin-top"]).flatMap { try? Length(points: $0) }
        return result
    }

    /// A VML length in points; a number without a unit counts pixels.
    static func length(_ value: String?) -> Double? {
        guard let value, !value.isEmpty else { return nil }
        let units: [String: Double] = ["pt": 1, "in": 72, "cm": 72 / 2.54, "mm": 72 / 25.4, "pc": 12, "px": 0.75]
        let factor = units[value.suffix(2).lowercased()]
        guard let number = DocxStyleReading.parseFloat(factor == nil ? value : String(value.dropLast(2))), abs(number) < 1e6 else { return nil }
        return number * (factor ?? 0.75)
    }

    /// A VML colour ("#9bbb59 [3206]", "white [3212]"): the value before the theme index; not ok for another name.
    static func color(_ value: String) -> (color: Color?, ok: Bool) {
        let name = value.split(separator: " ", omittingEmptySubsequences: false).first.map { $0.lowercased() } ?? ""
        switch name {
        case "white", "window": return (Color(r: 255, g: 255, b: 255), true)
        case "black", "windowtext": return (Color(r: 0, g: 0, b: 0), true)
        default: break
        }
        let digits = name.dropFirst()
        guard name.hasPrefix("#"), [3, 6].contains(digits.utf8.count), digits.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let color = try? Color(hex: digits.count == 3 ? digits.map { "\($0)\($0)" }.joined() : String(digits)) else { return (nil, false) }
        return (color, true)
    }

    /// Two numbers separated by a comma (`coordsize`, `coordorigin`).
    static func pair(_ value: String?, missing: Double) -> (x: Double, y: Double) {
        let parts = (value ?? "").split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        return (number(parts.first, missing: missing), number(parts.count > 1 ? parts[1] : nil, missing: missing))
    }

    static func number(_ value: String?, missing: Double = 0) -> Double {
        guard let number = DocxStyleReading.parseFloat(value), abs(number) < 1e9 else { return missing }
        return number
    }
}
