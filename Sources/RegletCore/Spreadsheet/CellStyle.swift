/// The formatting of a worksheet cell (ADR-0043). The writer checks the ranges (indent, font size).
public struct CellStyle: Hashable, Sendable {
    /// No formatting: the workbook's default font, no fill, no border, General format.
    public static let `default` = CellStyle()

    /// The font; `CellFont.default` keeps the workbook's.
    public var font: CellFont
    /// A solid background; nil means none.
    public var fill: Color?
    /// The borders of the cell's four sides.
    public var border: CellBorders
    /// Horizontal alignment; General aligns text left and numbers right.
    public var horizontalAlignment: CellHorizontalAlignment
    /// Vertical alignment; Excel's default is bottom.
    public var verticalAlignment: CellVerticalAlignment
    /// Wraps text onto several lines inside the cell.
    public var wrapText: Bool
    /// Indent in Excel's steps (about three characters each), 0–250; 0 means none. Excel indents only left or right
    /// aligned cells, so the writer aligns an indented cell with `.general` alignment to the left.
    public var indent: Int
    /// An Excel number format code, such as `#,##0.00` or `m/d/yyyy`; nil means General.
    public var numberFormat: String?

    public init(
        font: CellFont = .default, fill: Color? = nil, border: CellBorders = .none,
        horizontalAlignment: CellHorizontalAlignment = .general, verticalAlignment: CellVerticalAlignment = .bottom,
        wrapText: Bool = false, indent: Int = 0, numberFormat: String? = nil
    ) {
        self.font = font
        self.fill = fill
        self.border = border
        self.horizontalAlignment = horizontalAlignment
        self.verticalAlignment = verticalAlignment
        self.wrapText = wrapText
        self.indent = indent
        self.numberFormat = numberFormat
    }
}

/// The font of a cell or of a rich-text run; a nil property keeps the workbook's default.
public struct CellFont: Hashable, Sendable {
    /// The workbook's default font (Calibri 11 when written).
    public static let `default` = CellFont()

    /// The font family; nil keeps the default.
    public var name: String?
    /// The size in points, 1–409; nil keeps the default.
    public var size: Double?
    public var bold: Bool
    public var italic: Bool
    /// The text colour; nil keeps the default (automatic).
    public var color: Color?

    public init(name: String? = nil, size: Double? = nil, bold: Bool = false, italic: Bool = false, color: Color? = nil) {
        self.name = name
        self.size = size
        self.bold = bold
        self.italic = italic
        self.color = color
    }
}

/// The borders of a cell's four sides; a nil side has none.
public struct CellBorders: Hashable, Sendable {
    /// No borders.
    public static let none = CellBorders()

    /// The same line on all four sides.
    public static func all(_ line: CellBorderLine) -> CellBorders { CellBorders(top: line, bottom: line, left: line, right: line) }

    public var top: CellBorderLine?
    public var bottom: CellBorderLine?
    public var left: CellBorderLine?
    public var right: CellBorderLine?

    public init(top: CellBorderLine? = nil, bottom: CellBorderLine? = nil, left: CellBorderLine? = nil, right: CellBorderLine? = nil) {
        self.top = top
        self.bottom = bottom
        self.left = left
        self.right = right
    }
}

/// One border line of a cell.
public struct CellBorderLine: Hashable, Sendable {
    /// Thin, medium or thick.
    public var style: CellBorderStyle
    /// The colour; nil means automatic (black).
    public var color: Color?

    public init(_ style: CellBorderStyle, color: Color? = nil) {
        self.style = style
        self.color = color
    }
}

/// The weight of a cell border.
public enum CellBorderStyle: String, CaseIterable, Sendable {
    /// Thin (Excel's default line).
    case thin
    case medium
    case thick
}

/// Horizontal alignment in a cell.
public enum CellHorizontalAlignment: String, CaseIterable, Sendable {
    /// Text left, numbers right.
    case general
    case left
    case center
    case right
}

/// Vertical alignment in a cell.
public enum CellVerticalAlignment: String, CaseIterable, Sendable {
    /// Bottom (Excel's default).
    case bottom
    case top
    case center
}
