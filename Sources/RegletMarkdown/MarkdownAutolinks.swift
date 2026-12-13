import Foundation
import RegletCore

/// GFM extended autolinks: `www.`, `http://` and `https://` links and e-mail addresses in plain text become links
/// (outside links, images and code), with the trailing-punctuation rules of the GFM spec.
enum MarkdownAutolinks {
    /// Walks the inlines below `block` without recursion (inline nesting can be as deep as the input is long).
    static func apply(_ block: MarkdownNode, _ arena: MarkdownArena) throws {
        var stack = [block]
        while let parent = stack.popLast() {
            mergeTexts(parent)
            var node = parent.firstChild
            while let current = node {
                node = current.next
                switch current.kind {
                case .text: split(current, arena)
                case .link, .image, .code, .htmlInline: break
                default: stack.append(current)
                }
            }
        }
    }

    private static func mergeTexts(_ parent: MarkdownNode) {
        var node = parent.firstChild
        while let current = node {
            // Escaped characters stay apart, so "www\." or "foo\@bar" written to keep text from linking stays text.
            if current.kind == .text, !current.escaped {
                while let following = current.next, following.kind == .text, !following.escaped {
                    current.literal += following.literal
                    following.unlink()
                }
            }
            node = current.next
        }
    }

    private static func split(_ text: MarkdownNode, _ arena: MarkdownArena) {
        let literal = text.literal
        var anchor = text
        var done = 0
        var i = 0
        while i < literal.count {
            let found = find(literal, i, done)
            if found.end <= found.start {
                // shortcut: a domain that failed is not scanned again from a later "www." inside it (after an
                // underscore), which keeps this linear; GFM would still link such a rare inner domain.
                i = max(i, found.scanned - 1) + 1
                continue
            }
            if found.start > done {
                let before = arena.text(Array(literal[done..<found.start]))
                anchor.insertAfter(before)
                anchor = before
            }
            let link = arena.make(.link)
            link.destination = MarkdownInlineParser.normalizeUri(found.target)
            link.appendChild(arena.text(Array(literal[found.start..<found.end])))
            anchor.insertAfter(link)
            anchor = link
            done = found.end
            i = found.end
        }
        if done == 0 { return }
        if done < literal.count { anchor.insertAfter(arena.text(Array(literal[done...]))) }
        text.unlink()
    }

    /// A link starting at `i`, and how far the text was scanned for it.
    private static func find(_ text: Utf16, _ i: Int, _ done: Int) -> (start: Int, end: Int, target: Utf16, scanned: Int) {
        let precededWell = i == 0 || [32, 9, 10, 42, 95, 126, 40].contains(text[i - 1])
        if precededWell && MarkdownSyntax.startsWith(text, i, "www.", ignoreCase: true) {
            let url = self.url(text, i)
            return url.end > i ? (i, url.end, MarkdownSyntax.u("http://") + text[i..<url.end], url.end) : (0, 0, [], url.scanned)
        }
        for scheme in ["http://", "https://"] where precededWell && MarkdownSyntax.startsWith(text, i, scheme, ignoreCase: true) {
            let url = self.url(text, i + scheme.count)
            return url.end > i + scheme.count ? (i, url.end, Array(text[i..<url.end]), url.end) : (0, 0, [], url.scanned)
        }
        if text[i] == 64 {
            var start = i
            while start > done, MarkdownSyntax.isAsciiLetterOrDigit(text[start - 1]) || [46, 45, 95, 43].contains(text[start - 1]) { start -= 1 }
            if start == i { return (0, 0, [], i) }
            var end = i + 1
            var periods = 0
            while end < text.count, MarkdownSyntax.isAsciiLetterOrDigit(text[end]) || text[end] == 45 || text[end] == 95
                || (text[end] == 46 && end + 1 < text.count && MarkdownSyntax.isAsciiLetterOrDigit(text[end + 1])) {
                if text[end] == 46 { periods += 1 }
                end += 1
            }
            if periods == 0 || end == i + 1 || text[end - 1] == 45 || text[end - 1] == 95 { return (0, 0, [], i) }
            return (start, end, MarkdownSyntax.u("mailto:") + text[start..<end], end)
        }
        return (0, 0, [], i)
    }

    /// `char.IsLetterOrDigit` for a code unit.
    private static func isLetterOrDigit(_ c: UInt16) -> Bool {
        if c < 128 { return MarkdownSyntax.isAsciiLetterOrDigit(c) }
        guard let scalar = Unicode.Scalar(c) else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: return true
        default: return false
        }
    }

    /// The end of a link whose domain starts at `domainStart` (the start when the domain is not valid) and the end of
    /// the scanned domain.
    private static func url(_ text: Utf16, _ domainStart: Int) -> (end: Int, scanned: Int) {
        var end = domainStart
        var segments: [(start: Int, end: Int)] = []
        var segmentStart = end
        while end < text.count, isLetterOrDigit(text[end]) || text[end] == 45 || text[end] == 95 || text[end] == 46 {
            if text[end] == 46 {
                segments.append((segmentStart, end))
                segmentStart = end + 1
            }
            end += 1
        }
        segments.append((segmentStart, end))

        // A trailing period ends the sentence, not the domain.
        while segments.count > 1, segments[segments.count - 1].start == segments[segments.count - 1].end {
            segments.removeLast()
            end -= 1
        }
        if segments.count < 2 || segments.contains(where: { $0.start == $0.end })
            || segments.suffix(2).contains(where: { text[$0.start..<$0.end].contains(95) }) {
            return (domainStart, end)
        }
        while end < text.count, !MarkdownSyntax.isCharWhitespace(text[end]), text[end] != 60 { end += 1 }

        // Trailing punctuation, an unbalanced closing parenthesis and an entity-like ending are not part of the link.
        let scannedEnd = end
        let opening = text[domainStart..<end].filter { $0 == 40 }.count
        var closing = text[domainStart..<end].filter { $0 == 41 }.count
        while end > domainStart {
            let last = text[end - 1]
            if [63, 33, 46, 44, 58, 42, 95, 126, 39, 34].contains(last) {
                end -= 1
            } else if last == 41 && closing > opening {
                end -= 1
                closing -= 1
            } else if last == 59 {
                var amp = end - 2
                while amp > domainStart, MarkdownSyntax.isAsciiLetterOrDigit(text[amp]) { amp -= 1 }
                if amp >= domainStart, text[amp] == 38, amp < end - 2 {
                    // The entity has only letters and digits: no parenthesis is cut with it.
                    end = amp
                } else {
                    break
                }
            } else {
                break
            }
        }
        return (end, scannedEnd)
    }
}
