import Foundation

/// Calculates worksheet formulas in a deliberately small scope (ADR-0046): numbers, cell references with an optional
/// sheet (`Sheet2!B3`, `'My sheet'!$B$3`), ranges inside `SUM` and `PRODUCT`, `+ - * / ^`, a sign, `%` and
/// parentheses, with Excel's precedence (a sign binds tighter than `^`). Referenced formula cells are calculated in
/// turn; a circle, too deep a chain, a division by zero, a text that is no number and anything outside the scope throw
/// `RegletError.formula` instead of giving a wrong number.
final class FormulaEvaluator {
    /// The longest chain of formula cells referring to each other that is followed.
    private static let maxDepth = 500

    private var active: Set<ObjectIdentifier> = []
    // Each formula cell is calculated once per evaluation, so cells that share inputs cost no more than a chain.
    private var results: [ObjectIdentifier: Double] = [:]

    private init() {}

    static func evaluate(_ cell: WorksheetCell) throws -> Double { try FormulaEvaluator().value(cell) }

    /// The number of a cell: its formula calculated, or its value.
    fileprivate func value(_ cell: WorksheetCell) throws -> Double {
        guard let formula = cell.formula else { return try Self.number(cell.value, cell) }
        let key = ObjectIdentifier(cell)
        if let known = results[key] { return known }
        guard active.insert(key).inserted else {
            throw RegletError.formula("\(Self.name(cell)) refers to itself through its formula (a circular reference).")
        }
        defer { active.remove(key) }
        guard active.count <= Self.maxDepth else {
            throw RegletError.formula("The formulas refer to each other more than \(Self.maxDepth) cells deep.")
        }
        guard let sheet = cell.sheet else { throw RegletError.formula("\(cell.reference) no longer belongs to a sheet.") }
        var parser = FormulaParser(formula, sheet, self)
        let result = try parser.parseFormula()
        results[key] = result
        return result
    }

    /// A cell value in arithmetic: empty is 0, a boolean 1 or 0, a date its serial, a text only when it is a number.
    fileprivate static func number(_ value: CellValue?, _ cell: WorksheetCell) throws -> Double {
        switch value {
        case nil: return 0
        case .number(let number): return number
        case .boolean(let flag): return flag ? 1 : 0
        case .date(let date): return CellFormatter.serial(date)
        case .text(let text):
            if let parsed = invariantNumber(text) { return parsed }
            throw RegletError.formula("\(name(cell)) holds the text '\(shorten(text))', which is no number (#VALUE!).")
        case .richText(let text):
            throw RegletError.formula("\(name(cell)) holds the text '\(shorten(text.description))', which is no number (#VALUE!).")
        }
    }

    /// A number as .NET's invariant `NumberStyles.Float` reads it: surrounding white space, a sign, digits with a point
    /// and an exponent; no thousands separators, no hexadecimal, no infinity.
    private static func invariantNumber(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.unicodeScalars.allSatisfy({ "0123456789+-.eE".unicodeScalars.contains($0) }) else { return nil }
        return Double(trimmed).flatMap { $0.isFinite ? $0 : nil }
    }

    fileprivate static func name(_ cell: WorksheetCell) -> String { "\(cell.sheet?.name ?? "?")!\(cell.reference)" }

    fileprivate static func shorten(_ text: String) -> String { text.count > 40 ? String(text.prefix(40)) + "…" : text }
}

/// A number, or a reference: a single cell is its number in arithmetic and a one-cell range in SUM and PRODUCT (which
/// skip text there); a range of several cells only SUM and PRODUCT take.
private struct Operand {
    var number: Double
    var range: (sheet: Worksheet, range: CellRange)?

    init(_ number: Double) { self.number = number }
    init(_ sheet: Worksheet, _ range: CellRange) {
        number = 0
        self.range = (sheet, range)
    }
}

/// A recursive-descent parser that calculates while it parses.
private struct FormulaParser {
    private static let maxNesting = 200
    private let text: String
    private let formula: [Unicode.Scalar]
    private let sheet: Worksheet
    private let evaluator: FormulaEvaluator
    private var position = 0
    private var nesting = 0

    init(_ formula: String, _ sheet: Worksheet, _ evaluator: FormulaEvaluator) {
        text = formula
        self.formula = Array(formula.unicodeScalars)
        self.sheet = sheet
        self.evaluator = evaluator
    }

    mutating func parseFormula() throws -> Double {
        let result = try additive()
        skipSpaces()
        guard position == formula.count else { throw error("unexpected '\(slice(position, min(formula.count, position + 10)))'") }
        return try scalar(result)
    }

    private mutating func additive() throws -> Operand {
        var left = try multiplicative()
        while true {
            if accept("+") {
                left = Operand(try scalar(left) + scalar(try multiplicative()))
            } else if accept("-") {
                left = Operand(try scalar(left) - scalar(try multiplicative()))
            } else {
                return left
            }
        }
    }

    private mutating func multiplicative() throws -> Operand {
        var left = try power()
        while true {
            if accept("*") {
                left = Operand(try scalar(left) * scalar(try power()))
            } else if accept("/") {
                let divisor = try scalar(try power())
                guard divisor != 0 else { throw error("division by zero (#DIV/0!)") }
                left = Operand(try scalar(left) / divisor)
            } else {
                return left
            }
        }
    }

    private mutating func power() throws -> Operand {
        var left = try unary()
        while accept("^") {
            let result = Foundation.pow(try scalar(left), try scalar(try unary()))
            guard result.isFinite else { throw error("a power without a number result (#NUM!)") }
            left = Operand(result)
        }
        return left
    }

    private mutating func unary() throws -> Operand {
        if accept("-") { return Operand(-(try scalar(try nested { try $0.unary() }))) }
        if accept("+") { return try nested { try $0.unary() } }
        var value = try primary()
        while accept("%") { value = Operand(try scalar(value) / 100) }
        return value
    }

    private mutating func primary() throws -> Operand {
        skipSpaces()
        guard position < formula.count else { throw error("the formula ends too early") }
        let character = formula[position]
        if character == "(" {
            position += 1
            let inner = try nested { try $0.additive() }
            guard accept(")") else { throw error("a parenthesis is not closed") }
            return inner
        }
        if Self.isAsciiDigit(character) || character == "." { return Operand(try numberLiteral()) }
        if character == "\"" { throw error("text in a formula is not supported") }

        // A function name, or a reference with an optional sheet.
        let start = position
        let sheetName = try sheetPrefix()
        if sheetName == nil {
            let name = word()
            skipSpaces()
            if !name.isEmpty, position < formula.count, formula[position] == "(" {
                position += 1
                return try function(name)
            }
            position = start
        }
        return try reference(sheetName)
    }

    private mutating func function(_ name: String) throws -> Operand {
        let upper = name.uppercased()
        guard upper == "SUM" || upper == "PRODUCT" else { throw error("the function \(upper) is not supported (only SUM and PRODUCT)") }
        var numbers: [Double] = []
        if !accept(")") {
            repeat {
                let argument = try nested { try $0.additive() }
                if let range = argument.range {
                    numbers += try rangeNumbers(range.sheet, range.range)
                } else {
                    numbers.append(argument.number)
                }
            } while accept(",")
            guard accept(")") else { throw error("\(upper)( is not closed") }
        }
        // Excel: PRODUCT of no numbers is 0, like SUM.
        return Operand(upper == "SUM" ? numbers.reduce(0, +) : numbers.isEmpty ? 0 : numbers.reduce(1, *))
    }

    /// The numbers of a range as SUM and PRODUCT take them: text, booleans and empty cells are left out.
    private func rangeNumbers(_ target: Worksheet, _ range: CellRange) throws -> [Double] {
        var numbers: [Double] = []
        for cell in target.cells where range.contains(cell.address) {
            if cell.formula != nil {
                numbers.append(try evaluator.value(cell))
            } else if case .number(let number) = cell.value {
                numbers.append(number)
            } else if case .date = cell.value {
                numbers.append(try FormulaEvaluator.number(cell.value, cell))
            }
        }
        return numbers
    }

    private mutating func reference(_ sheetName: String?) throws -> Operand {
        let target: Worksheet
        if let sheetName {
            // The sheet holds its workbook weakly: a workbook no longer kept by the caller has gone.
            guard let workbook = sheet.workbook else { throw error("the workbook of '\(sheet.name)' is no longer kept") }
            guard let found = workbook[sheetName] else { throw error("there is no sheet '\(sheetName)' (#REF!)") }
            target = found
        } else {
            target = sheet
        }
        let first = try cellAddress()
        if accept(":") {
            let second = try cellAddress()
            return Operand(target, CellRange(first, second))
        }
        return Operand(target, CellRange(first, first))
    }

    private mutating func cellAddress() throws -> CellAddress {
        skipSpaces()
        let start = position
        while position < formula.count, Self.isAsciiLetterOrDigit(formula[position]) || formula[position] == "$" { position += 1 }
        let reference = slice(start, position)
        guard let parsed = CellReference.parse(reference.replacingOccurrences(of: "$", with: "")) else {
            throw error(reference.isEmpty
                ? "a cell reference is missing"
                : "'\(reference)' is not a cell reference or is not supported (names, whole columns and rows are not)")
        }
        return CellAddress(unchecked: parsed.row, parsed.column)
    }

    /// A sheet prefix: `Name!` or `'Quoted name'!`; nil when there is none.
    private mutating func sheetPrefix() throws -> String? {
        skipSpaces()
        let start = position
        if position < formula.count, formula[position] == "'" {
            var name = String.UnicodeScalarView()
            position += 1
            while position < formula.count {
                if formula[position] == "'" {
                    if position + 1 < formula.count, formula[position + 1] == "'" {
                        name.append("'")
                        position += 2
                        continue
                    }
                    position += 1
                    break
                }
                name.append(formula[position])
                position += 1
            }
            guard accept("!") else { throw error("a quoted sheet name is not followed by '!'") }
            return String(name)
        }
        let name = word()
        if !name.isEmpty, position < formula.count, formula[position] == "!" {
            position += 1
            return name
        }
        position = start
        return nil
    }

    private mutating func word() -> String {
        let start = position
        while position < formula.count, Self.isLetterOrDigit(formula[position]) || formula[position] == "_" || formula[position] == "." {
            position += 1
        }
        return slice(start, position)
    }

    private mutating func numberLiteral() throws -> Double {
        let start = position
        while position < formula.count, Self.isAsciiDigit(formula[position]) || formula[position] == "." { position += 1 }
        if position < formula.count, formula[position] == "e" || formula[position] == "E" {
            position += 1
            if position < formula.count, formula[position] == "+" || formula[position] == "-" { position += 1 }
            while position < formula.count, Self.isAsciiDigit(formula[position]) { position += 1 }
        }
        let literal = slice(start, position)
        // Swift's Double() also takes forms like "1." and ".5" as .NET does; a lone "." or "1e" fails in both.
        guard let number = Double(literal), number.isFinite else { throw error("'\(literal)' is not a number") }
        return number
    }

    private func scalar(_ operand: Operand) throws -> Double {
        guard let (target, range) = operand.range else { return operand.number }
        guard range.first == range.last else { throw error("a range stands outside SUM or PRODUCT (#VALUE!)") }
        guard let cell = target.existingCell(range.first) else { return 0 }
        return try evaluator.value(cell)
    }

    private mutating func nested(_ parse: (inout FormulaParser) throws -> Operand) throws -> Operand {
        nesting += 1
        defer { nesting -= 1 }
        guard nesting <= Self.maxNesting else { throw error("the formula is nested deeper than \(Self.maxNesting) levels") }
        return try parse(&self)
    }

    private mutating func accept(_ expected: Unicode.Scalar) -> Bool {
        skipSpaces()
        guard position < formula.count, formula[position] == expected else { return false }
        position += 1
        return true
    }

    private mutating func skipSpaces() {
        while position < formula.count, [" ", "\n", "\r", "\t"].contains(formula[position]) { position += 1 }
    }

    private func slice(_ start: Int, _ end: Int) -> String { String(String.UnicodeScalarView(formula[start..<end])) }

    private func error(_ what: String) -> RegletError {
        .formula("\(sheet.name): the formula '=\(FormulaEvaluator.shorten(text))' cannot be calculated: \(what).")
    }

    private static func isAsciiDigit(_ scalar: Unicode.Scalar) -> Bool { ("0"..."9").contains(scalar) }

    private static func isAsciiLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        isAsciiDigit(scalar) || ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    /// .NET's `char.IsLetterOrDigit`: the letter categories and decimal digits.
    private static func isLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: return true
        default: return false
        }
    }
}
