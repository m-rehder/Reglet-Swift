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
}
