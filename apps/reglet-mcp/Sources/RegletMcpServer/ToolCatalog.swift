import MCP

/// The nine tools as MCP tool definitions, and the dispatch of a call to `DocumentTools`.
public enum ToolCatalog {
    private static func property(_ type: String, _ description: String) -> Value {
        .object(["type": .string(type), "description": .string(description)])
    }

    private static func schema(_ properties: [String: Value], required: [String]) -> Value {
        .object(["type": .string("object"), "properties": .object(properties), "required": .array(required.map(Value.string))])
    }

    private static let overwrite = property("boolean", "Replace the output file if it exists.")

    public static let tools: [Tool] = [
        Tool(
            name: "create_document",
            description: "Creates a DOCX, ODT, PDF, HTML, Markdown, text or RTF file (by the extension of output_path) from Markdown (CommonMark with GitHub tables, strikethrough and task lists): headings, **bold**, *italic*, ~~struck~~ and `code`, links, bullet, numbered and task lists, block quotes, code blocks, pipe tables, and --- for a page break.",
            inputSchema: schema([
                "output_path": property("string", "The file to write, ending in .docx, .xml, .odt, .pdf, .html, .md, .txt or .rtf."),
                "markdown": property("string", "The content as Markdown."),
                "title": property("string", "The document title (metadata)."),
                "overwrite": property("boolean", "Replace the file if it exists."),
            ], required: ["output_path", "markdown"]),
            annotations: .init(readOnlyHint: false, openWorldHint: false)),
        Tool(
            name: "convert_document",
            description: "Converts a document between DOCX, Word XML (.xml), ODT, PDF, HTML, Markdown, RTF and plain text (and reads Word 97–2003 .doc), or writes it as XPS laid out as its PDF (from the document model, also for HTML); the formats come from the file extensions. HTML to PDF is laid out with CSS as a browser prints it (boxes, tables, floats, positioning, @page headers and footers, a tagged PDF); nothing is fetched, pictures come from data: URIs. Other conversions keep the content (text, formatting, tables, lists, pictures), not every layout detail.",
            inputSchema: schema([
                "input_path": property("string", "The file to read (.docx, .xml, .odt, .pdf, .html, .md, .rtf, .doc or .txt)."),
                "output_path": property("string", "The file to write (.docx, .xml, .odt, .pdf, .html, .md, .txt, .rtf or .xps)."),
                "overwrite": overwrite,
            ], required: ["input_path", "output_path"]),
            annotations: .init(readOnlyHint: false, openWorldHint: false)),
        Tool(
            name: "read_document",
            description: "Reads a DOCX, DOC, ODT, PDF, HTML, Markdown, RTF or text file and returns its content as Markdown-like text: headings, paragraphs, lists and tables.",
            inputSchema: schema([
                "path": property("string", "The file to read (.docx, .xml, .odt, .pdf, .html, .md, .rtf, .doc or .txt)."),
                "max_characters": property("integer", "The most characters to return (default 20000)."),
            ], required: ["path"]),
            annotations: .init(readOnlyHint: true, openWorldHint: false)),
        Tool(
            name: "fill_template",
            description: "Fills the {{Name}} placeholders of a DOCX or ODT template with text and writes the result in the same format; styles and layout of the template stay.",
            inputSchema: schema([
                "template_path": property("string", "The template (.docx or .odt) with placeholders such as {{CustomerName}}."),
                "output_path": property("string", "The file to write; same format as the template."),
                "values": .object([
                    "type": .string("object"),
                    "additionalProperties": .object(["type": .string("string")]),
                    "description": .string("Placeholder names (without braces) and their text; a name must not be blank or contain braces."),
                ]),
                "overwrite": overwrite,
            ], required: ["template_path", "output_path", "values"]),
            annotations: .init(readOnlyHint: false, openWorldHint: false)),
        Tool(
            name: "validate_file",
            description: "Checks a DOCX, XLSX, ODT/ODS or PDF file for what Word, Excel, LibreOffice or a PDF reader would reject: package structure, the ECMA-376 and ODF schemas, PDF cross-references, page tree, content and fonts. Returns each finding with its part and line.",
            inputSchema: schema(["path": property("string", "The file to check.")], required: ["path"]),
            annotations: .init(readOnlyHint: true, openWorldHint: false)),
        Tool(
            name: "read_workbook",
            description: "Reads a workbook (Excel .xlsx or LibreOffice .ods) and returns each sheet as tab-separated rows of the values as the spreadsheet shows them; formulas are shown as =FORMULA when the file has no calculated value.",
            inputSchema: schema([
                "path": property("string", "The workbook to read (.xlsx or .ods)."),
                "max_rows": property("integer", "The most rows to return per sheet (default 200)."),
                "max_characters": property("integer", "The most characters to return (default 20000)."),
            ], required: ["path"]),
            annotations: .init(readOnlyHint: true, openWorldHint: false)),
        Tool(
            name: "create_workbook",
            description: "Creates a workbook, Excel (.xlsx) or LibreOffice (.ods) by the file extension. Each sheet is a name and rows of cells; a cell that parses as a number (invariant culture, e.g. 12.5) becomes a number, one starting with = becomes a formula (calculated when the spreadsheet opens the file), anything else text. The first row can be a bold header.",
            inputSchema: schema([
                "output_path": property("string", "The file to write (.xlsx or .ods)."),
                "sheets": .object([
                    "type": .string("array"),
                    "description": .string("The sheets, in order."),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "name": property("string", "The sheet name: 1-31 characters, none of [ ] : * ? / \\."),
                            "rows": .object([
                                "type": .string("array"),
                                "description": .string("The rows, each a list of cell values as text."),
                                "items": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                            ]),
                        ]),
                        "required": .array([.string("name")]),
                    ]),
                ]),
                "header": property("boolean", "Make the first row of each sheet a bold, shaded header."),
                "overwrite": property("boolean", "Replace the file if it exists."),
            ], required: ["output_path", "sheets"]),
            annotations: .init(readOnlyHint: false, openWorldHint: false)),
        Tool(
            name: "merge_pdfs",
            description: "Merges the pages of several PDF files into one, in the given order.",
            inputSchema: schema([
                "input_paths": .object([
                    "type": .string("array"), "items": .object(["type": .string("string")]),
                    "description": .string("The PDF files to merge, in order."),
                ]),
                "output_path": property("string", "The PDF to write (.pdf)."),
                "overwrite": overwrite,
            ], required: ["input_paths", "output_path"]),
            annotations: .init(readOnlyHint: false, openWorldHint: false)),
        Tool(
            name: "extract_pdf_pages",
            description: "Writes chosen pages of a PDF into a new PDF, e.g. \"1-3,5\" (1-based, in the given order).",
            inputSchema: schema([
                "input_path": property("string", "The PDF to read."),
                "pages": property("string", "The pages, such as \"2\", \"1-3\" or \"1-3,7,5\"."),
                "output_path": property("string", "The PDF to write (.pdf)."),
                "overwrite": overwrite,
            ], required: ["input_path", "pages", "output_path"]),
            annotations: .init(readOnlyHint: false, openWorldHint: false)),
        Tool(
            name: "render_page",
            description: "Draws one page of a PDF, or of a DOCX, DOC, ODT, HTML (laid out with CSS), Markdown, RTF or text file laid out as Reglet writes it as PDF, as a PNG image with Reglet's own renderer: shapes, text (embedded fonts, and installed fonts for fonts a PDF does not embed), images, shadings, patterns, transparency, forms and annotations. JPEG 2000 and JBIG2 images are not drawn yet; the result lists what was left out.",
            inputSchema: schema([
                "input_path": property("string", "The file to read (.pdf, .docx, .xml, .odt, .html, .md, .rtf, .doc or .txt)."),
                "output_path": property("string", "The PNG to write (.png)."),
                "page": property("integer", "The page, counted from 1."),
                "resolution": property("number", "Pixels an inch, 1 to 600 (96 shows the page as a screen does at 100 %)."),
                "overwrite": overwrite,
            ], required: ["input_path", "output_path"]),
            annotations: .init(readOnlyHint: false, openWorldHint: false)),
    ]

    /// Runs a tool call; a `ToolError` becomes a result the agent reads (`isError`).
    public static func call(_ name: String, _ arguments: [String: Value]?, _ tools: DocumentTools) -> CallTool.Result {
        do {
            return .init(content: [.text(text: try run(name, arguments ?? [:], tools), annotations: nil, _meta: nil)], isError: false)
        } catch {
            return .init(content: [.text(text: String(describing: error), annotations: nil, _meta: nil)], isError: true)
        }
    }

    static func run(_ name: String, _ arguments: [String: Value], _ tools: DocumentTools) throws -> String {
        func string(_ key: String) throws -> String {
            guard let value = arguments[key]?.stringValue else { throw ToolError("The argument '\(key)' (text) is required.") }
            return value
        }
        func optionalString(_ key: String) -> String? { arguments[key]?.stringValue }
        func bool(_ key: String) -> Bool { arguments[key]?.boolValue ?? false }
        func int(_ key: String) -> Int? { arguments[key]?.intValue ?? arguments[key]?.doubleValue.flatMap { $0.isFinite ? Int(exactly: $0.rounded()) : nil } }
        switch name {
        case "create_document":
            return try tools.createDocument(outputPath: try string("output_path"), markdown: try string("markdown"), title: optionalString("title"), overwrite: bool("overwrite"))
        case "convert_document":
            return try tools.convertDocument(inputPath: try string("input_path"), outputPath: try string("output_path"), overwrite: bool("overwrite"))
        case "read_document":
            return try tools.readDocument(path: try string("path"), maxCharacters: int("max_characters"))
        case "fill_template":
            guard let object = arguments["values"]?.objectValue else { throw ToolError("The argument 'values' (an object of texts) is required.") }
            var values: [String: String] = [:]
            for (key, value) in object {
                guard let text = value.stringValue else { throw ToolError("The value of '\(key)' must be text.") }
                values[key] = text
            }
            return try tools.fillTemplate(templatePath: try string("template_path"), outputPath: try string("output_path"), values: values, overwrite: bool("overwrite"))
        case "validate_file":
            return try tools.validateFile(path: try string("path"))
        case "read_workbook":
            return try tools.readWorkbook(path: try string("path"), maxRows: int("max_rows"), maxCharacters: int("max_characters"))
        case "create_workbook":
            guard let list = arguments["sheets"]?.arrayValue else { throw ToolError("The argument 'sheets' (a list) is required.") }
            let sheets = try list.map { item -> DocumentTools.SheetInput in
                guard let object = item.objectValue else { throw ToolError("A sheet is an object with name and rows.") }
                let rows = (object["rows"]?.arrayValue ?? []).map { row in
                    (row.arrayValue ?? []).map { cell in cell.stringValue ?? cell.doubleValue.map { String($0) } ?? cell.intValue.map { String($0) } ?? "" }
                }
                return DocumentTools.SheetInput(name: object["name"]?.stringValue ?? "", rows: rows)
            }
            return try tools.createWorkbook(outputPath: try string("output_path"), sheets: sheets, header: arguments["header"]?.boolValue ?? true, overwrite: bool("overwrite"))
        case "merge_pdfs":
            guard let list = arguments["input_paths"]?.arrayValue else { throw ToolError("The argument 'input_paths' (a list) is required.") }
            return try tools.mergePdfs(inputPaths: list.compactMap(\.stringValue), outputPath: try string("output_path"), overwrite: bool("overwrite"))
        case "extract_pdf_pages":
            return try tools.extractPdfPages(inputPath: try string("input_path"), pages: try string("pages"), outputPath: try string("output_path"), overwrite: bool("overwrite"))
        case "render_page":
            let resolution = arguments["resolution"]?.doubleValue ?? arguments["resolution"]?.intValue.map(Double.init) ?? 96
            return try tools.renderPage(
                inputPath: try string("input_path"), outputPath: try string("output_path"), page: int("page") ?? 1, resolution: resolution, overwrite: bool("overwrite"))
        default:
            throw ToolError("Unknown tool '\(name)'.")
        }
    }
}
