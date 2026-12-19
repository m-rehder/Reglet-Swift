import RegletCore

/// A cell placed in the grid of its table.
final class CssGridCell {
    let cell: CssCell
    /// The cell's place in `CssTableGrid.cells`.
    let index: Int
    let row: Int
    let column: Int
    let rowSpan: Int
    let columnSpan: Int
    /// Top, right, bottom, left: the cell's own borders, or in the collapsing model the borders that won its edges.
    var edges = [CssBorder](repeating: CssBorder(), count: 4)

    init(_ cell: CssCell, _ index: Int, _ row: Int, _ column: Int, _ rowSpan: Int, _ columnSpan: Int) {
        (self.cell, self.index, self.row, self.column, self.rowSpan, self.columnSpan) = (cell, index, row, column, rowSpan, columnSpan)
    }

    var style: CssStyle { cell.block.style }
    var lastRow: Int { row + rowSpan - 1 }
    var isEmpty: Bool { cell.block.inlines == nil && cell.block.children.isEmpty }
}

/// The grid of a table (CSS 2.1 §17.5, the cell placement of HTML), as .NET `CssTableGrid`: its rows in display order
/// (the first header group first, the first footer group last), the cells at their slots, and the styles of the columns.
final class CssTableGrid {
    private var slots: [[Int]]?
    private(set) var rows: [(row: CssRow, group: CssRowGroup)] = []
    /// The rows of the header group, which come first and repeat on every page the table continues on.
    private(set) var headerRows = 0
    private(set) var cells: [CssGridCell] = []
    /// The cells that start in each row.
    private(set) var starting: [[CssGridCell]] = []
    /// The cells that end in each row.
    private(set) var ending: [[CssGridCell]] = []
    /// For the first row of a block of rows that cells spanning rows join together, the last row of the block; -1 for
    /// the other rows. Such a block moves to the next page as a whole.
    private(set) var blockEnd: [Int] = []
    private(set) var columns = 0
    /// The column element of each column, and its column group.
    private(set) var columnStyles: [(column: CssStyle?, group: CssStyle?)] = []

    static func build(_ table: CssTable) throws -> CssTableGrid {
        let grid = CssTableGrid()
        let header = table.groups.first { $0.kind == .tableHeaderGroup }
        let footer = table.groups.first { $0.kind == .tableFooterGroup }
        var ordered: [CssRowGroup] = []
        if let header { ordered.append(header) }
        ordered += table.groups.filter { $0 !== header && $0 !== footer }
        if let footer { ordered.append(footer) }

        // Each row's cells take the first free slots from the left; a slot stays taken while a cell above spans it.
        var taken: [Int] = []
        for group in ordered {
            let groupEnd = grid.rows.count + group.rows.count - 1
            taken.removeAll(keepingCapacity: true)
            for row in group.rows {
                let r = grid.rows.count
                grid.rows.append((row, group))
                var column = 0
                for cell in row.cells {
                    while column < taken.count && taken[column] > r { column += 1 }
                    if column >= 1000 { break }
                    let span = min(cell.columnSpan, 1000 - column)
                    let last = cell.rowSpan == 0 ? groupEnd : min(groupEnd, r + max(1, cell.rowSpan) - 1)
                    grid.cells.append(CssGridCell(cell, grid.cells.count, r, column, last - r + 1, span))
                    for c in column..<(column + span) {
                        while taken.count <= c { taken.append(0) }
                        taken[c] = last + 1
                    }
                    column += span
                    grid.columns = max(grid.columns, column)
                }
            }
            if group === header { grid.headerRows = grid.rows.count }
        }

        let columnCount = table.columns.reduce(0) { $0 + $1.span }
        grid.columns = max(grid.columns, min(columnCount, 1000))

        grid.columnStyles = [(column: CssStyle?, group: CssStyle?)](repeating: (nil, nil), count: grid.columns)
        var index = 0
        for column in table.columns {
            var i = 0
            while i < column.span && index < grid.columns {
                grid.columnStyles[index] = (column.style === column.group ? nil : column.style, column.group)
                i += 1
                index += 1
            }
        }

        let rowCount = grid.rows.count
        grid.starting = [[CssGridCell]](repeating: [], count: rowCount)
        grid.ending = [[CssGridCell]](repeating: [], count: rowCount)
        for cell in grid.cells {
            grid.starting[cell.row].append(cell)
            grid.ending[cell.lastRow].append(cell)
        }
        grid.blockEnd = [Int](repeating: -1, count: rowCount)
        var (start, end) = (0, -1)
        for r in 0..<rowCount {
            if r > end { start = r }
            end = max(end, r)
            for cell in grid.starting[r] { end = max(end, cell.lastRow) }
            grid.blockEnd[start] = end
        }
        return grid
    }

    /// The number of slots the grid takes when its borders collapse.
    var slotCount: Int { rows.count * columns }

    private func at(_ row: Int, _ column: Int) -> CssGridCell? {
        if slots == nil {
            // The slots of the grid, taken only for collapsing borders (they are what finds a cell's neighbours).
            var made = [[Int]](repeating: [Int](repeating: -1, count: columns), count: rows.count)
            for cell in cells {
                for r in cell.row...cell.lastRow {
                    for c in cell.column..<(cell.column + cell.columnSpan) { made[r][c] = cell.index }
                }
            }
            slots = made
        }
        guard row >= 0, row < rows.count, column >= 0, column < columns else { return nil }
        let index = slots![row][column]
        return index >= 0 ? cells[index] : nil
    }

    /// The cells' own borders as their edges (the separated model).
    func separateBorders() {
        for cell in cells { cell.edges = cell.style.border }
    }

    /// The collapsing model (CSS 2.1 §17.6.2.1): each edge of a cell takes the border that wins among those meeting
    /// there, in the order cell, row, row group, column, column group, table; the cell above or to the left wins a tie.
    /// Returns the widest border on each outer edge of the table.
    func collapseBorders(_ table: CssStyle) -> (top: Double, right: Double, bottom: Double, left: Double) {
        var outer = (top: 0.0, right: 0.0, bottom: 0.0, left: 0.0)
        var candidates: [CssBorder] = []

        func column(_ index: Int, _ side: Int) {
            guard index >= 0, index < columns else { return }
            let (own, group) = columnStyles[index]
            if let own { candidates.append(own.border[side]) }
            if let group { candidates.append(group.border[side]) }
        }

        for cell in cells {
            let (row, group) = rows[cell.row]
            let (lastRow, lastGroup) = rows[cell.lastRow]

            // Top.
            candidates.removeAll(keepingCapacity: true)
            if let above = at(cell.row - 1, cell.column) { candidates.append(above.style.border[2]) }
            candidates.append(cell.style.border[0])
            if cell.row > 0 { candidates.append(rows[cell.row - 1].row.style.border[2]) }
            candidates.append(row.style.border[0])
            if cell.row == 0 || rows[cell.row - 1].group !== group {
                if cell.row > 0 { candidates.append(rows[cell.row - 1].group.style.border[2]) }
                candidates.append(group.style.border[0])
            }
            if cell.row == 0 {
                column(cell.column, 0)
                candidates.append(table.border[0])
            }
            cell.edges[0] = Self.winner(candidates)

            // Bottom.
            candidates.removeAll(keepingCapacity: true)
            candidates.append(cell.style.border[2])
            if let below = at(cell.lastRow + 1, cell.column) { candidates.append(below.style.border[0]) }
            candidates.append(lastRow.style.border[2])
            let lastInTable = cell.lastRow == rows.count - 1
            if !lastInTable { candidates.append(rows[cell.lastRow + 1].row.style.border[0]) }
            if lastInTable || rows[cell.lastRow + 1].group !== lastGroup {
                candidates.append(lastGroup.style.border[2])
                if !lastInTable { candidates.append(rows[cell.lastRow + 1].group.style.border[0]) }
            }
            if lastInTable {
                column(cell.column, 2)
                candidates.append(table.border[2])
            }
            cell.edges[2] = Self.winner(candidates)

            // Left.
            candidates.removeAll(keepingCapacity: true)
            if let left = at(cell.row, cell.column - 1) { candidates.append(left.style.border[1]) }
            candidates.append(cell.style.border[3])
            if cell.column == 0 {
                candidates.append(row.style.border[3])
                candidates.append(group.style.border[3])
            }
            if cell.column > 0 { column(cell.column - 1, 1) }
            column(cell.column, 3)
            if cell.column == 0 { candidates.append(table.border[3]) }
            cell.edges[3] = Self.winner(candidates)

            // Right.
            let lastColumn = cell.column + cell.columnSpan - 1
            candidates.removeAll(keepingCapacity: true)
            candidates.append(cell.style.border[1])
            if let right = at(cell.row, lastColumn + 1) { candidates.append(right.style.border[3]) }
            if lastColumn == columns - 1 {
                candidates.append(row.style.border[1])
                candidates.append(group.style.border[1])
            }
            column(lastColumn, 1)
            if lastColumn + 1 < columns { column(lastColumn + 1, 3) }
            if lastColumn == columns - 1 { candidates.append(table.border[1]) }
            cell.edges[1] = Self.winner(candidates)

            if cell.row == 0 { outer.top = max(outer.top, cell.edges[0].used) }
            if lastInTable { outer.bottom = max(outer.bottom, cell.edges[2].used) }
            if cell.column == 0 { outer.left = max(outer.left, cell.edges[3].used) }
            if lastColumn == columns - 1 { outer.right = max(outer.right, cell.edges[1].used) }
        }
        return outer
    }

    private static func winner(_ candidates: [CssBorder]) -> CssBorder {
        if candidates.contains(where: { $0.style == .hidden }) { return CssBorder() }
        func rank(_ style: CssBorderStyle) -> Int {
            switch style {
            case .double: return 4
            case .solid: return 3
            case .dashed: return 2
            case .dotted: return 1
            default: return 0
            }
        }
        var best = CssBorder()
        for border in candidates where border.used > best.used || (border.used == best.used && border.used > 0 && rank(border.style) > rank(best.style)) {
            best = border
        }
        return best
    }
}

/// The widths of tables (CSS 2.1 §17.5.2), as .NET `CssTableSizing`: the min-content and max-content widths of boxes,
/// and the columns of the automatic and the fixed table layout. Results are kept per box, so nested tables are
/// measured once.
final class CssTableSizing {
    /// The constraints of the columns; NaN where a column has no percentage or fixed width.
    struct Columns {
        var min: [Double]
        var max: [Double]
        var percent: [Double]
        var fixed: [Double]
    }

    // The slots of all tables whose borders collapse, together: one table of many rows and columns, or many of them.
    private static let maxSlots = 4_000_000
    private var slotTotal = 0
    private let inline: CssInlineLayout
    private var intrinsicWidths: [ObjectIdentifier: (min: Double, max: Double)] = [:]
    private var grids: [ObjectIdentifier: CssTableGrid] = [:]
    private var containsTables: [ObjectIdentifier: Bool] = [:]

    private struct PlacementKey: Hashable { let box: ObjectIdentifier, columns: Int, rows: Int }
    private var placements: [PlacementKey: CssGrid] = [:]

    init(_ inline: CssInlineLayout) { self.inline = inline }

    /// The grid of a table with the edges of its cells, built once.
    func grid(_ box: CssBlock) throws -> (grid: CssTableGrid, outer: (top: Double, right: Double, bottom: Double, left: Double)) {
        let table = box.table!
        let grid: CssTableGrid
        if let known = grids[ObjectIdentifier(table)] {
            grid = known
        } else {
            grid = try CssTableGrid.build(table)
            grids[ObjectIdentifier(table)] = grid
            if box.style.borderCollapse {
                slotTotal += grid.slotCount
                if slotTotal > Self.maxSlots { throw RegletError.validation("The HTML tables have too many rows and columns.") }
            }
        }
        if box.style.borderCollapse { return (grid, grid.collapseBorders(box.style)) }
        grid.separateBorders()
        return (grid, (0, 0, 0, 0))
    }

    /// Whether a table stands anywhere inside the box.
    func containsTable(_ box: CssBlock) -> Bool {
        if let known = containsTables[ObjectIdentifier(box)] { return known }
        let contains = box.table != nil || box.children.contains { containsTable($0) }
        containsTables[ObjectIdentifier(box)] = contains
        return contains
    }

    /// The min-content and max-content widths of a box's content.
    func intrinsic(_ box: CssBlock) throws -> (min: Double, max: Double) {
        if let known = intrinsicWidths[ObjectIdentifier(box)] { return known }
        var result: (min: Double, max: Double)
        if box.table != nil {
            let widths = try tableWidths(box)
            result = (widths.min, widths.max)
        } else if let image = box.image {
            let (width, _) = CssImageSize.resolve(image, box.style, 0, .infinity)
            result = box.style.width.kind == .percent ? (0, image.width) : (width, width)
        } else if box.inlines != nil {
            result = try inline.intrinsic(box)
        } else if box.style.flexContainer && (box.style.flexDirection == "row" || box.style.flexDirection == "row-reverse") {
            // A row: its items side by side, with the gaps between them (css-flexbox-1 §9.9.1); one that wraps is at
            // least as wide as its widest item.
            let wraps = box.style.flexWrap != "nowrap"
            result = (0, 0)
            var items = 0
            for child in box.children where !child.outsideFlex {
                let (low, high) = try outer(child)
                result = (wraps ? max(result.min, low) : result.min + low, result.max + high)
                items += 1
            }
            let gaps = Double(max(0, items - 1)) * Self.fixed(box.style.columnGap)
            result = (result.min + (wraps ? 0 : gaps), result.max + gaps)
        } else if box.style.gridContainer {
            // Its columns at their smallest and at their largest content; an automatic repeat stands once.
            let placed = try placement(box, 1, 1)
            let gap = Self.fixed(box.style.columnGap)
            let gaps = gap * Double(max(0, placed.columns.count - 1))
            result = (try gridColumns(placed, nil, gap, maxContent: false, stretch: false).reduce(gaps, +),
                      try gridColumns(placed, nil, gap, maxContent: true, stretch: false).reduce(gaps, +))
        } else {
            result = (0, 0)
            for child in box.children {
                let (low, high) = try outer(child)
                result = (max(result.min, low), max(result.max, high))
            }
        }
        intrinsicWidths[ObjectIdentifier(box)] = result
        return result
    }

    /// The items of a grid container in their places, found once for each number of automatic repeats.
    func placement(_ box: CssBlock, _ columnRepetitions: Int, _ rowRepetitions: Int) throws -> CssGrid {
        let key = PlacementKey(box: ObjectIdentifier(box), columns: columnRepetitions, rows: rowRepetitions)
        if let known = placements[key] { return known }
        let grid = try CssGrid.build(box, columnRepetitions, rowRepetitions) { cells in
            slotTotal += cells
            if slotTotal > Self.maxSlots { throw RegletError.validation("The HTML grids have too many rows and columns.") }
        }
        placements[key] = grid
        return grid
    }

    /// The widths of a grid's columns: in a width, or (nil) at the smallest or largest content.
    func gridColumns(_ grid: CssGrid, _ available: Double?, _ gap: Double, maxContent: Bool, stretch: Bool) throws -> [Double] {
        CssTrackSizing.size(grid.columns, try grid.items.map(demand), available, gap: gap, maxContent: maxContent, stretch: stretch)
    }

    private func demand(_ item: CssGridItem) throws -> CssTrackDemand {
        let style = item.box.style
        let (low, high) = try outer(item.box)
        let margins = max(0, Self.fixed(style.margin[1])) + max(0, Self.fixed(style.margin[3]))
        let floor = Self.fixed(style.padding[1]) + Self.fixed(style.padding[3]) + style.border[1].used + style.border[3].used + margins
        func demand(_ minimum: Double, _ min: Double, _ max: Double, _ floor: Double? = nil) -> CssTrackDemand {
            CssTrackDemand(start: item.column, span: item.columnSpan, minimum: minimum, min: min, max: max, floor: floor)
        }
        if style.width.kind == .points { return demand(low, low, high) }
        // A picture held to a share of its area may become as narrow as the area does.
        if item.box.image != nil && style.maxWidth.kind == .percent { return demand(floor, floor, high) }
        if style.minWidth.kind == .points {
            let least = max(floor, style.minWidth.value + (style.borderBox ? margins : floor))
            return demand(least, max(low, least), max(high, least))
        }
        return demand(style.overflow == "visible" ? low : floor, low, high, floor)
    }

    /// The widths a child takes in its parent: its content's, or its own width, with its margins, borders and padding.
    private func outer(_ box: CssBlock) throws -> (Double, Double) {
        let style = box.style
        var edges = Self.fixed(style.padding[1]) + Self.fixed(style.padding[3]) + style.border[1].used + style.border[3].used
        let margins = max(0, Self.fixed(style.margin[1])) + max(0, Self.fixed(style.margin[3]))
        var (low, high) = try intrinsic(box)
        if box.table == nil && box.image == nil && style.width.kind == .points {
            let width = max(0, style.width.value - (style.borderBox ? edges : 0))
            (low, high) = (width, width)
        }
        if box.table == nil && style.maxWidth.kind == .points {
            let limit = max(0, style.maxWidth.value - (style.borderBox ? edges : 0))
            (low, high) = (min(low, limit), min(high, limit))
        }
        // A table's widths already hold its borders and padding.
        if box.table != nil { edges = 0 }
        return (low + edges + margins, high + edges + margins)
    }

    private static func fixed(_ length: CssLength) -> Double { length.kind == .points ? length.value : 0 }

    /// The horizontal room a table takes beside its columns: borders, padding and spacing.
    static func edges(_ box: CssBlock, _ grid: CssTableGrid, _ outer: (top: Double, right: Double, bottom: Double, left: Double), _ containingWidth: Double) -> Double {
        let style = box.style
        if style.borderCollapse { return (outer.left + outer.right) / 2 }
        return style.border[1].used + style.border[3].used + style.padding[1].resolve(containingWidth) + style.padding[3].resolve(containingWidth)
            + (grid.columns > 0 ? style.borderSpacingX * Double(grid.columns + 1) : 0)
    }

    /// The cell's horizontal room beside its content: its borders (half of them when they collapse) and padding.
    static func insets(_ cell: CssGridCell, _ collapse: Bool, _ width: Double) -> (left: Double, right: Double) {
        let style = cell.style
        let left = style.padding[3].resolve(width) + (collapse ? cell.edges[3].used / 2 : cell.edges[3].used)
        let right = style.padding[1].resolve(width) + (collapse ? cell.edges[1].used / 2 : cell.edges[1].used)
        return (left, right)
    }

    /// The min-content and max-content widths of a table with its edges, and its column constraints.
    private func tableWidths(_ box: CssBlock) throws -> (min: Double, max: Double, columns: Columns) {
        let (grid, outer) = try self.grid(box)
        let columns = try measure(box, grid)
        let edges = Self.edges(box, grid, outer, 0)
        var low = columns.min.reduce(0, +) + edges
        var high = columns.max.reduce(0, +) + edges
        if box.style.width.kind == .points {
            low = max(low, box.style.width.value)
            high = low
        }
        return (low, max(low, high), columns)
    }

    /// The min, max, percentage and fixed widths of each column, from the column elements and the cells.
    private func measure(_ box: CssBlock, _ grid: CssTableGrid) throws -> Columns {
        let n = grid.columns
        var columns = Columns(min: [Double](repeating: 0, count: n), max: [Double](repeating: 0, count: n),
                              percent: [Double](repeating: .nan, count: n), fixed: [Double](repeating: .nan, count: n))
        let collapse = box.style.borderCollapse
        let spacing = collapse ? 0 : box.style.borderSpacingX
        for c in 0..<n {
            let width = grid.columnStyles[c].column?.width ?? grid.columnStyles[c].group?.width ?? .auto
            if width.kind == .points { columns.fixed[c] = width.value } else if width.kind == .percent { columns.percent[c] = width.value }
        }

        // Single cells first, then the spanning ones from the narrowest span, each spreading what its columns lack.
        let ordered = grid.cells.enumerated().sorted { ($0.element.columnSpan, $0.offset) < ($1.element.columnSpan, $1.offset) }.map(\.element)
        for cell in ordered {
            let (insetLeft, insetRight) = Self.insets(cell, collapse, 0)
            let (contentMin, contentMax) = try intrinsic(cell.cell.block)
            let cellMin = contentMin + insetLeft + insetRight
            var cellMax = contentMax + insetLeft + insetRight
            let width = cell.style.width
            if width.kind == .points {
                let outerWidth = width.value + (cell.style.borderBox ? 0 : insetLeft + insetRight)
                cellMax = max(cellMin, outerWidth)
                if cell.columnSpan == 1 {
                    columns.fixed[cell.column] = max(columns.fixed[cell.column].isNaN ? 0 : columns.fixed[cell.column], outerWidth)
                }
            } else if width.kind == .percent && cell.columnSpan == 1 {
                columns.percent[cell.column] = max(columns.percent[cell.column].isNaN ? 0 : columns.percent[cell.column], width.value)
            }
            if cell.columnSpan == 1 {
                columns.min[cell.column] = max(columns.min[cell.column], cellMin)
                columns.max[cell.column] = max(columns.max[cell.column], cellMax)
                continue
            }
            let gaps = spacing * Double(cell.columnSpan - 1)
            Self.spread(&columns.min, cell.column, cell.columnSpan, cellMin - gaps, columns.max)
            Self.spread(&columns.max, cell.column, cell.columnSpan, cellMax - gaps, columns.max)
        }
        for c in 0..<n {
            if !columns.fixed[c].isNaN { columns.max[c] = max(columns.min[c], columns.fixed[c]) }
            columns.max[c] = max(columns.max[c], columns.min[c])
        }
        return columns
    }

    /// Widens the columns from `first` on until together they reach `needed`, in proportion to their max widths.
    private static func spread(_ widths: inout [Double], _ first: Int, _ span: Int, _ needed: Double, _ weights: [Double]) {
        var have = 0.0, weight = 0.0
        for c in first..<(first + span) {
            have += widths[c]
            weight += weights[c]
        }
        if needed <= have { return }
        for c in first..<(first + span) {
            widths[c] += (needed - have) * (weight > 0 ? weights[c] / weight : 1.0 / Double(span))
        }
    }

    /// The used width of a table (its border box) and of its columns.
    func layout(_ box: CssBlock, _ grid: CssTableGrid, _ edges: Double, _ containingWidth: Double, _ available: Double) throws -> (width: Double, columns: [Double]) {
        let style = box.style
        let specified: Double? = style.width.isAuto ? nil : max(0, style.width.resolve(containingWidth))
        if style.fixedTableLayout, let specified { return Self.fixedLayout(box, grid, edges, specified) }

        let (low, high, columns) = try tableWidths(box)
        var width = specified.map { max($0, low) } ?? max(low, min(available, high))
        if style.maxWidth.kind == .points { width = max(low, min(width, style.maxWidth.value)) }
        if style.minWidth.kind == .points { width = max(width, style.minWidth.value) }
        return (width, Self.distribute(max(0, width - edges), columns))
    }

    /// The automatic layout's columns: percentages and fixed widths first, the others between their min and max widths.
    private static func distribute(_ width: Double, _ columns: Columns) -> [Double] {
        let n = columns.min.count
        var target = [Double](repeating: 0, count: n)
        var kind = [Int](repeating: 0, count: n) // 0 auto, 1 fixed, 2 percent
        for c in 0..<n {
            if !columns.percent[c].isNaN {
                target[c] = max(columns.min[c], columns.percent[c] * width / 100)
                kind[c] = 2
            } else if !columns.fixed[c].isNaN {
                target[c] = max(columns.min[c], columns.fixed[c])
                kind[c] = 1
            } else {
                target[c] = columns.max[c]
            }
        }

        let sum = target.reduce(0, +)
        if sum < width - 1e-9 {
            // The room left goes to the auto columns by their max widths; without any, to the others by their widths.
            let extra = width - sum
            var group = (0..<n).filter { kind[$0] == 0 }
            if group.isEmpty { group = (0..<n).filter { kind[$0] == 1 } }
            if group.isEmpty { group = Array(0..<n) }
            let weight = group.reduce(0) { $0 + target[$1] }
            for c in group { target[c] += extra * (weight > 0 ? target[c] / weight : 1.0 / Double(group.count)) }
        } else if sum > width + 1e-9 {
            // Too wide: the auto columns give way down to their min widths first, then the fixed ones, then the percentages.
            var need = sum - width
            for k in [0, 1, 2] {
                var room = 0.0
                for c in 0..<n where kind[c] == k { room += target[c] - columns.min[c] }
                if room <= 0 { continue }
                let take = min(need, room)
                for c in 0..<n where kind[c] == k { target[c] -= (target[c] - columns.min[c]) * take / room }
                need -= take
                if need <= 1e-9 { break }
            }
        }
        return target
    }

    /// The fixed layout (CSS 2.1 §17.5.2.1): the column elements and the first row decide, the rest share the room.
    private static func fixedLayout(_ box: CssBlock, _ grid: CssTableGrid, _ edges: Double, _ width: Double) -> (width: Double, columns: [Double]) {
        let n = grid.columns
        let room = max(0, width - edges)
        var columns = [Double](repeating: .nan, count: n)
        for c in 0..<n {
            let length = grid.columnStyles[c].column?.width ?? grid.columnStyles[c].group?.width ?? .auto
            if !length.isAuto && !length.isNone { columns[c] = max(0, length.resolve(room)) }
        }
        if !grid.rows.isEmpty {
            let spacing = box.style.borderCollapse ? 0 : box.style.borderSpacingX
            for cell in grid.starting[0] where !cell.style.width.isAuto && !cell.style.width.isNone {
                let (left, right) = insets(cell, box.style.borderCollapse, room)
                let cellWidth = max(0, cell.style.width.resolve(room) + (cell.style.borderBox ? 0 : left + right) - spacing * Double(cell.columnSpan - 1))
                for c in cell.column..<(cell.column + cell.columnSpan) where columns[c].isNaN {
                    columns[c] = cellWidth / Double(cell.columnSpan)
                }
            }
        }
        let given = columns.filter { !$0.isNaN }.reduce(0, +)
        let open = columns.filter(\.isNaN).count
        let share = open > 0 ? max(0, room - given) / Double(open) : 0
        for c in 0..<n where columns[c].isNaN { columns[c] = share }
        var used = columns.reduce(0, +)
        if open == 0 && used < room && used > 0 {
            // Every column has a width and they fall short: they grow in proportion.
            for c in 0..<n { columns[c] *= room / used }
            used = room
        }
        return (max(width, used + edges), columns)
    }
}
