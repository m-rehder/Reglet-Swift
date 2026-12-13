import Foundation
import RegletCore

/// The block phase of CommonMark 0.31.2 (the algorithm of its appendix, as commonmark.js implements it) with the GFM
/// table extension: lines go into the open containers, the rest starts new blocks; inline content is parsed after.
final class MarkdownBlockParser {
    private static let codeIndent = 4

    let arena = MarkdownArena()
    private let references = MarkdownInlineParser.References()
    private let isCancelled: () -> Bool
    private var document: MarkdownNode
    private var tip: MarkdownNode
    private var oldTip: MarkdownNode
    private var lastMatchedContainer: MarkdownNode
    private var line: Utf16 = []
    private var lineNumber = 0
    /// The cells of all tables of the document so far.
    private var tableCells = 0
    private var offset = 0
    private var column = 0
    private var nextNonspace = 0
    private var nextNonspaceColumn = 0
    private var indent = 0
    private var indented = false
    private var blank = false
    private var partiallyConsumedTab = false
    private var allClosed = true
    private var blocks = 0

    private init(_ isCancelled: @escaping () -> Bool) {
        self.isCancelled = isCancelled
        document = arena.make(.document)
        tip = document
        oldTip = document
        lastMatchedContainer = document
    }

    /// Parses Markdown into a tree of blocks with their inlines; `autolinks` adds GFM's extended autolinks. The
    /// returned parser owns the nodes (`arena`), the tree starts at `document`.
    static func parse(_ markdown: Utf16, autolinks: Bool, isCancelled: @escaping () -> Bool = { false }) throws -> (root: MarkdownNode, owner: MarkdownBlockParser) {
        let parser = MarkdownBlockParser(isCancelled)
        try parser.run(markdown, autolinks)
        return (parser.document, parser)
    }

    private func run(_ markdown: Utf16, _ autolinks: Bool) throws {
        document.startLine = 1
        var lines: [ArraySlice<UInt16>] = []
        var start = 0, i = 0
        while i < markdown.count {
            let c = markdown[i]
            if c == 10 || c == 13 {
                lines.append(markdown[start..<i])
                i += c == 13 && i + 1 < markdown.count && markdown[i + 1] == 10 ? 2 : 1
                start = i
            } else {
                i += 1
            }
        }
        // A last line without a line break counts; the empty rest after a final break does not.
        if start < markdown.count || markdown.isEmpty { lines.append(markdown[start...]) }
        let count = lines.count
        for (index, text) in lines.enumerated() {
            if index & 1023 == 0, isCancelled() { throw RegletError.write("The read operation was cancelled.") }
            try incorporateLine(text)
        }
        while tip !== document { try finalize(tip, count) }
        try finalize(document, count)
        try MarkdownInlineParser(references, autolinks: autolinks, arena: arena, isCancelled: isCancelled).processBlocks(document)
    }

    private func peek(_ position: Int) -> Int { position < line.count ? Int(line[position]) : -1 }

    private var rest: ArraySlice<UInt16> { line[nextNonspace...] }

    private func incorporateLine(_ text: ArraySlice<UInt16>) throws {
        var container = document
        oldTip = tip
        offset = 0
        column = 0
        blank = false
        partiallyConsumedTab = false
        lineNumber += 1
        line = text.map { $0 == 0 ? 0xFFFD : $0 }

        // 1. The open containers this line continues.
        var allMatched = true
        while let last = container.lastChild, last.open {
            container = last
            findNextNonspace()
            switch try `continue`(container) {
            case 0: break
            case 1: allMatched = false
            default: return
            }
            if !allMatched {
                container = container.parent!
                break
            }
        }
        allClosed = container === oldTip
        lastMatchedContainer = container

        // 2. New block starts, unless the matched block is a leaf that takes lines.
        var matchedLeaf = container.kind != .paragraph && container.kind != .table && Self.acceptsLines(container.kind)
        while !matchedLeaf {
            findNextNonspace()
            if !indented && !Self.maybeSpecial(peek(nextNonspace)) {
                advanceNextNonspace()
                break
            }
            let result = try tryStarts(container)
            if result == 0 {
                advanceNextNonspace()
                break
            }
            container = tip
            if result == 2 { matchedLeaf = true }
        }

        // 3. The rest of the line is text: a lazy paragraph continuation, a line of the open leaf, or a new paragraph.
        if !allClosed && !blank && tip.kind == .paragraph {
            try addLine()
        } else {
            try closeUnmatchedBlocks()
            if Self.acceptsLines(container.kind) {
                try addLine()
                if container.kind == .htmlBlock, (1...5).contains(container.htmlBlockType),
                   Self.htmlBlockCloses(container.htmlBlockType, Array(line[offset...])) {
                    try finalize(container, lineNumber)
                }
            } else if offset < line.count && !blank {
                _ = try addChild(.paragraph)
                advanceNextNonspace()
                try addLine()
            }
        }
    }

    private static func maybeSpecial(_ c: Int) -> Bool {
        guard c >= 0 else { return false }
        return Array("#`~*+_=<>|:-".utf16).contains(UInt16(c)) || (c >= 48 && c <= 57)
    }

    private static func acceptsLines(_ kind: MarkdownKind) -> Bool {
        kind == .paragraph || kind == .codeBlock || kind == .htmlBlock || kind == .table
    }

    private static func canContain(_ parent: MarkdownKind, _ child: MarkdownKind) -> Bool {
        switch parent {
        case .document, .blockQuote, .item: return child != .item
        case .list: return child == .item
        default: return false
        }
    }

    /// 0: the line continues the block; 1: it does not; 2: the line is used up (a closing code fence).
    private func `continue`(_ container: MarkdownNode) throws -> Int {
        switch container.kind {
        case .blockQuote:
            if !indented && peek(nextNonspace) == 62 {
                advanceNextNonspace()
                advanceOffset(1, false)
                if MarkdownSyntax.isSpaceOrTab(peek(offset)) { advanceOffset(1, true) }
                return 0
            }
            return 1
        case .item:
            let data = container.listData!
            if blank {
                if container.firstChild == nil { return 1 }
                advanceNextNonspace()
            } else if indent >= data.markerOffset + data.padding {
                advanceOffset(data.markerOffset + data.padding, true)
            } else {
                return 1
            }
            return 0
        case .heading, .thematicBreak:
            return 1
        case .codeBlock:
            if container.fenced {
                if indent <= 3, peek(nextNonspace) == Int(container.fenceChar), let fence = Self.closingFence(rest), fence >= container.fenceLength {
                    try finalize(container, lineNumber)
                    return 2
                }
                var i = container.fenceOffset
                while i > 0 && MarkdownSyntax.isSpaceOrTab(peek(offset)) {
                    advanceOffset(1, true)
                    i -= 1
                }
            } else if indent >= Self.codeIndent {
                advanceOffset(Self.codeIndent, true)
            } else if blank {
                advanceNextNonspace()
            } else {
                return 1
            }
            return 0
        case .htmlBlock:
            return blank && (container.htmlBlockType == 6 || container.htmlBlockType == 7) ? 1 : 0
        case .paragraph, .table:
            return blank ? 1 : 0
        default:
            return 0
        }
    }

    /// 0: no block starts here; 1: a container started; 2: a leaf started.
    private func tryStarts(_ container: MarkdownNode) throws -> Int {
        blocks += 1
        if blocks > ResourceLimits.default.maxBlocks {
            throw RegletError.validation("The Markdown document has too many blocks.")
        }
        let next = peek(nextNonspace)
        if !indented {
            // Block quote.
            if next == 62 {
                advanceNextNonspace()
                advanceOffset(1, false)
                if MarkdownSyntax.isSpaceOrTab(peek(offset)) { advanceOffset(1, true) }
                try closeUnmatchedBlocks()
                _ = try addChild(.blockQuote)
                return 1
            }

            // ATX heading.
            if next == 35, let atx = Self.atxHeading(rest) {
                advanceNextNonspace()
                advanceOffset(atx.length, false)
                try closeUnmatchedBlocks()
                let heading = try addChild(.heading)
                heading.level = atx.level
                heading.content = Self.atxContent(line[offset...])
                advanceOffset(line.count - offset, false)
                return 2
            }

            // Fenced code block.
            if next == 96 || next == 126, let fence = Self.codeFence(rest) {
                try closeUnmatchedBlocks()
                let code = try addChild(.codeBlock)
                code.fenced = true
                code.fenceLength = fence
                code.fenceChar = UInt16(next)
                code.fenceOffset = indent
                advanceNextNonspace()
                advanceOffset(fence, false)
                return 2
            }

            // HTML block.
            if next == 60 {
                let text = Array(rest)
                for type in 1...7 where Self.htmlBlockOpens(type, text)
                    && (type < 7 || (container.kind != .paragraph && !(!allClosed && !blank && tip.kind == .paragraph))) {
                    try closeUnmatchedBlocks()
                    let html = try addChild(.htmlBlock)
                    html.htmlBlockType = type
                    return 2
                }
            }

            // GFM table: a delimiter row under a paragraph line with as many cells.
            if container.kind == .paragraph, next == 124 || next == 58 || next == 45, Self.isDelimiterRow(rest), try startTable(container) {
                return 2
            }

            // Setext heading.
            if container.kind == .paragraph, next == 61 || next == 45, Self.isSetextLine(rest) {
                try closeUnmatchedBlocks()
                removeReferenceDefinitions(container)
                if !container.content.isEmpty {
                    let heading = arena.make(.heading)
                    heading.level = next == 61 ? 1 : 2
                    heading.startLine = container.startLine
                    heading.content = container.content
                    container.insertAfter(heading)
                    container.unlink()
                    tip = heading
                    advanceOffset(line.count - offset, false)
                    return 2
                }
            }

            // Thematic break.
            if next == 42 || next == 95 || next == 45, Self.isThematicBreak(rest) {
                try closeUnmatchedBlocks()
                _ = try addChild(.thematicBreak)
                advanceOffset(line.count - offset, false)
                return 2
            }
        }

        // List item.
        if !indented || container.kind == .list, let data = parseListMarker(container) {
            try closeUnmatchedBlocks()
            if tip.kind != .list || !tip.listData!.matches(data) {
                let list = try addChild(.list)
                list.listData = data
            }
            let item = try addChild(.item)
            item.listData = data
            return 1
        }

        // Indented code block.
        if indented && tip.kind != .paragraph && !blank {
            advanceOffset(Self.codeIndent, true)
            try closeUnmatchedBlocks()
            _ = try addChild(.codeBlock)
            return 2
        }
        blocks -= 1
        return 0
    }

    // MARK: - Line patterns

    private static func count(_ text: ArraySlice<UInt16>, _ c: UInt16) -> Int {
        var n = 0
        while text.startIndex + n < text.endIndex, text[text.startIndex + n] == c { n += 1 }
        return n
    }

    private static func onlySpacesAndTabs(_ text: ArraySlice<UInt16>) -> Bool { text.allSatisfy { $0 == 32 || $0 == 9 } }

    /// `^#{1,6}(?:[ \t]+|$)`: the level and the length of the opening sequence with its spaces.
    private static func atxHeading(_ text: ArraySlice<UInt16>) -> (level: Int, length: Int)? {
        let level = count(text, 35)
        guard level >= 1, level <= 6 else { return nil }
        var i = text.startIndex + level
        if i == text.endIndex { return (level, level) }
        guard text[i] == 32 || text[i] == 9 else { return nil }
        while i < text.endIndex, text[i] == 32 || text[i] == 9 { i += 1 }
        return (level, i - text.startIndex)
    }

    /// The heading text without a closing sequence of #.
    private static func atxContent(_ text: ArraySlice<UInt16>) -> Utf16 {
        // ^[ \t]*#+[ \t]*$: only a closing sequence.
        let trimmed = MarkdownSyntax.trim(text, MarkdownSyntax.spaceTab)
        if !trimmed.isEmpty && trimmed.allSatisfy({ $0 == 35 }) { return [] }
        var end = text.endIndex
        while end > text.startIndex, text[end - 1] == 32 || text[end - 1] == 9 { end -= 1 }
        var hashes = end
        while hashes > text.startIndex, text[hashes - 1] == 35 { hashes -= 1 }
        guard hashes < end, hashes > text.startIndex, text[hashes - 1] == 32 || text[hashes - 1] == 9 else { return Array(text) }
        var start = hashes
        while start > text.startIndex, text[start - 1] == 32 || text[start - 1] == 9 { start -= 1 }
        return Array(text[text.startIndex..<start])
    }

    /// `^`{3,}(?!.*`)|^~{3,}`: the fence length.
    private static func codeFence(_ text: ArraySlice<UInt16>) -> Int? {
        guard let first = text.first, first == 96 || first == 126 else { return nil }
        let length = count(text, first)
        guard length >= 3 else { return nil }
        if first == 96, text[(text.startIndex + length)...].contains(96) { return nil }
        return length
    }

    /// `^(?:`{3,}|~{3,})(?=[ \t]*$)`: the length of a closing fence.
    private static func closingFence(_ text: ArraySlice<UInt16>) -> Int? {
        guard let first = text.first, first == 96 || first == 126 else { return nil }
        let length = count(text, first)
        guard length >= 3, onlySpacesAndTabs(text[(text.startIndex + length)...]) else { return nil }
        return length
    }

    private static func isSetextLine(_ text: ArraySlice<UInt16>) -> Bool {
        guard let first = text.first, first == 61 || first == 45 else { return false }
        return onlySpacesAndTabs(text[(text.startIndex + count(text, first))...])
    }

    private static func isThematicBreak(_ text: ArraySlice<UInt16>) -> Bool {
        guard let first = text.first, first == 42 || first == 95 || first == 45 else { return false }
        var marks = 0
        for c in text {
            if c == first { marks += 1 } else if c != 32 && c != 9 { return false }
        }
        return marks >= 3
    }

    /// `^\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$`
    private static func isDelimiterRow(_ text: ArraySlice<UInt16>) -> Bool {
        let t = Array(MarkdownSyntax.trim(text, MarkdownSyntax.spaceTab))
        var cells = MarkdownSyntax.s(t).components(separatedBy: "|")
        if t.first == 124 { cells.removeFirst() }
        if t.last == 124, !cells.isEmpty { cells.removeLast() }
        guard !cells.isEmpty else { return false }
        for cell in cells {
            var c = Array(MarkdownSyntax.trim(MarkdownSyntax.u(cell)[...], MarkdownSyntax.spaceTab))
            if c.first == 58 { c.removeFirst() }
            if c.last == 58 { c.removeLast() }
            guard !c.isEmpty, c.allSatisfy({ $0 == 45 }) else { return false }
        }
        return true
    }

    private static let type1 = ["script", "pre", "textarea", "style"]
    private static let type6: Set<String> = [
        "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col", "colgroup", "dd",
        "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame", "frameset",
        "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link", "main", "menu",
        "menuitem", "nav", "noframes", "ol", "optgroup", "option", "p", "param", "search", "section", "summary", "table", "tbody",
        "td", "tfoot", "th", "thead", "title", "tr", "track", "ul",
    ]

    private static func htmlBlockOpens(_ type: Int, _ text: Utf16) -> Bool {
        switch type {
        case 1:
            for name in type1 where MarkdownSyntax.startsWith(text, 0, "<" + name, ignoreCase: true) {
                let after = 1 + name.count
                if after == text.count || text[after] == 62 || MarkdownSyntax.isCharWhitespace(text[after]) { return true }
            }
            return false
        case 2: return MarkdownSyntax.startsWith(text, 0, "<!--")
        case 3: return MarkdownSyntax.startsWith(text, 0, "<?")
        case 4: return text.count > 2 && text[1] == 33 && MarkdownSyntax.isAsciiLetter(text[2])
        case 5: return MarkdownSyntax.startsWith(text, 0, "<![CDATA[")
        case 6:
            var p = 1
            if p < text.count, text[p] == 47 { p += 1 }
            let start = p
            while p < text.count, MarkdownSyntax.isAsciiLetterOrDigit(text[p]) { p += 1 }
            guard p > start, type6.contains(MarkdownSyntax.s(text[start..<p]).lowercased()) else { return false }
            if p == text.count || MarkdownSyntax.isCharWhitespace(text[p]) || text[p] == 62 { return true }
            return text[p] == 47 && p + 1 < text.count && text[p + 1] == 62
        default:
            guard let end = MarkdownSyntax.openTag(text, 0) ?? MarkdownSyntax.closeTag(text, 0) else { return false }
            return text[end...].allSatisfy(MarkdownSyntax.isCharWhitespace)
        }
    }

    private static func htmlBlockCloses(_ type: Int, _ text: Utf16) -> Bool {
        switch type {
        case 1: return type1.contains { MarkdownSyntax.find(MarkdownSyntax.u("</" + $0 + ">"), in: text, from: 0, ignoreCase: true) != nil }
        case 2: return MarkdownSyntax.find(MarkdownSyntax.u("-->"), in: text, from: 0) != nil
        case 3: return MarkdownSyntax.find(MarkdownSyntax.u("?>"), in: text, from: 0) != nil
        case 4: return text.contains(62)
        default: return MarkdownSyntax.find(MarkdownSyntax.u("]]>"), in: text, from: 0) != nil
        }
    }

    // MARK: - Tables

    private func startTable(_ paragraph: MarkdownNode) throws -> Bool {
        // Only the paragraph's last line is the header: it is read from the end, not by splitting (or copying) the whole
        // paragraph for every line that looks like a delimiter row (which was quadratic).
        let content = paragraph.content
        var end = content.count
        while end > 0, content[end - 1] == 10 { end -= 1 }
        var start = end
        while start > 0, content[start - 1] != 10 { start -= 1 }
        let header = content[start..<end]
        let delimiter = rest
        let alignments: [MarkdownAlignment] = MarkdownTable.splitCells(delimiter).map { cell in
            let trimmed = MarkdownSyntax.trim(cell[...], MarkdownSyntax.spaceTab)
            switch (trimmed.first == 58, trimmed.last == 58) {
            case (true, true): return .center
            case (true, false): return .left
            case (false, true): return .right
            default: return .none
            }
        }
        if MarkdownTable.splitCells(header).count != alignments.count || (!header.contains(124) && !delimiter.contains(124)) {
            return false
        }
        try closeUnmatchedBlocks()

        // The lines above the header stay a paragraph (after its reference definitions are taken out).
        paragraph.content.removeSubrange(start...)
        removeReferenceDefinitions(paragraph)
        let table = arena.make(.table)
        table.startLine = lineNumber - 1
        table.alignments = alignments
        table.content = Array(header) + [10]
        paragraph.insertAfter(table)
        if MarkdownSyntax.trim(paragraph.content[...], MarkdownSyntax.spaceTabNewline).isEmpty {
            paragraph.unlink()
        } else {
            paragraph.open = false
            paragraph.endLine = lineNumber - 2
        }
        tip = table
        advanceOffset(line.count - offset, false)
        return true
    }

    // MARK: - Lists

    private func parseListMarker(_ container: MarkdownNode) -> MarkdownListData? {
        if indent >= Self.codeIndent { return nil }
        let text = rest
        let markerOffset = indent
        let data = MarkdownListData()
        let length: Int
        if let first = text.first, first == 42 || first == 43 || first == 45 {
            data.marker = first
            length = 1
        } else {
            var digits = 0
            while digits < 10, text.startIndex + digits < text.endIndex, MarkdownSyntax.isAsciiDigit(text[text.startIndex + digits]) { digits += 1 }
            guard digits >= 1, digits <= 9, text.startIndex + digits < text.endIndex else { return nil }
            let delimiter = text[text.startIndex + digits]
            guard delimiter == 46 || delimiter == 41 else { return nil }
            let number = MarkdownSyntax.s(text[text.startIndex..<(text.startIndex + digits)])
            if container.kind == .paragraph && number != "1" { return nil }
            data.ordered = true
            data.marker = delimiter
            data.start = Int(number) ?? 1
            length = digits + 1
        }

        let after = peek(nextNonspace + length)
        guard after == -1 || after == 9 || after == 32 else { return nil }

        // An empty list item cannot interrupt a paragraph.
        if container.kind == .paragraph && onlyBlank(from: nextNonspace + length) { return nil }

        advanceNextNonspace()
        advanceOffset(length, true)
        let spacesStartColumn = column
        let spacesStartOffset = offset
        repeat {
            advanceOffset(1, true)
        } while column - spacesStartColumn < 5 && MarkdownSyntax.isSpaceOrTab(peek(offset))

        let blankItem = peek(offset) == -1
        let spacesAfterMarker = column - spacesStartColumn
        if spacesAfterMarker >= 5 || spacesAfterMarker < 1 || blankItem {
            data.padding = length + 1
            column = spacesStartColumn
            offset = spacesStartOffset
            if MarkdownSyntax.isSpaceOrTab(peek(offset)) { advanceOffset(1, true) }
        } else {
            data.padding = length + spacesAfterMarker
        }
        data.markerOffset = markerOffset
        return data
    }

    private func onlyBlank(from position: Int) -> Bool {
        position >= line.count || Self.onlySpacesAndTabs(line[position...])
    }

    // MARK: - Columns and offsets

    private func findNextNonspace() {
        var i = offset
        var columns = column
        while i < line.count {
            let c = line[i]
            if c == 32 {
                i += 1
                columns += 1
            } else if c == 9 {
                i += 1
                columns += 4 - columns % 4
            } else {
                break
            }
        }
        blank = i >= line.count
        nextNonspace = i
        nextNonspaceColumn = columns
        indent = nextNonspaceColumn - column
        indented = indent >= Self.codeIndent
    }

    private func advanceNextNonspace() {
        offset = nextNonspace
        column = nextNonspaceColumn
        partiallyConsumedTab = false
    }

    private func advanceOffset(_ count: Int, _ columns: Bool) {
        var count = count
        while count > 0 && offset < line.count {
            if line[offset] == 9 {
                let charsToTab = 4 - column % 4
                if columns {
                    partiallyConsumedTab = charsToTab > count
                    let advance = min(charsToTab, count)
                    column += advance
                    offset += partiallyConsumedTab ? 0 : 1
                    count -= advance
                } else {
                    partiallyConsumedTab = false
                    column += charsToTab
                    offset += 1
                    count -= 1
                }
            } else {
                partiallyConsumedTab = false
                offset += 1
                column += 1
                count -= 1
            }
        }
    }

    private func addLine() throws {
        if partiallyConsumedTab {
            offset += 1
            tip.content += Utf16(repeating: 32, count: 4 - column % 4)
        }
        if tip.content.count + line.count - offset > ReaderGuard.maxTextLength {
            throw RegletError.validation("The Markdown document has a block that is too long.")
        }
        if offset < line.count { tip.content += line[offset...] }
        tip.content.append(10)
    }

    private func addChild(_ kind: MarkdownKind) throws -> MarkdownNode {
        while !Self.canContain(tip.kind, kind) { try finalize(tip, lineNumber - 1) }
        var depth = 0
        var node: MarkdownNode? = tip
        while let current = node {
            depth += 1
            node = current.parent
        }
        if depth > ResourceLimits.default.maxNestingDepth {
            throw RegletError.validation("The Markdown document nests too deeply.")
        }
        let block = arena.make(kind)
        block.startLine = lineNumber
        tip.appendChild(block)
        tip = block
        return block
    }

    private func closeUnmatchedBlocks() throws {
        if allClosed { return }
        while oldTip !== lastMatchedContainer {
            let parent = oldTip.parent!
            try finalize(oldTip, lineNumber - 1)
            oldTip = parent
        }
        allClosed = true
    }

    private func finalize(_ block: MarkdownNode, _ lineNumber: Int) throws {
        let above = block.parent
        block.open = false
        block.endLine = lineNumber
        switch block.kind {
        case .paragraph:
            if removeReferenceDefinitions(block), MarkdownSyntax.trim(block.content[...], MarkdownSyntax.spaceTabNewline).isEmpty {
                block.unlink()
            }
        case .codeBlock:
            Self.finalizeCode(block)
        case .htmlBlock:
            // (\n *)+$
            var content = block.content
            var end = content.count
            while true {
                var p = end
                while p > 0, content[p - 1] == 32 { p -= 1 }
                if p > 0, content[p - 1] == 10 { end = p - 1 } else { break }
            }
            content.removeLast(content.count - end)
            block.literal = content
        case .item:
            block.endLine = block.lastChild?.endLine ?? block.startLine
        case .list:
            block.endLine = block.lastChild?.endLine ?? block.startLine
            block.listData!.tight = Self.isTight(block)
        case .table:
            try MarkdownTable.build(block, arena, &tableCells)
        default:
            break
        }
        tip = above ?? document
    }

    private static func finalizeCode(_ block: MarkdownNode) {
        let content = block.content
        if block.fenced {
            let newline = content.firstIndex(of: 10)
            let first = newline.map { content[..<$0] } ?? content[...]
            block.info = MarkdownInlineParser.unescape(MarkdownSyntax.trim(first, MarkdownSyntax.spaceTabNewline))
            block.literal = newline.map { Array(content[($0 + 1)...]) } ?? []
            return
        }
        var lines = content.split(separator: 10, omittingEmptySubsequences: false)
        while let last = lines.last, onlySpacesAndTabs(last) { lines.removeLast() }
        block.literal = Array(lines.joined(separator: [10])) + [10]
        block.endLine = block.startLine + lines.count - 1
    }

    private static func isTight(_ list: MarkdownNode) -> Bool {
        var item = list.firstChild
        while let current = item {
            if current.next != nil && endsWithBlankLine(current) { return false }
            var child = current.firstChild
            while let inner = child {
                if inner.next != nil && endsWithBlankLine(inner) { return false }
                child = inner.next
            }
            item = current.next
        }
        return true
    }

    private static func endsWithBlankLine(_ block: MarkdownNode) -> Bool {
        guard let next = block.next else { return false }
        return block.endLine != next.startLine - 1
    }

    /// Takes the link reference definitions off the start of a paragraph; true when there were any.
    @discardableResult
    private func removeReferenceDefinitions(_ paragraph: MarkdownNode) -> Bool {
        // Parsed from a position: cutting the text after each definition would copy it once per definition.
        let content = paragraph.content
        var position = 0
        while position < content.count && content[position] == 91 {
            let length = MarkdownInlineParser.parseReference(content, position, references)
            if length == 0 { break }
            position += length
        }
        if position > 0 { paragraph.content = Array(content[position...]) }
        return position > 0
    }
}
