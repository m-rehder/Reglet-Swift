/// Collects the marks of one kind (comments ADR-0026, tracked changes ADR-0027): the starts in the body
/// text, which the writers can place, the ids that have an end, and the number of starts elsewhere
/// (header, footer, note), which they report. One scan for both, so they look into the same places.
package enum MarkScan {
    package struct Info<Start> {
        package let body: [Start]
        package let endedIds: Set<Int>
        package let elsewhere: Int
    }

    package static func collect<Start: Inline, End: Inline>(
        _ document: PortableDocument, _ end: End.Type, id: (End) -> Int
    ) -> Info<Start> {
        var body: [Start] = []
        var ended = Set<Int>()
        var elsewhere = 0

        func blocks(_ items: [Block], inBody: Bool) {
            for block in items {
                switch block {
                case let paragraph as Paragraph: inlines(paragraph.inlines, inBody: inBody)
                case let heading as Heading: inlines(heading.inlines, inBody: inBody)
                case let list as ListBlock:
                    for item in list.items { blocks(item.blocks, inBody: inBody) }
                case let table as TableBlock:
                    for row in table.rows { for cell in row.cells { blocks(cell.blocks, inBody: inBody) } }
                default: break
                }
            }
        }
        func inlines(_ items: [Inline], inBody: Bool) {
            for item in items {
                switch item {
                case let start as Start:
                    if inBody { body.append(start) } else { elsewhere += 1 }
                case let end as End:
                    if inBody { ended.insert(id(end)) }
                case let link as Hyperlink: inlines(link.inlines, inBody: inBody)
                // A mark in a note has no place in the body's comments or changes.
                case let note as Footnote: blocks(note.blocks, inBody: false)
                default: break
                }
            }
        }

        for section in document.sections {
            blocks(section.blocks, inBody: true)
            for band in [section.header, section.footer, section.firstHeader, section.firstFooter, section.evenHeader, section.evenFooter] {
                if let band { blocks(band.blocks, inBody: false) }
            }
        }
        return Info(body: body, endedIds: ended, elsewhere: elsewhere)
    }
}

/// The comments of a document (ADR-0026).
package enum CommentScan {
    package typealias Info = MarkScan.Info<Comment>
    package static func collect(_ document: PortableDocument) -> Info { MarkScan.collect(document, CommentEnd.self) { $0.id } }
}

/// The tracked changes of a document (ADR-0027).
package enum RevisionScan {
    package typealias Info = MarkScan.Info<TrackedChange>
    package static func collect(_ document: PortableDocument) -> Info { MarkScan.collect(document, TrackedChangeEnd.self) { $0.id } }
}
