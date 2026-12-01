import Foundation
import RegletCore
import RegletXml

/// Reads an ODS workbook into a `Workbook` (ADR-0047 step 5), narrow on purpose as the XLSX reader: sheets, cells with
/// value, formula (translated back to Excel's syntax, with the cached value), number format and style, rich text, merged
/// ranges, column widths, row heights, images anchored at cells and the page setup with print area and repeated rows.
/// Port of the .NET `OdsWorkbookReader`.
public enum OdsWorkbookReader {
    private static let office = OdsWorkbookWriter.office
    private static let styleNs = OdsWorkbookWriter.style
    private static let textNs = OdsWorkbookWriter.text
    private static let tableNs = OdsWorkbookWriter.table
    private static let foNs = OdsWorkbookWriter.fo
    private static let svgNs = OdsWorkbookWriter.svg
    private static let numberNs = OdsWorkbookWriter.number
    private static let drawNs = OdsWorkbookWriter.draw
    private static let xlinkNs = OdsWorkbookWriter.xlink

    /// The most merged ranges read per sheet, as for XLSX.
    private static let maxMerges = 10_000

    /// A repeated empty cell or row with only a style is expanded up to this count; LibreOffice repeats its last ones to the sheet's end.
    private static let maxStyledRepeat = 1_000

    /// The most cells one read creates as copies of repeated rows and cells (as `ResourceLimits.maxTableCells`): a few
    /// bytes of `number-rows-repeated` and `number-columns-repeated` could otherwise ask for 1.7e10 cells.
    private static let maxRepeatedCells = 1_000_000

    /// The most merges one sheet tries (each is checked against the ones before it).
    private static let maxMergeAttempts = 2 * maxMerges

    /// What one read shares: the package, the styles, the budgets and the cancellation.
    private final class ReadState {
        let zip: ZipReader
        let styles: Styles
        let media: ReaderGuard.MediaBudget
        let isCancelled: () -> Bool
        var mergeAttempts = 0
        private var repeatedCells = 0

        init(_ zip: ZipReader, _ styles: Styles, _ media: ReaderGuard.MediaBudget, _ isCancelled: @escaping () -> Bool) {
            self.zip = zip
            self.styles = styles
            self.media = media
            self.isCancelled = isCancelled
        }

        /// Charges one cell made as a copy of a repeated row or cell.
        func copy() throws {
            repeatedCells += 1
            if repeatedCells > maxRepeatedCells {
                throw RegletError.validation("ODS: repeated rows and cells make more than \(maxRepeatedCells) cells.")
            }
        }

        func checkCancelled() throws {
            if isCancelled() { throw RegletError.validation("ODS: the read operation was cancelled.") }
        }
    }

    /// Reads a workbook from the bytes of an ODS package.
    /// - Throws: `RegletError.validation` when the bytes are no readable ODS package.
    public static func read(_ input: [UInt8], isCancelled: () -> Bool = { false }) throws -> Workbook {
        try ReaderGuard.run("ODS") {
            let zip = try ZipReader(input)
            guard let content = try load(zip, "content.xml") else { throw RegletError.validation("ODS: the package has no content.xml.") }
            let styles = Styles(try load(zip, "styles.xml"), content)
            guard let spreadsheet = content.firstElement(office, "body")?.firstElement(office, "spreadsheet") else {
                throw RegletError.validation("ODS: the document is no spreadsheet.")
            }
            let workbook = Workbook()
            return try withoutActuallyEscaping(isCancelled) { isCancelled in
                let read = ReadState(zip, styles, ReaderGuard.MediaBudget(), isCancelled)
                for table in spreadsheet.elements(tableNs, "table") {
                    try read.checkCancelled()
                    let sheet = workbook.addReadWorksheet(table.attribute(tableNs, "name") ?? "")
                    read.mergeAttempts = 0
                    try readSheet(sheet, table, read)
                }
                return workbook
            }
        }
    }

    private static func load(_ zip: ZipReader, _ part: String) throws -> XmlElement? {
        guard let entry = zip.allEntries.first(where: { $0.name == part }) else { return nil }
        return try XmlPullParser.parse(try ReaderGuard.readBoundedBytes(zip, entry, limit: ReaderGuard.maxDecodedBytes))
    }

    /// The elements with this name below a table, also inside header rows, row groups and column groups (not in nested
    /// tables), each with whether it sits in `table:table-header-rows`.
    private static func descendants(_ table: XmlElement, _ localName: String) -> [(element: XmlElement, inHeader: Bool)] {
        var result: [(XmlElement, Bool)] = []
        func walk(_ element: XmlElement, _ inHeader: Bool) {
            for child in element.elements {
                if child.name.namespace == tableNs && child.name.localName == "table" { continue }
                if child.name.namespace == tableNs && child.name.localName == localName { result.append((child, inHeader)) }
                walk(child, inHeader || (child.name.namespace == tableNs && child.name.localName == "table-header-rows"))
            }
        }
        walk(table, false)
        return result
    }

    /// A repeat or span count, at most the sheet's rows, so that adding it to a row or column cannot overflow.
    private static func repeatCount(_ element: XmlElement, _ attribute: String) -> Int {
        guard let value = element.attribute(tableNs, attribute), value.allSatisfy({ $0.isASCII && $0.isNumber }), !value.isEmpty else { return 1 }
        // As .NET's int.TryParse: a count beyond Int32 is not read.
        guard let count = Int32(value).map(Int.init) else { return 1 }
        return count > 0 ? min(count, CellReference.maxRow) : 1
    }

    /// The cell style of a cell without its own: the row's default, else the column's.
    private struct Defaults {
        let columns: [String?]
        let row: String?
        func style(_ column: Int) -> String? { row ?? columns[column] }
    }

    private static func readSheet(_ sheet: Worksheet, _ table: XmlElement, _ read: ReadState) throws {
        let styles = read.styles
        var column = 1
        // LibreOffice puts the style of a column's cells on the column when they share it.
        var columnStyles = [String?](repeating: nil, count: CellReference.maxColumn + 1)
        for (definition, _) in descendants(table, "table-column") {
            let count = repeatCount(definition, "number-columns-repeated")
            let cellStyle = definition.attribute(tableNs, "default-cell-style-name")
            let width = styles.columnWidth(definition.attribute(tableNs, "style-name"))
            var index = 0
            while index < count && column + index <= CellReference.maxColumn {
                columnStyles[column + index] = cellStyle
                if let width, count < maxStyledRepeat { sheet.columnWidths[column + index] = width }
                index += 1
            }
            column += count
            if column > CellReference.maxColumn { break }
        }

        var row = 1
        var headerFirst: Int?
        var headerLast = 0
        for (rowElement, inHeader) in descendants(table, "table-row") {
            if row > CellReference.maxRow { break }
            let count = repeatCount(rowElement, "number-rows-repeated")
            if inHeader {
                headerFirst = headerFirst ?? row
                headerLast = row + count - 1
            }
            // A collapsed (hidden) row is height 0, as Excel and the writer keep it.
            let height = rowElement.attribute(tableNs, "visibility") == "collapse" ? 0 : styles.rowHeight(rowElement.attribute(tableNs, "style-name"))
            let defaults = Defaults(columns: columnStyles, row: rowElement.attribute(tableNs, "default-cell-style-name"))
            // A row whose cells carry only styles is expanded like such a cell: not when repeated to the sheet's end, as
            // LibreOffice writes a formatted column (one styled row repeated 1 048 575 times).
            let hasContent = rowElement.elements.contains { hasContentInCell($0, styles, withStyle: false) }
                || (count <= maxStyledRepeat && rowElement.elements.contains { hasContentInCell($0, styles, withStyle: true) })
            let copies = hasContent || height != nil ? min(count, hasContent ? CellReference.maxRow : maxStyledRepeat) : 0
            var copy = 0
            while copy < copies && row + copy <= CellReference.maxRow {
                try read.checkCancelled()
                if let height { sheet.rowHeights[row + copy] = height }
                if hasContent { try readRow(sheet, row + copy, rowElement, defaults, read, isCopy: copy > 0) }
                copy += 1
            }
            row += count
        }

        var setup = styles.pageSetup(table.attribute(tableNs, "style-name"))
        if let area = printArea(table.attribute(tableNs, "print-ranges")) { setup.printArea = area }
        if let first = headerFirst, headerLast >= first, headerLast <= CellReference.maxRow { setup.repeatRows = first...headerLast }
        sheet.pageSetup = setup
    }

    /// Whether a cell carries anything the model keeps: a value, a formula, an image, a merge or (with `withStyle`) a style.
    private static func hasContentInCell(_ cell: XmlElement, _ styles: Styles, withStyle: Bool) -> Bool {
        cell.attribute(office, "value-type") != nil || cell.attribute(tableNs, "formula") != nil
            || cell.firstElement(textNs, "p") != nil || cell.firstElement(drawNs, "frame") != nil
            || cell.attribute(tableNs, "number-columns-spanned") != nil || cell.attribute(tableNs, "number-rows-spanned") != nil
            || (withStyle && styles.cell(cell.attribute(tableNs, "style-name")) != CellStyle.default)
    }

    private static func readRow(_ sheet: Worksheet, _ row: Int, _ rowElement: XmlElement, _ defaults: Defaults, _ read: ReadState, isCopy: Bool) throws {
        let styles = read.styles
        var column = 1
        for cell in rowElement.elements where cell.name.namespace == tableNs
            && (cell.name.localName == "table-cell" || cell.name.localName == "covered-table-cell") {
            let count = repeatCount(cell, "number-columns-repeated")
            let hasValue = hasContentInCell(cell, styles, withStyle: false)
            let copies = hasValue ? count : hasContentInCell(cell, styles, withStyle: true) && count <= maxStyledRepeat ? count : 0
            var copy = 0
            while copy < copies && column + copy <= CellReference.maxColumn {
                if isCopy || copy > 0 { try read.copy() }
                try readCell(sheet, row, column + copy, cell, defaults, read)
                copy += 1
            }
            column += count
            if column > CellReference.maxColumn { break }
        }
    }

    private static func readCell(_ sheet: Worksheet, _ row: Int, _ column: Int, _ element: XmlElement, _ defaults: Defaults, _ read: ReadState) throws {
        let styles = read.styles
        let style = styles.cell(element.attribute(tableNs, "style-name") ?? defaults.style(column))
        let value = try cellValue(element, styles)
        let formula = element.attribute(tableNs, "formula").flatMap { OdsFormula.toExcel($0).formula }
        if value != nil || formula != nil || style != CellStyle.default {
            let cell = sheet.cell(try CellAddress(row: row, column: column))
            cell.style = style
            if let formula {
                try cell.setFormulaResult(formula, cached: value)
            } else {
                // shortcut: a formula OdsFormula cannot translate (a named range, a 3-D reference) keeps only its value.
                try cell.setReadValue(value)
            }
        }

        let columns = repeatCount(element, "number-columns-spanned")
        let rows = repeatCount(element, "number-rows-spanned")
        if (columns > 1 || rows > 1) && sheet.mergedRanges.count < maxMerges && read.mergeAttempts < maxMergeAttempts {
            read.mergeAttempts += 1
            let range = CellRange(
                try CellAddress(row: row, column: column),
                try CellAddress(row: min(row + rows - 1, CellReference.maxRow), column: min(column + columns - 1, CellReference.maxColumn)))
            if !sheet.mergedRanges.contains(where: { $0.overlaps(range) }) { sheet.addReadMerge(range) }
        }

        for frame in element.elements(drawNs, "frame") {
            try readImage(sheet, row, column, frame, read.zip, read.media)
        }
    }

    private static func cellValue(_ cell: XmlElement, _ styles: Styles) throws -> CellValue? {
        switch cell.attribute(office, "value-type") {
        case "float", "percentage", "currency":
            // NaN and infinities are no cell values; as for XLSX, the value is dropped, not the file.
            return Double(cell.attribute(office, "value") ?? "").flatMap { $0.isFinite ? .number($0) : nil }
        case "date":
            return parseDate(cell.attribute(office, "date-value") ?? "").map { .date($0) }
        case "time":
            return parseDuration(cell.attribute(office, "time-value") ?? "").map { .number($0) }
        case "boolean":
            let flag = cell.attribute(office, "boolean-value")
            return .boolean(flag == "true" || flag == "1")
        case "string":
            if let value = cell.attribute(office, "string-value") { return .text(value) }
            return try text(cell, styles)
        default:
            return cell.firstElement(textNs, "p") != nil ? try text(cell, styles) : nil
        }
    }

    /// `2026-11-30` or `2026-11-30T14:05:00.8` as UTC.
    private static func parseDate(_ value: String) -> Date? {
        let parts = value.split(separator: "T", maxSplits: 1).map(String.init)
        let day = parts[0].split(separator: "-").compactMap { Int($0) }
        guard day.count == 3 else { return nil }
        var components = DateComponents(year: day[0], month: day[1], day: day[2])
        var fraction = 0.0
        if parts.count == 2 {
            let time = parts[1].split(separator: ":").map(String.init)
            guard time.count >= 2, let hour = Int(time[0]), let minute = Int(time[1]) else { return nil }
            components.hour = hour
            components.minute = minute
            if time.count == 3, let seconds = Double(time[2]) {
                components.second = Int(seconds)
                fraction = seconds - Double(Int(seconds))
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: components).map { $0.addingTimeInterval(fraction) }
    }

    /// An ISO 8601 duration (`PT14H05M00S`) in days.
    private static func parseDuration(_ value: String) -> Double? {
        guard value.hasPrefix("PT") || value.hasPrefix("-PT") else { return nil }
        var seconds = 0.0
        var number = ""
        for character in value.drop(while: { $0 != "T" }).dropFirst() {
            if character.isNumber || character == "." {
                number.append(character)
            } else {
                guard let amount = Double(number) else { return nil }
                switch character {
                case "H": seconds += amount * 3600
                case "M": seconds += amount * 60
                case "S": seconds += amount
                default: return nil
                }
                number = ""
            }
        }
        return (value.hasPrefix("-") ? -seconds : seconds) / 86_400
    }

    /// The paragraphs of a cell, one per line, with ODF's whitespace rules; rich text when a span has a font of its own.
    private static func text(_ cell: XmlElement, _ styles: Styles) throws -> CellValue {
        var runs = TextRuns()
        for (index, paragraph) in cell.elements(textNs, "p").enumerated() {
            if index > 0 { try runs.append("\n", nil) }
            var space = true
            try walk(paragraph, nil, &runs, styles, &space)
        }
        if runs.items.contains(where: { $0.font != nil }), let rich = try? RichText(runs.items.map { RichTextRun($0.text, font: $0.font) }) {
            return .richText(rich)
        }
        return .text(runs.items.map(\.text).joined())
    }

    /// The runs of a cell's text; its length stays within `ReaderGuard.maxTextLength`.
    private struct TextRuns {
        var items: [(text: String, font: CellFont?)] = []
        private var length = 0

        mutating func append(_ text: String, _ font: CellFont?) throws {
            guard !text.isEmpty else { return }
            try charge(text.utf16.count)
            if let last = items.last, last.font == font {
                items[items.count - 1].text.append(text)
            } else {
                items.append((text, font))
            }
        }

        /// Appends `count` spaces, charged before they are made.
        mutating func appendSpaces(_ count: Int, _ font: CellFont?) throws {
            try charge(count)
            length -= count
            try append(String(repeating: " ", count: count), font)
        }

        private mutating func charge(_ count: Int) throws {
            length += count
            if length > ReaderGuard.maxTextLength {
                throw RegletError.validation("ODS: a cell's text is longer than \(ReaderGuard.maxTextLength) characters.")
            }
        }
    }

    private static func walk(_ element: XmlElement, _ font: CellFont?, _ runs: inout TextRuns, _ styles: Styles, _ space: inout Bool) throws {
        for node in element.children {
            switch node {
            case let .text(value):
                var builder = ""
                for character in value.unicodeScalars {
                    if character == " " || character == "\t" || character == "\r" || character == "\n" {
                        if !space {
                            builder.append(" ")
                            space = true
                        }
                    } else {
                        builder.unicodeScalars.append(character)
                        space = false
                    }
                }
                try runs.append(builder, font)
            case let .element(child):
                guard child.name.namespace == textNs else { continue }
                switch child.name.localName {
                case "s":
                    let count = child.attribute(textNs, "c").flatMap { Int32($0).map(Int.init) }.map { max(1, min($0, ReaderGuard.maxTextLength + 1)) } ?? 1
                    try runs.appendSpaces(count, font)
                    space = false
                case "tab":
                    try runs.append("\t", font)
                    space = false
                case "line-break":
                    try runs.append("\n", font)
                    space = true
                case "span", "a":
                    try walk(child, styles.text(child.attribute(textNs, "style-name")) ?? font, &runs, styles, &space)
                default:
                    break
                }
            }
        }
    }

    private static func readImage(_ sheet: Worksheet, _ row: Int, _ column: Int, _ frame: XmlElement, _ zip: ZipReader, _ media: ReaderGuard.MediaBudget) throws {
        guard let href = frame.firstElement(drawNs, "image")?.attribute(xlinkNs, "href"), !href.contains("://") else { return }
        var path = Substring(href)
        while path.hasPrefix(".") || path.hasPrefix("/") { path = path.dropFirst() }
        guard let entry = zip.allEntries.first(where: { $0.name == String(path) }) else { return }
        let bytes = try media.read(zip, entry, limit: ReaderGuard.maxDecodedBytes)
        func pixels(_ length: String?) -> Int? {
            guard let points = points(length), points > 0 else { return nil }
            return Int(min(max((points / 0.75).rounded(.toNearestOrAwayFromZero), 1), 100_000))
        }
        // Neither PNG nor JPEG (SVG, EMF, ...): the model has no place for it.
        guard let image = try? WorksheetImage(
            bytes, at: CellAddress(row: row, column: column),
            widthPixels: pixels(frame.attribute(svgNs, "width")), heightPixels: pixels(frame.attribute(svgNs, "height")),
            alternativeText: frame.firstElement(svgNs, "desc")?.allText ?? frame.firstElement(svgNs, "title")?.allText) else { return }
        sheet.images.append(image)
    }

    /// The first range of `table:print-ranges` (`'My Sheet'.A1:'My Sheet'.D20`, `$Sheet1.$A$1:.$D$20`).
    private static func printArea(_ ranges: String?) -> CellRange? {
        guard let ranges, !ranges.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let first = splitOutsideQuotes(ranges.trimmingCharacters(in: .whitespaces), " ")[0]
        let parts = splitOutsideQuotes(first, ":").map { part -> String in
            var quoted = false
            var last: String.Index?
            for index in part.indices {
                if part[index] == "'" { quoted.toggle() } else if part[index] == "." && !quoted { last = index }
            }
            let tail = last.map { String(part[part.index(after: $0)...]) } ?? part
            return tail.replacingOccurrences(of: "$", with: "")
        }
        return try? CellRange(parts.joined(separator: ":"))
    }

    private static func splitOutsideQuotes(_ text: String, _ separator: Character) -> [String] {
        var parts: [String] = []
        var quoted = false
        var current = ""
        for character in text {
            if character == "'" { quoted.toggle() }
            if character == separator && !quoted {
                parts.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        parts.append(current)
        return parts
    }

    /// An ODF length (`2cm`, `0.5in`, `12pt`, `5mm`, `1pc`, `10px`) in points.
    static func points(_ length: String?) -> Double? {
        guard let text = length?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        var unitStart = text.endIndex
        while unitStart > text.startIndex, text[text.index(before: unitStart)].isASCII && text[text.index(before: unitStart)].isLetter {
            unitStart = text.index(before: unitStart)
        }
        guard let value = Double(text[..<unitStart]), value.isFinite else { return nil }
        let points: Double?
        switch text[unitStart...].lowercased() {
        case "pt": points = value
        case "cm": points = value * 72 / 2.54
        case "mm": points = value * 72 / 25.4
        case "in": points = value * 72
        case "pc": points = value * 12
        case "px": points = value * 0.75
        default: points = nil
        }
        // 1e308cm overflows to infinity in points.
        return points.flatMap { $0.isFinite ? $0 : nil }
    }

    /// The styles of styles.xml and content.xml by family and name, resolved with their parents.
    private final class Styles {
        private struct Key: Hashable {
            let family: String
            let name: String
        }

        private var styles: [Key: XmlElement] = [:]
        private var data: [String: XmlElement] = [:]
        private var masters: [String: XmlElement] = [:]
        private var layouts: [String: XmlElement] = [:]
        private var fonts: [String: String] = [:]
        private var cells: [String: CellStyle] = [:]

        init(_ stylesPart: XmlElement?, _ content: XmlElement) {
            for part in [stylesPart, content].compactMap({ $0 }) {
                for face in part.firstElement(office, "font-face-decls")?.elements(styleNs, "font-face") ?? [] {
                    if let name = face.attribute(styleNs, "name") {
                        fonts[name] = (face.attribute(svgNs, "font-family") ?? name).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                    }
                }
                for container in [part.firstElement(office, "styles"), part.firstElement(office, "automatic-styles")] {
                    for element in container?.elements ?? [] {
                        guard let name = element.attribute(styleNs, "name") else { continue }
                        if element.name.namespace == styleNs && element.name.localName == "style" {
                            styles[Key(family: element.attribute(styleNs, "family") ?? "", name: name)] = element
                        } else if element.name.namespace == numberNs {
                            data[name] = element
                        } else if element.name.namespace == styleNs && element.name.localName == "page-layout" {
                            layouts[name] = element
                        }
                    }
                }
                for master in part.firstElement(office, "master-styles")?.elements(styleNs, "master-page") ?? [] {
                    if let name = master.attribute(styleNs, "name") { masters[name] = master }
                }
            }
        }

        /// The style and its parents, nearest first (a loop of parents ends at the first repeat).
        private func chain(_ family: String, _ start: String?) -> [XmlElement] {
            var chain: [XmlElement] = []
            var name = start
            while let current = name, let style = styles[Key(family: family, name: current)], !chain.contains(where: { $0 === style }), chain.count < 32 {
                chain.append(style)
                name = style.attribute(styleNs, "parent-style-name")
            }
            return chain
        }

        private static func property(_ chain: [XmlElement], _ properties: String, _ namespace: String, _ attribute: String) -> String? {
            for style in chain {
                if let value = style.firstElement(styleNs, properties)?.attribute(namespace, attribute) { return value }
            }
            return nil
        }

        func cell(_ name: String?) -> CellStyle {
            guard let name else { return .default }
            if let cached = cells[name] { return cached }
            let chain = chain("table-cell", name)
            let fill = Styles.property(chain, "table-cell-properties", foNs, "background-color").flatMap { try? Color(hex: $0) }
            let all = Styles.property(chain, "table-cell-properties", foNs, "border")
            let margin = points(Styles.property(chain, "paragraph-properties", foNs, "margin-left")) ?? 0
            let horizontal: CellHorizontalAlignment
            switch Styles.property(chain, "paragraph-properties", foNs, "text-align") {
            case "start", "left": horizontal = .left
            case "center": horizontal = .center
            case "end", "right": horizontal = .right
            default: horizontal = .general
            }
            let vertical: CellVerticalAlignment
            switch Styles.property(chain, "table-cell-properties", styleNs, "vertical-align") {
            case "top": vertical = .top
            case "middle": vertical = .center
            default: vertical = .bottom
            }
            let style = CellStyle(
                font: font(chain) ?? .default, fill: fill,
                border: CellBorders(
                    top: Styles.border(Styles.property(chain, "table-cell-properties", foNs, "border-top") ?? all),
                    bottom: Styles.border(Styles.property(chain, "table-cell-properties", foNs, "border-bottom") ?? all),
                    left: Styles.border(Styles.property(chain, "table-cell-properties", foNs, "border-left") ?? all),
                    right: Styles.border(Styles.property(chain, "table-cell-properties", foNs, "border-right") ?? all)),
                horizontalAlignment: horizontal, verticalAlignment: vertical,
                wrapText: Styles.property(chain, "table-cell-properties", foNs, "wrap-option") == "wrap",
                indent: Int(min(max((margin / (3 * 7 * 0.75)).rounded(.toNearestOrEven), 0), 250)),
                numberFormat: numberFormat(chain.lazy.compactMap { $0.attribute(styleNs, "data-style-name") }.first))
            cells[name] = style
            return style
        }

        func text(_ name: String?) -> CellFont? {
            guard let name, let font = font(chain("text", name)), font != CellFont.default else { return nil }
            return font
        }

        private func font(_ chain: [XmlElement]) -> CellFont? {
            guard !chain.isEmpty else { return nil }
            let family: String?
            if let face = Styles.property(chain, "text-properties", styleNs, "font-name") {
                family = fonts[face] ?? face
            } else {
                family = Styles.property(chain, "text-properties", foNs, "font-family")?.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            }
            let size = points(Styles.property(chain, "text-properties", foNs, "font-size"))
            let weight = Styles.property(chain, "text-properties", foNs, "font-weight")
            let fontStyle = Styles.property(chain, "text-properties", foNs, "font-style")
            return CellFont(
                name: family, size: size.flatMap { (1...409).contains($0) ? $0 : nil },
                bold: ["bold", "700", "800", "900"].contains(weight ?? ""), italic: fontStyle == "italic" || fontStyle == "oblique",
                color: Styles.property(chain, "text-properties", foNs, "color").flatMap { try? Color(hex: $0) })
        }

        private static func border(_ value: String?) -> CellBorderLine? {
            // "0.75pt solid #000000"; none, hidden and a zero width draw nothing.
            guard let value else { return nil }
            let parts = value.split(separator: " ").map(String.init)
            if parts.contains("none") || parts.contains("hidden") { return nil }
            let width = parts.lazy.compactMap { points($0) }.first ?? 0.75
            guard width > 0 else { return nil }
            let color = parts.first { $0.hasPrefix("#") }.flatMap { try? Color(hex: $0) }
            return CellBorderLine(width <= 1 ? .thin : width <= 2 ? .medium : .thick, color: color)
        }

        /// A data style as an Excel code; nil for General, booleans and the writer's short date (an automatic-order
        /// m/d/yyyy). LibreOffice marks other dates automatic-order too when they match its language's default.
        private func numberFormat(_ name: String?) -> String? {
            guard let name, let style = data[name], style.name.localName != "boolean-style" else { return nil }
            let code = OdsNumberFormat.toExcel(Styles.element(style)) { target in self.data[target].map(Styles.element) }
            let isShortDate = style.attribute(numberNs, "automatic-order") == "true" && (code == "m/d/yyyy" || code == "m/d/yyyy h:mm")
            return code == nil || code == "General" || isShortDate ? nil : code
        }

        /// A parsed data style as the writer's element tree (prefixes number, style, fo).
        private static func element(_ xml: XmlElement) -> DataElement {
            func prefixed(_ namespace: String, _ local: String) -> String {
                (namespace == numberNs ? "number:" : namespace == foNs ? "fo:" : namespace == styleNs ? "style:" : "other:") + local
            }
            var element = DataElement(name: prefixed(xml.name.namespace, xml.name.localName))
            element.attributes = xml.attributes.map { (prefixed($0.name.namespace, $0.name.localName), $0.value) }
            let text = xml.text
            element.text = text.isEmpty ? nil : text
            element.children = xml.elements.map { Styles.element($0) }
            return element
        }

        func columnWidth(_ name: String?) -> Double? {
            guard let points = points(Styles.property(chain("table-column", name), "table-column-properties", styleNs, "column-width")) else { return nil }
            // The writer's rule backwards: points / 5.55 is the stored width; Excel shows it less its 5 px padding.
            return min(max(0, ((points / 5.55 * 7 - 5) / 7 * 100).rounded(.toNearestOrEven) / 100), 255)
        }

        func rowHeight(_ name: String?) -> Double? {
            let chain = chain("table-row", name)
            guard Styles.property(chain, "table-row-properties", styleNs, "use-optimal-row-height") == "false",
                  let points = points(Styles.property(chain, "table-row-properties", styleNs, "row-height")), points > 0, points <= 409 else { return nil }
            return points
        }

        func pageSetup(_ tableStyle: String?) -> SheetPageSetup {
            var setup = SheetPageSetup()
            guard let master = chain("table", tableStyle).lazy.compactMap({ $0.attribute(styleNs, "master-page-name") }).first,
                  let page = masters[master], let layoutName = page.attribute(styleNs, "page-layout-name"),
                  let properties = layouts[layoutName]?.firstElement(styleNs, "page-layout-properties") else { return setup }
            let width = points(properties.attribute(foNs, "page-width"))
            let height = points(properties.attribute(foNs, "page-height"))
            let landscape = properties.attribute(styleNs, "print-orientation") == "landscape" || (width ?? 0) > (height ?? 0)
            let shortSide = min(width ?? 0, height ?? 0)
            let longSide = max(width ?? 0, height ?? 0)
            func margin(_ side: String, _ fallback: Length) -> Length {
                // A margin beyond the largest page (200 inches) is no margin.
                guard let points = points(properties.attribute(foNs, "margin-" + side)), points >= 0, points <= 14_400, let length = try? Length(points: points) else { return fallback }
                return length
            }
            func scale(_ axis: String) -> Int? {
                let value = properties.attribute(styleNs, "scale-to-" + axis) ?? properties.attributes.first { $0.name.localName == "scale-to-" + axis }?.value
                guard let value, value.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
                return Int(value)
            }
            let wide = scale("X")
            let tall = scale("Y")
            let defaults = SheetPageSetup.defaultMargins
            setup.orientation = landscape ? .landscape : .portrait
            setup.paperSize = abs(shortSide - 612) < 2 && abs(longSide - 792) < 2 ? .letter : .a4
            if let margins = try? PageMargins(
                top: margin("top", defaults.top), right: margin("right", defaults.right),
                bottom: margin("bottom", defaults.bottom), left: margin("left", defaults.left)) {
                setup.margins = margins
            }
            if wide != nil || tall != nil {
                setup.fitToPagesWide = wide ?? 0
                setup.fitToPagesTall = tall ?? 0
            }
            return setup
        }
    }
}
