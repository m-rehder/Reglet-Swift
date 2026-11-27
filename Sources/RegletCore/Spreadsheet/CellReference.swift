/// A cell position: 1-based row and column.
public struct CellAddress: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let row: Int
    public let column: Int

    /// Creates an address from a 1-based row and column.
    /// - Throws: `RegletError.invalidArgument` when the row is not 1–1048576 or the column not 1–16384.
    public init(row: Int, column: Int) throws {
        try CellReference.check(row, column)
        self.row = row
        self.column = column
    }

    /// Parses an A1 reference such as `B3` or `$B$3`.
    /// - Throws: `RegletError.invalidArgument` when the text is not a single A1 cell reference.
    public init(_ reference: String) throws {
        guard let (row, column) = CellReference.parse(reference) else {
            throw RegletError.invalidArgument("'\(reference)' is not an A1 cell reference.")
        }
        self.row = row
        self.column = column
    }

    init(unchecked row: Int, _ column: Int) {
        self.row = row
        self.column = column
    }

    /// The A1 reference, such as `B3`.
    public var description: String { CellReference.format(row, column) }

    public static func < (lhs: CellAddress, rhs: CellAddress) -> Bool {
        (lhs.row, lhs.column) < (rhs.row, rhs.column)
    }
}

/// A1 cell references: parsing, formatting and Excel's limits.
package enum CellReference {
    package static let maxRow = 1_048_576
    package static let maxColumn = 16_384

    package static func check(_ row: Int, _ column: Int) throws {
        guard (1...maxRow).contains(row), (1...maxColumn).contains(column) else {
            throw RegletError.invalidArgument("A cell needs a row of 1–\(maxRow) and a column of 1–\(maxColumn) (got \(row), \(column)).")
        }
    }

    package static func columnName(_ column: Int) -> String {
        var name = ""
        var column = column
        while column > 0 {
            name.insert(Character(UnicodeScalar(UInt8(65 + (column - 1) % 26))), at: name.startIndex)
            column = (column - 1) / 26
        }
        return name
    }

    package static func format(_ row: Int, _ column: Int) -> String { columnName(column) + String(row) }

    /// Parses `B3` or `$B$3`; nil for anything else or a cell outside Excel's limits.
    package static func parse(_ reference: String) -> (row: Int, column: Int)? {
        let scalars = Array(reference.unicodeScalars)
        var index = 0
        var column = 0
        if index < scalars.count, scalars[index] == "$" { index += 1 }
        // The bound keeps the column from growing past Excel's limit (and from overflowing).
        while index < scalars.count, scalars[index].isASCII, scalars[index].properties.isAlphabetic, column <= maxColumn {
            column = column * 26 + Int(scalars[index].value | 0x20) - 0x60
            index += 1
        }
        if index < scalars.count, scalars[index] == "$" { index += 1 }
        guard (1...maxColumn).contains(column), index < scalars.count,
              scalars[index...].allSatisfy({ ("0"..."9").contains($0) }),
              let row = Int(String(String.UnicodeScalarView(scalars[index...]))), (1...maxRow).contains(row) else { return nil }
        return (row, column)
    }
}

/// A rectangular range of cells, such as `A1:C3`.
public struct CellRange: Hashable, Sendable, CustomStringConvertible {
    /// The top-left cell.
    public let first: CellAddress
    /// The bottom-right cell.
    public let last: CellAddress

    /// Creates a range from two corners in any order.
    public init(_ corner: CellAddress, _ other: CellAddress) {
        first = CellAddress(unchecked: min(corner.row, other.row), min(corner.column, other.column))
        last = CellAddress(unchecked: max(corner.row, other.row), max(corner.column, other.column))
    }

    /// Parses `A1:C3` (corners in any order) or a single cell `B2`.
    /// - Throws: `RegletError.invalidArgument` when the text is not an A1 range.
    public init(_ range: String) throws {
        let parts = range.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2,
              let one = CellReference.parse(String(parts[0])), let two = CellReference.parse(String(parts[parts.count - 1])) else {
            throw RegletError.invalidArgument("'\(range)' is not an A1 range.")
        }
        self.init(CellAddress(unchecked: one.row, one.column), CellAddress(unchecked: two.row, two.column))
    }

    /// Whether the two ranges share a cell.
    public func overlaps(_ other: CellRange) -> Bool {
        first.row <= other.last.row && other.first.row <= last.row
            && first.column <= other.last.column && other.first.column <= last.column
    }

    /// Whether the range holds the cell.
    public func contains(_ cell: CellAddress) -> Bool {
        (first.row...last.row).contains(cell.row) && (first.column...last.column).contains(cell.column)
    }

    /// The range as `A1:C3` (a single cell as `B2`).
    public var description: String { first == last ? first.description : "\(first):\(last)" }
}
