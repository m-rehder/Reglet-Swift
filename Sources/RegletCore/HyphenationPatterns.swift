/// The hyphenation patterns of a language (the Liang algorithm, phase AJ, BJ01). The patterns
/// have the TeX format: letters with digits that give the priority of the position, for
/// example `hy3ph` or `.ach4`. A position may be broken where the priority is odd.
///
/// The library ships no dictionary (the zero-dependency rule); the caller supplies the
/// patterns of the language, for example the `hyph-en-us` patterns of TeX or of
/// LibreOffice. Without patterns the hyphenation does nothing.
public final class HyphenationPatterns: Sendable {
    /// A pattern: the letters and the priorities of the positions (one more than the letters).
    private struct Pattern: Sendable {
        let letters: [Character]
        let values: [Int]
    }

    // Per pattern length the priorities by letters: a position is looked up, not compared against every
    // pattern (with the 36,709 German patterns the comparison took about 20 ms per word).
    private let patterns: [Int: [[Character]: [Int]]]

    /// The number of patterns.
    public let count: Int

    /// The least number of characters before a break (TeX: `\lefthyphenmin`); the default is 2.
    public let leftMinimum: Int

    /// The least number of characters after a break (TeX: `\righthyphenmin`); the default is 3.
    public let rightMinimum: Int

    private init(_ patterns: [Int: [[Character]: [Int]]], _ count: Int, _ leftMinimum: Int, _ rightMinimum: Int) {
        self.patterns = patterns
        self.count = count
        self.leftMinimum = leftMinimum
        self.rightMinimum = rightMinimum
    }

    /// Creates a pattern set without patterns (no hyphenation).
    public convenience init() {
        self.init([:], 0, 2, 3)
    }

    /// A pattern set without patterns (no hyphenation).
    public static let empty = HyphenationPatterns()

    /// Reads the patterns (one per line; a line may hold several patterns separated by spaces,
    /// a pattern may be commented out with `%`).
    public static func parse(_ text: String, leftMinimum: Int = 2, rightMinimum: Int = 3) -> HyphenationPatterns {
        var patterns: [Int: [[Character]: [Int]]] = [:]
        var count = 0
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.firstIndex(of: "%").map { rawLine[..<$0] } ?? rawLine
            for token in line.split(whereSeparator: \.isWhitespace) {
                guard let pattern = parsePattern(token) else { continue }
                // The same letters twice: both apply, so the higher priority of each position wins.
                patterns[pattern.letters.count, default: [:]][pattern.letters] = patterns[pattern.letters.count]?[pattern.letters]
                    .map { zip($0, pattern.values).map(max) } ?? pattern.values
                count += 1
            }
        }
        return HyphenationPatterns(patterns, count, leftMinimum, rightMinimum)
    }

    /// The positions of a word where a break is allowed (the number of characters before the
    /// break). An empty list means that the word is not broken.
    public func breakPositions(_ word: String) -> [Int] {
        let characters = Array(word)
        guard count > 0, characters.count >= leftMinimum + rightMinimum else { return [] }

        // The word is surrounded by a point, so that the patterns for the word borders (".ach4") match.
        let padded: [Character] = ["."] + characters.map(Self.lower) + ["."]
        var values = [Int](repeating: 0, count: padded.count + 1)
        for (length, byLetters) in patterns where length <= padded.count {
            for start in 0...(padded.count - length) {
                guard let priorities = byLetters[Array(padded[start..<(start + length)])] else { continue }
                for index in 0...length where priorities[index] > values[start + index] {
                    values[start + index] = priorities[index]
                }
            }
        }

        // The position before the character at index: in the padded word the value at index + 1 belongs to it.
        return (1..<characters.count).filter { index in
            values[index + 1] % 2 == 1 && index >= leftMinimum && characters.count - index >= rightMinimum
        }
    }

    /// Inserts the soft hyphen (U+00AD) at the positions where a break is allowed. A word
    /// processor that honours the soft hyphen breaks the word there.
    public func apply(_ word: String) -> String {
        let positions = breakPositions(word)
        guard !positions.isEmpty else { return word }
        var result = ""
        for (index, character) in word.enumerated() {
            if positions.contains(index) { result.append("\u{00AD}") }
            result.append(character)
        }
        return result
    }

    /// Inserts the soft hyphens in a text: every word between letters is hyphenated, the
    /// punctuation and the spaces stay as they are.
    public func applyToText(_ text: String) -> String {
        guard count > 0, !text.isEmpty else { return text }
        var result = ""
        var word = ""
        for character in text {
            if character.isLetter {
                word.append(character)
                continue
            }
            result += apply(word)
            word = ""
            result.append(character)
        }
        return result + apply(word)
    }

    /// Reads a pattern; nil when it has no letters.
    private static func parsePattern(_ token: Substring) -> Pattern? {
        var letters: [Character] = []
        var values = [0]
        for character in token {
            if let digit = character.asciiValue, digit >= 48, digit <= 57 {
                values[values.count - 1] = Int(digit - 48)
            } else {
                // As in TeX, every character but a digit belongs to the pattern: a point marks the word border
                // (".ach4"; the word is padded with points), and hyphens or apostrophes (Ukrainian "обі3в'4є")
                // are part of words. Skipping them would make a different pattern that suppresses breaks.
                letters.append(lower(character))
                values.append(0)
            }
        }
        return letters.isEmpty ? nil : Pattern(letters: letters, values: values)
    }

    /// Lower case of one character; a mapping to several characters keeps the original, so
    /// positions stay aligned with the word (like the reference's per-character lower case).
    private static func lower(_ character: Character) -> Character {
        let lowered = String(character).lowercased()
        return lowered.count == 1 ? Character(lowered) : character
    }
}
