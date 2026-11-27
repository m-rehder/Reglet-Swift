import Foundation
import RegletCore
import RegletXml

/// Resolves SpreadsheetML colours to RGB: `rgb`, `theme` (the workbook theme's colour scheme), `indexed`
/// (the legacy palette, or the workbook's own) and a `tint` on any of them. `auto` and the system colours
/// 64/65 stay nil (automatic).
struct XlsxPalette {
    private static let defaultIndexed = [
        "000000", "FFFFFF", "FF0000", "00FF00", "0000FF", "FFFF00", "FF00FF", "00FFFF",
        "000000", "FFFFFF", "FF0000", "00FF00", "0000FF", "FFFF00", "FF00FF", "00FFFF",
        "800000", "008000", "000080", "808000", "800080", "008080", "C0C0C0", "808080",
        "9999FF", "993366", "FFFFCC", "CCFFFF", "660066", "FF8080", "0066CC", "CCCCFF",
        "000080", "FF00FF", "FFFF00", "00FFFF", "800080", "800000", "008080", "0000FF",
        "00CCFF", "CCFFFF", "CCFFCC", "FFFF99", "99CCFF", "FF99CC", "CC99FF", "FFCC99",
        "3366FF", "33CCCC", "99CC00", "FFCC00", "FF9900", "FF6600", "666699", "969696",
        "003366", "339966", "003300", "333300", "993300", "993366", "333399", "333333",
    ]
    // SpreadsheetML theme indices swap the first two pairs of the scheme: 0 = lt1 (Background 1), 1 = dk1 (Text 1).
    private static let themeOrder = ["lt1", "dk1", "lt2", "dk2", "accent1", "accent2", "accent3", "accent4", "accent5", "accent6", "hlink", "folHlink"]

    private let theme: [Color?]
    private let indexed: [Color?]

    init(theme: XmlElement?, styles: XmlElement?) {
        let a = XlsxConstants.drawingMain
        let scheme = theme?.firstElement(a, "themeElements")?.firstElement(a, "clrScheme")
        self.theme = Self.themeOrder.map { name in
            let entry = scheme?.firstElement(a, name)
            return Self.hex(entry?.firstElement(a, "srgbClr")?.attribute("", "val") ?? entry?.firstElement(a, "sysClr")?.attribute("", "lastClr"))
        }
        let s = XlsxConstants.main
        let custom = styles?.firstElement(s, "colors")?.firstElement(s, "indexedColors")?.elements(s, "rgbColor")
            .map { Self.argb($0.attribute("", "rgb")) } ?? []
        indexed = custom.isEmpty ? Self.defaultIndexed.map(Self.hex) : custom
    }

    func resolve(_ color: XmlElement?) -> Color? {
        guard let color, !["1", "true"].contains(color.attribute("", "auto") ?? "") else { return nil }
        var resolved: Color?
        if let rgb = color.attribute("", "rgb") {
            resolved = Self.argb(rgb)
        } else if let index = color.attribute("", "theme").flatMap(Self.index) {
            resolved = index < theme.count ? theme[index] : nil
        } else if let index = color.attribute("", "indexed").flatMap(Self.index) {
            resolved = index < indexed.count ? indexed[index] : nil
        }
        guard let value = resolved, let tint = color.attribute("", "tint").flatMap(Double.init), tint.isFinite, tint != 0 else { return resolved }
        return Self.tint(value, min(max(tint, -1), 1))
    }

    /// Excel's tint: the lightness moves toward black (negative) or white (positive) in HSL.
    static func tint(_ color: Color, _ tint: Double) -> Color {
        let (hue, saturation, lightness) = hsl(color)
        return fromHsl(hue, saturation, tint < 0 ? lightness * (1 + tint) : lightness * (1 - tint) + tint)
    }

    private static func hex(_ value: String?) -> Color? {
        guard var value else { return nil }
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, value.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return try? Color(hex: value)
    }

    private static func argb(_ value: String?) -> Color? {
        guard let value else { return nil }
        return value.count == 8 ? hex(String(value.dropFirst(2))) : hex(value)
    }

    private static func index(_ text: String) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(text)
    }

    private static func hsl(_ color: Color) -> (Double, Double, Double) {
        let r = Double(color.red) / 255, g = Double(color.green) / 255, b = Double(color.blue) / 255
        let high = max(r, g, b), low = min(r, g, b)
        let lightness = (high + low) / 2
        if high == low { return (0, 0, lightness) }
        let delta = high - low
        let saturation = lightness > 0.5 ? delta / (2 - high - low) : delta / (high + low)
        let hue = high == r ? (g - b) / delta + (g < b ? 6 : 0) : high == g ? (b - r) / delta + 2 : (r - g) / delta + 4
        return (hue / 6, saturation, lightness)
    }

    private static func fromHsl(_ hue: Double, _ saturation: Double, _ lightness: Double) -> Color {
        if saturation == 0 {
            let gray = channel(lightness)
            return Color(r: gray, g: gray, b: gray)
        }
        let q = lightness < 0.5 ? lightness * (1 + saturation) : lightness + saturation - lightness * saturation
        let p = 2 * lightness - q
        func component(_ t: Double) -> Double {
            let t = t < 0 ? t + 1 : t > 1 ? t - 1 : t
            return t < 1 / 6.0 ? p + (q - p) * 6 * t : t < 0.5 ? q : t < 2 / 3.0 ? p + (q - p) * (2 / 3.0 - t) * 6 : p
        }
        return Color(r: channel(component(hue + 1 / 3.0)), g: channel(component(hue)), b: channel(component(hue - 1 / 3.0)))
    }

    private static func channel(_ value: Double) -> UInt8 { UInt8(min(max((value * 255).rounded(.toNearestOrEven), 0), 255)) }
}
