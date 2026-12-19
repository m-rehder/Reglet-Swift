import Foundation
import RegletCore

/// Reads plain text into the content model (ADR-0053): each line is a paragraph (an empty line an empty paragraph), a
/// form feed a page break. The character set comes from a byte order mark, else UTF-8, else Windows-1252.
public enum TextDocumentReader {
    /// Reads the text bytes.
    public static func read(_ input: [UInt8], isCancelled: @escaping () -> Bool = { false }) throws -> ReadResult {
        if isCancelled() { throw RegletError.write("The read operation was cancelled.") }
        var warnings: [ReadWarning] = []
        let text = Array(PlainText.decode(input, "Text", &warnings).utf16)
        if text.count > ReaderGuard.maxTextLength {
            throw RegletError.validation("The text is too long.")
        }

        // Line by line without splitting the whole text first (a file of line breaks would need many times its size).
        var blocks: [Block] = []
        var start = 0
        var lineNumber = 0
        while start < text.count {
            lineNumber += 1
            if lineNumber & 1023 == 0, isCancelled() { throw RegletError.write("The read operation was cancelled.") }
            var end = start
            while end < text.count, text[end] != 10, text[end] != 13 { end += 1 }
            let line = text[start..<end]
            start = end >= text.count ? text.count : end + (text[end] == 13 && end + 1 < text.count && text[end + 1] == 10 ? 2 : 1)
            let pages = line.split(separator: 12, omittingEmptySubsequences: false)
            for (page, part) in pages.enumerated() {
                if page > 0 { blocks.append(PageBreak()) }
                // A form feed on a line of its own is only the page break, not an empty paragraph around it.
                if !part.isEmpty || pages.count == 1 { blocks.append(Paragraph(TextRun(text: MarkdownSyntax.s(part)))) }
            }
            if blocks.count > ResourceLimits.default.maxBlocks {
                throw RegletError.validation("The text has too many lines.")
            }
        }
        if blocks.isEmpty { blocks.append(Paragraph(TextRun(text: ""))) }
        return ReadResult(document: try PortableDocument(DocumentMetadata(), Section(blocks: blocks)), warnings: warnings)
    }
}

/// Options for the plain text writer (ADR-0053).
public struct TextWriteOptions {
    /// The default options.
    public static let `default` = TextWriteOptions()

    /// The shared writer options (limits, warnings behavior, metrics, progress).
    public var options: WriteOptions

    public init(options: WriteOptions = WriteOptions()) {
        self.options = options
    }
}

/// Writes a `PortableDocument` as UTF-8 plain text (ADR-0053), as Word saves plain text: a line per paragraph and
/// heading, list items with their bullet (•) or number, table cells separated by tabs, a form feed for a page break.
/// Images and other content without text are reported.
public enum TextDocumentWriter {
    /// Produces the text bytes together with the write result.
    public static func run(
        _ document: PortableDocument,
        options: TextWriteOptions = .default,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteOutput {
        if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
        try DocumentLimits.enforce(document, limits: options.options.limits)
        let handler = UnsupportedFeatureHandler(options.options.unsupportedContent)
        let timed = try WriterOutput.timed(collectMetrics: options.options.collectMetrics) { () throws -> [UInt8] in
            try TableScan.reportEmptyTables(document, handler, "Text")
            var reported = Set<String>()
            let counters = ListCounters()
            var depth = 0
            func report(_ what: String) throws {
                if reported.insert(what).inserted { try handler.report("Text: \(what) is not written.") }
            }
            var text = ""
            func blocks(_ list: [Block], _ prefix: String) throws {
                if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
                ReaderGuard.ensureStack()
                var prefix = prefix
                for block in list {
                    switch block {
                    case let paragraph as Paragraph:
                        text += prefix + (try inlines(paragraph.inlines, report, document.metadata.variables)) + "\n"
                        prefix = continuation(prefix)
                    case let heading as Heading:
                        text += prefix + (try inlines(heading.inlines, report, document.metadata.variables)) + "\n"
                        prefix = continuation(prefix)
                    case let list as ListBlock:
                        // Inside an item a list takes the item's indentation; at the top its nesting level gives it.
                        let indent = !prefix.isEmpty ? continuation(prefix) : String(repeating: "\t", count: list.nestingLevel - 1)

                        // The number follows the level's format and start, and continues a list of the same definition.
                        // A list without a definition stays a bullet list, as before.
                        let definition = document.numbering.first { $0.name == list.numberingName }
                        let level = min(max(max(list.nestingLevel, depth + 1), 1), NumberingDefinition.maxLevels)
                        let parent = depth
                        depth = level
                        for item in list.items {
                            let marker = definition.map { counters.next($0, level - 1, bullet: "•") } ?? "•"
                            try blocks(item.blocks, indent + marker + "\t")
                        }
                        depth = parent
                    case let table as TableBlock:
                        for row in table.rows {
                            text += prefix + (try row.cells.map(cell).joined(separator: "\t")) + "\n"
                        }
                    case is PageBreak:
                        text += "\u{0C}"
                    case is ColumnBreak:
                        break
                    case is ImageBlock:
                        try report("an image")
                    case let field as FormField where field.kind == .text || field.kind == .dropDown:
                        if let value = field.value, !value.isEmpty { text += prefix + lineFeeds(value) + "\n" }
                    case let shape as DrawingShape where shape.content != nil:
                        try blocks(shape.content ?? [], continuation(prefix))
                    case let group as ShapeGroup:
                        try blocks(group.shapes.map(\.shape), continuation(prefix))
                    case let contents as TableOfContents where contents.entries != nil:
                        if let title = contents.title, !title.isEmpty { text += prefix + title + "\n" }
                        try blocks(contents.entries ?? [], continuation(prefix))
                    default:
                        try report(String(describing: type(of: block)))
                    }
                }
            }
            // A cell is one line: its paragraphs, lists, nested tables and boxes one after the other.
            func cell(_ cell: TableCell) throws -> String {
                let outer = text
                text = ""
                try blocks(cell.blocks, "")
                let lines = text.replacingOccurrences(of: "\t", with: " ").unicodeScalars
                    .split { $0 == "\n" || $0 == "\u{0C}" }.map { String($0) }
                text = outer
                return lines.joined(separator: " ")
            }
            for section in document.sections { try blocks(section.blocks, "") }
            return Array(text.utf8)
        }
        let result = WriterOutput.result(
            warnings: handler.collectedWarnings, pages: nil, bytes: timed.value.count,
            duration: timed.duration, collectMetrics: options.options.collectMetrics)
        return WriteOutput(data: timed.value, result: result)
    }

    /// Writes the document as plain text into `output` and returns the collected warnings.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        to output: inout [UInt8],
        options: TextWriteOptions = .default,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        let produced = try run(document, options: options, isCancelled: isCancelled)
        output.append(contentsOf: produced.data)
        return produced.result
    }

    /// The indentation of the lines after a list item's first: its tabs, without the marker.
    private static func continuation(_ prefix: String) -> String {
        String(repeating: "\t", count: prefix.filter { $0 == "\t" }.count)
    }

    private static func lineFeeds(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private static func inlines(_ list: [Inline], _ report: (String) throws -> Void, _ variables: [String: String]?) throws -> String {
        var text = ""
        for inline in list {
            switch inline {
            case let run as TextRun: text += run.text.replacingOccurrences(of: "\r\n", with: "\n")
            case let link as Hyperlink: text += try inlines(link.inlines, report, variables)
            case let field as Field where field.result != nil: text += lineFeeds(field.result ?? "")
            // The page number the source shows (the plain text has no pages of its own).
            case let reference as PageRefField where reference.result != nil: text += reference.result ?? ""
            // The value the field shows, as the PDF writer resolves it.
            case let variable as DocVariableField where variables?[variable.name] != nil: text += lineFeeds(variables?[variable.name] ?? "")
            case is AlignmentTab: text += "\t"
            case is Bookmark, is BookmarkEnd: break
            case is InlineImage: try report("an image")
            default: try report(String(describing: type(of: inline)))
            }
        }
        return text
    }
}
