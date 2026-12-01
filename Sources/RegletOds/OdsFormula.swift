import Foundation
import RegletCore

/// Translates formulas between the model's Excel syntax (A1 references, `,` between arguments, without the leading `=`)
/// and OpenFormula as ODF stores it (`of:=`, `[.A1]`, `;`), ADR-0047 step 2. Port of the .NET `OdsFormula`.
enum OdsFormula {
    /// Excel functions ODF stores with the `COM.MICROSOFT.` prefix: the names LibreOffice 26.8 writes when it saves an
    /// XLSX as ODS (without the prefix they give #NAME?). Older dotted names (ERROR.TYPE, DAYS360) fail with it.
    private static let microsoft: Set<String> = [
        "AGGREGATE", "BETA.DIST", "BETA.INV", "BINOM.DIST", "BINOM.INV", "CEILING", "CEILING.MATH", "CEILING.PRECISE",
        "CHISQ.DIST", "CHISQ.DIST.RT", "CHISQ.INV", "CHISQ.INV.RT", "CHISQ.TEST", "CHOOSECOLS", "CHOOSEROWS",
        "CONCAT", "CONFIDENCE.NORM", "CONFIDENCE.T", "COVARIANCE.P", "COVARIANCE.S", "DROP", "ERF.PRECISE",
        "ERFC.PRECISE", "EXPAND", "EXPON.DIST", "F.DIST.RT", "F.INV.RT", "F.TEST", "FILTER", "FILTERXML", "FLOOR",
        "FLOOR.MATH", "FLOOR.PRECISE", "FORECAST.ETS", "FORECAST.ETS.CONFINT", "FORECAST.ETS.SEASONALITY",
        "FORECAST.ETS.STAT", "FORECAST.LINEAR", "GAMMA.DIST", "GAMMA.INV", "GAMMALN.PRECISE", "HSTACK",
        "HYPGEOM.DIST", "IFS", "ISO.CEILING", "LET", "LOGNORM.DIST", "LOGNORM.INV", "MAXIFS", "MINIFS", "MODE.MULT",
        "MODE.SNGL", "NEGBINOM.DIST", "NETWORKDAYS.INTL", "NORM.DIST", "NORM.INV", "NORM.S.DIST", "NORM.S.INV",
        "PERCENTILE.EXC", "PERCENTILE.INC", "PERCENTRANK.EXC", "PERCENTRANK.INC", "POISSON.DIST", "QUARTILE.EXC",
        "QUARTILE.INC", "RANDARRAY", "RANK.AVG", "RANK.EQ", "SEQUENCE", "SORT", "SORTBY", "STDEV.P", "STDEV.S",
        "SWITCH", "T.DIST", "T.DIST.2T", "T.DIST.RT", "T.INV", "T.INV.2T", "T.TEST", "TAKE", "TEXTAFTER",
        "TEXTBEFORE", "TEXTJOIN", "TEXTSPLIT", "TOCOL", "TOROW", "UNIQUE", "VAR.P", "VAR.S", "VSTACK", "WEBSERVICE",
        "WEIBULL.DIST", "WORKDAY.INTL", "WRAPCOLS", "WRAPROWS", "XLOOKUP", "XMATCH", "Z.TEST",
    ]

    /// Excel functions whose ODF name differs (as LibreOffice 26.8 saves them); the reader maps them back.
    private static let renamed: [String: String] = [
        "FORMULATEXT": "FORMULA", "F.DIST": "FDIST", "F.INV": "FINV", "SKEW.P": "SKEWP",
        "FDIST": "LEGACY.FDIST", "FINV": "LEGACY.FINV", "CHIDIST": "LEGACY.CHIDIST", "CHIINV": "LEGACY.CHIINV",
        "CHITEST": "LEGACY.CHITEST", "NORMSDIST": "LEGACY.NORMSDIST", "NORMSINV": "LEGACY.NORMSINV",
        "TDIST": "LEGACY.TDIST",
    ]

    private static let renamedBack = Dictionary(uniqueKeysWithValues: renamed.map { ($0.value, $0.key) })

    /// ODF functions without the prefix that are not Excel's function of the same name.
    private static let odfOnly = ["CEILING": "CEILING.MATH", "FLOOR": "FLOOR.MATH"]

    private static let microsoftPrefix = "COM.MICROSOFT."

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern)
    }

    private static let excelReference = regex(
        #"(?:(?<sheet>'(?:[^']|'')+'|[A-Za-z_\x{00C0}-\x{FFFF}][\w.\x{00C0}-\x{FFFF}]*)!)?(?<ref>\$?[A-Za-z]{1,3}\$?[0-9]{1,7}(?::\$?[A-Za-z]{1,3}\$?[0-9]{1,7})?|\$?[A-Za-z]{1,3}:\$?[A-Za-z]{1,3}|\$?[0-9]{1,7}:\$?[0-9]{1,7})(?![\w.(!\x{00C0}-\x{FFFF}])"#)
    private static let name = regex(#"[A-Za-z_\x{00C0}-\x{FFFF}][\w.\x{00C0}-\x{FFFF}]*"#)
    private static let numberToken = regex(#"(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][+-]?[0-9]+)?"#)
    private static let errorToken = regex(#"#(?:N/A|DIV/0!|VALUE!|REF!|NAME\?|NUM!|NULL!|GETTING_DATA)"#)

    /// The match of `pattern` that starts exactly at `index` (in UTF-16 units), as .NET's `\G` gives it.
    private static func match(_ pattern: NSRegularExpression, _ text: NSString, _ index: Int) -> NSTextCheckingResult? {
        pattern.firstMatch(in: text as String, options: [.anchored], range: NSRange(location: index, length: text.length - index))
    }

    private static func isDigit(_ c: unichar) -> Bool { c >= 48 && c <= 57 }

    /// Excel's formula as OpenFormula (`of:=…`); nil and the reason when it uses something not translated.
    static func toOpenFormula(_ excel: String) -> (formula: String?, problem: String?) {
        if excel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return (nil, "an empty formula") }
        let text = excel as NSString
        var output = "of:="
        var groups: [Bool] = []
        var index = 0
        while index < text.length {
            let c = text.character(at: index)
            if c == 34 {
                guard let end = stringEnd(text, index) else { return (nil, "an unterminated string") }
                output += text.substring(with: NSRange(location: index, length: end - index))
                index = end
            } else if c == 35, let error = match(errorToken, text, index) {
                output += text.substring(with: error.range)
                index += error.range.length
            } else if c == 35 {
                return (nil, "the spill operator (#) or an unknown error value")
            } else if let reference = match(excelReference, text, index) {
                // Beyond XFD or row 1 048 576 it is a name in Excel (XFE1), not a cell.
                let cell = text.substring(with: reference.range(withName: "ref"))
                guard inSheet(cell) else { return (nil, "the name '\(cell)' (defined names are not translated)") }
                let sheetRange = reference.range(withName: "sheet")
                let sheet = sheetRange.location == NSNotFound ? "" : text.substring(with: sheetRange)
                output += openReference(sheet, text.substring(with: reference.range(withName: "ref")))
                index += reference.range.length
            } else if isDigit(c) || (c == 46 && index + 1 < text.length && isDigit(text.character(at: index + 1))) {
                let number = match(numberToken, text, index)!
                output += text.substring(with: number.range)
                index += number.range.length
            } else if let found = match(name, text, index) {
                let word = text.substring(with: found.range)
                index += found.range.length
                let isCall = index < text.length && text.character(at: index) == 40
                let upper = word.uppercased()
                if isCall {
                    let function = stripExcelPrefix(word)
                    output += renamed[function.uppercased()]
                        ?? (microsoft.contains(function.uppercased()) ? microsoftPrefix + function.uppercased() : function)
                } else if upper == "TRUE" || upper == "FALSE" {
                    output += upper + "()"
                } else {
                    return (nil, "the name '\(word)' (defined names are not translated)")
                }
            } else {
                switch c {
                case 40:
                    // A call's parenthesis follows its name directly; anything else groups an expression.
                    groups.append(index > 0 && !output.isEmpty && startsWithName(lastWord(output)))
                    output += "("
                case 41:
                    guard !groups.isEmpty else { return (nil, "an unbalanced parenthesis") }
                    groups.removeLast()
                    output += ")"
                case 44:
                    guard groups.last == true else { return (nil, "the union operator (a comma outside a function call)") }
                    output += ";"
                case 123, 125:
                    return (nil, "an array constant")
                case 91:
                    return (nil, "a structured table reference")
                case 33, 39:
                    return (nil, "a reference to another workbook or an invalid sheet reference")
                case 59:
                    return (nil, "a semicolon (Excel separates arguments with commas)")
                default:
                    // shortcut: a space between two references (Excel's intersection) is copied as a space.
                    output += text.substring(with: NSRange(location: index, length: 1))
                }
                index += 1
            }
        }
        return groups.isEmpty ? (output, nil) : (nil, "an unbalanced parenthesis")
    }

    /// OpenFormula as Excel's syntax (for the reader); nil and the reason when it cannot be translated.
    static func toExcel(_ openFormula: String) -> (formula: String?, problem: String?) {
        var body = openFormula.hasPrefix("of:") ? String(openFormula.dropFirst(3)) : openFormula
        if body.hasPrefix("=") { body.removeFirst() }
        let text = body as NSString
        var output = ""
        var groups: [Bool] = []
        var index = 0
        while index < text.length {
            let c = text.character(at: index)
            if c == 34 {
                guard let end = stringEnd(text, index) else { return (nil, "an unterminated string") }
                output += text.substring(with: NSRange(location: index, length: end - index))
                index = end
            } else if c == 91 {
                guard let end = referenceEnd(text, index),
                      let reference = excelReferenceOf(text.substring(with: NSRange(location: index + 1, length: end - index - 2))) else {
                    return (nil, "a reference that is not a cell, area, column or row of this workbook")
                }
                output += reference
                index = end
            } else if c == 35, let error = match(errorToken, text, index) {
                output += text.substring(with: error.range)
                index += error.range.length
            } else if isDigit(c) || (c == 46 && index + 1 < text.length && isDigit(text.character(at: index + 1))) {
                let number = match(numberToken, text, index)!
                output += text.substring(with: number.range)
                index += number.range.length
            } else if let found = match(name, text, index) {
                let word = text.substring(with: found.range)
                index += found.range.length
                let isMicrosoft = word.uppercased().hasPrefix(microsoftPrefix)
                let function = isMicrosoft ? String(word.dropFirst(microsoftPrefix.count)) : word
                let rest = text.substring(from: index)
                if ["TRUE", "FALSE"].contains(function.uppercased()) && rest.hasPrefix("()") {
                    output += function.uppercased()
                    index += 2
                } else if index < text.length && text.character(at: index) == 40 {
                    // LibreOffice keeps a function it does not know with Excel's prefix, in lower case (_xlfn.regextest).
                    let unknown = stripExcelPrefix(function)
                    // ODF's own CEILING and FLOOR round as Excel's CEILING.MATH and FLOOR.MATH (as LibreOffice saves them).
                    output += (isMicrosoft ? nil : odfOnly[function.uppercased()]) ?? renamedBack[function.uppercased()]
                        ?? (unknown.count != function.count ? unknown.uppercased() : function)
                } else {
                    return (nil, "the name '\(word)' (named ranges are not translated)")
                }
            } else {
                switch c {
                case 40:
                    groups.append(startsWithName(lastWord(output)))
                    output += "("
                case 41:
                    guard !groups.isEmpty else { return (nil, "an unbalanced parenthesis") }
                    groups.removeLast()
                    output += ")"
                case 59:
                    guard groups.last == true else { return (nil, "a separator outside a function call") }
                    output += ","
                case 123, 125, 33, 126:
                    return (nil, "an array constant or a reference operator")
                default:
                    output += text.substring(with: NSRange(location: index, length: 1))
                }
                index += 1
            }
        }
        return groups.isEmpty ? (output, nil) : (nil, "an unbalanced parenthesis")
    }

    /// The index after the closing quote of a string literal (`""` inside is an escaped quote); nil if none.
    private static func stringEnd(_ text: NSString, _ start: Int) -> Int? {
        var index = start + 1
        while index < text.length {
            if text.character(at: index) == 34 {
                if index + 1 < text.length && text.character(at: index + 1) == 34 {
                    index += 2
                    continue
                }
                return index + 1
            }
            index += 1
        }
        return nil
    }

    /// The index after the `]` of an OpenFormula reference, skipping quoted sheet names; nil if none.
    private static func referenceEnd(_ text: NSString, _ start: Int) -> Int? {
        var quoted = false
        var index = start + 1
        while index < text.length {
            let c = text.character(at: index)
            if c == 39 {
                quoted.toggle()
            } else if c == 93 && !quoted {
                return index + 1
            }
            index += 1
        }
        return nil
    }

    /// The word that ends the output so far (a function name before its parenthesis).
    private static func lastWord(_ output: String) -> String {
        let units = Array(output.utf16)
        var start = units.count
        while start > 0 {
            let c = units[start - 1]
            let isWord = (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 46
                || (c >= 0xC0 && Character(Unicode.Scalar(c) ?? " ").isLetter)
            if !isWord { break }
            start -= 1
        }
        return String(decoding: units[start...], as: UTF16.self)
    }

    private static func startsWithName(_ word: String) -> Bool {
        let text = word as NSString
        return text.length > 0 && match(name, text, 0) != nil
    }

    private static func stripExcelPrefix(_ name: String) -> String {
        var rest = Substring(name)
        while rest.prefix(6).lowercased() == "_xlfn." || rest.prefix(6).lowercased() == "_xlws." { rest = rest.dropFirst(6) }
        return String(rest)
    }

    /// `'Sheet 2'`/`Data` and `A1:B2` as `['Sheet 2'.A1:.B2]`; a sheet name is always quoted.
    private static func openReference(_ sheet: String, _ reference: String) -> String {
        let prefix = sheet.isEmpty ? "" : sheet.hasPrefix("'") ? sheet : "'" + sheet + "'"
        let parts = reference.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 1 ? "[\(prefix).\(parts[0])]" : "[\(prefix).\(parts[0]):.\(parts[1])]"
    }

    /// The inside of an OpenFormula reference (`.A1`, `$'Sheet 2'.A1:.B2`) in Excel's syntax; nil if it is no local reference.
    private static func excelReferenceOf(_ inside: String) -> String? {
        var sheet: String?
        var cells: [String] = []
        var first = true
        for part in splitArea(inside) {
            guard let dot = lastDotOutsideQuotes(part) else { return nil }
            var partSheet = String(part[..<dot])
            while partSheet.hasPrefix("$") { partSheet.removeFirst() }
            // 'file:///x.ods'#$Sheet1 (another file) and #REF! (a deleted sheet): a '#' outside quotes is no sheet of this workbook.
            var quoted = false
            for character in partSheet {
                if character == "'" { quoted.toggle() } else if character == "#" && !quoted { return nil }
            }
            if !partSheet.isEmpty {
                // An area's second part may repeat the sheet; another sheet (a 3-D reference), or a sheet only on the
                // second part ([.A1:$Sheet1.B2], whose first part is on the formula's own sheet), is not translated.
                if let sheet, sheet != partSheet { return nil }
                if sheet == nil && !first { return nil }
                sheet = partSheet
            }
            first = false
            cells.append(String(part[part.index(after: dot)...]))
        }
        let reference = cells.joined(separator: ":")
        let text = reference as NSString
        guard let found = match(excelReference, text, 0), found.range.length == text.length, inSheet(reference) else { return nil }
        guard let sheet else { return reference }
        return excelSheet(sheet) + "!" + reference
    }

    private static func splitArea(_ inside: String) -> [String] {
        var quoted = false
        for index in inside.indices {
            if inside[index] == "'" {
                quoted.toggle()
            } else if inside[index] == ":" && !quoted {
                return [String(inside[..<index]), String(inside[inside.index(after: index)...])]
            }
        }
        return [inside]
    }

    private static func lastDotOutsideQuotes(_ part: String) -> String.Index? {
        var quoted = false
        var last: String.Index?
        for index in part.indices {
            if part[index] == "'" {
                quoted.toggle()
            } else if part[index] == "." && !quoted {
                last = index
            }
        }
        return last
    }

    /// A sheet name as Excel writes it: bare when it is a plain word that is no cell reference, quoted otherwise.
    private static func excelSheet(_ sheet: String) -> String {
        let name = sheet.count >= 2 && sheet.hasPrefix("'") && sheet.hasSuffix("'")
            ? String(sheet.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'") : sheet
        let isAscii = { (c: Character) in c.isASCII && (c.isLetter || c.isNumber || c == "_") }
        // A name Excel would read as a cell (A1, R1C1, R, C) or a boolean is quoted.
        let plain = !name.isEmpty && (name.first!.isASCII && (name.first!.isLetter || name.first! == "_")) && name.allSatisfy(isAscii)
            && match(excelReference, name as NSString, 0) == nil && name.range(of: #"^(?:[Rr][0-9]*[Cc]?[0-9]*|[Cc][0-9]*)$"#, options: .regularExpression) == nil
            && !["TRUE", "FALSE"].contains(name.uppercased())
        return plain ? name : "'" + name.replacingOccurrences(of: "'", with: "''") + "'"
    }

    /// Whether a cell, area, column or row reference (with or without `$`) lies inside the sheet: columns up to XFD,
    /// rows up to 1 048 576.
    private static func inSheet(_ reference: String) -> Bool {
        reference.replacingOccurrences(of: "$", with: "").split(separator: ":", omittingEmptySubsequences: false).allSatisfy { part in
            let part = String(part)
            if !part.isEmpty && part.allSatisfy({ $0.isASCII && $0.isNumber }) {
                guard let row = Int(part) else { return false }
                return (1...CellReference.maxRow).contains(row)
            }
            if !part.isEmpty && part.allSatisfy({ $0.isASCII && $0.isLetter }) { return CellReference.parse(part + "1") != nil }
            return CellReference.parse(part) != nil
        }
    }
}

