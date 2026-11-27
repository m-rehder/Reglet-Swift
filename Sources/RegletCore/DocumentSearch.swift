import Foundation

/// The criteria of a search in the document model (phase AH). The search runs over the text
/// of the text runs; a text that is spread over several runs is not found.
public struct TextQuery: Sendable {
    /// The search text; with `isRegex` a regular expression.
    public let text: String
    /// Whether the search distinguishes upper and lower case (default: no).
    public var matchCase: Bool
    /// Whether only whole words match (default: no); ignored for a regular expression.
    public var wholeWord: Bool
    /// Whether `text` is a regular expression (default: no).
    public var isRegex: Bool

    /// - Throws: `RegletError.invalidArgument` if the search text is empty.
    public init(_ text: String, matchCase: Bool = false, wholeWord: Bool = false, isRegex: Bool = false) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The search text must not be empty.")
        }
        self.text = text
        self.matchCase = matchCase
        self.wholeWord = wholeWord
        self.isRegex = isRegex
    }
}

/// A found occurrence of a search text (phase AH).
public struct TextMatch {
    /// The index of the section in which the occurrence was found.
    public let sectionIndex: Int
    /// The block that contains the occurrence.
    public let block: Block
    /// The text run that contains the occurrence.
    public let run: TextRun
    /// The position of the occurrence inside the text of the run, in characters.
    public let index: Int
    /// The length of the found text, in characters.
    public let length: Int
    /// The found text.
    public let text: String
}

/// Searches and replaces text in the document model (phase AH). The model is immutable, so
/// replacing returns a new document; the formatting of the affected runs is kept.
public enum DocumentSearch {
    /// Finds all occurrences of the query in the document, including headers and footers.
    /// `isCancelled` is checked before each text run.
    /// - Throws: `RegletError.invalidArgument` for an invalid regular expression,
    ///   `RegletError.validation` when it exceeds its time limit, `.write` when cancelled.
    public static func find(
        _ document: PortableDocument, _ query: TextQuery, isCancelled: () -> Bool = { false }
    ) throws -> [TextMatch] {
        let matcher = try Matcher(query)
        var matches: [TextMatch] = []
        for (sectionIndex, section) in document.sections.enumerated() {
            for block in ModelRewriter.blocks(of: section) {
                for run in runs(of: block) {
                    try checkCancelled(isCancelled)
                    for range in try matcher.matches(run.text) {
                        let text = run.text
                        matches.append(TextMatch(
                            sectionIndex: sectionIndex, block: block, run: run,
                            index: text.distance(from: text.startIndex, to: range.lowerBound),
                            length: text.distance(from: range.lowerBound, to: range.upperBound),
                            text: String(text[range])))
                    }
                }
            }
        }
        return matches
    }

    /// Replaces all occurrences of the query with the replacement and returns the new
    /// document; the original is not changed. Headers and footers are replaced as well.
    /// - Throws: as `find`.
    public static func replace(
        _ document: PortableDocument, _ query: TextQuery, with replacement: String,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> PortableDocument {
        let matcher = try Matcher(query)
        func inlines(_ values: [Inline]) throws -> [Inline] {
            var result: [Inline] = []
            for inline in values {
                if let run = inline as? TextRun {
                    try checkCancelled(isCancelled)
                    result += try replace(run, matcher, replacement)
                } else if let link = inline as? Hyperlink {
                    let inner = try inlines(link.inlines)
                    let unchanged = inner.count == link.inlines.count && zip(inner, link.inlines).allSatisfy { $0 === $1 }
                    result.append(unchanged ? link : try Hyperlink(target: link.target, inlines: inner))
                } else {
                    result.append(inline)
                }
            }
            return result
        }
        return try ModelRewriter.rewrite(document, includeBands: true, inlines)
    }

    private static func checkCancelled(_ isCancelled: () -> Bool) throws {
        if isCancelled() { throw RegletError.write("The search was cancelled.") }
    }

    private static func runs(of block: Block) -> [TextRun] {
        func collect(_ inlines: [Inline]) -> [TextRun] {
            inlines.flatMap { inline -> [TextRun] in
                if let run = inline as? TextRun { return [run] }
                if let link = inline as? Hyperlink { return collect(link.inlines) }
                return []
            }
        }
        if let paragraph = block as? Paragraph { return collect(paragraph.inlines) }
        if let heading = block as? Heading { return collect(heading.inlines) }
        return []
    }

    /// Replaces the text of a run; a run with several matches becomes several runs with the
    /// same formatting. An unchanged run comes back as itself.
    private static func replace(_ run: TextRun, _ matcher: Matcher, _ replacement: String) throws -> [Inline] {
        let ranges = try matcher.matches(run.text)
        guard !ranges.isEmpty else { return [run] }
        var parts: [Inline] = []
        var position = run.text.startIndex
        for range in ranges {
            if range.lowerBound > position { parts.append(try copy(run, String(run.text[position..<range.lowerBound]))) }
            parts.append(try copy(run, replacement))
            position = range.upperBound
        }
        if position < run.text.endIndex { parts.append(try copy(run, String(run.text[position...]))) }
        return parts
    }

    /// A copy of the run with another text (the formatting is kept).
    private static func copy(_ run: TextRun, _ text: String) throws -> TextRun {
        try copy(run, text, underlineStyle: run.underlineStyle, strikethrough: run.strikethrough, color: run.color)
    }

    /// A copy of the run with another text, underline, strikethrough and color (the revision markup of the PDF).
    package static func copy(
        _ run: TextRun, _ text: String, underlineStyle: TextUnderlineStyle?, strikethrough: TextStrikethrough?, color: Color?
    ) throws -> TextRun {
        try TextRun(
            text: text, bold: run.bold, italic: run.italic, underline: run.underline,
            underlineStyle: underlineStyle, underlineColor: run.underlineColor,
            strikethrough: strikethrough, baseline: run.baseline, allCaps: run.allCaps,
            smallCaps: run.smallCaps, effects: run.effects, background: run.background, highlight: run.highlight,
            kerning: run.kerning, characterSpacing: run.characterSpacing,
            horizontalScaling: run.horizontalScaling, position: run.position,
            fontFamily: run.fontFamily, eastAsianFontFamily: run.eastAsianFontFamily, fontSize: run.fontSize, hidden: run.hidden,
            border: run.border, color: color, characterStyleName: run.characterStyleName)
    }

    /// Finds the occurrences of the query in a text.
    private struct Matcher {
        let query: TextQuery
        let regex: NSRegularExpression?

        init(_ query: TextQuery) throws {
            self.query = query
            if query.isRegex {
                do {
                    regex = try NSRegularExpression(
                        pattern: query.text, options: query.matchCase ? [] : [.caseInsensitive])
                } catch {
                    throw RegletError.invalidArgument("The regular expression is invalid: \(query.text)")
                }
            } else {
                regex = nil
            }
        }

        func matches(_ text: String) throws -> [Range<String.Index>] {
            if let regex {
                // Like the reference's one-second limit; the progress callback lets a runaway match stop.
                let deadline = Date().addingTimeInterval(1)
                var ranges: [Range<String.Index>] = []
                var timedOut = false
                regex.enumerateMatches(
                    in: text, options: [.reportProgress], range: NSRange(text.startIndex..., in: text)
                ) { result, _, stop in
                    // Progress callbacks come without a result.
                    if let result, let range = Range(result.range, in: text) {
                        ranges.append(range)
                    }
                    if Date() > deadline { timedOut = true; stop.pointee = true }
                }
                if timedOut {
                    throw RegletError.validation("The regular expression exceeded its time limit of one second.")
                }
                return ranges
            }

            let options: String.CompareOptions = query.matchCase ? [.literal] : [.literal, .caseInsensitive]
            var ranges: [Range<String.Index>] = []
            var start = text.startIndex
            while start < text.endIndex, let range = text.range(of: query.text, options: options, range: start..<text.endIndex) {
                if !query.wholeWord || Self.isWholeWord(text, range) { ranges.append(range) }
                start = range.upperBound > range.lowerBound ? range.upperBound : text.index(after: range.lowerBound)
            }
            return ranges
        }

        /// Whether the range is surrounded by word boundaries.
        private static func isWholeWord(_ text: String, _ range: Range<String.Index>) -> Bool {
            func isWordCharacter(_ character: Character) -> Bool { character.isLetter || character.isNumber || character == "_" }
            if range.lowerBound > text.startIndex, isWordCharacter(text[text.index(before: range.lowerBound)]) { return false }
            return range.upperBound == text.endIndex || !isWordCharacter(text[range.upperBound])
        }
    }
}
