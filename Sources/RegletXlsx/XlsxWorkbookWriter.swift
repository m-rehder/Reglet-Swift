import Foundation
import RegletCore

/// Writes a `Workbook` as an XLSX package (SpreadsheetML, ADR-0043): sheets, shared strings, styles, merged
/// ranges, column widths, row heights, images, page setup, print area and repeated rows. Formulas are
/// written without a cached value and Excel recalculates them on load.
public enum XlsxWorkbookWriter {
    /// Writes the workbook as XLSX into `output`.
    /// - Throws: `RegletError.validation` when the workbook has no sheet or a value is out of Excel's range.
    @discardableResult
    public static func write(
        _ workbook: Workbook, to output: inout [UInt8], options: XlsxWriteOptions = .default, isCancelled: () -> Bool = { false }
    ) throws -> WriteResult {
        let (bytes, result) = try run(workbook, options, isCancelled)
        output.append(contentsOf: bytes)
        return result
    }

    /// Writes the workbook as XLSX to a file.
    @discardableResult
    public static func write(
        _ workbook: Workbook, toFile path: String, options: XlsxWriteOptions = .default, isCancelled: () -> Bool = { false }
    ) throws -> WriteResult {
        let (bytes, result) = try run(workbook, options, isCancelled)
        do {
            try Data(bytes).write(to: URL(fileURLWithPath: path))
        } catch {
            throw RegletError.write("Could not write '\(path)': \(error)")
        }
        return result
    }

    private static func run(_ workbook: Workbook, _ options: XlsxWriteOptions, _ isCancelled: () -> Bool) throws -> ([UInt8], WriteResult) {
        guard !workbook.worksheets.isEmpty else { throw RegletError.validation("XLSX: a workbook needs at least one sheet.") }
        // A workbook read from a file may carry names Excel refuses; Excel would repair (rename) them.
        var names: Set<String> = []
        for sheet in workbook.worksheets where !Workbook.isValidSheetName(sheet.name) || !names.insert(sheet.name.uppercased()).inserted {
            throw RegletError.validation("XLSX: '\(sheet.name)' is not a valid or unique sheet name; Excel would refuse it.")
        }
        var warnings: [WriteWarning] = []
        let package = OpcPackageWriter(invalidCharacters: options.options.invalidXmlCharacters)
        package.addDefault("png", "image/png")
        package.addDefault("jpeg", "image/jpeg")
        try package.addRelationship("", OpcRelationship("rId1", XlsxConstants.officeDocumentType, "xl/workbook.xml"))
        package.addOverride("xl/workbook.xml", XlsxConstants.workbookContentType)
        let styles = StyleTable()
        let strings = SharedStrings()
        var imageIndex = 0
        for (index, sheet) in workbook.worksheets.enumerated() {
            if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
            let part = "xl/worksheets/sheet\(index + 1).xml"
            package.addOverride(part, XlsxConstants.worksheetContentType)
            try package.addRelationship(
                "xl/workbook.xml", OpcRelationship("rId\(index + 1)", XlsxConstants.worksheetType, "worksheets/sheet\(index + 1).xml"))
            var drawingRelationship: String?
            if !sheet.images.isEmpty {
                let drawing = "xl/drawings/drawing\(index + 1).xml"
                drawingRelationship = "rId1"
                package.addOverride(drawing, XlsxConstants.drawingContentType)
                try package.addRelationship(part, OpcRelationship("rId1", XlsxConstants.drawingType, "../drawings/drawing\(index + 1).xml"))
                var images: [String] = []
                for image in sheet.images {
                    imageIndex += 1
                    let ext = image.info.mediaType == .png ? "png" : "jpeg"
                    try package.addBinaryPart("xl/media/image\(imageIndex).\(ext)", image.data)
                    let id = "rId\(images.count + 1)"
                    try package.addRelationship(drawing, OpcRelationship(id, XlsxConstants.imageType, "../media/image\(imageIndex).\(ext)"))
                    images.append(id)
                }
                try package.writeXmlPart(drawing) { writeDrawing($0, sheet, images) }
            }
            try package.writeXmlPart(part) {
                try writeWorksheet($0, sheet, selected: index == 0, styles, strings, drawingRelationship, &warnings)
            }
        }
        let count = workbook.worksheets.count
        try package.addRelationship("xl/workbook.xml", OpcRelationship("rId\(count + 1)", XlsxConstants.stylesType, "styles.xml"))
        package.addOverride("xl/styles.xml", XlsxConstants.stylesContentType)
        try package.writeXmlPart("xl/styles.xml", styles.write)
        if strings.count > 0 {
            try package.addRelationship(
                "xl/workbook.xml", OpcRelationship("rId\(count + 2)", XlsxConstants.sharedStringsType, "sharedStrings.xml"))
            package.addOverride("xl/sharedStrings.xml", XlsxConstants.sharedStringsContentType)
            try package.writeXmlPart("xl/sharedStrings.xml", strings.write)
        }
        try package.writeXmlPart("xl/workbook.xml") { try writeWorkbook($0, workbook) }
        return (try package.finalize(), WriteResult(warnings: warnings))
    }

    private static let main = XlsxConstants.main
    private static func number(_ value: Double) -> String { XlsxConstants.number(value) }
    private static func number(_ value: Int) -> String { String(value) }

    private static func writeWorkbook(_ writer: XmlWriter, _ workbook: Workbook) throws {
        writer.startElement("", "workbook", main)
        writer.attribute("xmlns", "r", "", XlsxConstants.relationships)
        writer.startElement("", "bookViews", main)
        writer.startElement("", "workbookView", main)
        writer.endElement()
        writer.endElement()
        writer.startElement("", "sheets", main)
        for (index, sheet) in workbook.worksheets.enumerated() {
            writer.startElement("", "sheet", main)
            writer.attribute("", "name", "", sheet.name)
            writer.attribute("", "sheetId", "", number(index + 1))
            writer.attribute("r", "id", XlsxConstants.relationships, "rId\(index + 1)")
            writer.endElement()
        }
        writer.endElement()

        var names: [(name: String, sheet: Int, value: String)] = []
        for (index, sheet) in workbook.worksheets.enumerated() {
            let quoted = "'" + sheet.name.replacingOccurrences(of: "'", with: "''") + "'!"
            if let area = sheet.pageSetup.printArea {
                names.append(("_xlnm.Print_Area", index, quoted + absolute(area.first) + ":" + absolute(area.last)))
            }
            if let rows = sheet.pageSetup.repeatRows {
                guard rows.lowerBound >= 1, rows.upperBound <= CellReference.maxRow else {
                    throw RegletError.validation("XLSX: the repeated rows of '\(sheet.name)' must lie within 1–\(CellReference.maxRow).")
                }
                names.append(("_xlnm.Print_Titles", index, "\(quoted)$\(rows.lowerBound):$\(rows.upperBound)"))
            }
        }
        if !names.isEmpty {
            writer.startElement("", "definedNames", main)
            for (name, sheet, value) in names {
                writer.startElement("", "definedName", main)
                writer.attribute("", "name", "", name)
                writer.attribute("", "localSheetId", "", number(sheet))
                writer.writeString(value)
                writer.endElement()
            }
            writer.endElement()
        }
        // No cached formula results are written, so Excel must calculate everything when it opens the file.
        writer.startElement("", "calcPr", main)
        writer.attribute("", "calcId", "", "191029")
        writer.attribute("", "fullCalcOnLoad", "", "1")
        writer.endElement()
        writer.endElement()
    }

    private static func absolute(_ cell: CellAddress) -> String { "$" + CellReference.columnName(cell.column) + "$" + String(cell.row) }

    private static func writeWorksheet(
        _ writer: XmlWriter, _ sheet: Worksheet, selected: Bool, _ styles: StyleTable, _ strings: SharedStrings,
        _ drawingRelationship: String?, _ warnings: inout [WriteWarning]
    ) throws {
        writer.startElement("", "worksheet", main)
        writer.attribute("xmlns", "r", "", XlsxConstants.relationships)
        let setup = sheet.pageSetup
        let fit = setup.fitToPagesWide != nil || setup.fitToPagesTall != nil
        if fit {
            guard (setup.fitToPagesWide ?? 0) >= 0, (setup.fitToPagesTall ?? 0) >= 0 else {
                throw RegletError.validation("XLSX: the fit-to-pages values of '\(sheet.name)' must not be negative.")
            }
            writer.startElement("", "sheetPr", main)
            writer.startElement("", "pageSetUpPr", main)
            writer.attribute("", "fitToPage", "", "1")
            writer.endElement()
            writer.endElement()
        }
        let cells = sheet.cells
        writer.startElement("", "dimension", main)
        if !cells.isEmpty {
            let rows = cells.map(\.address.row), columns = cells.map(\.address.column)
            let range = CellRange(
                try CellAddress(row: rows.min()!, column: columns.min()!), try CellAddress(row: rows.max()!, column: columns.max()!))
            writer.attribute("", "ref", "", range.description)
        } else {
            writer.attribute("", "ref", "", "A1")
        }
        writer.endElement()
        writer.startElement("", "sheetViews", main)
        writer.startElement("", "sheetView", main)
        if selected { writer.attribute("", "tabSelected", "", "1") }
        writer.attribute("", "workbookViewId", "", "0")
        writer.endElement()
        writer.endElement()
        writer.startElement("", "sheetFormatPr", main)
        writer.attribute("", "defaultRowHeight", "", "15")
        writer.endElement()

        if !sheet.columnWidths.isEmpty {
            writer.startElement("", "cols", main)
            for (column, width) in sheet.columnWidths.sorted(by: { $0.key < $1.key }) {
                guard (1...CellReference.maxColumn).contains(column), width.isFinite, (0...255).contains(width) else {
                    throw RegletError.validation("XLSX: column \(column) of '\(sheet.name)' needs a width of 0–255 characters.")
                }
                writer.startElement("", "col", main)
                writer.attribute("", "min", "", number(column))
                writer.attribute("", "max", "", number(column))
                writer.attribute("", "width", "", number(XlsxConstants.storedWidth(width)))
                writer.attribute("", "customWidth", "", "1")
                writer.endElement()
            }
            writer.endElement()
        }

        writer.startElement("", "sheetData", main)
        var byRow: [Int: [WorksheetCell]] = [:]
        for cell in cells { byRow[cell.address.row, default: []].append(cell) }
        for row in Set(byRow.keys).union(sheet.rowHeights.keys).sorted() {
            guard (1...CellReference.maxRow).contains(row) else {
                throw RegletError.validation("XLSX: row \(row) of '\(sheet.name)' is outside 1–\(CellReference.maxRow).")
            }
            writer.startElement("", "row", main)
            writer.attribute("", "r", "", number(row))
            if let height = sheet.rowHeights[row] {
                guard height.isFinite, (0...409).contains(height) else {
                    throw RegletError.validation("XLSX: row \(row) of '\(sheet.name)' needs a height of 0–409 points.")
                }
                writer.attribute("", "ht", "", number(height))
                writer.attribute("", "customHeight", "", "1")
                // As Excel saves a hidden row; LibreOffice ignores a height of 0 without it.
                if height == 0 { writer.attribute("", "hidden", "", "1") }
            }
            for cell in byRow[row] ?? [] {
                if cell.isTooLong {
                    warnings.append(WriteWarning("XLSX: the text of \(sheet.name)!\(cell.reference) is longer than Excel's 32,767 characters; Excel cuts it."))
                }
                try writeCell(writer, cell, styles, strings)
            }
            writer.endElement()
        }
        writer.endElement()

        if !sheet.mergedRanges.isEmpty {
            writer.startElement("", "mergeCells", main)
            writer.attribute("", "count", "", number(sheet.mergedRanges.count))
            for range in sheet.mergedRanges {
                writer.startElement("", "mergeCell", main)
                writer.attribute("", "ref", "", range.description)
                writer.endElement()
            }
            writer.endElement()
        }

        let margins = setup.margins
        writer.startElement("", "pageMargins", main)
        writer.attribute("", "left", "", inches(margins.left))
        writer.attribute("", "right", "", inches(margins.right))
        writer.attribute("", "top", "", inches(margins.top))
        writer.attribute("", "bottom", "", inches(margins.bottom))
        writer.attribute("", "header", "", "0.3")
        writer.attribute("", "footer", "", "0.3")
        writer.endElement()
        writer.startElement("", "pageSetup", main)
        writer.attribute("", "paperSize", "", setup.paperSize == .letter ? "1" : "9")
        if fit {
            writer.attribute("", "fitToWidth", "", number(setup.fitToPagesWide ?? 1))
            writer.attribute("", "fitToHeight", "", number(setup.fitToPagesTall ?? 1))
        }
        writer.attribute("", "orientation", "", setup.orientation == .landscape ? "landscape" : "portrait")
        writer.endElement()
        if let drawingRelationship {
            writer.startElement("", "drawing", main)
            writer.attribute("r", "id", XlsxConstants.relationships, drawingRelationship)
            writer.endElement()
        }
        writer.endElement()

        var hidden: [String] = []
        for range in sheet.mergedRanges {
            for cell in cells where (cell.value != nil || cell.formula != nil) && range.contains(cell.address) && cell.address != range.first {
                hidden.append(cell.reference)
            }
        }
        if !hidden.isEmpty {
            warnings.append(WriteWarning(
                "XLSX: in '\(sheet.name)' the cells \(hidden.joined(separator: ", ")) lie inside a merged range; Excel shows only its top-left cell."))
        }
    }

    private static func writeCell(_ writer: XmlWriter, _ cell: WorksheetCell, _ styles: StyleTable, _ strings: SharedStrings) throws {
        writer.startElement("", "c", main)
        writer.attribute("", "r", "", cell.reference)
        let style = try styles.index(cell.style, cell.value)
        if style != 0 { writer.attribute("", "s", "", number(style)) }
        if let formula = cell.formula {
            writer.element("", "f", main, XlsxFormula.toFile(formula))
            writer.endElement()
            return
        }
        switch cell.value {
        case .text, .richText:
            writer.attribute("", "t", "", "s")
            writer.element("", "v", main, number(strings.index(cell.value!)))
        case .boolean(let flag):
            writer.attribute("", "t", "", "b")
            writer.element("", "v", main, flag ? "1" : "0")
        case .number(let value):
            writer.element("", "v", main, number(value))
        case .date(let date):
            writer.element("", "v", main, number(XlsxConstants.serial(date)))
        case nil:
            break
        }
        writer.endElement()
    }

    private static func writeDrawing(_ writer: XmlWriter, _ sheet: Worksheet, _ relationships: [String]) {
        let xdr = XlsxConstants.drawing, a = XlsxConstants.drawingMain
        writer.startElement("xdr", "wsDr", xdr)
        writer.attribute("xmlns", "a", "", a)
        writer.attribute("xmlns", "r", "", XlsxConstants.relationships)
        for (index, image) in sheet.images.enumerated() {
            let width = Int64(image.widthPixels ?? image.info.pixelWidth) * XlsxConstants.emuPerPixel
            let height = Int64(image.heightPixels ?? image.info.pixelHeight) * XlsxConstants.emuPerPixel
            writer.startElement("xdr", "oneCellAnchor", xdr)
            writer.startElement("xdr", "from", xdr)
            writer.element("xdr", "col", xdr, String(image.cell.column - 1))
            writer.element("xdr", "colOff", xdr, "0")
            writer.element("xdr", "row", xdr, String(image.cell.row - 1))
            writer.element("xdr", "rowOff", xdr, "0")
            writer.endElement()
            writer.startElement("xdr", "ext", xdr)
            writer.attribute("", "cx", "", String(width))
            writer.attribute("", "cy", "", String(height))
            writer.endElement()
            writer.startElement("xdr", "pic", xdr)
            writer.startElement("xdr", "nvPicPr", xdr)
            writer.startElement("xdr", "cNvPr", xdr)
            writer.attribute("", "id", "", String(index + 2))
            writer.attribute("", "name", "", "Picture \(index + 1)")
            if let alternative = image.alternativeText { writer.attribute("", "descr", "", alternative) }
            writer.endElement()
            writer.startElement("xdr", "cNvPicPr", xdr)
            writer.startElement("a", "picLocks", a)
            writer.attribute("", "noChangeAspect", "", "1")
            writer.endElement()
            writer.endElement()
            writer.endElement()
            writer.startElement("xdr", "blipFill", xdr)
            writer.startElement("a", "blip", a)
            writer.attribute("r", "embed", XlsxConstants.relationships, relationships[index])
            writer.endElement()
            writer.startElement("a", "stretch", a)
            writer.startElement("a", "fillRect", a)
            writer.endElement()
            writer.endElement()
            writer.endElement()
            writer.startElement("xdr", "spPr", xdr)
            writer.startElement("a", "xfrm", a)
            writer.startElement("a", "off", a)
            writer.attribute("", "x", "", "0")
            writer.attribute("", "y", "", "0")
            writer.endElement()
            writer.startElement("a", "ext", a)
            writer.attribute("", "cx", "", String(width))
            writer.attribute("", "cy", "", String(height))
            writer.endElement()
            writer.endElement()
            writer.startElement("a", "prstGeom", a)
            writer.attribute("", "prst", "", "rect")
            writer.startElement("a", "avLst", a)
            writer.endElement()
            writer.endElement()
            writer.endElement()
            writer.endElement()
            writer.startElement("xdr", "clientData", xdr)
            writer.endElement()
            writer.endElement()
        }
        writer.endElement()
    }

    private static func inches(_ length: Length) -> String { number((length.points / 72 * 10_000).rounded() / 10_000) }

    static func writeVal(_ writer: XmlWriter, _ name: String, _ value: String) {
        writer.startElement("", name, main)
        writer.attribute("", "val", "", value)
        writer.endElement()
    }

    static func writeColor(_ writer: XmlWriter, _ name: String, _ color: Color) {
        writer.startElement("", name, main)
        writer.attribute("", "rgb", "", "FF" + String(color.description.drop { $0 == "#" }))
        writer.endElement()
    }

    /// The shared string table: each distinct text or rich text once.
    private final class SharedStrings {
        private var indexes: [CellValue: Int] = [:]
        private var items: [CellValue] = []
        var count: Int { items.count }

        func index(_ value: CellValue) -> Int {
            if let index = indexes[value] { return index }
            indexes[value] = items.count
            items.append(value)
            return items.count - 1
        }

        func write(_ writer: XmlWriter) {
            writer.startElement("", "sst", main)
            writer.attribute("", "count", "", String(items.count))
            writer.attribute("", "uniqueCount", "", String(items.count))
            for item in items {
                writer.startElement("", "si", main)
                switch item {
                case .richText(let rich):
                    for run in rich.runs {
                        writer.startElement("", "r", main)
                        if let font = run.font {
                            writer.startElement("", "rPr", main)
                            // CT_RPrElt order: rFont, b, i, color, sz.
                            if let name = font.name { writeVal(writer, "rFont", name) }
                            if font.bold { writer.element("", "b", main, nil) }
                            if font.italic { writer.element("", "i", main, nil) }
                            if let color = font.color { writeColor(writer, "color", color) }
                            if let size = font.size { writeVal(writer, "sz", XlsxConstants.number(size)) }
                            writer.endElement()
                        }
                        writeText(writer, run.text)
                        writer.endElement()
                    }
                case .text(let text):
                    writeText(writer, text)
                default:
                    break
                }
                writer.endElement()
            }
            writer.endElement()
        }

        private func writeText(_ writer: XmlWriter, _ text: String) {
            writer.startElement("", "t", main)
            if let first = text.first, let last = text.last, first.isWhitespace || last.isWhitespace || text.contains("\n") {
                writer.attribute("xml", "space", "", "preserve")
            }
            writer.writeString(text)
            writer.endElement()
        }
    }

    /// The style sheet: number formats, fonts, fills, borders and cell formats, each distinct one once.
    /// Index 0 of each is the default Excel expects (fills 0 and 1 are reserved).
    private final class StyleTable {
        private var formats: [String] = []
        private var fonts: [CellFont] = [.default]
        private var fills: [Color?] = [nil, nil]
        private var borders: [CellBorders] = [.none]
        private var cells: [(format: Int, font: Int, fill: Int, border: Int, style: CellStyle)] = [(0, 0, 0, 0, .default)]
        private var indexes: [StyleKey: Int] = [:]

        private struct StyleKey: Hashable {
            let style: CellStyle
            let format: Int
        }

        func index(_ style: CellStyle, _ value: CellValue?) throws -> Int {
            guard (0...250).contains(style.indent) else { throw RegletError.validation("XLSX: an indent must be 0–250.") }
            if let size = style.font.size, !(1...409).contains(size) {
                throw RegletError.validation("XLSX: a font size must be 1–409 points.")
            }
            let format: Int
            if let code = style.numberFormat, code.uppercased() != "GENERAL" {
                format = formatId(code)
            } else if case .date(let date) = value {
                let seconds = date.timeIntervalSince1970
                format = (seconds / 86_400).rounded(.down) * 86_400 == seconds ? 14 : 22
            } else {
                format = 0
            }
            if format == 0 && style == .default { return 0 }
            let key = StyleKey(style: style, format: format)
            if let index = indexes[key] { return index }
            let fill = style.fill.map { Self.add(&fills, $0, from: 2) } ?? 0
            let index = cells.count
            cells.append((format, Self.add(&fonts, style.font, from: 0), fill, Self.add(&borders, style.border, from: 0), style))
            indexes[key] = index
            return index
        }

        private func formatId(_ code: String) -> Int {
            if let index = formats.firstIndex(of: code) { return 164 + index }
            formats.append(code)
            return 164 + formats.count - 1
        }

        private static func add<T: Equatable>(_ list: inout [T], _ item: T, from start: Int) -> Int {
            if let index = list[start...].firstIndex(of: item) { return index }
            list.append(item)
            return list.count - 1
        }

        func write(_ writer: XmlWriter) {
            writer.startElement("", "styleSheet", main)
            if !formats.isEmpty {
                writer.startElement("", "numFmts", main)
                writer.attribute("", "count", "", String(formats.count))
                for (index, code) in formats.enumerated() {
                    writer.startElement("", "numFmt", main)
                    writer.attribute("", "numFmtId", "", String(164 + index))
                    writer.attribute("", "formatCode", "", code)
                    writer.endElement()
                }
                writer.endElement()
            }
            writer.startElement("", "fonts", main)
            writer.attribute("", "count", "", String(fonts.count))
            for font in fonts {
                // CT_Font order: b, i, sz, color, name, family.
                writer.startElement("", "font", main)
                if font.bold { writer.element("", "b", main, nil) }
                if font.italic { writer.element("", "i", main, nil) }
                writeVal(writer, "sz", XlsxConstants.number(font.size ?? XlsxConstants.defaultFontSize))
                if let color = font.color { writeColor(writer, "color", color) }
                writeVal(writer, "name", font.name ?? XlsxConstants.defaultFontName)
                writer.endElement()
            }
            writer.endElement()
            writer.startElement("", "fills", main)
            writer.attribute("", "count", "", String(fills.count))
            for (index, fill) in fills.enumerated() {
                writer.startElement("", "fill", main)
                writer.startElement("", "patternFill", main)
                if index == 0 {
                    writer.attribute("", "patternType", "", "none")
                } else if index == 1 {
                    writer.attribute("", "patternType", "", "gray125")
                } else if let fill {
                    writer.attribute("", "patternType", "", "solid")
                    writeColor(writer, "fgColor", fill)
                    writer.startElement("", "bgColor", main)
                    writer.attribute("", "indexed", "", "64")
                    writer.endElement()
                }
                writer.endElement()
                writer.endElement()
            }
            writer.endElement()
            writer.startElement("", "borders", main)
            writer.attribute("", "count", "", String(borders.count))
            for border in borders {
                writer.startElement("", "border", main)
                writeSide(writer, "left", border.left)
                writeSide(writer, "right", border.right)
                writeSide(writer, "top", border.top)
                writeSide(writer, "bottom", border.bottom)
                writeSide(writer, "diagonal", nil)
                writer.endElement()
            }
            writer.endElement()
            writer.startElement("", "cellStyleXfs", main)
            writer.attribute("", "count", "", "1")
            writer.startElement("", "xf", main)
            for name in ["numFmtId", "fontId", "fillId", "borderId"] { writer.attribute("", name, "", "0") }
            writer.endElement()
            writer.endElement()
            writer.startElement("", "cellXfs", main)
            writer.attribute("", "count", "", String(cells.count))
            for (format, font, fill, border, style) in cells {
                writer.startElement("", "xf", main)
                writer.attribute("", "numFmtId", "", String(format))
                writer.attribute("", "fontId", "", String(font))
                writer.attribute("", "fillId", "", String(fill))
                writer.attribute("", "borderId", "", String(border))
                writer.attribute("", "xfId", "", "0")
                if format != 0 { writer.attribute("", "applyNumberFormat", "", "1") }
                if font != 0 { writer.attribute("", "applyFont", "", "1") }
                if fill != 0 { writer.attribute("", "applyFill", "", "1") }
                if border != 0 { writer.attribute("", "applyBorder", "", "1") }
                if style.horizontalAlignment != .general || style.verticalAlignment != .bottom || style.wrapText || style.indent > 0 {
                    writer.attribute("", "applyAlignment", "", "1")
                    writer.startElement("", "alignment", main)
                    // Excel indents only left or right aligned cells; an indented General cell is aligned left, as Excel's own
                    // dialog does when an indent is set.
                    let horizontal = style.horizontalAlignment == .general && style.indent > 0 ? .left : style.horizontalAlignment
                    if horizontal != .general { writer.attribute("", "horizontal", "", horizontal.rawValue) }
                    if style.verticalAlignment != .bottom { writer.attribute("", "vertical", "", style.verticalAlignment.rawValue) }
                    if style.wrapText { writer.attribute("", "wrapText", "", "1") }
                    if style.indent > 0 { writer.attribute("", "indent", "", String(style.indent)) }
                    writer.endElement()
                }
                writer.endElement()
            }
            writer.endElement()
            writer.startElement("", "cellStyles", main)
            writer.attribute("", "count", "", "1")
            writer.startElement("", "cellStyle", main)
            writer.attribute("", "name", "", "Normal")
            writer.attribute("", "xfId", "", "0")
            writer.attribute("", "builtinId", "", "0")
            writer.endElement()
            writer.endElement()
            writer.endElement()
        }

        private func writeSide(_ writer: XmlWriter, _ side: String, _ line: CellBorderLine?) {
            writer.startElement("", side, main)
            if let line {
                writer.attribute("", "style", "", line.style.rawValue)
                if let color = line.color {
                    writeColor(writer, "color", color)
                } else {
                    writer.startElement("", "color", main)
                    writer.attribute("", "indexed", "", "64")
                    writer.endElement()
                }
            }
            writer.endElement()
        }
    }
}
