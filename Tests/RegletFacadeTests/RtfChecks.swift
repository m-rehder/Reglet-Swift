import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
import RegletMarkdown
@testable import RegletRtf

/// RTF written (ADR-0053 phase 4): the structure of the file, the facade, and what LibreOffice and macOS read.
final class RtfChecks: XCTestCase {
    static let soffice = "/Applications/LibreOffice.app/Contents/MacOS/soffice"
    static let unicode = "Grüße – Ελληνικά 日本語 😀"
    private static let png = [UInt8](Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!)

    private static func pt(_ points: Double) throws -> Length { try Length(points: points) }

    private func pt(_ points: Double) throws -> Length { try Length(points: points) }

    private static func paragraph(_ inlines: [Inline], _ style: ParagraphStyle = .default) -> Paragraph {
        Paragraph(inlines: inlines, style: style)
    }

    private static func paragraph(_ text: String) -> Paragraph { Paragraph(TextRun(text: text)) }

    private func paragraph(_ inlines: [Inline], _ style: ParagraphStyle = .default) -> Paragraph { Self.paragraph(inlines, style) }

    private func paragraph(_ text: String) -> Paragraph { Self.paragraph(text) }

    private func sample() throws -> PortableDocument { try Self.sample() }

    /// A document with every kind of content the writer maps.
    static func sample() throws -> PortableDocument {
        let nested = try TableBlock(rows: [try TableRow(cells: [TableCell("inner 1"), TableCell("inner 2")])])
        let table = try TableBlock(rows: [
            try TableRow(cells: [TableCell("Head A"), TableCell("Head B"), TableCell("Head C")], isHeader: true),
            try TableRow(cells: [
                try TableCell(blocks: [paragraph("wide")], columnSpan: 2, background: try Color(hex: "#FFEE88")),
                try TableCell(blocks: [paragraph("tall")], rowSpan: 2),
            ]),
            try TableRow(cells: [TableCell("c1"), try TableCell(blocks: [paragraph("with nested"), nested])]),
        ])
        var styled = ParagraphStyle.default
        styled.alignment = .justify
        styled.leftIndent = try pt(18)
        let body: [Block] = [
            Heading(.level1, inlines: [TextRun(text: "Report title")]),
            paragraph([
                TextRun(text: "Plain, "),
                try TextRun(text: "bold", bold: true),
                TextRun(text: ", "),
                try TextRun(text: "italic", italic: true),
                TextRun(text: ", "),
                try TextRun(text: "red 14pt", fontSize: try pt(14), color: try Color(hex: "#CC0000")),
                TextRun(text: ", "),
                try TextRun(text: "mono", fontFamily: "Courier New"),
                TextRun(text: " x"),
                try TextRun(text: "2", baseline: .superscript),
                TextRun(text: " " + Self.unicode + "\tafter tab\nnext line"),
            ], styled),
            paragraph([
                TextRun(text: "See "),
                try Hyperlink(target: "https://example.com/a?b=1", text: "the site"),
                TextRun(text: " and the note"),
                Footnote(paragraph("The footnote text.")),
                TextRun(text: ". "),
                try Bookmark(name: "target"),
                TextRun(text: "Marked"),
                try BookmarkEnd(name: "target"),
                TextRun(text: " on page "),
                try PageRefField(bookmarkName: "target"),
                TextRun(text: "."),
            ]),
            try ListBlock(numberingName: "Numbers", items: [
                ListItem(paragraph("first")),
                ListItem(blocks: [paragraph("second"), try ListBlock(numberingName: "Bullets", items: [ListItem(paragraph("sub bullet"))])]),
                ListItem(paragraph("third")),
            ]),
            table,
            try ImageBlock(Self.png, mediaType: .png, altText: "red", width: try pt(80), height: try pt(40)),
            paragraph([
                TextRun(text: "Reviewed "),
                try Comment(id: 1, author: "Ann Example", paragraphs: ["Check this."]),
                TextRun(text: "text"),
                try CommentEnd(id: 1),
                TextRun(text: " "),
                try TrackedChange(id: 2, kind: .insertion, author: "Bob", date: Date(timeIntervalSince1970: 1_796_553_000)),
                TextRun(text: "added"),
                try TrackedChangeEnd(id: 2),
                try TrackedChange(id: 3, kind: .deletion, author: "Bob"),
                TextRun(text: "removed"),
                try TrackedChangeEnd(id: 3),
            ]),
            PageBreak(),
            paragraph("After the page break"),
        ]
        let first = try Section(
            blocks: body, pageSize: .a4, margins: try PageMargins(try Length(centimeters: 2)),
            header: HeaderFooter(paragraph([TextRun(text: "Header page "), PageNumberField()])),
            footer: HeaderFooter(paragraph("Footer text")))
        let second = try Section(blocks: [paragraph("Landscape section")], pageSize: .a4, orientation: .landscape)
        return try PortableDocument(
            DocumentMetadata(title: "RTF sample", author: "Reglet"), sections: [first, second],
            numbering: [
                try NumberingDefinition(name: "Numbers", levels: [try NumberingLevel(kind: .number, format: .decimal), try NumberingLevel(kind: .bullet)]),
                try NumberingDefinition(name: "Bullets", levels: [try NumberingLevel(kind: .bullet)]),
            ])
    }

    private func write(_ document: PortableDocument, _ options: RtfWriteOptions = .default) throws -> (rtf: String, result: WriteResult) {
        var output: [UInt8] = []
        let result = try RtfDocumentWriter.write(document, to: &output, options: options)
        return (String(decoding: output, as: UTF8.self), result)
    }

    private func one(_ blocks: Block...) throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), Section(blocks: blocks))
    }

    func testEscapesText() {
        XCTAssertEqual(RtfBuilder.escape("a\\b{c}"), "a\\\\b\\{c\\}")
        XCTAssertEqual(RtfBuilder.escape("ü"), "\\u252?")
        XCTAssertEqual(RtfBuilder.escape("😀"), "\\u-10179?\\u-8704?", "a surrogate pair as two signed units")
        XCTAssertEqual(RtfBuilder.escape("a\tb\r\nc\nd"), "a\\tab b\\line c\\line d")
        XCTAssertEqual(RtfBuilder.escape("\u{00A0}\u{00AD}\u{2011}\u{0001}"), "\\~\\-\\_", "special spaces and hyphens, other controls dropped")
    }

    func testWritesWellFormedRtf() throws {
        let rtf = try write(try sample()).rtf
        XCTAssertTrue(rtf.hasPrefix("{\\rtf1\\ansi\\ansicpg1252\\deff0\\uc1"))
        XCTAssertTrue(rtf.utf8.allSatisfy { $0 < 0x80 }, "ASCII only")
        let bytes = Array(rtf.utf8)
        var depth = 0
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x5C {
                i += 2
                continue
            }
            depth += bytes[i] == 0x7B ? 1 : bytes[i] == 0x7D ? -1 : 0
            XCTAssertTrue(depth > 0 || i >= bytes.count - 2, "the groups close only at the end: \(i)")
            i += 1
        }
        XCTAssertEqual(depth, 0, "balanced groups")
        for keyword in [
            "{\\fonttbl{\\f0", "\\f1\\fnil\\fcharset0 Courier New;", "{\\colortbl;", "{\\stylesheet", "heading 1;", "{\\*\\listtable", "\\ls1\\ilvl0",
            "{\\listtext", "\\ilvl1", "\\trowd", "\\clvmgf", "\\clvmrg", "\\trhdr", "\\nestcell", "\\nestrow", "\\row", "{\\pict\\pngblip",
            "{\\field{\\*\\fldinst HYPERLINK \"https://example.com/a?b=1\"}", "{\\*\\bkmkstart target}", "PAGEREF target \\\\h", "{\\footnote",
            "{\\*\\atrfstart 1}", "{\\*\\annotation", "\\revised", "\\deleted", "{\\*\\revtbl{Unknown;}{Bob;}}", "\\page ", "\\sect",
            "\\lndscpsxn", "{\\header", "{\\footer", "{\\*\\fldinst PAGE}", "{\\title RTF sample}", "\\qj", "\\li360", "\\super",
            "\\u26085?",
        ] {
            XCTAssertTrue(rtf.contains(keyword), "missing \(keyword)")
        }
        XCTAssertFalse(rtf.contains("\\par\n\\cell"), "a cell's last paragraph ends with \\cell")
    }

    func testWorksThroughTheFacade() throws {
        XCTAssertEqual(try DocumentWriter.formatFromPath("Letter.RTF"), .rtf)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("reglet-rtf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("sample.rtf").path
        try DocumentWriter.write(try sample(), toFile: path)
        XCTAssertTrue(try String(contentsOfFile: path, encoding: .ascii).hasPrefix("{\\rtf1"), "written through the facade")
        try Self.checkSample(try DocumentReader.read(path).document, "read through the facade")
        var output: [UInt8] = []
        XCTAssertThrowsError(try DocumentWriter.write(try sample(), to: &output, format: .rtf, options: TextWriteOptions()), "options of another format are refused")
        XCTAssertNoThrow(try DocumentWriter.write(try sample(), to: &output, format: .rtf, options: RtfWriteOptions()))
    }

    func testReportsWhatItCannotWrite() throws {
        let svg = Array("<svg xmlns='http://www.w3.org/2000/svg' width='10' height='10'/>".utf8)
        let (rtf, result) = try write(try one(paragraph("before"), try ImageBlock(svg, mediaType: .svg), try TableOfContents()))
        XCTAssertTrue(result.warnings.contains { $0.message.contains("SVG") }, "an SVG without fallback is reported")
        XCTAssertTrue(result.warnings.contains { $0.message.contains("table of contents") }, "the table of contents is noted")
        XCTAssertTrue(rtf.contains("TOC \\\\o \"1-3\""), "the TOC field")
    }

    /// The findings of the phase audit, each with its case.
    func testKeepsAuditCases() throws {
        // Formatting the paragraph mark switches on does not reach a run that switches it off.
        var markStyle = ParagraphStyle.default
        markStyle.bold = true
        markStyle.hidden = true
        let marked = try write(try one(paragraph([TextRun(text: "on"), try TextRun(text: "off", bold: false, hidden: false)], markStyle))).rtf
        XCTAssertTrue(marked.contains("{\\plain\\f0\\fs22 off}") && marked.contains("{\\plain\\f0\\fs22\\b\\v on}"), "runs start plain")

        // Index entries are XE fields; a field argument with a backslash is quoted; a semicolon cannot end a table entry.
        let fields = try write(try one(paragraph([
            try TextRun(text: "x", fontFamily: "Foo;Bar"), try IndexEntry(text: "Term"), try DocPropertyField(name: "a\\b"),
        ]))).rtf
        XCTAssertTrue(fields.contains("{\\field{\\*\\fldinst XE \"Term\"}{\\fldrslt }}"), "XE field")
        XCTAssertTrue(fields.contains("DOCPROPERTY \"a\\\\\\\\b\""), "quoted backslash")
        XCTAssertTrue(fields.contains("\\fcharset0 Foo,Bar;}"), "font name without its semicolon")

        // Overlapping tracked changes: a run belongs to the change opened last.
        let changes = try write(try one(paragraph([
            try TrackedChange(id: 1, kind: .insertion, author: "A"), try TrackedChange(id: 2, kind: .insertion, author: "B"),
            try TrackedChangeEnd(id: 1), try TrackedChange(id: 3, kind: .insertion, author: "C"), TextRun(text: "text"),
            try TrackedChangeEnd(id: 3), try TrackedChangeEnd(id: 2),
        ]))).rtf
        XCTAssertTrue(changes.contains("\\revised\\revauth1 text") && changes.contains("{\\*\\revtbl{Unknown;}{C;}}"), "the innermost change")

        // A nested table fits its cell.
        let nested = try TableBlock(rows: [try TableRow(cells: [TableCell("n1"), TableCell("n2")])])
        let cells = try write(try one(try TableBlock(rows: [try TableRow(cells: [
            try TableCell(blocks: [paragraph("o"), nested]), TableCell("right"),
        ])]))).rtf
        func edge(_ text: Substring) -> Int { Int(text.prefix { $0.isNumber }) ?? -1 }
        let inner = cells[cells.range(of: "{\\*\\nesttableprops")!.lowerBound...]
        let innerEdge = edge(inner[inner.range(of: "\\cellx", options: .backwards)!.upperBound...])
        let outerEdge = edge(cells[cells.range(of: "\\cellx")!.upperBound...])
        XCTAssertLessThanOrEqual(innerEdge, outerEdge, "nested table inside its cell")

        // Even pages: a section without an even band repeats its default one.
        let bands = try write(try PortableDocument(DocumentMetadata(), sections: [
            try Section(blocks: [paragraph("one")], header: HeaderFooter(paragraph("HDR1"))),
            try Section(blocks: [paragraph("two")], header: HeaderFooter(paragraph("HDR2")), evenHeader: HeaderFooter(paragraph("EVEN2"))),
        ])).rtf
        XCTAssertEqual(bands.components(separatedBy: "{\\headerl").count, 3, "even band of the first section")
        XCTAssertEqual(bands.components(separatedBy: "HDR1").count, 3)
    }

    /// The plain text writer numbers list items in their level's format and from its start, and continues a list of the
    /// same definition (as Word saves plain text; found when RTF was compared with it in phase 4).
    /// The cases of the audit of 2026-12-09 (in .NET): what a round trip through RTF changed.
    func testKeepsSecondAuditCases() throws {
        func read(_ rtf: String) throws -> PortableDocument { try RtfDocumentReader.read(rtf.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }).document }

        // A backslash is the escape character of a field: Word writes it doubled, and the reader takes it so.
        for target in [#"dir\"#, #"a\\b"#, #"http://x/{}\"#, #"dir\file.docx"#, "#mark"] {
            let (rtf, _) = try write(try one(Paragraph(try Hyperlink(target: target, text: "t"))))
            let back = ((try read(rtf).sections[0].blocks[0] as? Paragraph)?.inlines.compactMap { $0 as? Hyperlink }.first)?.target
            XCTAssertEqual(back, target, "a link target with backslashes")
        }
        let (file, _) = try write(try one(Paragraph(try Hyperlink(target: #"dir\file.docx"#, text: "t"))))
        XCTAssertTrue(file.contains(#"HYPERLINK "dir\\\\file.docx""#), "backslashes are doubled in the field and again for RTF: \(file)")

        // Keywords were joined with spaces, which the reader takes as separators when there is no comma.
        let (info, _) = try write(try PortableDocument(DocumentMetadata(keywords: ["machine learning", "AI"]), Section(blocks: [paragraph("x")])))
        XCTAssertEqual(try read(info).metadata.keywords, ["machine learning", "AI"])

        // The initial of a name starting outside the BMP is the whole character.
        let (noted, _) = try write(try one(Paragraph(inlines: [TextRun(text: "x"), try Comment(id: 1, author: "\u{1D49C}lice Bob", paragraphs: ["c"])])))
        let comment = (try read(noted).sections[0].blocks[0] as? Paragraph)?.inlines.compactMap { $0 as? Comment }.first
        XCTAssertEqual(comment?.initials, "\u{1D49C}B")
    }

    func testPlainTextListNumbers() throws {
        let steps = try NumberingDefinition(name: "steps", levels: [try NumberingLevel(kind: .number, start: 5), try NumberingLevel(kind: .number, format: .lowerLetter)])
        let roman = try NumberingDefinition(name: "roman", levels: [try NumberingLevel(kind: .number, format: .upperRoman)])
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            try ListBlock(numberingName: "steps", items: [ListItem(blocks: [paragraph("a"), try ListBlock(numberingName: "steps", items: [ListItem(paragraph("sub"))])])]),
            try ListBlock(numberingName: "steps", items: [ListItem(paragraph("b"))]),
            try ListBlock(numberingName: "roman", items: [ListItem(paragraph("x")), ListItem(paragraph("y"))]),
        ])], numbering: [steps, roman])
        var output: [UInt8] = []
        try TextDocumentWriter.write(document, to: &output)
        XCTAssertEqual(String(decoding: output, as: UTF8.self), "5.\ta\n\ta.\tsub\n6.\tb\nI.\tx\nII.\ty\n")
    }

    /// LibreOffice opens the RTF and saves it as DOCX; Reglet reads that DOCX back.
    func testReadsBackInLibreOffice() throws {
        guard FileManager.default.fileExists(atPath: Self.soffice) else {
            throw XCTSkip("LibreOffice is not installed; the check with a foreign reader is skipped.")
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("reglet-rtf-lo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let source = work.appendingPathComponent("sample.rtf")
        try write(try sample()).rtf.write(to: source, atomically: true, encoding: .ascii)
        try run(Self.soffice, ["--headless", "-env:UserInstallation=file://\(work.path)/profile", "--convert-to", "docx", "--outdir", work.path, source.path])

        try Self.checkSample(try DocumentReader.read(work.appendingPathComponent("sample.docx").path).document, "LibreOffice")

        // Two tables in a list item stay two, and a section without a header shows none.
        var bold = ParagraphStyle.default
        bold.bold = true
        let audit = try PortableDocument(DocumentMetadata(), sections: [
            try Section(blocks: [
                try ListBlock(numberingName: "Bullets", items: [ListItem(blocks: [
                    paragraph("item"),
                    try TableBlock(rows: [try TableRow(cells: [TableCell("T1")])]),
                    try TableBlock(rows: [try TableRow(cells: [TableCell("U1"), TableCell("U2")])]),
                ])]),
                paragraph([TextRun(text: "on "), try TextRun(text: "off", bold: false)], bold),
            ], header: HeaderFooter(paragraph("HDR1"))),
            try Section(blocks: [paragraph("two")]),
        ], numbering: [try NumberingDefinition(name: "Bullets", levels: [try NumberingLevel(kind: .bullet)])])
        let auditSource = work.appendingPathComponent("audit.rtf")
        try write(audit).rtf.write(to: auditSource, atomically: true, encoding: .ascii)
        try run(Self.soffice, ["--headless", "-env:UserInstallation=file://\(work.path)/profile", "--convert-to", "docx", "--outdir", work.path, auditSource.path])
        let back = try DocumentReader.read(work.appendingPathComponent("audit.docx").path).document
        let tables = tablesOf(back.sections[0].blocks)
        XCTAssertEqual(tables.count, 2)
        XCTAssertEqual(tables.first?.rows.count, 1)
        XCTAssertEqual(tables.last?.rows[0].cells.count, 2)
        let backRuns = back.sections[0].blocks.compactMap { $0 as? Paragraph }.flatMap { $0.inlines.compactMap { $0 as? TextRun } }
        XCTAssertTrue(backRuns.contains { $0.text.contains("off") && $0.bold != true }, "a run switched off stays off")
        XCTAssertEqual(back.sections.count, 2)
        XCTAssertFalse(back.sections[1].header?.blocks.contains { ($0 as? Paragraph).map { text($0.inlines).contains("HDR1") } ?? false } ?? false,
                       "the second section shows no header")
    }

    /// macOS reads RTF with its own reader (TextEdit's); the text and its Unicode come through.
    func testReadsBackInTextEdit() throws {
        let textutil = "/usr/bin/textutil"
        guard FileManager.default.fileExists(atPath: textutil) else { throw XCTSkip("textutil is not available.") }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("reglet-rtf-tu-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let source = work.appendingPathComponent("sample.rtf")
        try write(try sample()).rtf.write(to: source, atomically: true, encoding: .ascii)
        let target = work.appendingPathComponent("sample.txt")
        try run(textutil, ["-convert", "txt", "-output", target.path, source.path])
        let text = try String(contentsOf: target, encoding: .utf8)
        XCTAssertTrue(text.contains("Report title") && text.contains(Self.unicode), "TextEdit's text: \(text)")
        XCTAssertTrue(text.contains("sub bullet") && text.contains("Head A") && text.contains("inner 2"), "lists and tables as text")
    }

    /// The sample as a reader gives it back: the RTF written by Reglet, or the file LibreOffice made of it.
    static func checkSample(_ document: PortableDocument, _ what: String, headerRow: Bool = true,
                            file: StaticString = #filePath, line: UInt = #line) throws {
        func require(_ condition: Bool, _ message: String) {
            XCTAssertTrue(condition, what + ": " + message, file: file, line: line)
        }
        let blocks = document.sections[0].blocks
        require(document.sections.count == 2 && document.sections[1].orientation == .landscape, "two sections, the second landscape: \(document.sections.count)")
        require((blocks.first as? Heading).map { $0.level == .level1 && text($0.inlines) == "Report title" } ?? false, "the heading")
        let styled = try XCTUnwrap(blocks.count > 1 ? blocks[1] as? Paragraph : nil, what, file: file, line: line)
        let runs = styled.inlines.compactMap { $0 as? TextRun }
        require(text(styled.inlines).contains(unicode), "Unicode text: " + text(styled.inlines))
        require(runs.contains { $0.text == "bold" && $0.bold == true } && runs.contains { $0.text == "italic" && $0.italic == true }, "bold and italic")
        require(runs.contains { $0.text == "red 14pt" && $0.color == (try? Color(hex: "#CC0000")) && $0.fontSize?.points == 14 }, "colour and size")
        require(runs.contains { $0.text == "mono" && $0.fontFamily == "Courier New" }, "font")
        require(runs.contains { $0.text == "2" && $0.baseline == .superscript }, "superscript")
        require(styled.style.alignment == .justify && abs((styled.style.leftIndent?.points ?? 0) - 18) < 0.1, "alignment and indent")
        let links = try XCTUnwrap(blocks.count > 2 ? blocks[2] as? Paragraph : nil, what, file: file, line: line)
        require(links.inlines.contains { ($0 as? Hyperlink)?.target == "https://example.com/a?b=1" }, "the link")
        require(links.inlines.contains { ($0 as? Footnote).map { text(($0.blocks.first as? Paragraph)?.inlines ?? []).contains("The footnote text.") } ?? false }, "the footnote")
        require(links.inlines.contains { ($0 as? Bookmark)?.name == "target" }, "the bookmark")
        let lists = blocks.compactMap { $0 as? ListBlock }
        require(!lists.isEmpty && document.numbering.contains { $0.name == lists[0].numberingName && $0.levels[0].kind == .number }, "a numbered list")
        require(lists.reduce(0) { $0 + $1.items.count } >= 3, "the list items: \(lists.reduce(0) { $0 + $1.items.count })")
        let table = try XCTUnwrap(blocks.compactMap { $0 as? TableBlock }.first, what, file: file, line: line)
        require(table.rows.count == 3 && (table.rows[0].isHeader || !headerRow), "the table rows and its header: \(table.rows.count)")
        guard table.rows.count == 3, table.rows[1].cells.count >= 2 else { return }
        require(table.rows[1].cells[0].columnSpan == 2 && table.rows[1].cells[1].rowSpan == 2, "merged cells")
        require(table.rows[1].cells[0].background == (try? Color(hex: "#FFEE88")), "cell background")
        require(table.rows[2].cells.contains { $0.blocks.contains { $0 is TableBlock } }, "the nested table")
        require(blocks.contains { $0 is ImageBlock || (($0 as? Paragraph)?.inlines.contains { $0 is InlineImage } ?? false) }, "the picture")
        let review = try XCTUnwrap(blocks.compactMap { $0 as? Paragraph }.first { text($0.inlines).hasPrefix("Reviewed") }, what, file: file, line: line)
        require(review.inlines.contains { ($0 as? Comment).map { $0.author == "Ann Example" && $0.paragraphs.first == "Check this." } ?? false }, "the comment")
        require(review.inlines.contains { ($0 as? TrackedChange).map { $0.kind == .insertion && $0.author == "Bob" } ?? false }, "the insertion")
        require(review.inlines.contains { ($0 as? TrackedChange)?.kind == .deletion }, "the deletion")
        require(document.sections[0].header?.blocks.contains { ($0 as? Paragraph)?.inlines.contains { $0 is PageNumberField } ?? false } ?? false, "the header with its page number")
        require(abs(document.sections[0].margins.left.points - (try Length(centimeters: 2)).points) < 0.5, "the margins")
        require(document.metadata.title == "RTF sample", "the title")
    }

    private func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
    }

    private func tablesOf(_ blocks: [Block]) -> [TableBlock] {
        blocks.flatMap { block -> [TableBlock] in
            switch block {
            case let table as TableBlock: return [table]
            case let list as ListBlock: return list.items.flatMap { tablesOf($0.blocks) }
            default: return []
            }
        }
    }

    private func text(_ inlines: [Inline]) -> String { Self.text(inlines) }

    static func text(_ inlines: [Inline]) -> String {
        inlines.map { inline -> String in
            switch inline {
            case let run as TextRun: return run.text
            case let link as Hyperlink: return text(link.inlines)
            default: return ""
            }
        }.joined()
    }
}
