import RegletCore

/// Moves the relative A1 references of a formula, as Excel does for the cells of a shared formula: `A2*B2`
/// one row down is `A3*B3`; `$A$2` stays. Text in quotes, quoted sheet names and bracketed parts are left
/// alone. Whole-column and whole-row references (`A:C`, `$1:$3`) move along their axis.
enum XlsxFormula {
    static func shift(_ formula: String, rows: Int, columns: Int) -> String {
        let text = Array(formula.unicodeScalars)
        var result = String.UnicodeScalarView()
        var index = 0
        func isName(_ scalar: Unicode.Scalar) -> Bool { isLetterOrDigit(scalar) || scalar == "_" || scalar == "." || scalar == "$" }
        while index < text.count {
            let character = text[index]
            if character == "\"" || character == "'" || character == "[" {
                let close: Unicode.Scalar = character == "[" ? "]" : character
                var end = index + 1
                while end < text.count && !(text[end] == close && (close == "]" || end + 1 >= text.count || text[end + 1] != close)) {
                    end += text[end] == close && close != "]" ? 2 : 1
                }
                end = min(end + 1, text.count)
                result.append(contentsOf: text[index..<end])
                index = end
                continue
            }
            let boundary = index == 0 || !isName(text[index - 1])
            if boundary, let (length, moved) = lineRange(text, index, rows, columns) {
                result.append(contentsOf: moved.unicodeScalars)
                index += length
                continue
            }
            if boundary, let (length, reference) = reference(text, index) {
                result.append(contentsOf: move(reference, rows, columns).unicodeScalars)
                index += length
                continue
            }
            result.append(character)
            index += 1
        }
        return String(result)
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool { ("A"..."Z").contains(scalar) || ("a"..."z").contains(scalar) }
    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool { ("0"..."9").contains(scalar) }
    private static func isLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool { isLetter(scalar) || isDigit(scalar) }
    private static func letterValue(_ scalar: Unicode.Scalar) -> Int { Int(scalar.value | 0x20) - 0x60 }

    /// A whole-column (`A:C`, `$A:$A`) or whole-row (`1:3`) reference, moved.
    private static func lineRange(_ text: [Unicode.Scalar], _ start: Int, _ rows: Int, _ columns: Int) -> (Int, String)? {
        guard let first = line(text, start), first.end < text.count, text[first.end] == ":",
              let last = line(text, first.end + 1), last.isColumn == first.isColumn else { return nil }
        if last.end < text.count {
            let next = text[last.end]
            if isLetterOrDigit(next) || next == "_" || next == "." || next == "$" || next == "(" || next == "!" { return nil }
        }
        let offset = first.isColumn ? columns : rows
        let limit = first.isColumn ? CellReference.maxColumn : CellReference.maxRow
        let from = first.absolute ? first.value : first.value + offset
        let to = last.absolute ? last.value : last.value + offset
        let length = last.end - start
        guard from >= 1, to >= 1, from <= limit, to <= limit else { return (length, "#REF!") }
        func render(_ absolute: Bool, _ value: Int) -> String {
            (absolute ? "$" : "") + (first.isColumn ? CellReference.columnName(value) : String(value))
        }
        return (length, render(first.absolute, from) + ":" + render(last.absolute, to))
    }

    /// One side of a line range: `$?letters` (a column) or `$?digits` (a row), nothing else.
    private static func line(_ text: [Unicode.Scalar], _ start: Int) -> (end: Int, absolute: Bool, value: Int, isColumn: Bool)? {
        var end = start
        let absolute = end < text.count && text[end] == "$"
        if absolute { end += 1 }
        let begin = end
        let isColumn = end < text.count && isLetter(text[end])
        var value = 0
        while end < text.count && (isColumn ? isLetter(text[end]) : isDigit(text[end])) && end - begin < 7 {
            value = isColumn ? value * 26 + letterValue(text[end]) : value * 10 + Int(text[end].value - 48)
            end += 1
        }
        let limit = isColumn ? CellReference.maxColumn : CellReference.maxRow
        guard end > begin, !isColumn || end - begin <= 3, value >= 1, value <= limit,
              end >= text.count || !isLetterOrDigit(text[end]) else { return nil }
        return (end, absolute, value, isColumn)
    }

    private struct Reference {
        let absoluteColumn: Bool
        let column: Int
        let absoluteRow: Bool
        let row: Int
    }

    private static func reference(_ text: [Unicode.Scalar], _ start: Int) -> (Int, Reference)? {
        var index = start
        let absoluteColumn = index < text.count && text[index] == "$"
        if absoluteColumn { index += 1 }
        let letters = index
        while index < text.count && isLetter(text[index]) && index - letters < 3 { index += 1 }
        guard index > letters else { return nil }
        let columnText = text[letters..<index]
        let absoluteRow = index < text.count && text[index] == "$"
        if absoluteRow { index += 1 }
        let digits = index
        // Seven digits reach past the last row; more cannot be a reference.
        while index < text.count && isDigit(text[index]) { index += 1 }
        guard index > digits else { return nil }
        if index < text.count {
            let next = text[index]
            if isLetterOrDigit(next) || next == "_" || next == "." || next == "$" || next == "(" || next == "!" { return nil }
        }
        let column = columnText.reduce(0) { $0 * 26 + letterValue($1) }
        guard index - digits <= 7, let row = Int(String(String.UnicodeScalarView(text[digits..<index]))),
              column <= CellReference.maxColumn, (1...CellReference.maxRow).contains(row) else { return nil }
        return (index - start, Reference(absoluteColumn: absoluteColumn, column: column, absoluteRow: absoluteRow, row: row))
    }

    private static func move(_ reference: Reference, _ rows: Int, _ columns: Int) -> String {
        let column = reference.absoluteColumn ? reference.column : reference.column + columns
        let row = reference.absoluteRow ? reference.row : reference.row + rows
        guard (1...CellReference.maxColumn).contains(column), (1...CellReference.maxRow).contains(row) else { return "#REF!" }
        return (reference.absoluteColumn ? "$" : "") + CellReference.columnName(column) + (reference.absoluteRow ? "$" : "") + String(row)
    }
}
