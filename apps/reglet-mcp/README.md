# reglet-mcp

The Reglet MCP server ([ADR-0045](https://github.com/m-rehder/Reglet/blob/main/docs/decisions/ADR-0045-mcp-server.md))
in Swift: nine tools that create, convert, read, fill and validate DOCX, ODT, PDF, HTML, XLSX and ODS files and merge
or split PDFs, over stdio. Requires macOS 13+ or Linux.

```
cd apps/reglet-mcp
swift build -c release
.build/release/reglet-mcp --root ~/Documents/Reports
```

Tools read and write files only inside the `--root` directories (default: the working directory); neither
`..` nor a symbolic link leads out, also not a link whose target does not exist yet. An existing file is
replaced only with `overwrite: true`, and always through a temporary file, so a failed write keeps it.

| Tool | |
|---|---|
| `create_document` | Markdown (CommonMark with GitHub tables) → DOCX, ODT, PDF, HTML, Markdown, text or RTF |
| `convert_document` | between DOCX, Word XML (`.xml`), ODT, PDF, HTML, Markdown, RTF and plain text; HTML to PDF laid out with CSS as a browser prints it |
| `read_document` | a document as Markdown-like text |
| `fill_template` | `{{Name}}` placeholders of a DOCX or ODT template |
| `validate_file` | DOCX, XLSX, ODT/ODS or PDF against the standards |
| `read_workbook` / `create_workbook` | XLSX or ODS as tab-separated rows; codes such as `01067` stay text |
| `merge_pdfs` / `extract_pdf_pages` | PDF pages |
| `render_page` | a page of a PDF, DOCX, ODT, HTML (laid out with CSS), Markdown, RTF or text file as a PNG image (shapes, text, images, shadings, patterns and transparency) |

A client configuration (for example Claude Desktop):

```json
{ "mcpServers": { "reglet": { "command": "/path/to/reglet-mcp", "args": ["--root", "/path/to/files"] } } }
```

This package depends on the official [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk) and
its dependencies (Apple's swift-log, swift-nio, swift-system and others); the Reglet library package
(`../..`) stays free of dependencies.
