import RegletCore

/// Moves the relative A1 references of a formula, as Excel does for the cells of a shared formula: `A2*B2`
/// one row down is `A3*B3`; `$A$2` stays. Text in quotes, quoted sheet names and bracketed parts are left
/// alone. Whole-column and whole-row references (`A:C`, `$1:$3`) move along their axis. Also adds and removes
/// the `_xlfn.` prefix of Excel's newer functions, which the file needs and the model does not.
enum XlsxFormula {
    /// Functions newer than Excel 2007, which the file stores with the `_xlfn.` prefix (Excel's "future functions");
    /// without it Excel and LibreOffice's XLSX import show #NAME?. FILTER and SORT also carry `_xlws.`.
    // shortcut: the list is Excel's as known (Microsoft's page with the table was not reachable), checked against
    // LibreOffice 26.8's XLSX import: it reads NETWORKDAYS.INTL, WORKDAY.INTL, ISO.CEILING and the IM* hyperbolic
    // functions only without the prefix, so they are left out. LET/LAMBDA parameter names do not get _xlpm.
    private static let futureFunctions: Set<String> = [
        "ACOT", "ACOTH", "AGGREGATE", "ARABIC", "ARRAYTOTEXT", "BASE", "BETA.DIST", "BETA.INV", "BINOM.DIST",
        "BINOM.DIST.RANGE", "BINOM.INV", "BITAND", "BITLSHIFT", "BITOR", "BITRSHIFT", "BITXOR", "BYCOL", "BYROW",
        "CEILING.MATH", "CEILING.PRECISE", "CHISQ.DIST", "CHISQ.DIST.RT", "CHISQ.INV", "CHISQ.INV.RT", "CHISQ.TEST",
        "CHOOSECOLS", "CHOOSEROWS", "COMBINA", "CONCAT", "CONFIDENCE.NORM", "CONFIDENCE.T", "COT", "COTH",
        "COVARIANCE.P", "COVARIANCE.S", "CSC", "CSCH", "DAYS", "DECIMAL", "DROP", "ERF.PRECISE", "ERFC.PRECISE",
        "EXPAND", "EXPON.DIST", "F.DIST", "F.DIST.RT", "F.INV", "F.INV.RT", "F.TEST", "FILTER", "FILTERXML",
        "FLOOR.MATH", "FLOOR.PRECISE", "FORECAST.ETS", "FORECAST.ETS.CONFINT", "FORECAST.ETS.SEASONALITY",
        "FORECAST.ETS.STAT", "FORECAST.LINEAR", "FORMULATEXT", "GAMMA", "GAMMA.DIST", "GAMMA.INV", "GAMMALN.PRECISE",
        "GAUSS", "GROUPBY", "HSTACK", "HYPGEOM.DIST", "IFNA", "IFS", "IMAGE", "ISFORMULA", "ISOMITTED", "ISOWEEKNUM",
        "LAMBDA", "LET", "LOGNORM.DIST", "LOGNORM.INV", "MAKEARRAY", "MAP", "MAXIFS", "MINIFS", "MODE.MULT",
        "MODE.SNGL", "MUNIT", "NEGBINOM.DIST", "NORM.DIST", "NORM.INV", "NORM.S.DIST", "NORM.S.INV", "NUMBERVALUE",
        "PDURATION", "PERCENTILE.EXC", "PERCENTILE.INC", "PERCENTOF", "PERCENTRANK.EXC", "PERCENTRANK.INC",
        "PERMUTATIONA", "PHI", "PIVOTBY", "POISSON.DIST", "QUARTILE.EXC", "QUARTILE.INC", "RANDARRAY", "RANK.AVG",
        "RANK.EQ", "REDUCE", "REGEXEXTRACT", "REGEXREPLACE", "REGEXTEST", "RRI", "SCAN", "SEC", "SECH", "SEQUENCE",
        "SHEET", "SHEETS", "SINGLE", "SKEW.P", "SORT", "SORTBY", "STDEV.P", "STDEV.S", "STOCKHISTORY", "SWITCH",
        "T.DIST", "T.DIST.2T", "T.DIST.RT", "T.INV", "T.INV.2T", "T.TEST", "TAKE", "TEXTAFTER", "TEXTBEFORE",
        "TEXTJOIN", "TEXTSPLIT", "TOCOL", "TOROW", "TRIMRANGE", "UNICHAR", "UNICODE", "UNIQUE", "VALUETOTEXT",
        "VAR.P", "VAR.S", "VSTACK", "WEBSERVICE", "WEIBULL.DIST", "WRAPCOLS", "WRAPROWS", "XLOOKUP", "XMATCH", "XOR",
        "Z.TEST",
    ]

    private static let futurePrefix = "_xlfn."
    private static let worksheetPrefix = "_xlws."

    /// The formula as the file stores it: each future function called with `_xlfn.` (and `_xlws.`).
    static func toFile(_ formula: String) -> String { prefixes(formula, add: true) }

    /// The formula as the model keeps it: the `_xlfn.` and `_xlws.` prefixes of function calls removed.
    static func fromFile(_ formula: String) -> String { prefixes(formula, add: false) }

    private static func prefixes(_ formula: String, add: Bool) -> String {
        if !add && formula.range(of: "_xl", options: .caseInsensitive) == nil { return formula }
        let text = Array(formula.unicodeScalars)
        var result = String.UnicodeScalarView()
        var index = 0
        func isName(_ scalar: Unicode.Scalar) -> Bool { isNameLetterOrDigit(scalar) || scalar == "_" || scalar == "." || scalar == "$" }
        while index < text.count {
            let character = text[index]
            if character == "\"" || character == "'" || character == "[" {
                let end = quotedEnd(text, index)
                result.append(contentsOf: text[index..<end])
                index = end
                continue
            }
            if isLetter(character) || character == "_", index == 0 || !isName(text[index - 1]) {
                var end = index
                while end < text.count && (isNameLetterOrDigit(text[end]) || text[end] == "_" || text[end] == ".") { end += 1 }
                var name = String(String.UnicodeScalarView(text[index..<end]))
                if end < text.count && text[end] == "(" {
                    var function = name
                    for prefix in [futurePrefix, worksheetPrefix] where function.lowercased().hasPrefix(prefix) {
                        function = String(function.dropFirst(prefix.count))
                    }
                    let future = futureFunctions.contains(function.uppercased())
                    if add && future {
                        result.append(contentsOf: futurePrefix.unicodeScalars)
                        if ["FILTER", "SORT"].contains(function.uppercased()) { result.append(contentsOf: worksheetPrefix.unicodeScalars) }
                    }
                    name = add && !future ? name : function
                }
                result.append(contentsOf: name.unicodeScalars)
                index = end
                continue
            }
            result.append(character)
            index += 1
        }
        return String(result)
    }

    /// The index after a string (`"…"`), a quoted sheet name (`'…'`) or a bracketed part starting at `start`.
    private static func quotedEnd(_ text: [Unicode.Scalar], _ start: Int) -> Int {
        if text[start] == "[" {
            // Structured references nest ([[#This Row],[Col]]) and escape a bracket with an apostrophe ([Q']A]).
            var depth = 0
            var index = start
            while index < text.count {
                if text[index] == "'" {
                    index += 1
                } else if text[index] == "[" {
                    depth += 1
                } else if text[index] == "]" {
                    depth -= 1
                    if depth == 0 { return index + 1 }
                }
                index += 1
            }
            return text.count
        }
        let close: Unicode.Scalar = text[start]
        var end = start + 1
        while end < text.count && !(text[end] == close && (close == "]" || end + 1 >= text.count || text[end + 1] != close)) {
            end += text[end] == close && close != "]" ? 2 : 1
        }
        return min(end + 1, text.count)
    }

    static func shift(_ formula: String, rows: Int, columns: Int) -> String {
        let text = Array(formula.unicodeScalars)
        var result = String.UnicodeScalarView()
        var index = 0
        func isName(_ scalar: Unicode.Scalar) -> Bool { isNameLetterOrDigit(scalar) || scalar == "_" || scalar == "." || scalar == "$" }
        while index < text.count {
            let character = text[index]
            if character == "\"" || character == "'" || character == "[" {
                let end = quotedEnd(text, index)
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

    /// Any letter or decimal digit (as .NET's char.IsLetterOrDigit): a name such as Umsätze2024 must not end in what
    /// looks like a reference (TZE2024).
    private static func isNameLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: return true
        default: return false
        }
    }
    private static func letterValue(_ scalar: Unicode.Scalar) -> Int { Int(scalar.value | 0x20) - 0x60 }

    /// A whole-column (`A:C`, `$A:$A`) or whole-row (`1:3`) reference, moved.
    private static func lineRange(_ text: [Unicode.Scalar], _ start: Int, _ rows: Int, _ columns: Int) -> (Int, String)? {
        guard let first = line(text, start), first.end < text.count, text[first.end] == ":",
              let last = line(text, first.end + 1), last.isColumn == first.isColumn else { return nil }
        if last.end < text.count {
            let next = text[last.end]
            if isNameLetterOrDigit(next) || next == "_" || next == "." || next == "$" || next == "(" || next == "!" { return nil }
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
            if isNameLetterOrDigit(next) || next == "_" || next == "." || next == "$" || next == "(" || next == "!" { return nil }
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
