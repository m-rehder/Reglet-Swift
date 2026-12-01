import Foundation
import RegletCore

/// Writes a `Workbook` as ODS (OpenDocument Spreadsheet, LibreOffice Calc; ADR-0047): sheets, text, rich text, numbers,
/// dates, booleans, formulas (translated to OpenFormula without cached values; LibreOffice calculates them on load), cell
/// styles (font, fill, borders, alignment, wrap, indent), merged ranges, column widths and row heights, images anchored at
/// cells and the page setup (paper, orientation, margins, fit to pages, print area, repeated rows). Number formats,
/// images and the page setup follow in later steps and are reported.
public enum OdsWorkbookWriter {
    static let office = "urn:oasis:names:tc:opendocument:xmlns:office:1.0"
    static let style = "urn:oasis:names:tc:opendocument:xmlns:style:1.0"
    static let text = "urn:oasis:names:tc:opendocument:xmlns:text:1.0"
    static let table = "urn:oasis:names:tc:opendocument:xmlns:table:1.0"
    static let fo = "urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0"
    static let svg = "urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0"
    static let number = "urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0"
    static let manifest = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"
    /// OpenFormula; without this declaration LibreOffice does not read `of:=` and every formula is Err:510.
    static let openFormula = "urn:oasis:names:tc:opendocument:xmlns:of:1.2"
    static let draw = "urn:oasis:names:tc:opendocument:xmlns:drawing:1.0"
    static let xlink = "http://www.w3.org/1999/xlink"
    static let mimeType = "application/vnd.oasis.opendocument.spreadsheet"

    /// The workbook's default font, as for XLSX (LibreOffice shows Carlito where Calibri is missing).
    private static let defaultFont = "Calibri"
    private static let defaultFontSize = 11.0

    /// One indent step of Excel: three digit widths of the default font (7 px each at 96 dpi).
    private static let indentPoints = 3 * 7 * 0.75

    /// Writes the workbook as ODS into `output`.
    /// - Throws: `RegletError.validation` when the workbook has no sheet or a sheet name is invalid or used twice;
    ///   `RegletError.unsupported` for content a later step adds when `unsupportedContent` is `.fail`.
    @discardableResult
    public static func write(
        _ workbook: Workbook, to output: inout [UInt8], options: OdsWriteOptions = .default, isCancelled: () -> Bool = { false }
    ) throws -> WriteResult {
        let (bytes, result) = try run(workbook, options, isCancelled)
        output.append(contentsOf: bytes)
        return result
    }

    /// Writes the workbook as ODS to a file.
    @discardableResult
    public static func write(
        _ workbook: Workbook, toFile path: String, options: OdsWriteOptions = .default, isCancelled: () -> Bool = { false }
    ) throws -> WriteResult {
        let (bytes, result) = try run(workbook, options, isCancelled)
        do {
            try Data(bytes).write(to: URL(fileURLWithPath: path))
        } catch {
            throw RegletError.write("Could not write '\(path)': \(error)")
        }
        return result
    }

    private static func run(_ workbook: Workbook, _ options: OdsWriteOptions, _ isCancelled: () -> Bool) throws -> ([UInt8], WriteResult) {
        guard !workbook.worksheets.isEmpty else { throw RegletError.validation("ODS: a workbook needs at least one sheet.") }
        // The same names as for XLSX: LibreOffice refuses the same characters, and a workbook stays writable as both.
        var names: Set<String> = []
        for sheet in workbook.worksheets where !Workbook.isValidSheetName(sheet.name) || !names.insert(sheet.name.uppercased()).inserted {
            throw RegletError.validation("ODS: '\(sheet.name)' is not a valid or unique sheet name.")
        }

        var warnings: [WriteWarning] = []
        let styles = try Styles.collect(workbook, options.options.unsupportedContent, &warnings)
        let invalid = options.options.invalidXmlCharacters
        let archive = ZipWriter()
        // ODF package rule: mimetype is the first entry and stored without compression.
        _ = try archive.add("mimetype", Array(mimeType.utf8), store: true)
        var parts: [(path: String, mediaType: String)] = []
        func add(_ path: String, _ write: (XmlWriter) throws -> Void) throws {
            let writer = XmlWriter(invalidCharacters: invalid)
            try write(writer)
            _ = try archive.add(path, try writer.bytes())
            parts.append((path, "text/xml"))
        }

        try add("styles.xml") { writeStyles($0, styles) }
        try add("content.xml") { try writeContent($0, workbook, styles, isCancelled) }
        for (image, path) in styles.images {
            _ = try archive.add(path, image.data)
            parts.append((path, mediaType(image)))
        }
        let entries = parts
        try add("META-INF/manifest.xml") { writer in
            writer.startElement("manifest", "manifest", manifest)
            writer.attribute("manifest", "version", manifest, "1.3")
            manifestEntry(writer, "/", mimeType, version: "1.3")
            for entry in entries { manifestEntry(writer, entry.path, entry.mediaType, version: nil) }
            writer.endElement()
        }
        return (archive.finalize(), WriteResult(warnings: warnings))
    }

    private static func manifestEntry(_ writer: XmlWriter, _ path: String, _ mediaType: String, version: String?) {
        writer.startElement("manifest", "file-entry", manifest)
        writer.attribute("manifest", "full-path", manifest, path)
        if let version { writer.attribute("manifest", "version", manifest, version) }
        writer.attribute("manifest", "media-type", manifest, mediaType)
        writer.endElement()
    }

    private static func mediaType(_ image: WorksheetImage) -> String { image.info.mediaType == .png ? "image/png" : "image/jpeg" }

    private static func writeStyles(_ writer: XmlWriter, _ styles: Styles) {
        writer.startElement("office", "document-styles", office)
        namespaces(writer)
        writer.attribute("office", "version", office, "1.3")
        writer.startElement("office", "font-face-decls", office)
        fontFace(writer, defaultFont)
        writer.endElement()
        writer.startElement("office", "styles", office)
        writer.startElement("style", "default-style", style)
        writer.attribute("style", "family", style, "table-cell")
        writer.startElement("style", "text-properties", style)
        writer.attribute("style", "font-name", style, defaultFont)
        writer.attribute("fo", "font-size", fo, points(defaultFontSize))
        writer.endElement()
        writer.endElement()
        writer.startElement("style", "style", style)
        writer.attribute("style", "name", style, "Default")
        writer.attribute("style", "family", style, "table-cell")
        writer.endElement()
        writer.endElement()
        styles.writePageLayouts(writer)
        writer.endElement()
    }

    private static func writeContent(_ writer: XmlWriter, _ workbook: Workbook, _ styles: Styles, _ isCancelled: () -> Bool) throws {
        writer.startElement("office", "document-content", office)
        namespaces(writer)
        writer.attribute("office", "version", office, "1.3")
        writer.startElement("office", "font-face-decls", office)
        for font in styles.fonts { fontFace(writer, font) }
        writer.endElement()
        styles.write(writer)
        writer.startElement("office", "body", office)
        writer.startElement("office", "spreadsheet", office)
        for (index, sheet) in workbook.worksheets.enumerated() {
            if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
            try writeSheet(writer, sheet, index, styles, isCancelled)
        }
        writer.endElement()
        writer.endElement()
        writer.endElement()
    }

    private struct Position: Hashable {
        let row: Int
        let column: Int
    }

    private static func writeSheet(_ writer: XmlWriter, _ sheet: Worksheet, _ sheetIndex: Int, _ styles: Styles, _ isCancelled: () -> Bool) throws {
        writer.startElement("table", "table", table)
        writer.attribute("table", "name", table, sheet.name)
        writer.attribute("table", "style-name", table, styles.tableStyle(sheetIndex))
        if let area = sheet.pageSetup.printArea {
            // 'Sheet'.A1:'Sheet'.D20, as LibreOffice writes a print range.
            let quoted = "'" + sheet.name.replacingOccurrences(of: "'", with: "''") + "'"
            writer.attribute("table", "print-ranges", table, area.description.split(separator: ":").map { quoted + "." + $0 }.joined(separator: ":"))
        }

        var cells: [Position: WorksheetCell] = [:]
        for cell in sheet.cells { cells[Position(row: cell.address.row, column: cell.address.column)] = cell }
        var images: [Position: [Int]] = [:]
        for (index, image) in sheet.images.enumerated() { images[Position(row: image.cell.row, column: image.cell.column), default: []].append(index) }
        let lastColumn = max(1, cells.keys.map(\.column).max() ?? 1, sheet.columnWidths.keys.max() ?? 1,
                             sheet.mergedRanges.map(\.last.column).max() ?? 1, sheet.images.map(\.cell.column).max() ?? 1)
        let lastRow = max(1, cells.keys.map(\.row).max() ?? 1, sheet.rowHeights.keys.max() ?? 1,
                          sheet.mergedRanges.map(\.last.row).max() ?? 1, sheet.images.map(\.cell.row).max() ?? 1,
                          sheet.pageSetup.repeatRows?.upperBound ?? 1)

        // Columns: runs of equal width share one element.
        var column = 1
        while column <= lastColumn {
            let columnStyle = styles.columnStyle(sheet, column)
            var run = 1
            while column + run <= lastColumn && styles.columnStyle(sheet, column + run) == columnStyle { run += 1 }
            writer.startElement("table", "table-column", table)
            if let columnStyle { writer.attribute("table", "style-name", table, columnStyle) }
            repeated(writer, "number-columns-repeated", run)
            writer.endElement()
            column += run
        }

        var anchors: [Position: CellRange] = [:]
        for range in sheet.mergedRanges { anchors[Position(row: range.first.row, column: range.first.column)] = range }
        let byRow = Dictionary(grouping: cells.keys, by: \.row)
        let anchorRows = Dictionary(grouping: anchors.keys, by: \.row)
        let imageRows = Dictionary(grouping: sheet.images, by: \.cell.row)
        let contentRows = Set(cells.keys.map(\.row) + anchors.keys.map(\.row) + sheet.images.map(\.cell.row))

        // The merges that cover the current row, swept from top to bottom: a merge of the whole sheet is one covered cell
        // repeated across the row and one row repeated down the sheet, not 1.7e10 covered cells.
        let starting = Dictionary(grouping: sheet.mergedRanges, by: \.first.row)
        var active: [CellRange] = []

        func writeOne(_ row: Int, _ column: Int, _ isCovered: Bool) {
            let position = Position(row: row, column: column)
            writer.startElement("table", isCovered ? "covered-table-cell" : "table-cell", table)
            if let merged = anchors[position] {
                repeated(writer, "number-rows-spanned", merged.last.row - merged.first.row + 1)
                repeated(writer, "number-columns-spanned", merged.last.column - merged.first.column + 1)
            }
            if let cell = cells[position] { writeCell(writer, cell, styles) }
            for index in images[position] ?? [] { writeImage(writer, sheet.images[index], styles) }
            writer.endElement()
        }

        func writeRowCells(_ row: Int) {
            // The covered columns of the row (merges do not overlap), and the columns with a cell, a merge's anchor or an image.
            let covered = active
                .map { (first: $0.first.row == row ? $0.first.column + 1 : $0.first.column, last: $0.last.column) }
                .filter { $0.first <= $0.last }
                .sorted { $0.first < $1.first }
            let content = Array(Set((byRow[row] ?? []).map(\.column) + (anchorRows[row] ?? []).map(\.column)
                + (imageRows[row] ?? []).map(\.cell.column))).sorted()
            var next = 0
            var span = 0
            var empty = 0
            var column = 1
            while column <= lastColumn {
                while span < covered.count && covered[span].last < column { span += 1 }
                let isCovered = span < covered.count && covered[span].first <= column
                let nextContent = next < content.count ? content[next] : Int.max
                if nextContent == column {
                    emptyCells(writer, &empty)
                    writeOne(row, column, isCovered)
                    next += 1
                    column += 1
                } else if isCovered {
                    emptyCells(writer, &empty)
                    let end = min(covered[span].last, nextContent - 1)
                    writer.startElement("table", "covered-table-cell", table)
                    repeated(writer, "number-columns-repeated", end - column + 1)
                    writer.endElement()
                    column = end + 1
                } else {
                    let stop = min(nextContent, span < covered.count ? covered[span].first : Int.max, lastColumn + 1)
                    empty += stop - column
                    column = stop
                }
            }
            emptyCells(writer, &empty)
        }

        func writeRows(_ from: Int, _ to: Int) throws {
            var row = from
            while row <= to {
                if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
                active.removeAll { $0.last.row < row }
                active += starting[row] ?? []
                let rowStyle = styles.rowStyle(sheet, row)
                let isHidden = Styles.isHidden(sheet, row)

                // Rows without content of their own, with the same height and under the same merges, are one element.
                var run = 1
                if !contentRows.contains(row) && starting[row] == nil {
                    let lastOfActive = active.map(\.last.row).min() ?? Int.max
                    while row + run <= to && row + run <= lastOfActive && !contentRows.contains(row + run) && starting[row + run] == nil
                        && styles.rowStyle(sheet, row + run) == rowStyle && Styles.isHidden(sheet, row + run) == isHidden {
                        run += 1
                    }
                }
                rowStart(writer, rowStyle, run, isHidden)
                writeRowCells(row)
                writer.endElement()
                row += run
            }
        }

        // Repeated rows are wrapped in table:table-header-rows, so the rows before, inside and after are written apart.
        if let repeated = sheet.pageSetup.repeatRows {
            try writeRows(1, repeated.lowerBound - 1)
            writer.startElement("table", "table-header-rows", table)
            try writeRows(repeated.lowerBound, repeated.upperBound)
            writer.endElement()
            try writeRows(repeated.upperBound + 1, lastRow)
        } else {
            try writeRows(1, lastRow)
        }
        writer.endElement()
    }

    /// An image whose top-left corner sits in its cell, as LibreOffice anchors one to a cell.
    private static func writeImage(_ writer: XmlWriter, _ image: WorksheetImage, _ styles: Styles) {
        let path = styles.imagePath(image)
        let number = styles.nextFrame()
        writer.startElement("draw", "frame", draw)
        writer.attribute("draw", "z-index", draw, String(number - 1))
        writer.attribute("draw", "name", draw, "Image " + String(number))
        writer.attribute("svg", "width", svg, points(Double(image.widthPixels ?? image.info.pixelWidth) * 0.75))
        writer.attribute("svg", "height", svg, points(Double(image.heightPixels ?? image.info.pixelHeight) * 0.75))
        writer.attribute("svg", "x", svg, "0pt")
        writer.attribute("svg", "y", svg, "0pt")
        writer.startElement("draw", "image", draw)
        writer.attribute("xlink", "href", xlink, path)
        writer.attribute("xlink", "type", xlink, "simple")
        writer.attribute("xlink", "show", xlink, "embed")
        writer.attribute("xlink", "actuate", xlink, "onLoad")
        writer.attribute("draw", "mime-type", draw, mediaType(image))
        writer.startElement("text", "p", text)
        writer.endElement()
        writer.endElement()
        if let alternative = image.alternativeText { writer.element("svg", "desc", svg, alternative) }
        writer.endElement()
    }

    private static func rowStart(_ writer: XmlWriter, _ rowStyle: String?, _ count: Int, _ isHidden: Bool) {
        writer.startElement("table", "table-row", table)
        if let rowStyle { writer.attribute("table", "style-name", table, rowStyle) }
        if isHidden { writer.attribute("table", "visibility", table, "collapse") }
        repeated(writer, "number-rows-repeated", count)
    }

    private static func emptyCells(_ writer: XmlWriter, _ count: inout Int) {
        guard count > 0 else { return }
        writer.startElement("table", "table-cell", table)
        repeated(writer, "number-columns-repeated", count)
        writer.endElement()
        count = 0
    }

    private static func repeated(_ writer: XmlWriter, _ attribute: String, _ count: Int) {
        if count > 1 { writer.attribute("table", attribute, table, String(count)) }
    }

    private static func writeCell(_ writer: XmlWriter, _ cell: WorksheetCell, _ styles: Styles) {
        if let name = (try? styles.cellStyleName(cell)) ?? nil { writer.attribute("table", "style-name", table, name) }
        if let formula = styles.formula(cell) {
            writer.attribute("table", "formula", table, formula)
        } else if let untranslated = cell.formula {
            // A formula the translator cannot read is shown as its text (reported when the styles were collected).
            writer.attribute("office", "value-type", office, "string")
            writer.startElement("text", "p", text)
            writeText(writer, "=" + untranslated, atStart: true)
            writer.endElement()
            return
        }
        // A formula cell keeps the value a reader cached; LibreOffice calculates it again anyway.
        switch cell.value {
        case nil:
            break
        case .number(let value):
            writer.attribute("office", "value-type", office, "float")
            writer.attribute("office", "value", office, invariantNumber(value))
        case .date(let date):
            writer.attribute("office", "value-type", office, "date")
            writer.attribute("office", "date-value", office, dateValue(date))
        case .boolean(let flag):
            writer.attribute("office", "value-type", office, "boolean")
            writer.attribute("office", "boolean-value", office, flag ? "true" : "false")
        case .text(let value):
            writer.attribute("office", "value-type", office, "string")
            for line in value.split(separator: "\n", omittingEmptySubsequences: false) {
                writer.startElement("text", "p", text)
                writeText(writer, trimCarriageReturn(String(line)), atStart: true)
                writer.endElement()
            }
        case .richText(let rich):
            writer.attribute("office", "value-type", office, "string")
            writeRichText(writer, rich, styles)
        }
    }

    private static func trimCarriageReturn(_ line: String) -> String {
        var line = line
        while line.hasSuffix("\r") { line.removeLast() }
        return line
    }

    /// A number as .NET's round-trip "R" writes it: integers without a decimal point, exponents as `E`.
    static func invariantNumber(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        var text = String(value).uppercased()
        if text.hasSuffix(".0") { text.removeLast(2) }
        return text.replacingOccurrences(of: ".0E", with: "E")
    }

    /// A date as `office:date-value` (UTC components): the day alone, or with the time when it has one.
    static func dateValue(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
        let day = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
        let ticks = Int((Double(parts.nanosecond ?? 0) / 100).rounded())
        guard parts.hour != 0 || parts.minute != 0 || parts.second != 0 || ticks != 0 else { return day }
        var time = day + String(format: "T%02d:%02d:%02d", parts.hour!, parts.minute!, parts.second!)
        if ticks != 0 {
            var fraction = String(format: "%07d", ticks)
            while fraction.hasSuffix("0") { fraction.removeLast() }
            time += "." + fraction
        }
        return time
    }

    private static func writeRichText(_ writer: XmlWriter, _ rich: RichText, _ styles: Styles) {
        // Each line of the cell is its own paragraph; a run that holds a line break continues in the next one.
        writer.startElement("text", "p", text)
        var atStart = true
        for run in rich.runs {
            let parts = run.text.split(separator: "\n", omittingEmptySubsequences: false)
            for (index, piece) in parts.enumerated() {
                if index > 0 {
                    writer.endElement()
                    writer.startElement("text", "p", text)
                    atStart = true
                }
                let part = trimCarriageReturn(String(piece))
                if part.isEmpty { continue }
                let spanStyle = styles.textStyle(run.font)
                if let spanStyle {
                    writer.startElement("text", "span", text)
                    writer.attribute("text", "style-name", text, spanStyle)
                }
                writeText(writer, part, atStart: atStart)
                atStart = false
                if spanStyle != nil { writer.endElement() }
            }
        }
        writer.endElement()
    }

    /// Text with ODF's white-space rules: a space at the start of a paragraph and every space after another one are
    /// `text:s`, a tab is `text:tab`; otherwise a reader collapses them.
    private static func writeText(_ writer: XmlWriter, _ value: String, atStart: Bool) {
        let characters = Array(value.utf16)
        var start = 0
        var previousSpace = atStart
        var index = 0
        func slice(_ from: Int, _ to: Int) -> String { String(decoding: characters[from..<to], as: UTF16.self) }
        while index < characters.count {
            let c = characters[index]
            if c == 9 || (c == 32 && previousSpace) {
                writer.writeString(slice(start, index))
                if c == 9 {
                    writer.startElement("text", "tab", text)
                    writer.endElement()
                    start = index + 1
                    previousSpace = false
                    index += 1
                    continue
                }
                var end = index
                while end < characters.count && characters[end] == 32 { end += 1 }
                writer.startElement("text", "s", text)
                if end - index > 1 { writer.attribute("text", "c", text, String(end - index)) }
                writer.endElement()
                start = end
                index = end
                previousSpace = true
                continue
            }
            previousSpace = c == 32
            index += 1
        }
        writer.writeString(slice(start, characters.count))
    }

    private static func namespaces(_ writer: XmlWriter) {
        writer.attribute("xmlns", "style", "", style)
        writer.attribute("xmlns", "text", "", text)
        writer.attribute("xmlns", "table", "", table)
        writer.attribute("xmlns", "fo", "", fo)
        writer.attribute("xmlns", "svg", "", svg)
        writer.attribute("xmlns", "number", "", number)
        writer.attribute("xmlns", "of", "", openFormula)
        writer.attribute("xmlns", "draw", "", draw)
        writer.attribute("xmlns", "xlink", "", xlink)
    }

    private static func fontFace(_ writer: XmlWriter, _ name: String) {
        writer.startElement("style", "font-face", style)
        writer.attribute("style", "name", style, name)
        // A CSS font family: quoted when it has a space; in double quotes when it has an apostrophe.
        writer.attribute("svg", "font-family", svg, name.contains("'") ? "\"\(name)\"" : name.contains(" ") ? "'\(name)'" : name)
        writer.endElement()
    }

    /// A column width as LibreOffice reads Excel's: the stored width (digits plus Excel's 5 px padding, in 1/256, as the
    /// XLSX writer stores it, ADR-0046) times 5.55 pt. Measured on LibreOffice 26.8 (20 → 4.055 cm, 8.43 → 1.79 cm,
    /// 50 → 9.929 cm), so a workbook shows the same as XLSX and as ODS there, and LibreOffice saves it back as 20.
    static func columnWidthPoints(_ displayed: Double) -> Double {
        min(255, (((displayed * 7) + 5) / 7 * 256).rounded(.towardZero) / 256) * 5.55
    }

    /// Points as .NET's "0.###" writes them, with the unit.
    static func points(_ value: Double) -> String {
        var text = String(format: "%.3f", (value * 1000).rounded(.toNearestOrAwayFromZero) / 1000)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + "pt"
    }

    static func hex(_ color: Color) -> String { String(format: "#%02x%02x%02x", color.red, color.green, color.blue) }

    /// The automatic styles of a workbook, collected before the content is written: cell styles, text styles of rich
    /// text runs, column and row styles, and the data styles of dates and booleans.
    private final class Styles {
        private struct CellKey: Hashable {
            let style: CellStyle
            let data: String?
        }

        private var cellNames: [CellKey: String] = [:]
        private var cellOrder: [CellKey] = []
        private var textNames: [CellFont: String] = [:]
        private var textOrder: [CellFont] = []
        private var columnNames: [Double: String] = [:]
        private var columnOrder: [Double] = []
        private var rowNames: [Double: String] = [:]
        private var rowOrder: [Double] = []
        private var fontSet: Set<String> = [defaultFont]
        private var dataNames: [String: String?] = [:]
        private var dataElements: [DataElement] = []
        private var behavior = UnsupportedContentBehavior.warn
        private var pending: [WriteWarning] = []
        private var formulas: [ObjectIdentifier: String] = [:]
        // One picture per distinct image data (a logo placed on every sheet is stored once), in the order first placed.
        private var pictures: [[UInt8]: String] = [:]
        private var imageOrder: [(WorksheetImage, String)] = []
        private var frames = 0
        private var pages: [SheetPageSetup] = []
        private var tableNames: [String] = []

        var images: [(WorksheetImage, String)] { imageOrder }

        func imagePath(_ image: WorksheetImage) -> String { pictures[image.data]! }

        /// The number of the next frame written, for its unique name and z-index.
        func nextFrame() -> Int {
            frames += 1
            return frames
        }

        func tableStyle(_ sheet: Int) -> String { tableNames[sheet] }

        /// A page layout and a master page per distinct page setup (in styles.xml).
        func writePageLayouts(_ writer: XmlWriter) {
            writer.startElement("office", "automatic-styles", office)
            for (index, page) in pages.enumerated() {
                var (width, height) = page.paperSize == .letter ? (612.0, 792.0) : (210.0 * (72.0 / 25.4), 297.0 * (72.0 / 25.4))
                if page.orientation == .landscape { (width, height) = (height, width) }
                writer.startElement("style", "page-layout", style)
                writer.attribute("style", "name", style, "pm" + String(index + 1))
                writer.startElement("style", "page-layout-properties", style)
                writer.attribute("fo", "page-width", fo, points(width))
                writer.attribute("fo", "page-height", fo, points(height))
                writer.attribute("style", "print-orientation", style, page.orientation == .landscape ? "landscape" : "portrait")
                writer.attribute("fo", "margin-top", fo, points(page.margins.top.points))
                writer.attribute("fo", "margin-bottom", fo, points(page.margins.bottom.points))
                writer.attribute("fo", "margin-left", fo, points(page.margins.left.points))
                writer.attribute("fo", "margin-right", fo, points(page.margins.right.points))
                if page.fitToPagesWide != nil || page.fitToPagesTall != nil {
                    // Fit to N × M pages, as for XLSX: a missing count is 1, a 0 means as many as needed (left out).
                    let wide = page.fitToPagesWide ?? 1
                    let tall = page.fitToPagesTall ?? 1
                    if wide > 0 { writer.attribute("style", "scale-to-X", style, String(wide)) }
                    if tall > 0 { writer.attribute("style", "scale-to-Y", style, String(tall)) }
                }
                writer.endElement()
                writer.endElement()
            }
            writer.endElement()
            writer.startElement("office", "master-styles", office)
            for index in pages.indices {
                writer.startElement("style", "master-page", style)
                writer.attribute("style", "name", style, "PageStyle" + String(index + 1))
                writer.attribute("style", "page-layout-name", style, "pm" + String(index + 1))
                // Without these LibreOffice Calc gives the page its default header and footer, and Excel's margins (to the
                // cells) grow by their height.
                writer.startElement("style", "header", style)
                writer.attribute("style", "display", style, "false")
                writer.endElement()
                writer.startElement("style", "footer", style)
                writer.attribute("style", "display", style, "false")
                writer.endElement()
                writer.endElement()
            }
            writer.endElement()
        }

        var fonts: [String] { fontSet.sorted { Array($0.utf16).lexicographicallyPrecedes(Array($1.utf16)) } }

        static func collect(_ workbook: Workbook, _ behavior: UnsupportedContentBehavior, _ warnings: inout [WriteWarning]) throws -> Styles {
            let styles = Styles()
            styles.behavior = behavior
            func report(_ message: String, _ warnings: inout [WriteWarning]) throws {
                try styles.report(message)
            }
            for sheet in workbook.worksheets {
                for cell in sheet.cells {
                    _ = try styles.cellStyleName(cell)
                    if case .richText(let rich) = cell.value {
                        for run in rich.runs { _ = styles.textStyle(run.font) }
                    }
                }
                // The same limits as for XLSX, so that a workbook is writable as both.
                for column in sheet.columnWidths.keys.sorted() {
                    let width = sheet.columnWidths[column]!
                    guard (1...CellReference.maxColumn).contains(column), width.isFinite, (0...255).contains(width) else {
                        throw RegletError.validation("ODS: column \(column) of '\(sheet.name)' needs a width of 0–255 characters.")
                    }
                    styles.register(width, &styles.columnNames, &styles.columnOrder, "co")
                }
                for row in sheet.rowHeights.keys.sorted() {
                    let height = sheet.rowHeights[row]!
                    guard (1...CellReference.maxRow).contains(row), height.isFinite, (0...409).contains(height) else {
                        throw RegletError.validation("ODS: row \(row) of '\(sheet.name)' needs a height of 0–409 points.")
                    }
                    // A height of 0 hides the row (as in Excel); ODF needs a positive height, so the row is collapsed instead.
                    if height > 0 { styles.register(height, &styles.rowNames, &styles.rowOrder, "ro") }
                }
                for cell in sheet.cells {
                    guard let source = cell.formula else { continue }
                    let translated = OdsFormula.toOpenFormula(source)
                    if let formula = translated.formula {
                        styles.formulas[ObjectIdentifier(cell)] = formula
                    } else {
                        try report("ODS: the formula of '\(sheet.name)'!\(cell.reference) uses \(translated.problem ?? "?"); it is written as text.", &warnings)
                    }
                }
                for image in sheet.images where styles.pictures[image.data] == nil {
                    let path = "Pictures/image\(styles.imageOrder.count + 1).\(image.info.mediaType == .png ? "png" : "jpeg")"
                    styles.pictures[image.data] = path
                    styles.imageOrder.append((image, path))
                }
                // Equal page setups (without print area and repeated rows, which belong to the table) share one layout.
                var page = sheet.pageSetup
                page.printArea = nil
                page.repeatRows = nil
                if let index = styles.pages.firstIndex(of: page) {
                    styles.tableNames.append("ta" + String(index + 1))
                } else {
                    styles.pages.append(page)
                    styles.tableNames.append("ta" + String(styles.pages.count))
                }
                // Each merge looks only at the rows with values inside it, not at every cell of the sheet.
                let valued = Dictionary(grouping: sheet.cells.filter { $0.value != nil }, by: { $0.address.row })
                let valuedRows = valued.keys.sorted()
                var hidden: [String] = []
                for range in sheet.mergedRanges {
                    var low = 0
                    var high = valuedRows.count
                    while low < high {
                        let middle = (low + high) / 2
                        if valuedRows[middle] < range.first.row { low = middle + 1 } else { high = middle }
                    }
                    var at = low
                    while at < valuedRows.count && valuedRows[at] <= range.last.row {
                        for cell in valued[valuedRows[at]]! where cell.address.column >= range.first.column
                            && cell.address.column <= range.last.column && cell.address != range.first {
                            hidden.append(cell.reference)
                        }
                        at += 1
                    }
                }
                if !hidden.isEmpty {
                    styles.pending.append(WriteWarning(
                        "ODS: in '\(sheet.name)' the cells \(hidden.joined(separator: ", ")) lie inside a merged range; LibreOffice shows only its top-left cell."))
                }
            }
            warnings += styles.pending
            return styles
        }

        private func report(_ message: String) throws {
            if behavior == .fail { throw RegletError.unsupported(message) }
            pending.append(WriteWarning(message))
        }

        func formula(_ cell: WorksheetCell) -> String? { formulas[ObjectIdentifier(cell)] }

        func columnStyle(_ sheet: Worksheet, _ column: Int) -> String? { sheet.columnWidths[column].flatMap { columnNames[$0] } }

        func rowStyle(_ sheet: Worksheet, _ row: Int) -> String? { sheet.rowHeights[row].flatMap { $0 > 0 ? rowNames[$0] : nil } }

        static func isHidden(_ sheet: Worksheet, _ row: Int) -> Bool { sheet.rowHeights[row] == 0 }

        /// The automatic style of a cell; nil when it has none (default style, a text or number value).
        func cellStyleName(_ cell: WorksheetCell) throws -> String? {
            let data = try dataStyle(cell.style.numberFormat, cell.value)
            // An indented General cell is written left aligned, as Excel indents only left or right aligned text (ADR-0046).
            var style = cell.style
            style.numberFormat = nil
            if style.indent > 0 && style.horizontalAlignment == .general { style.horizontalAlignment = .left }
            if style == CellStyle.default && data == nil { return nil }
            let key = CellKey(style: style, data: data)
            if let name = cellNames[key] { return name }
            let name = "ce\(cellOrder.count + 1)"
            cellNames[key] = name
            cellOrder.append(key)
            addFont(style.font)
            return name
        }

        /// The data style of a number format, or of a date or boolean without one; registered on first use. A format ODF
        /// cannot show is reported once and the value's default is used.
        private func dataStyle(_ format: String?, _ value: CellValue?) throws -> String? {
            let key: String
            if let format, format.uppercased() != "GENERAL" {
                key = "code:" + format
            } else {
                switch value {
                case .date(let date): key = OdsWorkbookWriter.dateValue(date).contains("T") ? "#datetime" : "#date"
                case .boolean: key = "#bool"
                default: return nil
                }
            }
            if let existing = dataNames[key] {
                return try existing ?? dataStyle(nil, value)
            }
            let name = "N" + String(dataNames.values.filter { $0 != nil }.count + 1)
            var elements: [DataElement]?
            switch key {
            case "#date", "#datetime":
                elements = [OdsNumberFormat.defaultDate(name, withTime: key == "#datetime")]
            case "#bool":
                elements = [DataElement(name: "number:boolean-style", attributes: [("style:name", name)], children: [DataElement(name: "number:boolean")])]
            default:
                let translated = OdsNumberFormat.toDataStyles(format!, name)
                elements = translated.styles
                if let problem = translated.problem {
                    try report(elements == nil
                        ? "ODS: the number format \"\(format!)\" uses \(problem); the value is shown without it."
                        : "ODS: the number format \"\(format!)\" uses \(problem), which is left out.")
                }
            }
            guard let elements else {
                dataNames[key] = .some(nil)
                return try dataStyle(nil, value)
            }
            dataNames[key] = name
            dataElements += elements
            return name
        }

        func textStyle(_ font: CellFont?) -> String? {
            guard let font, font != CellFont.default else { return nil }
            if let name = textNames[font] { return name }
            let name = "T\(textOrder.count + 1)"
            textNames[font] = name
            textOrder.append(font)
            addFont(font)
            return name
        }

        private func addFont(_ font: CellFont) {
            if let family = font.name, !family.isEmpty { fontSet.insert(family) }
        }

        private func register(_ value: Double, _ names: inout [Double: String], _ order: inout [Double], _ prefix: String) {
            guard names[value] == nil else { return }
            names[value] = prefix + String(order.count + 1)
            order.append(value)
        }

        func write(_ writer: XmlWriter) {
            writer.startElement("office", "automatic-styles", office)
            writeDataStyles(writer)
            for index in pages.indices {
                writer.startElement("style", "style", style)
                writer.attribute("style", "name", style, "ta" + String(index + 1))
                writer.attribute("style", "family", style, "table")
                writer.attribute("style", "master-page-name", style, "PageStyle" + String(index + 1))
                writer.startElement("style", "table-properties", style)
                writer.attribute("table", "display", table, "true")
                writer.endElement()
                writer.endElement()
            }
            for width in columnOrder {
                writer.startElement("style", "style", style)
                writer.attribute("style", "name", style, columnNames[width]!)
                writer.attribute("style", "family", style, "table-column")
                writer.startElement("style", "table-column-properties", style)
                writer.attribute("style", "column-width", style, points(columnWidthPoints(width)))
                writer.endElement()
                writer.endElement()
            }
            for height in rowOrder {
                writer.startElement("style", "style", style)
                writer.attribute("style", "name", style, rowNames[height]!)
                writer.attribute("style", "family", style, "table-row")
                writer.startElement("style", "table-row-properties", style)
                writer.attribute("style", "row-height", style, points(height))
                writer.attribute("style", "use-optimal-row-height", style, "false")
                writer.endElement()
                writer.endElement()
            }
            for key in cellOrder { Styles.writeCellStyle(writer, cellNames[key]!, key.style, key.data) }
            for font in textOrder {
                writer.startElement("style", "style", style)
                writer.attribute("style", "name", style, textNames[font]!)
                writer.attribute("style", "family", style, "text")
                Styles.textProperties(writer, font)
                writer.endElement()
            }
            writer.endElement()
        }

        private func writeDataStyles(_ writer: XmlWriter) {
            for element in dataElements { Styles.writeElement(writer, element) }
        }

        /// A data style element with the document's prefixes (number, style, fo), attributes in their order.
        private static func writeElement(_ writer: XmlWriter, _ element: DataElement) {
            func split(_ name: String) -> (String, String, String) {
                let parts = name.split(separator: ":", maxSplits: 1).map(String.init)
                let namespace = parts[0] == "number" ? number : parts[0] == "fo" ? fo : style
                return (parts[0], parts[1], namespace)
            }
            let (prefix, local, namespace) = split(element.name)
            writer.startElement(prefix, local, namespace)
            for (name, value) in element.attributes {
                let (attributePrefix, attributeLocal, attributeNamespace) = split(name)
                writer.attribute(attributePrefix, attributeLocal, attributeNamespace, value)
            }
            if let text = element.text { writer.writeString(text) }
            for child in element.children { writeElement(writer, child) }
            writer.endElement()
        }

        private static func writeCellStyle(_ writer: XmlWriter, _ name: String, _ cellStyle: CellStyle, _ data: String?) {
            writer.startElement("style", "style", style)
            writer.attribute("style", "name", style, name)
            writer.attribute("style", "family", style, "table-cell")
            writer.attribute("style", "parent-style-name", style, "Default")
            if let data { writer.attribute("style", "data-style-name", style, data) }
            writer.startElement("style", "table-cell-properties", style)
            if let fill = cellStyle.fill { writer.attribute("fo", "background-color", fo, hex(fill)) }
            border(writer, "border-top", cellStyle.border.top)
            border(writer, "border-bottom", cellStyle.border.bottom)
            border(writer, "border-left", cellStyle.border.left)
            border(writer, "border-right", cellStyle.border.right)
            if cellStyle.verticalAlignment != .bottom {
                writer.attribute("style", "vertical-align", style, cellStyle.verticalAlignment == .top ? "top" : "middle")
            }
            if cellStyle.wrapText { writer.attribute("fo", "wrap-option", fo, "wrap") }
            if cellStyle.horizontalAlignment != .general { writer.attribute("style", "text-align-source", style, "fix") }
            writer.endElement()
            if cellStyle.horizontalAlignment != .general || cellStyle.indent > 0 {
                writer.startElement("style", "paragraph-properties", style)
                if cellStyle.horizontalAlignment != .general {
                    let align: String
                    switch cellStyle.horizontalAlignment {
                    case .center: align = "center"
                    case .right: align = "end"
                    default: align = "start"
                    }
                    writer.attribute("fo", "text-align", fo, align)
                }
                if cellStyle.indent > 0 { writer.attribute("fo", "margin-left", fo, points(Double(cellStyle.indent) * indentPoints)) }
                writer.endElement()
            }
            if cellStyle.font != CellFont.default { textProperties(writer, cellStyle.font) }
            writer.endElement()
        }

        private static func border(_ writer: XmlWriter, _ side: String, _ line: CellBorderLine?) {
            guard let line else { return }
            let width: Double
            switch line.style {
            case .medium: width = 1.75
            case .thick: width = 2.5
            default: width = 0.75
            }
            writer.attribute("fo", side, fo, "\(points(width)) solid \(hex(line.color ?? Color(r: 0, g: 0, b: 0)))")
        }

        private static func textProperties(_ writer: XmlWriter, _ font: CellFont) {
            writer.startElement("style", "text-properties", style)
            if let family = font.name, !family.isEmpty { writer.attribute("style", "font-name", style, family) }
            if let size = font.size { writer.attribute("fo", "font-size", fo, points(size)) }
            if font.bold { writer.attribute("fo", "font-weight", fo, "bold") }
            if font.italic { writer.attribute("fo", "font-style", fo, "italic") }
            if let color = font.color { writer.attribute("fo", "color", fo, hex(color)) }
            writer.endElement()
        }
    }
}
