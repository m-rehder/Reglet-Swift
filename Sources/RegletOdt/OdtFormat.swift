import Foundation
import RegletCore

/// Number formatting shared by the ODT writers. Matches .NET's `"0.##"` and
/// `"0.###"` fixed-point format strings: the value is interpreted via its
/// shortest round-trippable decimal representation, rounded half away from
/// zero, and trailing zeros (and a bare decimal point) are trimmed. This avoids
/// the platform `String(format:)` behavior (round half to even), which differs
/// from .NET for values such as 2.675.
enum OdtFormat {
    /// Formats a value with up to `decimals` fractional digits, trimming zeros.
    static func number(_ value: Double, decimals: Int = 2) -> String {
        guard value.isFinite else { return "0" }
        // Preserve the sign of a negative zero ("-0"), as .NET does.
        if value == 0 {
            return value.sign == .minus ? "-0" : "0"
        }
        // Like .NET's custom format, the value is taken to 15 significant digits before rounding.
        guard let decimal = Decimal(string: String(format: "%.15g", value)) else {
            return String(value)
        }
        var source = decimal
        var rounded = Decimal()
        NSDecimalRound(&rounded, &source, decimals, .plain)
        var text = NSDecimalNumber(decimal: rounded).stringValue
        // A negative value that rounds to zero keeps its sign, as .NET's
        // fixed-point format does (e.g. -0.004 -> "-0").
        if rounded == 0 && decimal < 0 && !text.hasPrefix("-") {
            text = "-" + text
        }
        if !text.contains(".") {
            text += ".0"
        }
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// A length in points (e.g. `10pt`).
    static func points(_ length: Length) -> String { number(length.points) + "pt" }

    /// A raw point value (e.g. `10pt`).
    static func points(_ value: Double) -> String { number(value) + "pt" }

    private static let pointsPerCentimeter = 72.0 / 2.54

    /// A length in centimeters (e.g. `7.96cm`).
    static func centimeters(_ length: Length) -> String { centimeters(length.points) }

    /// A raw point value in centimeters (e.g. `7.96cm`).
    static func centimeters(_ points: Double) -> String {
        number(points / pointsPerCentimeter, decimals: 3) + "cm"
    }

    /// Ordinal string comparison by UTF-16 code units, matching .NET's
    /// `StringComparer.Ordinal` (Swift's `<` is Unicode-aware and differs for
    /// non-ASCII).
    static func ordinalLess(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf16)
        let right = Array(rhs.utf16)
        let count = min(left.count, right.count)
        for index in 0..<count where left[index] != right[index] {
            return left[index] < right[index]
        }
        return left.count < right.count
    }
}
