/// What a reader puts into a text box, which holds paragraphs, headings, form fields, lists and tables (ADR-0022).
package enum TextBoxContent {
    /// The text of a box as blocks it can hold: a picture stands in a paragraph of its own, and a box inside the box gives
    /// its blocks. `simplified` tells that something was flattened or left out.
    package static func flatten(_ blocks: [Block]) throws -> (blocks: [Block], simplified: Bool) {
        var simplified = false
        // The same holds inside the items of a list and the cells of a table in the box.
        func add(_ from: [Block]) throws -> [Block] {
            var result: [Block] = []
            for block in from {
                switch block {
                case is Paragraph, is Heading, is FormField:
                    result.append(block)
                    continue
                case let list as ListBlock:
                    let items = try list.items.map { ListItem(blocks: notEmpty(try add($0.blocks))) }
                    result.append(try ListBlock(numberingName: list.numberingName, items: items, nestingLevel: list.nestingLevel))
                    continue
                case let table as TableBlock:
                    result.append(try rebuild(table) { notEmpty(try add($0)) })
                    continue
                case let image as ImageBlock:
                    result.append(Paragraph(inlines: [InlineImage(image)]))
                    continue
                case let shape as DrawingShape: result.append(contentsOf: try add(shape.content ?? []))
                case let area as PositionedArea: result.append(contentsOf: try add(area.items))
                default: break
                }
                simplified = true
            }
            return result
        }
        let result = try add(blocks)
        return (result, simplified)
    }

    /// Whether blocks are what a text box holds: paragraphs, headings, form fields, and lists and tables of them.
    package static func holds(_ blocks: [Block]) -> Bool {
        blocks.allSatisfy { block in
            switch block {
            case is Paragraph, is Heading, is FormField: true
            case let list as ListBlock: list.items.allSatisfy { holds($0.blocks) }
            case let table as TableBlock: table.rows.allSatisfy { $0.cells.allSatisfy { holds($0.blocks) } }
            default: false
            }
        }
    }

    private static func notEmpty(_ blocks: [Block]) -> [Block] {
        blocks.isEmpty ? [Paragraph(inlines: [])] : blocks
    }

    private static func rebuild(_ table: TableBlock, _ blocks: ([Block]) throws -> [Block]) throws -> TableBlock {
        let rows = try table.rows.map { row in
            try TableRow(cells: row.cells.map { cell in
                try TableCell(blocks: blocks(cell.blocks), alignment: cell.alignment, verticalAlignment: cell.verticalAlignment,
                              columnSpan: cell.columnSpan, rowSpan: cell.rowSpan, background: cell.background,
                              padding: cell.padding, paddingHorizontal: cell.paddingHorizontal,
                              paddingVertical: cell.paddingVertical, borders: cell.borders)
            }, isHeader: row.isHeader, height: row.height, heightRule: row.heightRule, keepTogether: row.keepTogether)
        }
        return try TableBlock(rows: rows, columnWidths: table.columnWidths, border: table.border,
                              cellPadding: table.cellPadding, widthPercent: table.widthPercent,
                              style: table.style, cornerRadius: table.cornerRadius,
                              cellPaddingHorizontal: table.cellPaddingHorizontal,
                              cellPaddingVertical: table.cellPaddingVertical, leftIndent: table.leftIndent,
                              fixedColumnWidths: table.fixedColumnWidths,
                              columnWidthPercents: table.columnWidthPercents, autoFit: table.autoFit)
    }
}
