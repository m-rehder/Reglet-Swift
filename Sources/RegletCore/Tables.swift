/// A table cell.
public final class TableCell {
    /// The largest column or row span (1000). The writers lay out a span cell by cell, so an unbounded span from a
    /// file (two billion) kept them busy indefinitely (like .NET `TableCell.MaxSpan`).
    public static let maxSpan = 1000

    /// The blocks of the cell.
    public let blocks: [Block]
    /// Horizontal alignment of the cell content.
    public let alignment: TextAlignment
    /// Vertical alignment of the cell content.
    public let verticalAlignment: TableCellVerticalAlignment
    /// Number of spanned columns (default 1).
    public let columnSpan: Int
    /// Number of spanned rows (default 1).
    public let rowSpan: Int
    /// Background color of the cell; nil means none.
    public let background: Color?
    /// Padding of the cell; nil means the table spacing.
    public let padding: Length?
    /// Left and right padding of this cell; overrides `padding` on those sides.
    public let paddingHorizontal: Length?
    /// Top and bottom padding of this cell; overrides `padding` on those sides.
    public let paddingVertical: Length?
    /// Custom cell borders; nil means the table borders.
    public let borders: ParagraphBorders?

    /// Creates a cell with a paragraph from the specified text.
    public init(_ text: String) {
        self.blocks = [Paragraph(TextRun(text: text))]
        self.alignment = .left
        self.verticalAlignment = .top
        self.columnSpan = 1
        self.rowSpan = 1
        self.background = nil
        self.padding = nil
        self.paddingHorizontal = nil
        self.paddingVertical = nil
        self.borders = nil
    }

    /// Creates a cell with exactly one block.
    public convenience init(block: Block) throws {
        try self.init(blocks: [block])
    }

    /// Creates a cell with several blocks.
    /// - Throws: if a span is smaller than 1 or the padding is negative.
    public init(
        blocks: [Block],
        alignment: TextAlignment = .left,
        verticalAlignment: TableCellVerticalAlignment = .top,
        columnSpan: Int = 1,
        rowSpan: Int = 1,
        background: Color? = nil,
        padding: Length? = nil,
        paddingHorizontal: Length? = nil,
        paddingVertical: Length? = nil,
        borders: ParagraphBorders? = nil
    ) throws {
        guard (1...Self.maxSpan).contains(columnSpan) else {
            throw RegletError.invalidArgument("Column span must be between 1 and 1000.")
        }
        guard (1...Self.maxSpan).contains(rowSpan) else {
            throw RegletError.invalidArgument("Row span must be between 1 and 1000.")
        }
        for value in [padding, paddingHorizontal, paddingVertical] {
            if let value, value.points < 0 { throw RegletError.invalidArgument("Cell padding must not be negative.") }
        }
        self.blocks = blocks
        self.alignment = alignment
        self.verticalAlignment = verticalAlignment
        self.columnSpan = columnSpan
        self.rowSpan = rowSpan
        self.background = background
        self.padding = padding
        self.paddingHorizontal = paddingHorizontal
        self.paddingVertical = paddingVertical
        self.borders = borders
    }
}

/// A table row.
public final class TableRow {
    /// The cells of the row.
    public let cells: [TableCell]
    /// Marks the row as a header row.
    public let isHeader: Bool
    /// Row height; nil means automatic. As in Word, a minimum height is for the content (the cells' top and
    /// bottom padding and the table's grid above the row come on top of it; ODT writes them into
    /// `style:min-row-height`), an exact height (`.exactly`) includes both.
    public let height: Length?
    /// Rule for the row height.
    public let heightRule: TableRowHeightRule
    /// Keeps the row on one page (Word's `w:cantSplit`, ODT's `fo:keep-together`): a row that does not
    /// fit at the bottom of a page moves whole to the next one. A row taller than a page is still split.
    public let keepTogether: Bool

    /// Creates a row from cells.
    /// - Throws: if the height is not positive.
    public init(
        cells: [TableCell],
        isHeader: Bool = false,
        height: Length? = nil,
        heightRule: TableRowHeightRule = .auto,
        keepTogether: Bool = false
    ) throws {
        if let height, height.points <= 0 {
            throw RegletError.invalidArgument("Row height must be positive.")
        }
        self.cells = cells
        self.isHeader = isHeader
        self.height = height
        self.heightRule = heightRule
        self.keepTogether = keepTogether
    }
}

/// A table with rows and optional column widths.
public final class TableBlock: Block {
    /// The rows of the table (header rows are marked).
    public let rows: [TableRow]
    /// Optional column widths; nil means automatic widths.
    public let columnWidths: [Length]?
    /// Borders of the table (all grid lines); nil means the default thin black grid (0.5 pt),
    /// `ParagraphBorder.none` means no borders.
    public let border: ParagraphBorder?
    /// Radius of the outer table corners; nil means square corners.
    public let cornerRadius: Length?
    /// Uniform cell padding; nil means the default spacing.
    public let cellPadding: Length?
    /// Left and right padding of the cells; overrides `cellPadding` on those sides.
    public let cellPaddingHorizontal: Length?
    /// Top and bottom padding of the cells; overrides `cellPadding` on those sides.
    public let cellPaddingVertical: Length?
    /// Moves the table and its borders from the left margin (Word's table indent); negative moves it
    /// into the margin, for example by the left cell padding so the text of the first column stands at
    /// the margin. nil means 0.
    public let leftIndent: Length?
    /// Keeps a full set of `columnWidths` even when it is wider than the text area, so the table runs
    /// into the right margin (Word's fixed table layout, `w:tblLayout w:type="fixed"`); a word wider than
    /// its column breaks inside. False, the default, shrinks such a table in proportion to the text width
    /// plus the room a negative `leftIndent` opens in the left margin, and, as Word's automatic layout,
    /// widens a column to its longest word, taking the room from the other columns in proportion.
    public let fixedColumnWidths: Bool
    /// Column widths in percent of the table width (Word's `w:tcW w:type="pct"`), for a table whose
    /// author does not know the text width; nil means none. When set, it replaces `columnWidths`: the
    /// writers turn it into widths from the section's text width (times `widthPercent`). Columns past
    /// the list share what is left of 100 percent equally; a full list that sums to less than 100 is
    /// stretched in proportion, as Word does.
    public let columnWidthPercents: [Double]?
    /// Distributes the columns by their content (Word's AutoFit to contents) when the table has neither
    /// `columnWidths` nor `columnWidthPercents`; ignored otherwise. A column gets at least its longest
    /// word and at most its text without line breaks; without `widthPercent` the table is only as wide
    /// as its content needs. DOCX writes Word's automatic layout, the PDF measures the cells, ODT reports
    /// it and writes equal columns. False, the default, gives equal columns.
    public let autoFit: Bool
    /// Table width in percent of the available width, up to 600 as in Word (above 100 the table runs
    /// into the right margin); nil means full width.
    public let widthPercent: Double?
    /// The largest `widthPercent`, Word's limit.
    package static let maxWidthPercent = 600.0
    /// Reusable table style; nil means none.
    public let style: TableStyle?

    /// Creates a table from rows.
    /// - Throws: if a column width is not positive or the width percent is out of range.
    public init(
        rows: [TableRow],
        columnWidths: [Length]? = nil,
        border: ParagraphBorder? = nil,
        cellPadding: Length? = nil,
        widthPercent: Double? = nil,
        style: TableStyle? = nil,
        cornerRadius: Length? = nil,
        cellPaddingHorizontal: Length? = nil,
        cellPaddingVertical: Length? = nil,
        leftIndent: Length? = nil,
        fixedColumnWidths: Bool = false,
        columnWidthPercents: [Double]? = nil,
        autoFit: Bool = false
    ) throws {
        if let columnWidthPercents,
           columnWidthPercents.contains(where: { !$0.isFinite || $0 <= 0 }) || columnWidthPercents.reduce(0, +) > 100 + 1e-9 {
            throw RegletError.invalidArgument("Column percents must be positive and sum to at most 100.")
        }
        if let columnWidths {
            if columnWidths.contains(where: { $0.points <= 0 }) {
                throw RegletError.invalidArgument("Column widths must be positive.")
            }
        }
        if let widthPercent, !widthPercent.isFinite || widthPercent <= 0 || widthPercent > Self.maxWidthPercent {
            throw RegletError.invalidArgument(
                "Table width must be between 0 and 600 percent.")
        }
        for value in [cellPadding, cellPaddingHorizontal, cellPaddingVertical] {
            if let value, value.points < 0 { throw RegletError.invalidArgument("Cell padding must not be negative.") }
        }
        if let leftIndent, !leftIndent.points.isFinite {
            throw RegletError.invalidArgument("The table indent must be finite.")
        }
        if let cornerRadius, cornerRadius.points < 0 {
            throw RegletError.invalidArgument("Corner radius must not be negative.")
        }
        self.rows = rows
        self.columnWidths = columnWidths
        self.border = border
        self.cornerRadius = cornerRadius
        self.cellPadding = cellPadding
        self.cellPaddingHorizontal = cellPaddingHorizontal
        self.cellPaddingVertical = cellPaddingVertical
        self.leftIndent = leftIndent
        self.fixedColumnWidths = fixedColumnWidths
        self.autoFit = autoFit
        self.columnWidthPercents = columnWidthPercents
        self.widthPercent = widthPercent
        self.style = style
    }
}
