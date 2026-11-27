/// The casing switches of a field (`\* FIRSTCAP`, `\* CAPS`).
package enum FieldCasing {
    /// Upper-cases the first letter.
    package static func firstCap(_ text: String) -> String {
        let characters = Array(text)
        guard let index = characters.firstIndex(where: \.isLetter) else { return text }
        return String(characters[..<index]) + String(characters[index]).uppercased()
            + String(characters[(index + 1)...])
    }

    /// Upper-cases the first letter of each word.
    package static func caps(_ text: String) -> String {
        var result = ""
        var previous: Character?
        for character in text {
            if previous == nil || previous!.isWhitespace {
                result += String(character).uppercased()
            } else {
                result.append(character)
            }
            previous = character
        }
        return result
    }
}
