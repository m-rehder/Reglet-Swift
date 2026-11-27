/// Conditional formatting for cells in a table area.
public struct TableStyleArea: Hashable, Sendable {
    /// Border applied to cells in the area.
    public let border: ParagraphBorder?
    /// Bold text, or nil to leave it unchanged.
    public let bold: Bool?
    /// Italic text, or nil to leave it unchanged.
    public let italic: Bool?
    /// Text color, or nil to leave it unchanged.
    public let textColor: Color?

    /// Creates conditional cell formatting.
    public init(border: ParagraphBorder? = nil, bold: Bool? = nil,
                italic: Bool? = nil, textColor: Color? = nil) {
        self.border = border
        self.bold = bold
        self.italic = italic
        self.textColor = textColor
    }
}

/// A reusable table style: borders, cell padding, a header row background and
/// a banded-row background. The direct values on `TableBlock` override the
/// style.
public struct TableStyle: Hashable, Sendable {
    /// Style name; used as the DOCX style ID and the ODT style name.
    public let name: String
    /// Borders of the grid; nil means no borders.
    public let border: ParagraphBorder?
    /// Cell padding; nil means the default spacing.
    public let cellPadding: Length?
    /// Background of the header rows; nil means none.
    public let headerBackground: Color?
    /// Background of the banded (alternating) rows; nil means none.
    public let bandBackground: Color?
    /// Background of the first column; nil means none.
    public let firstColumnBackground: Color?
    /// Background of the last column; nil means none.
    public let lastColumnBackground: Color?
    /// Background of the last row; nil means none.
    public let lastRowBackground: Color?
    /// Conditional formatting for header rows.
    public let headerRow: TableStyleArea?
    /// Conditional formatting for banded rows.
    public let bandRow: TableStyleArea?
    /// Conditional formatting for the first column.
    public let firstColumn: TableStyleArea?
    /// Conditional formatting for the last column.
    public let lastColumn: TableStyleArea?
    /// Conditional formatting for the last row.
    public let lastRow: TableStyleArea?

    /// Creates a table style.
    /// - Throws: `RegletError.invalidArgument` if the name is empty or
    ///   the padding is negative.
    public init(
        name: String,
        border: ParagraphBorder? = nil,
        cellPadding: Length? = nil,
        headerBackground: Color? = nil,
        bandBackground: Color? = nil,
        firstColumnBackground: Color? = nil,
        lastColumnBackground: Color? = nil,
        lastRowBackground: Color? = nil,
        headerRow: TableStyleArea? = nil,
        bandRow: TableStyleArea? = nil,
        firstColumn: TableStyleArea? = nil,
        lastColumn: TableStyleArea? = nil,
        lastRow: TableStyleArea? = nil
    ) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The table style name must not be empty.")
        }
        if let cellPadding, cellPadding.points < 0 {
            throw RegletError.invalidArgument("Cell padding must not be negative.")
        }
        self.name = name
        self.border = border
        self.cellPadding = cellPadding
        self.headerBackground = headerBackground
        self.bandBackground = bandBackground
        self.firstColumnBackground = firstColumnBackground
        self.lastColumnBackground = lastColumnBackground
        self.lastRowBackground = lastRowBackground
        self.headerRow = headerRow
        self.bandRow = bandRow
        self.firstColumn = firstColumn
        self.lastColumn = lastColumn
        self.lastRow = lastRow
    }
}

/// The conditional table formats: header row, banded rows, last row and
/// first/last column. The bandwidth counts the data rows (leading header rows
/// excluded), so a table with and without a header starts banding on its first
/// data row.
package enum TableConditionalStyle {
    package static func areaOf(_ table: TableBlock, style: TableStyle?, row: TableRow,
                               rowIndex: Int, columnIndex: Int, columnCount: Int) -> TableStyleArea? {
        guard let style else { return nil }
        if row.isHeader { return style.headerRow }
        if rowIndex == table.rows.count - 1, let area = style.lastRow { return area }
        if isBanded(table, rowIndex: rowIndex), let area = style.bandRow { return area }
        if columnIndex == 0, let area = style.firstColumn { return area }
        if columnIndex == columnCount - 1, let area = style.lastColumn { return area }
        return nil
    }
    /// Whether the data row at `rowIndex` carries the band background.
    package static func isBanded(_ table: TableBlock, rowIndex: Int) -> Bool {
        guard rowIndex >= 0, rowIndex < table.rows.count, !table.rows[rowIndex].isHeader else {
            return false
        }
        var headerCount = 0
        while headerCount < table.rows.count && table.rows[headerCount].isHeader {
            headerCount += 1
        }
        return (rowIndex - headerCount) % 2 == 0
    }
}
