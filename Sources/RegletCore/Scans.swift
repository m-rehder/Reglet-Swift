/// Collects the headings of a document for a table of contents.
package enum HeadingScan {
    /// The headings (level and plain text) in document order, up to `maxLevel`.
    package static func collect(_ document: PortableDocument, maxLevel: Int) -> [(level: Int, text: String)] {
        var headings: [(level: Int, text: String)] = []
        for section in document.sections {
            blocks(section.blocks, maxLevel, &headings)
        }
        return headings
    }

    /// The headings of several block groups, up to `maxLevel`.
    package static func collect(_ groups: [[Block]], maxLevel: Int) -> [(level: Int, text: String)] {
        var headings: [(level: Int, text: String)] = []
        for group in groups {
            blocks(group, maxLevel, &headings)
        }
        return headings
    }

    private static func blocks(
        _ blocks: [Block], _ maxLevel: Int, _ headings: inout [(level: Int, text: String)]
    ) {
        for block in blocks {
            if let heading = block as? Heading, heading.level.rawValue <= maxLevel {
                let text = plainText(heading.inlines)
                if !text.isEmpty {
                    headings.append((heading.level.rawValue, text))
                }
            } else if let list = block as? ListBlock {
                for item in list.items {
                    self.blocks(item.blocks, maxLevel, &headings)
                }
            } else if let table = block as? TableBlock {
                for row in table.rows {
                    for cell in row.cells { self.blocks(cell.blocks, maxLevel, &headings) }
                }
            }
        }
    }

    /// Plain text of inline content.
    static func plainText(_ inlines: [Inline]) -> String {
        var builder = ""
        append(&builder, inlines)
        return builder.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func append(_ builder: inout String, _ inlines: [Inline]) {
        for inline in inlines {
            if let run = inline as? TextRun {
                builder += run.text
            } else if let hyperlink = inline as? Hyperlink {
                append(&builder, hyperlink.inlines)
            }
        }
    }
}

/// Enumerates the tables and collects the table styles used in a document.
package enum TableScan {
    /// Reports a table without rows or cells once per document: no format shows it, and it usually comes from a list
    /// of rows the caller expected to be filled.
    package static func reportEmptyTables(_ document: PortableDocument, _ handler: UnsupportedFeatureHandler, _ format: String) throws {
        if enumerate(document).contains(where: { TableLayout.logicalColumns($0) == 0 }) {
            try handler.report("\(format): a table without rows or cells is not shown.")
        }
    }

    /// All tables of the document (body and bands, including nested tables).
    package static func enumerate(_ document: PortableDocument) -> [TableBlock] {
        var tables: [TableBlock] = []
        for section in document.sections {
            tables.append(contentsOf: enumerate(section.blocks))
            for band in [section.header, section.footer, section.firstHeader, section.firstFooter,
                         section.evenHeader, section.evenFooter].compactMap({ $0 }) {
                tables.append(contentsOf: enumerate(band.blocks))
            }
        }
        return tables
    }

    /// All tables in a block list (including nested tables).
    package static func enumerate(_ blocks: [Block]) -> [TableBlock] {
        var tables: [TableBlock] = []
        for block in blocks {
            switch block {
            case let table as TableBlock:
                tables.append(table)
                for row in table.rows {
                    for cell in row.cells {
                        tables.append(contentsOf: enumerate(cell.blocks))
                    }
                }
            case let list as ListBlock:
                for item in list.items {
                    tables.append(contentsOf: enumerate(item.blocks))
                }
            case let shape as DrawingShape:
                // A text box holds tables and lists of its own (ADR-0022).
                tables.append(contentsOf: enumerate(shape.content ?? []))
            case let group as ShapeGroup:
                tables.append(contentsOf: enumerate(group.shapes.flatMap { $0.shape.content ?? [] }))
            default:
                break
            }
        }
        return tables
    }

    /// The distinct table styles used in the document, in document order.
    package static func collectStyles(_ document: PortableDocument) -> [TableStyle] {
        var styles: [TableStyle] = []
        var seen = Set<String>()
        for table in enumerate(document) {
            if let style = table.style, seen.insert(style.name).inserted {
                styles.append(style)
            }
        }
        return styles
    }
}

/// Collects the footnotes and endnotes of a document in document order.
package enum NoteScan {
    /// All notes of the document (body and bands) in document order.
    package static func collect(_ document: PortableDocument) -> [Footnote] {
        var notes: [Footnote] = []
        for section in document.sections {
            blocks(section.blocks, &notes)
            for band in [section.header, section.footer, section.firstHeader, section.firstFooter,
                         section.evenHeader, section.evenFooter].compactMap({ $0 }) {
                blocks(band.blocks, &notes)
            }
        }
        return notes
    }

    private static func blocks(_ blocks: [Block], _ notes: inout [Footnote]) {
        for block in blocks {
            switch block {
            case let paragraph as Paragraph:
                inlines(paragraph.inlines, &notes)
            case let heading as Heading:
                inlines(heading.inlines, &notes)
            case let list as ListBlock:
                for item in list.items {
                    self.blocks(item.blocks, &notes)
                }
            case let table as TableBlock:
                for row in table.rows {
                    for cell in row.cells {
                        self.blocks(cell.blocks, &notes)
                    }
                }
            default:
                break
            }
        }
    }

    private static func inlines(_ inlines: [Inline], _ notes: inout [Footnote]) {
        for inline in inlines {
            if let note = inline as? Footnote {
                notes.append(note)
            } else if let hyperlink = inline as? Hyperlink {
                self.inlines(hyperlink.inlines, &notes)
            }
        }
    }
}

/// Detects whether a document contains a table of contents.
package enum TableOfContentsScan {
    /// Whether any block (body, list or table cell) is a table of contents.
    package static func contains(_ document: PortableDocument) -> Bool {
        for section in document.sections where contains(section.blocks) {
            return true
        }
        return false
    }

    private static func contains(_ blocks: [Block]) -> Bool {
        for block in blocks {
            if block is TableOfContents {
                return true
            }
            if let list = block as? ListBlock {
                for item in list.items where contains(item.blocks) { return true }
            }
            if let table = block as? TableBlock {
                for row in table.rows {
                    for cell in row.cells where contains(cell.blocks) { return true }
                }
            }
        }
        return false
    }
}

/// Enumerates blocks of one type in document order.
package enum BlockScan {
    /// All blocks of type `T` in document order (also in tables, lists and text boxes); `more` gives the
    /// inner blocks of a block kind only one format places (or nil).
    package static func enumerate<T: Block>(_ blocks: [Block], more: ((Block) -> [Block]?)? = nil) -> [T] {
        var result: [T] = []
        for block in blocks {
            if let item = block as? T {
                result.append(item)
                continue
            }
            let inner: [Block]?
            switch block {
            case let table as TableBlock: inner = table.rows.flatMap(\.cells).flatMap(\.blocks)
            case let list as ListBlock: inner = list.items.flatMap(\.blocks)
            case let shape as DrawingShape: inner = shape.content
            case let area as PositionedArea: inner = area.items.flatMap { $0.content ?? [] }
            default: inner = more?(block)
            }
            if let inner { result += enumerate(inner, more: more) as [T] }
        }
        return result
    }
}
