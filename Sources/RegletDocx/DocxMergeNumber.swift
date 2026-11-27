import Foundation

/// Formats the value of a `MERGEFIELD` with a `\#` numeric picture (`0.00`, `#,##0`, `'EUR '0.00`).
enum DocxMergeNumber {
    // shortcut: a language list instead of Locale, whose data differs between platforms; extend it when a language is missing.
    private static let decimalCommaLanguages: Set<String> = [
        "bg", "ca", "cs", "da", "de", "el", "es", "et", "fi", "fr", "hr", "hu", "id", "it", "lt", "lv", "nb", "nl", "nn", "no",
        "pl", "pt", "ro", "ru", "sk", "sl", "sr", "sv", "tr", "uk", "vi",
    ]
    private static let decimalPointRegions: Set<String> = ["de-ch", "de-li", "es-mx", "es-us", "it-ch"]

    private static func usesDecimalComma(_ language: String?) -> Bool? {
        guard let language, !language.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        if decimalPointRegions.contains(language.lowercased()) { return false }
        let first = language.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? language
        return decimalCommaLanguages.contains(first.lowercased())
    }

    static func tryFormat(_ text: String, _ picture: String, _ language: String?) -> String? {
        let comma = usesDecimalComma(language)
        guard let value = parseValue(text, comma) else { return nil }

        let picture = Array(picture.trimmingCharacters(in: .whitespacesAndNewlines))
        var quoted = false
        var first = -1
        var last = -1
        for (index, character) in picture.enumerated() {
            if character == "'" {
                quoted.toggle()
            } else if !quoted && (character == "0" || character == "#") {
                if first < 0 { first = index }
                last = index
            }
        }
        guard first >= 0 else { return nil }

        let core = Array(picture[first...last])
        guard core.allSatisfy({ "0#.,".contains($0) }),
              let decimalSymbol = findDecimal(core, comma ?? false) else { return nil }
        let groupSymbol: Character = decimalSymbol == "," ? "." : ","
        let net = core.map { $0 == decimalSymbol ? "." : $0 == groupSymbol ? "," : $0 }
        guard let formatted = formatCustom(value, net) else { return nil }
        let localized = String(formatted.map { $0 == "." ? decimalSymbol : $0 == "," ? groupSymbol : $0 })
        return String(picture[..<first]).replacingOccurrences(of: "'", with: "")
            + localized + String(picture[(last + 1)...]).replacingOccurrences(of: "'", with: "")
    }

    /// The decimal subset of .NET custom numeric formats: `0` and `#` placeholders, `,` grouping,
    /// one `.`; rounds half away from zero, a negative value gets a leading `-`.
    private static func formatCustom(_ value: Decimal, _ format: [Character]) -> String? {
        let dot = format.firstIndex(of: ".")
        if let dot, format[(dot + 1)...].contains(".") { return nil }
        let integerPart = Array(dot.map { format[..<$0] } ?? format[...])
        let fractionPart = Array(dot.map { format[($0 + 1)...] } ?? [])
        let grouping = integerPart.contains(",")
        if fractionPart.contains(",") { return nil }
        let integerSlots = integerPart.filter { $0 != "," }
        let fractionSlots = fractionPart

        var rounded = Decimal()
        var source = value
        NSDecimalRound(&rounded, &source, fractionSlots.count, .plain)
        let negative = rounded < 0
        let text = "\(negative ? -rounded : rounded)"
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        var whole = String(pieces[0])
        var fraction = pieces.count > 1 ? String(pieces[1]) : ""

        // Integer digits: the required zeros fill from the right, "#" shows nothing for a leading zero.
        let requiredInteger = integerSlots.filter { $0 == "0" }.count
        if whole == "0" && requiredInteger == 0 { whole = "" }
        if whole.count < requiredInteger { whole = String(repeating: "0", count: requiredInteger - whole.count) + whole }

        // Fraction digits: trailing "#" drop zeros, "0" keep them.
        let requiredFraction = fractionSlots.lastIndex(of: "0").map { $0 + 1 } ?? 0
        while fraction.count < fractionSlots.count { fraction += "0" }
        while fraction.count > requiredFraction, fraction.last == "0" { fraction.removeLast() }

        if grouping {
            var grouped = ""
            for (offset, character) in whole.reversed().enumerated() {
                if offset > 0 && offset % 3 == 0 { grouped.append(",") }
                grouped.append(character)
            }
            whole = String(grouped.reversed())
        }
        let isZero = whole.allSatisfy { $0 == "0" || $0 == "," } && fraction.allSatisfy { $0 == "0" }
        var result = whole + (fraction.isEmpty ? "" : "." + fraction)
        if result.isEmpty { result = "" }
        if negative && !isZero { result = "-" + result }
        return result
    }

    private static func parseValue(_ input: String, _ comma: Bool?) -> Decimal? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let sign = text.first == "-"
        let digits = (text.first == "-" || text.first == "+") ? String(text.dropFirst()) : text
        guard !digits.isEmpty,
              digits.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." || $0 == "," }),
              digits.first!.isASCII, digits.first!.isNumber, digits.last!.isNumber else { return nil }

        let dots = digits.filter { $0 == "." }.count
        let commas = digits.filter { $0 == "," }.count
        var decimalSymbol: Character?
        if dots > 0 && commas > 0 {
            let lastDot = digits.lastIndex(of: ".")!
            let lastComma = digits.lastIndex(of: ",")!
            decimalSymbol = lastDot > lastComma ? "." : ","
            if (decimalSymbol == "." ? dots : commas) != 1 { return nil }
        } else if dots + commas == 0 || dots > 1 || commas > 1 {
            decimalSymbol = nil // only digits, or a repeated separator that can only group
        } else {
            let separator: Character = dots == 1 ? "." : ","
            let position = digits.distance(from: digits.startIndex, to: digits.firstIndex(of: separator)!)
            let couldGroup = digits.count - position - 1 == 3 && (1...3).contains(position) && digits.first != "0"
            if couldGroup {
                guard let comma else { return nil } // "1,234" is 1234 or 1.234 depending on the language
                decimalSymbol = comma == (separator == ",") ? separator : nil
            } else {
                decimalSymbol = separator
            }
        }

        var whole = digits
        var fraction = ""
        if let symbol = decimalSymbol {
            let index = digits.lastIndex(of: symbol)!
            whole = String(digits[..<index])
            fraction = String(digits[digits.index(after: index)...])
        }
        let groups = whole.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "." || $0 == "," })
        if groups.count > 1 && (groups[0].isEmpty || groups[0].count > 3 || groups.dropFirst().contains { $0.count != 3 }) {
            return nil
        }
        let normalized = (sign ? "-" : "") + groups.joined() + (fraction.isEmpty ? "" : "." + fraction)
        return Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func findDecimal(_ core: [Character], _ comma: Bool) -> Character? {
        let dots = core.filter { $0 == "." }.count
        let commas = core.filter { $0 == "," }.count
        var decimalSymbol: Character = comma ? "," : "."
        if dots > 0 && commas > 0 {
            decimalSymbol = core.lastIndex(of: ".")! > core.lastIndex(of: ",")! ? "." : ","
            return (decimalSymbol == "." ? dots : commas) == 1 ? decimalSymbol : nil
        }
        if dots + commas != 1 {
            // Only placeholders, or one separator repeated: that one groups.
            if dots > 1 { decimalSymbol = "," } else if commas > 1 { decimalSymbol = "." }
            return decimalSymbol
        }
        let separator: Character = dots == 1 ? "." : ","
        if core.count - core.firstIndex(of: separator)! - 1 == 3 {
            return decimalSymbol // three places after it: the language decides, without one "," groups
        }
        return separator
    }
}
