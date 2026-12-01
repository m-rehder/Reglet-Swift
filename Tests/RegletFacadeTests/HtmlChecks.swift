import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletHtml

/// HTML as a format (ADR-0032), port of the .NET `HtmlChecks`.
final class HtmlChecks: XCTestCase {
    private func read(_ html: String, latin1: Bool = false) throws -> ReadResult {
        let bytes: [UInt8] = latin1 ? html.unicodeScalars.map { UInt8($0.value) } : Array(html.utf8)
        return try HtmlDocumentReader.read(bytes)
    }

    private func blocks(_ result: ReadResult) -> [Block] { result.document.sections[0].blocks }

    private func text(_ paragraph: Paragraph) -> String {
        paragraph.inlines.compactMap { ($0 as? TextRun)?.text }.joined()
    }

    private let png = [UInt8](Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!)

    func testReadsStructure() throws {
        let result = try read("<html><head><title>Titel</title><style>p{color:red}</style></head><body><h1>Kopf</h1><p>Eins <b>fett</b> und <i>schief</i><br>Zeile<p>Zwei <a href=\"https://example.org\">Link</a>"
            + "<ul><li>a<ul><li>b</li></ul></li><li>c</ol></body></html>")
        let b = blocks(result)
        XCTAssertEqual(result.document.metadata.title, "Titel")
        XCTAssertEqual((b[0] as? Heading)?.level, .level1)
        let first = try XCTUnwrap(b[1] as? Paragraph)
        XCTAssertEqual(text(first), "Eins fett und schief\nZeile")
        XCTAssertTrue(first.inlines.contains { ($0 as? TextRun).map { $0.bold == true && $0.text == "fett" } ?? false })
        XCTAssertTrue(first.inlines.contains { ($0 as? TextRun)?.italic == true })
        let link = try XCTUnwrap((b[2] as? Paragraph)?.inlines.compactMap { $0 as? Hyperlink }.first)
        XCTAssertEqual(link.target, "https://example.org")
        let list = try XCTUnwrap(b[3] as? ListBlock)
        XCTAssertEqual(list.items.count, 2)
        XCTAssertEqual(list.items[0].blocks.compactMap { $0 as? ListBlock }.count, 1)
        let styled = blocks(try read("<p style=\"text-align:center\"><span style=\"color:#ff0000;font-size:14pt\">Rot</span></p>"))
        let paragraph = try XCTUnwrap(styled[0] as? Paragraph)
        let run = try XCTUnwrap(paragraph.inlines[0] as? TextRun)
        XCTAssertEqual(paragraph.style.alignment, .center)
        XCTAssertEqual(run.color?.red, 255)
        XCTAssertEqual(run.fontSize?.points, 14)
    }

    func testReadsEntitiesAndEncodings() throws {
        XCTAssertEqual(text(try XCTUnwrap(blocks(try read("<p>a &amp; b &lt; &#65;&#x42; &auml; &euro; &bogus;</p>"))[0] as? Paragraph)), "a & b < AB ä € &bogus;")
        let latin = try read("<meta charset=\"iso-8859-1\"><p>Grüße</p>", latin1: true)
        XCTAssertEqual(text(try XCTUnwrap(blocks(latin)[0] as? Paragraph)), "Grüße")
        let bom = try HtmlDocumentReader.read([0xEF, 0xBB, 0xBF] + Array("<p>Ü</p>".utf8))
        XCTAssertEqual(text(try XCTUnwrap(blocks(bom)[0] as? Paragraph)), "Ü")
        XCTAssertEqual(text(try XCTUnwrap(blocks(try read("<p>a\n   b\t c</p>"))[0] as? Paragraph)), "a b c")
    }

    func testIsSafe() throws {
        let result = try read("<p onclick=\"x()\">T<script>alert(1)</script><a href=\"javascript:alert(1)\">bad</a><img src=\"http://example.org/a.png\" alt=\"Bild\"><iframe src=\"x\"></iframe></p>")
        let paragraph = try XCTUnwrap(blocks(result)[0] as? Paragraph)
        XCTAssertTrue(paragraph.inlines.compactMap { $0 as? Hyperlink }.isEmpty)
        XCTAssertTrue(text(paragraph).contains("bad") && text(paragraph).contains("Bild"))
        XCTAssertFalse(text(paragraph).contains("alert"))
        XCTAssertGreaterThanOrEqual(result.warnings.count, 2)
        let deep = try read(String(repeating: "<div>", count: 5000) + "tief")
        XCTAssertGreaterThanOrEqual(blocks(deep).count, 1)
        let image = blocks(try read("<img src=\"data:image/png;base64," + Data(png).base64EncodedString() + "\" alt=\"x\">"))
        XCTAssertEqual(image.compactMap { $0 as? ImageBlock }.count, 1)
    }

    /// The HTML writer applied none of the resource limits (.NET fcbb5d1).
    func testWriterAppliesTheLimits() throws {
        var block: Block = Paragraph(TextRun(text: "x"))
        for _ in 0..<300 {
            block = try TableBlock(rows: [try TableRow(cells: [try TableCell(blocks: [block])])])
        }
        let deep = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [block])])
        var output: [UInt8] = []
        XCTAssertThrowsError(try HtmlDocumentWriter.write(deep, to: &output)) { error in
            guard case RegletError.validation(let message) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("nested deeper"), message)
        }

        let image = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [try ImageBlock(png, mediaType: .png)])])
        var options = HtmlWriteOptions()
        options.options.limits = ResourceLimits(maxImageBytes: 10)
        XCTAssertThrowsError(try HtmlDocumentWriter.write(image, to: &output, options: options)) { error in
            guard case RegletError.image = error else { return XCTFail("\(error)") }
        }
    }

    /// ' and ; were removed from a font name, but browsers decode &#39 and &#59 in the attribute: the
    /// name could add any declaration (position:fixed, url() of a foreign server) (.NET c05ddc8).
    func testWriterKeepsCssClosed() throws {
        let family = "x&#39&#59background-image:url(https://attacker.example/t)&#59position:fixed&#59x:&#39"
        let run = try TextRun(text: "hello", fontFamily: family)
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [Paragraph(inlines: [run])])])
        var output: [UInt8] = []
        try HtmlDocumentWriter.write(document, to: &output)
        let html = String(decoding: output, as: UTF8.self)
        let start = try XCTUnwrap(html.range(of: "style=\""))
        let raw = html[start.upperBound...].prefix { $0 != "\"" }
        let style = raw.replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
        XCTAssertNotNil(style.range(of: "^font-family:'[A-Za-z0-9 ._-]*';$", options: .regularExpression), style)
        XCTAssertFalse(html.contains("&#39&") || html.contains("&#59"), html)
    }

    func testReadsTables() throws {
        let table = try XCTUnwrap(blocks(try read("<table border=1><tr><th>A<th>B<tr><td colspan=2>x</table>"))[0] as? TableBlock)
        XCTAssertEqual(table.rows.count, 2)
        XCTAssertTrue(table.rows[0].isHeader)
        XCTAssertEqual(table.rows[1].cells[0].columnSpan, 2)
        XCTAssertNotEqual(table.border?.style, BorderStyle.none, "border=1 draws a grid")
        XCTAssertTrue(table.autoFit && table.columnWidthPercents == nil, "columns by content")

        // As in a browser: no border attribute, no grid; percent widths from the first row, the rest shared.
        let plain = blocks(try read("<table width=\"100%\"><tr><td style=\"width:50%\">a<td>b<td>c</table><p>after</p>"))
        let widths = try XCTUnwrap(plain[0] as? TableBlock)
        XCTAssertEqual(widths.border?.style, BorderStyle.none)
        XCTAssertFalse(widths.autoFit)
        XCTAssertEqual(widths.widthPercent, 100)
        XCTAssertEqual(widths.columnWidthPercents, [50, 25, 25])
        // Audit 6, nit: a width below 0.1 % is none, so the column shares the rest.
        let tiny = try XCTUnwrap(blocks(try read("<table width=\"100%\"><tr><td width=\"1e-300%\">a<td width=\"50%\">b</table>"))[0] as? TableBlock)
        XCTAssertEqual(tiny.columnWidthPercents, [50, 50])
        XCTAssertEqual((plain[1] as? Paragraph)?.style.spaceBefore, Typography.paragraphSpaceAfter, "space after a table")

        // col elements win over the cells; a col span repeats its width, a colspan shares it; widths that do not fit are reported.
        let cols = try XCTUnwrap(blocks(try read("<table><colgroup><col width=\"20%\"><col span=\"2\" width=\"40%\"></colgroup><tr><td width=\"90%\">a<td>b<td>c</table>"))[0] as? TableBlock)
        XCTAssertEqual(cols.columnWidthPercents, [20, 40, 40])
        let tooWide = try read("<table><tr><td width=\"80%\">a<td width=\"40%\">b<tr><td colspan=\"2\" width=\"10%\">c</table>")
        XCTAssertNil((blocks(tooWide)[0] as? TableBlock)?.columnWidthPercents)
        XCTAssertEqual(tooWide.warnings.count, 1)
        let shared = try XCTUnwrap(blocks(try read("<table><tr><td colspan=\"2\" width=\"60%\">a<td>b<tr><td>c<td>d<td>e</table>"))[0] as? TableBlock)
        XCTAssertEqual(shared.columnWidthPercents, [30, 30, 40])

        // A column sized to its longest word keeps the word whole (it was split by rounding: "Pos" | ".").
        var pdf: [UInt8] = []
        try DocumentWriter.write(try read("<table><tr><th>Pos.<th>B</table>").document, to: &pdf, format: .pdf)
        let text = try DocumentReader.readPdfPages(pdf)[0]
        XCTAssertTrue(text.hasPrefix("Pos. B"), text)
    }

    func testReadsPageFields() throws {
        // <span data-field="page|pages"> become page fields; the paragraph takes the font around the first field.
        let html = "<p><span style=\"font-size:8pt\">Seite <span data-field=\"page\">9</span> von <span data-field=\"pages\">9</span></span></p>"
        let paragraph = try XCTUnwrap(blocks(try read(html))[0] as? Paragraph)
        XCTAssertEqual(paragraph.inlines.count, 4)
        XCTAssertEqual((paragraph.inlines[0] as? TextRun)?.text, "Seite ")
        XCTAssertTrue(paragraph.inlines[1] is PageNumberField)
        XCTAssertEqual((paragraph.inlines[2] as? TextRun)?.text, " von ")
        XCTAssertTrue(paragraph.inlines[3] is PageCountField)
        XCTAssertEqual(paragraph.style.fontSize, try Length(points: 8))
        let other = try XCTUnwrap(blocks(try read("<p><span data-field=\"other\">x</span></p>"))[0] as? Paragraph)
        XCTAssertEqual((other.inlines.first as? TextRun)?.text, "x")

        // Audit 6, H1: text around the field keeps its own size; only the field takes the paragraph's.
        let big = try XCTUnwrap(blocks(try read("<p>Seite <span data-field=\"page\" style=\"font-size:30pt\">1</span> von <a href=\"https://example.org\">x</a></p>"))[0] as? Paragraph)
        XCTAssertEqual(big.style.fontSize, try Length(points: 30))
        XCTAssertEqual((big.inlines[0] as? TextRun)?.fontSize, try Length(points: 11))
        XCTAssertEqual((big.inlines[2] as? TextRun)?.fontSize, try Length(points: 11))
        XCTAssertEqual(((big.inlines[3] as? Hyperlink)?.inlines.first as? TextRun)?.fontSize, try Length(points: 11))
        let small = try XCTUnwrap(blocks(try read("<p><span style=\"font-size:8pt\">Seite <span data-field=\"page\">1</span></span> and more text</p>"))[0] as? Paragraph)
        XCTAssertEqual((small.inlines[0] as? TextRun)?.fontSize, try Length(points: 8))
        XCTAssertEqual((small.inlines.last as? TextRun)?.fontSize, try Length(points: 11))

        let document = try PortableDocument(DocumentMetadata(), Section(
            blocks: [Paragraph(TextRun(text: "a")), PageBreak(), Paragraph(TextRun(text: "b"))],
            footer: HeaderFooter(paragraph)))
        var pdf: [UInt8] = []
        try DocumentWriter.write(document, to: &pdf, format: .pdf)
        let pages = try DocumentReader.readPdfPages(pdf)
        XCTAssertEqual(pages.count, 2)
        XCTAssertTrue(pages[1].contains("Seite 2 von 2"), pages.joined(separator: " / "))
    }

    private func sample() throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(title: "A & B"), Section(blocks: [
            Heading(.level2, TextRun(text: "Kopf <1>")),
            Paragraph(inlines: [
                try TextRun(text: "Fett", bold: true), TextRun(text: " und "),
                try Hyperlink(target: "https://example.org/?a=1&b=2", text: "Link"),
            ]),
            try TableBlock(rows: [try TableRow(cells: [TableCell("x"), TableCell("y")], isHeader: true)]),
            try ImageBlock(png, mediaType: .png, altText: "Pixel"),
            Equation(try MathText("x")),
        ]))
    }

    func testWritesAndRoundTrips() throws {
        var bytes: [UInt8] = []
        let write = try HtmlDocumentWriter.write(try sample(), to: &bytes)
        let html = String(decoding: bytes, as: UTF8.self)
        XCTAssertTrue(html.contains("<title>A &amp; B</title>") && html.contains("Kopf &lt;1&gt;"))
        XCTAssertTrue(html.contains("data:image/png;base64,") && html.contains("<b>Fett</b>"))
        XCTAssertTrue(write.warnings.contains { $0.message.contains("Equation") })
        let back = blocks(try HtmlDocumentReader.read(bytes))
        XCTAssertTrue(back[0] is Heading)
        XCTAssertEqual(back.compactMap { $0 as? TableBlock }.count, 1)
        XCTAssertEqual(back.compactMap { $0 as? ImageBlock }.count, 1)
        let link = try XCTUnwrap((back[1] as? Paragraph)?.inlines.compactMap { $0 as? Hyperlink }.first)
        XCTAssertEqual(link.target, "https://example.org/?a=1&b=2")
    }

    func testConvertsToOtherFormats() throws {
        let html = Array("<h1>Hallo</h1><p>Welt <b>fett</b></p><ul><li>eins</li></ul>".utf8)
        for format in [DocumentFormat.docx, .odt, .pdf] {
            let read = try DocumentReader.read(html, format: .html)
            var output: [UInt8] = []
            try DocumentWriter.write(read.document, to: &output, format: format)
            XCTAssertGreaterThan(output.count, 200, "convert \(format)")
        }
        XCTAssertEqual(try DocumentReader.read(html, format: .html).document.sections[0].blocks.count, 3)
        XCTAssertEqual(try DocumentReader.formatFromPath("a.HTM"), .html)
    }

    func testInlineImageStandsInTheParagraph() throws {
        let svg = Array(#"<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4"/>"#.utf8)
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Paragraph(inlines: [TextRun(text: "A "), try InlineImage(svg, mediaType: .svg), TextRun(text: " B")]),
        ])])
        var output: [UInt8] = []
        _ = try HtmlDocumentWriter.write(document, to: &output)
        XCTAssertNotNil(String(decoding: output, as: UTF8.self).range(of: #"<p[^>]*>A <img style="vertical-align:baseline""#, options: .regularExpression))
    }

    /// A table without rows shows nothing; the HTML writer says so once (.NET 28ed850).
    func testEmptyTableIsReported() throws {
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [try TableBlock(rows: []), try TableBlock(rows: [])])])
        var output: [UInt8] = []
        XCTAssertEqual(try HtmlDocumentWriter.write(document, to: &output).warnings.filter { $0.message.contains("table without rows") }.count, 1)
    }
}
