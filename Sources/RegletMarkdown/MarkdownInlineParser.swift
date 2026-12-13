import Foundation
import RegletCore

/// The inline phase of CommonMark 0.31.2 with the delimiter-stack algorithm of its appendix, plus GFM strikethrough
/// (`~`, `~~`) and extended autolinks (`www.`, `http://`, `https://`, e-mail addresses).
final class MarkdownInlineParser {
    /// The link reference definitions of a document, shared by reference so parsing one does not copy the map.
    final class References {
        var map: [Utf16: (destination: Utf16, title: Utf16)] = [:]
    }

    private final class Delimiter {
        let character: UInt16
        var count: Int
        let originalCount: Int
        let node: MarkdownNode
        var previous: Delimiter?
        weak var next: Delimiter?
        let canOpen: Bool
        let canClose: Bool

        init(_ character: UInt16, _ count: Int, _ node: MarkdownNode, _ previous: Delimiter?, _ canOpen: Bool, _ canClose: Bool) {
            self.character = character
            self.count = count
            self.originalCount = count
            self.node = node
            self.previous = previous
            self.canOpen = canOpen
            self.canClose = canClose
        }
    }

    private final class Bracket {
        let node: MarkdownNode
        var previous: Bracket?
        let previousDelimiter: Delimiter?
        let index: Int
        let image: Bool
        let sequence: Int
        var bracketAfter = false

        init(_ node: MarkdownNode, _ previous: Bracket?, _ previousDelimiter: Delimiter?, _ index: Int, _ image: Bool, _ sequence: Int) {
            self.node = node
            self.previous = previous
            self.previousDelimiter = previousDelimiter
            self.index = index
            self.image = image
            self.sequence = sequence
        }
    }

    private let references: References
    private let autolinks: Bool
    private let arena: MarkdownArena
    private let isCancelled: () -> Bool
    private var subject: Utf16 = []
    private var position = 0
    private var delimiters: Delimiter?
    private var brackets: Bracket?
    private var noTicksAfter: [Int: Int] = [:]
    private var memo = MarkdownSyntax.TerminatorMemo()
    private var bracketSequence = 0
    // After a link every link opener before it is inactive (no links in links): one number marks them all, so
    // deactivating does not walk the bracket stack, which was quadratic for many [ before many links.
    private var inactiveUpTo = -1

    init(_ references: References, autolinks: Bool, arena: MarkdownArena, isCancelled: @escaping () -> Bool) {
        self.references = references
        self.autolinks = autolinks
        self.arena = arena
        self.isCancelled = isCancelled
    }

    deinit {
        clearStacks()
    }

    /// The delimiter and bracket stacks link backwards strongly: they are freed from the top without recursion.
    private func clearStacks() {
        var delimiter = delimiters
        delimiters = nil
        while let current = delimiter {
            delimiter = current.previous
            current.previous = nil
        }
        var bracket = brackets
        brackets = nil
        while let current = bracket {
            bracket = current.previous
            current.previous = nil
        }
    }

    /// Parses the inline content of every paragraph, heading and table cell below `root`.
    func processBlocks(_ root: MarkdownNode) throws {
        var stack = [root]
        while let node = stack.popLast() {
            if isCancelled() { throw RegletError.write("The read operation was cancelled.") }
            if node.kind == .paragraph || node.kind == .heading || node.kind == .tableCell {
                try parse(node)
                continue
            }
            var child = node.lastChild
            while let current = child {
                stack.append(current)
                child = current.previous
            }
        }
    }

    private func parse(_ block: MarkdownNode) throws {
        subject = Array(MarkdownSyntax.trim(block.content[...], MarkdownSyntax.spaceTabNewline))
        block.content = []
        position = 0
        clearStacks()
        noTicksAfter = [:]
        memo = MarkdownSyntax.TerminatorMemo()
        inactiveUpTo = -1

        // A task list item is decided on the source: an escaped \[x\] is not one, which the merged text cannot tell.
        block.task = block.kind == .paragraph && block.parent?.kind == .item && block.parent?.firstChild === block
            && subject.count >= 4 && subject[0] == 91 && (subject[1] == 32 || subject[1] == 120 || subject[1] == 88)
            && subject[2] == 93 && (subject[3] == 32 || subject[3] == 9)
        while parseInline(block) {}
        processEmphasis(nil)
        clearStacks()
        if autolinks { try MarkdownAutolinks.apply(block, arena) }
    }

    private func clearDelimiters(_ bottom: Delimiter?) {
        while let top = delimiters, top !== bottom { removeDelimiter(top) }
    }

    private func peek() -> Int { position < subject.count ? Int(subject[position]) : -1 }

    private func text(_ literal: Utf16) -> MarkdownNode { arena.text(literal) }

    private func text(_ literal: ArraySlice<UInt16>) -> MarkdownNode { arena.text(Array(literal)) }

    private func parseInline(_ block: MarkdownNode) -> Bool {
        let c = peek()
        if c == -1 { return false }
        let handled: Bool
        switch c {
        case 10: handled = parseNewline(block)
        case 92: handled = parseBackslash(block)
        case 96: handled = parseBackticks(block)
        case 42, 95, 126: handled = handleDelimiter(UInt16(c), block)
        case 91: handled = parseOpenBracket(block)
        case 33: handled = parseBang(block)
        case 93: handled = parseCloseBracket(block)
        case 60: handled = parseAutolink(block) || parseHtmlTag(block)
        case 38: handled = parseEntity(block)
        default: handled = parseString(block)
        }
        if !handled {
            position += 1
            block.appendChild(text([UInt16(c)]))
        }
        return true
    }

    private func parseNewline(_ block: MarkdownNode) -> Bool {
        position += 1
        if let last = block.lastChild, last.kind == .text, last.literal.last == 32 {
            let hard = last.literal.count >= 2 && last.literal[last.literal.count - 2] == 32
            while last.literal.last == 32 { last.literal.removeLast() }
            block.appendChild(arena.make(hard ? .lineBreak : .softBreak))
        } else {
            block.appendChild(arena.make(.softBreak))
        }
        while peek() == 32 { position += 1 }
        return true
    }

    private func parseBackslash(_ block: MarkdownNode) -> Bool {
        position += 1
        if peek() == 10 {
            position += 1
            block.appendChild(arena.make(.lineBreak))
        } else if position < subject.count, MarkdownSyntax.isEscapable(subject[position]) {
            let escaped = text([subject[position]])
            escaped.escaped = true
            block.appendChild(escaped)
            position += 1
        } else {
            block.appendChild(text([92]))
        }
        return true
    }

    private func parseBackticks(_ block: MarkdownNode) -> Bool {
        let start = position
        while peek() == 96 { position += 1 }
        let ticks = position - start
        let afterOpen = position

        // A run of this length was not found after an earlier position: no need to search again (linear time).
        if noTicksAfter[ticks].map({ afterOpen < $0 }) ?? true {
            var i = afterOpen
            while i < subject.count {
                if subject[i] != 96 {
                    i += 1
                    continue
                }
                let runStart = i
                while i < subject.count, subject[i] == 96 { i += 1 }
                if i - runStart == ticks {
                    var contents = subject[afterOpen..<runStart].map { $0 == 10 ? 32 : $0 }
                    // One space comes off each end when both ends have one and the span is not only spaces.
                    if contents.count > 2, contents.first == 32, contents.last == 32, contents.contains(where: { $0 != 32 }) {
                        contents = Array(contents[1..<(contents.count - 1)])
                    }
                    let code = arena.make(.code)
                    code.literal = contents
                    block.appendChild(code)
                    position = i
                    return true
                }
            }
            noTicksAfter[ticks] = afterOpen
        }
        position = afterOpen
        block.appendChild(text(Utf16(repeating: 96, count: ticks)))
        return true
    }

    private func handleDelimiter(_ c: UInt16, _ block: MarkdownNode) -> Bool {
        let start = position
        while peek() == Int(c) { position += 1 }
        let count = position - start
        let before = start - 1, after = position
        let afterWhitespace = MarkdownSyntax.isWhitespace(subject, after)
        let afterPunctuation = MarkdownSyntax.isPunctuation(subject, after)
        let beforeWhitespace = MarkdownSyntax.isWhitespace(subject, before)
        let beforePunctuation = MarkdownSyntax.isPunctuation(subject, before)
        let leftFlanking = !afterWhitespace && (!afterPunctuation || beforeWhitespace || beforePunctuation)
        let rightFlanking = !beforeWhitespace && (!beforePunctuation || afterWhitespace || afterPunctuation)
        let canOpen: Bool, canClose: Bool
        if c == 95 {
            canOpen = leftFlanking && (!rightFlanking || beforePunctuation)
            canClose = rightFlanking && (!leftFlanking || afterPunctuation)
        } else {
            canOpen = leftFlanking
            canClose = rightFlanking
        }
        let node = text(subject[start..<position])
        block.appendChild(node)

        // GFM strikethrough takes one or two tildes; a longer run is text.
        if c == 126 && count > 2 { return true }
        let delimiter = Delimiter(c, count, node, delimiters, canOpen, canClose)
        delimiters?.next = delimiter
        delimiters = delimiter
        return true
    }

    private func removeDelimiter(_ delimiter: Delimiter) {
        delimiter.previous?.next = delimiter.next
        if let next = delimiter.next {
            next.previous = delimiter.previous
        } else {
            delimiters = delimiter.previous
        }
        delimiter.previous = nil
    }

    private func processEmphasis(_ stackBottom: Delimiter?) {
        var openersBottom = [Delimiter?](repeating: stackBottom, count: 16)
        var closer = delimiters
        while let current = closer, current.previous !== stackBottom { closer = current.previous }

        while let current = closer {
            if !current.canClose {
                closer = current.next
                continue
            }
            let index: Int
            switch current.character {
            case 95: index = (current.canOpen ? 3 : 0) + current.originalCount % 3
            case 42: index = 6 + (current.canOpen ? 3 : 0) + current.originalCount % 3
            default: index = 12 + min(current.originalCount, 2)
            }
            var opener = current.previous
            var found = false
            while let candidate = opener, candidate !== stackBottom, candidate !== openersBottom[index] {
                if candidate.character == current.character && candidate.canOpen {
                    if current.character == 126 {
                        if candidate.count == current.count {
                            found = true
                            break
                        }
                    } else {
                        let oddMatch = (current.canOpen || candidate.canClose) && current.originalCount % 3 != 0
                            && (candidate.originalCount + current.originalCount) % 3 == 0
                        if !oddMatch {
                            found = true
                            break
                        }
                    }
                }
                opener = candidate.previous
            }

            if found, let opener {
                let used = current.character == 126 ? current.count : current.count >= 2 && opener.count >= 2 ? 2 : 1
                let openerNode = opener.node, closerNode = current.node
                opener.count -= used
                current.count -= used
                openerNode.literal.removeLast(used)
                closerNode.literal.removeLast(used)
                let emphasis = arena.make(current.character == 126 ? .strikethrough : used == 1 ? .emphasis : .strong)
                var node = openerNode.next
                while let inner = node, inner !== closerNode {
                    node = inner.next
                    emphasis.appendChild(inner)
                }
                openerNode.insertAfter(emphasis)
                if opener.next !== current {
                    // The delimiters between opener and closer are done; drop their back links from the top.
                    var between = current.previous
                    while let d = between, d !== opener {
                        between = d.previous
                        d.previous = nil
                    }
                    opener.next = current
                    current.previous = opener
                }
                if opener.count == 0 {
                    openerNode.unlink()
                    removeDelimiter(opener)
                }
                if current.count == 0 {
                    closerNode.unlink()
                    let next = current.next
                    removeDelimiter(current)
                    closer = next
                }
            } else {
                closer = current.next
                openersBottom[index] = current.previous
                if !current.canOpen { removeDelimiter(current) }
            }
        }
        clearDelimiters(stackBottom)
    }

    private func addBracket(_ node: MarkdownNode, _ index: Int, _ image: Bool) {
        brackets?.bracketAfter = true
        bracketSequence += 1
        brackets = Bracket(node, brackets, delimiters, index, image, bracketSequence)
    }

    private func parseOpenBracket(_ block: MarkdownNode) -> Bool {
        let start = position
        position += 1
        let node = text([91])
        block.appendChild(node)
        addBracket(node, start, false)
        return true
    }

    private func parseBang(_ block: MarkdownNode) -> Bool {
        let start = position
        position += 1
        if peek() == 91 {
            position += 1
            let node = text([33, 91])
            block.appendChild(node)
            addBracket(node, start + 1, true)
        } else {
            block.appendChild(text([33]))
        }
        return true
    }

    private func parseCloseBracket(_ block: MarkdownNode) -> Bool {
        position += 1
        let start = position
        guard let opener = brackets else {
            block.appendChild(text([93]))
            return true
        }
        if !opener.image && opener.sequence <= inactiveUpTo {
            block.appendChild(text([93]))
            brackets = opener.previous
            return true
        }

        let image = opener.image
        let saved = position
        var destination: Utf16?
        var title: Utf16?
        var matched = false
        if peek() == 40 {
            position += 1
            skipSpacesAndNewline()
            destination = parseLinkDestination()
            if destination != nil {
                skipSpacesAndNewline()
                if position > 0, position <= subject.count, MarkdownSyntax.isCharWhitespace(subject[position - 1]) {
                    title = parseLinkTitle()
                }
                skipSpacesAndNewline()
                if peek() == 41 {
                    position += 1
                    matched = true
                }
            }
            if !matched { position = saved }
        }

        if !matched {
            let beforeLabel = position
            let length = parseLinkLabel()
            var label: ArraySlice<UInt16>?
            if length > 2 {
                label = subject[beforeLabel..<(beforeLabel + length)]
            } else if !opener.bracketAfter {
                label = subject[opener.index..<start]
            }
            if length == 0 { position = saved }
            if let label, let reference = references.map[Self.normalizeLabel(label)] {
                destination = reference.destination
                title = reference.title
                matched = true
            }
        }

        if !matched {
            brackets = opener.previous
            position = start
            block.appendChild(text([93]))
            return true
        }

        let link = arena.make(image ? .image : .link)
        link.destination = destination ?? []
        link.title = title ?? []
        var node = opener.node.next
        while let inner = node {
            node = inner.next
            link.appendChild(inner)
        }
        block.appendChild(link)
        processEmphasis(opener.previousDelimiter)
        brackets = opener.previous
        opener.node.unlink()

        // No links inside links: earlier link openers can no longer become links.
        if !image { inactiveUpTo = bracketSequence }
        return true
    }

    private func skipSpacesAndNewline() {
        while peek() == 32 || peek() == 9 { position += 1 }
        if peek() == 10 {
            position += 1
            while peek() == 32 || peek() == 9 { position += 1 }
        }
    }

    private func parseLinkDestination() -> Utf16? {
        if peek() == 60 {
            // <…>: no line break, no unescaped < or >.
            var q = position + 1
            while q < subject.count {
                let c = subject[q]
                if c == 62 {
                    let inner = subject[(position + 1)..<q]
                    position = q + 1
                    return Self.normalizeUri(Self.unescape(inner))
                }
                if c == 60 || c == 10 || c == 0 { return nil }
                if c == 92 {
                    if q + 1 < subject.count, subject[q + 1] != 10 { q += 2; continue }
                    return nil
                }
                q += 1
            }
            return nil
        }

        let start = position
        var parentheses = 0
        var c = peek()
        while c != -1 {
            if c == 92 && position + 1 < subject.count && MarkdownSyntax.isEscapable(subject[position + 1]) {
                position += 2
            } else if c == 40 {
                position += 1
                parentheses += 1
                if parentheses > 32 {
                    position = start
                    return nil
                }
            } else if c == 41 {
                if parentheses < 1 { break }
                position += 1
                parentheses -= 1
            } else if c <= 32 || c == 0x7F {
                break
            } else {
                position += 1
            }
            c = peek()
        }
        if (position == start && c != 41) || parentheses != 0 {
            position = start
            return nil
        }
        return Self.normalizeUri(Self.unescape(subject[start..<position]))
    }

    private func parseLinkTitle() -> Utf16? {
        guard position < subject.count else { return nil }
        let open = subject[position]
        let close: UInt16
        switch open {
        case 34, 39: close = open
        case 40: close = 41
        default: return nil
        }
        var q = position + 1
        while q < subject.count {
            let c = subject[q]
            if c == close {
                let inner = subject[(position + 1)..<q]
                position = q + 1
                return Self.unescape(inner)
            }
            if c == 0 || (open == 40 && c == 40) { return nil }
            if c == 92 {
                q += q + 1 < subject.count ? 2 : 1
                continue
            }
            q += 1
        }
        return nil
    }

    private func parseLinkLabel() -> Int {
        guard position < subject.count, subject[position] == 91 else { return 0 }
        var q = position + 1
        var items = 0
        while q < subject.count {
            let c = subject[q]
            if c == 93 {
                let length = q + 1 - position
                if length > 1001 { return 0 }
                position = q + 1
                return length
            }
            if c == 91 { return 0 }
            items += 1
            if items > 1000 { return 0 }
            if c == 92 {
                guard q + 1 < subject.count else { return 0 }
                q += 2
            } else {
                q += 1
            }
        }
        return 0
    }

    private func parseAutolink(_ block: MarkdownNode) -> Bool {
        guard peek() == 60 else { return false }
        // E-mail: <local@label.label>
        var q = position + 1
        let localStart = q
        while q < subject.count, Self.isEmailLocal(subject[q]) { q += 1 }
        if q > localStart, q < subject.count, subject[q] == 64 {
            var p = q + 1
            var valid = true
            var labels = 0
            while true {
                let labelStart = p
                while p < subject.count, MarkdownSyntax.isAsciiLetterOrDigit(subject[p]) || subject[p] == 45 { p += 1 }
                let length = p - labelStart
                if length < 1 || length > 63 || subject[labelStart] == 45 || subject[p - 1] == 45 { valid = false; break }
                labels += 1
                if p < subject.count, subject[p] == 46 { p += 1; continue }
                break
            }
            if valid, labels > 0, p < subject.count, subject[p] == 62 {
                let address = Array(subject[localStart..<p])
                let link = arena.make(.link)
                link.destination = Self.normalizeUri(MarkdownSyntax.u("mailto:") + address)
                link.appendChild(text(address))
                block.appendChild(link)
                position = p + 1
                return true
            }
        }

        // URI: <scheme:…> with a scheme of 2 to 32 characters.
        q = position + 1
        guard q < subject.count, MarkdownSyntax.isAsciiLetter(subject[q]) else { return false }
        let schemeStart = q
        q += 1
        while q < subject.count, MarkdownSyntax.isAsciiLetterOrDigit(subject[q]) || subject[q] == 46 || subject[q] == 43 || subject[q] == 45 { q += 1 }
        let schemeLength = q - schemeStart
        guard schemeLength >= 2, schemeLength <= 32, q < subject.count, subject[q] == 58 else { return false }
        q += 1
        while q < subject.count, subject[q] > 32, subject[q] != 60, subject[q] != 62 { q += 1 }
        guard q < subject.count, subject[q] == 62 else { return false }
        let target = Array(subject[(position + 1)..<q])
        let link = arena.make(.link)
        link.destination = Self.normalizeUri(target)
        link.appendChild(text(target))
        block.appendChild(link)
        position = q + 1
        return true
    }

    private static func isEmailLocal(_ c: UInt16) -> Bool {
        MarkdownSyntax.isAsciiLetterOrDigit(c) || [46, 33, 35, 36, 37, 38, 39, 42, 43, 47, 61, 63, 94, 95, 96, 123, 124, 125, 126, 45].contains(c)
    }

    private func parseHtmlTag(_ block: MarkdownNode) -> Bool {
        guard let end = MarkdownSyntax.htmlTag(subject, position, memo) else { return false }
        let node = arena.make(.htmlInline)
        node.literal = Array(subject[position..<end])
        block.appendChild(node)
        position = end
        return true
    }

    private func parseEntity(_ block: MarkdownNode) -> Bool {
        guard let length = MarkdownSyntax.entityLength(subject, position) else { return false }
        let decoded = text(MarkdownSyntax.decodeEntity(subject[position..<(position + length)]))
        decoded.escaped = true
        block.appendChild(decoded)
        position += length
        return true
    }

    private func parseString(_ block: MarkdownNode) -> Bool {
        let start = position
        while position < subject.count {
            switch subject[position] {
            case 10, 96, 91, 93, 92, 33, 60, 38, 42, 95, 126: break
            default:
                position += 1
                continue
            }
            break
        }
        guard position > start else { return false }
        block.appendChild(text(subject[start..<position]))
        return true
    }

    /// Resolves backslash escapes and character references (link destinations, titles, info strings).
    static func unescape(_ text: ArraySlice<UInt16>) -> Utf16 {
        let t = Array(text)
        guard t.contains(92) || t.contains(38) else { return t }
        var result: Utf16 = []
        result.reserveCapacity(t.count)
        var i = 0
        while i < t.count {
            if t[i] == 92, i + 1 < t.count, MarkdownSyntax.isEscapable(t[i + 1]) {
                result.append(t[i + 1])
                i += 2
            } else if t[i] == 38, let length = MarkdownSyntax.entityLength(t, i) {
                result += MarkdownSyntax.decodeEntity(t[i..<(i + length)])
                i += length
            } else {
                result.append(t[i])
                i += 1
            }
        }
        return result
    }

    static func unescape(_ text: Utf16) -> Utf16 { unescape(text[...]) }

    /// A link label for matching: without brackets, whitespace collapsed, case folded (CommonMark 4.7).
    static func normalizeLabel(_ label: ArraySlice<UInt16>) -> Utf16 {
        let inner = MarkdownSyntax.trim(label.dropFirst().dropLast(), [32, 9, 10, 13])
        var collapsed: Utf16 = []
        var space = false
        for c in inner {
            if c == 32 || c == 9 || c == 10 || c == 13 {
                space = true
                continue
            }
            if space {
                collapsed.append(32)
                space = false
            }
            collapsed.append(c)
        }
        // Unicode case folding maps ß and ẞ to "ss", which uppercasing alone does not.
        let folded = MarkdownSyntax.s(collapsed).lowercased().replacingOccurrences(of: "ß", with: "ss").uppercased()
        return MarkdownSyntax.u(folded)
    }

    /// Percent-encodes what a URL may not contain, keeping existing escapes (as the reference implementations).
    static func normalizeUri(_ uri: Utf16) -> Utf16 {
        var result: Utf16 = []
        result.reserveCapacity(uri.count)
        let safe = Set(MarkdownSyntax.u(";/?:@&=+$,-_.!~*'()#"))
        let hexDigits = Array("0123456789ABCDEF".utf16)
        var i = 0
        while i < uri.count {
            let c = uri[i]
            if c == 37, i + 2 < uri.count, MarkdownSyntax.isHex(uri[i + 1]), MarkdownSyntax.isHex(uri[i + 2]) {
                result.append(c)
            } else if MarkdownSyntax.isAsciiLetterOrDigit(c) || safe.contains(c) {
                result.append(c)
            } else {
                var units: Utf16 = [c]
                if UTF16.isLeadSurrogate(c), i + 1 < uri.count, UTF16.isTrailSurrogate(uri[i + 1]) {
                    units.append(uri[i + 1])
                    i += 1
                } else if UTF16.isLeadSurrogate(c) || UTF16.isTrailSurrogate(c) {
                    units = [0xFFFD]
                }
                for byte in MarkdownSyntax.s(units).utf8 {
                    result += [37, hexDigits[Int(byte >> 4)], hexDigits[Int(byte & 15)]]
                }
            }
            i += 1
        }
        return result
    }

    /// Parses one link reference definition at `start` of `text` into `map` (the first definition of a label wins);
    /// returns its length, 0 when there is none.
    static func parseReference(_ text: Utf16, _ start: Int, _ references: References) -> Int {
        let parser = MarkdownInlineParser(references, autolinks: false, arena: MarkdownArena(), isCancelled: { false })
        parser.subject = text
        parser.position = start
        let end = parser.parseReferenceHere()
        return end == 0 ? 0 : end - start
    }

    private func parseReferenceHere() -> Int {
        let start = position
        let length = parseLinkLabel()
        if length == 0 { return 0 }
        let label = subject[start..<(start + length)]

        // [^…]: is a GFM footnote definition, which Reglet keeps as text rather than taking it as a link.
        if (label.count > 1 && label[label.startIndex + 1] == 94) || peek() != 58 { return 0 }
        position += 1
        skipSpacesAndNewline()
        guard let destination = parseLinkDestination() else { return 0 }
        let beforeTitle = position
        skipSpacesAndNewline()
        var title: Utf16?
        if position != beforeTitle { title = parseLinkTitle() }
        if title == nil {
            title = []
            position = beforeTitle
        }
        var atLineEnd = self.atLineEnd()
        if !atLineEnd, !(title ?? []).isEmpty {
            title = []
            position = beforeTitle
            atLineEnd = self.atLineEnd()
        }
        if !atLineEnd { return 0 }
        let normalized = Self.normalizeLabel(label)
        if normalized.isEmpty { return 0 }
        if references.map[normalized] == nil { references.map[normalized] = (destination, title ?? []) }
        return position
    }

    private func atLineEnd() -> Bool {
        var p = position
        while p < subject.count, subject[p] == 32 || subject[p] == 9 { p += 1 }
        if p == subject.count || subject[p] == 10 {
            position = min(p + 1, subject.count)
            return true
        }
        return false
    }
}
