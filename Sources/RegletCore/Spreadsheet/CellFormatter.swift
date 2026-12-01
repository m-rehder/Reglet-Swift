import Foundation

/// Excel's TEXT of a cell value: number format sections, conditions, digit placeholders, grouping and
/// scaling, percent, scientific and engineering notation, fractions, literals, dates and times (port of
/// the .NET `CellFormatter`).
package enum CellFormatter {
    package static func format(_ value: CellValue?, _ code: String?, _ locale: Locale) -> String {
        switch value {
        case nil: return ""
        case .richText(let rich): return rich.description
        case .boolean(let flag): return flag ? "TRUE" : "FALSE"
        case .text(let text): return formatText(text, code)
        case .date(let date): return formatNumber(serial(date), code ?? defaultDateCode(date), locale)
        case .number(let number): return formatNumber(number, code, locale)
        }
    }

    /// Whether the first section of a code shows a date or time.
    package static func isDateFormat(_ code: String?) -> Bool {
        guard let code, !isGeneral(code) else { return false }
        return tokens(sections(code)[0]).contains { $0.kind == .date }
    }

    /// The format Excel gives a date without one: short date, with a time when there is one.
    package static func defaultDateCode(_ date: Date) -> String {
        let seconds = date.timeIntervalSince1970
        return (seconds / 86_400).rounded(.down) * 86_400 == seconds ? "m/d/yyyy" : "m/d/yyyy h:mm"
    }

    /// The Excel serial number of a date (days since 1899-12-30, UTC).
    package static func serial(_ date: Date) -> Double { date.timeIntervalSince1970 / 86_400 + 25_569 }

    /// The date of an Excel serial number (UTC).
    package static func date(serial: Double) -> Date { Date(timeIntervalSince1970: (serial - 25_569) * 86_400) }

    // MARK: - Text and numbers

    private static func formatText(_ text: String, _ code: String?) -> String {
        guard let code, !isGeneral(code) else { return text }
        let sections = sections(code)
        // The fourth section formats text; a single section with @ does too.
        let section: String?
        if sections.count >= 4 {
            section = sections[3]
        } else if sections.count == 1 && tokens(sections[0]).contains(where: { $0.kind == .text }) {
            section = sections[0]
        } else {
            section = nil
        }
        guard let section else { return text }
        return tokens(section).map { token in
            switch token.kind {
            case .text: return text
            case .literal: return token.value
            default: return ""
            }
        }.joined()
    }

    private static func formatNumber(_ number: Double, _ code: String?, _ locale: Locale) -> String {
        guard let code, !isGeneral(code) else { return general(number, locale) }
        let sections = sections(code).map(tokens)
        // No section's condition matches and there is no default section.
        guard let index = chooseSection(sections, number) else { return String(repeating: "#", count: 8) }
        let tokens = sections[index]
        // As Excel (and ExcelNumberFormat): the negative section and a conditional first section show no sign.
        let unsigned = index == 1 || (index == 0 && tokens.contains { $0.kind == .condition })
        var value = abs(number)
        let sign = number < 0 && !unsigned ? "-" : ""
        if tokens.allSatisfy({ $0.kind == .condition }) { return "" }
        if tokens.contains(where: { $0.kind == .date }) { return sign + formatDate(value, tokens, locale) }
        if tokens.contains(where: { $0.kind == .general }) || !tokens.contains(where: { $0.kind == .digits }) {
            // A section without digit placeholders (@, or only text) shows the number as General among its literals.
            return sign + tokens.map { token in
                token.kind == .general || token.kind == .text ? general(value, locale) : token.kind == .literal ? token.value : ""
            }.joined()
        }
        value *= pow(100, Double(tokens.filter { $0.kind == .percent }.count))
        if let exponent = tokens.firstIndex(where: { $0.kind == .exponent }) {
            return sign + scientific(value, tokens, exponent, locale)
        }
        if let slash = tokens.firstIndex(where: { $0.kind == .literal && $0.value == "/" && !$0.quoted }), slash > 0, tokens[slash - 1].kind == .digits {
            return sign + fraction(value, tokens, slash, locale)
        }
        return sign + distribute(value, tokens, locale)
    }

    private static func chooseSection(_ sections: [[Token]], _ number: Double) -> Int? {
        func condition(_ index: Int) -> String? { sections[index].first { $0.kind == .condition }?.value }
        if let first = condition(0) {
            if matches(first, number) { return 0 }
            if sections.count == 1 { return nil }
            if let second = condition(1) { return matches(second, number) ? 1 : sections.count >= 3 ? 2 : nil }
            return 1
        }
        if number > 0 || sections.count == 1 || (sections.count == 2 && number == 0) { return 0 }
        return number < 0 ? 1 : sections.count >= 3 ? 2 : 0
    }

    private static func matches(_ condition: String, _ number: Double) -> Bool {
        let length = condition.hasPrefix("<=") || condition.hasPrefix(">=") || condition.hasPrefix("<>") ? 2 : 1
        guard let operand = Double(condition.dropFirst(length).trimmingCharacters(in: .whitespaces)), operand.isFinite else { return false }
        switch condition.prefix(length) {
        case "<": return number < operand
        case ">": return number > operand
        case "=": return number == operand
        case "<=": return number <= operand
        case ">=": return number >= operand
        default: return number != operand
        }
    }

    private static func placeholders(_ run: some StringProtocol) -> Int { run.filter { $0 == "0" || $0 == "#" || $0 == "?" }.count }

    private static func distribute(_ value: Double, _ tokens: [Token], _ locale: Locale) -> String {
        let runs = tokens.indices.filter { tokens[$0].kind == .digits }
        let text = renderNumber(value, runs.map { tokens[$0].value }.joined(), locale)
        if runs.count == 1 { return place(tokens) { $0 == runs[0] ? text : nil } }
        let separator = decimalSeparator(locale)
        let pointRun = runs.first { tokens[$0].value.contains(".") } ?? -1
        let split = pointRun < 0 ? nil : text.range(of: separator, options: .backwards)
        var integerText = split.map { String(text[..<$0.lowerBound]) } ?? text
        var decimalText = split.map { String(text[$0.upperBound...]) } ?? ""
        func integerPortion(_ index: Int) -> String {
            let run = tokens[index].value
            return index == pointRun ? String(run[..<run.firstIndex(of: ".")!]) : run
        }
        func decimalPortion(_ index: Int) -> String {
            let run = tokens[index].value
            return index == pointRun ? String(run[run.index(after: run.firstIndex(of: ".")!)...]) : run
        }
        var pieces = Dictionary(uniqueKeysWithValues: runs.map { ($0, "") })
        let integerRuns = runs.filter { pointRun < 0 || $0 <= pointRun }
        for position in integerRuns.indices.reversed() {
            let take = position == 0 ? integerText.count : min(integerText.count, placeholders(integerPortion(integerRuns[position])))
            pieces[integerRuns[position]] = String(integerText.suffix(take))
            integerText.removeLast(take)
        }
        if pointRun >= 0 {
            let decimalRuns = runs.filter { $0 >= pointRun }
            for (position, run) in decimalRuns.enumerated() {
                let take = position == decimalRuns.count - 1 ? decimalText.count : min(decimalText.count, placeholders(decimalPortion(run)))
                let piece = String(decimalText.prefix(take))
                decimalText.removeFirst(take)
                pieces[run] = position == 0 ? pieces[pointRun]! + separator + piece : piece
            }
        }
        return place(tokens) { pieces[$0] }
    }

    private static func place(_ tokens: [Token], _ replace: (Int) -> String?) -> String {
        var result = ""
        for (index, token) in tokens.enumerated() {
            if let text = replace(index) {
                result += text
                continue
            }
            switch token.kind {
            case .literal: result += token.value
            case .percent: result += "%"
            default: break
            }
        }
        return result
    }

    private static func scientific(_ value: Double, _ tokens: [Token], _ exponentAt: Int, _ locale: Locale) -> String {
        let mantissaPattern = tokens.prefix(exponentAt).filter { $0.kind == .digits }.map(\.value).joined()
        let exponentDigits = exponentAt + 1 < tokens.count && tokens[exponentAt + 1].kind == .digits ? tokens[exponentAt + 1].value : "0"
        let point = mantissaPattern.firstIndex(of: ".")
        let integerPattern = String(point.map { mantissaPattern[..<$0] } ?? Substring(mantissaPattern)).replacingOccurrences(of: ",", with: "")
        let decimals = point.map { placeholders(mantissaPattern[mantissaPattern.index(after: $0)...]) } ?? 0
        let places = max(1, integerPattern.count)
        let engineering = integerPattern.contains("#")
        func exponentOf(_ magnitude: Double) -> Int {
            guard magnitude != 0, magnitude.isFinite else { return 0 }
            let power = Int(log10(magnitude).rounded(.down))
            return engineering ? Int((Double(power) / Double(places)).rounded(.down)) * places : power - (places - 1)
        }
        var exponent = exponentOf(value)
        var mantissa = roundAway(value / pow(10, Double(exponent)), decimals)
        if value != 0, mantissa >= pow(10, Double(places)) {
            exponent = exponentOf(mantissa * pow(10, Double(exponent)))
            mantissa = roundAway(value / pow(10, Double(exponent)), decimals)
        }
        let marker = Array(tokens[exponentAt].value)
        let exponentText = (exponent < 0 ? "-" : marker[1] == "+" ? "+" : "")
            + leftPad(String(abs(exponent)), exponentDigits.filter { $0 == "0" }.count, "0")
        let firstDigits = tokens.firstIndex { $0.kind == .digits }
        return place(tokens) { index in
            if index == firstDigits && index < exponentAt { return renderNumber(mantissa, mantissaPattern, locale) }
            if index == exponentAt { return String(marker[0]) + exponentText }
            return tokens[index].kind == .digits && (index < exponentAt || index == exponentAt + 1) ? "" : nil
        }
    }

    private static func fraction(_ value: Double, _ tokens: [Token], _ slash: Int, _ locale: Locale) -> String {
        let numeratorAt = slash - 1
        let integerAt = tokens.firstIndex { $0.kind == .digits } ?? -1
        let hasInteger = integerAt >= 0 && integerAt < numeratorAt
        var denominatorEnd = slash + 1
        var fixedDenominator = ""
        let denominatorPattern: String
        if denominatorEnd < tokens.count && tokens[denominatorEnd].kind == .digits {
            denominatorPattern = tokens[denominatorEnd].value
            denominatorEnd += 1
        } else {
            while denominatorEnd < tokens.count, tokens[denominatorEnd].kind == .literal,
                  !tokens[denominatorEnd].value.isEmpty, tokens[denominatorEnd].value.allSatisfy({ $0.isASCII && $0.isNumber }) {
                fixedDenominator += tokens[denominatorEnd].value
                denominatorEnd += 1
            }
            denominatorPattern = fixedDenominator
        }
        var whole = hasInteger ? value.rounded(.down) : 0
        let fraction = value - whole
        var numerator: Int64 = 0
        var denominator: Int64 = 1
        if !fixedDenominator.isEmpty, let fixed = Int64(denominatorPattern), fixed > 0 {
            denominator = fixed
            numerator = Int64(saturating: (fraction * Double(fixed)).rounded(.toNearestOrAwayFromZero))
        } else {
            let limit = Int64(pow(10, Double(min(max(denominatorPattern.count, 1), 4)))) - 1
            (numerator, denominator) = approximate(fraction, limit: limit)
        }
        if hasInteger && numerator == denominator && fixedDenominator.isEmpty {
            whole += 1
            numerator = 0
        }
        let numeratorWidth = tokens[numeratorAt].value.count
        let integerPattern = hasInteger ? tokens[integerAt].value : ""
        let integerText: String
        let fractionText: String
        if numerator == 0 {
            integerText = hasInteger ? renderNumber(whole, integerPattern.contains("0") || whole != 0 ? integerPattern : "0", locale) : "0"
            fractionText = hasInteger ? String(repeating: " ", count: numeratorWidth + 1 + denominatorPattern.count) : ""
        } else {
            integerText = hasInteger ? (whole == 0 && !integerPattern.contains("0") ? "" : renderNumber(whole, integerPattern, locale)) : ""
            fractionText = leftPad(String(numerator), numeratorWidth, " ") + "/"
                + String(denominator).padding(toLength: max(String(denominator).count, denominatorPattern.count), withPad: " ", startingAt: 0)
        }
        return place(tokens) { index in
            if index == integerAt && hasInteger { return integerText }
            if index == numeratorAt { return hasInteger || numerator != 0 ? fractionText : integerText }
            if index >= slash && index < denominatorEnd { return "" }
            if integerText.isEmpty && hasInteger && index > integerAt && index < numeratorAt && tokens[index].kind == .literal {
                return String(repeating: " ", count: tokens[index].value.count)
            }
            return nil
        }
    }

    /// The fraction closest to `value` (0 ≤ value ≤ 1 for a mixed number, any for an improper one) whose
    /// denominator is at most `limit`: continued-fraction convergents and the last semiconvergent.
    package static func approximate(_ value: Double, limit: Int64) -> (numerator: Int64, denominator: Int64) {
        guard value.isFinite, value <= 1e15, value >= -1e15 else {
            // Beyond an integer's exact range a fraction part is meaningless; the whole number stands alone.
            return (value.isFinite ? Int64(saturating: value) : 0, 1)
        }
        var (p0, q0, p1, q1): (Int64, Int64, Int64, Int64) = (0, 1, 1, 0)
        var rest = value
        for _ in 0..<64 {
            let whole = Int64(saturating: rest.rounded(.down))
            // A numerator past Int64 (an improper fraction near 1e15) ends the expansion instead of trapping.
            guard let q2 = Self.combine(q0, whole, q1), q2 <= limit, let p2 = Self.combine(p0, whole, p1) else { break }
            (p0, q0, p1, q1) = (p1, q1, p2, q2)
            let fraction = rest - Double(whole)
            if fraction < 1e-12 { break }
            rest = 1 / fraction
        }
        if q1 == 0 { return (Int64(saturating: value.rounded()), 1) }
        let k = (limit - q0) / q1
        guard let semiNumerator = combine(p0, k, p1), let semiDenominator = combine(q0, k, q1), semiDenominator > 0 else { return (p1, q1) }
        return abs(value - Double(p1) / Double(q1)) <= abs(value - Double(semiNumerator) / Double(semiDenominator))
            ? (p1, q1) : (semiNumerator, semiDenominator)
    }

    /// `base + factor * step`, or nil when it overflows.
    private static func combine(_ base: Int64, _ factor: Int64, _ step: Int64) -> Int64? {
        let (product, overflow) = factor.multipliedReportingOverflow(by: step)
        let (sum, overflowSum) = base.addingReportingOverflow(product)
        return overflow || overflowSum ? nil : sum
    }

    private static func isGeneral(_ code: String?) -> Bool {
        guard let code, !code.isEmpty else { return true }
        return code.uppercased() == "GENERAL"
    }

    /// .NET's `Math.Round(value, 10).ToString(abs >= 1e11 or < 1e-9 ? "0.#####E+00" : "G10", culture)`.
    private static func general(_ number: Double, _ locale: Locale) -> String {
        let value = roundAway(number, 10, mode: .toNearestOrEven)
        let magnitude = abs(value)
        if magnitude >= 1e11 || (magnitude > 0 && magnitude < 1e-9) {
            var exponent = Int(log10(magnitude).rounded(.down))
            var mantissa = roundAway(magnitude / pow(10, Double(exponent)), 5)
            if mantissa >= 10 {
                exponent += 1
                mantissa = roundAway(magnitude / pow(10, Double(exponent)), 5)
            }
            let digits = trimmedFraction(String(format: "%.5f", mantissa), locale)
            return (value < 0 ? "-" : "") + digits + "E" + (exponent < 0 ? "-" : "+") + leftPad(String(abs(exponent)), 2, "0")
        }
        if value == 0 { return "0" }
        // Ten significant digits; scientific below 1e-5 or from 1e10 on, as G10.
        let scientific = String(format: "%.9e", magnitude)
        let parts = scientific.split(separator: "e")
        let exponent = Int(parts[1])!
        let digits = parts[0].replacingOccurrences(of: ".", with: "")
        let sign = value < 0 ? "-" : ""
        if exponent < -5 || exponent >= 10 {
            let mantissa = trimmedFraction(String(digits.prefix(1)) + "." + digits.dropFirst(), locale)
            return sign + mantissa + "E" + (exponent < 0 ? "-" : "+") + leftPad(String(abs(exponent)), 2, "0")
        }
        let text: String
        if exponent >= 0 {
            text = String(digits.prefix(exponent + 1)) + "." + digits.dropFirst(exponent + 1)
        } else {
            text = "0." + String(repeating: "0", count: -exponent - 1) + digits
        }
        return sign + trimmedFraction(text, locale)
    }

    /// Drops trailing zeros (and a bare point) of a fixed-point text and puts in the locale's separator.
    private static func trimmedFraction(_ text: String, _ locale: Locale) -> String {
        guard text.contains(".") else { return text }
        var trimmed = text
        while trimmed.hasSuffix("0") { trimmed.removeLast() }
        if trimmed.hasSuffix(".") { trimmed.removeLast() }
        return trimmed.replacingOccurrences(of: ".", with: decimalSeparator(locale))
    }

    private static func renderNumber(_ value: Double, _ pattern: String, _ locale: Locale) -> String {
        let point = pattern.firstIndex(of: ".")
        var integerPart = point.map { String(pattern[..<$0]) } ?? pattern
        var decimalPart = point.map { String(pattern[pattern.index(after: $0)...]) } ?? ""
        // Commas right of the last integer placeholder divide by 1000 each; a comma between placeholders groups.
        var trimmed = integerPart
        while trimmed.hasSuffix(",") { trimmed.removeLast() }
        let scale = integerPart.count - trimmed.count
        let grouped = trimmed.contains(",")
        integerPart = trimmed.replacingOccurrences(of: ",", with: "")
        decimalPart = decimalPart.replacingOccurrences(of: ",", with: "")
        let scaled = value / pow(1000, Double(scale))
        let rounded = roundAway(scaled, decimalPart.count)
        let fixedText = String(format: "%.\(decimalPart.count)f", rounded)
        let dot = fixedText.firstIndex(of: ".")
        var integerDigits = dot.map { String(fixedText[..<$0]) } ?? fixedText
        let decimalDigits = dot.map { String(fixedText[fixedText.index(after: $0)...]) } ?? ""
        let minimum = integerPart.filter { $0 == "0" }.count
        let spaced = integerPart.filter { $0 == "?" }.count
        integerDigits = String(integerDigits.drop { $0 == "0" })
        if integerDigits.count < minimum {
            integerDigits = leftPad(integerDigits, minimum, "0")
        } else if integerDigits.count < minimum + spaced {
            integerDigits = leftPad(integerDigits, minimum + spaced, " ")
        }
        if grouped { integerDigits = group(integerDigits, groupingSeparator(locale)) }
        // Decimal placeholders: 0 always shows, # drops a trailing zero, ? turns it into a space.
        var decimals = Array(decimalDigits).map { Optional($0) }
        let placeholders = Array(decimalPart)
        var index = placeholders.count - 1
        while index >= 0, index < decimals.count, decimals[index] == "0" {
            if placeholders[index] == "0" { break }
            decimals[index] = placeholders[index] == "?" ? " " : nil
            index -= 1
        }
        return integerDigits + (point == nil ? "" : decimalSeparator(locale) + String(decimals.compactMap { $0 }))
    }

    private static func group(_ digits: String, _ separator: String) -> String {
        let padding = digits.prefix { $0 == " " }
        let body = Array(digits.dropFirst(padding.count))
        var result = String(padding)
        for (index, digit) in body.enumerated() {
            if index > 0 && (body.count - index) % 3 == 0 { result += separator }
            result.append(digit)
        }
        return result
    }

    // MARK: - Dates

    private static func formatDate(_ serial: Double, _ tokens: [Token], _ locale: Locale) -> String {
        if serial >= 2_958_466 || !serial.isFinite { return String(repeating: "#", count: 8) }
        // Excel rounds the time to the shown precision: whole seconds, or the fraction digits after ss (ss.00).
        func isFraction(_ index: Int) -> Bool {
            tokens[index].kind == .digits && tokens[index].value.hasPrefix(".") && index > 0
                && tokens[index - 1].kind == .date && letter(tokens[index - 1]) == "s"
        }
        let fractionDigits = min(3, tokens.indices.filter(isFraction).map { tokens[$0].value.filter { $0 == "0" }.count }.max() ?? 0)
        let totalSeconds = roundAway(serial * 86_400, fractionDigits)
        let wholeSeconds = Int64(totalSeconds.rounded(.down))
        let days = wholeSeconds / 86_400
        let secondOfDay = wholeSeconds % 86_400
        let (year, month, day) = civil(days)
        let hour = Int(secondOfDay / 3_600), minute = Int(secondOfDay / 60 % 60), second = Int(secondOfDay % 60)
        // 1899-12-30 was a Saturday; 0 is Sunday.
        let weekday = Int((days + 6) % 7)
        let twelveHour = tokens.contains { $0.kind == .amPm }
        var names: DateFormatter?
        func symbols() -> DateFormatter {
            if let names { return names }
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = Calendar(identifier: .gregorian)
            names = formatter
            return formatter
        }
        var result = ""
        for (index, token) in tokens.enumerated() {
            if isFraction(index) {
                let digits = token.value.filter { $0 == "0" }.count
                // Beyond 15 digits a double has nothing to show (and 10^digits would overflow): zeros.
                let computed = min(digits, 15)
                let fraction = totalSeconds - totalSeconds.rounded(.down)
                let shown = (fraction * pow(10, Double(computed))).rounded(.toNearestOrEven)
                result += decimalSeparator(locale) + String(leftPad(String(Int64(saturating: shown)), max(1, computed), "0").prefix(computed))
                    + String(repeating: "0", count: digits - computed)
                continue
            }
            // In a date, '.' and ',' are separators (dd.mm.yyyy), not digit placeholders.
            if token.kind == .literal || token.kind == .digits {
                result += token.value
                continue
            }
            if token.kind == .amPm {
                let pm = hour >= 12
                result += token.value == "A/P" ? (pm ? "P" : "A") : pm ? "PM" : "AM"
                continue
            }
            guard token.kind == .date else { continue }
            let part = Array(token.value.lowercased())
            let length = part.count
            if part[0] == "[" {
                // Elapsed time: [h] counts hours past 24, [m] minutes, [s] seconds.
                let elapsed: Int64
                switch part[1] {
                case "h": elapsed = wholeSeconds / 3_600
                case "m": elapsed = wholeSeconds / 60
                default: elapsed = Int64(totalSeconds.rounded(.down))
                }
                result += leftPad(String(elapsed), length - 2, "0")
                continue
            }
            switch part[0] {
            case "y":
                result += length <= 2 ? leftPad(String(year % 100), 2, "0") : leftPad(String(year), 4, "0")
            case "d":
                switch length {
                case 1: result += String(day)
                case 2: result += leftPad(String(day), 2, "0")
                case 3: result += symbols().shortWeekdaySymbols[weekday]
                default: result += symbols().weekdaySymbols[weekday]
                }
            case "h":
                let shown = twelveHour ? (hour % 12 == 0 ? 12 : hour % 12) : hour
                result += length == 1 ? String(shown) : leftPad(String(shown), 2, "0")
            case "s":
                result += length == 1 ? String(second) : leftPad(String(second), 2, "0")
            case "m" where isMinute(tokens, index):
                result += length == 1 ? String(minute) : leftPad(String(minute), 2, "0")
            case "m":
                switch length {
                case 1: result += String(month)
                case 2: result += leftPad(String(month), 2, "0")
                case 3: result += symbols().shortMonthSymbols[month - 1]
                case 4: result += symbols().monthSymbols[month - 1]
                default: result += String(symbols().monthSymbols[month - 1].prefix(1))
                }
            default:
                break
            }
        }
        return result
    }

    /// The Gregorian date of a day count since 1899-12-30 (Howard Hinnant's civil-from-days).
    private static func civil(_ days: Int64) -> (year: Int, month: Int, day: Int) {
        let z = days - 25_569 + 719_468 // days since 0000-03-01
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthIndex = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
        let month = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
        return (Int(yearOfEra + era * 400 + (month <= 2 ? 1 : 0)), Int(month), Int(day))
    }

    package static func isMinute(_ tokens: [Token], _ index: Int) -> Bool {
        guard tokens[index].value.count <= 2 else { return false }
        let before = tokens[..<index].last { $0.kind == .date }
        let after = tokens[(index + 1)...].first { $0.kind == .date }
        return before.map { letter($0) == "h" } == true || after.map { letter($0) == "s" } == true
    }

    private static func letter(_ token: Token) -> Character {
        let characters = Array(token.value.lowercased())
        return characters[0] == "[" && characters.count > 1 ? characters[1] : characters[0]
    }

    // MARK: - Tokens

    package static func sections(_ code: String) -> [String] {
        let characters = Array(code)
        var sections: [String] = []
        var start = 0
        var index = 0
        while index < characters.count {
            switch characters[index] {
            case "\"":
                index = characters[(index + 1)...].firstIndex(of: "\"") ?? characters.count
            case "\\", "_", "*":
                index += 1
            case "[":
                index = characters[index...].firstIndex(of: "]") ?? characters.count
            case ";":
                sections.append(String(characters[start..<index]))
                start = index + 1
            default:
                break
            }
            index += 1
        }
        sections.append(start < characters.count ? String(characters[start...]) : "")
        return sections
    }

    package enum TokenKind {
        case literal, digits, percent, text, date, amPm, general, condition, exponent
    }

    /// A token of a format code; `quoted` marks a literal in quotes or after a backslash (`\/` is no fraction).
    package struct Token {
        package let kind: TokenKind
        package let value: String
        package var quoted = false
    }

    package static func tokens(_ section: String) -> [Token] {
        let characters = Array(section)
        var tokens: [Token] = []
        func starts(_ prefix: String, at index: Int) -> Bool {
            let wanted = Array(prefix.lowercased())
            guard index + wanted.count <= characters.count else { return false }
            return zip(characters[index..<(index + wanted.count)], wanted).allSatisfy { Character($0.0.lowercased()) == $0.1 }
        }
        var index = 0
        while index < characters.count {
            let character = characters[index]
            switch character {
            case "\"":
                let end = characters[(index + 1)...].firstIndex(of: "\"") ?? characters.count
                tokens.append(Token(kind: .literal, value: String(characters[(index + 1)..<end]), quoted: true))
                index = end
            case "\\" where index + 1 < characters.count:
                tokens.append(Token(kind: .literal, value: String(characters[index + 1]), quoted: true))
                index += 1
            case "_" where index + 1 < characters.count:
                // Space as wide as the next character: one space is the closest plain text.
                tokens.append(Token(kind: .literal, value: " "))
                index += 1
            case "*" where index + 1 < characters.count:
                index += 1
            case "[":
                let bracket = characters[index...].firstIndex(of: "]")
                let inner = Array(characters[(index + 1)..<(bracket ?? characters.count)])
                let lower = inner.map { Character($0.lowercased()) }
                if let first = lower.first, "hms".contains(first), lower.allSatisfy({ $0 == first }) {
                    tokens.append(Token(kind: .date, value: "[" + String(inner) + "]"))
                } else if let first = inner.first, "<>=".contains(first) {
                    tokens.append(Token(kind: .condition, value: String(inner)))
                } else if inner.first == "$" {
                    // [$€-407]: the symbol before the locale id.
                    let dash = inner.firstIndex(of: "-") ?? inner.count
                    tokens.append(Token(kind: .literal, value: String(inner[1..<dash])))
                }
                index = bracket ?? characters.count
            case "0", "#", "?", ".", ",":
                let start = index
                while index + 1 < characters.count, "0#?.,".contains(characters[index + 1]) { index += 1 }
                tokens.append(Token(kind: .digits, value: String(characters[start...index])))
            case _ where (character == "E" || character == "e") && index + 1 < characters.count
                && (characters[index + 1] == "+" || characters[index + 1] == "-"):
                tokens.append(Token(kind: .exponent, value: String(characters[index...(index + 1)])))
                index += 1
            case "%":
                tokens.append(Token(kind: .percent, value: "%"))
            case "@":
                tokens.append(Token(kind: .text, value: "@"))
            case "y", "Y", "m", "M", "d", "D", "h", "H", "s", "S":
                let lower = Character(character.lowercased())
                let start = index
                while index + 1 < characters.count, Character(characters[index + 1].lowercased()) == lower { index += 1 }
                tokens.append(Token(kind: .date, value: String(characters[start...index])))
            case _ where starts("AM/PM", at: index):
                tokens.append(Token(kind: .amPm, value: "AM/PM"))
                index += 4
            case _ where starts("A/P", at: index):
                tokens.append(Token(kind: .amPm, value: "A/P"))
                index += 2
            case "/" where index + 1 < characters.count && ("1"..."9").contains(characters[index + 1]):
                // A fixed denominator (# ?/16, # ?/100) is one literal; its zeros are no digit placeholders.
                var end = index + 1
                while end + 1 < characters.count && characters[end + 1].isASCII && characters[end + 1].isNumber { end += 1 }
                tokens.append(Token(kind: .literal, value: "/"))
                tokens.append(Token(kind: .literal, value: String(characters[(index + 1)...end])))
                index = end
            case _ where starts("General", at: index):
                tokens.append(Token(kind: .general, value: "General"))
                index += 6
            default:
                tokens.append(Token(kind: .literal, value: String(character)))
            }
            index += 1
        }
        return tokens
    }

    // MARK: - Helpers

    /// .NET's `Math.Round(value, digits, mode)`: scaled rounding below 1e16, the value itself above.
    private static func roundAway(_ value: Double, _ digits: Int, mode: FloatingPointRoundingRule = .toNearestOrAwayFromZero) -> Double {
        let digits = min(max(digits, 0), 15)
        guard abs(value) < 1e16 else { return value }
        let power = pow(10, Double(digits))
        return (value * power).rounded(mode) / power
    }

    private static func leftPad(_ text: String, _ width: Int, _ pad: Character) -> String {
        text.count >= width ? text : String(repeating: pad, count: width - text.count) + text
    }

    private static func decimalSeparator(_ locale: Locale) -> String { locale.decimalSeparator ?? "." }
    private static func groupingSeparator(_ locale: Locale) -> String { locale.groupingSeparator ?? "," }
}

extension WorksheetCell {
    /// The value as Excel shows it with the cell's number format (Excel's TEXT of the value), in `locale`.
    /// Rich text gives its plain text; a formula without a cached value gives an empty string.
    public func formattedText(locale: Locale = .current) -> String {
        CellFormatter.format(value, style.numberFormat, locale)
    }
}
