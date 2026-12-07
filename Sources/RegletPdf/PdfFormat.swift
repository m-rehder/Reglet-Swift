import Foundation

/// Number formatting of the PDF writer. Mirrors .NET's `"0.###"` / `"0.#####"`
/// fixed-point format strings: the value is interpreted via its shortest
/// round-trippable decimal representation, rounded half away from zero, and
/// trailing zeros (and a bare decimal point) are trimmed. A value that rounds to
/// zero is written as `"0"` (the .NET writer maps `"-0"` to `"0"`).
enum PdfFormat {
    /// Formats with up to `decimals` fractional digits, trimming zeros.
    static func number(_ value: Double, decimals: Int) -> String {
        guard value.isFinite else { return "0" }
        if value == 0 { return "0" }
        if decimals <= 6, let text = fastNumber(value, decimals: decimals) { return text }
        return decimalNumber(value, decimals: decimals)
    }

    /// The decimal path: exact like .NET's format string, but slow.
    static func decimalNumber(_ value: Double, decimals: Int) -> String {
        guard value.isFinite else { return "0" }
        if value == 0 { return "0" }
        // Like .NET's custom format ("0.###"), the value is taken to 15 significant digits before it
        // is rounded: 109.35749999999999 becomes 109.3575 and then 109.358.
        guard let decimal = Decimal(string: String(format: "%.15g", value)) else { return String(value) }
        var source = decimal
        var rounded = Decimal()
        NSDecimalRound(&rounded, &source, decimals, .plain)
        if rounded == 0 { return "0" }
        var text = NSDecimalNumber(decimal: rounded).stringValue
        if !text.contains(".") { text += ".0" }
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// Fixed decimals written by hand (the decimal path below was a large part of writing a page). Near a midpoint the
    /// 15-digit rounding may decide differently, so there, and for large values, it returns nil.
    static func fastNumber(_ value: Double, decimals: Int) -> String? {
        var scale = 1.0
        for _ in 0..<decimals { scale *= 10 }
        let scaled = value * scale
        guard abs(scaled) < 1e9, abs(scaled - scaled.rounded(.down) - 0.5) > 1e-4 else { return nil }
        let units = Int64(scaled.rounded(.toNearestOrAwayFromZero))
        if units == 0 { return "0" }
        let factor = Int64(scale)
        let magnitude = units.magnitude
        var text = units < 0 ? "-" : ""
        text += String(magnitude / UInt64(factor))
        var fraction = magnitude % UInt64(factor)
        if fraction != 0 {
            var digits = decimals
            while fraction % 10 == 0 {
                fraction /= 10
                digits -= 1
            }
            let fractionText = String(fraction)
            text += "." + String(repeating: "0", count: digits - fractionText.count) + fractionText
        }
        return text
    }
}
