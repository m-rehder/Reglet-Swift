/// Checks a document against the configured `ResourceLimits` (blocks, table
/// cells, text length, nesting depth), including headers and footers. Protects
/// server processes from oversized input.
package enum DocumentLimits {
    package static func enforce(_ document: PortableDocument, limits: ResourceLimits) throws {
        var blocks = 0
        var cells = 0
        for section in document.sections {
            try walk(section.blocks, limits, 0, blocks: &blocks, cells: &cells)
            let bands = [section.header, section.footer, section.firstHeader,
                         section.firstFooter, section.evenHeader, section.evenFooter]
            for case let band? in bands {
                try walk(band.blocks, limits, 0, blocks: &blocks, cells: &cells)
            }
        }
    }

    private static func walk(
        _ blocks: [Block],
        _ limits: ResourceLimits,
        _ depth: Int,
        blocks blockCount: inout Int,
        cells cellCount: inout Int
    ) throws {
        // Checked before descending, so this walk stays as shallow as the limit.
        guard depth <= limits.maxNestingDepth else {
            throw RegletError.validation(
                "Tables, lists and notes are nested deeper than \(limits.maxNestingDepth) levels.")
        }
        for block in blocks {
            blockCount += 1
            guard blockCount <= limits.maxBlocks else {
                throw RegletError.validation(
                    "The document exceeds the limit of \(limits.maxBlocks) blocks.")
            }
            switch block {
            case let paragraph as Paragraph:
                try checkInlines(paragraph.inlines, limits, depth, blocks: &blockCount, cells: &cellCount)
            case let heading as Heading:
                try checkInlines(heading.inlines, limits, depth, blocks: &blockCount, cells: &cellCount)
            case let list as ListBlock:
                for item in list.items {
                    try walk(item.blocks, limits, depth + 1, blocks: &blockCount, cells: &cellCount)
                }
            case let table as TableBlock:
                for row in table.rows {
                    for cell in row.cells {
                        cellCount += 1
                        guard cellCount <= limits.maxTableCells else {
                            throw RegletError.validation(
                                "The document exceeds the limit of \(limits.maxTableCells) table cells.")
                        }
                        try walk(cell.blocks, limits, depth + 1, blocks: &blockCount, cells: &cellCount)
                    }
                }
            default:
                break
            }
        }
    }

    private static func checkInlines(
        _ inlines: [Inline],
        _ limits: ResourceLimits,
        _ depth: Int,
        blocks blockCount: inout Int,
        cells cellCount: inout Int
    ) throws {
        guard depth <= limits.maxNestingDepth else {
            throw RegletError.validation("Inline content is nested deeper than \(limits.maxNestingDepth) levels.")
        }
        for inline in inlines {
            if let run = inline as? TextRun, run.text.count > limits.maxTextLength {
                throw RegletError.validation(
                    "A text run exceeds the limit of \(limits.maxTextLength) characters.")
            }
            if let note = inline as? Footnote {
                try walk(note.blocks, limits, depth + 1, blocks: &blockCount, cells: &cellCount)
            }
            if let link = inline as? Hyperlink {
                try checkInlines(link.inlines, limits, depth + 1, blocks: &blockCount, cells: &cellCount)
            }
            if let field = inline as? Field,
               field.instruction.count > limits.maxTextLength || (field.result?.count ?? 0) > limits.maxTextLength {
                throw RegletError.validation("A field exceeds the limit of \(limits.maxTextLength) characters.")
            }
        }
    }
}

/// General font category (like the generic CSS families).
package enum GenericFontFamily {
    /// Serif font (CSS `serif`).
    case serif
    /// Sans-serif font (CSS `sans-serif`).
    case sansSerif
    /// Monospaced font (CSS `monospace`).
    case monospace
}

/// Resolves font names for formats that expect concrete font names (DOCX, ODT).
/// The generic names `serif`, `sans-serif` and `monospace` are mapped to widely
/// common fonts; otherwise Word, Pages and LibreOffice search for a font that
/// is literally named that. All other names remain unchanged. PDF maps the same
/// categories to Helvetica, Times and Courier.
package enum FontFamilies {
    /// Concrete font name and, for generic names, the category.
    package static func resolve(_ family: String) -> (name: String, generic: GenericFontFamily?) {
        let lowered = family.trimmingCharacters(in: .whitespaces).lowercased()
        switch lowered {
        case "sans-serif": return ("Arial", .sansSerif)
        case "serif": return ("Times New Roman", .serif)
        case "monospace": return ("Courier New", .monospace)
        default: return (family, nil)
        }
    }
}
