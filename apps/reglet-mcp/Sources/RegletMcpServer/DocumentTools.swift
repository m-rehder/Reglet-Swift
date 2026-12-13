import Foundation
import Reglet
import RegletMarkdown
import RegletCore
import RegletCss
import RegletDocx
import RegletImaging
import RegletOdt
import RegletPdf
import RegletValidation
import RegletOds
import RegletXlsx

/// The tools of the Reglet MCP server (ADR-0045). Every path is checked by `PathPolicy`; a tool throws
/// `ToolError` for anything the agent should read and fix.
public struct DocumentTools: Sendable {
    static let defaultMaxCharacters = 20_000
    static let maxCharactersLimit = 1_000_000
    static let maxColumns = 200
    static let maxMergeInputs = 200
    static let maxInputBytes = 512 * 1024 * 1024
    /// Excel's last column (XFD).
    static let maxSheetColumns = 16_384

    public let paths: PathPolicy

    public init(paths: PathPolicy) {
        self.paths = paths
    }

    /// One sheet of `create_workbook`.
    public struct SheetInput: Sendable {
        public var name: String
        public var rows: [[String]]

        public init(name: String, rows: [[String]]) {
            self.name = name
            self.rows = rows
        }
    }

    public func createDocument(outputPath: String, markdown: String, title: String?, overwrite: Bool) throws -> String {
        let path = try paths.writable(outputPath, overwrite: overwrite)
        let read = try guarded { try MarkdownDocumentReader.read(Array(markdown.utf8)) }
        let document = title.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } == false
            ? read.document.with(metadata: DocumentMetadata(title: title)) : read.document
        let format = try guarded { try DocumentWriter.formatFromPath(path) }
        let result = try Self.writeFile(path) { output in try DocumentWriter.write(document, to: &output, format: format) }
        return Self.written(path, result)
    }

    public func convertDocument(inputPath: String, outputPath: String, overwrite: Bool) throws -> String {
        let input = try paths.existing(inputPath)
        let output = try paths.writable(outputPath, overwrite: overwrite)
        if Self.isHtml(input) && (output as NSString).pathExtension.lowercased() == "pdf" {
            let html = try Self.readFile(input)
            let laidOut = try Self.writeFile(output) { bytes in try HtmlPdfWriter.write(html, to: &bytes) }
            return "Wrote \(output) (HTML laid out with CSS)." + Self.notes(laidOut.warnings.map { "layout: " + $0.message })
        }
        let read = try guarded { try DocumentReader.read(try Self.readFile(input), format: try DocumentWriter.formatFromPath(input)) }
        // XPS lies outside the facade's formats: it is written through the PDF layout (RegletImaging).
        let result: WriteResult
        if (output as NSString).pathExtension.lowercased() == "xps" {
            result = try Self.writeFile(output) { bytes in try XpsDocumentWriter.write(read.document, to: &bytes) }
        } else {
            let format = try guarded { try DocumentWriter.formatFromPath(output) }
            result = try Self.writeFile(output) { bytes in try DocumentWriter.write(read.document, to: &bytes, format: format) }
        }
        let notes = read.warnings.map { "read: " + $0.message } + result.warnings.map { "write: " + $0.message }
        return "Wrote \(output)." + Self.notes(notes)
    }

    public func readDocument(path: String, maxCharacters: Int?) throws -> String {
        let input = try paths.existing(path)
        let read = try guarded { try DocumentReader.read(try Self.readFile(input), format: try DocumentWriter.formatFromPath(input)) }
        return DocumentText.of(read.document, maxCharacters: min(max(maxCharacters ?? Self.defaultMaxCharacters, 100), Self.maxCharactersLimit))
    }

    public func fillTemplate(templatePath: String, outputPath: String, values: [String: String], overwrite: Bool) throws -> String {
        let template = try paths.existing(templatePath)
        let output = try paths.writable(outputPath, overwrite: overwrite)
        let format = try guarded { try DocumentWriter.formatFromPath(template) }
        guard format == .docx || format == .odt, (try? DocumentWriter.formatFromPath(output)) == format else {
            throw ToolError("A template is a .docx or .odt file, and the output has the same format.")
        }
        let bound = try guarded { try DocumentTemplate.fromBytes(try Self.readFile(template)).bind(values.mapValues { Optional($0) }) }
        let empty = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [])])
        let result = try Self.writeFile(output) { bytes in
            if format == .docx {
                var options = DocxWriteOptions()
                options.template = bound
                return try DocumentWriter.write(empty, to: &bytes, format: format, options: options)
            }
            var options = OdtWriteOptions()
            options.template = bound
            return try DocumentWriter.write(empty, to: &bytes, format: format, options: options)
        }
        return Self.written(output, result)
    }

    public func validateFile(path: String) throws -> String {
        let input = try paths.existing(path)
        let report = try guarded { try DocumentValidator.validate(try Self.readFile(input)) }
        let errors = report.errors.count
        var text = "\(report.format): \(report.isValid ? "valid" : "not valid"), \(errors) error(s), \(report.issues.count - errors) warning(s)."
        for issue in report.issues { text += "\n\(issue)" }
        if report.truncated { text += "\n(more findings were not collected)" }
        return text
    }

    public func readWorkbook(path: String, maxRows: Int?, maxCharacters: Int? = nil) throws -> String {
        let input = try paths.existing(path)
        let bytes = try Self.readFile(input)
        let workbook = try guarded { Self.isOds(input) ? try OdsWorkbookReader.read(bytes) : try XlsxWorkbookReader.read(bytes) }
        let limit = min(max(maxRows ?? 200, 1), 100_000)
        let characters = min(max(maxCharacters ?? Self.defaultMaxCharacters, 100), Self.maxCharactersLimit)
        let invariant = Locale(identifier: "en_US_POSIX")
        var text = ""
        // Long cells, many sheets: nothing is built beyond what is returned (counted in UTF-16 units, as .NET does).
        for sheet in workbook.worksheets where text.utf16.count <= characters {
            text += "## \(sheet.name)\n"
            var rows: [Int: [Int: WorksheetCell]] = [:]
            for cell in sheet.cells { rows[cell.address.row, default: [:]][cell.address.column] = cell }
            let ordered = rows.keys.sorted()
            var cut = false
            for row in ordered.prefix(limit) where text.utf16.count <= characters {
                let cells = rows[row]!
                var last = cells.keys.max() ?? 0
                if last > Self.maxColumns {
                    cut = true
                    last = Self.maxColumns
                }
                let values = (1...max(1, last)).map { column -> String in
                    guard let cell = cells[column] else { return "" }
                    let shown = cell.formula.map { cell.value == nil ? "=" + $0 : nil } ?? nil
                    return (shown ?? cell.formattedText(locale: invariant)).replacingOccurrences(of: "\t", with: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                }
                text += "\(row)\t" + values.joined(separator: "\t") + "\n"
            }
            if ordered.count > limit { text += "[… \(ordered.count - limit) more rows]\n" }
            if cut { text += "[columns after \(Self.maxColumns) are not shown]\n" }
            text += "\n"
        }
        if text.utf16.count > characters {
            return String(decoding: Array(text.utf16.prefix(characters)), as: UTF16.self) + "\n\n[… cut at \(characters) characters]"
        }
        while text.last?.isWhitespace == true { text.removeLast() }
        return text
    }

    /// The output path, refused unless it names a file of the kind the tool writes (not a script or a dot file).
    static func withExtension(_ output: String, _ suffix: String) throws -> String {
        let name = (output as NSString).lastPathComponent
        guard output.lowercased().hasSuffix(suffix), name.count > suffix.count else {
            throw ToolError("The output file must end in \(suffix).")
        }
        return output
    }

    static func isOds(_ path: String) -> Bool { path.lowercased().hasSuffix(".ods") }

    public func createWorkbook(outputPath: String, sheets: [SheetInput], header: Bool, overwrite: Bool) throws -> String {
        let path = try paths.writable(outputPath, overwrite: overwrite)
        let ods = Self.isOds(path)
        guard ods || path.lowercased().hasSuffix(".xlsx") else { throw ToolError("A workbook is written as .xlsx or .ods.") }
        guard !sheets.isEmpty else { throw ToolError("A workbook needs at least one sheet.") }
        let workbook = Workbook()
        for input in sheets {
            let sheet = try guarded { try workbook.addWorksheet(input.name) }
            for (row, cells) in input.rows.enumerated() {
                for (column, value) in cells.enumerated() {
                    let cell = try guarded { try sheet.cell(row: row + 1, column: column + 1) }
                    if value.hasPrefix("=") && value.count > 1 {
                        cell.formula = value
                    } else if let number = Self.number(value) {
                        try guarded { try cell.setValue(.number(number)) }
                    } else if !value.isEmpty {
                        try guarded { try cell.setValue(.text(value)) }
                    }
                }
            }
            let columns = input.rows.map(\.count).max() ?? 0
            guard columns > 0 else { continue }
            let lastColumn = min(columns, Self.maxSheetColumns)
            for column in 1...lastColumn {
                let widest = input.rows.map { $0.count >= column ? $0[column - 1].count : 0 }.max() ?? 0
                sheet.columnWidths[column] = Double(min(max(widest + 2, 8), 60))
            }
            if header && !input.rows.isEmpty {
                let range = CellRange(try CellAddress(row: 1, column: 1), try CellAddress(row: 1, column: lastColumn))
                try sheet.setStyle(range.description) { style in
                    style.font.bold = true
                    style.fill = Color(r: 0xD9, g: 0xD9, b: 0xD9)
                }
                sheet.pageSetup.repeatRows = 1...1
                sheet.pageSetup.fitToPagesWide = 1
                sheet.pageSetup.fitToPagesTall = 0
            }
        }
        let result = try Self.writeFile(path) { bytes in
            ods ? try OdsWorkbookWriter.write(workbook, to: &bytes) : try XlsxWorkbookWriter.write(workbook, to: &bytes)
        }
        return Self.written(path, result)
    }

    public func mergePdfs(inputPaths: [String], outputPath: String, overwrite: Bool) throws -> String {
        guard (1...Self.maxMergeInputs).contains(inputPaths.count) else { throw ToolError("Merge 1 to \(Self.maxMergeInputs) PDFs.") }
        let inputs = try inputPaths.map(paths.existing)
        let output = try Self.withExtension(try paths.writable(outputPath, overwrite: overwrite), ".pdf")
        let sources = try inputs.map(Self.readFile)
        _ = try Self.writeFile(output) { bytes in
            bytes = try PdfPageOperations.merge(sources)
            return WriteResult(warnings: [])
        }
        return "Wrote \(output)."
    }

    public func extractPdfPages(inputPath: String, pages: String, outputPath: String, overwrite: Bool) throws -> String {
        let input = try paths.existing(inputPath)
        let output = try Self.withExtension(try paths.writable(outputPath, overwrite: overwrite), ".pdf")
        let list = try Self.pageList(pages)
        let source = try Self.readFile(input)
        _ = try Self.writeFile(output) { bytes in
            bytes = try PdfPageOperations.extract(source, pages: list)
            return WriteResult(warnings: [])
        }
        return "Wrote \(output) (\(list.count) page(s))."
    }

    /// The `render_page` tool: a page of a PDF, or of a document laid out as Reglet writes it as PDF, as a PNG image.
    public func renderPage(inputPath: String, outputPath: String, page: Int, resolution: Double, overwrite: Bool) throws -> String {
        let input = try paths.existing(inputPath)
        let output = try Self.withExtension(try paths.writable(outputPath, overwrite: overwrite), ".png")
        guard resolution >= 1 && resolution <= 600 else { throw ToolError("The resolution must be between 1 and 600 pixels an inch.") }
        guard page >= 1 else { throw ToolError("The page is counted from 1.") }
        let options = PdfRasterOptions(resolution: resolution)
        let source = try Self.readFile(input)
        let format = try guarded { try DocumentWriter.formatFromPath(input) }
        var notes: [String] = []
        let image: PdfPageImage
        if format == .pdf {
            image = try guarded { try PdfRasterizer.renderPage(source, pageNumber: page, options: options) }
        } else if Self.isHtml(input) {
            // The page as convert_document writes it: the CSS layout.
            var pdf: [UInt8] = []
            let laidOut = try guarded { try HtmlPdfWriter.write(source, to: &pdf) }
            image = try guarded { try PdfRasterizer.renderPage(pdf, pageNumber: page, options: options) }
            notes = laidOut.warnings.map { "layout: " + $0.message }
        } else {
            let read = try guarded { try DocumentReader.read(source, format: format) }
            let drawn = try guarded { try DocumentRasterizer.renderPage(read.document, pageNumber: page, options: options) }
            image = drawn.pages[0]
            notes = read.warnings.map { "read: " + $0.message } + drawn.warnings.map { "layout: " + $0.message }
        }
        _ = try Self.writeFile(output) { bytes in
            bytes = image.png
            return WriteResult(warnings: [])
        }
        return "Wrote \(output) (\(image.width) × \(image.height) pixels)." + Self.notes(notes + image.warnings.map(\.message))
    }

    private static func isHtml(_ path: String) -> Bool { ["html", "htm"].contains((path as NSString).pathExtension.lowercased()) }

    /// Parses "1-3,5" into 1-based page numbers (at most 10,000).
    static func pageList(_ pages: String) throws -> [Int] {
        var list: [Int] = []
        for part in pages.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !part.isEmpty {
            let range = part.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard range.count == 1 || range.count == 2, range.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
                  let from = Int(range[0]), let to = Int(range[range.count - 1]), from >= 1, to >= from, to - from < 10_000,
                  list.count + (to - from + 1) <= 10_000 else {
                throw ToolError("'\(part)' is not a page or page range (1-based, such as 2 or 1-3; at most 10,000 pages).")
            }
            list.append(contentsOf: from...to)
        }
        guard !list.isEmpty else { throw ToolError("No pages were given.") }
        return list
    }

    /// A plain number in the invariant culture; leading zeros and a leading + keep a value text (codes, phone numbers).
    static func number(_ value: String) -> Double? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        let digits = Array(trimmed.drop { $0 == "-" })
        if trimmed.isEmpty || trimmed.hasPrefix("+") || (digits.count > 1 && digits[0] == "0" && digits[1] != ".") { return nil }
        // Swift also reads "inf", "nan" and hex floats; a cell value is a decimal number or text.
        guard trimmed.allSatisfy({ "0123456789.-+eE".contains($0) }), let number = Double(trimmed), number.isFinite else { return nil }
        return number
    }

    /// Writes a file through a temporary file in the same folder and moves it into place only when the
    /// write succeeded, so a failed write never leaves a half file or destroys the file it was to replace.
    static func writeFile(_ path: String, _ write: (inout [UInt8]) throws -> WriteResult) throws -> WriteResult {
        let folder = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let temporary = folder + "/." + name + "." + String(UUID().uuidString.prefix(8)) + ".tmp"
        defer { try? FileManager.default.removeItem(atPath: temporary) }
        var bytes: [UInt8] = []
        let result = try guarded { try write(&bytes) }
        do {
            try Data(bytes).write(to: URL(fileURLWithPath: temporary), options: .withoutOverwriting)
        } catch {
            throw ToolError("'\(path)' cannot be written: \(error.localizedDescription)")
        }
        guard rename(temporary, path) == 0 else {
            throw ToolError("'\(path)' cannot be written: \(String(cString: strerror(errno)))")
        }
        return result
    }

    static func readFile(_ path: String) throws -> [UInt8] {
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        guard size <= maxInputBytes else { throw ToolError("The file is larger than \(maxInputBytes / (1024 * 1024)) MB.") }
        guard let data = FileManager.default.contents(atPath: path) else { throw ToolError("'\(path)' cannot be read.") }
        return Array(data)
    }

    private static func written(_ path: String, _ result: WriteResult) -> String {
        "Wrote \(path)." + notes(result.warnings.map(\.message))
    }

    private static func notes(_ notes: [String]) -> String {
        guard !notes.isEmpty else { return "" }
        return "\nNotes:\n" + notes.prefix(50).map { "- " + $0 }.joined(separator: "\n") + (notes.count > 50 ? "\n- … \(notes.count - 50) more" : "")
    }
}

/// Turns Reglet's errors about the input into tool errors the agent can read.
func guarded<T>(_ action: () throws -> T) throws -> T {
    do {
        return try action()
    } catch let error as ToolError {
        throw error
    } catch let error as RegletError {
        var message = error.description
        if message.hasPrefix("Reglet: ") { message.removeFirst("Reglet: ".count) }
        throw ToolError(message)
    }
}
