import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletMarkdown

/// Markdown and plain text (ADR-0053), port of the .NET `MarkdownChecks`: the CommonMark spec examples, GFM extensions,
/// reading, writing, round trip, plain text, hostile and damaged input.
final class MarkdownChecks: XCTestCase {
    private static let sample = """
        # Release *notes*

        Intro with **bold**, *italic*, ~~gone~~, `code`, a [link](https://example.com "T") and www.example.org.
        Second line with a hard break\\
        after it, and 5 * 3 = 15.

        > A quote
        > over two lines.

        1. first
        2. second
           - nested a
           - nested b
        3. third

        - [ ] open task
        - [x] done task

        ```csharp
        var x = 1; // **not bold**
        ```

        | Left | Center | Right |
        |:-----|:------:|------:|
        | a \\| b | `c` | **d** |

        ---

        After the page break.
        """

    private func read(_ markdown: String) throws -> ReadResult { try MarkdownDocumentReader.read(Array(markdown.utf8)) }

    private func blocks(_ markdown: String) throws -> [Block] { try read(markdown).document.sections[0].blocks }

    private func text(_ inlines: [Inline]) -> String {
        inlines.map { inline -> String in
            if let run = inline as? TextRun { return run.text }
            if let link = inline as? Hyperlink { return text(link.inlines) }
            return ""
        }.joined()
    }

    private func write(_ document: PortableDocument, _ options: MarkdownWriteOptions = .default) throws -> String {
        var output: [UInt8] = []
        try MarkdownDocumentWriter.write(document, to: &output, options: options)
        return String(decoding: output, as: UTF8.self)
    }

    private func document(_ blocks: [Block]) throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), Section(blocks: blocks))
    }

    /// Example 25 names character references that only HTML5 knows (&HilbertSpace;, &ngE;…); like .NET's
    /// `WebUtility.HtmlDecode` the reader decodes the HTML 4 set, so they stay as written (ADR-0053).
    private static let knownDifferences: Set<Int> = [25]

    func testPassesCommonMarkSpec() throws {
        let url = Bundle.module.url(forResource: "spec-0.31.2", withExtension: "json", subdirectory: "fixtures/commonmark")
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/commonmark/spec-0.31.2.json")
        let examples = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        var failures: [String] = []
        for example in examples {
            let number = example["example"] as! Int
            let markdown = example["markdown"] as! String
            let expected = example["html"] as! String
            let actual = (try? MarkdownDocumentReader.toHtml(markdown)) ?? "EXCEPTION"
            if actual != expected && !Self.knownDifferences.contains(number) {
                failures.append("example \(number) (\(example["section"] as! String)):\n  markdown: \(markdown.debugDescription)\n  expected: \(expected.debugDescription)\n  actual:   \(actual.debugDescription)")
            }
        }
        XCTAssertEqual(examples.count, 652)
        XCTAssertTrue(failures.isEmpty, "\(failures.count) of \(examples.count) CommonMark examples differ:\n" + failures.prefix(5).joined(separator: "\n"))
    }

    func testReadsGfmExtensions() throws {
        // Tables: alignment, an escaped pipe (also in code), missing and surplus cells; header and delimiter cells must match.
        let table = try MarkdownDocumentReader.toHtml("| a | b |\n|:-|-:|\n| `x\\|y` |\n| 1 | 2 | 3 |\n")
        XCTAssertTrue(table.contains("<th style=\"text-align:left\">a</th>"), table)
        XCTAssertTrue(table.contains("<td style=\"text-align:left\"><code>x|y</code></td>\n<td style=\"text-align:right\"></td>"), table)
        XCTAssertFalse(table.contains("3"), table)
        XCTAssertFalse(try MarkdownDocumentReader.toHtml("| a | b |\n| - |\n").contains("<table>"))
        XCTAssertTrue(try MarkdownDocumentReader.toHtml("Intro\n| a |\n| - |\n| 1 |\n> next\n").contains("<p>Intro</p>\n<table>"))

        // Strikethrough with one or two tildes, not three.
        XCTAssertEqual(try MarkdownDocumentReader.toHtml("~~a~~ ~b~ ~~~c~~~\n"), "<p><del>a</del> <del>b</del> ~~~c~~~</p>\n")

        // Extended autolinks with their trailing punctuation rules.
        let paragraph = try XCTUnwrap(try blocks("See www.commonmark.org/help, https://a.example/x_(y)). Mail foo.bar@example.com. Not http://x or a@b.\n").first as? Paragraph)
        XCTAssertEqual(paragraph.inlines.compactMap { ($0 as? Hyperlink)?.target },
                       ["http://www.commonmark.org/help", "https://a.example/x_(y)", "mailto:foo.bar@example.com"])

        // Task list items.
        let list = try XCTUnwrap(try blocks("- [ ] open\n- [X] done\n- [x]not a task\n").first as? ListBlock)
        XCTAssertEqual(list.items.map { text(($0.blocks[0] as! Paragraph).inlines) }, ["☐ open", "☑ done", "[x]not a task"])
    }

    func testReadsIntoTheModel() throws {
        let result = try read(Self.sample)
        let b = result.document.sections[0].blocks
        let heading = try XCTUnwrap(b[0] as? Heading)
        XCTAssertEqual(heading.level, .level1)
        XCTAssertEqual(text(heading.inlines), "Release notes")
        XCTAssertEqual(heading.style.styleName, "Heading1")

        let intro = try XCTUnwrap(b[1] as? Paragraph)
        let runs = intro.inlines.compactMap { $0 as? TextRun }
        XCTAssertTrue(runs.contains { $0.text == "bold" && $0.bold == true })
        XCTAssertTrue(runs.contains { $0.text == "italic" && $0.italic == true })
        XCTAssertTrue(runs.contains { $0.text == "gone" && ($0.strikethrough.map { $0 != .none } ?? false) })
        XCTAssertTrue(runs.contains { $0.text == "code" && $0.fontFamily == "Courier New" })
        XCTAssertEqual(intro.inlines.compactMap { ($0 as? Hyperlink)?.target }, ["https://example.com", "http://www.example.org"])
        XCTAssertTrue(text(intro.inlines).contains("hard break\nafter it"))
        XCTAssertTrue(text(intro.inlines).contains("www.example.org. Second line"))

        let quote = try XCTUnwrap(b[2] as? Paragraph)
        XCTAssertEqual(text(quote.inlines), "A quote over two lines.")
        XCTAssertGreaterThan(quote.style.leftIndent?.points ?? 0, 0)

        let numbered = try XCTUnwrap(b[3] as? ListBlock)
        XCTAssertEqual(numbered.items.count, 3)
        XCTAssertEqual((numbered.items[1].blocks[1] as? ListBlock)?.items.count, 2)
        XCTAssertEqual(result.document.numbering.first { $0.name == numbered.numberingName }?.levels[0].kind, .number)

        let code = try XCTUnwrap(b[5] as? Paragraph)
        XCTAssertEqual(text(code.inlines), "var x = 1; // **not bold**")
        XCTAssertTrue(code.inlines.compactMap { $0 as? TextRun }.allSatisfy { $0.fontFamily == "Courier New" })

        let table = try XCTUnwrap(b[6] as? TableBlock)
        XCTAssertEqual(table.rows.count, 2)
        XCTAssertTrue(table.rows[0].isHeader)
        XCTAssertEqual(table.rows[0].cells[1].alignment, .center)
        XCTAssertEqual(table.rows[1].cells[2].alignment, .right)
        XCTAssertEqual(text((table.rows[1].cells[0].blocks[0] as! Paragraph).inlines), "a | b")
        XCTAssertTrue(b[7] is PageBreak)
        XCTAssertEqual(text((b[8] as! Paragraph).inlines), "After the page break.")
        XCTAssertEqual(b.count, 9)
        XCTAssertTrue(result.warnings.isEmpty, result.warnings.map(\.message).joined(separator: "; "))
    }

    func testIsSafe() throws {
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
        let b = try blocks("[x](javascript:alert(1)) <script>alert(2)</script> <a href=\"vbscript:x\">y</a>\n\n<script>\nalert(3)\n</script>\n\n![p](data:image/png;base64,\(png))\n")
        let paragraphs = b.compactMap { $0 as? Paragraph }
        let all = paragraphs.map { text($0.inlines) }.joined()
        XCTAssertFalse(paragraphs.flatMap(\.inlines).contains { $0 is Hyperlink })
        XCTAssertFalse(all.contains("alert(2)"))
        XCTAssertFalse(all.contains("alert(3)"))
        XCTAssertEqual(b.filter { $0 is ImageBlock }.count, 1)
    }

    func testWritesAndRoundTrips() throws {
        // Markdown → model → Markdown is stable after the first pass, and the model survives the trip.
        let first = try read(Self.sample).document
        let markdown = try write(first)
        let second = try read(markdown)
        XCTAssertTrue(second.warnings.isEmpty, second.warnings.map(\.message).joined(separator: "; "))
        XCTAssertEqual(try write(second.document), markdown)
        XCTAssertEqual(shape(first), shape(second.document))
        for part in ["> A quote over two lines.", "- [x] done task", "| --- | :---: | ---: |", "```\nvar x = 1;", "\n---\n", "2. second\n   - nested a\n"] {
            XCTAssertTrue(markdown.contains(part), "missing \(part.debugDescription) in:\n\(markdown)")
        }

        // A document from the model: notes, images and what Markdown cannot hold.
        let png = [UInt8](Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!)
        let built = try PortableDocument(DocumentMetadata(), Section(
            blocks: [
                Paragraph(inlines: [TextRun(text: "See"), Footnote(Paragraph(TextRun(text: "the note"))), TextRun(text: " "),
                                    try TextRun(text: "bold.", bold: true), TextRun(text: "end")]),
                try ImageBlock(png, mediaType: .png, altText: "dot"),
                Paragraph(try TextRun(text: "p", bold: true, italic: true)),
            ],
            header: HeaderFooter(Paragraph(TextRun(text: "head")))))
        var output: [UInt8] = []
        let result = try MarkdownDocumentWriter.write(built, to: &output)
        let written = String(decoding: output, as: UTF8.self)
        for part in ["See[^1] <strong>bold.</strong>end", "[^1]: the note", "![dot](data:image/png;base64,", "***p***"] {
            XCTAssertTrue(written.contains(part), "missing \(part.debugDescription) in:\n\(written)")
        }
        XCTAssertTrue(result.warnings.contains { $0.message.contains("headers and footers") })
        XCTAssertTrue(try blocks(written).compactMap { $0 as? Paragraph }.contains { $0.inlines.contains { ($0 as? TextRun).map { $0.text == "bold." && $0.bold == true } ?? false } })
        XCTAssertFalse(try write(built, MarkdownWriteOptions(embedImages: false)).contains("data:"))
    }

    /// The block structure and texts of a document, for comparing round trips.
    private func shape(_ document: PortableDocument) -> String {
        var output = ""
        func walk(_ blocks: [Block], _ indent: String) {
            for block in blocks {
                output += indent + String(describing: type(of: block))
                switch block {
                case let paragraph as Paragraph:
                    output += ": " + text(paragraph.inlines) + paragraph.inlines.compactMap { $0 as? TextRun }
                        .map { ($0.bold == true ? "B" : "") + ($0.italic == true ? "I" : "") + ($0.fontFamily == nil ? "" : "M") }.joined()
                case let heading as Heading:
                    output += "\(heading.level.rawValue): " + text(heading.inlines)
                case let list as ListBlock:
                    output += "\n"
                    for item in list.items { walk(item.blocks, indent + "  ") }
                case let table as TableBlock:
                    output += "\n"
                    for row in table.rows {
                        for cell in row.cells { walk(cell.blocks, indent + (row.isHeader ? "  th " : "  td ") + "\(cell.alignment) ") }
                    }
                default:
                    break
                }
                output += "\n"
            }
        }
        walk(document.sections[0].blocks, "")
        return output
    }

    func testEscapesText() throws {
        // Text that looks like Markdown stays text through writing and reading.
        let lines = [
            "*not* _emphasis_ `code` [link](x) <b>tag</b> &copy; ~~no~~ \\ back",
            "# not a heading", "> not a quote", "- not a list", "1. not a list", "2) neither", "+ plus",
            "=== not a heading underline", "a|b", "    indented",
        ]
        for line in lines {
            let markdown = try write(try document([Paragraph(TextRun(text: line))]))
            let b = try blocks(markdown)
            let back = b.count == 1 ? (b[0] as? Paragraph).map { text($0.inlines) } ?? "?" : "(\(b.count) blocks)"
            XCTAssertEqual(back, String(line.drop(while: { $0 == " " })), "Escaping: \(line) → \(markdown)")
        }
        let breaks = try write(try document([Paragraph(TextRun(text: "one\n# two\nthree\n"))]))
        XCTAssertEqual(text((try blocks(breaks)[0] as! Paragraph).inlines), "one\n# two\nthree")
    }

    /// What the .NET phase audit found: each case reads, writes and reads again to the same document.
    func testKeepsAuditCases() throws {
        let cases = [
            "- a\n  - b\n  1. c\n",
            "- a\n  - b\n    - c\n    1. d\n",
            "- a\n- b\n+ c\n",
            "1. x\n2. y\n3) z\n",
            "Look\\![link](http://x.com)\n",
            "# Issue \\#\n",
            "a \\| b\\\n\\|-\\|-\\|\n",
            "| h |\n| - |\n| `a\\\\|b` |\n",
            "[x](http://x/?a=1&amp;amp;b=2)\n",
            "a `   ` b\n",
            "- \\[x\\] not a task\n",
            "| a<br>b |\n|---|\n| c |\n",
            "x<strong><del>a</del></strong>y\n",
            "see www.example.com and a.b@example.com now\n",
        ]
        for markdown in cases {
            let first = try read(markdown).document
            let written = try write(first)
            let second = try read(written).document
            XCTAssertEqual(shape(first), shape(second), "Audit case \(markdown.debugDescription) → \(written.debugDescription)")
        }
        let notTask = try XCTUnwrap(((try blocks("- \\[x\\] done\n")[0]) as? ListBlock)?.items[0].blocks[0] as? Paragraph)
        XCTAssertEqual(text(notTask.inlines), "[x] done", "Escaped brackets are not a task.")
        let plain = try TextDocumentReader.read(Array("see www.example.com and a.b@example.com now".utf8)).document
        let plainMarkdown = try write(plain)
        XCTAssertFalse(try blocks(plainMarkdown).compactMap { $0 as? Paragraph }.flatMap(\.inlines).contains { $0 is Hyperlink },
                       "Text that looks like a link stays text: \(plainMarkdown)")
        XCTAssertTrue(try blocks("Visit www.example.com.\n").compactMap { $0 as? Paragraph }.flatMap(\.inlines).contains { $0 is Hyperlink })
        XCTAssertEqual(try blocks("- a\n- b\n+ c\n").count, 2)
        XCTAssertEqual(try blocks(try write(try read("- a\n- b\n+ c\n").document)).count, 2)
        let link = try XCTUnwrap(try blocks(try write(try read("Look\\![link](http://x.com)\n").document)).first as? Paragraph)
        XCTAssertEqual(link.inlines.compactMap { ($0 as? Hyperlink)?.target }, ["http://x.com"])
        let target = try read("[x](http://x/?a=1&amp;amp;b=2)\n").document
        let back = try XCTUnwrap(try read(try write(target)).document.sections[0].blocks[0] as? Paragraph)
        XCTAssertEqual((back.inlines[0] as? Hyperlink)?.target, "http://x/?a=1&amp;b=2")

        // A page break inside a list item (a thematic break in it) is written by every writer.
        let nested = try read("- a\n\n  ---\n\n  b\n").document
        XCTAssertTrue((nested.sections[0].blocks[0] as! ListBlock).items[0].blocks.contains { $0 is PageBreak })
        for format in DocumentFormat.allCases where format != .doc {
            var output: [UInt8] = []
            try DocumentWriter.write(nested, to: &output, format: format)
            XCTAssertFalse(output.isEmpty, "\(format)")
        }

        // A wide header over many short rows would be filled up cell by cell: the cell limit stops it.
        let wide = "|" + String(repeating: "a|", count: 5000) + "\n|" + String(repeating: "-|", count: 5000) + "\n" + String(repeating: "x\n", count: 100_000)
        let start = Date()
        XCTAssertThrowsError(try read(wide))
        XCTAssertLessThan(Date().timeIntervalSince(start), 60)

        // Plain text beyond the text limit is rejected before it is split into lines.
        XCTAssertThrowsError(try TextDocumentReader.read([UInt8](repeating: 0, count: 12_000_000)))
    }

    func testReadsAndWritesPlainText() throws {
        let b = try TextDocumentReader.read(Array("first line\r\n\r\nthird\tline\u{0C}after break\nlast".utf8)).document.sections[0].blocks
        XCTAssertEqual(b.count, 6)
        XCTAssertEqual((b[1] as? Paragraph).map { text($0.inlines) }, "")
        XCTAssertTrue(b[3] is PageBreak)
        XCTAssertEqual((b[2] as? Paragraph).map { text($0.inlines) }, "third\tline")
        XCTAssertEqual((b[5] as? Paragraph).map { text($0.inlines) }, "last")

        // Character sets: UTF-16 with a byte order mark, Windows-1252 without one (reported).
        let utf16 = try TextDocumentReader.read([0xFF, 0xFE] + "Grüße".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        XCTAssertEqual((utf16.document.sections[0].blocks[0] as? Paragraph).map { text($0.inlines) }, "Grüße")
        XCTAssertTrue(utf16.warnings.isEmpty)
        let ansi = try TextDocumentReader.read([0x47, 0x72, 0xFC, 0xDF, 0x65, 0x20, 0x80])
        XCTAssertEqual((ansi.document.sections[0].blocks[0] as? Paragraph).map { text($0.inlines) }, "Grüße €")
        XCTAssertEqual(ansi.warnings.count, 1)

        // Writing: a line per paragraph, list markers, tab-separated cells, form feed.
        let document = try PortableDocumentBuilder().heading("Title").paragraph("Body").bulletList("a", "b").numberedList("one")
            .table { t in t.header("H1", "H2").row("x", "y") }.pageBreak().paragraph("End").build()
        var output: [UInt8] = []
        try TextDocumentWriter.write(document, to: &output)
        XCTAssertEqual(String(decoding: output, as: UTF8.self), "Title\nBody\n•\ta\n•\tb\n1.\tone\nH1\tH2\nx\ty\n\u{0C}End\n")
        let back = try TextDocumentReader.read(output).document.sections[0].blocks
        XCTAssertEqual(back.filter { $0 is PageBreak }.count, 1)
        XCTAssertEqual((back.last as? Paragraph).map { text($0.inlines) }, "End")
    }

    func testWorksThroughTheFacade() throws {
        XCTAssertEqual(try DocumentReader.formatFromPath("a.md"), .markdown)
        XCTAssertEqual(try DocumentReader.formatFromPath("b.MARKDOWN"), .markdown)
        XCTAssertEqual(try DocumentWriter.formatFromPath("c.txt"), .text)
        let document = try read(Self.sample).document
        for format in [DocumentFormat.markdown, .text] {
            var output: [UInt8] = []
            try DocumentWriter.write(document, to: &output, format: format)
            XCTAssertGreaterThan(try DocumentReader.read(output, format: format).document.sections[0].blocks.count, 5, "\(format)")
        }
        var output: [UInt8] = []
        XCTAssertThrowsError(try DocumentWriter.write(document, to: &output, format: .markdown, options: TextWriteOptions()))
    }

    func testConvertsToOtherFormats() throws {
        let document = try read(Self.sample).document
        for format in [DocumentFormat.docx, .odt, .pdf, .html] {
            var output: [UInt8] = []
            try DocumentWriter.write(document, to: &output, format: format)
            let back = try DocumentReader.read(output, format: format).document.sections[0].blocks
            if format != .pdf {
                XCTAssertTrue(back.contains { ($0 as? Heading).map { text($0.inlines) == "Release notes" } ?? false }, "\(format) keeps the heading")
                XCTAssertTrue(back.contains { $0 is TableBlock }, "\(format) keeps the table")
            }
        }

        // An HTML heading also stays a heading in DOCX.
        let html = try DocumentReader.read(Array("<h2>Title</h2>".utf8), format: .html).document
        var docx: [UInt8] = []
        try DocumentWriter.write(html, to: &docx, format: .docx)
        XCTAssertEqual((try DocumentReader.read(docx, format: .docx).document.sections[0].blocks[0] as? Heading)?.level, .level2)
    }

    /// The cases of the audit of 2026-12-09 (in .NET): limits of the reader and text the writer changed in a round trip.
    func testKeepsSecondAuditCases() throws {
        // The cell limit counted one table: many tables of an allowed size took gigabytes.
        let table = "|" + String(repeating: "a|", count: 1000) + "\n|" + String(repeating: "-|", count: 1000) + "\n" + String(repeating: "x\n", count: 98) + "\n"
        XCTAssertThrowsError(try read(String(repeating: table, count: 12))) { error in
            XCTAssertTrue(String(describing: error).contains("tables have too many cells"), "many wide tables are refused by the cell limit: \(error)")
        }

        // Partly used delimiter runs keep the markers that are left.
        let runs = try XCTUnwrap(try blocks("***a* b** *c")[0] as? Paragraph).inlines.compactMap { $0 as? TextRun }
            .map { $0.text + ($0.bold == true ? "B" : "") + ($0.italic == true ? "I" : "") }
        XCTAssertEqual(runs.joined(separator: "|"), "aBI| bB| *c")
        XCTAssertEqual(text(try XCTUnwrap(try blocks("*a __b_ c*")[0] as? Paragraph).inlines), "a _b c")

        // A lone carriage return ends a line: the text after it became a heading and a list.
        let crDocument = try document([Paragraph(TextRun(text: "a\r# b\r- c")), Heading(.level2, TextRun(text: "d\r\re"))])
        let crMarkdown = try write(crDocument)
        let breaks = try read(crMarkdown).document.sections[0].blocks
        XCTAssertTrue(breaks.count == 2 && breaks[0] is Paragraph && breaks[1] is Heading, "a carriage return starts no block: \(crMarkdown)")
        XCTAssertEqual(text((breaks[0] as? Paragraph)?.inlines ?? []).replacingOccurrences(of: "\n", with: " "), "a # b - c")
        XCTAssertEqual(text((breaks[1] as? Heading)?.inlines ?? []).replacingOccurrences(of: "  ", with: " "), "d e")
        let linked = try read(try write(try document([Paragraph(try Hyperlink(target: "http://x/a\rb", text: "t"))]))).document.sections[0].blocks
        XCTAssertEqual(((linked.first as? Paragraph)?.inlines.first as? Hyperlink)?.target, "http://x/a%0Db", "a carriage return in a link target is percent-encoded")

        // A table in a cell ended the outer row; the cells after it were lost.
        let inner = try TableBlock(rows: [try TableRow(cells: [TableCell("i1"), TableCell("i2")]), try TableRow(cells: [TableCell("i3"), TableCell("i4")])])
        let outer = try TableBlock(rows: [
            try TableRow(cells: [TableCell("h1"), TableCell("h2")], isHeader: true),
            try TableRow(cells: [try TableCell(blocks: [Paragraph(TextRun(text: "before|x")), inner, Paragraph(TextRun(text: "after|y"))]), TableCell("last")]),
        ])
        let outerMarkdown = try write(try document([outer]))
        let nested = try read(outerMarkdown).document.sections[0].blocks
        let rows = try XCTUnwrap(nested.first as? TableBlock, "a nested table stays inside its row: \(outerMarkdown)").rows
        XCTAssertEqual(rows.count, 2)
        let cells = rows[1].cells.map { cell in cell.blocks.compactMap { $0 as? Paragraph }.map { text($0.inlines).replacingOccurrences(of: "\n", with: " ") }.joined(separator: " ") }
        XCTAssertEqual(cells, ["before|x i1 i2 i3 i4 after|y", "last"])

        // Code with a pipe in a cell is written as <code>, where Markdown still applies: a backslash escaped the tag.
        for code in ["x|y\\", "a|*b*", "ls | grep \\.txt", "a|<b>&amp;"] {
            let cell = try TableBlock(rows: [try TableRow(cells: [TableCell("h")], isHeader: true),
                                             try TableRow(cells: [try TableCell(block: Paragraph(try TextRun(text: code, fontFamily: "Courier New")))])])
            let written = try write(try document([cell]))
            let back = ((try read(written).document.sections[0].blocks.first as? TableBlock)?.rows.last?.cells.first?.blocks.first as? Paragraph)?.inlines.compactMap { $0 as? TextRun } ?? []
            XCTAssertTrue(back.count == 1 && back[0].fontFamily != nil && back[0].text == code, "code with a pipe in a cell: \(code) → \(written)")
        }

        // Italic, bold and both side by side: the markers of neighbours merged into runs that read as something else.
        func formats(_ inlines: [Inline]) -> String {
            inlines.compactMap { $0 as? TextRun }.flatMap { run in run.text.map { _ in String((run.bold == true ? 1 : 0) + (run.italic == true ? 2 : 0)) } }.joined()
        }
        var failures: [String] = []
        for length in 2...4 {
            for combination in 0..<(1 << (2 * length)) {
                let chosen = (0..<length).map { (combination >> (2 * $0)) & 3 }
                if (1..<length).contains(where: { chosen[$0] == chosen[$0 - 1] }) { continue }
                let paragraph = Paragraph(inlines: try chosen.enumerated().map { index, format in
                    try TextRun(text: String(UnicodeScalar(UInt8(97 + index))), bold: format & 1 != 0, italic: format & 2 != 0)
                })
                let markdown = try write(try document([paragraph]))
                let result = try read(markdown).document.sections[0].blocks
                guard result.count == 1, let read = result[0] as? Paragraph,
                      text(read.inlines) == String("abcd".prefix(length)), formats(read.inlines) == chosen.map(String.init).joined() else {
                    failures.append(chosen.map(String.init).joined() + " → " + markdown.trimmingCharacters(in: .whitespacesAndNewlines))
                    continue
                }
            }
        }
        XCTAssertTrue(failures.isEmpty, "\(failures.count) combinations of adjacent emphasis change:\n" + failures.joined(separator: "\n"))
    }

    func testStaysFastOnHostileInput() throws {
        // Inputs that make naive Markdown parsers quadratic or deep (cmark's pathological tests), large enough that a
        // quadratic step takes far longer than the limit.
        let cases: [(String, String)] = [
            ("nested brackets", String(repeating: "[", count: 200_000) + "a" + String(repeating: "]", count: 200_000)),
            ("unclosed brackets", String(repeating: "[a](", count: 180_000)),
            ("emphasis openers", String(repeating: "*a _b ", count: 180_000)),
            ("backtick runs", (1...2_000).map { String(repeating: "`", count: $0 % 300 + 1) + "x" }.joined()),
            ("link reference chain", String(repeating: "[a]: /b\n", count: 80_000) + String(repeating: "[a] ", count: 80_000)),
            ("nested quotes", String(repeating: ">", count: 200) + " deep"),
            ("nested lists", (0..<200).map { String(repeating: " ", count: $0 * 2) + "- x\n" }.joined()),
            ("html tags", String(repeating: "<a b=\"c\" ", count: 80_000)),
            ("unclosed comments", String(repeating: "<!-- a ", count: 80_000)),
            ("tildes", String(repeating: "~a ~~b ", count: 180_000)),
            ("autolinks", String(repeating: "www.a.b_c( ", count: 80_000)),
            ("deep emphasis", String(repeating: "*a ", count: 180_000) + String(repeating: "a* ", count: 180_000)),
            ("deep links", String(repeating: "[", count: 180_000) + "a" + String(repeating: "](b)", count: 180_000)),
            ("autolinks with underscores", String(repeating: "www.a.com__________", count: 40_000)),
            ("autolink closing parentheses", "www.a.com/" + String(repeating: ")", count: 400_000)),
            ("many [ before links", String(repeating: "[", count: 80_000) + String(repeating: "[a](b)", count: 80_000)),
            ("delimiter-like lines", "a\n" + String(repeating: ":-\n", count: 80_000)),
            ("unclosed declarations", "x" + String(repeating: "<!A ", count: 80_000)),
            ("unclosed comments", "x" + String(repeating: "<!-- ", count: 80_000) + ">"),
            ("tags before one >", String(repeating: "<a ", count: 80_000) + ">"),
            ("table rows", "| a | b |\n| - | - |\n" + String(repeating: "| 1 | 2 |\n", count: 80_000)),
            ("blank lines in an html block", "<!--\n" + String(repeating: "\n", count: 60_000) + "x\n"),
            ("a long delimiter run", String(repeating: "*", count: 60_000) + String(repeating: "a* ", count: 60_000) + "\n"),
        ]
        for (name, markdown) in cases {
            let start = Date()
            do {
                _ = try read(markdown)
            } catch is RegletError {
                // A limit is a clean answer too.
            }
            // Debug builds of Swift are about three times slower than .NET, a Raspberry Pi CI runner four times slower
            // again; a quadratic step would take minutes to hours.
            XCTAssertLessThan(Date().timeIntervalSince(start), 60, name)
            if ProcessInfo.processInfo.environment["MARKDOWN_TIMES"] != nil { print("  \(name): \(Int(Date().timeIntervalSince(start) * 1000)) ms") }
        }
    }

    func testRejectsMalformedInputCleanly() throws {
        var random = SeededRandom(seed: 53)
        let seed = Array(Self.sample.utf8)
        for _ in 0..<300 {
            var bytes = seed
            for _ in 0..<(1 + Int.random(in: 0..<20, using: &random)) {
                bytes[Int.random(in: 0..<bytes.count, using: &random)] = UInt8.random(in: 0...255, using: &random)
            }
            for reader in [MarkdownDocumentReader.read, TextDocumentReader.read] as [([UInt8], @escaping () -> Bool) throws -> ReadResult] {
                do {
                    _ = try write(try reader(bytes, { false }).document)
                } catch is RegletError {
                } catch {
                    XCTFail("only Reglet errors may escape: \(error)")
                }
            }
        }
    }
}

/// SplitMix64: a seeded generator, so the damaged copies are the same on every run.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
