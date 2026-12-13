import Foundation
import RegletCore

/// Writes the Markdown syntax tree as HTML, as the CommonMark reference renderer does; for reading (`forReading`) a
/// thematic break is a page break and a GFM task list item starts with ☐ or ☑. The tree is walked with entering and
/// leaving events instead of recursion, so any nesting depth is fine.
final class MarkdownHtml {
    private var out: Utf16 = []
    private var disableTags = 0
    private let forReading: Bool

    private init(_ forReading: Bool) { self.forReading = forReading }

    static func render(_ document: MarkdownNode, forReading: Bool) -> String {
        let renderer = MarkdownHtml(forReading)
        renderer.walk(document)
        return MarkdownSyntax.s(renderer.out)
    }

    private func walk(_ root: MarkdownNode) {
        var stack: [(node: MarkdownNode, entering: Bool)] = []
        var child = root.lastChild
        while let current = child {
            stack.append((current, true))
            child = current.previous
        }
        while let (node, entering) = stack.popLast() {
            if entering {
                enter(node)
                stack.append((node, false))
                var inner = node.lastChild
                while let current = inner {
                    stack.append((current, true))
                    inner = current.previous
                }
            } else {
                leave(node)
            }
        }
    }

    private func lit(_ text: String) { out += text.utf16 }

    private func cr() {
        if let last = out.last, last != 10 { out.append(10) }
    }

    private func tag(_ text: String) {
        if disableTags == 0 { lit(text) }
    }

    private func escaped(_ text: Utf16) {
        for c in text {
            switch c {
            case 38: lit("&amp;")
            case 60: lit("&lt;")
            case 62: lit("&gt;")
            case 34: lit("&quot;")
            default: out.append(c)
            }
        }
    }

    private func tightParagraph(_ node: MarkdownNode) -> Bool {
        if let grandparent = node.parent?.parent, grandparent.kind == .list, grandparent.listData?.tight == true { return true }
        return false
    }

    private func enter(_ node: MarkdownNode) {
        switch node.kind {
        case .paragraph:
            if tightParagraph(node) { return }
            cr()
            tag("<p>")
        case .heading:
            cr()
            tag("<h\(node.level)>")
        case .blockQuote:
            cr()
            tag("<blockquote>")
            cr()
        case .list:
            let data = node.listData!
            cr()
            tag(data.ordered && data.start != 1 ? "<ol start=\"\(data.start)\">" : data.ordered ? "<ol>" : "<ul>")
            cr()
        case .item:
            tag("<li>")
            if forReading { Self.markTask(node) }
        case .codeBlock:
            cr()
            let language = node.info.split(whereSeparator: { $0 == 32 || $0 == 9 || $0 == 10 }).first.map(Array.init) ?? []
            lit("<pre><code")
            if !language.isEmpty {
                lit(" class=\"language-")
                escaped(language)
                lit("\"")
            }
            lit(">")
            escaped(node.literal)
            lit("</code></pre>")
            cr()
        case .htmlBlock:
            cr()
            out += node.literal
            cr()
        case .thematicBreak:
            cr()
            lit(forReading ? "<div style=\"page-break-after:always\"></div>" : "<hr />")
            cr()
        case .table:
            cr()
            lit("<table>\n")
        case .tableRow:
            if node.header {
                lit("<thead>\n")
            } else if node.previous?.header == true {
                lit("<tbody>\n")
            }
            lit("<tr>\n")
        case .tableCell:
            lit(node.header ? "<th" : "<td")
            if node.alignment != .none { lit(" style=\"text-align:\(node.alignment)\"") }
            lit(">")
        case .text:
            escaped(node.literal)
        case .softBreak:
            out.append(10)
        case .lineBreak:
            tag("<br />")
            out.append(10)
        case .emphasis:
            tag("<em>")
        case .strong:
            tag("<strong>")
        case .strikethrough:
            tag("<del>")
        case .code:
            tag("<code>")
            escaped(node.literal)
            tag("</code>")
        case .htmlInline:
            out += node.literal
        case .link:
            if disableTags == 0 {
                lit("<a href=\"")
                escaped(node.destination)
                lit("\"")
                if !node.title.isEmpty {
                    lit(" title=\"")
                    escaped(node.title)
                    lit("\"")
                }
                lit(">")
            }
        case .image:
            if disableTags == 0 {
                lit("<img src=\"")
                escaped(node.destination)
                lit("\" alt=\"")
            }
            disableTags += 1
        case .document:
            break
        }
    }

    private func leave(_ node: MarkdownNode) {
        switch node.kind {
        case .paragraph:
            if tightParagraph(node) { return }
            tag("</p>")
            cr()
        case .heading:
            tag("</h\(node.level)>")
            cr()
        case .blockQuote:
            cr()
            tag("</blockquote>")
            cr()
        case .list:
            cr()
            tag(node.listData!.ordered ? "</ol>" : "</ul>")
            cr()
        case .item:
            tag("</li>")
            cr()
        case .table:
            // A body follows the header row when there are more rows.
            lit(node.lastChild?.header == false ? "</tbody>\n</table>" : "</table>")
            cr()
        case .tableRow:
            lit("</tr>\n")
            if node.header { lit("</thead>\n") }
        case .tableCell:
            lit(node.header ? "</th>\n" : "</td>\n")
        case .emphasis:
            tag("</em>")
        case .strong:
            tag("</strong>")
        case .strikethrough:
            tag("</del>")
        case .link:
            tag("</a>")
        case .image:
            disableTags -= 1
            if disableTags == 0 {
                if !node.title.isEmpty {
                    lit("\" title=\"")
                    escaped(node.title)
                }
                lit("\" />")
            }
        default:
            break
        }
    }

    /// A GFM task list item: `[ ]` or `[x]` and a space at the start of its first paragraph.
    private static func markTask(_ item: MarkdownNode) {
        guard let paragraph = item.firstChild, paragraph.kind == .paragraph, paragraph.task, let text = paragraph.firstChild, text.kind == .text else { return }
        let t = text.literal
        guard t.count >= 4, t[0] == 91, t[2] == 93, t[3] == 32 || t[3] == 9, t[1] == 32 || t[1] == 120 || t[1] == 88 else { return }
        text.literal = MarkdownSyntax.u(t[1] == 32 ? "☐" : "☑") + t[3...]
    }
}
