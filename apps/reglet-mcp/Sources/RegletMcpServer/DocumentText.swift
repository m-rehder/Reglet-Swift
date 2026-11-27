import RegletCore

/// A document as Markdown-like text for an agent to read: headings with `#`, paragraphs, lists with `-`,
/// tables as pipe tables, and a bracketed note for content that has no text (pictures, charts, …).
public enum DocumentText {
    /// The text of the document, cut at `maxCharacters` with a note.
    public static func of(_ document: PortableDocument, maxCharacters: Int) -> String {
        var text = ""
        for section in document.sections { blocks(section.blocks, &text, 0) }
        while text.last?.isWhitespace == true { text.removeLast() }
        guard text.count > maxCharacters else { return text }
        return String(text.prefix(maxCharacters)) + "\n\n[… cut at \(maxCharacters) of \(text.count) characters]"
    }

    private static func lines(_ text: String) -> [String] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func blocks(_ blocks: [Block], _ text: inout String, _ depth: Int) {
        guard depth <= 32 else { return }
        for block in blocks {
            switch block {
            case let heading as Heading:
                text += String(repeating: "#", count: heading.level.rawValue) + " " + inlines(heading.inlines) + "\n\n"
            case let paragraph as Paragraph:
                let line = inlines(paragraph.inlines)
                if !line.isEmpty { text += line + "\n\n" }
            case let list as ListBlock:
                for item in list.items {
                    var inner = ""
                    self.blocks(item.blocks, &inner, depth + 1)
                    for (index, line) in lines(inner).enumerated() {
                        text += String(repeating: " ", count: 2 * max(0, list.nestingLevel - 1)) + (index == 0 ? "- " : "  ") + line + "\n"
                    }
                }
                text += "\n"
            case let table as TableBlock:
                for (index, row) in table.rows.enumerated() {
                    let cells = row.cells.map { cell -> String in
                        var inner = ""
                        self.blocks(cell.blocks, &inner, depth + 1)
                        return lines(inner).joined(separator: " ").replacingOccurrences(of: "|", with: "\\|")
                    }
                    text += "| " + cells.joined(separator: " | ") + " |\n"
                    if index == 0 { text += "|" + String(repeating: " --- |", count: cells.count) + "\n" }
                }
                text += "\n"
            case is PageBreak:
                text += "---\n\n"
            case let image as ImageBlock:
                text += "[picture" + (image.altText.map { $0.isEmpty ? "" : ": " + $0 } ?? "") + "]\n\n"
            case is ColumnBreak:
                break
            default:
                text += "[\(type(of: block))]\n\n"
            }
        }
    }

    private static func inlines(_ inlines: [Inline]) -> String {
        var text = ""
        for inline in inlines {
            switch inline {
            case let run as TextRun: text += run.text
            case let link as Hyperlink: text += self.inlines(link.inlines)
            case is InlineImage: text += "[picture]"
            default: break
            }
        }
        return text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }
}
