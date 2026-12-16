/// The indents of a list level that every writer uses: the level's own (`NumberingLevel.leftIndent`,
/// `NumberingLevel.firstLineIndent`) or the defaults, 0.5 inch per level with the marker hanging 0.25 inch (Word:
/// `w:ind w:left="720" w:hanging="360"` for the first level).
package enum ListIndents {
    /// The default text indent per level, in points.
    package static let perLevel = 36.0

    /// The default hanging of the marker, in points.
    package static let hanging = 18.0

    /// Where the text of the level (0 to 8) starts, in points from the left of the text area.
    package static func left(_ level: NumberingLevel?, _ index: Int) -> Double {
        level?.leftIndent?.points ?? (Double(index + 1) * perLevel)
    }

    /// Where the level's first line (and its marker) starts, in points relative to `left`.
    package static func firstLine(_ level: NumberingLevel?) -> Double {
        level?.firstLineIndent?.points ?? -hanging
    }

    /// Whether a level's read indents (points; nil = not stated) are both the defaults, so a reader leaves them nil:
    /// our writers always state them.
    package static func areDefault(_ left: Double?, _ firstLine: Double?, _ index: Int) -> Bool {
        guard let left, let firstLine else { return false }
        return abs(left - Double(index + 1) * perLevel) < 0.01 && abs(firstLine + hanging) < 0.01
    }

    /// The text indent of an item's paragraph at the level: the level's and the paragraph's own on top of it.
    package static func itemLeft(_ level: NumberingLevel?, _ index: Int, _ style: ParagraphStyle) -> Double {
        left(level, index) + (style.leftIndent?.points ?? 0)
    }

    /// The first-line indent of an item's numbered paragraph: the paragraph's own, else the level's.
    package static func itemFirstLine(_ level: NumberingLevel?, _ style: ParagraphStyle) -> Double {
        style.firstLineIndent?.points ?? firstLine(level)
    }

    /// The document with the indents of its list paragraphs stated whole, for a format whose paragraph indent replaces
    /// the list level's instead of adding to it (ODT): a paragraph of an item that has a left or first-line indent of
    /// its own gets `itemLeft` and (the numbered one) `itemFirstLine`. Lists in the body, headers, footers, list items
    /// and table cells; without such a paragraph the document is returned itself.
    /// - Throws: `RegletError.validation` if a list references an unknown numbering definition.
    package static func whole(_ document: PortableDocument) throws -> PortableDocument {
        try restate(document, whole: true)
    }

    /// The reverse of `whole`, for a reader of such a format: a list paragraph's left indent becomes what it adds to
    /// its level's (none when that is nothing), a numbered one's first-line indent stays only where it differs from
    /// the level's.
    package static func relative(_ document: PortableDocument) throws -> PortableDocument {
        try restate(document, whole: false)
    }

    private static func restate(_ document: PortableDocument, whole: Bool) throws -> PortableDocument {
        let lookup = NumberingLookup(document.numbering)
        func band(_ band: HeaderFooter?) throws -> HeaderFooter? {
            guard let band else { return nil }
            let blocks = try self.blocks(band.blocks, lookup, whole)
            return same(blocks, band.blocks) ? band : HeaderFooter(blocks: blocks)
        }
        var changed = false
        let sections = try document.sections.map { section -> Section in
            let blocks = try self.blocks(section.blocks, lookup, whole)
            let header = try band(section.header), footer = try band(section.footer)
            let firstHeader = try band(section.firstHeader), firstFooter = try band(section.firstFooter)
            let evenHeader = try band(section.evenHeader), evenFooter = try band(section.evenFooter)
            if same(blocks, section.blocks), header === section.header, footer === section.footer,
               firstHeader === section.firstHeader, firstFooter === section.firstFooter,
               evenHeader === section.evenHeader, evenFooter === section.evenFooter { return section }
            changed = true
            return try Section(
                blocks: blocks, pageSize: section.pageSize, orientation: section.orientation,
                margins: section.margins, header: header, footer: footer, firstHeader: firstHeader,
                firstFooter: firstFooter, evenHeader: evenHeader, evenFooter: evenFooter,
                pageNumberStart: section.pageNumberStart, textColumns: section.textColumns,
                lineNumbering: section.lineNumbering, startType: section.startType,
                pageBorders: section.pageBorders,
                headerDistance: section.headerDistance, footerDistance: section.footerDistance,
                headerPushesBody: section.headerPushesBody,
                pageNumberFormat: section.pageNumberFormat)
        }
        return changed ? try document.with(sections: sections) : document
    }

    private static func same(_ a: [Block], _ b: [Block]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0 === $1 }
    }

    private static func blocks(_ blocks: [Block], _ lookup: NumberingLookup, _ whole: Bool) throws -> [Block] {
        let result = try blocks.map { block -> Block in
            if let list = block as? ListBlock { return try self.list(list, lookup, whole, 0) }
            if let table = block as? TableBlock { return try self.table(table, lookup, whole) }
            return block
        }
        return same(result, blocks) ? blocks : result
    }

    private static func list(_ list: ListBlock, _ lookup: NumberingLookup, _ whole: Bool, _ parentLevel: Int) throws -> Block {
        // The level follows the actual nesting; nestingLevel can increase it (as in the writers).
        let level = max(list.nestingLevel, parentLevel + 1)
        let index = min(max(level, 1), NumberingDefinition.maxLevels) - 1
        let spec = try lookup.level(list, level)
        var changed = false
        let items = try list.items.map { item -> ListItem in
            var numbered = true
            let blocks = try item.blocks.map { block -> Block in
                if let paragraph = block as? Paragraph {
                    var style = paragraph.style
                    if style.leftIndent != nil || (numbered && style.firstLineIndent != nil) {
                        if whole {
                            let left = try Length(points: itemLeft(spec, index, style))
                            let first = numbered ? try Length(points: itemFirstLine(spec, style)) : nil
                            style = style.copy {
                                $0.leftIndent = left
                                if let first { $0.firstLineIndent = first }
                            }
                        } else {
                            let added = (style.leftIndent?.points ?? left(spec, index)) - left(spec, index)
                            let keepsFirst = !(numbered && style.firstLineIndent.map { abs($0.points - firstLine(spec)) < 0.01 } == true)
                            let relative = abs(added) < 0.01 ? nil : try Length(points: added)
                            style = style.copy {
                                $0.leftIndent = relative
                                if !keepsFirst { $0.firstLineIndent = nil }
                            }
                        }
                    }
                    numbered = false
                    return style == paragraph.style ? paragraph
                        : Paragraph(inlines: paragraph.inlines, style: style, sourceStyleBase: paragraph.sourceStyleBase)
                }
                if let nested = block as? ListBlock { return try self.list(nested, lookup, whole, level) }
                return block
            }
            if same(blocks, item.blocks) { return item }
            changed = true
            return ListItem(blocks: blocks)
        }
        return changed ? try ListBlock(numberingName: list.numberingName, items: items, nestingLevel: list.nestingLevel) : list
    }

    private static func table(_ table: TableBlock, _ lookup: NumberingLookup, _ whole: Bool) throws -> Block {
        var changed = false
        let rows = try table.rows.map { row -> TableRow in
            var rowChanged = false
            let cells = try row.cells.map { cell -> TableCell in
                let blocks = try self.blocks(cell.blocks, lookup, whole)
                if same(blocks, cell.blocks) { return cell }
                rowChanged = true
                return try TableCell(blocks: blocks, alignment: cell.alignment, verticalAlignment: cell.verticalAlignment,
                                     columnSpan: cell.columnSpan, rowSpan: cell.rowSpan, background: cell.background,
                                     padding: cell.padding, paddingHorizontal: cell.paddingHorizontal,
                                     paddingVertical: cell.paddingVertical, borders: cell.borders)
            }
            guard rowChanged else { return row }
            changed = true
            return try TableRow(cells: cells, isHeader: row.isHeader, height: row.height, heightRule: row.heightRule,
                                keepTogether: row.keepTogether)
        }
        guard changed else { return table }
        return try TableBlock(rows: rows, columnWidths: table.columnWidths, border: table.border,
                              cellPadding: table.cellPadding, widthPercent: table.widthPercent,
                              style: table.style, cornerRadius: table.cornerRadius,
                              cellPaddingHorizontal: table.cellPaddingHorizontal,
                              cellPaddingVertical: table.cellPaddingVertical, leftIndent: table.leftIndent,
                              fixedColumnWidths: table.fixedColumnWidths,
                              columnWidthPercents: table.columnWidthPercents, autoFit: table.autoFit)
    }
}
