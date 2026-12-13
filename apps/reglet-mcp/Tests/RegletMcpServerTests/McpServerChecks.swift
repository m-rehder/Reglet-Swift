import Foundation
import XCTest
import RegletCore
import RegletPdf
import RegletXlsx
@testable import RegletMcpServer

/// Checks of the Reglet MCP server (ADR-0045; port of the .NET `Reglet.Mcp.Tests`): the tools in-process,
/// the path policy, and one session over stdio.
final class McpServerChecks: XCTestCase {
    private var root = ""
    private var outside = ""
    private var tools: DocumentTools!

    override func setUpWithError() throws {
        func folder(_ name: String) throws -> String {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + "-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url.path
        }
        root = try folder("reglet-mcp")
        outside = try folder("reglet-mcp-outside")
        tools = DocumentTools(paths: try PathPolicy([root]))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
        try? FileManager.default.removeItem(atPath: outside)
    }

    private func file(_ name: String) -> String { root + "/" + name }

    private func assertToolError(_ expected: String, _ message: String, _ action: () throws -> Any) {
        XCTAssertThrowsError(try action(), message) { error in
            XCTAssertTrue(error is ToolError, "\(message): \(error)")
            if !expected.isEmpty { XCTAssertTrue(String(describing: error).contains(expected), "\(message): \(error)") }
        }
    }

    static let markdown = "# Status\n\nAll **good**, *on time* and `ok`.\n\n- one\n- two\n\n1. first\n2. second\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n---\n\nNext page."

    func testToolsCreateReadConvertFillAndValidate() throws {
        // Markdown in, every format out; the text comes back with its structure from DOCX and ODT.
        for ext in ["docx", "xml", "odt", "pdf", "html", "md", "txt"] {
            let result = try tools.createDocument(outputPath: "report.\(ext)", markdown: Self.markdown, title: "Report", overwrite: false)
            XCTAssertTrue(result.hasPrefix("Wrote ") && FileManager.default.fileExists(atPath: file("report.\(ext)")), "\(ext): \(result)")
        }
        for ext in ["docx", "odt", "xml"] {
            let text = try tools.readDocument(path: "report.\(ext)", maxCharacters: nil)
            for expected in ["# Status", "All good, on time and ok.", "- one", "| A | B |", "| 1 | 2 |", "Next page."] {
                XCTAssertTrue(text.contains(expected), "\(ext) keeps '\(expected)':\n\(text)")
            }
            // The validator reads packages, not Flat OPC (convert it with DocxFlatOpc.toDocx first).
            if ext != "xml" {
                let report = try tools.validateFile(path: "report.\(ext)")
                XCTAssertTrue(report.contains(": valid,"), "created \(ext) is valid: \(report)")
            }
        }
        XCTAssertTrue(try tools.readDocument(path: "report.docx", maxCharacters: 100).contains("[… cut at 100"), "long text is cut with a note")
        XCTAssertTrue(try tools.convertDocument(inputPath: "report.docx", outputPath: "converted.odt", overwrite: false).hasPrefix("Wrote "))
        XCTAssertTrue(try tools.convertDocument(inputPath: "report.docx", outputPath: "converted.xps", overwrite: false).hasPrefix("Wrote "), "convert_document DOCX → XPS")

        // HTML to PDF and its rendering go through the CSS layout: the page size of @page, a header from a margin box.
        try ("<html lang='en'><head><style>@page { size: 200pt 200pt; margin: 20pt; @top-center { content: 'Page ' counter(page) } } "
            + ".box { float: right; width: 50pt; height: 50pt; background: #c00 }</style></head><body><div class='box'></div><p>Hello CSS</p><img src='file:///etc/hosts'></body></html>")
            .write(toFile: file("css.html"), atomically: true, encoding: .utf8)
        let css = try tools.convertDocument(inputPath: "css.html", outputPath: "css.pdf", overwrite: false)
        let cssPdf = [UInt8](try Data(contentsOf: URL(fileURLWithPath: file("css.pdf"))))
        XCTAssertTrue(try css.contains("laid out with CSS") && PdfDocumentReader.readPageTexts(cssPdf).joined(separator: " ").contains("Page 1")
            && css.contains("layout: HTML to PDF: an image that is not a data: URI is not loaded."), "convert_document HTML → PDF with the CSS layout: \(css)")
        let cssPage = try tools.renderPage(inputPath: "css.html", outputPath: "css.png", page: 1, resolution: 72, overwrite: false)
        XCTAssertTrue(cssPage.contains("200 × 200 pixels"), "render_page draws HTML with the CSS layout: \(cssPage)")
        XCTAssertTrue(try tools.convertDocument(inputPath: "css.html", outputPath: "css.docx", overwrite: false).hasPrefix("Wrote "), "HTML to DOCX still reads into the model")

        _ = try tools.createDocument(outputPath: "template.docx", markdown: "Dear {{Name}},\n\nyour order {{Order}} ships today.", title: nil, overwrite: false)
        _ = try tools.fillTemplate(templatePath: "template.docx", outputPath: "letter.docx", values: ["Name": "Ms Jansen", "Order": "A-1001"], overwrite: false)
        let letter = try tools.readDocument(path: "letter.docx", maxCharacters: nil)
        XCTAssertTrue(letter.contains("Dear Ms Jansen,") && letter.contains("A-1001"), letter)
        assertToolError("same format", "fill_template keeps the template's format") {
            try tools.fillTemplate(templatePath: "template.docx", outputPath: "letter.pdf", values: ["Name": "x"], overwrite: false)
        }
    }

    func testWorkbooksAndPdfPages() throws {
        _ = try tools.createWorkbook(outputPath: "sums.xlsx", sheets: [.init(name: "Items", rows: [
            ["Item", "Qty", "Price", "Total"], ["Arm", "4", "89.9", "=B2*C2"], ["Note", "n/a", "", ""],
        ])], header: true, overwrite: false)
        let sheet = try tools.readWorkbook(path: "sums.xlsx", maxRows: nil)
        XCTAssertTrue(sheet.contains("## Items") && sheet.contains("2\tArm\t4\t89.9\t=B2*C2") && sheet.contains("3\tNote\tn/a"), sheet)
        let sums = try tools.validateFile(path: "sums.xlsx")
        XCTAssertTrue(sums.contains("XLSX: valid"), sums)
        assertToolError("not a valid sheet name", "a sheet name Excel refuses") {
            try tools.createWorkbook(outputPath: "bad.xlsx", sheets: [.init(name: "a/b", rows: [])], header: true, overwrite: false)
        }
        assertToolError(".xlsx or .ods", "create_workbook writes .xlsx or .ods only") {
            try tools.createWorkbook(outputPath: "bad.docx", sheets: [.init(name: "S", rows: [])], header: true, overwrite: false)
        }
        _ = try tools.createWorkbook(outputPath: "sums.ods", sheets: [.init(name: "Items", rows: [
            ["Item", "Qty", "Price", "Total"], ["Arm", "4", "89.9", "=B2*C2"], ["Note", "n/a", "", ""],
        ])], header: true, overwrite: false)
        XCTAssertEqual(try tools.readWorkbook(path: "sums.ods", maxRows: nil), sheet, "an ODS workbook reads the same as its XLSX twin")
        let odsSums = try tools.validateFile(path: "sums.ods")
        XCTAssertTrue(odsSums.contains("ODS: valid"), odsSums)

        // Long cells: read_workbook returns at most max_characters and says that it cut.
        _ = try tools.createWorkbook(outputPath: "long.xlsx", sheets: [.init(name: "Long", rows: Array(repeating: Array(repeating: String(repeating: "A", count: 2000), count: 5), count: 30))],
                                     header: true, overwrite: false)
        let longSheet = try tools.readWorkbook(path: "long.xlsx", maxRows: nil)
        XCTAssertTrue(longSheet.utf16.count < 20_100 && longSheet.hasSuffix("[… cut at 20000 characters]"), "read_workbook cuts long sheets with a note (\(longSheet.utf16.count) characters)")
        XCTAssertTrue(try tools.readWorkbook(path: "long.xlsx", maxRows: nil, maxCharacters: 100).hasSuffix("[… cut at 100 characters]"), "read_workbook takes max_characters")

        _ = try tools.createDocument(outputPath: "report.pdf", markdown: Self.markdown, title: nil, overwrite: false)
        assertToolError("must end in .pdf", "merge_pdfs writes .pdf only") { try tools.mergePdfs(inputPaths: ["report.pdf"], outputPath: "hook.sh", overwrite: false) }
        assertToolError("must end in .pdf", "extract_pdf_pages writes a named .pdf only") { try tools.extractPdfPages(inputPath: "report.pdf", pages: "1", outputPath: ".pdf", overwrite: false) }
        assertToolError("must end in .png", "render_page writes .png only") { try tools.renderPage(inputPath: "report.pdf", outputPath: ".gitignore", page: 1, resolution: 50, overwrite: true) }
        _ = try tools.mergePdfs(inputPaths: ["report.pdf", "report.pdf"], outputPath: "both.pdf", overwrite: false)
        let pages = try PdfDocumentReader.readPageTexts(Array(try Data(contentsOf: URL(fileURLWithPath: file("both.pdf"))))).count
        _ = try tools.extractPdfPages(inputPath: "both.pdf", pages: "2-\(pages)", outputPath: "rest.pdf", overwrite: false)
        XCTAssertEqual(try PdfDocumentReader.readPageTexts(Array(try Data(contentsOf: URL(fileURLWithPath: file("rest.pdf"))))).count, pages - 1)
        let rendered = try tools.renderPage(inputPath: "report.pdf", outputPath: "page.png", page: 1, resolution: 50, overwrite: false)
        let png = [UInt8](try Data(contentsOf: URL(fileURLWithPath: file("page.png"))))
        XCTAssertTrue(rendered.hasPrefix("Wrote ") && Array(png[1...3]) == Array("PNG".utf8), "render_page writes a PNG: \(rendered)")
        _ = try tools.createDocument(outputPath: "report.docx", markdown: Self.markdown, title: nil, overwrite: false)
        let docxPage = try tools.renderPage(inputPath: "report.docx", outputPath: "docx.png", page: 1, resolution: 50, overwrite: false)
        let docxPng = [UInt8](try Data(contentsOf: URL(fileURLWithPath: file("docx.png"))))
        XCTAssertTrue(docxPage.hasPrefix("Wrote ") && Array(docxPng[1...3]) == Array("PNG".utf8), "render_page draws a DOCX page: \(docxPage)")
        assertToolError("page number", "render_page refuses a DOCX page beyond the last") {
            try tools.renderPage(inputPath: "report.docx", outputPath: "other.png", page: 99, resolution: 96, overwrite: false)
        }
        assertToolError("exists", "render_page does not overwrite silently") {
            try tools.renderPage(inputPath: "report.pdf", outputPath: "page.png", page: 1, resolution: 96, overwrite: false)
        }
        assertToolError("page number", "render_page refuses a page beyond the last") {
            try tools.renderPage(inputPath: "report.pdf", outputPath: "other.png", page: 99, resolution: 96, overwrite: false)
        }
        assertToolError("resolution", "render_page refuses a resolution out of range") {
            try tools.renderPage(inputPath: "report.pdf", outputPath: "other.png", page: 1, resolution: 5000, overwrite: false)
        }
        XCTAssertEqual(try DocumentTools.pageList("1-3,7,5"), [1, 2, 3, 7, 5], "page lists keep their order")
        for bad in ["0", "3-1", "x", "1-20000", ""] {
            assertToolError(bad.isEmpty ? "No pages" : "not a page", "'\(bad)' is not a page list") { try DocumentTools.pageList(bad) }
        }

        // Audit 2026-11-24: a failed overwrite keeps the old file and leaves no temporary file.
        let before = try Data(contentsOf: URL(fileURLWithPath: file("rest.pdf")))
        assertToolError("", "extracting a page that does not exist fails") {
            try tools.extractPdfPages(inputPath: "both.pdf", pages: "900", outputPath: "rest.pdf", overwrite: true)
        }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: file("rest.pdf"))), before, "a failed overwrite leaves the old file")
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root).contains { $0.hasSuffix(".tmp") }, "no temporary file is left")

        for (value, isNumber) in [("01234", false), ("+4930123", false), ("-012", false), ("0", true), ("0.5", true), ("-0.5", true),
                                  ("1e3", true), (" 5 ", true), ("12,5", false), ("NaN", false), ("inf", false), ("0x1p3", false)] {
            XCTAssertEqual(DocumentTools.number(value) != nil, isNumber, "'\(value)'")
        }
        _ = try tools.createWorkbook(outputPath: "codes.xlsx", sheets: [.init(name: "S", rows: [["Postcode", "Phone"], ["01067", "+49 351 1234"]])],
                                     header: true, overwrite: false)
        XCTAssertTrue(try tools.readWorkbook(path: "codes.xlsx", maxRows: nil).contains("2\t01067\t+49 351 1234"), "codes stay text")
        let wide = Workbook()
        try wide.addWorksheet("W").cell(row: 1, column: 500).setValue(.text("far"))
        try XlsxWorkbookWriter.write(wide, toFile: file("wide.xlsx"))
        let wideText = try tools.readWorkbook(path: "wide.xlsx", maxRows: nil)
        XCTAssertTrue(wideText.contains("[columns after 200 are not shown]") && wideText.count < 2000, "a far-right column is cut, not padded out")
    }

    func testPathPolicy() throws {
        // Nothing outside the roots, also not through .. or a symbolic link; no silent overwrite.
        try Data("secret".utf8).write(to: URL(fileURLWithPath: outside + "/secret.docx"))
        assertToolError("outside", "an absolute path outside the root") { try tools.readDocument(path: outside + "/secret.docx", maxCharacters: nil) }
        let outsideName = (outside as NSString).lastPathComponent
        assertToolError("outside", "a relative path out of the root") { try tools.readDocument(path: "../\(outsideName)/secret.docx", maxCharacters: nil) }
        try FileManager.default.createSymbolicLink(atPath: file("link"), withDestinationPath: outside)
        try FileManager.default.createSymbolicLink(atPath: file("file-link.docx"), withDestinationPath: outside + "/secret.docx")
        assertToolError("outside", "a directory link out of the root") { try tools.readDocument(path: "link/secret.docx", maxCharacters: nil) }
        assertToolError("outside", "writing through a link out of the root") {
            try tools.createDocument(outputPath: "link/new.docx", markdown: "x", title: nil, overwrite: false)
        }
        assertToolError("outside", "a file link out of the root") { try tools.readDocument(path: "file-link.docx", maxCharacters: nil) }
        // A dangling link out of the root: writing to it would create the target outside.
        try FileManager.default.createSymbolicLink(atPath: file("dangling.docx"), withDestinationPath: outside + "/created-through-link.docx")
        assertToolError("outside", "a dangling link out of the root") {
            try tools.createDocument(outputPath: "dangling.docx", markdown: "x", title: nil, overwrite: true)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside + "/created-through-link.docx"), "nothing was written outside the root")
        // A chain of links that ends outside, and a link inside the root that is fine.
        try FileManager.default.createSymbolicLink(atPath: file("chain"), withDestinationPath: file("link"))
        assertToolError("outside", "a chain of links out of the root") { try tools.readDocument(path: "chain/secret.docx", maxCharacters: nil) }
        // A path deeper than 64 levels behind the link: every part of it is resolved, so the link still counts.
        let deep = Array(repeating: "d", count: 70).joined(separator: "/")
        try FileManager.default.createDirectory(atPath: outside + "/" + deep, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: outside + "/secret.docx", toPath: outside + "/" + deep + "/secret.docx")
        assertToolError("outside", "a deep path through a link out of the root") {
            try tools.readDocument(path: "link/" + deep + "/secret.docx", maxCharacters: nil)
        }
        // Audit 2026-11-28 (Java/.NET): a link whose target runs through another link out of the root, for reading and
        // writing; a long chain of links that ends outside; a loop of links.
        try FileManager.default.createDirectory(atPath: file("folder"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: file("folder/out"), withDestinationPath: "../../" + outsideName)
        try FileManager.default.createSymbolicLink(atPath: file("relchain.docx"), withDestinationPath: "folder/out/secret.docx")
        try FileManager.default.createSymbolicLink(atPath: file("relchain-new.docx"), withDestinationPath: "folder/out/chained.docx")
        assertToolError("outside", "a link chain out of the root, reading") { try tools.readDocument(path: "relchain.docx", maxCharacters: nil) }
        assertToolError("outside", "a link chain out of the root, writing") {
            try tools.createDocument(outputPath: "relchain-new.docx", markdown: "x", title: nil, overwrite: true)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside + "/chained.docx"), "nothing was written outside through a link chain")
        try FileManager.default.createSymbolicLink(atPath: file("long0"), withDestinationPath: outside)
        for index in 1...80 {
            try FileManager.default.createSymbolicLink(atPath: file("long\(index)"), withDestinationPath: "long\(index - 1)")
        }
        assertToolError("", "a chain of 80 links out of the root") { try tools.readDocument(path: "long80/secret.docx", maxCharacters: nil) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside + "/long.docx"))
        try FileManager.default.createSymbolicLink(atPath: file("long-new"), withDestinationPath: "long80")
        assertToolError("", "writing through a chain of 80 links") {
            try tools.createDocument(outputPath: "long-new/long.docx", markdown: "x", title: nil, overwrite: true)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside + "/long.docx"), "nothing was written outside through a long chain")
        try FileManager.default.createSymbolicLink(atPath: file("loop-a.docx"), withDestinationPath: "loop-b.docx")
        try FileManager.default.createSymbolicLink(atPath: file("loop-b.docx"), withDestinationPath: "loop-a.docx")
        assertToolError("symbolic links", "a loop of links") { try tools.createDocument(outputPath: "loop-a.docx", markdown: "x", title: nil, overwrite: true) }

        _ = try tools.createDocument(outputPath: "inside.docx", markdown: "x", title: nil, overwrite: false)
        try FileManager.default.createSymbolicLink(atPath: file("alias.docx"), withDestinationPath: file("inside.docx"))
        XCTAssertNoThrow(try tools.readDocument(path: "alias.docx", maxCharacters: nil), "a link that stays inside the root is fine")

        _ = try tools.createDocument(outputPath: "report.docx", markdown: "x", title: nil, overwrite: false)
        assertToolError("overwrite", "an existing file is not replaced without overwrite") {
            try tools.createDocument(outputPath: "report.docx", markdown: "x", title: nil, overwrite: false)
        }
        XCTAssertTrue(try tools.createDocument(outputPath: "report.docx", markdown: "x", title: nil, overwrite: true).hasPrefix("Wrote "))
        assertToolError("does not exist", "a missing file") { try tools.readDocument(path: "missing.docx", maxCharacters: nil) }
        assertToolError("", "a path with a NUL byte") { try tools.readDocument(path: "a\0b.docx", maxCharacters: nil) }
        try Data([1, 2, 3]).write(to: URL(fileURLWithPath: file("broken.docx")))
        assertToolError("", "a broken file is a tool error, not a crash") { try tools.readDocument(path: "broken.docx", maxCharacters: nil) }
        XCTAssertTrue(try tools.validateFile(path: "broken.docx").contains("not valid"))
        XCTAssertThrowsError(try PathPolicy([root + "/no-such-folder"]), "a missing root is refused at start")
    }

    /// One session over stdio, as a client runs the server.
    func testStdioSession() throws {
        _ = try tools.createDocument(outputPath: "letter.docx", markdown: "Dear Ms Jansen,", title: nil, overwrite: false)
        #if os(macOS)
        let folder = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()  // .build/debug/<x>.xctest
        #else
        // Linux has no .xctest bundle: the tests run as `<x>-test-runner` in .build/debug itself.
        let folder = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        #endif
        let executable = folder.appendingPathComponent("reglet-mcp")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw XCTSkip("the reglet-mcp executable is not built next to the tests") }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--root", root]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }

        var buffer = Data()
        var id = 0
        func send(_ method: String, _ parameters: Any?) throws -> [String: Any] {
            id += 1
            var request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
            if let parameters { request["params"] = parameters }
            input.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: request) + Data("\n".utf8))
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<newline]
                    buffer.removeSubrange(buffer.startIndex...newline)
                    if let response = try? JSONSerialization.jsonObject(with: line) as? [String: Any], response["id"] as? Int == id {
                        return response
                    }
                }
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
            }
            throw ToolError("the server closed the connection or did not answer \(method)")
        }

        let initialized = try send("initialize", ["protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "tests", "version": "1"]])
        XCTAssertEqual(((initialized["result"] as? [String: Any])?["serverInfo"] as? [String: Any])?["name"] as? String, "reglet")
        input.fileHandleForWriting.write(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8 + [0x0A]))
        let list = try send("tools/list", nil)
        let names = (((list["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(names), ["create_document", "convert_document", "read_document", "fill_template", "validate_file", "read_workbook",
                                    "create_workbook", "merge_pdfs", "extract_pdf_pages", "render_page"])
        let call = try send("tools/call", ["name": "read_document", "arguments": ["path": "letter.docx"]])
        let content = ((call["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
        XCTAssertTrue(content?.contains("Ms Jansen") == true, "\(call)")
        let refused = try send("tools/call", ["name": "read_document", "arguments": ["path": "/etc/hosts"]])
        XCTAssertEqual((refused["result"] as? [String: Any])?["isError"] as? Bool, true, "a path outside the root is a tool error over stdio")

        input.fileHandleForWriting.closeFile()
        let ended = Date().addingTimeInterval(10)
        while process.isRunning && Date() < ended { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertFalse(process.isRunning, "the server ends when stdin closes")
    }
}
