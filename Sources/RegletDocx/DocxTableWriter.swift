import Foundation
import RegletCore

/// Writes WordprocessingML tables (`w:tbl`) with grid, borders, cell margins,
/// spans, vertical merge and conditional (style) backgrounds.
enum DocxTableWriter {
    static func writeTableBlock(
        _ writer: XmlWriter,
        _ table: TableBlock,
        availableWidth: Int64,
        _ context: DocxWriteContext
    ) throws {
        let columns = TableLayout.logicalColumns(table)
        if columns == 0 { return }
        if let radius = table.cornerRadius, radius.points > 0 {
            try context.handler.report("DOCX: rounded table corners are not supported; the table is written with square corners.")
        }

        let availablePoints = Double(availableWidth) / 20.0
        let resolved = try TableLayout.resolveColumnWidthsWithPercent(
            table, columnCount: columns, availablePoints: availablePoints)
        var widths = [Int64](repeating: 0, count: columns)
        for column in 0..<columns {
            widths[column] = DocxXml.roundAway(resolved[column] * 20.0)
        }

        writer.startElement("w", "tbl", DocxConstants.wordprocessingML)
        writer.startElement("w", "tblPr", DocxConstants.wordprocessingML)
        if let style = table.style {
            writer.startElement("w", "tblStyle", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "val", style.name)
            writer.endElement()
        }

        writer.startElement("w", "tblW", DocxConstants.wordprocessingML)
        // Percent columns need a percent table, or Word measures them against an automatic width.
        if let percent = table.columnWidthPercents == nil ? table.widthPercent : table.widthPercent ?? 100 {
            DocxXml.wAttribute(writer, "w", DocxXml.roundAway(percent * 50.0))
            DocxXml.wAttribute(writer, "type", "pct")
        } else {
            DocxXml.wAttribute(writer, "w", Int64(0))
            DocxXml.wAttribute(writer, "type", "auto")
        }
        writer.endElement()

        if let leftIndent = table.leftIndent {
            writer.startElement("w", "tblInd", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "w", DocxXml.twips(leftIndent))
            DocxXml.wAttribute(writer, "type", "dxa")
            writer.endElement()
        }
        writeTableBorders(writer, table.border ?? table.style?.border)
        if table.fixedColumnWidths || TableLayout.usesAutoFit(table) {
            writer.startElement("w", "tblLayout", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "type", table.fixedColumnWidths ? "fixed" : "autofit")
            writer.endElement()
        }
        writeTableCellMargins(writer, "tblCellMar", TableLayout.cellPadding(table, nil))
        if let style = table.style {
            let firstRow = table.rows.first?.isHeader == true
            let lastRow = style.lastRow != nil || style.lastRowBackground != nil
            let firstColumn = style.firstColumn != nil || style.firstColumnBackground != nil
            let lastColumn = style.lastColumn != nil || style.lastColumnBackground != nil
            let look = 0x400 | (firstRow ? 0x20 : 0) | (lastRow ? 0x40 : 0)
                | (firstColumn ? 0x80 : 0) | (lastColumn ? 0x100 : 0)
            writer.startElement("w", "tblLook", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "val", String(format: "%04X", look))
            DocxXml.wAttribute(writer, "firstRow", firstRow ? "1" : "0")
            DocxXml.wAttribute(writer, "lastRow", lastRow ? "1" : "0")
            DocxXml.wAttribute(writer, "firstColumn", firstColumn ? "1" : "0")
            DocxXml.wAttribute(writer, "lastColumn", lastColumn ? "1" : "0")
            DocxXml.wAttribute(writer, "noHBand", "0")
            DocxXml.wAttribute(writer, "noVBand", "1")
            writer.endElement()
        }
        writer.endElement()

        writer.startElement("w", "tblGrid", DocxConstants.wordprocessingML)
        for width in widths {
            writer.startElement("w", "gridCol", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "w", width)
            writer.endElement()
        }
        writer.endElement()

        var rowIndex = 0
        var remaining = [Int](repeating: 0, count: widths.count)
        var coveredSpans = remaining
        for row in table.rows {
            let conditional = row.isHeader
                ? table.style?.headerBackground
                : TableConditionalStyle.isBanded(table, rowIndex: rowIndex) ? table.style?.bandBackground : nil
            try writeTableRow(
                writer, row, widths: widths, table, context,
                conditionalBackground: conditional, remaining: &remaining, coveredSpans: &coveredSpans,
                isLastRow: rowIndex == table.rows.count - 1)
            rowIndex += 1
        }

        writer.endElement()
    }

    static func writeTableBorders(_ writer: XmlWriter, _ border: ParagraphBorder?) {
        writer.startElement("w", "tblBorders", DocxConstants.wordprocessingML)
        for side in ["top", "left", "bottom", "right", "insideH", "insideV"] {
            writer.startElement("w", side, DocxConstants.wordprocessingML)
            if border?.style == BorderStyle.none {
                DocxXml.wAttribute(writer, "val", "nil")
            } else if let border {
                DocxXml.wAttribute(writer, "val", DocxContentWriter.borderValue(border.style))
                DocxXml.wAttribute(writer, "sz", DocxXml.eighthPoints(border.width))
                DocxXml.wAttribute(writer, "space", "0")
                DocxXml.wAttribute(writer, "color", DocxXml.hexColor(border.color))
            } else {
                DocxXml.wAttribute(writer, "val", "single")
                DocxXml.wAttribute(
                    writer, "sz", DocxXml.eighthPoints(Typography.tableBorderWidth))
                DocxXml.wAttribute(writer, "space", "0")
                DocxXml.wAttribute(writer, "color", "auto")
            }
            writer.endElement()
        }
        writer.endElement()
    }

    static func writeTableCellMargins(_ writer: XmlWriter, _ element: String, _ padding: (horizontal: Length, vertical: Length)) {
        writer.startElement("w", element, DocxConstants.wordprocessingML)
        let vertical = DocxXml.twips(padding.vertical)
        let horizontal = DocxXml.twips(padding.horizontal)
        writeCellMargin(writer, "top", vertical)
        writeCellMargin(writer, "left", horizontal)
        writeCellMargin(writer, "bottom", vertical)
        writeCellMargin(writer, "right", horizontal)
        writer.endElement()
    }

    private static func writeCellMargin(_ writer: XmlWriter, _ side: String, _ twips: Int64) {
        writer.startElement("w", side, DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "w", twips)
        DocxXml.wAttribute(writer, "type", "dxa")
        writer.endElement()
    }

    private static func writeTableRow(
        _ writer: XmlWriter,
        _ row: TableRow,
        widths: [Int64],
        _ table: TableBlock,
        _ context: DocxWriteContext,
        conditionalBackground: Color?,
        remaining: inout [Int],
        coveredSpans: inout [Int],
        isLastRow: Bool
    ) throws {
        writer.startElement("w", "tr", DocxConstants.wordprocessingML)

        if row.isHeader || row.height != nil || row.keepTogether {
            writer.startElement("w", "trPr", DocxConstants.wordprocessingML)
            if row.keepTogether { DocxXml.empty(writer, "cantSplit") }
            if row.isHeader { DocxXml.empty(writer, "tblHeader") }
            if let height = row.height {
                writer.startElement("w", "trHeight", DocxConstants.wordprocessingML)
                DocxXml.wAttribute(writer, "val", DocxXml.twips(height))
                DocxXml.wAttribute(writer, "hRule", row.heightRule == .exactly ? "exact" : "atLeast")
                writer.endElement()
            }
            writer.endElement()
        }

        var cellIndex = 0
        var column = 0
        while column < widths.count {
            if remaining[column] > 0 {
                // The continuation spans the same columns as the cell it continues.
                let covered = min(max(coveredSpans[column], 1), widths.count - column)
                for offset in 0..<covered { remaining[column + offset] = max(0, remaining[column + offset] - 1) }
                writeMergedCell(
                    writer, widths[column..<(column + covered)].reduce(0, +), span: covered, widths.reduce(0, +), table)
                column += covered
                continue
            }
            if cellIndex >= row.cells.count {
                column += 1
                continue
            }

            let cell = row.cells[cellIndex]
            cellIndex += 1
            let span = min(cell.columnSpan, max(1, widths.count - column))
            var width: Int64 = 0
            for index in 0..<span {
                width += widths[min(column + index, widths.count - 1)]
            }

            if cell.rowSpan > 1 {
                coveredSpans[column] = span
                for offset in 0..<span where column + offset < widths.count {
                    remaining[column + offset] = cell.rowSpan - 1
                }
            }

            var styleBackground = conditionalBackground
            if !row.isHeader && column == 0, let firstColumn = table.style?.firstColumnBackground {
                styleBackground = firstColumn
            } else if !row.isHeader && column + span - 1 == widths.count - 1,
                      let lastColumn = table.style?.lastColumnBackground {
                styleBackground = lastColumn
            }
            if isLastRow && !row.isHeader, let lastRowBackground = table.style?.lastRowBackground {
                styleBackground = lastRowBackground
            }

            try writeTableCell(
                writer, cell, width: width, tableWidth: widths.reduce(0, +), span: span, table, context,
                conditionalBackground: styleBackground, restart: cell.rowSpan > 1)
            column += span
        }

        writer.endElement()
    }

    /// A cell's `w:tcW`: twips, or fiftieths of a percent of the table for percent columns.
    private static func writeCellWidth(_ writer: XmlWriter, _ width: Int64, _ tableWidth: Int64, _ table: TableBlock) {
        writer.startElement("w", "tcW", DocxConstants.wordprocessingML)
        if TableLayout.usesAutoFit(table) {
            // Word sizes the columns by their content; the grid holds only a first estimate.
            DocxXml.wAttribute(writer, "w", "0")
            DocxXml.wAttribute(writer, "type", "auto")
        } else if table.columnWidthPercents != nil && tableWidth > 0 {
            DocxXml.wAttribute(writer, "w", DocxXml.roundAway(Double(width) * 5000.0 / Double(tableWidth)))
            DocxXml.wAttribute(writer, "type", "pct")
        } else {
            DocxXml.wAttribute(writer, "w", width)
            DocxXml.wAttribute(writer, "type", "dxa")
        }
        writer.endElement()
    }

    private static func writeMergedCell(_ writer: XmlWriter, _ width: Int64, span: Int, _ tableWidth: Int64, _ table: TableBlock) {
        writer.startElement("w", "tc", DocxConstants.wordprocessingML)
        writer.startElement("w", "tcPr", DocxConstants.wordprocessingML)
        writeCellWidth(writer, width, tableWidth, table)
        if span > 1 {
            writer.startElement("w", "gridSpan", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "val", String(span))
            writer.endElement()
        }
        DocxXml.empty(writer, "vMerge")
        writer.endElement()
        writer.startElement("w", "p", DocxConstants.wordprocessingML)
        writer.endElement()
        writer.endElement()
    }

    private static func writeTableCell(
        _ writer: XmlWriter,
        _ cell: TableCell,
        width: Int64,
        tableWidth: Int64,
        span: Int,
        _ table: TableBlock,
        _ context: DocxWriteContext,
        conditionalBackground: Color?,
        restart: Bool = false
    ) throws {
        writer.startElement("w", "tc", DocxConstants.wordprocessingML)

        writer.startElement("w", "tcPr", DocxConstants.wordprocessingML)
        writeCellWidth(writer, width, tableWidth, table)

        if span > 1 {
            DocxXml.val(writer, "gridSpan", String(span))
        }
        if restart {
            writer.startElement("w", "vMerge", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "val", "restart")
            writer.endElement()
        }
        if let cellBorders = cell.borders {
            writeCellBorders(writer, cellBorders)
        }
        if let background = cell.background ?? conditionalBackground {
            writer.startElement("w", "shd", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "val", "clear")
            DocxXml.wAttribute(writer, "color", "auto")
            DocxXml.wAttribute(writer, "fill", DocxXml.hexColor(background))
            writer.endElement()
        }
        if (cell.padding ?? cell.paddingHorizontal ?? cell.paddingVertical ?? table.cellPadding
            ?? table.cellPaddingHorizontal ?? table.cellPaddingVertical) != nil {
            writeTableCellMargins(writer, "tcMar", TableLayout.cellPadding(table, cell))
        }
        if cell.verticalAlignment != .top {
            DocxXml.val(writer, "vAlign", cell.verticalAlignment == .center ? "center" : "bottom")
        }
        writer.endElement()

        // Lists in cells start again at the top level; cells are compact.
        let parentLevel = context.listLevel
        context.listLevel = 0
        let scope = context.spacing.enterCompact()

        for block in cell.blocks {
            switch block {
            case let paragraph as Paragraph:
                let resolved = ParagraphStyleResolver.tryResolve(
                    paragraph.style, sourceBase: paragraph.sourceStyleBase,
                    styles: context.styles, sourceStyles: context.sourceStyles)
                try DocxContentWriter.writeParagraph(
                    writer, TableLayout.cellParagraphStyle(resolved.effective, cell: cell),
                    paragraph.inlines, context, compact: true, inheritedBase: resolved.inheritedBase)
            case let heading as Heading:
                try DocxContentWriter.writeParagraph(
                    writer, TableLayout.cellParagraphStyle(heading.style, cell: cell),
                    heading.inlines, context)
            case let equation as Equation where context.bandName == nil:
                // LibreOffice drops an m:oMathPara that is the only content of a paragraph in a table cell; an empty
                // run before it keeps the formula (Word shows the same either way).
                try DocxMath.write(writer, equation, leadingEmptyRun: true)
            default:
                try DocxContentWriter.writeBlock(
                    writer, block, availableWidth: width, context)
            }
        }

        context.listLevel = parentLevel
        _ = scope

        // ECMA-376 requires that a cell ends with a paragraph (also after a
        // nested table or an empty list).
        if !ClosingParagraph.endsWithParagraph(cell.blocks, inBand: context.bandName != nil) {
            writer.startElement("w", "p", DocxConstants.wordprocessingML)
            writer.endElement()
        }

        writer.endElement()
    }

    private static func writeCellBorders(_ writer: XmlWriter, _ borders: ParagraphBorders) {
        writer.startElement("w", "tcBorders", DocxConstants.wordprocessingML)
        writeCellBorder(writer, "top", borders.top)
        writeCellBorder(writer, "left", borders.left)
        writeCellBorder(writer, "bottom", borders.bottom)
        writeCellBorder(writer, "right", borders.right)
        writer.endElement()
    }

    static func writeCellBorder(_ writer: XmlWriter, _ side: String, _ border: ParagraphBorder?) {
        guard let border else { return }
        writer.startElement("w", side, DocxConstants.wordprocessingML)
        if border.style == .none {
            DocxXml.wAttribute(writer, "val", "nil")
            writer.endElement()
            return
        }
        DocxXml.wAttribute(writer, "val", DocxContentWriter.borderValue(border.style))
        DocxXml.wAttribute(writer, "sz", DocxXml.eighthPoints(border.width))
        DocxXml.wAttribute(writer, "space", "0")
        DocxXml.wAttribute(writer, "color", DocxXml.hexColor(border.color))
        writer.endElement()
    }
}
