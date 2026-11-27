/// Central typography baseline used by all writers. Changes here affect the
/// same across formats.
public enum Typography {
    /// Line height relative to the font size for the PDF default fonts (WinAnsi).
    public static let lineHeightFactor = 1.2

    /// Default spacing after a paragraph when `ParagraphStyle.spaceAfter` is 0.
    /// List items (except the last paragraph of a list), table cells and
    /// headers/footers are compact and receive 0.
    public static let paragraphSpaceAfter = try! Length(points: 6)

    /// Obsolete: the amount by which Word in an older compatibility mode reduced the space before of the first
    /// paragraph after a section break. Word in compatibility mode 15 keeps the full space before after a section
    /// break and after a hard page break; the PDF and ODT writers do the same and no longer use this value.
    @available(*, deprecated, message: "Word in compatibility mode 15 keeps the full space before after a section break; Reglet no longer applies this reduction.")
    public static let spaceBeforeReductionAtSectionStart = try! Length(points: 6)

    /// Padding of a table cell left and right (Word default 108 twips).
    public static let tableCellPaddingHorizontal = try! Length(points: 5.4)

    /// Line width of the table borders (black, outer and inner).
    public static let tableBorderWidth = try! Length(points: 0.5)

    /// Padding of a table cell top and bottom.
    public static let tableCellPaddingVertical = Length.zero

    /// Distance of the header/footer from the sheet edge (Word default 0.5 inch).
    public static let headerFooterDistance = try! Length(inches: 0.5)

    /// Space before a heading.
    public static let headingSpaceBefore = try! Length(points: 12)

    /// Space after a heading.
    public static let headingSpaceAfter = try! Length(points: 6)

    private static let headingSizes: [Length] = [
        try! Length(points: 16),
        try! Length(points: 14),
        try! Length(points: 12),
        try! Length(points: 11),
        try! Length(points: 11),
        try! Length(points: 11),
    ]

    /// Font size of a heading of the specified level (1–6).
    public static func headingSize(_ level: HeadingLevel) -> Length {
        headingSizes[level.rawValue - 1]
    }
}

/// Shared rule of all writers for the spacing after a paragraph. Writers carry
/// a `ParagraphSpacing` state.
package final class ParagraphSpacing {
    private var listDepth = 0
    private var compactDepth = 0
    private var listEnd: Paragraph?

    package init() {}

    /// Whether a paragraph without an explicit `ParagraphStyle.spaceAfter` is written
    /// compact (0) instead of with the default spacing.
    package func isCompact(_ paragraph: Paragraph) -> Bool {
        compactDepth > 0 || (listDepth > 0 && paragraph !== listEnd)
    }

    /// Effective spacing after the paragraph in points.
    package func spaceAfter(_ paragraph: Paragraph) -> Double {
        Self.spaceAfter(paragraph.style, compact: isCompact(paragraph))
    }

    /// Effective spacing after a paragraph style in points: an explicit value (also 0) wins.
    package static func spaceAfter(_ style: ParagraphStyle, compact: Bool) -> Double {
        if let value = style.spaceAfter { return value.points }
        return compact ? 0 : Typography.paragraphSpaceAfter.points
    }

    /// Enters a list; the outermost list determines its last paragraph.
    package func enterList(_ list: ListBlock) -> Scope {
        let previous = listEnd
        if listDepth == 0 {
            listEnd = Self.lastParagraph(of: list)
        }
        listDepth += 1
        return Scope { [weak self] in
            guard let self else { return }
            self.listDepth -= 1
            self.listEnd = previous
        }
    }

    /// Enters a table cell or a header/footer (always compact).
    package func enterCompact() -> Scope {
        compactDepth += 1
        return Scope { [weak self] in
            guard let self else { return }
            self.compactDepth -= 1
        }
    }

    /// The paragraph that ends a list, or nil (e.g. it ends with a table).
    private static func lastParagraph(of list: ListBlock) -> Paragraph? {
        guard let lastItem = list.items.last else { return nil }
        guard let lastBlock = lastItem.blocks.last else { return nil }
        switch lastBlock {
        case let paragraph as Paragraph: return paragraph
        case let nested as ListBlock: return lastParagraph(of: nested)
        default: return nil
        }
    }

    /// Restores the previous state on deinit (RAII scope).
    package final class Scope {
        private let exit: () -> Void
        package init(_ exit: @escaping () -> Void) { self.exit = exit }
        deinit { exit() }
    }
}

/// Documented priority rule for column widths: explicit
/// `TableBlock.columnWidths` apply unchanged; the remaining columns share the
/// remaining available width equally. All values are in points.
package enum TableLayout {
    /// Paragraph style of a paragraph in a cell: a deviating cell alignment
    /// overrides the paragraph alignment; otherwise the paragraph's own
    /// alignment is kept.
    package static func cellParagraphStyle(_ style: ParagraphStyle, cell: TableCell) -> ParagraphStyle {
        cell.alignment == .left ? style : style.with(alignment: cell.alignment)
    }

    /// `TableBlock.columnWidthPercents` as points of `tableWidth`: listed columns take their share, the
    /// others split the rest of 100 percent equally, and the result is stretched to fill the table.
    package static func resolvePercentWidths(_ percents: [Double], columnCount: Int, tableWidth: Double) throws -> [Double] {
        if percents.count > columnCount {
            throw RegletError.invalidArgument("More column percents than table columns are specified.")
        }
        let listed = percents.reduce(0, +)
        let rest = columnCount > percents.count ? (100 - listed) / Double(columnCount - percents.count) : 0
        if columnCount > percents.count && rest <= 0 {
            throw RegletError.invalidArgument("Column percents of 100 leave no room for the remaining columns.")
        }
        let shares = (0..<columnCount).map { $0 < percents.count ? percents[$0] : rest }
        let total = shares.reduce(0, +)
        return shares.map { tableWidth * $0 / total }
    }

    /// The columns a table occupies: positions covered by a row span push the cells of a row to the
    /// right, so the widest row alone can be too few.
    package static func logicalColumns(_ table: TableBlock) -> Int {
        var covered: [Int] = []
        for row in table.rows {
            var column = 0
            for cell in row.cells {
                while column < covered.count && covered[column] > 0 { column += 1 }
                let end = column + max(1, cell.columnSpan)
                while column < end {
                    if column == covered.count { covered.append(0) }
                    covered[column] = cell.rowSpan
                    column += 1
                }
            }
            covered = covered.map { max(0, $0 - 1) }
        }
        return covered.count
    }

    /// The left/right and top/bottom padding of a cell (or, without one, of the table's cells): the
    /// cell's own values, then the table's, then its style's, then Word's defaults; a value for one
    /// axis wins over the uniform one.
    package static func cellPadding(_ table: TableBlock, _ cell: TableCell?) -> (horizontal: Length, vertical: Length) {
        let uniform = table.cellPadding ?? table.style?.cellPadding
        return (
            cell?.paddingHorizontal ?? cell?.padding ?? table.cellPaddingHorizontal ?? uniform ?? Typography.tableCellPaddingHorizontal,
            cell?.paddingVertical ?? cell?.padding ?? table.cellPaddingVertical ?? uniform ?? Typography.tableCellPaddingVertical)
    }

    package static func resolveColumnWidths(
        _ table: TableBlock,
        columnCount: Int,
        availablePoints: Double
    ) throws -> [Double] {
        guard columnCount >= 0 else {
            throw RegletError.invalidArgument("Column count must not be negative.")
        }
        var widths = [Double](repeating: 0, count: columnCount)
        guard columnCount > 0 else { return widths }
        guard availablePoints.isFinite, availablePoints > 0 else {
            throw RegletError.invalidArgument(
                "The available table width must be positive.")
        }
        if let percents = table.columnWidthPercents {
            return try resolvePercentWidths(percents, columnCount: columnCount, tableWidth: availablePoints)
        }

        let custom = table.columnWidths
        if let custom, !custom.isEmpty, custom.count > columnCount {
            throw RegletError.invalidArgument(
                "More column widths than table columns are specified.")
        }

        let explicitCount = min(custom?.count ?? 0, columnCount)
        var explicitTotal = 0.0
        for column in 0..<explicitCount {
            widths[column] = custom![column].points
            explicitTotal += widths[column]
        }

        // A full set wider than the text area is scaled down, as the percent width does: a read table
        // exceeds it by twip or centimetre rounding, a Word table may reach into the margin. Fixed widths are kept.
        if explicitCount == columnCount && table.fixedColumnWidths { return widths }
        // A negative indent moves the table into the left margin; that room is free for a full set of widths.
        let room = availablePoints - min(0, table.leftIndent?.points ?? 0)
        if explicitCount == columnCount && explicitTotal > availablePoints {
            let factor = min(1, room / explicitTotal)
            return widths.map { $0 * factor }
        }

        if explicitTotal > availablePoints
            || (explicitTotal == availablePoints && explicitCount < columnCount) {
            throw RegletError.invalidArgument(
                "Explicit column widths leave no room for the table.")
        }

        let remainingColumns = columnCount - explicitCount
        if remainingColumns > 0 {
            let equal = (availablePoints - explicitTotal) / Double(remainingColumns)
            for column in explicitCount..<columnCount {
                widths[column] = equal
            }
        }
        return widths
    }

    /// Whether the columns of `table` are distributed by their content.
    package static func usesAutoFit(_ table: TableBlock) -> Bool {
        table.autoFit && table.columnWidths == nil && table.columnWidthPercents == nil
    }

    /// Content-based column widths (the automatic table layout of CSS, close to Word's AutoFit): every
    /// column gets its minimum (longest word plus padding); room beyond that goes to the columns in
    /// proportion to what they still want up to their maximum (text without line breaks). With `fill`
    /// the table always takes `available`, else it is only as wide as its maximums. Minimums wider than
    /// the room are scaled down.
    package static func autoFitWidths(_ minimum: [Double], _ maximum: [Double], available: Double, fill: Bool) -> [Double] {
        let columns = minimum.count
        let low = minimum.reduce(0, +)
        let high = maximum.reduce(0, +)
        if columns == 0 || high <= 0 { return Array(repeating: columns == 0 ? 0 : available / Double(columns), count: columns) }
        if low >= available { return minimum.map { $0 * available / low } }
        if high <= available { return fill ? maximum.map { $0 * available / high } : maximum }
        let share = (available - low) / (high - low)
        return zip(minimum, maximum).map { $0 + ($1 - $0) * share }
    }

    /// Word's automatic layout for set column widths: a column narrower than its longest word (`minimum`) widens to it,
    /// and every other column gives up an equal share of the room, whatever its width. A column that would drop below its
    /// own minimum gives only what it has beyond it, and the rest is shared by the others. The table keeps its width; when
    /// the other columns cannot give enough, the widths stay as they are.
    package static func widenToMinimums(_ widths: [Double], _ minimum: [Double]) -> [Double] {
        var deficit = zip(widths, minimum).reduce(0) { $0 + max(0, $1.1 - $1.0) }
        let slack = zip(widths, minimum).reduce(0) { $0 + max(0, $1.0 - $1.1) }
        // shortcut: when the minimums do not fit, words still break inside; Word would widen the table instead.
        if deficit <= 1e-6 || slack < deficit { return widths }
        var result = zip(widths, minimum).map { max($0, $1) }
        var donors = widths.indices.filter { widths[$0] > minimum[$0] }
        while deficit > 1e-9, !donors.isEmpty {
            let share = deficit / Double(donors.count)
            for column in donors {
                let given = min(share, result[column] - minimum[column])
                result[column] -= given
                deficit -= given
            }
            donors.removeAll { result[$0] - minimum[$0] <= 1e-9 }
        }
        return result
    }

    /// The column widths with `TableBlock.widthPercent` applied: explicit widths keep their
    /// absolute size, the remaining columns share the rest of the percent target. Without an
    /// explicit width the whole target is divided. Explicit widths that exceed the target are
    /// scaled down when they cover every column; a partial set that leaves no room is rejected.
    package static func resolveColumnWidthsWithPercent(
        _ table: TableBlock, columnCount: Int, availablePoints: Double
    ) throws -> [Double] {
        guard columnCount >= 0 else { throw RegletError.invalidArgument("Column count must not be negative.") }
        guard availablePoints.isFinite, availablePoints > 0 else {
            throw RegletError.invalidArgument("The available table width must be positive.")
        }
        if table.columnWidthPercents != nil {
            return try resolveColumnWidths(
                table, columnCount: columnCount, availablePoints: availablePoints * (table.widthPercent ?? 100) / 100)
        }
        guard let percent = table.widthPercent else {
            return try resolveColumnWidths(table, columnCount: columnCount, availablePoints: availablePoints)
        }
        let target = availablePoints * percent / 100.0
        let custom = table.columnWidths ?? []
        if custom.count > columnCount {
            throw RegletError.invalidArgument("More column widths than table columns are specified.")
        }
        let explicitCount = min(custom.count, columnCount)
        if explicitCount == 0 {
            return try resolveColumnWidths(table, columnCount: columnCount, availablePoints: target)
        }
        let explicitTotal = custom.prefix(explicitCount).reduce(0) { $0 + $1.points }
        if explicitCount == columnCount {
            if explicitTotal > target && explicitTotal > 0 && !table.fixedColumnWidths {
                let factor = target / explicitTotal
                return custom.map { $0.points * factor }
            }
            return custom.map(\.points)
        }
        if explicitTotal >= target {
            throw RegletError.invalidArgument("Explicit column widths leave no room for the table.")
        }
        let equal = (target - explicitTotal) / Double(columnCount - explicitCount)
        return custom.prefix(explicitCount).map(\.points) + Array(repeating: equal, count: columnCount - explicitCount)
    }
}
package extension FixedWidthInteger {
    /// The integer part of `value` clamped to the type's range, like .NET's `(long)`/`(int)` cast:
    /// a huge model value must not trap the writer. NaN becomes 0.
    init(saturating value: Double) {
        if value.isNaN {
            self = 0
        } else if let exact = Self(exactly: value.rounded(.towardZero)) {
            self = exact
        } else {
            self = value < 0 ? .min : .max
        }
    }
}
