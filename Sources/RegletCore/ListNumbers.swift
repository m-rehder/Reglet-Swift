/// A list item's number as its level's format writes it (the PDF, RTF and plain text writers draw the marker as text).
package enum ListNumbers {
    package static func format(_ number: Int, _ format: ListNumberFormat) -> String {
        switch format {
        case .lowerRoman: return roman(number).lowercased()
        case .upperRoman: return roman(number)
        case .lowerLetter: return letters(number).lowercased()
        case .upperLetter: return letters(number)
        default: return String(number)
        }
    }

    private static func roman(_ number: Int) -> String {
        if number < 1 || number > 3999 { return String(number) }
        let numerals: [(Int, String)] = [
            (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"),
            (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
            (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I"),
        ]
        var value = number
        var builder = ""
        for (amount, text) in numerals {
            while value >= amount { builder += text; value -= amount }
        }
        return builder
    }

    private static func letters(_ number: Int) -> String {
        if number < 1 { return String(number) }
        var value = number
        var builder = ""
        while value > 0 {
            value -= 1
            builder.insert(Character(UnicodeScalar(UInt8(65 + value % 26))), at: builder.startIndex)
            value /= 26
        }
        return builder
    }
}

/// The running numbers of list items as Word counts them: lists of one numbering definition continue each other, and an
/// item resets the deeper levels below it.
package final class ListCounters {
    private struct Key: Hashable {
        let name: String
        let level: Int
    }

    private var counters: [Key: Int] = [:]

    package init() {}

    /// The marker of the next item at `level` (0-based): its number with a dot, or `bullet`.
    package func next(_ definition: NumberingDefinition, _ level: Int, bullet: String) -> String {
        for deeper in (level + 1)..<max(level + 1, NumberingDefinition.maxLevels) {
            counters[Key(name: definition.name, level: deeper)] = nil
        }
        let spec = definition.levels[level]
        if spec.kind == .bullet { return bullet }
        let key = Key(name: definition.name, level: level)
        let number = counters[key].map { $0 + 1 } ?? spec.start
        counters[key] = number
        return ListNumbers.format(number, spec.format) + "."
    }
}
