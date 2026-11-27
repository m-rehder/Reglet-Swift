import Foundation

/// Calculates Word field instructions when their values are available.
public enum FieldEvaluator {
    public static func evaluate(_ field: Field, context: FieldContext) -> String? {
        evaluate(field.instruction, context: context)
    }
    public static func evaluate(_ instruction: String, context: FieldContext) -> String? {
        evaluate(instruction, context, 0)
    }

    private static func evaluate(_ instruction: String, _ context: FieldContext, _ depth: Int) -> String? {
        guard depth <= 64 else { return nil }
        let trimmed = Array(instruction.trimmingCharacters(in: .whitespacesAndNewlines))
        if trimmed.count > 1, trimmed[0] == "{", closingBrace(trimmed, 0) == trimmed.count - 1 {
            return evaluate(String(trimmed.dropFirst().dropLast()), context, depth + 1)
        }
        let input = Array(instruction)
        var expanded: [(Character, Bool)] = []
        var index = 0
        while index < input.count {
            if input[index] == "{" {
                guard let close = closingBrace(input, index) else {
                    expanded.append(contentsOf: input[index...].map { ($0, false) })
                    break
                }
                let value = evaluate(String(input[(index + 1)..<close]), context, depth + 1) ?? ""
                expanded.append(contentsOf: value.map { ($0, true) })
                index = close + 1
            } else {
                expanded.append((input[index], false))
                index += 1
            }
        }
        let tokens = tokenize(expanded)
        guard let command = tokens.first?.uppercased() else { return nil }
        func lookup(_ values: [String: String]) -> String? {
            guard tokens.count > 1,
                  let value = values[tokens[1]] ?? values.first(where: { $0.key.caseInsensitiveCompare(tokens[1]) == .orderedSame })?.value else { return nil }
            switch switchValue(tokens, "\\*")?.uppercased() {
            case "UPPER": return value.uppercased()
            case "LOWER": return value.lowercased()
            case "FIRSTCAP":
                guard let i = value.firstIndex(where: { $0.isLetter }) else { return value }
                return String(value[..<i]) + String(value[i]).uppercased() + String(value[value.index(after: i)...])
            case "CAPS":
                var previousSpace = true
                return value.map { character -> String in
                    defer { previousSpace = character.isWhitespace }
                    return previousSpace ? String(character).uppercased() : String(character)
                }.joined()
            default: return value
            }
        }
        switch command {
        case "MERGEFIELD": return lookup(context.mergeValues)
        case "DOCPROPERTY": return lookup(context.properties)
        case "DOCVARIABLE": return lookup(context.variables)
        case "REF": return lookup(context.bookmarks)
        case "PAGE": return context.pageNumber.map(String.init)
        case "NUMPAGES": return context.totalPages.map(String.init)
        case "SECTIONPAGES": return context.sectionPages.map(String.init)
        case "QUOTE": return tokens.dropFirst().joined(separator: " ")
        case "IF":
            guard tokens.count >= 4 else { return nil }
            let comparison: ComparisonResult
            if let left = Double(tokens[1]), let right = Double(tokens[3]) {
                if left.isNaN { comparison = right.isNaN ? .orderedSame : .orderedAscending }
                else if right.isNaN { comparison = .orderedDescending }
                else { comparison = left < right ? .orderedAscending : left > right ? .orderedDescending : .orderedSame }
            } else {
                comparison = tokens[1].compare(tokens[3], options: [.caseInsensitive, .literal], locale: Locale(identifier: "en_US_POSIX"))
            }
            let result: Bool
            switch tokens[2] {
            case "=", "==": result = comparison == .orderedSame
            case "<>", "!=": result = comparison != .orderedSame
            case "<": result = comparison == .orderedAscending
            case ">": result = comparison == .orderedDescending
            case "<=": result = comparison != .orderedDescending
            case ">=": result = comparison != .orderedAscending
            default: result = false
            }
            let selected = result ? 4 : 5
            return tokens.count > selected ? tokens[selected] : ""
        case "SEQ":
            guard tokens.count > 1 else { return nil }
            var repeatValue = false
            var reset: Int32?
            var i = 2
            while i < tokens.count {
                if tokens[i].lowercased() == "\\c" { repeatValue = true }
                if tokens[i].lowercased() == "\\r", i + 1 < tokens.count, let value = Int32(tokens[i + 1]) {
                    reset = value
                    i += 1
                }
                i += 1
            }
            let number: Int32
            if repeatValue { number = context.peekSequenceValue(tokens[1]) }
            else if let reset { number = context.resetSequenceValue(tokens[1], reset) }
            else { number = context.nextSequenceValue(tokens[1]) }
            return formatNumber(number, switchValue(tokens, "\\*"))
        case "DATE", "TIME", "CREATEDATE", "SAVEDATE", "PRINTDATE":
            let date: Date?
            switch command {
            case "CREATEDATE": date = context.created
            case "SAVEDATE": date = context.saved
            case "PRINTDATE": date = context.printed
            default: date = context.now ?? Date()
            }
            guard let date else { return nil }
            return formatDate(date, picture: switchValue(tokens, "\\@"))
        default: return nil
        }
    }

    private static func closingBrace(_ text: [Character], _ open: Int) -> Int? {
        var depth = 0
        for i in open..<text.count {
            if text[i] == "{" { depth += 1 }
            if text[i] == "}" {
                depth -= 1
                if depth == 0 { return i }
            }
        }
        return nil
    }

    private static func tokenize(_ input: [(Character, Bool)]) -> [String] {
        func space(_ i: Int) -> Bool { input[i].0.isWhitespace && !input[i].1 }
        func quote(_ i: Int) -> Bool { input[i].0 == "\"" && !input[i].1 }
        var tokens: [String] = []
        var index = 0
        while index < input.count {
            while index < input.count && space(index) { index += 1 }
            guard index < input.count else { break }
            if quote(index) {
                var close = index + 1
                while close < input.count && !quote(close) { close += 1 }
                if close == input.count {
                    tokens.append(String(input[index...].map(\.0)))
                    break
                }
                tokens.append(String(input[(index + 1)..<close].map(\.0)))
                index = close + 1
            } else {
                let start = index
                while index < input.count && !space(index) { index += 1 }
                tokens.append(String(input[start..<index].map(\.0)))
            }
        }
        return tokens
    }

    private static func switchValue(_ tokens: [String], _ marker: String) -> String? {
        guard let index = tokens.firstIndex(of: marker), index + 1 < tokens.count else { return nil }
        return tokens[index + 1]
    }

    private static func formatNumber(_ number: Int32, _ format: String?) -> String {
        switch format?.uppercased() {
        case "ROMAN", "ROMANL", "ROMANLOWER":
            guard number > 0 && number <= 3999 else { return String(number) }
            var remaining = Int(number)
            var result = ""
            for (value, symbol) in [(1000,"M"),(900,"CM"),(500,"D"),(400,"CD"),(100,"C"),(90,"XC"),(50,"L"),(40,"XL"),(10,"X"),(9,"IX"),(5,"V"),(4,"IV"),(1,"I")] {
                while remaining >= value { result += symbol; remaining -= value }
            }
            return format?.uppercased() == "ROMAN" ? result : result.lowercased()
        case "ALPHABETIC", "ALPHABETICLOWER":
            guard number > 0 else { return String(number) }
            var remaining = Int(number)
            var result = ""
            while remaining > 0 {
                remaining -= 1
                result.insert(Character(UnicodeScalar(97 + remaining % 26)!), at: result.startIndex)
                remaining /= 26
            }
            return result
        default: return String(number)
        }
    }

    private static func formatDate(_ date: Date, picture: String?) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        guard let picture else {
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            return formatter.string(from: date)
        }
        let characters = Array(picture)
        var result = ""
        var i = 0
        while i < characters.count {
            let c = characters[i]
            if c == "'" {
                i += 1
                while i < characters.count && characters[i] != "'" { result.append(characters[i]); i += 1 }
                i += 1
                continue
            }
            guard "yMdHhmst".contains(c) else { result.append(c); i += 1; continue }
            var length = 1
            while i + length < characters.count && characters[i + length] == c { length += 1 }
            let pattern: String
            switch c {
            case "y": pattern = length >= 3 ? "yyyy" : "yy"
            case "M": pattern = String(repeating: c, count: min(length, 4))
            case "d": pattern = length >= 4 ? "EEEE" : length == 3 ? "EEE" : String(repeating: c, count: length)
            case "t": pattern = "a"
            default: pattern = String(repeating: c, count: min(length, 2))
            }
            formatter.dateFormat = pattern
            result += formatter.string(from: date)
            i += length
        }
        return result
    }
}
