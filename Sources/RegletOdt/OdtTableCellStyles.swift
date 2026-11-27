import Foundation
import RegletCore

/// Collects and writes the automatic ODT cell, row and table styles for the
/// table features (vertical alignment, background, padding, borders, row height,
/// width in percent).
///
/// A cell without direct formatting keeps the fixed `Cell`/`CellR`/`CellU`/
/// `CellRU` styles; cells with direct formatting get their own style (`TC1`, …).
final class OdtTableCellStyles {
    private struct CellKey: Hashable {
        let background: Color?
        let padding: Padding?
        let borders: String
        let verticalAlignment: TableCellVerticalAlignment
        let area: TableStyleArea?
    }

    private struct Padding: Hashable {
        let horizontal: Double
        let vertical: Double
    }

    private struct RowKey: Hashable {
        let height: Double?
        let rule: TableRowHeightRule
        let keepTogether: Bool

        // A minimum height is for the content (as in Word), ODF's min-row-height for the whole row: the cells' top and
        // bottom padding and the table's grid above the row go into it. An exact height already includes both.
        init?(_ table: TableBlock, _ row: TableRow, lastRow: Bool) {
            guard row.height != nil || row.keepTogether else { return nil }
            height = row.height.map { row.heightRule != .exactly ? $0.points + OdtTableCellStyles.rowExtra(table, row, lastRow: lastRow) : $0.points }
            rule = row.heightRule
            keepTogether = row.keepTogether
        }
    }

    private struct TableKey: Hashable {
        let widthPercent: Double?
        let border: String
        let cellPaddingHorizontal: Double?
        let cellPaddingVertical: Double?
        let leftIndent: Double?
        let fixedWidth: Double?
        let parent: String

        var isEmpty: Bool {
            widthPercent == nil && border.isEmpty && cellPaddingHorizontal == nil && cellPaddingVertical == nil
                && leftIndent == nil && fixedWidth == nil
        }
    }

    // Insertion-ordered so the generated style names are deterministic
    // (dictionary iteration order is randomized in Swift).
    private var cells: [(key: CellKey, name: String)] = []
    private var rows: [(key: RowKey, name: String)] = []
    private var tables: [(key: TableKey, name: String)] = []
    private var cellLookup: [CellKey: String] = [:]
    private var rowLookup: [RowKey: String] = [:]
    private var tableLookup: [TableKey: String] = [:]
    private let cellStart: Int
    private let rowStart: Int
    private let tableStart: Int

    private init(cellStart: Int = 0, rowStart: Int = 0, tableStart: Int = 0) {
        self.cellStart = cellStart
        self.rowStart = rowStart
        self.tableStart = tableStart
    }

    /// Collects the styles of all tables in the given block groups.
    static func collect(
        _ groups: [[Block]], breaks: OdtBreakPlan,
        cellStart: Int = 0, rowStart: Int = 0, tableStart: Int = 0
    ) -> OdtTableCellStyles {
        let styles = OdtTableCellStyles(
            cellStart: cellStart, rowStart: rowStart, tableStart: tableStart)
        for blocks in groups {
            walk(blocks, breaks, styles)
        }
        return styles
    }

    /// An empty set (for writer passes without tables).
    static let empty = OdtTableCellStyles()

    private static let defaultCellKey = CellKey(
        background: nil, padding: nil, borders: "", verticalAlignment: .top, area: nil)

    /// Name of the cell style (default position style if there is no direct formatting).
    func cellStyleName(
        _ table: TableBlock, _ cell: TableCell, lastColumn: Bool, lastRow: Bool, background: Color?, area: TableStyleArea? = nil
    ) -> String {
        let key = Self.cellKeyOf(table, cell, background: background, area: area)
        if key == Self.defaultCellKey {
            return "Cell" + (lastColumn ? "R" : "") + (lastRow ? "U" : "")
        }
        return cellLookup[key] ?? "Cell"
    }

    /// Name of the row style, or nil if the row has neither a height nor keepTogether.
    func rowStyleName(_ table: TableBlock, _ row: TableRow, lastRow: Bool) -> String? {
        RowKey(table, row, lastRow: lastRow).flatMap { rowLookup[$0] }
    }

    /// What a row needs beyond its content minimum: the largest top and bottom padding of its cells, the table's grid
    /// above it (Word draws a cell's own border inside the row) and, in the table's last row, the widest border below it,
    /// which Word adds to the table and LibreOffice draws inside the row.
    // shortcut: the grid is the table's border, not a conditional area's; measure those when a styled table needs it.
    static func rowExtra(_ table: TableBlock, _ row: TableRow, lastRow: Bool) -> Double {
        let tableBorder = table.border ?? table.style?.border
        func width(_ border: ParagraphBorder?) -> Double {
            guard let border else { return Typography.tableBorderWidth.points }
            return border.style == .none ? 0 : border.width.points
        }
        let padding = row.cells.map { TableLayout.cellPadding(table, $0).vertical.points }.max()
            ?? TableLayout.cellPadding(table, nil).vertical.points
        let border = width(tableBorder)
        let below = lastRow ? row.cells.map { width($0.borders?.bottom ?? tableBorder) }.max() ?? width(tableBorder) : 0
        return 2 * padding + border + below
    }

    /// Name of the table style, or nil if the table has no width/border/padding.
    func tableStyleName(_ table: TableBlock, parent: String?) -> String? {
        let key = Self.tableKeyOf(table, parent: parent)
        return key.isEmpty ? nil : tableLookup[key]
    }

    // ODF has the padding only on the cells: a cell takes its own, or else the table's.
    private static func cellKeyOf(_ table: TableBlock, _ cell: TableCell, background: Color?, area: TableStyleArea?) -> CellKey {
        let (horizontal, vertical) = TableLayout.cellPadding(table, cell)
        let padding = horizontal != Typography.tableCellPaddingHorizontal || vertical != Typography.tableCellPaddingVertical
            ? Padding(horizontal: horizontal.points, vertical: vertical.points) : nil
        // A table without borders clears the default grid on every side of its cells (kept as a `.none` area border).
        let tableHasNoBorder = (table.border ?? table.style?.border)?.style == BorderStyle.none
        let border = area?.border != nil
            ? area?.border.flatMap { $0.style == .none ? nil : $0 }
            : tableHasNoBorder ? ParagraphBorder.none : nil
        let bold = area?.bold == true ? true : nil
        let italic = area?.italic == true ? true : nil
        let normalized = border != nil || bold != nil || italic != nil || area?.textColor != nil
            ? TableStyleArea(border: border, bold: bold, italic: italic, textColor: area?.textColor) : nil
        return CellKey(
            background: background,
            padding: padding,
            borders: bordersKey(cell.borders),
            verticalAlignment: cell.verticalAlignment, area: normalized)
    }

    private static func tableKeyOf(_ table: TableBlock, parent: String?) -> TableKey {
        TableKey(
            widthPercent: table.widthPercent,
            border: borderKey(table.border ?? table.style?.border),
            cellPaddingHorizontal: (table.cellPaddingHorizontal ?? table.cellPadding ?? table.style?.cellPadding)?.points,
            cellPaddingVertical: (table.cellPaddingVertical ?? table.cellPadding ?? table.style?.cellPadding)?.points,
            leftIndent: table.leftIndent?.points,
            fixedWidth: table.fixedColumnWidths && (table.columnWidths?.count ?? 0) > 0
                && table.columnWidths!.count == TableLayout.logicalColumns(table)
                ? table.columnWidths!.reduce(0) { $0 + $1.points } : nil,
            parent: parent ?? "")
    }

    private static func walk(_ blocks: [Block], _ breaks: OdtBreakPlan, _ styles: OdtTableCellStyles) {
        for block in blocks {
            switch block {
            case let list as ListBlock:
                for item in list.items {
                    walk(item.blocks, breaks, styles)
                }
            case let table as TableBlock:
                styles.registerTable(table, parent: breaks.tableStyleName(table))
                let columnCount = table.rows.isEmpty
                    ? 0
                    : table.rows.map { $0.cells.reduce(0) { $0 + max(1, $1.columnSpan) } }.max() ?? 0
                var rowIndex = 0
                for row in table.rows {
                    styles.registerRow(table, row, lastRow: rowIndex == table.rows.count - 1)
                    let style = table.style
                    var conditional = row.isHeader
                        ? style?.headerBackground
                        : TableConditionalStyle.isBanded(table, rowIndex: rowIndex) ? style?.bandBackground : nil
                    if rowIndex == table.rows.count - 1, !row.isHeader, let lastRow = style?.lastRowBackground {
                        conditional = lastRow
                    }

                    var column = 0
                    for cell in row.cells {
                        let span = max(1, cell.columnSpan)
                        var styleBackground = conditional
                        if !row.isHeader && column == 0, let firstColumn = style?.firstColumnBackground {
                            styleBackground = firstColumn
                        } else if !row.isHeader && column + span - 1 == columnCount - 1,
                                  let lastColumn = style?.lastColumnBackground {
                            styleBackground = lastColumn
                        }
                        let area = TableConditionalStyle.areaOf(table, style: style, row: row, rowIndex: rowIndex,
                                                                columnIndex: column, columnCount: columnCount)
                        styles.registerCell(table, cell, background: cell.background ?? styleBackground, area: area)
                        column += span
                    }
                    rowIndex += 1
                }

                for row in table.rows {
                    for cell in row.cells {
                        walk(cell.blocks, breaks, styles)
                    }
                }
            default:
                break
            }
        }
    }

    private func registerCell(_ table: TableBlock, _ cell: TableCell, background: Color?, area: TableStyleArea?) {
        let key = Self.cellKeyOf(table, cell, background: background, area: area)
        if key != Self.defaultCellKey && cellLookup[key] == nil {
            let name = "TC" + String(cellStart + cells.count + 1)
            cells.append((key, name))
            cellLookup[key] = name
        }
    }

    private func registerRow(_ table: TableBlock, _ row: TableRow, lastRow: Bool) {
        guard let key = RowKey(table, row, lastRow: lastRow) else { return }
        if rowLookup[key] == nil {
            let name = "TR" + String(rowStart + rows.count + 1)
            rows.append((key, name))
            rowLookup[key] = name
        }
    }

    private func registerTable(_ table: TableBlock, parent: String?) {
        let key = Self.tableKeyOf(table, parent: parent)
        if !key.isEmpty && tableLookup[key] == nil {
            let name = "TT" + String(tableStart + tables.count + 1)
            tables.append((key, name))
            tableLookup[key] = name
        }
    }

    /// Writes the collected cell, row and table styles.
    func write(_ writer: XmlWriter) {
        for entry in cells {
            writeCellStyle(writer, name: entry.name, key: entry.key)
        }
        for entry in rows {
            writeRowStyle(writer, name: entry.name, key: entry.key)
        }
        for entry in tables {
            writeTableStyle(writer, name: entry.name, key: entry.key)
        }
    }

    private func writeCellStyle(_ writer: XmlWriter, name: String, key: CellKey) {
        writer.startElement("style", "style", OdtNamespaces.style)
        writer.attribute("style", "name", OdtNamespaces.style, name)
        writer.attribute("style", "family", OdtNamespaces.style, "table-cell")
        writer.startElement("style", "table-cell-properties", OdtNamespaces.style)

        writer.attribute("style", "vertical-align", OdtNamespaces.style, Self.verticalAlignmentValue(key.verticalAlignment))

        if let background = key.background {
            writer.attribute("fo", "background-color", OdtNamespaces.fo, background.description)
        }

        let horizontal = key.padding?.horizontal ?? Typography.tableCellPaddingHorizontal.points
        let vertical = key.padding?.vertical ?? Typography.tableCellPaddingVertical.points
        for (side, value) in [("left", horizontal), ("right", horizontal), ("top", vertical), ("bottom", vertical)] {
            writer.attribute("fo", "padding-" + side, OdtNamespaces.fo, Self.pointsText(value))
        }

        var writtenSides = Set<String>()
        if !key.borders.isEmpty {
            for side in key.borders.split(separator: "|") {
                let parts = side.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
                if parts.count == 3 {
                    writtenSides.insert(String(parts[0]))
                    writer.attribute(
                        "fo", "border-" + parts[0], OdtNamespaces.fo,
                        parts[1] == "none" ? "none" : String(parts[1]) + " " + String(parts[2]))
                }
            }
        }

        let value = key.area?.border?.style == BorderStyle.none
            ? "none" : OdtAutomaticStyles.borderText(key.area?.border) ?? "0.5pt solid #000000"
        for side in ["top", "left", "bottom", "right"] where !writtenSides.contains(side) {
            writer.attribute("fo", "border-" + side, OdtNamespaces.fo, value)
        }

        writer.endElement()
        if let area = key.area, area.bold == true || area.italic == true || area.textColor != nil {
            writer.startElement("style", "text-properties", OdtNamespaces.style)
            if area.bold == true { writer.attribute("fo", "font-weight", OdtNamespaces.fo, "bold") }
            if area.italic == true { writer.attribute("fo", "font-style", OdtNamespaces.fo, "italic") }
            if let color = area.textColor { writer.attribute("fo", "color", OdtNamespaces.fo, color.description) }
            writer.endElement()
        }
        writer.endElement()
    }

    private func writeRowStyle(_ writer: XmlWriter, name: String, key: RowKey) {
        writer.startElement("style", "style", OdtNamespaces.style)
        writer.attribute("style", "name", OdtNamespaces.style, name)
        writer.attribute("style", "family", OdtNamespaces.style, "table-row")
        writer.startElement("style", "table-row-properties", OdtNamespaces.style)
        if let height = key.height {
            writer.attribute("style", key.rule == .exactly ? "row-height" : "min-row-height", OdtNamespaces.style, Self.pointsText(height))
            writer.attribute(
                "style", "use-optimal-row-height", OdtNamespaces.style,
                key.rule == .exactly ? "false" : "true")
        }
        if key.keepTogether { writer.attribute("fo", "keep-together", OdtNamespaces.fo, "always") }
        writer.endElement()
        writer.endElement()
    }

    private func writeTableStyle(_ writer: XmlWriter, name: String, key: TableKey) {
        writer.startElement("style", "style", OdtNamespaces.style)
        writer.attribute("style", "name", OdtNamespaces.style, name)
        writer.attribute("style", "family", OdtNamespaces.style, "table")
        if !key.parent.isEmpty {
            writer.attribute("style", "parent-style-name", OdtNamespaces.style, key.parent)
        }

        writer.startElement("style", "table-properties", OdtNamespaces.style)
        if let percent = key.widthPercent {
            writer.attribute("style", "rel-width", OdtNamespaces.style, Self.number(percent) + "%")
        }
        if !key.border.isEmpty {
            writer.attribute("reglet", "border", OdtNamespaces.reglet, key.border)
        }
        // ODF knows the cell padding only on the cells, so it is a Reglet attribute (read back by this library).
        if key.cellPaddingHorizontal == key.cellPaddingVertical, let padding = key.cellPaddingHorizontal {
            writer.attribute("reglet", "padding", OdtNamespaces.reglet, Self.pointsText(padding))
        } else {
            if let horizontal = key.cellPaddingHorizontal {
                writer.attribute("reglet", "padding-left", OdtNamespaces.reglet, Self.pointsText(horizontal))
            }
            if let vertical = key.cellPaddingVertical {
                writer.attribute("reglet", "padding-top", OdtNamespaces.reglet, Self.pointsText(vertical))
            }
        }
        if let fixedWidth = key.fixedWidth {
            writer.attribute("style", "width", OdtNamespaces.style, Self.pointsText(fixedWidth))
        }
        if key.leftIndent != nil || key.fixedWidth != nil {
            // LibreOffice honours the left margin and a width past the margin only for a left-aligned table.
            writer.attribute("table", "align", OdtNamespaces.table, "left")
        }
        if let leftIndent = key.leftIndent {
            writer.attribute("fo", "margin-left", OdtNamespaces.fo, Self.pointsText(leftIndent))
        }
        writer.endElement()
        writer.endElement()
    }

    private static func verticalAlignmentValue(_ alignment: TableCellVerticalAlignment) -> String {
        switch alignment {
        case .center: return "middle"
        case .bottom: return "bottom"
        default: return "top"
        }
    }

    private static func bordersKey(_ borders: ParagraphBorders?) -> String {
        guard let borders else { return "" }
        var parts: [String] = []
        func append(_ side: String, _ border: ParagraphBorder?) {
            guard let border else { return }
            if border.style == .none {
                parts.append(side + ":none:")
                return
            }
            parts.append(
                side + ":" + pointsText(border.width.points) + ":"
                    + OdtAutomaticStyles.borderStyleValue(border.style) + " " + border.color.description)
        }
        append("top", borders.top)
        append("right", borders.right)
        append("bottom", borders.bottom)
        append("left", borders.left)
        return parts.joined(separator: "|")
    }

    private static func borderKey(_ border: ParagraphBorder?) -> String {
        guard let border, border.style != .none else { return "" }
        return pointsText(border.width.points) + " "
            + OdtAutomaticStyles.borderStyleValue(border.style) + " " + border.color.description
    }

    static func pointsText(_ points: Double) -> String { OdtFormat.points(points) }

    static func number(_ value: Double) -> String { OdtFormat.number(value) }
}
