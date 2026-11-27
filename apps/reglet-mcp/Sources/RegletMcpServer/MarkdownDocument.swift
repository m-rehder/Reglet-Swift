import Foundation
import RegletCore

/// Turns the Markdown an agent writes into a Reglet document. A deliberate subset: headings (`#` to
/// `######`), paragraphs (lines joined until a blank line), `**bold**`, `*italic*` and `` `code` `` in
/// paragraphs, bullet lists (`-`, `*`, `+`), numbered lists (`1.`), pipe tables with a header row, and `---`
/// as a page break. Anything else is kept as paragraph text.
public enum MarkdownDocument {
    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    private static let headingLine = regex(#"^(#{1,6})\s+(.*?)\s*#*\s*$"#)
    private static let bulletLine = regex(#"^\s*[-*+]\s+(.*)$"#)
    private static let numberedLine = regex(#"^\s*\d+[.)]\s+(.*)$"#)
    private static let tableSeparator = regex(#"^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)*\|?\s*$"#)
    private static let emphasis = regex(#"(\*\*(.+?)\*\*|__(.+?)__|\*([^*\s][^*]*?)\*|_([^_\s][^_]*?)_|`([^`]+)`)"#)

    private static func match(_ regex: NSRegularExpression, _ line: String) -> [String]? {
        guard let found = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        return (0..<found.numberOfRanges).map { Range(found.range(at: $0), in: line).map { String(line[$0]) } ?? "" }
    }

    /// Builds a document from Markdown.
    public static func parse(_ markdown: String, title: String?) throws -> PortableDocument {
        let builder = PortableDocumentBuilder()
        if let title, !title.trimmingCharacters(in: .whitespaces).isEmpty { builder.metadata(title: title) }
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var paragraph: [String] = []
        func flush() throws {
            guard !paragraph.isEmpty else { return }
            let text = paragraph.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            try builder.paragraph { try addInlines(&$0, text) }
            paragraph.removeAll()
        }
        var index = 0
        while index < lines.count {
            let line = lines[index]
            defer { index += 1 }
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                try flush()
                continue
            }
            if let heading = match(headingLine, line) {
                try flush()
                try builder.heading(plain(heading[2]), level: heading[1].count)
                continue
            }
            if ["---", "***", "___"].contains(line.trimmingCharacters(in: .whitespaces)) {
                try flush()
                builder.pageBreak()
                continue
            }
            if match(bulletLine, line) != nil || match(numberedLine, line) != nil {
                try flush()
                let numbered = match(numberedLine, line) != nil && match(bulletLine, line) == nil
                let pattern = numbered ? numberedLine : bulletLine
                var items: [String] = []
                while index < lines.count, let item = match(pattern, lines[index]) {
                    items.append(plain(item[1]))
                    index += 1
                }
                index -= 1
                if numbered { builder.numberedList(items) } else { builder.bulletList(items) }
                continue
            }
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("|"), index + 1 < lines.count, match(tableSeparator, lines[index + 1]) != nil {
                try flush()
                let header = cells(line)
                var rows: [[String]] = []
                index += 2
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(cells(lines[index]))
                    index += 1
                }
                index -= 1
                let columns = max(header.count, rows.map(\.count).max() ?? 0)
                func pad(_ cells: [String]) -> [String] { cells + Array(repeating: "", count: max(0, columns - cells.count)) }
                try builder.table { table in
                    table.header(pad(header))
                    for row in rows { table.row(pad(row)) }
                }
                continue
            }
            paragraph.append(line)
        }
        try flush()
        return try builder.build()
    }

    private static func cells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.split(separator: "|", omittingEmptySubsequences: false).map { plain($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// The parts of an emphasis match: bold, italic or code text.
    private static func parts(_ found: NSTextCheckingResult, _ text: String) -> (kind: Int, value: String) {
        for (group, kind) in [(2, 0), (3, 0), (4, 1), (5, 1), (6, 2)] {
            if let range = Range(found.range(at: group), in: text) { return (kind, String(text[range])) }
        }
        return (0, "")
    }

    /// The text without emphasis markers (for headings, list items and table cells).
    private static func plain(_ text: String) -> String {
        var result = ""
        var position = text.startIndex
        for found in emphasis.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(found.range, in: text) else { continue }
            result += text[position..<range.lowerBound] + parts(found, text).value
            position = range.upperBound
        }
        return result + text[position...]
    }

    private static func addInlines(_ paragraph: inout ParagraphBuilder, _ text: String) throws {
        var position = text.startIndex
        for found in emphasis.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(found.range, in: text) else { continue }
            if range.lowerBound > position { paragraph.text(String(text[position..<range.lowerBound])) }
            let (kind, value) = parts(found, text)
            switch kind {
            case 0: paragraph.bold(value)
            case 1: paragraph.italic(value)
            default: try paragraph.span(value, fontFamily: "Courier")
            }
            position = range.upperBound
        }
        if position < text.endIndex { paragraph.text(String(text[position...])) }
    }
}
