/// Rebuilds the block tree of a document with changed inlines; unchanged parts keep their
/// identity, so an untouched document comes back as the same instance (FieldResolver,
/// DocumentSearch).
enum ModelRewriter {
    /// Applies `inlines` to every paragraph and heading, also in lists, table cells and, with
    /// `includeBands`, in headers and footers.
    static func rewrite(
        _ document: PortableDocument, includeBands: Bool, blockList: (([Block]) throws -> [Block])? = nil,
        _ inlines: @escaping ([Inline]) throws -> [Inline]
    ) throws -> PortableDocument {
        func same<T: AnyObject>(_ a: [T], _ b: [T]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { $0 === $1 } }
        func same(_ a: [Inline], _ b: [Inline]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { $0 === $1 } }
        func same(_ a: [Block], _ b: [Block]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { $0 === $1 } }
        func blocks(_ values: [Block]) throws -> [Block] {
            let mapped = try values.map { block -> Block in
                if let paragraph = block as? Paragraph {
                    let inner = try inlines(paragraph.inlines)
                    return same(inner, paragraph.inlines) ? paragraph
                        : Paragraph(inlines: inner, style: paragraph.style, sourceStyleBase: paragraph.sourceStyleBase)
                }
                if let heading = block as? Heading {
                    let inner = try inlines(heading.inlines)
                    return same(inner, heading.inlines) ? heading
                        : Heading(heading.level, inlines: inner, style: heading.style)
                }
                if let list = block as? ListBlock {
                    let items = try list.items.map { item -> ListItem in
                        let inner = try blocks(item.blocks)
                        return same(inner, item.blocks) ? item : ListItem(blocks: inner)
                    }
                    return try same(items, list.items) ? list
                        : ListBlock(numberingName: list.numberingName, items: items, nestingLevel: list.nestingLevel)
                }
                if let table = block as? TableBlock {
                    let rows = try table.rows.map { row -> TableRow in
                        let cells = try row.cells.map { cell -> TableCell in
                            let inner = try blocks(cell.blocks)
                            return try same(inner, cell.blocks) ? cell
                                : TableCell(blocks: inner, alignment: cell.alignment, verticalAlignment: cell.verticalAlignment,
                                            columnSpan: cell.columnSpan, rowSpan: cell.rowSpan, background: cell.background,
                                            padding: cell.padding, paddingHorizontal: cell.paddingHorizontal,
                                            paddingVertical: cell.paddingVertical, borders: cell.borders)
                        }
                        return try same(cells, row.cells) ? row
                            : TableRow(cells: cells, isHeader: row.isHeader, height: row.height, heightRule: row.heightRule,
                                       keepTogether: row.keepTogether)
                    }
                    return try same(rows, table.rows) ? table
                        : TableBlock(rows: rows, columnWidths: table.columnWidths, border: table.border,
                                     cellPadding: table.cellPadding, widthPercent: table.widthPercent,
                                     style: table.style, cornerRadius: table.cornerRadius,
                                     cellPaddingHorizontal: table.cellPaddingHorizontal,
                                     cellPaddingVertical: table.cellPaddingVertical, leftIndent: table.leftIndent,
                                     fixedColumnWidths: table.fixedColumnWidths,
                                     columnWidthPercents: table.columnWidthPercents, autoFit: table.autoFit)
                }
                return block
            }
            return try blockList?(mapped) ?? mapped
        }
        func band(_ value: HeaderFooter?) throws -> HeaderFooter? {
            guard let value, includeBands else { return value }
            let inner = try blocks(value.blocks)
            return same(inner, value.blocks) ? value : HeaderFooter(blocks: inner)
        }
        let sections = try document.sections.map { section -> Section in
            let inner = try blocks(section.blocks)
            let header = try band(section.header), footer = try band(section.footer)
            let firstHeader = try band(section.firstHeader), firstFooter = try band(section.firstFooter)
            let evenHeader = try band(section.evenHeader), evenFooter = try band(section.evenFooter)
            if same(inner, section.blocks), header === section.header,
               footer === section.footer, firstHeader === section.firstHeader, firstFooter === section.firstFooter,
               evenHeader === section.evenHeader, evenFooter === section.evenFooter { return section }
            return try Section(blocks: inner, pageSize: section.pageSize, orientation: section.orientation,
                               margins: section.margins, header: header, footer: footer,
                               firstHeader: firstHeader, firstFooter: firstFooter, evenHeader: evenHeader,
                               evenFooter: evenFooter, pageNumberStart: section.pageNumberStart,
                               textColumns: section.textColumns, lineNumbering: section.lineNumbering,
                               startType: section.startType, pageBorders: section.pageBorders,
                               headerDistance: section.headerDistance, footerDistance: section.footerDistance,
                               headerPushesBody: section.headerPushesBody,
                               pageNumberFormat: section.pageNumberFormat)
        }
        return try same(sections, document.sections) ? document : document.with(sections: sections)
    }

    /// The blocks of a section (with nested list and table blocks), then those of its headers and footers.
    static func blocks(of section: Section) -> [Block] {
        func expand(_ block: Block) -> [Block] {
            var result = [block]
            if let table = block as? TableBlock {
                for row in table.rows { for cell in row.cells { result += cell.blocks.flatMap(expand) } }
            } else if let list = block as? ListBlock {
                for item in list.items { result += item.blocks.flatMap(expand) }
            }
            return result
        }
        let bands = [section.header, section.footer, section.firstHeader, section.firstFooter, section.evenHeader, section.evenFooter]
        return section.blocks.flatMap(expand) + bands.compactMap { $0 }.flatMap { $0.blocks.flatMap(expand) }
    }
}
