/// Content statistics of a document: counts of the model elements and of the
/// text.
public struct DocumentStatistics: Hashable, Sendable {
    /// Number of sections.
    public let sections: Int
    /// Number of top-level blocks (including the bands).
    public let blocks: Int
    /// Number of paragraphs.
    public let paragraphs: Int
    /// Number of headings.
    public let headings: Int
    /// Number of lists.
    public let lists: Int
    /// Number of list items.
    public let listItems: Int
    /// Number of tables.
    public let tables: Int
    /// Number of table rows.
    public let tableRows: Int
    /// Number of table cells.
    public let tableCells: Int
    /// Number of images.
    public let images: Int
    /// Number of words (whitespace separated).
    public let words: Int
    /// Number of characters.
    public let characters: Int

    public init(
        sections: Int, blocks: Int, paragraphs: Int, headings: Int, lists: Int,
        listItems: Int, tables: Int, tableRows: Int, tableCells: Int, images: Int,
        words: Int, characters: Int
    ) {
        self.sections = sections
        self.blocks = blocks
        self.paragraphs = paragraphs
        self.headings = headings
        self.lists = lists
        self.listItems = listItems
        self.tables = tables
        self.tableRows = tableRows
        self.tableCells = tableCells
        self.images = images
        self.words = words
        self.characters = characters
    }
}

/// Computes the content statistics of a document.
internal enum DocumentMetrics {
    static func collect(_ document: PortableDocument) -> DocumentStatistics {
        var counts = Counts()
        for section in document.sections {
            counts.sections += 1
            walk(section.blocks, &counts)
            if let header = section.header { walk(header.blocks, &counts) }
            if let footer = section.footer { walk(footer.blocks, &counts) }
        }
        return DocumentStatistics(
            sections: counts.sections, blocks: counts.blocks, paragraphs: counts.paragraphs,
            headings: counts.headings, lists: counts.lists, listItems: counts.listItems,
            tables: counts.tables, tableRows: counts.tableRows, tableCells: counts.tableCells,
            images: counts.images, words: counts.words, characters: counts.characters)
    }

    private static func walk(_ blocks: [Block], _ counts: inout Counts) {
        for block in blocks {
            counts.blocks += 1
            switch block {
            case let paragraph as Paragraph:
                counts.paragraphs += 1
                inlines(paragraph.inlines, &counts)
            case let heading as Heading:
                counts.headings += 1
                inlines(heading.inlines, &counts)
            case let list as ListBlock:
                counts.lists += 1
                for item in list.items {
                    counts.listItems += 1
                    walk(item.blocks, &counts)
                }
            case let table as TableBlock:
                counts.tables += 1
                for row in table.rows {
                    counts.tableRows += 1
                    for cell in row.cells {
                        counts.tableCells += 1
                        walk(cell.blocks, &counts)
                    }
                }
            case is ImageBlock:
                counts.images += 1
            default:
                break
            }
        }
    }

    private static func inlines(_ inlines: [Inline], _ counts: inout Counts) {
        for inline in inlines {
            switch inline {
            case let run as TextRun:
                countText(run.text, &counts)
            case let hyperlink as Hyperlink:
                Self.inlines(hyperlink.inlines, &counts)
            case let note as Footnote:
                walk(note.blocks, &counts)
            default:
                break
            }
        }
    }

    private static func countText(_ text: String, _ counts: inout Counts) {
        counts.characters += text.count
        var inWord = false
        for character in text {
            if character.isWhitespace {
                inWord = false
            } else if !inWord {
                counts.words += 1
                inWord = true
            }
        }
    }

    private struct Counts {
        var sections = 0
        var blocks = 0
        var paragraphs = 0
        var headings = 0
        var lists = 0
        var listItems = 0
        var tables = 0
        var tableRows = 0
        var tableCells = 0
        var images = 0
        var words = 0
        var characters = 0
    }
}
