import Foundation
import RegletCore
import RegletXml

/// Reads an XLSX workbook into a `Workbook` (ADR-0043), narrow on purpose: sheets, cells with value, formula
/// (and the value Excel cached for it), number format and style, merged ranges, column widths, row heights
/// and the page setup with print area and repeated rows, PNG and JPEG images, theme and indexed colours
/// (with tint) and the cells of shared formulas. Use `WorksheetCell.formattedText` for the text Excel
/// shows. Conditional formats, comments and the other features ADR-0043 leaves out are not read.
public enum XlsxWorkbookReader {
    private static let s = XlsxConstants.main
    private static let r = XlsxConstants.relationships
    /// The most merged ranges read per sheet (Excel files rarely have more than a few hundred).
    private static let maxMerges = 10_000

    /// Reads a workbook from XLSX bytes.
    /// - Throws: `RegletError.validation` when the bytes are not a readable XLSX package.
    public static func read(_ input: [UInt8], isCancelled: () -> Bool = { false }) throws -> Workbook {
        try ReaderGuard.run("XLSX") {
            let zip = try ZipReader(input)
            let workbookPart = try relationships(zip, "").values.first { $0.type == XlsxConstants.officeDocumentType }?.target
                ?? "xl/workbook.xml"
            guard let workbookXml = try load(zip, workbookPart) else {
                throw RegletError.validation("XLSX: the package has no workbook.")
            }
            let parts = try relationships(zip, workbookPart)
            func part(_ type: String) throws -> XmlElement? {
                for relationship in parts.values.sorted(by: { $0.target < $1.target }) where relationship.type == type {
                    if let xml = try load(zip, relationship.target) { return xml }
                }
                return nil
            }
            let stylesXml = try part(XlsxConstants.stylesType)
            let palette = XlsxPalette(theme: try part(XlsxConstants.themeType), styles: stylesXml)
            let styles = Styles(stylesXml, palette)
            let sharedStrings = try part(XlsxConstants.sharedStringsType)?.elements(s, "si").map { try readString($0, palette) } ?? []
            let media = ReaderGuard.MediaBudget()
            let workbook = Workbook()
            for sheetElement in workbookXml.firstElement(s, "sheets")?.elements(s, "sheet") ?? [] {
                if isCancelled() { throw RegletError.validation("XLSX: the read operation was cancelled.") }
                let sheet = workbook.addReadWorksheet(sheetElement.attribute("", "name") ?? "")
                if let id = sheetElement.attribute(r, "id"), let target = parts[id], let sheetXml = try load(zip, target.target) {
                    try readSheet(sheet, sheetXml, styles, sharedStrings)
                    try readImages(zip, target.target, sheetXml, sheet, media)
                }
            }
            readDefinedNames(workbook, workbookXml)
            return workbook
        }
    }

    private static func readSheet(_ sheet: Worksheet, _ xml: XmlElement, _ styles: Styles, _ sharedStrings: [CellValue]) throws {
        for column in xml.firstElement(s, "cols")?.elements(s, "col") ?? [] {
            // A col element for "all remaining columns" carries no width a caller set column by column.
            guard let min = int(column, "min"), let max = int(column, "max"), (1...CellReference.maxColumn).contains(min),
                  max >= min, max - min < 1000, let width = double(column, "width"),
                  ["1", "true"].contains(column.attribute("", "customWidth") ?? "") else { continue }
            for index in min...max { sheet.columnWidths[index] = XlsxConstants.displayedWidth(width) }
        }

        var sharedFormulas: [String: (formula: String, row: Int, column: Int)] = [:]
        var rowNumber = 0
        for row in xml.firstElement(s, "sheetData")?.elements(s, "row") ?? [] {
            // Clamped, so a huge r followed by a row without one cannot overflow; the cell check rejects it.
            rowNumber = min(max(int(row, "r") ?? rowNumber + 1, 0), CellReference.maxRow + 1)
            // A hidden row is height 0, as the model and both writers keep it.
            if ["1", "true"].contains(row.attribute("", "hidden") ?? ""), (1...CellReference.maxRow).contains(rowNumber) {
                sheet.rowHeights[rowNumber] = 0
            } else if ["1", "true"].contains(row.attribute("", "customHeight") ?? ""), let height = double(row, "ht") {
                sheet.rowHeights[rowNumber] = height
            }
            var columnNumber = 0
            for element in row.elements(s, "c") {
                let position = element.attribute("", "r").flatMap(CellReference.parse) ?? (rowNumber, columnNumber + 1)
                columnNumber = position.column
                try readCell(try sheet.cell(row: position.row, column: position.column), element, styles, sharedStrings, &sharedFormulas)
            }
        }

        // An overlapping or malformed merge in a foreign file is skipped rather than failing the whole read. Each
        // merge is checked against the earlier ones, so a hostile file with very many merges is cut off.
        for merge in (xml.firstElement(s, "mergeCells")?.elements(s, "mergeCell") ?? []).prefix(maxMerges) {
            guard let reference = merge.attribute("", "ref"), reference.contains(":"), let range = parseRange(reference),
                  range.first != range.last, !sheet.mergedRanges.contains(where: { $0.overlaps(range) }) else { continue }
            sheet.addReadMerge(range)
        }

        var setup = SheetPageSetup()
        if let margins = xml.firstElement(s, "pageMargins") {
            func inches(_ name: String, _ fallback: Double) throws -> Length {
                try Length(inches: double(margins, name).flatMap { $0 >= 0 ? $0 : nil } ?? fallback)
            }
            setup.margins = try PageMargins(
                top: inches("top", 0.75), right: inches("right", 0.7), bottom: inches("bottom", 0.75), left: inches("left", 0.7))
        }
        if let pageSetup = xml.firstElement(s, "pageSetup") {
            setup.orientation = pageSetup.attribute("", "orientation") == "landscape" ? .landscape : .portrait
            setup.paperSize = pageSetup.attribute("", "paperSize") == "1" ? .letter : .a4
            if ["1", "true"].contains(xml.firstElement(s, "sheetPr")?.firstElement(s, "pageSetUpPr")?.attribute("", "fitToPage") ?? "") {
                setup.fitToPagesWide = max(0, int(pageSetup, "fitToWidth") ?? 1)
                setup.fitToPagesTall = max(0, int(pageSetup, "fitToHeight") ?? 1)
            }
        }
        sheet.pageSetup = setup
    }

    private static func readCell(
        _ cell: WorksheetCell, _ element: XmlElement, _ styles: Styles, _ sharedStrings: [CellValue],
        _ sharedFormulas: inout [String: (formula: String, row: Int, column: Int)]
    ) throws {
        cell.style = styles.cell(int(element, "s") ?? 0)
        let raw = element.firstElement(s, "v")?.allText
        let value: CellValue?
        switch element.attribute("", "t") {
        case "s":
            value = raw.flatMap { Int($0) }.flatMap { sharedStrings.indices.contains($0) ? sharedStrings[$0] : nil }
        case "inlineStr":
            value = try element.firstElement(s, "is").map { try readString($0, styles.palette) }
        case "str", "e":
            value = raw.map(CellValue.text)
        case "b":
            value = raw.map { .boolean($0 == "1" || $0 == "true") }
        default:
            if let number = raw.flatMap(Double.init), number.isFinite {
                value = CellFormatter.isDateFormat(cell.style.numberFormat) && (-657_434..<2_958_466).contains(number)
                    ? .date(CellFormatter.date(serial: number)) : .number(number)
            } else {
                value = nil
            }
        }
        let formula = element.firstElement(s, "f")
        var text = formula?.allText
        if let formula, formula.attribute("", "t") == "shared", let group = formula.attribute("", "si") {
            if let text, !text.isEmpty {
                // The first cell of a shared formula carries its text; the others take it shifted by their offset.
                sharedFormulas[group] = (text, cell.address.row, cell.address.column)
            } else if let master = sharedFormulas[group] {
                text = XlsxFormula.shift(master.formula, rows: cell.address.row - master.row, columns: cell.address.column - master.column)
            }
        }
        if let text, !text.isEmpty {
            try cell.setFormulaResult(XlsxFormula.fromFile(text), cached: value)
        } else if let value {
            try cell.setReadValue(value)
        }
    }

    private static func readDefinedNames(_ workbook: Workbook, _ workbookXml: XmlElement) {
        for name in workbookXml.firstElement(s, "definedNames")?.elements(s, "definedName") ?? [] {
            guard let index = int(name, "localSheetId"), workbook.worksheets.indices.contains(index) else { continue }
            let sheet = workbook.worksheets[index]
            // 'Sheet'!$A$1:$F$40 (a second area after a comma is not modelled).
            let areas = name.allText.split(separator: ",", omittingEmptySubsequences: false).map { area in
                String(area[(area.lastIndex(of: "!").map { area.index(after: $0) } ?? area.startIndex)...]).replacingOccurrences(of: "$", with: "")
            }
            switch name.attribute("", "name") {
            case "_xlnm.Print_Area":
                if let first = areas.first, let range = try? CellRange(first) { sheet.pageSetup.printArea = range }
            case "_xlnm.Print_Titles":
                for area in areas {
                    let parts = area.split(separator: ":", omittingEmptySubsequences: false)
                    guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
                          let first = Int(parts[0]), let last = Int(parts[1]), first >= 1, first <= last, last <= CellReference.maxRow else { continue }
                    sheet.pageSetup.repeatRows = first...last
                }
            default:
                break
            }
        }
    }

    /// A shared or inline string: plain text, or rich text when it has runs.
    private static func readString(_ item: XmlElement, _ palette: XlsxPalette) throws -> CellValue {
        let runs = item.elements(s, "r")
        guard !runs.isEmpty else { return .text(item.elements(s, "t").map(\.allText).joined()) }
        return .richText(try RichText(runs.map { run in
            RichTextRun(run.elements(s, "t").map(\.allText).joined(), font: run.firstElement(s, "rPr").map { readFont($0, "rFont", palette) })
        }))
    }

    private static func readFont(_ font: XmlElement, _ nameElement: String, _ palette: XlsxPalette) -> CellFont {
        func on(_ element: XmlElement?) -> Bool {
            guard let element else { return false }
            return ["1", "true"].contains(element.attribute("", "val") ?? "1")
        }
        return CellFont(
            name: font.firstElement(s, nameElement)?.attribute("", "val"),
            size: double(font.firstElement(s, "sz"), "val").flatMap { (1...409).contains($0) ? $0 : nil },
            bold: on(font.firstElement(s, "b")), italic: on(font.firstElement(s, "i")),
            color: palette.resolve(font.firstElement(s, "color")))
    }

    private static func int(_ element: XmlElement?, _ attribute: String) -> Int? {
        element?.attribute("", attribute).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    private static func double(_ element: XmlElement?, _ attribute: String) -> Double? {
        element?.attribute("", attribute).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }.flatMap { $0.isFinite ? $0 : nil }
    }

    private static func load(_ zip: ZipReader, _ part: String) throws -> XmlElement? {
        guard let entry = zip.allEntries.first(where: { $0.name == part }) else { return nil }
        return try XmlPullParser.parse(try ReaderGuard.readBoundedBytes(zip, entry, limit: ReaderGuard.maxDecodedBytes))
    }

    private static func relationships(_ zip: ZipReader, _ part: String) throws -> [String: (type: String, target: String)] {
        var result: [String: (type: String, target: String)] = [:]
        for relationship in try load(zip, OpcPackageWriter.relsPartName(part))?.elements ?? [] {
            guard let id = relationship.attribute("", "Id"), let target = relationship.attribute("", "Target"),
                  relationship.attribute("", "TargetMode") != "External" else { continue }
            result[id] = (relationship.attribute("", "Type") ?? "", OpcPackageWriter.resolveTarget(part, target))
        }
        return result
    }

    /// The pictures of a sheet's drawing: PNG or JPEG anchored at one cell (size from the anchor) or two
    /// cells (size from the picture's own extent). Other media, shapes and charts are skipped.
    private static func readImages(_ zip: ZipReader, _ sheetPart: String, _ sheetXml: XmlElement, _ sheet: Worksheet, _ media: ReaderGuard.MediaBudget) throws {
        let xdr = XlsxConstants.drawing, a = XlsxConstants.drawingMain
        let sheetRelationships = try relationships(zip, sheetPart)
        for drawingElement in sheetXml.elements(s, "drawing") {
            guard let id = drawingElement.attribute(r, "id"), let drawing = sheetRelationships[id],
                  let drawingXml = try load(zip, drawing.target) else { continue }
            let drawingRelationships = try relationships(zip, drawing.target)
            for anchor in drawingXml.elements where anchor.name.namespace == xdr
                && (anchor.name.localName == "oneCellAnchor" || anchor.name.localName == "twoCellAnchor") {
                let picture = anchor.firstElement(xdr, "pic")
                let from = anchor.firstElement(xdr, "from")
                guard let embed = picture?.firstElement(xdr, "blipFill")?.firstElement(a, "blip")?.attribute(r, "embed"),
                      let target = drawingRelationships[embed], let entry = zip.allEntries.first(where: { $0.name == target.target }),
                      let column = from?.firstElement(xdr, "col").flatMap({ Int($0.allText.trimmingCharacters(in: .whitespaces)) }),
                      let row = from?.firstElement(xdr, "row").flatMap({ Int($0.allText.trimmingCharacters(in: .whitespaces)) }),
                      (0..<CellReference.maxColumn).contains(column), (0..<CellReference.maxRow).contains(row) else { continue }
                let extent = anchor.name.localName == "oneCellAnchor"
                    ? anchor.firstElement(xdr, "ext")
                    : picture?.firstElement(xdr, "spPr")?.firstElement(a, "xfrm")?.firstElement(a, "ext")
                let bytes = try media.read(zip, entry, limit: ReaderGuard.maxDecodedBytes)
                // Neither PNG nor JPEG (EMF, GIF, ...): the model has no place for it.
                guard let image = try? WorksheetImage(
                    bytes, at: try CellAddress(row: row + 1, column: column + 1),
                    widthPixels: pixels(extent, "cx"), heightPixels: pixels(extent, "cy"),
                    alternativeText: picture?.firstElement(xdr, "nvPicPr")?.firstElement(xdr, "cNvPr")?.attribute("", "descr")) else { continue }
                sheet.images.append(image)
            }
        }
    }

    private static func pixels(_ extent: XmlElement?, _ name: String) -> Int? {
        guard let emu = extent?.attribute("", name).flatMap({ Int64($0) }), emu > 0 else { return nil }
        return Int(min(max((Double(emu) / Double(XlsxConstants.emuPerPixel)).rounded(.toNearestOrEven), 1), Double(Int32.max)))
    }

    /// The cell formats of styles.xml as `CellStyle`s, by index.
    private struct Styles {
        let palette: XlsxPalette
        private var cells: [CellStyle] = []

        init(_ xml: XmlElement?, _ palette: XlsxPalette) {
            self.palette = palette
            var formats: [Int: String] = [:]
            for format in xml?.firstElement(s, "numFmts")?.elements(s, "numFmt") ?? [] {
                guard let id = int(format, "numFmtId"), let code = format.attribute("", "formatCode"), formats[id] == nil else { continue }
                formats[id] = code
            }
            let fonts = (xml?.firstElement(s, "fonts")?.elements(s, "font") ?? []).enumerated().map { index, font in
                index == 0 ? CellFont.default : readFont(font, "name", palette)
            }
            let fills = (xml?.firstElement(s, "fills")?.elements(s, "fill") ?? []).map { fill -> Color? in
                guard let pattern = fill.firstElement(s, "patternFill"), pattern.attribute("", "patternType") == "solid" else { return nil }
                return palette.resolve(pattern.firstElement(s, "fgColor"))
            }
            let borders = (xml?.firstElement(s, "borders")?.elements(s, "border") ?? []).map { border in
                CellBorders(
                    top: Self.side(border.firstElement(s, "top"), palette), bottom: Self.side(border.firstElement(s, "bottom"), palette),
                    left: Self.side(border.firstElement(s, "left"), palette), right: Self.side(border.firstElement(s, "right"), palette))
            }
            func at<T>(_ list: [T], _ index: Int?) -> T? { index.flatMap { list.indices.contains($0) ? list[$0] : nil } }
            for xf in xml?.firstElement(s, "cellXfs")?.elements(s, "xf") ?? [] {
                let formatId = int(xf, "numFmtId") ?? 0
                let alignment = xf.firstElement(s, "alignment")
                let horizontal: CellHorizontalAlignment
                switch alignment?.attribute("", "horizontal") {
                case "left": horizontal = .left
                case "center", "centerContinuous": horizontal = .center
                case "right": horizontal = .right
                default: horizontal = .general
                }
                let vertical: CellVerticalAlignment
                switch alignment?.attribute("", "vertical") {
                case "top": vertical = .top
                case "center": vertical = .center
                default: vertical = .bottom
                }
                cells.append(CellStyle(
                    font: at(fonts, int(xf, "fontId")) ?? .default, fill: at(fills, int(xf, "fillId")) ?? nil,
                    border: at(borders, int(xf, "borderId")) ?? .none, horizontalAlignment: horizontal, verticalAlignment: vertical,
                    wrapText: ["1", "true"].contains(alignment?.attribute("", "wrapText") ?? ""),
                    indent: min(max(int(alignment, "indent") ?? 0, 0), 250),
                    numberFormat: formats[formatId] ?? XlsxConstants.builtInFormats[formatId]))
            }
        }

        func cell(_ index: Int) -> CellStyle { cells.indices.contains(index) ? cells[index] : .default }

        private static func side(_ side: XmlElement?, _ palette: XlsxPalette) -> CellBorderLine? {
            guard let side, let style = side.attribute("", "style"), style != "none" else { return nil }
            let color = palette.resolve(side.firstElement(s, "color"))
            switch style {
            case "medium", "mediumDashed", "mediumDashDot", "mediumDashDotDot", "slantDashDot": return CellBorderLine(.medium, color: color)
            case "thick", "double": return CellBorderLine(.thick, color: color)
            default: return CellBorderLine(.thin, color: color)
            }
        }
    }

    /// A range: `A1:B2`, or whole rows (`1:3`) and columns (`$A:$C`), as LibreOffice saves a merge of the whole sheet.
    private static func parseRange(_ text: String) -> CellRange? {
        let parts = text.replacingOccurrences(of: "$", with: "").split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2, parts.allSatisfy({ (1...7).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
           let firstRow = Int(parts[0]), let lastRow = Int(parts[1]), firstRow >= 1, lastRow >= firstRow, lastRow <= CellReference.maxRow {
            return try? CellRange(CellAddress(row: firstRow, column: 1), CellAddress(row: lastRow, column: CellReference.maxColumn))
        }
        if parts.count == 2, parts.allSatisfy({ (1...3).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isLetter } }),
           let first = CellReference.parse(parts[0] + "1"), let last = CellReference.parse(parts[1] + "1"), last.column >= first.column {
            return try? CellRange(CellAddress(row: 1, column: first.column), CellAddress(row: CellReference.maxRow, column: last.column))
        }
        return try? CellRange(text)
    }
}

