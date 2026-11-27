import Foundation
import RegletCore

extension PdfDocumentReader {
    /// ADR-0033: when the text of a page falls into two prose columns (a strip that stays empty in the column lines,
    /// with at least eight lines of broad text on both sides), the left column is built first, then the right one;
    /// lines across both columns stay in place between the bands.
    private static func isOneRun(_ ordered: [PdfTextSegment], _ size: Double) -> Bool {
        var end = ordered[0].endX
        for index in 1..<max(1, ordered.count) where index < ordered.count {
            if ordered[index].x - end > 2 * size { return false }
            end = max(end, ordered[index].endX)
        }
        return true
    }

    static func buildPageLines(_ text: [PdfTextSegment], _ pageWidth: Double, _ warnings: inout [ReadWarning]) -> [Line] {
        if text.count < 20 { return buildLines(text) }
        let together = buildLines(text)
        let cells = together.flatMap { StructureRecovery.cells($0) }
        func length(_ cell: StructureRecovery.Cell) -> Int { cell.segments.reduce(0) { $0 + $1.text.utf16.count } }
        // Prose, not a table of short cells: formulas and labels on a page may pull the average down, so count the long cells.
        if cells.count < 12 || cells.filter({ length($0) >= 25 }).count < 10 { return together }

        // The gutter is a strip that stays empty in the lines of the columns (a "river" of white space), also when it
        // is narrower than the gap that separates table cells. Lines that cross it (a title, a figure with labels) do
        // not count against it as long as at least as many lines have text on both sides of the strip.
        let textLines = together.filter { !$0.segments.isEmpty }
        var best: Double?
        var bestScore = 0.0
        var runStart = -1.0
        var runScore = 0.0
        let minimum = max(1, text.map(\.size).sorted()[text.count / 2])
        var x = pageWidth * 0.3
        while x <= pageWidth * 0.7 + 1 {
            var crossing = 0
            var bothSides = 0
            for line in textLines {
                if line.segments.contains(where: { $0.x < x && $0.endX > x }) {
                    crossing += 1
                } else {
                    let leftPart = stableByX(line.segments.filter { $0.endX <= x })
                    let rightPart = stableByX(line.segments.filter { $0.x >= x })
                    // Prose columns: broad text on both sides, each side one run (the cells of a table are narrower and
                    // there are several per side).
                    if let leftFirst = leftPart.first, let rightFirst = rightPart.first,
                       leftPart[leftPart.count - 1].endX - leftFirst.x >= pageWidth * 0.2,
                       rightPart.map(\.endX).max()! - rightFirst.x >= pageWidth * 0.2,
                       isOneRun(leftPart, line.size), isOneRun(rightPart, line.size) {
                        bothSides += 1
                    }
                }
            }
            let free = bothSides >= 8 && bothSides >= crossing
            if free && runStart < 0 {
                runStart = x
                runScore = 0
            }
            if free { runScore += Double(bothSides - crossing) }
            if (!free || x > pageWidth * 0.7) && runStart >= 0 {
                let width = x - runStart
                // The strip that separates the most column lines wins (not just the widest one).
                if width >= max(3, minimum * 0.3) && runScore > bestScore {
                    best = runStart + width / 2
                    bestScore = runScore
                }
                runStart = -1
            }
            x += 1
        }
        guard let gutter = best else { return buildLines(text) }

        if !warnings.contains(where: { $0.message.contains("multi-column") }) {
            warnings.append(ReadWarning("PDF: multi-column text was read column by column."))
        }
        // Top to bottom: a line that crosses the gutter stays where it is; the lines between two such lines are read
        // as one band, left column first.
        var lines: [Line] = []
        var band: [PdfTextSegment] = []
        func flushBand() {
            lines += buildLines(band.filter { ($0.x + $0.endX) / 2 < gutter })
            lines += buildLines(band.filter { ($0.x + $0.endX) / 2 >= gutter })
            band.removeAll()
        }
        for line in together {
            if line.segments.contains(where: { $0.x < gutter && $0.endX > gutter }) {
                flushBand()
                lines.append(line)
            } else {
                band += line.segments
            }
        }
        flushBand()
        return lines
    }

    private static func stableByX(_ segments: [PdfTextSegment]) -> [PdfTextSegment] {
        segments.enumerated().sorted { a, b in
            a.element.x != b.element.x ? a.element.x < b.element.x : a.offset < b.offset
        }.map(\.element)
    }

    /// ADR-0033: recovers headings, lists, tables, indented paragraphs and drops repeated headers/footers from the
    /// positioned lines of all pages. Heuristic; everything iterative.
    final class StructureRecovery {
        private static let maxLinesPerPage = 20_000
        private static let bullet = try! NSRegularExpression(pattern: "^\\s*([•◦▪‣·●○■–\\-])\\s*(?=\\S)")
        private static let number = try! NSRegularExpression(pattern: "^\\s*(\\d{1,3}[.)]|[a-z][.)])\\s+(?=\\S)")
        private static let digits = try! NSRegularExpression(pattern: "\\d+")

        private var pages: [[Line]]
        private let sizes: [PageSize]
        private var warnings: [ReadWarning]
        private var numbering: [NumberingDefinition]
        private var body = 11.0
        private var headingSizes: [Double] = []
        private var lists = 0
        private var kinds: [String: ListKind] = [:]
        private var openEnd = false
        private var startsAtMargin = false
        private var lastY = Double.greatestFiniteMagnitude

        private final class ListFrame {
            let x: Double
            let name: String
            let nesting: Int
            var items: [ListItem] = []
            init(x: Double, name: String, nesting: Int) { self.x = x; self.name = name; self.nesting = nesting }
        }

        init(_ pages: [[Line]], _ sizes: [PageSize], _ warnings: inout [ReadWarning],
             _ numbering: inout [NumberingDefinition]) {
            self.pages = pages
            self.sizes = sizes
            self.warnings = warnings
            self.numbering = numbering
        }

        func run(into warnings: inout [ReadWarning], _ numbering: inout [NumberingDefinition], _ isCancelled: () -> Bool) throws -> [Block] {
            let result = try runCore(isCancelled)
            warnings = self.warnings
            numbering = self.numbering
            return result
        }

        private func runCore(_ isCancelled: () -> Bool) throws -> [Block] {
            if pages.contains(where: { $0.count > Self.maxLinesPerPage }) {
                throw RegletError.validation("A PDF page has too many text lines.")
            }

            dropRepeated()
            body = bodySize()
            var distinct: [Double] = []
            for line in pages.joined() where line.size >= body * 1.15 {
                let key = Self.round(line.size)
                if !distinct.contains(key) { distinct.append(key) }
            }
            headingSizes = distinct.sorted(by: >)
            let minY = pages.joined().filter { $0.image == nil }.map(\.y).min() ?? 0
            var result: [Block] = []
            var previousAtBottom = false
            var previousOpen = false
            for index in pages.indices {
                if isCancelled() { throw RegletError.write("The read operation was cancelled.") }
                openEnd = false
                startsAtMargin = false
                lastY = Double.greatestFiniteMagnitude
                var blocks = try page(pages[index], sizes[index])
                if !blocks.isEmpty, !result.isEmpty, previousAtBottom {
                    // A paragraph, table or list that runs on over the page boundary is one block again.
                    if let merged = try merge(result[result.count - 1], blocks[0], previousOpen, startsAtMargin) {
                        result[result.count - 1] = merged
                        blocks.removeFirst()
                    }
                }

                result.append(contentsOf: blocks)
                if !blocks.isEmpty || index == 0 {
                    previousAtBottom = lastY <= minY + 3 * body
                    previousOpen = openEnd
                }
            }
            return result
        }

        private func merge(_ before: Block, _ after: Block, _ open: Bool, _ startsAtMargin: Bool) throws -> Block? {
            if let a = before as? Paragraph, let b = after as? Paragraph, open, startsAtMargin {
                var inlines = a.inlines
                let tail = (inlines.compactMap { $0 as? TextRun }.last)?.text ?? ""
                let head = (b.inlines.compactMap { $0 as? TextRun }.first)?.text ?? ""
                if tail.hasSuffix("-"), let first = head.first, first.isLetter || first.isNumber {
                    PdfDocumentReader.removeTrailingHyphen(&inlines)
                } else if !tail.hasSuffix(" ") && !head.hasPrefix(" ") {
                    inlines.append(TextRun(text: " "))
                }
                inlines.append(contentsOf: b.inlines)
                return Paragraph(inlines: inlines, style: a.style)
            }
            if let a = before as? TableBlock, let b = after as? TableBlock,
               a.rows[a.rows.count - 1].cells.count == b.rows[0].cells.count {
                return try TableBlock(rows: a.rows + b.rows, border: a.border)
            }
            if let a = before as? ListBlock, let b = after as? ListBlock, a.nestingLevel == b.nestingLevel,
               kinds[a.numberingName] == kinds[b.numberingName] {
                return try ListBlock(numberingName: a.numberingName, items: a.items + b.items, nestingLevel: a.nestingLevel)
            }
            return nil
        }

        private static func isColumns(_ table: TableBlock) -> Bool {
            if table.rows.count < 3 { return false }
            var total = 0
            var count = 0
            for cell in table.rows.flatMap(\.cells) {
                total += cell.blocks.compactMap { $0 as? Paragraph }.reduce(0) { sum, p in
                    sum + p.inlines.compactMap { $0 as? TextRun }.reduce(0) { $0 + $1.text.utf16.count }
                }
                count += 1
            }
            return Double(total) / Double(count) >= 25
        }

        private static func joinInlines(_ target: inout [Inline], _ next: [Inline]) {
            if !target.isEmpty && !next.isEmpty {
                let tail = (target.compactMap { $0 as? TextRun }.last)?.text ?? ""
                let head = (next.compactMap { $0 as? TextRun }.first)?.text ?? ""
                if tail.hasSuffix("-"), let first = head.first, first.isLetter || first.isNumber {
                    PdfDocumentReader.removeTrailingHyphen(&target)
                } else if !tail.hasSuffix(" ") && !head.hasPrefix(" ") {
                    target.append(TextRun(text: " "))
                }
            }
            target.append(contentsOf: next)
        }

        /// Math.Round(x * 2) / 2 with banker's rounding, as .NET.
        private static func round(_ value: Double) -> Double { (value * 2).rounded(.toNearestOrEven) / 2 }

        private static func textOf(_ line: Line) -> String { line.runs.map(\.text).joined() }

        private func bodySize() -> Double {
            var keys: [Double] = []
            var weights: [Double: Int] = [:]
            for line in pages.joined() {
                let key = Self.round(line.size)
                if weights[key] == nil { keys.append(key) }
                weights[key, default: 0] += Self.textOf(line).utf16.count
            }
            // MaxBy: the first of equal maxima in insertion order.
            var best: Double?
            for key in keys where best == nil || weights[key]! > weights[best!]! { best = key }
            return best ?? 11
        }

        private static func key(_ line: Line) -> String {
            let text = textOf(line).trimmingCharacters(in: .whitespacesAndNewlines)
            return digits.stringByReplacingMatches(
                in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: "#")
        }

        private func dropRepeated() {
            if pages.count < 3 { return }
            func edge(_ line: Line, _ size: PageSize) -> Bool {
                line.y < size.height.points * 0.08 || line.y > size.height.points * 0.92
            }

            var counts: [String: Int] = [:]
            for index in pages.indices {
                var seen = Set<String>()
                for line in pages[index] where edge(line, sizes[index]) {
                    let key = Self.key(line)
                    if !key.isEmpty && seen.insert(key).inserted { counts[key, default: 0] += 1 }
                }
            }

            var dropped = false
            let minimum = (pages.count + 1) / 2
            for index in pages.indices {
                let before = pages[index].count
                pages[index].removeAll { edge($0, sizes[index]) && counts[Self.key($0), default: 0] >= minimum }
                dropped = dropped || pages[index].count != before
            }

            if dropped {
                warnings.append(ReadWarning("PDF: repeated header and footer lines were dropped when recovering the structure."))
            }
        }

        private func matchLength(_ regex: NSRegularExpression, _ text: String) -> (length: Int, value: String)? {
            let ns = text as NSString
            guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
            return (match.range.length, ns.substring(with: match.range))
        }

        private func page(_ lines: [Line], _ size: PageSize) throws -> [Block] {
            var blocks: [Block] = []
            if lines.isEmpty { return blocks }

            let textLines = lines.filter { $0.image == nil }
            if textLines.isEmpty { return lines.map { $0.image! } }

            let right = textLines.map { $0.segments.map(\.endX).max() ?? 0 }.max()!
            let left = textLines.map { $0.segments.map(\.x).min() ?? 0 }.min()!
            startsAtMargin = textLines[0].segments.isEmpty
                || (textLines[0].segments.map(\.x).min() ?? 0) - left <= textLines[0].size * 0.5
            var paragraph: [Inline] = []
            var previous: Line?
            var pitch = 0.0
            var paragraphLeft = 0.0
            var paragraphLines = 0
            var stack: [ListFrame] = []
            var item: [Inline]?
            var itemTextX = 0.0

            func flushParagraph() {
                if !paragraph.isEmpty { blocks.append(Paragraph(inlines: paragraph)) }
                paragraph = []
                previous = nil
                paragraphLines = 0
                pitch = 0
            }

            func flushItem() {
                if let current = item, !current.isEmpty, let top = stack.last {
                    top.items.append(ListItem(blocks: [Paragraph(inlines: current)]))
                }
                item = nil
            }

            /// Appends the finished list to its parent's last item (or returns it for the page when it is the outermost).
            func attach(_ built: ListBlock, to parent: ListFrame) {
                let last = parent.items.last ?? ListItem(blocks: [Paragraph(TextRun(text: ""))])
                if !parent.items.isEmpty { parent.items.removeLast() }
                parent.items.append(ListItem(blocks: last.blocks + [built]))
            }

            func flushList() throws {
                flushItem()
                // Close the stack from the inside: a nested list becomes part of its parent's last item.
                for depth in stride(from: stack.count - 1, through: 0, by: -1) {
                    let frame = stack[depth]
                    let built = try ListBlock(numberingName: frame.name, items: frame.items, nestingLevel: frame.nesting)
                    if depth == 0 { blocks.append(built) } else { attach(built, to: stack[depth - 1]) }
                }
                stack.removeAll()
            }

            func closeDeepest() throws {
                let frame = stack.removeLast()
                let built = try ListBlock(numberingName: frame.name, items: frame.items, nestingLevel: frame.nesting)
                if stack.isEmpty {
                    blocks.append(built)
                    return
                }
                attach(built, to: stack[stack.count - 1])
            }

            var index = 0
            while index < lines.count {
                defer { index += 1 }
                let line = lines[index]
                if let picture = line.image {
                    flushParagraph()
                    try flushList()
                    blocks.append(picture)
                    continue
                }

                let text = Self.textOf(line)
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }

                let x0 = line.segments.map(\.x).min() ?? 0

                // Table: consecutive lines whose cells start at the same x positions.
                let cells = Self.cells(line)
                if cells.count >= 2 {
                    var end = index + 1
                    while end < lines.count, Self.aligned(cells, Self.cells(lines[end]), line.size) { end += 1 }
                    if end - index >= 2 {
                        flushParagraph()
                        try flushList()
                        let table = try Self.table(Array(lines[index..<end]))
                        if Self.isColumns(table) {
                            // Rows of prose in aligned cells are columns of text: read one column after the other.
                            for column in 0..<table.rows[0].cells.count {
                                var joined: [Inline] = []
                                for row in table.rows {
                                    Self.joinInlines(&joined, row.cells[column].blocks.compactMap { $0 as? Paragraph }.flatMap(\.inlines))
                                }
                                blocks.append(Paragraph(inlines: joined))
                            }
                            if !warnings.contains(where: { $0.message.contains("multi-column") }) {
                                warnings.append(ReadWarning("PDF: multi-column text was read column by column; paragraph breaks inside a column are not recovered."))
                            }
                        } else {
                            blocks.append(table)
                        }
                        index = end - 1
                        continue
                    }
                }

                // Heading.
                if isHeading(line, text, right - left, !stack.isEmpty) {
                    flushParagraph()
                    try flushList()
                    blocks.append(Heading(levelOf(line), inlines: Self.trimmed(line.runs)))
                    continue
                }

                // List item.
                var marker = matchLength(Self.bullet, text)
                var kind = ListKind.bullet
                var notBullet = marker == nil
                if let found = marker {
                    let value = found.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if value == "-" || value == "–" {
                        let afterDash = text.drop(while: { $0.isWhitespace }).dropFirst().first
                        notBullet = afterDash != " "
                    }
                }
                if notBullet {
                    marker = matchLength(Self.number, text)
                    kind = .number
                }

                if let marker, x0 - left < size.width.points * 0.5 {
                    flushParagraph()
                    flushItem()
                    if let top = stack.last, abs(x0 - top.x) <= line.size * 0.5, kinds[top.name] != kind {
                        try flushList()
                    }

                    while let top = stack.last, x0 < top.x - line.size * 0.5 { try closeDeepest() }

                    if stack.isEmpty || x0 > stack[stack.count - 1].x + line.size * 0.5 {
                        if stack.count >= ListBlock.maxNestingLevel { try closeDeepest() }

                        lists += 1
                        let name = "pdf-list\(lists)"
                        kinds[name] = kind
                        numbering.append(try NumberingDefinition(
                            name: name,
                            levels: try (0..<NumberingDefinition.maxLevels).map { _ in try NumberingLevel(kind: kind) }))
                        stack.append(ListFrame(x: x0, name: name, nesting: stack.count + 1))
                    }

                    item = Self.stripMarker(line.runs, marker.length)
                    itemTextX = line.segments.count > 1 ? line.segments[1].x : x0 + line.size
                    previous = line
                    continue
                }

                if item != nil {
                    // Continuation of a list item at the hanging indent; anything else ends the list.
                    if let before = previous, before.y - line.y <= 1.6 * line.size, x0 >= itemTextX - line.size * 0.5 {
                        Self.appendLine(&item!, previous, line)
                        previous = line
                        continue
                    }

                    try flushList()
                    previous = nil
                }

                // Paragraph.
                if let last = previous {
                    let delta = last.y - line.y
                    let lastRight = last.segments.isEmpty ? right : last.segments.map(\.endX).max()!
                    var lastText = Self.textOf(last)
                    while let end = lastText.last, end.isWhitespace { lastText.removeLast() }
                    let shortEnd = lastRight < right - 4 * last.size && !lastText.isEmpty && ".!?:;".contains(lastText.last!)
                    let breakHere = abs(last.size - line.size) > 0.75
                        || delta < 0
                        || delta > 1.6 * max(last.size, line.size)
                        || (paragraphLines >= 2 && pitch > 0 && delta > pitch * 1.3)
                        || shortEnd
                        || paragraphLeft - x0 > line.size * 0.5
                    if breakHere { flushParagraph() }
                }

                if previous == nil {
                    paragraphLeft = x0
                } else if paragraphLines == 1 {
                    pitch = previous!.y - line.y
                }

                // An indented first line starts a paragraph that continues at the margin.
                if previous != nil, x0 - paragraphLeft > line.size * 0.5, paragraphLines >= 1 {
                    flushParagraph()
                    paragraphLeft = x0
                }

                Self.appendLine(&paragraph, previous, line)
                paragraphLines += 1
                previous = line
            }

            if !paragraph.isEmpty, let finalLine = previous {
                let finalRight = finalLine.segments.isEmpty ? right : finalLine.segments.map(\.endX).max()!
                var finalText = Self.textOf(finalLine)
                while let end = finalText.last, end.isWhitespace { finalText.removeLast() }
                openEnd = !(finalRight < right - 4 * finalLine.size && !finalText.isEmpty && ".!?:;".contains(finalText.last!))
            }

            lastY = textLines.map(\.y).min()!
            flushParagraph()
            try flushList()
            return blocks
        }

        private static func stripMarker(_ runs: [TextRun], _ length: Int) -> [Inline] {
            var result: [Inline] = []
            var remaining = length
            for run in runs {
                if remaining <= 0 {
                    result.append(run)
                } else if run.text.utf16.count > remaining {
                    let rest = String(run.text.utf16.dropFirst(remaining))!
                    result.append(try! TextRun(text: rest, bold: run.bold, italic: run.italic))
                    remaining = 0
                } else {
                    remaining -= run.text.utf16.count
                }
            }
            return result
        }

        private static func trimmed(_ runs: [TextRun]) -> [Inline] {
            var result: [Inline] = runs
            if let first = runs.first, first.text.hasPrefix(" ") {
                var text = first.text
                while let c = text.first, c.isWhitespace { text.removeFirst() }
                result[0] = try! TextRun(text: text, bold: first.bold, italic: first.italic)
            }
            return result
        }

        private static func appendLine(_ target: inout [Inline], _ previous: Line?, _ line: Line) {
            if let previous, !target.isEmpty {
                let previousText = textOf(previous)
                let nextText = textOf(line)
                if previousText.hasSuffix("-"), let first = nextText.first, first.isLetter || first.isNumber {
                    PdfDocumentReader.removeTrailingHyphen(&target)
                } else if !previousText.hasSuffix(" ") && !nextText.hasPrefix(" ") {
                    target.append(TextRun(text: " "))
                }
            }
            target.append(contentsOf: line.runs)
        }

        private func isHeading(_ line: Line, _ text: String, _ width: Double, _ inList: Bool) -> Bool {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.utf16.count > 120 || ".,;".contains(trimmed.last!) || inList { return false }

            let lineWidth = line.segments.isEmpty ? 0 : line.segments.map(\.endX).max()! - line.segments.map(\.x).min()!
            if line.size >= body * 1.15 { return lineWidth < width * 0.9 }

            return line.size >= body * 0.95 && line.segments.allSatisfy(\.bold) && lineWidth < width * 0.6
                && trimmed.split(separator: " ", omittingEmptySubsequences: false).count <= 12
        }

        private func levelOf(_ line: Line) -> HeadingLevel {
            if line.size < body * 1.15 { return .level4 }
            let rank = headingSizes.firstIndex(of: Self.round(line.size)) ?? -1
            return HeadingLevel(rawValue: min(max(rank + 1, 1), 3))!
        }

        struct Cell {
            var x: Double
            var end: Double
            var segments: [PdfTextSegment]
        }

        static func cells(_ line: Line) -> [Cell] {
            var cells: [Cell] = []
            let ordered = line.segments.enumerated().sorted { a, b in
                a.element.x != b.element.x ? a.element.x < b.element.x : a.offset < b.offset
            }.map(\.element)
            for segment in ordered {
                if let last = cells.last, segment.x - last.end <= 2 * line.size {
                    cells[cells.count - 1].end = max(last.end, segment.endX)
                    cells[cells.count - 1].segments.append(segment)
                } else {
                    cells.append(Cell(x: segment.x, end: segment.endX, segments: [segment]))
                }
            }
            return cells
        }

        private static func aligned(_ a: [Cell], _ b: [Cell], _ size: Double) -> Bool {
            if a.count != b.count || b.count < 2 { return false }
            for i in a.indices where abs(a[i].x - b[i].x) > size * 0.5 { return false }
            return true
        }

        private static func cellInlines(_ segments: [PdfTextSegment]) throws -> [Inline] {
            var inlines: [Inline] = []
            for (index, segment) in segments.enumerated() {
                if index > 0 && PdfDocumentReader.needsSpace(segments[index - 1], segment) {
                    inlines.append(TextRun(text: " "))
                }
                inlines.append(try TextRun(text: segment.text, bold: segment.bold, italic: segment.italic))
            }
            return inlines
        }

        private static func table(_ rows: [Line]) throws -> TableBlock {
            try TableBlock(
                rows: rows.map { line in
                    try TableRow(cells: cells(line).map { cell in
                        try TableCell(blocks: [Paragraph(inlines: cellInlines(cell.segments))])
                    })
                },
                border: try ParagraphBorder())
        }
    }
}
