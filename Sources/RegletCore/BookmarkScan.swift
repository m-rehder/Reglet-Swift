import Foundation

/// Bookmark ranges and their text, collected in document order.
package enum BookmarkScan {
    package struct Info {
        package let rangeNames: Set<String>
        package let texts: [String: String]
        package let fields: [Field]
    }

    package static func collect(_ document: PortableDocument) -> Info {
        var groups: [[Block]] = []
        for section in document.sections {
            groups.append(section.blocks)
            for band in [section.header, section.footer, section.firstHeader, section.firstFooter, section.evenHeader, section.evenFooter] {
                if let band { groups.append(band.blocks) }
            }
        }
        return collect(groups)
    }

    package static func collect(_ groups: [[Block]]) -> Info {
        var ranges = Set<String>()
        var texts: [String: String] = [:]
        var fields: [Field] = []
        func scan(_ blocks: [Block], _ open: inout [String: String]) {
            func inlines(_ items: [Inline]) {
                for item in items {
                    switch item {
                    case let field as Field: fields.append(field)
                    case let run as TextRun:
                        for key in Array(open.keys) { open[key, default: ""] += run.text }
                    case let start as Bookmark: open[start.name] = ""
                    case let end as BookmarkEnd:
                        if let value = open.removeValue(forKey: end.name) {
                            ranges.insert(end.name)
                            texts[end.name] = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    case let link as Hyperlink: inlines(link.inlines)
                    case let note as Footnote:
                        var noteOpen: [String: String] = [:]
                        scan(note.blocks, &noteOpen)
                    default: break
                    }
                }
            }
            for block in blocks {
                switch block {
                case let paragraph as Paragraph: inlines(paragraph.inlines)
                case let heading as Heading: inlines(heading.inlines)
                case let list as ListBlock:
                    for item in list.items { scan(item.blocks, &open) }
                case let table as TableBlock:
                    for row in table.rows { for cell in row.cells { scan(cell.blocks, &open) } }
                default: break
                }
                for key in Array(open.keys) where !(open[key] ?? "").isEmpty && !(open[key] ?? "").hasSuffix(" ") {
                    open[key, default: ""] += " "
                }
            }
        }
        var open: [String: String] = [:]
        for blocks in groups { scan(blocks, &open) }
        return Info(rangeNames: ranges, texts: texts, fields: fields)
    }
}
