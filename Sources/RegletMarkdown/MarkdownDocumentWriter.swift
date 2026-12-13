import Foundation
import RegletCore

/// Options for the Markdown writer (ADR-0053).
public struct MarkdownWriteOptions {
    /// The default options.
    public static let `default` = MarkdownWriteOptions()

    /// The shared writer options (limits, warnings behavior, metrics, progress).
    public var options: WriteOptions
    /// Whether images are written as `data:` URIs (default); false drops them with a report.
    public var embedImages: Bool

    public init(options: WriteOptions = WriteOptions(), embedImages: Bool = true) {
        self.options = options
        self.embedImages = embedImages
    }

    /// Behavior for unsupported features.
    public var unsupportedContent: UnsupportedContentBehavior {
        get { options.unsupportedContent }
        set { options.unsupportedContent = newValue }
    }
}

/// Writes a `PortableDocument` as Markdown (CommonMark with GFM tables and strikethrough, ADR-0053): headings,
/// paragraphs with bold, italic, strikethrough, code and links, lists, tables, code blocks (paragraphs set in a
/// monospaced font), images as `data:` URIs, footnotes in GFM syntax and page breaks as thematic breaks.
public enum MarkdownDocumentWriter {
    /// Produces the Markdown bytes (UTF-8) together with the write result.
    public static func run(
        _ document: PortableDocument,
        options: MarkdownWriteOptions = .default,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteOutput {
        if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
        try DocumentLimits.enforce(document, limits: options.options.limits)
        let handler = UnsupportedFeatureHandler(options.unsupportedContent)
        let timed = try WriterOutput.timed(collectMetrics: options.options.collectMetrics) { () throws -> [UInt8] in
            try TableScan.reportEmptyTables(document, handler, "Markdown")
            return Array(try MarkdownBuilder(document, options, handler, isCancelled).build().utf8)
        }
        let result = WriterOutput.result(
            warnings: handler.collectedWarnings, pages: nil, bytes: timed.value.count,
            duration: timed.duration, collectMetrics: options.options.collectMetrics)
        return WriteOutput(data: timed.value, result: result)
    }

    /// Writes the document as Markdown into `output` and returns the collected warnings.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        to output: inout [UInt8],
        options: MarkdownWriteOptions = .default,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        let produced = try run(document, options: options, isCancelled: isCancelled)
        output.append(contentsOf: produced.data)
        return produced.result
    }
}

private final class MarkdownBuilder {
    private struct Segment {
        var text: String
        var bold: Bool
        var italic: Bool
        var strike: Bool
        var code: Bool
        var link: Hyperlink?
        var raw: String?
    }

    private let document: PortableDocument
    private let options: MarkdownWriteOptions
    private let handler: UnsupportedFeatureHandler
    private let isCancelled: () -> Bool
    private var reported = Set<String>()
    private var notes: [[Block]] = []
    private var kinds: [String: ListKind] = [:]

    // In a table cell a pipe is escaped (text, link targets) or written as a character reference (code).
    private var inCell = false
    // A link's own text cannot become another link: there the autolink triggers stay unescaped.
    private var inLink = false

    init(_ document: PortableDocument, _ options: MarkdownWriteOptions, _ handler: UnsupportedFeatureHandler, _ isCancelled: @escaping () -> Bool) {
        self.document = document
        self.options = options
        self.handler = handler
        self.isCancelled = isCancelled
        for definition in document.numbering where kinds[definition.name] == nil {
            kinds[definition.name] = definition.levels.first?.kind ?? .bullet
        }
    }

    func build() throws -> String {
        var chunks: [String] = []
        for section in document.sections {
            if section.header != nil || section.footer != nil || section.firstHeader != nil || section.firstFooter != nil
                || section.evenHeader != nil || section.evenFooter != nil {
                try report("headers and footers")
            }
            chunks.append(try blocks(section.blocks, tight: false, topLevel: true))
        }

        // Notes may hold notes: each definition is written once, in the order of its reference.
        var i = 0
        while i < notes.count {
            let body = try blocks(notes[i], tight: false, topLevel: false)
            chunks.append("[^\(i + 1)]: " + Self.indent(body, "    ", first: false))
            i += 1
        }
        let markdown = chunks.filter { !$0.isEmpty }.joined(separator: "\n\n")
        return markdown.isEmpty ? "" : markdown + "\n"
    }

    private func report(_ what: String) throws {
        if reported.insert(what).inserted { try handler.report("Markdown: \(what) is not written.") }
    }

    private static func lines(_ text: String) -> [String] {
        text.components(separatedBy: "\n")
    }

    private static func indent(_ text: String, _ indent: String, first: Bool) -> String {
        lines(text).enumerated().map { index, line in (index == 0 && !first) || line.isEmpty ? line : indent + line }.joined(separator: "\n")
    }

    private func ordered(_ list: ListBlock) -> Bool { (kinds[list.numberingName] ?? .bullet) == .number }

    /// The blocks separated by blank lines; in a `tight` list item a nested list follows directly. At the top, an
    /// indented paragraph is a block quote (the readers read a quote as an indented paragraph).
    private func blocks(_ list: [Block], tight: Bool, topLevel: Bool) throws -> String {
        if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
        ReaderGuard.ensureStack()
        var output = ""
        var previous: Block?

        // Two lists of the same level one after the other take different markers, or Markdown would join them.
        var alternate: [Int: Bool] = [:]
        for block in list {
            var text: String
            if let current = block as? ListBlock {
                let level = current.nestingLevel
                if let before = previous as? ListBlock {
                    if before.nestingLevel == level {
                        // Lists of different kinds (bullets, numbers) stay apart anyway.
                        alternate[level] = ordered(before) == ordered(current) && !(alternate[level] ?? false)
                    } else if before.nestingLevel < level {
                        alternate[level] = false
                    }
                } else {
                    alternate = [:]
                }
                // At the top, a deeper level of a flat list (as DOCX has them) is indented under the list before it.
                text = try self.list(current, alternate: alternate[level] ?? false)
                if topLevel && level > 1 && previous is ListBlock {
                    text = Self.indent(text, String(repeating: " ", count: 4 * (level - 1)), first: true)
                }
            } else {
                text = try self.block(block)
            }
            if topLevel, let paragraph = block as? Paragraph, (paragraph.style.leftIndent?.points ?? 0) > 0, !text.isEmpty, !text.hasPrefix("```") {
                text = Self.lines(text).map { "> " + $0 }.joined(separator: "\n")
            }
            if text.isEmpty { continue }
            if !output.isEmpty {
                // A deeper level of a list stays in it, and so does a nested list in a tight item.
                let nestedLevel = topLevel && (block as? ListBlock).map { $0.nestingLevel > 1 } == true && previous is ListBlock
                let nestedInItem = tight && block is ListBlock && !(previous is ListBlock)
                output += nestedLevel || nestedInItem ? "\n" : "\n\n"
            }
            output += text
            previous = block
        }
        return output
    }

    private func block(_ block: Block) throws -> String {
        switch block {
        case let heading as Heading:
            var title = try inlines(heading.inlines, inHeading: true)
            if title.hasSuffix("#") && !title.hasSuffix("\\#") {
                // A closing # would be taken as the end of an ATX heading.
                title = String(title.dropLast()) + "\\#"
            }
            return title.isEmpty ? "" : String(repeating: "#", count: min(max(heading.level.rawValue, 1), 6)) + " " + title
        case let paragraph as Paragraph where Self.isCode(paragraph.inlines):
            return Self.codeBlock(paragraph.inlines.compactMap { ($0 as? TextRun)?.text }.joined())
        case let paragraph as Paragraph:
            return try inlines(paragraph.inlines, inHeading: false)
        case let list as ListBlock:
            return try self.list(list, alternate: false)
        case let table as TableBlock:
            return try self.table(table)
        case let image as ImageBlock:
            return try self.image(image)
        case is PageBreak:
            return "---"
        case is ColumnBreak:
            return ""
        default:
            try report(String(describing: type(of: block)))
            return ""
        }
    }

    private static func isMonospace(_ family: String?) -> Bool {
        guard let family, !family.isEmpty else { return false }
        let lower = family.lowercased()
        return ["mono", "courier", "consolas", "menlo", "monaco", "code"].contains { lower.contains($0) }
    }

    /// A paragraph of text runs that are all monospaced, as the readers make of a code block.
    private static func isCode(_ inlines: [Inline]) -> Bool {
        !inlines.isEmpty && inlines.allSatisfy { ($0 as? TextRun).map { isMonospace($0.fontFamily) } ?? false }
            && inlines.contains { !(($0 as? TextRun)?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    }

    private static func codeBlock(_ code: String) -> String {
        let fence = String(repeating: "`", count: max(3, longestRun(code, "`") + 1))
        var body = code.replacingOccurrences(of: "\r\n", with: "\n")
        while body.hasSuffix("\n") { body.removeLast() }
        return fence + "\n" + body + "\n" + fence
    }

    private static func longestRun(_ text: String, _ c: Character) -> Int {
        var longest = 0, current = 0
        for character in text.utf16 {
            current = character == c.utf16.first! ? current + 1 : 0
            longest = max(longest, current)
        }
        return longest
    }

    private func list(_ list: ListBlock, alternate: Bool) throws -> String {
        let ordered = self.ordered(list)
        var items: [String] = []
        var loose = false
        for (index, item) in list.items.enumerated() {
            let marker = ordered ? "\(index + 1)" + (alternate ? ") " : ". ") : alternate ? "* " : "- "

            // A paragraph followed by a nested list stays tight; other blocks in an item make the list loose.
            loose = loose || (item.blocks.count > 1 && !item.blocks.dropFirst().allSatisfy { $0 is ListBlock })
            var body = try blocks(item.blocks, tight: !loose, topLevel: false)
            if body.hasPrefix("☐ ") {
                body = "[ ] " + body.dropFirst(2)
            } else if body.hasPrefix("☑ ") {
                body = "[x] " + body.dropFirst(2)
            }
            items.append(body.isEmpty ? String(marker.dropLast()) : marker + Self.indent(body, String(repeating: " ", count: marker.count), first: false))
        }
        return items.joined(separator: loose ? "\n\n" : "\n")
    }

    private func table(_ table: TableBlock) throws -> String {
        let rows = table.rows
        if rows.isEmpty { return "" }
        let columns = rows.map { $0.cells.reduce(0) { $0 + max(1, $1.columnSpan) } }.max() ?? 0
        if columns == 0 { return "" }
        var cells: [[String]] = []
        for row in rows {
            var line: [String] = []
            for cell in row.cells {
                if cell.columnSpan > 1 || cell.rowSpan > 1 { try report("a merged table cell (written as single cells)") }
                line.append(try self.cell(cell, header: row.isHeader))
                line += Array(repeating: "", count: max(1, cell.columnSpan) - 1)
            }
            line += Array(repeating: "", count: max(0, columns - line.count))
            cells.append(line)
        }
        let header = rows[0].isHeader ? cells[0] : Array(repeating: "", count: columns)
        let body = rows[0].isHeader ? Array(cells.dropFirst()) : cells
        let alignments = (0..<columns).map { column -> String in
            guard column < rows[0].cells.count else { return "---" }
            switch rows[0].cells[column].alignment {
            case .center: return ":---:"
            case .right: return "---:"
            default: return "---"
            }
        }
        var output = "| " + header.joined(separator: " | ") + " |\n"
        output += "| " + alignments.joined(separator: " | ") + " |"
        for row in body { output += "\n| " + row.joined(separator: " | ") + " |" }
        return output
    }

    /// A cell on one line: paragraphs joined by `<br>`, pipes escaped.
    private func cell(_ cell: TableCell, header: Bool) throws -> String {
        // Restored, not cleared: a table inside a list of a cell must leave the outer cell's pipes escaped.
        let outer = inCell
        inCell = true
        defer { inCell = outer }
        return try cellText(cell, header: header)
    }

    private func cellText(_ cell: TableCell, header: Bool) throws -> String {
        var parts: [String] = []
        for block in cell.blocks {
            if !(block is Paragraph || block is Heading) { try report("a list, table or image in a table cell (written as text)") }

            // A paragraph stays inline: a cell of code is a code span, not a code block. A table in a cell would end the
            // outer row with its pipes: its cells are written as text, a row a line.
            let text: String
            if let paragraph = block as? Paragraph {
                text = try inlines(paragraph.inlines, inHeading: false, headerCell: header)
            } else if let inner = block as? TableBlock {
                text = try inner.rows.map { row in try row.cells.map { try cellText($0, header: false) }.joined(separator: " ") }.joined(separator: "<br>")
            } else {
                text = try self.block(block)
            }
            if !text.isEmpty { parts.append(text) }
        }
        // A line break (written as a backslash and a newline) becomes <br>, the only break a table row can hold.
        return parts.joined(separator: "<br>").replacingOccurrences(of: "\\\n", with: "<br>").replacingOccurrences(of: "\n", with: "<br>")
    }

    private func image(_ image: ImageBlock) throws -> String {
        try ImageGuard.check(image, limits: options.options.limits)
        if !options.embedImages {
            try report("an image (EmbedImages is off)")
            return ""
        }
        let mime: String
        switch image.mediaType {
        case .png: mime = "image/png"
        case .jpeg: mime = "image/jpeg"
        case .svg: mime = "image/svg+xml"
        }
        return "![" + escape(image.altText ?? "") + "](data:" + mime + ";base64," + Data(image.data).base64EncodedString() + ")"
    }

    private func inlines(_ list: [Inline], inHeading: Bool, headerCell: Bool = false) throws -> String {
        var segments: [Segment] = []
        try flatten(list, nil, &segments, inHeading)

        // A header cell is bold anyway: bold over all of its text is not written again.
        if headerCell && segments.filter({ $0.raw == nil && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }).allSatisfy({ $0.bold }) {
            for i in segments.indices { segments[i].bold = false }
        }
        var text = Self.trimSpacesAndTabs(emit(segments))
        while text.hasSuffix("\\\n") {
            // A line break at the end of a paragraph has no line after it to break to.
            text = String(text.dropLast(2))
            while text.hasSuffix(" ") || text.hasSuffix("\t") { text.removeLast() }
        }

        // What starts a line could start a block: a heading, quote, list, thematic break or table delimiter row.
        return Self.lines(text).map { raw -> String in
            let line = String(raw.drop(while: { $0 == " " || $0 == "\t" }))
            if let first = line.first, "#>+-=|:".contains(first) { return "\\" + line }
            return Self.escapeOrderedMarker(line)
        }.joined(separator: "\n")
    }

    private static func trimSpacesAndTabs(_ text: String) -> String {
        var units = Substring(text)
        while let first = units.first, first == " " || first == "\t" { units.removeFirst() }
        while let last = units.last, last == " " || last == "\t" { units.removeLast() }
        return String(units)
    }

    /// `^(\d{1,9})([.)])` → `$1\$2`.
    private static func escapeOrderedMarker(_ line: String) -> String {
        let units = Array(line.utf16)
        var digits = 0
        while digits < units.count, digits < 10, MarkdownSyntax.isAsciiDigit(units[digits]) { digits += 1 }
        guard digits >= 1, digits <= 9, digits < units.count, units[digits] == 46 || units[digits] == 41 else { return line }
        return MarkdownSyntax.s(units[..<digits]) + "\\" + MarkdownSyntax.s(units[digits...])
    }

    private func flatten(_ list: [Inline], _ link: Hyperlink?, _ segments: inout [Segment], _ inHeading: Bool) throws {
        for inline in list {
            switch inline {
            case let run as TextRun:
                let text = inHeading ? run.text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ") : run.text
                let strike = run.strikethrough.map { $0 != .none } ?? false
                segments.append(Segment(text: text, bold: run.bold == true, italic: run.italic == true, strike: strike,
                                        code: Self.isMonospace(run.fontFamily), link: link, raw: nil))
            case let hyperlink as Hyperlink:
                let allowed = ReaderGuard.isAllowedLinkTarget(hyperlink.target)
                if !allowed { try report("a link with a disallowed target (kept as text)") }
                try flatten(hyperlink.inlines, allowed && link == nil ? hyperlink : link, &segments, inHeading)
            case let picture as InlineImage:
                let markdown = try image(picture.image)
                if !markdown.isEmpty {
                    segments.append(Segment(text: "", bold: false, italic: false, strike: false, code: false, link: link, raw: markdown))
                }
            case let note as Footnote:
                notes.append(note.blocks)
                segments.append(Segment(text: "", bold: false, italic: false, strike: false, code: false, link: nil, raw: "[^\(notes.count)]"))
            case is Bookmark, is BookmarkEnd:
                break
            default:
                try report(String(describing: type(of: inline)))
            }
        }
    }

    private func emit(_ segments: [Segment]) -> String {
        var output = ""
        var start = 0
        while start < segments.count {
            let link = segments[start].link
            var end = start
            while end < segments.count, segments[end].link === link { end += 1 }
            let group = Array(segments[start..<end])
            if let link {
                inLink = true
                let text = formatted(group, 0)
                inLink = false
                output += "[" + text + "](" + destination(link.target) + ")"
            } else {
                output += formatted(group, 0)
            }
            start = end
        }
        return output
    }

    /// Wraps runs of bold, then italic, then strikethrough segments; code and text are the leaves.
    private func formatted(_ segments: [Segment], _ level: Int) -> String {
        if level == 3 {
            return segments.map { $0.raw ?? ($0.code ? code($0.text) : escape($0.text)) }.joined()
        }
        func flag(_ segment: Segment) -> Bool { level == 0 ? segment.bold : level == 1 ? segment.italic : segment.strike }
        var pieces: [(inner: String, on: Bool, mixed: Bool)] = []
        var start = 0
        while start < segments.count {
            let on = flag(segments[start])
            var end = start
            while end < segments.count, flag(segments[end]) == on { end += 1 }
            let group = Array(segments[start..<end])
            pieces.append((formatted(group, level + 1), on, group.contains { $0.italic != group[0].italic }))
            start = end
        }
        var output = ""
        for (index, piece) in pieces.enumerated() {
            guard piece.on else {
                output += piece.inner
                continue
            }
            // Asterisks side by side form one delimiter run, which reads as written only where one emphasis lies wholly
            // inside another (***x***): next to a neighbour's marker, or around italics that cover a part, the element.
            let inner = piece.inner
            var touches = false
            if level < 2, let first = inner.first, let last = inner.last {
                touches = ((first == "*" || last == "*") && piece.mixed)
                    || (!first.isWhitespace && output.last == "*")
                    || (!last.isWhitespace && index + 1 < pieces.count && pieces[index + 1].inner.hasPrefix("*"))
            }
            output += Self.wrap(inner, level, element: touches)
        }
        return output
    }

    /// Emphasis markers around the text, with its outer spaces outside them; where Markdown would not take the markers
    /// as emphasis (punctuation at an end, a line break inside), the HTML element instead.
    private static func wrap(_ inner: String, _ level: Int, element: Bool) -> String {
        let core = trimSpacesAndTabs(inner)
        if core.isEmpty { return inner }
        let lead = String(inner.prefix(while: { $0 == " " || $0 == "\t" }))
        let trail = String(inner.dropFirst(lead.count + core.count))
        let (marker, tag) = level == 0 ? ("**", "strong") : level == 1 ? ("*", "em") : ("~~", "del")

        // Nested markers (***x***) are fine; other punctuation next to a marker may keep it from being emphasis.
        let units = Array(core.utf16)
        // Nested asterisks (***x***) form one delimiter run and are fine; other punctuation next to a marker, ~ too
        // (x**~~a~~**), may keep it from being emphasis.
        func safe(_ index: Int) -> Bool { units[index] == 42 || !MarkdownSyntax.isPunctuation(units, index) }
        let plain = !element && safe(0) && safe(units.count - 1) && !core.contains("\n")
        return plain ? lead + marker + core + marker + trail : "\(lead)<\(tag)>\(core)</\(tag)>\(trail)"
    }

    private func code(_ raw: String) -> String {
        let text = raw.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        if text.isEmpty { return "" }
        if inCell && text.contains("|") {
            // GFM unescapes \| in a cell before code is read, so a backslash before a pipe could not be kept in a code span.
            // Between the tags Markdown still applies (a backslash, an asterisk): the text is escaped like any other.
            return "<code>" + escape(text) + "</code>"
        }
        let ticks = String(repeating: "`", count: Self.longestRun(text, "`") + 1)
        let pad = !text.allSatisfy({ $0 == " " }) && (text.hasPrefix("`") || text.hasPrefix(" ") || text.hasSuffix("`") || text.hasSuffix(" ")) ? " " : ""
        return ticks + pad + text + pad + ticks
    }

    /// Text with the characters Markdown would take as markup escaped; a line break as a backslash break.
    private func escape(_ raw: String) -> String {
        // A lone carriage return ends a line in Markdown too: left as it is, the text after it could start a block.
        let units = Array(raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").utf16)
        var out: Utf16 = []
        out.reserveCapacity(units.count + 8)
        for (i, c) in units.enumerated() {
            switch c {
            case 92, 96, 42, 95, 91, 93, 60, 62, 126:
                out += [92, c]
            case 38 where Self.entityLike(units, i):
                out += [92, c]
            case 33 where i == units.count - 1 || (i == units.count - 2 && units[i + 1] == 10):
                // A ! at the end could make a following link an image.
                out += [92, c]
            case 124 where inCell:
                out += [92, c]
            case 10:
                out += [92, 10]
            default:
                out.append(c)
            }
        }
        // Plain text that looks like a link stays text: an escaped character interrupts an autolink.
        return MarkdownSyntax.s(inLink ? out : Self.escapeAutolinkTriggers(out))
    }

    /// Escapes the dot of `www.`, the colon of `http(s)://` and the `@` of an address (as .NET's
    /// `(?<=\bwww)\.|(?<=\bhttps?):(?=//)|(?<=[A-Za-z0-9._+-])@(?=[A-Za-z0-9])`, case-insensitive).
    private static func escapeAutolinkTriggers(_ units: Utf16) -> Utf16 {
        func lower(_ i: Int) -> UInt16 { units[i] >= 65 && units[i] <= 90 ? units[i] + 32 : units[i] }
        func word(_ i: Int) -> Bool {
            guard i >= 0 else { return false }
            let c = units[i]
            if c == 95 || MarkdownSyntax.isAsciiLetterOrDigit(c) { return true }
            guard c >= 128, let scalar = Unicode.Scalar(UInt32(c)) else { return false }
            return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
        }
        func endsWith(_ i: Int, _ word: String) -> Bool {
            let w = Array(word.utf16)
            guard i >= w.count else { return false }
            for k in 0..<w.count where lower(i - w.count + k) != w[k] { return false }
            return !wordBefore(i - w.count)
        }
        func wordBefore(_ i: Int) -> Bool { word(i - 1) }
        var out: Utf16 = []
        out.reserveCapacity(units.count)
        for (i, c) in units.enumerated() {
            let trigger: Bool
            switch c {
            case 46: trigger = endsWith(i, "www")
            case 58: trigger = (endsWith(i, "http") || endsWith(i, "https")) && i + 2 < units.count && units[i + 1] == 47 && units[i + 2] == 47
            case 64:
                trigger = i > 0 && (MarkdownSyntax.isAsciiLetterOrDigit(units[i - 1]) || [46, 95, 43, 45].contains(units[i - 1]))
                    && i + 1 < units.count && MarkdownSyntax.isAsciiLetterOrDigit(units[i + 1])
            default: trigger = false
            }
            if trigger { out.append(92) }
            out.append(c)
        }
        return out
    }

    /// `&(?=#?[A-Za-z0-9]+;)`
    private static func entityLike(_ units: Utf16, _ i: Int) -> Bool {
        var p = i + 1
        if p < units.count, units[p] == 35 { p += 1 }
        let start = p
        while p < units.count, MarkdownSyntax.isAsciiLetterOrDigit(units[p]) { p += 1 }
        return p > start && p < units.count && units[p] == 59
    }

    private func destination(_ target: String) -> String {
        let units = Array(target.utf16)
        let angle = units.contains { $0 <= 32 || $0 == 40 || $0 == 41 || $0 == 60 || $0 == 62 || $0 == 92 }
        var escaped: Utf16 = []
        for (i, c) in units.enumerated() {
            if angle && (c == 92 || c == 60 || c == 62) {
                escaped += [92, c]
            } else if angle && c == 10 {
                escaped += Array("%0A".utf16)
            } else if angle && c == 13 {
                escaped += Array("%0D".utf16)
            } else if c == 38 && Self.entityLike(units, i) {
                // A character reference in a target would be decoded when read: its & is escaped.
                escaped += [92, c]
            } else if c == 124 && inCell {
                escaped += [92, c]
            } else {
                escaped.append(c)
            }
        }
        let text = MarkdownSyntax.s(escaped)
        return angle ? "<" + text + ">" : text
    }
}
