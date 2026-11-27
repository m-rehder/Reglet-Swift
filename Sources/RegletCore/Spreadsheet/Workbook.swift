import Foundation

/// A spreadsheet workbook (ADR-0043): named worksheets in a fixed order. Unlike the document model it is
/// filled step by step; `XlsxWorkbookWriter` (module RegletXlsx) writes it.
public final class Workbook {
    /// The worksheets in the order they were added.
    public private(set) var worksheets: [Worksheet] = []

    public init() {}

    /// Adds a worksheet at the end.
    /// - Throws: `RegletError.invalidArgument` when the name is not a valid sheet name (see
    ///   `isValidSheetName`) or is already used, ignoring case.
    @discardableResult
    public func addWorksheet(_ name: String) throws -> Worksheet {
        guard Self.isValidSheetName(name) else {
            throw RegletError.invalidArgument(
                "'\(name)' is not a valid sheet name: 1 to 31 characters, none of [ ] : * ? / \\, not starting or ending with an apostrophe.")
        }
        guard self[name] == nil else { throw RegletError.invalidArgument("The workbook already has a sheet named '\(name)'.") }
        return addReadWorksheet(name)
    }

    /// Adds a sheet read from a file as it is named there, without the name rules: a reader keeps what
    /// the file holds; the writer checks the names.
    package func addReadWorksheet(_ name: String) -> Worksheet {
        let worksheet = Worksheet(name, workbook: self)
        worksheets.append(worksheet)
        return worksheet
    }

    /// The worksheet with this name, ignoring case; nil when there is none.
    public subscript(name: String) -> Worksheet? {
        let key = name.uppercased()
        return worksheets.first { $0.name.uppercased() == key }
    }

    /// Whether Excel accepts the name for a sheet: 1 to 31 characters, none of `[ ] : * ? / \`, not
    /// starting or ending with an apostrophe. Uniqueness within a workbook is checked by `addWorksheet`.
    public static func isValidSheetName(_ name: String?) -> Bool {
        guard let name, (1...31).contains(name.utf16.count) else { return false }
        return !name.unicodeScalars.contains { "[]:*?/\\".unicodeScalars.contains($0) || $0.properties.generalCategory == .control }
            && name.first != "'" && name.last != "'"
    }
}

/// A worksheet: addressed cells, merged ranges, column widths, row heights, images and the page setup.
public final class Worksheet {
    private var cellsByAddress: [CellAddress: WorksheetCell] = [:]

    /// The sheet name.
    public let name: String
    /// Merged ranges, in the order they were merged.
    public private(set) var mergedRanges: [CellRange] = []
    /// Column widths as Excel shows them (Format → Column Width): characters of the default font's digit width
    /// (0–255), by 1-based column; a column without one has the default width (8.43). The writer adds Excel's cell
    /// padding (5 px at Calibri 11) when it stores the width, and the reader takes it off again; Excel rounds widths
    /// to whole pixels, so 10.5 reads back as 10.43.
    public var columnWidths: [Int: Double] = [:]
    /// Row heights in points (0–409), by 1-based row; a row without one is as high as its content.
    public var rowHeights: [Int: Double] = [:]
    /// Images anchored at cells.
    public var images: [WorksheetImage] = []
    /// Paper, orientation, scaling, margins, print area and repeated rows.
    public var pageSetup = SheetPageSetup()

    /// The workbook the sheet belongs to (for references to other sheets); weak, as the workbook holds the sheet.
    private(set) weak var workbook: Workbook?

    init(_ name: String, workbook: Workbook) {
        self.name = name
        self.workbook = workbook
    }

    /// The cell at an address; it is created when it does not exist yet.
    public func cell(_ address: CellAddress) -> WorksheetCell {
        if let cell = cellsByAddress[address] { return cell }
        let cell = WorksheetCell(address, sheet: self)
        cellsByAddress[address] = cell
        return cell
    }

    /// The cell at a 1-based row and column; it is created when it does not exist yet.
    /// - Throws: `RegletError.invalidArgument` when the row is not 1–1048576 or the column not 1–16384.
    public func cell(row: Int, column: Int) throws -> WorksheetCell { cell(try CellAddress(row: row, column: column)) }

    /// The cell at an A1 reference such as `B3`; it is created when it does not exist yet.
    /// - Throws: `RegletError.invalidArgument` when the reference is not a single A1 cell reference.
    public func cell(_ reference: String) throws -> WorksheetCell { cell(try CellAddress(reference)) }

    /// The cell if it exists, without creating it.
    public func existingCell(_ address: CellAddress) -> WorksheetCell? { cellsByAddress[address] }

    /// The cells that exist, by row and then column.
    public var cells: [WorksheetCell] { cellsByAddress.values.sorted { $0.address < $1.address } }

    /// Merges a range such as `A1:C1`; the top-left cell keeps the value.
    /// - Throws: `RegletError.invalidArgument` when the reference is invalid, a single cell, or overlaps a merged range.
    public func merge(_ range: String) throws {
        let parsed = try CellRange(range)
        guard parsed.first != parsed.last else { throw RegletError.invalidArgument("A merged range needs more than one cell.") }
        guard !mergedRanges.contains(where: { $0.overlaps(parsed) }) else {
            throw RegletError.invalidArgument("The range \(parsed) overlaps a merged range.")
        }
        mergedRanges.append(parsed)
    }

    /// Records a merged range read from a file (the reader checks the overlap itself).
    package func addReadMerge(_ range: CellRange) { mergedRanges.append(range) }

    /// Changes the style of every cell in a range such as `A1:D4` (creating the cells).
    public func setStyle(_ range: String, _ change: (inout CellStyle) -> Void) throws {
        let parsed = try CellRange(range)
        for row in parsed.first.row...parsed.last.row {
            for column in parsed.first.column...parsed.last.column {
                change(&cell(CellAddress(unchecked: row, column)).style)
            }
        }
    }

    /// Draws a border around a range: the outer side of each edge cell gets `line`.
    public func setOutsideBorder(_ range: String, _ line: CellBorderLine) throws {
        let parsed = try CellRange(range)
        for row in parsed.first.row...parsed.last.row {
            for column in parsed.first.column...parsed.last.column {
                let top = row == parsed.first.row, bottom = row == parsed.last.row
                let left = column == parsed.first.column, right = column == parsed.last.column
                guard top || bottom || left || right else { continue }
                let target = cell(CellAddress(unchecked: row, column))
                if top { target.style.border.top = line }
                if bottom { target.style.border.bottom = line }
                if left { target.style.border.left = line }
                if right { target.style.border.right = line }
            }
        }
    }
}

/// The value of a worksheet cell.
public enum CellValue: Hashable, Sendable {
    case text(String)
    case richText(RichText)
    case number(Double)
    /// A date and time; the writers and the formatter use its UTC components.
    case date(Date)
    case boolean(Bool)
}

/// A cell of a worksheet: a value or a formula, and a style.
public final class WorksheetCell {
    /// Excel's limit of characters (UTF-16 units) in a cell.
    package static let maxText = 32_767

    /// The cell's address.
    public let address: CellAddress
    /// The value; a read formula cell carries the value Excel cached, if any. Set it with `setValue`.
    public private(set) var value: CellValue?
    /// A formula without the leading `=`, such as `SUM(A1:A3)`; nil means none. It is written without a
    /// cached value and the workbook asks Excel to calculate on load. Setting a formula clears the value.
    public var formula: String? {
        didSet {
            if let formula, formula.hasPrefix("=") { self.formula = String(formula.dropFirst()) }
            if formula != nil { value = nil }
        }
    }
    /// The style; `CellStyle.default` means none.
    public var style = CellStyle.default

    /// The sheet the cell belongs to; weak, as the sheet holds the cell.
    private(set) weak var sheet: Worksheet?

    init(_ address: CellAddress, sheet: Worksheet) {
        self.address = address
        self.sheet = sheet
    }

    /// Calculates the cell (ADR-0046): the formula when there is one, otherwise the value as a number. The formula
    /// may use numbers, cell references (also `Sheet2!B3` and `'My sheet'!$B$3`), `SUM` and `PRODUCT` over
    /// references and ranges, `+ - * / ^`, a sign, `%` and parentheses; referenced formula cells are calculated
    /// too, an empty cell counts as 0. Meant for checking a workbook in tests: Excel and LibreOffice calculate the
    /// file themselves when they open it. The cell refers to its sheet and the sheet to its workbook weakly, so keep the
    /// workbook while you calculate.
    /// - Throws: `RegletError.formula` when the formula uses something outside that scope, refers in a circle,
    ///   divides by zero or uses a text that is no number.
    public func evaluate() throws -> Double { try FormulaEvaluator.evaluate(self) }

    /// The A1 reference, such as `B3`.
    public var reference: String { address.description }

    /// Sets the value and clears the formula.
    /// - Throws: `RegletError.invalidArgument` when a number is not finite or a text is longer than
    ///   Excel's 32,767 characters.
    public func setValue(_ value: CellValue?) throws {
        try Self.check(value)
        self.value = value
        formula = nil
    }

    /// Sets the formula and the value Excel cached for it (used by the reader; a text may be over-long).
    package func setFormulaResult(_ formula: String, cached: CellValue?) throws {
        try Self.check(cached, length: false)
        self.formula = formula
        value = cached
    }

    /// Sets a value read from a file, also a text longer than Excel's limit (used by the reader).
    package func setReadValue(_ value: CellValue?) throws {
        try Self.check(value, length: false)
        self.value = value
        formula = nil
    }

    /// Whether the value is a text longer than Excel's 32,767 characters (possible only for read cells).
    package var isTooLong: Bool {
        switch value {
        case .text(let text): return text.utf16.count > Self.maxText
        case .richText(let text): return text.description.utf16.count > Self.maxText
        default: return false
        }
    }

    private static func check(_ value: CellValue?, length: Bool = true) throws {
        switch value {
        case .text(let text) where length && text.utf16.count > maxText:
            throw RegletError.invalidArgument("A cell holds at most \(maxText) characters.")
        case .richText(let text) where length && text.description.utf16.count > maxText:
            throw RegletError.invalidArgument("A cell holds at most \(maxText) characters.")
        case .number(let number) where !number.isFinite:
            throw RegletError.invalidArgument("A cell number must be finite.")
        default:
            break
        }
    }
}
