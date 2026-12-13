import Foundation
import RegletCore
import RegletXml

/// Data sources of a mail merge (port of the .NET `MergeDataSource`, AJ03): CSV, XML, JSON and Excel (xlsx). The rows
/// come back as dictionaries of name and value, ready for `MailMerge.merge` and `DocumentTemplate.repeatRegion`; the
/// first row of a CSV or a spreadsheet holds the names. .NET looks names up ignoring case; a Swift dictionary does
/// not, so names keep the spelling of their first appearance and a later one that differs only in case overwrites
/// that entry's value.
public enum MergeDataSource {
    /// Reads the rows of CSV text (RFC 4180: a quoted field may contain the separator and line breaks). The first line
    /// holds the names of the fields.
    /// - Throws: `RegletError.validation` when a line has more fields than the header.
    public static func fromCsv(_ text: String, separator: Unicode.Scalar = ",") throws -> [[String: String?]] {
        var rows: [[String: String?]] = []
        var header: [String]?
        for fields in csvRows(text, separator) {
            guard let names = header else {
                header = fields
                continue
            }
            if fields.count == 1 && fields[0].isEmpty { continue } // an empty line
            if fields.count > names.count {
                throw RegletError.validation("The CSV row has \(fields.count) fields, the header has \(names.count).")
            }
            var row = Row()
            for (index, name) in names.enumerated() where !name.isEmpty {
                row.set(name, index < fields.count ? fields[index] : nil)
            }
            rows.append(row.values)
        }
        return rows
    }

    /// Reads the rows of a CSV file (UTF-8 or UTF-16 with a byte order mark).
    public static func fromCsvFile(_ path: String, separator: Unicode.Scalar = ",") throws -> [[String: String?]] {
        try fromCsv(try readText(path), separator: separator)
    }

    /// Reads the rows of XML. Every element with the given name (without a namespace) is a row; its attributes and its
    /// child elements are the fields. Without a name, the child elements of the root element are the rows.
    /// - Throws: `RegletError.validation` when the XML is not well formed (a DTD is refused).
    public static func fromXml(_ text: String, rowElement: String? = nil) throws -> [[String: String?]] {
        let root: XmlElement
        do {
            root = try XmlPullParser.parse(Array(text.utf8))
        } catch let error as XmlError {
            throw RegletError.validation("The XML data source is not well formed: \(error.message)")
        }
        let elements = rowElement.map { name in
            // By local name, as the fields are read: a default namespace of the file does not hide the rows.
            root.descendants().filter { $0.name.localName == name || "{\($0.name.namespace)}\($0.name.localName)" == name }
        } ?? root.elements
        return elements.map { element in
            var row = Row()
            for attribute in element.attributes { row.set(attribute.name.localName, attribute.value) }
            for child in element.elements { row.set(child.name.localName, child.allText) }
            return row.values
        }
    }

    /// Reads the rows of an XML file.
    public static func fromXmlFile(_ path: String, rowElement: String? = nil) throws -> [[String: String?]] {
        try fromXml(try readText(path), rowElement: rowElement)
    }

    /// Reads the rows of JSON: an array of objects. The name of a property is the name of the field; null stays nil,
    /// a number and a boolean are kept as written, a nested object or array as its JSON text.
    /// - Throws: `RegletError.validation` when the JSON is not well formed or no array of objects.
    public static func fromJson(_ text: String) throws -> [[String: String?]] {
        try MergeJsonReader.readRows(text)
    }

    /// Reads the rows of a JSON file.
    public static func fromJsonFile(_ path: String) throws -> [[String: String?]] {
        try fromJson(try readText(path))
    }

    /// Reads the rows of an Excel workbook (xlsx): the first sheet in workbook order, whose first line holds the names
    /// of the fields. Only the stored values are read, no formulas, no date formatting.
    /// - Throws: `RegletError.validation` when the bytes are no xlsx package or a part is too large.
    public static func fromExcel(_ bytes: [UInt8]) throws -> [[String: String?]] {
        let zip = try ZipReader(bytes)
        let sharedStrings = try readSharedStrings(zip)
        let workbook = try readPart(zip, "xl/workbook.xml")
        guard let firstSheet = workbook.descendants().first(where: { $0.name.localName == "sheets" })?
            .elements.first(where: { $0.name.localName == "sheet" }) else {
            throw RegletError.validation("The Excel file has no sheet.")
        }
        let sheet = try readWorksheet(zip, firstSheet)

        var rows: [[String: String?]] = []
        var header: [String]?
        for row in sheet.descendants() where row.name.localName == "row" {
            var cells: [String] = []
            for cell in row.elements where cell.name.localName == "c" {
                let column = try columnIndex(cell.attribute("", "r"))
                // No field there: padding up to it would cost up to 16,384 cells per row.
                if let header, column >= header.count { continue }
                while cells.count < column { cells.append("") }
                cells.append(cellValue(cell, sharedStrings))
            }
            guard let names = header else {
                header = cells
                continue
            }
            if cells.count == 1 && cells[0].isEmpty { continue } // an empty line
            var result = Row()
            for (index, name) in names.enumerated() where !name.isEmpty {
                result.set(name, index < cells.count ? cells[index] : nil)
            }
            rows.append(result.values)
        }
        return rows
    }

    /// Reads the rows of an Excel workbook file.
    public static func fromExcelFile(_ path: String) throws -> [[String: String?]] {
        try fromExcel(try readBytes(path))
    }

    /// Reads one rectangular named range of an Excel workbook; its first row holds the names of the fields. Columns
    /// after the last name are not read.
    /// - Throws: `RegletError.invalidArgument` for a blank name; `RegletError.validation` when the name is missing,
    ///   ambiguous, or no rectangular range on a sheet of the workbook.
    public static func fromExcel(_ bytes: [UInt8], namedRange: String) throws -> [[String: String?]] {
        guard !namedRange.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The named range must not be empty.")
        }
        let zip = try ZipReader(bytes)
        let workbook = try readPart(zip, "xl/workbook.xml")
        let definitions = workbook.descendants().filter {
            $0.name.localName == "definedName" && ($0.attribute("", "name")?.caseInsensitiveCompare(namedRange) == .orderedSame)
        }
        guard definitions.count == 1 else { throw RegletError.validation("Excel named range '\(namedRange)' is missing or ambiguous.") }
        let reference = definitions[0].allText
        guard let separator = reference.lastIndex(of: "!"), separator > reference.startIndex else {
            throw RegletError.validation("The Excel name must refer to one rectangular range on a sheet.")
        }
        var sheetName = String(reference[..<separator])
        if sheetName.count >= 2, sheetName.hasPrefix("'"), sheetName.hasSuffix("'") {
            sheetName = String(sheetName.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        if sheetName.contains("[") || sheetName.contains("]") { throw RegletError.validation("External Excel ranges are not supported.") }
        let bounds = reference[reference.index(after: separator)...].split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(bounds.count) else { throw RegletError.validation("The Excel name must refer to one rectangular range.") }
        let (firstColumn, firstRow) = try parseCell(String(bounds[0]))
        var (lastColumn, lastRow) = try parseCell(String(bounds[bounds.count - 1]))
        guard lastColumn >= firstColumn, lastRow >= firstRow else { throw RegletError.validation("The Excel range is reversed.") }

        let sheets = workbook.descendants().filter {
            $0.name.localName == "sheet" && ($0.attribute("", "name")?.caseInsensitiveCompare(sheetName) == .orderedSame)
        }
        guard sheets.count == 1 else { throw RegletError.validation("The Excel worksheet is missing.") }
        let worksheet = try readWorksheet(zip, sheets[0])
        let sharedStrings = try readSharedStrings(zip)
        var rows: [[String: String?]] = []
        var header: [String]?
        for row in worksheet.descendants() where row.name.localName == "row" {
            guard let text = row.attribute("", "r"), !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let rowNumber = Int(text), rowNumber >= firstRow, rowNumber <= lastRow else { continue }
            var cells = [String?](repeating: nil, count: lastColumn - firstColumn + 1)
            for cell in row.elements where cell.name.localName == "c" {
                let (column, cellRow) = try parseCell(cell.attribute("", "r") ?? "")
                if cellRow == rowNumber, column >= firstColumn, column <= lastColumn {
                    cells[column - firstColumn] = cellValue(cell, sharedStrings)
                }
            }
            if rowNumber == firstRow {
                guard header == nil else { throw RegletError.validation("The Excel range has a duplicate header row.") }
                let names = cells.map { $0 ?? "" }
                // Columns after the last field name are never read: rows then cost the fields, not the range width.
                let trimmed = Array(names.prefix(max(1, (names.lastIndex { !$0.isEmpty } ?? -1) + 1)))
                header = trimmed
                lastColumn = firstColumn + trimmed.count - 1
                continue
            }
            guard let names = header else { throw RegletError.validation("The Excel range's header row is missing or out of order.") }
            if cells.allSatisfy({ $0?.isEmpty ?? true }) { continue }
            var result = Row()
            for (index, name) in names.enumerated() where !name.isEmpty { result.set(name, cells[index]) }
            rows.append(result.values)
        }
        guard header != nil else { throw RegletError.validation("The Excel range's header row is missing.") }
        return rows
    }

    /// Reads a named rectangular range of an Excel workbook file.
    public static func fromExcelFile(_ path: String, namedRange: String) throws -> [[String: String?]] {
        try fromExcel(try readBytes(path), namedRange: namedRange)
    }

    // MARK: - Support

    /// A row whose names are unique ignoring case, as the .NET dictionary with `OrdinalIgnoreCase`.
    private struct Row {
        var values: [String: String?] = [:]
        private var keys: [String: String] = [:]

        mutating func set(_ name: String, _ value: String?) {
            let key = keys[name.lowercased()] ?? name
            keys[name.lowercased()] = key
            values[key] = .some(value)
        }
    }

    /// The last column of an xlsx sheet (XFD); a larger reference would allocate unbounded empty cells.
    private static let maxExcelColumns = 16_384

    private static func readBytes(_ path: String) throws -> [UInt8] {
        guard let data = FileManager.default.contents(atPath: path) else {
            throw RegletError.invalidArgument("The file '\(path)' cannot be read.")
        }
        return [UInt8](data)
    }

    /// The text of a file as .NET's `StreamReader` with byte-order-mark detection reads it (UTF-8 by default).
    private static func readText(_ path: String) throws -> String {
        let bytes = try readBytes(path)
        if bytes.starts(with: [0xFE, 0xFF]) || bytes.starts(with: [0xFF, 0xFE]),
           let text = String(data: Data(bytes), encoding: .utf16) {
            return text
        }
        return String(decoding: bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? Array(bytes.dropFirst(3)) : bytes, as: UTF8.self)
    }

    private static func readPart(_ zip: ZipReader, _ name: String) throws -> XmlElement {
        guard let entry = zip.allEntries.first(where: { $0.name == name }) else {
            throw RegletError.validation("Excel part '\(name)' is missing.")
        }
        do {
            return try XmlPullParser.parse(try ReaderGuard.readBoundedBytes(zip, entry, limit: ReaderGuard.maxDecodedBytes))
        } catch let error as XmlError {
            throw RegletError.validation("The Excel file contains invalid XML: \(error.message)")
        }
    }

    private static func readWorksheet(_ zip: ZipReader, _ sheet: XmlElement) throws -> XmlElement {
        let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        guard let relationshipId = sheet.attribute(relationships, "id") else { throw RegletError.validation("The Excel worksheet is missing.") }
        let rels = try readPart(zip, "xl/_rels/workbook.xml.rels")
        let matches = rels.descendants().filter { $0.name.localName == "Relationship" && $0.attribute("", "Id") == relationshipId }
        guard matches.count == 1, matches[0].attribute("", "TargetMode") != "External",
              (matches[0].attribute("", "Type") ?? "").hasSuffix("/worksheet") else {
            throw RegletError.validation("The Excel worksheet relationship is invalid.")
        }
        guard let target = matches[0].attribute("", "Target"),
              let base = URL(string: "http://xlsx.local/xl/workbook.xml"),
              let url = URL(string: target, relativeTo: base)?.absoluteURL,
              url.host == "xlsx.local", url.query == nil, url.fragment == nil else {
            throw RegletError.validation("The Excel worksheet target is invalid.")
        }
        // URL.path is already unescaped.
        return try readPart(zip, String(url.path.drop { $0 == "/" }))
    }

    private static func parseCell(_ reference: String) throws -> (column: Int, row: Int) {
        let scalars = Array(reference.unicodeScalars)
        var split = 0
        if split < scalars.count, scalars[split] == "$" { split += 1 }
        let columnStart = split
        while split < scalars.count, scalars[split].isASCII, scalars[split].properties.isAlphabetic { split += 1 }
        let columnLength = split - columnStart
        if split < scalars.count, scalars[split] == "$" { split += 1 }
        let rowText = String(String.UnicodeScalarView(scalars[split...]))
        guard (1...3).contains(columnLength), !rowText.isEmpty, rowText.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }),
              let row = Int(rowText), (1...1_048_576).contains(row) else {
            throw RegletError.validation("The Excel range has an invalid cell reference.")
        }
        return (try columnIndex(String(String.UnicodeScalarView(scalars[columnStart..<(columnStart + columnLength)]))), row)
    }

    /// The shared strings of the workbook (the values of the text cells).
    private static func readSharedStrings(_ zip: ZipReader) throws -> [String] {
        guard zip.contains("xl/sharedStrings.xml") else { return [] }
        let document = try readPart(zip, "xl/sharedStrings.xml")
        return document.descendants().filter { $0.name.localName == "si" }.map { item in
            item.descendants().filter { $0.name.localName == "t" }.map(\.allText).joined()
        }
    }

    /// The text of a cell.
    private static func cellValue(_ cell: XmlElement, _ sharedStrings: [String]) -> String {
        let type = cell.attribute("", "t")
        if type == "inlineStr" {
            return cell.descendants().filter { $0.name.localName == "t" }.map(\.allText).joined()
        }
        guard let value = cell.elements.first(where: { $0.name.localName == "v" })?.allText else { return "" }
        if type == "s", let index = Int(value.trimmingCharacters(in: .whitespaces)), index >= 0, index < sharedStrings.count {
            return sharedStrings[index]
        }
        if type == "b" { return value == "1" ? "true" : "false" }
        return value
    }

    /// The column index of a cell reference (A = 0).
    private static func columnIndex(_ reference: String?) throws -> Int {
        guard let reference else { return 0 }
        var index = 0
        for scalar in reference.unicodeScalars {
            guard scalar.isASCII, scalar.properties.isAlphabetic else { break }
            index = index * 26 + Int(scalar.value | 0x20) - 0x60
            if index > maxExcelColumns { throw RegletError.validation("The Excel cell reference is outside the sheet.") }
        }
        return max(0, index - 1)
    }

    /// The fields of the CSV lines. Works on Unicode scalars so that "\r\n" stays two characters.
    private static func csvRows(_ text: String, _ separator: Unicode.Scalar) -> [[String]] {
        var rows: [[String]] = []
        var fields: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false
        let scalars = Array(text.unicodeScalars)
        var index = 0
        while index < scalars.count {
            let value = scalars[index]
            index += 1
            if quoted {
                if value == "\"" {
                    if index < scalars.count, scalars[index] == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(value)
                }
                continue
            }
            if value == "\"" {
                quoted = true
            } else if value == separator {
                fields.append(String(field))
                field = String.UnicodeScalarView()
            } else if value == "\r" || value == "\n" {
                fields.append(String(field))
                field = String.UnicodeScalarView()
                rows.append(fields)
                fields = []
                if value == "\r", index < scalars.count, scalars[index] == "\n" { index += 1 }
            } else {
                field.append(value)
            }
        }
        if !field.isEmpty || !fields.isEmpty {
            fields.append(String(field))
            rows.append(fields)
        }
        return rows
    }
}

/// A minimal JSON reader for the mail merge (port of the .NET `MergeJsonReader`): an array of objects with scalar
/// values. Works on UTF-16 code units, as the .NET reader works on `char`.
private struct MergeJsonReader {
    private static let number = try! NSRegularExpression(pattern: #"^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?\z"#)

    private let text: [UInt16]
    private var index = 0

    private init(_ text: String) { self.text = Array(text.utf16) }

    static func readRows(_ text: String) throws -> [[String: String?]] {
        var reader = MergeJsonReader(text)
        let rows = try reader.readArray()
        reader.skipWhitespace()
        guard reader.index == reader.text.count else { throw malformed }
        return rows
    }

    private static let malformed = RegletError.validation("The JSON data source is not well formed.")
    private static let notAnArray = RegletError.validation("The JSON data source must be an array of objects.")

    private func peek() -> UInt16 { index < text.count ? text[index] : 0 }

    private static func code(_ character: Character) -> UInt16 { character.utf16.first! }

    private mutating func skipWhitespace() {
        while index < text.count, [0x20, 0x09, 0x0D, 0x0A].contains(text[index]) { index += 1 }
    }

    private mutating func readArray() throws -> [[String: String?]] {
        skipWhitespace()
        guard peek() == Self.code("[") else { throw Self.notAnArray }
        index += 1
        var rows: [[String: String?]] = []
        skipWhitespace()
        if peek() == Self.code("]") {
            index += 1
            return rows
        }
        while true {
            rows.append(try readObject())
            skipWhitespace()
            switch peek() {
            case Self.code(","): index += 1
            case Self.code("]"):
                index += 1
                return rows
            default: throw Self.malformed
            }
        }
    }

    private mutating func readObject() throws -> [String: String?] {
        skipWhitespace()
        guard peek() == Self.code("{") else { throw Self.notAnArray }
        index += 1
        var row: [String: String?] = [:]
        var keys: [String: String] = [:]
        skipWhitespace()
        if peek() == Self.code("}") {
            index += 1
            return row
        }
        while true {
            skipWhitespace()
            let name = try readString()
            skipWhitespace()
            guard peek() == Self.code(":") else { throw Self.malformed }
            index += 1
            skipWhitespace()
            let value = try readValue()
            // Names are unique ignoring case, as in the .NET dictionary.
            let key = keys[name.lowercased()] ?? name
            keys[name.lowercased()] = key
            row[key] = .some(value)
            skipWhitespace()
            switch peek() {
            case Self.code(","): index += 1
            case Self.code("}"):
                index += 1
                return row
            default: throw Self.malformed
            }
        }
    }

    /// A value; a nested object or array is kept as text.
    private mutating func readValue() throws -> String? {
        switch peek() {
        case Self.code("\""): return try readString()
        case Self.code("{"), Self.code("["): return try readComposite()
        default: return try readLiteral()
        }
    }

    /// A number, a boolean or null.
    private mutating func readLiteral() throws -> String? {
        let start = index
        let ends: [UInt16] = [Self.code(","), Self.code("}"), Self.code("]"), 0x20, 0x09, 0x0D, 0x0A]
        while index < text.count, !ends.contains(text[index]) { index += 1 }
        guard start < index else { throw Self.malformed }
        let literal = String(decoding: text[start..<index], as: UTF16.self)
        if literal == "true" || literal == "false" { return literal }
        if literal == "null" { return nil }
        if Self.number.firstMatch(in: literal, range: NSRange(literal.startIndex..., in: literal)) != nil { return literal }
        throw Self.malformed
    }

    /// A nested object or array as text.
    private mutating func readComposite() throws -> String {
        let start = index
        var depth = 0
        var inString = false
        while index < text.count {
            let character = text[index]
            if inString {
                if character == Self.code("\\") {
                    index += 1
                } else if character == Self.code("\"") {
                    inString = false
                }
            } else if character == Self.code("\"") {
                inString = true
            } else if character == Self.code("{") || character == Self.code("[") {
                depth += 1
            } else if character == Self.code("}") || character == Self.code("]") {
                depth -= 1
                if depth == 0 {
                    index += 1
                    return String(decoding: text[start..<min(index, text.count)], as: UTF16.self)
                }
            }
            index += 1
        }
        throw Self.malformed
    }

    /// A string with its escape sequences.
    private mutating func readString() throws -> String {
        guard peek() == Self.code("\"") else { throw Self.malformed }
        index += 1
        var units: [UInt16] = []
        while index < text.count {
            let character = text[index]
            index += 1
            if character == Self.code("\"") { return String(decoding: units, as: UTF16.self) }
            guard character == Self.code("\\") else {
                units.append(character)
                continue
            }
            guard index < text.count else { break }
            let escape = text[index]
            index += 1
            switch escape {
            case Self.code("\""), Self.code("\\"), Self.code("/"): units.append(escape)
            case Self.code("b"): units.append(0x08)
            case Self.code("f"): units.append(0x0C)
            case Self.code("n"): units.append(0x0A)
            case Self.code("r"): units.append(0x0D)
            case Self.code("t"): units.append(0x09)
            case Self.code("u"):
                guard index + 4 <= text.count else { throw Self.malformed }
                let hex = String(decoding: text[index..<(index + 4)], as: UTF16.self)
                guard hex.unicodeScalars.allSatisfy({ $0.properties.isASCIIHexDigit }), let code = UInt16(hex, radix: 16) else {
                    throw Self.malformed
                }
                units.append(code)
                index += 4
            default: throw Self.malformed
            }
        }
        throw Self.malformed
    }
}
