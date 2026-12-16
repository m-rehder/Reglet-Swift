/// A list item's number as its level's format writes it (the PDF, RTF and plain text writers draw the marker as text).
package enum ListNumbers {
    package static func format(_ number: Int, _ format: ListNumberFormat) -> String {
        switch format {
        case .lowerRoman: return roman(number).lowercased()
        case .upperRoman: return roman(number)
        case .lowerLetter: return letters(number).lowercased()
        case .upperLetter: return letters(number)
        case .decimalZero where number >= 0 && number < 10: return "0" + String(number)
        default: return String(number)
        }
    }

    /// The default label pattern of a numbered level (0-based): its own number with a dot, `"%N."`.
    package static func defaultPattern(_ level: Int) -> String { "%" + String(level + 1) + "." }

    /// The marker of a numbered item at `level` (0-based): the level's `NumberingLevel.label` (or `"%N."`) with each
    /// `%1` to `%9` replaced by `numberAt` of that level (0-based), in that level's format, or in Arabic numerals
    /// under legal numbering. A placeholder of a level deeper than the item's is dropped, as Word does.
    package static func label(_ definition: NumberingDefinition, _ level: Int, _ numberAt: (Int) -> Int) -> String {
        let spec = definition.levels[level]
        let pattern = Array((spec.label ?? defaultPattern(level)).unicodeScalars)
        var builder = String.UnicodeScalarView()
        var index = 0
        while index < pattern.count {
            let character = pattern[index]
            if character == "%", index + 1 < pattern.count, ("1"..."9").contains(pattern[index + 1]) {
                index += 1
                let placeholder = Int(pattern[index].value) - 0x31
                if placeholder <= level {
                    let format = spec.legalNumbering && placeholder < level ? ListNumberFormat.decimal : definition.levels[placeholder].format
                    builder.append(contentsOf: self.format(numberAt(placeholder), format).unicodeScalars)
                }
                index += 1
                continue
            }
            builder.append(character)
            index += 1
        }
        return String(builder)
    }

    /// The longest label a reader keeps (Word's and RTF's limit for a level's text): a label is copied into every
    /// item's marker, so a longer one from a file is cut.
    package static let maxLabelLength = 255

    /// A numbered label pattern as the model keeps it: nil when it is the level's default (`"%N."`), so a file with
    /// ordinary numbering reads as before; at most `maxLabelLength` characters.
    package static func patternOrNull(_ pattern: String?, _ level: Int) -> String? {
        guard let pattern, !pattern.isEmpty, pattern != defaultPattern(level) else { return nil }
        return capped(pattern)
    }

    /// A label cut to `maxLabelLength` characters (UTF-16 code units, as .NET counts them), not inside a surrogate pair.
    private static func capped(_ label: String) -> String {
        let units = Array(label.utf16)
        guard units.count > maxLabelLength else { return label }
        let length = UTF16.isLeadSurrogate(units[maxLabelLength - 1]) ? maxLabelLength - 1 : maxLabelLength
        return String(decoding: units[..<length], as: UTF16.self)
    }

    /// A bullet as Unicode text: the private-use characters of the symbol fonts (Word writes U+F0B7 in Symbol for its
    /// round bullet) become the characters they show; a bullet in a symbol font with no known equivalent, an empty one
    /// and a control character give nil (the writer's own bullet).
    package static func bulletText(_ text: String?, _ font: String?) -> String? {
        guard let text, let character = text.utf16.first else { return nil }
        func starts(_ prefix: String) -> Bool { font?.lowercased().hasPrefix(prefix.lowercased()) == true }
        let isControl = Unicode.Scalar(character).map { $0.properties.generalCategory == .control } ?? false
        let symbolFont = starts("Symbol") || starts("Wingdings") || starts("Webdings") || starts("OpenSymbol")
        if (0xF000...0xF0FF).contains(character) || symbolFont {
            let code = character >= 0xF000 ? Int(character) - 0xF000 : Int(character)
            let mapped: String?
            switch (starts("Wingdings"), code) {
            case (false, 0xB7): mapped = "\u{2022}"
            case (false, 0xA8): mapped = "\u{2666}"
            case (false, 0xDE): mapped = "\u{21D2}"
            case (true, 0xA7): mapped = "\u{25AA}"
            case (true, 0x6C): mapped = "\u{25CF}"
            case (true, 0x6E): mapped = "\u{25A0}"
            case (true, 0x71): mapped = "\u{2751}"
            case (true, 0x75): mapped = "\u{25C6}"
            case (true, 0x76): mapped = "\u{2756}"
            case (true, 0xD8): mapped = "\u{27A2}"
            case (true, 0xFC): mapped = "\u{2713}"
            default: mapped = nil
            }
            if mapped != nil || character >= 0xF000 { return mapped }

            // (OpenSymbol is a Unicode font: its bullets are the characters they look like.)
            return starts("OpenSymbol") && !isControl ? text : nil
        }
        return isControl ? nil : text
    }

    /// A bullet as the model keeps it: nil when it is the writers' default bullet of the level (0-based).
    package static func bulletOrNull(_ text: String?, _ font: String?, _ level: Int) -> String? {
        guard let bullet = bulletText(text, font), bullet != defaultBullet(level) else { return nil }
        return capped(bullet)
    }

    /// The bullet the writers give a level (0-based) of their own: three characters in rotation.
    package static func defaultBullet(_ level: Int) -> String {
        switch level % 3 {
        case 0: return "\u{2022}"
        case 1: return "\u{25E6}"
        default: return "\u{25AA}"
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

    /// The marker of the next item at `level` (0-based): its label (see `ListNumbers.label`), or the level's own
    /// bullet, else `bullet`.
    package func next(_ definition: NumberingDefinition, _ level: Int, bullet: String) -> String {
        for deeper in (level + 1)..<max(level + 1, NumberingDefinition.maxLevels) {
            counters[Key(name: definition.name, level: deeper)] = nil
        }
        let spec = definition.levels[level]
        if spec.kind == .bullet { return spec.label ?? bullet }
        let key = Key(name: definition.name, level: level)
        counters[key] = counters[key].map { $0 + 1 } ?? spec.start

        // A level above that has no item yet counts as its start, as Word shows it.
        return ListNumbers.label(definition, level) { at in
            self.counters[Key(name: definition.name, level: at)] ?? definition.levels[at].start
        }
    }
}
