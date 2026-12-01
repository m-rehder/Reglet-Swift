import Foundation
import RegletCore

/// An element of a data style: a prefixed name (`number:number`), attributes in their order, text and children.
struct DataElement: Equatable {
    var name: String
    var attributes: [(String, String)] = []
    var text: String?
    var children: [DataElement] = []

    static func == (lhs: DataElement, rhs: DataElement) -> Bool {
        lhs.name == rhs.name && lhs.attributes.map { $0.0 + "=" + $0.1 } == rhs.attributes.map { $0.0 + "=" + $0.1 }
            && lhs.text == rhs.text && lhs.children == rhs.children
    }

    func attribute(_ name: String) -> String? { attributes.first { $0.0 == name }?.1 }

    /// Sets an attribute in place, or appends it, as .NET's `SetAttributeValue` does; nil removes it.
    mutating func set(_ name: String, _ value: String?) {
        if let index = attributes.firstIndex(where: { $0.0 == name }) {
            if let value { attributes[index].1 = value } else { attributes.remove(at: index) }
        } else if let value {
            attributes.append((name, value))
        }
    }
}

/// Translates Excel number format codes to ODF data styles and back (ADR-0047 step 3); port of the .NET
/// `OdsNumberFormat`. The last section is the main style; the others are applied through `style:map` conditions.
enum OdsNumberFormat {
    private typealias Token = CellFormatter.Token

    /// Excel's eight colour names (the others, `[Color12]`, have no fixed value).
    private static let colors: [(String, String)] = [
        ("Black", "#000000"), ("Blue", "#0000ff"), ("Cyan", "#00ffff"), ("Green", "#00ff00"),
        ("Magenta", "#ff00ff"), ("Red", "#ff0000"), ("White", "#ffffff"), ("Yellow", "#ffff00"),
    ]

    // swiftlint:disable force_try
    private static let colorToken = try! NSRegularExpression(
        pattern: #"\[(?<color>Black|Blue|Cyan|Green|Magenta|Red|White|Yellow|Color[0-9]+)\]"#, options: [.caseInsensitive])
    private static let currencyToken = try! NSRegularExpression(pattern: #"\[\$(?<symbol>[^\]\-]*)(?:-[0-9A-Fa-f]+)?\]"#)
    // swiftlint:enable force_try

    private static func group(_ regex: NSRegularExpression, _ text: String, _ name: String) -> String? {
        let ns = text as NSString
        guard let found = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: found.range(withName: name))
    }

    /// The data styles of a format code: the main style last, named `name`, the others before it named `{name}P0`, …
    /// Nil and the reason when the code uses something ODF cannot show.
    static func toDataStyles(_ code: String, _ name: String) -> (styles: [DataElement]?, problem: String?) {
        var sections = CellFormatter.sections(code)
        var problem: String?
        if sections.count == 4 || (sections.count > 1 && sections.last!.contains("@") && !sections.last!.contains("\"")) {
            sections.removeLast()
            problem = "a text section"
        }
        let parsed = sections.map { (raw: $0, tokens: CellFormatter.tokens($0)) }
        let conditions = parsed.map { section in section.tokens.first { $0.kind == .condition }?.value }
        var maps: [String] = []
        if conditions.contains(where: { $0 != nil }) {
            maps = conditions.prefix(parsed.count - 1).map { condition in
                condition.map { "value()" + $0.replacingOccurrences(of: "<>", with: "!=") } ?? "value()>=0"
            }
        } else if parsed.count == 2 {
            maps = ["value()>=0"]
        } else if parsed.count == 3 {
            maps = ["value()>0", "value()<0"]
        }

        var styles: [DataElement] = []
        for index in parsed.indices {
            let isMain = index == parsed.count - 1
            let styleName = isMain ? name : name + "P" + String(index)
            let result = section(parsed[index].raw, parsed[index].tokens, styleName)
            guard var style = result.style else { return (nil, result.problem) }
            problem = problem ?? result.problem
            if !isMain {
                style.set("style:volatile", "true")
            } else {
                for (map, condition) in maps.enumerated() {
                    style.children.append(DataElement(name: "style:map", attributes: [
                        ("style:condition", condition), ("style:apply-style-name", name + "P" + String(map)),
                    ]))
                }
            }
            styles.append(style)
        }
        return (styles, problem)
    }

    /// Excel's short date (with a time when the value has one) in the order and separators of the reader's language.
    static func defaultDate(_ name: String, withTime: Bool) -> DataElement {
        var style = DataElement(name: "number:date-style", attributes: [("style:name", name), ("number:automatic-order", "true")],
                                children: [part("month", false), text("/"), part("day", false), text("/"), part("year", true)])
        if withTime { style.children += [text(" "), part("hours", false), text(":"), part("minutes", true)] }
        return style
    }

    private static func part(_ name: String, _ isLong: Bool) -> DataElement {
        DataElement(name: "number:" + name, attributes: isLong ? [("number:style", "long")] : [])
    }

    private static func text(_ value: String) -> DataElement { DataElement(name: "number:text", text: value) }

    /// The section without quoted texts and escaped characters.
    private static func unquoted(_ section: String) -> String {
        var bare = ""
        var index = section.startIndex
        while index < section.endIndex {
            let character = section[index]
            if character == "\"" {
                let rest = section[section.index(after: index)...]
                index = rest.firstIndex(of: "\"").map { section.index(after: $0) } ?? section.endIndex
                continue
            }
            if character == "\\" {
                index = section.index(after: index)
                if index < section.endIndex { index = section.index(after: index) }
                continue
            }
            bare.append(character)
            index = section.index(after: index)
        }
        return bare
    }

    private static func section(_ raw: String, _ tokens: [Token], _ name: String) -> (style: DataElement?, problem: String?) {
        // A locale tag without a symbol ([$-409]) leaves an empty literal; it shows nothing.
        let tokens = tokens.filter { $0.kind != .literal || !$0.value.isEmpty }
        var problem: String?
        var content: [DataElement] = []
        // A colour or currency tag counts outside quotes only ("[Red]"0 is text).
        let raw = unquoted(raw)
        if let color = group(colorToken, raw, "color") {
            if let hex = colors.first(where: { $0.0.lowercased() == color.lowercased() })?.1 {
                content.append(DataElement(name: "style:text-properties", attributes: [("fo:color", hex)]))
            } else {
                problem = "an indexed colour ([ColorN])"
            }
        }

        let kind: String
        let sectionProblem: String?
        var overflow = false
        if tokens.contains(where: { $0.kind == .date || $0.kind == .amPm }) {
            (kind, sectionProblem) = dateParts(tokens, &content, &overflow)
        } else if tokens.contains(where: { $0.kind == .text }) {
            kind = "text-style"
            sectionProblem = nil
            for token in tokens where token.kind != .condition {
                content.append(token.kind == .text ? DataElement(name: "number:text-content") : text(token.value))
            }
        } else {
            // Only a tag with a symbol is a currency; [$-409] alone is a locale.
            (kind, sectionProblem) = numberParts(tokens, &content, group(currencyToken, raw, "symbol").flatMap { $0.isEmpty ? nil : $0 })
        }
        guard !kind.isEmpty else { return (nil, sectionProblem) }

        // Adjacent texts are one element, as ODF readers expect.
        var merged: [DataElement] = []
        for element in content {
            if element.name == "number:text", merged.last?.name == "number:text" {
                merged[merged.count - 1].text = (merged[merged.count - 1].text ?? "") + (element.text ?? "")
            } else {
                merged.append(element)
            }
        }
        var attributes = [("style:name", name)]
        if overflow { attributes.append(("number:truncate-on-overflow", "false")) }
        return (DataElement(name: "number:" + kind, attributes: attributes, children: merged), problem ?? sectionProblem)
    }

    private static func isPlaceholder(_ c: Character) -> Bool { c == "0" || c == "#" || c == "?" }

    private static func count(_ text: Substring, _ predicate: (Character) -> Bool) -> Int { text.filter(predicate).count }

    private static func split(_ digits: String) -> (integer: Substring, decimals: Substring) {
        guard let dot = digits.firstIndex(of: ".") else { return (Substring(digits), "") }
        return (digits[..<dot], digits[digits.index(after: dot)...])
    }

    private static func literal(_ token: Token, _ currency: String?) -> DataElement {
        if token.kind == .literal, let currency, token.value == currency {
            return DataElement(name: "number:currency-symbol", text: token.value)
        }
        return text(token.kind == .percent ? "%" : token.value)
    }

    private static func numberParts(_ allTokens: [Token], _ content: inout [DataElement], _ currency: String?) -> (String, String?) {
        let kind = currency != nil ? "currency-style" : allTokens.contains { $0.kind == .percent } ? "percentage-style" : "number-style"
        let tokens = allTokens.filter { $0.kind != .condition }
        if tokens.contains(where: { $0.kind == .general }) {
            for token in tokens {
                content.append(token.kind == .general
                    ? DataElement(name: "number:number", attributes: [("number:min-integer-digits", "1")]) : literal(token, currency))
            }
            return (kind, nil)
        }
        guard let first = tokens.firstIndex(where: { $0.kind == .digits }) else {
            content += tokens.map { literal($0, currency) }
            return (kind, nil)
        }

        let exponent = tokens.firstIndex { $0.kind == .exponent } ?? -1
        let slash = tokens.indices.first { $0 >= first && tokens[$0].kind == .literal && tokens[$0].value == "/" && !tokens[$0].quoted } ?? -1
        var last: Int
        var number: DataElement
        var problem: String?
        if exponent > first {
            let hasExponentDigits = exponent + 1 < tokens.count && tokens[exponent + 1].kind == .digits
            let exponentDigits = hasExponentDigits ? tokens[exponent + 1].value : "0"
            let (integer, decimals) = split(tokens[first].value)
            if count(integer, isPlaceholder) > 1 && integer.contains("#") { return ("", "engineering notation (##0.0E+0)") }
            number = DataElement(name: "number:scientific-number", attributes: [
                ("number:decimal-places", String(count(decimals, isPlaceholder))),
                ("number:min-decimal-places", String(count(decimals) { $0 == "0" })),
                ("number:min-integer-digits", String(count(integer) { $0 == "0" })),
                ("number:min-exponent-digits", String(exponentDigits.filter { $0 == "0" }.count)),
            ])
            if Array(tokens[exponent].value)[1] == "-" { number.set("number:forced-exponent-sign", "false") }
            last = hasExponentDigits ? exponent + 1 : exponent
        } else if slash > first && slash + 1 < tokens.count {
            let numerator = tokens[slash - 1].kind == .digits ? slash - 1 : -1
            guard numerator >= 0 else { return ("", "a fraction without a numerator") }
            let whole: String? = numerator > first ? tokens[first].value : nil
            let denominator = tokens[slash + 1]
            if tokens[numerator].value.contains("0") || (denominator.kind == .digits && denominator.value.contains("0")) {
                // ODF has no way to pad a numerator or denominator with zeros (0/0); ? and # are the same there.
                return ("", "a fraction padded with zeros")
            }
            number = DataElement(name: "number:fraction", attributes: [
                ("number:min-integer-digits", whole.map { String($0.filter { $0 == "0" }.count) } ?? "0"),
                ("number:min-numerator-digits", String(tokens[numerator].value.filter(isPlaceholder).count)),
            ])
            if denominator.kind == .digits {
                number.set("number:min-denominator-digits", String(denominator.value.filter(isPlaceholder).count))
            } else if denominator.value.allSatisfy({ $0.isASCII && $0.isNumber }), let fixed = Int(denominator.value), fixed > 0 {
                number.set("number:min-denominator-digits", String(denominator.value.count))
                number.set("number:denominator-value", String(fixed))
            } else {
                return ("", "a fraction with this denominator")
            }
            if whole == nil { number.set("number:min-integer-digits", nil) }
            last = slash + 1
        } else {
            last = tokens.lastIndex { $0.kind == .digits }!
            var pattern = ""
            var embedded: [(after: Int, text: String)] = []
            for index in first...last {
                if tokens[index].kind == .digits {
                    pattern += tokens[index].value
                } else if tokens[index].kind == .literal {
                    embedded.append((pattern.filter(isPlaceholder).count, tokens[index].value))
                } else {
                    problem = "a percent sign between digits"
                }
            }
            var digits = pattern
            var scale = 0
            while digits.hasSuffix(",") { digits.removeLast(); scale += 1 }
            let (integer, decimals) = split(digits)
            if decimals.contains(".") { return ("", "a second decimal point") }
            // "0." shows the reader's decimal separator without decimals, which ODF cannot (a text "." would stay a dot).
            if digits.hasSuffix(".") { return ("", "a decimal point without decimals") }
            let integerPlaces = count(integer, isPlaceholder)
            number = DataElement(name: "number:number", attributes: [
                ("number:decimal-places", String(count(decimals, isPlaceholder))),
                ("number:min-decimal-places", String(count(decimals) { $0 == "0" })),
                ("number:min-integer-digits", String(count(integer) { $0 == "0" })),
            ])
            if integer.contains(",") { number.set("number:grouping", "true") }
            if scale > 0 { number.set("number:display-factor", String(Int(pow(1000.0, Double(scale))))) }
            for (after, value) in embedded {
                if after >= integerPlaces || after == 0 { return ("", "text between decimal digits") }
                number.children.append(DataElement(name: "number:embedded-text", attributes: [("number:position", String(integerPlaces - after))], text: value))
            }
        }

        content += tokens.prefix(first).map { literal($0, currency) }
        content.append(number)
        content += tokens.suffix(from: last + 1).map { literal($0, currency) }
        return (kind, problem)
    }

    private static func dateParts(_ tokens: [Token], _ content: inout [DataElement], _ overflow: inout Bool) -> (String, String?) {
        var problem: String?
        var isDate = false
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            switch token.kind {
            case .date:
                var value = token.value
                let elapsed = value.hasPrefix("[")
                if elapsed {
                    value = String(value.dropFirst().dropLast())
                    overflow = true
                }
                let letter = value.first!.lowercased()
                let isLong = value.count > 1
                switch letter {
                case "y":
                    isDate = true
                    content.append(part("year", value.count > 2))
                case "d" where value.count > 2:
                    isDate = true
                    content.append(part("day-of-week", value.count > 3))
                case "d":
                    isDate = true
                    content.append(part("day", isLong))
                case "m" where elapsed || CellFormatter.isMinute(tokens, index):
                    content.append(part("minutes", isLong))
                case "m":
                    isDate = true
                    var month = part("month", value.count == 2 || value.count == 4)
                    if value.count >= 3 {
                        month.set("number:textual", "true")
                        if value.count == 5 { problem = "the first letter of the month (mmmmm)" }
                    }
                    content.append(month)
                case "h":
                    content.append(part("hours", isLong))
                case "s":
                    var seconds = part("seconds", isLong)
                    if index + 1 < tokens.count, tokens[index + 1].kind == .digits, tokens[index + 1].value.hasPrefix("."),
                       tokens[index + 1].value.contains(where: isPlaceholder) {
                        seconds.set("number:decimal-places", String(tokens[index + 1].value.filter(isPlaceholder).count))
                        index += 1
                    }
                    content.append(seconds)
                default:
                    break
                }
            case .amPm:
                content.append(DataElement(name: "number:am-pm"))
            case .literal:
                content.append(text(token.value))
            case .digits where !token.value.contains(where: isPlaceholder):
                // "dd.mm.yyyy": the tokenizer reads the dots as digit characters; in a date they are separators.
                content.append(text(token.value))
            case .condition:
                break
            default:
                return ("", "digits or text in a date format")
            }
            index += 1
        }
        return (isDate ? "date-style" : "time-style", problem)
    }

    /// A data style as an Excel format code (for the reader), its `style:map` targets looked up by name.
    static func toExcel(_ style: DataElement, _ lookup: (String) -> DataElement?) -> String? {
        let maps = style.children.filter { $0.name == "style:map" }
        let conditions = maps.map { $0.attribute("style:condition") ?? "" }
        let standard = conditions == ["value()>=0"] || conditions == ["value()>0", "value()<0"]
        var sections: [String] = []
        for map in maps {
            guard let target = lookup(map.attribute("style:apply-style-name") ?? "") else { return nil }
            let condition = map.attribute("style:condition") ?? ""
            let prefix = standard || !condition.hasPrefix("value()")
                ? "" : "[" + String(condition.dropFirst("value()".count)).replacingOccurrences(of: "!=", with: "<>") + "]"
            sections.append(prefix + sectionCode(target))
        }
        sections.append(sectionCode(style))
        return sections.joined(separator: ";")
    }

    private static func sectionCode(_ style: DataElement) -> String {
        var code = ""
        if let hex = style.children.first(where: { $0.name == "style:text-properties" })?.attribute("fo:color"),
           let color = colors.first(where: { $0.1.lowercased() == hex.lowercased() })?.0 {
            code += "[" + color + "]"
        }
        let isPercent = style.name == "number:percentage-style"
        let isDate = style.name == "number:date-style" || style.name == "number:time-style"
        var percentShown = false
        var elapsedShown = false
        for element in style.children where element.name.hasPrefix("number:") {
            switch String(element.name.dropFirst("number:".count)) {
            case "text":
                let value = element.text ?? ""
                // The first percent sign of a percentage style is Excel's ×100, also inside a longer text (" %").
                if isPercent && !percentShown, let percent = value.firstIndex(of: "%") {
                    code += quote(String(value[..<percent]), isDate: isDate) + "%" + quote(String(value[value.index(after: percent)...]), isDate: isDate)
                    percentShown = true
                } else {
                    code += quote(value, isDate: isDate)
                }
            case "currency-symbol":
                code += "[$" + (element.text ?? "") + "]"
            case "text-content":
                code += "@"
            case "number":
                code += numberCode(element)
            case "scientific-number":
                code += integer(element, grouping: false) + decimals(element)
                    + (element.attribute("number:forced-exponent-sign") == "false" ? "E-" : "E+")
                    + String(repeating: "0", count: max(1, int(element, "min-exponent-digits")))
            case "fraction":
                if element.attribute("number:min-integer-digits") != nil {
                    code += (int(element, "min-integer-digits") > 0 ? "0" : "#") + " "
                }
                code += String(repeating: "?", count: max(1, int(element, "min-numerator-digits"))) + "/"
                code += element.attribute("number:denominator-value") ?? String(repeating: "?", count: max(1, int(element, "min-denominator-digits")))
            case "year":
                code += isLong(element) ? "yyyy" : "yy"
            case "month":
                code += element.attribute("number:textual") == "true" ? (isLong(element) ? "mmmm" : "mmm") : (isLong(element) ? "mm" : "m")
            case "day":
                code += isLong(element) ? "dd" : "d"
            case "day-of-week":
                code += isLong(element) ? "dddd" : "ddd"
            case "hours", "minutes", "seconds":
                let letter = String(element.name.dropFirst("number:".count).prefix(1))
                let unit = String(repeating: letter, count: isLong(element) ? 2 : 1)
                // Only the first unit of an elapsed time is bracketed ([h]:mm); a colour's bracket does not count.
                let elapsed = style.attribute("number:truncate-on-overflow") == "false" && !elapsedShown
                elapsedShown = true
                code += elapsed ? "[" + unit + "]" : unit
                if letter == "s", int(element, "decimal-places") > 0 {
                    code += "." + String(repeating: "0", count: int(element, "decimal-places"))
                }
            case "am-pm":
                code += "AM/PM"
            default:
                break
            }
        }
        return code
    }

    private static func numberCode(_ number: DataElement) -> String {
        // Without decimal places the number shows as many as it needs: LibreOffice's standard format, Excel's General.
        if number.attribute("number:decimal-places") == nil && number.children.isEmpty && number.attribute("number:grouping") == nil {
            return "General"
        }
        var whole = integer(number, grouping: number.attribute("number:grouping") == "true")
        let texts = number.children.filter { $0.name == "number:embedded-text" }
        if let deepest = texts.map({ int($0, "position") }).max() {
            // A text needs as many placeholders to its right as its position, and one to its left.
            let placeholders = whole.filter(isPlaceholder).count
            if placeholders < deepest + 1 { whole = String(repeating: "#", count: deepest + 1 - placeholders) + whole }
        }
        // Stable, as .NET's OrderByDescending: texts at the same position keep their order.
        for text in texts.enumerated().sorted(by: { (int($0.element, "position"), -$0.offset) > (int($1.element, "position"), -$1.offset) }).map(\.element) {
            let position = int(text, "position")
            var placeholders = 0
            let characters = Array(whole)
            for index in stride(from: characters.count - 1, through: 0, by: -1) where isPlaceholder(characters[index]) {
                placeholders += 1
                if placeholders == position {
                    whole = String(characters[..<index]) + quote(text.text ?? "", isDate: false) + String(characters[index...])
                    break
                }
            }
        }
        let factor = Double(number.attribute("number:display-factor") ?? "") ?? 1
        let commas = factor > 1 ? Int((log10(factor) / 3).rounded()) : 0
        return whole + decimals(number) + String(repeating: ",", count: commas)
    }

    private static func integer(_ number: DataElement, grouping: Bool) -> String {
        let zeros = int(number, "min-integer-digits")
        guard grouping else { return zeros == 0 ? "#" : String(repeating: "0", count: zeros) }
        let digits = Array(String(repeating: "#", count: max(4, zeros) - zeros) + String(repeating: "0", count: zeros))
        var grouped = ""
        for (index, digit) in digits.enumerated() {
            if index > 0 && (digits.count - index) % 3 == 0 { grouped += "," }
            grouped.append(digit)
        }
        return grouped
    }

    private static func decimals(_ number: DataElement) -> String {
        let places = int(number, "decimal-places")
        let minimum = number.attribute("number:min-decimal-places") == nil ? places : int(number, "min-decimal-places")
        return places == 0 ? "" : "." + String(repeating: "0", count: minimum) + String(repeating: "#", count: max(0, places - minimum))
    }

    /// A count of a data style (digits, decimals, a position), at most `maxDigits` as in Excel.
    private static func int(_ element: DataElement, _ attribute: String) -> Int {
        guard let value = element.attribute("number:" + attribute), !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }) else { return 0 }
        return Int32(value).map { min(Int($0), maxDigits) } ?? 0
    }

    /// The most digits a format code is read with: Excel's limit of decimal places.
    private static let maxDigits = 30

    private static func isLong(_ element: DataElement) -> Bool { element.attribute("number:style") == "long" }

    /// A literal in a format code: common separators bare, anything else in quotes. In a number format a dot, comma or
    /// slash would be a decimal point, grouping or fraction, so they are quoted there; a quote is escaped with a backslash.
    private static func quote(_ text: String, isDate: Bool) -> String {
        let bare: Set<Character> = [" ", "-", ":", "(", ")", "+", "$", "€", "£"]
        let dateBare: Set<Character> = [".", ",", "/"]
        if text.allSatisfy({ bare.contains($0) || (isDate && dateBare.contains($0)) }) { return text }
        return text.contains("\"") ? text.map { "\\" + String($0) }.joined() : "\"" + text + "\""
    }
}
