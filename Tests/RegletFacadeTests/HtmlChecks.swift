import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletHtml
import RegletXml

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

    /// The label of a line or path in a positioned area stands as its own box, aligned as in the PDF and not clipped by the
    /// line's box (.NET 4295bc1, abb6c8c).
    func testWriterPlacesLabels() throws {
        func pt(_ value: Double) throws -> Length { try Length(points: value) }
        func html(_ shape: DrawingShape) throws -> String {
            let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [try PositionedArea(width: pt(120), height: pt(50), items: [shape])])])
            var output: [UInt8] = []
            _ = try HtmlDocumentWriter.write(document, to: &output)
            return String(decoding: output, as: UTF8.self)
        }
        let label: [Block] = [Paragraph(TextRun(text: "No"))]
        let bent = try html(try DrawingShape(.freeform, width: pt(60), height: pt(30), content: label, path: [
            ShapePathStep(.moveTo, x: pt(0), y: pt(0)), ShapePathStep(.lineTo, x: pt(60), y: pt(0)), ShapePathStep(.lineTo, x: pt(60), y: pt(30)),
        ], outline: .black, offsetX: pt(10), offsetY: pt(5)))
        XCTAssertTrue(bent.contains("left:40pt;top:20pt") && bent.contains(">No<"), bent)
        let right = try html(try DrawingShape(.line, width: pt(100), height: pt(0), content: label, outline: .black,
                                              labelHorizontalAlignment: .right, labelOffsetY: pt(-5), offsetX: pt(10), offsetY: pt(10)))
        XCTAssertTrue(right.contains("translate(-100%,-50%);white-space:nowrap;left:110pt;top:5pt"), right)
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

        // Cells over two columns size them too (all text of this table is in such cells); the empty width:0% columns stay narrow.
        var spans: [UInt8] = []
        try DocumentWriter.write(try read("<table><tr><th colspan=2>Kind<th style=\"width: 0%\"><th colspan=2>Reference<th style=\"width: 0%\">"
            + "<tr><td colspan=2>X1<td><td colspan=2>REFERENCE_VALUE_1<td></table>").document, to: &spans, format: .pdf)
        let spanText = try DocumentReader.readPdfPages(spans)[0]
        XCTAssertTrue(spanText.contains("Reference") && spanText.contains("REFERENCE_VALUE_1"), spanText)
        // A long unbroken value over several columns breaks inside; the label beside it keeps its word whole.
        var longValue: [UInt8] = []
        try DocumentWriter.write(try read("<table><tr><td>Description<td colspan=3>" + String(repeating: "A", count: 600) + "<tr><td>a<td>b<td>c<td>d</table>").document,
            to: &longValue, format: .pdf)
        XCTAssertTrue(try DocumentReader.readPdfPages(longValue)[0].hasPrefix("Description"))
    }

    func testReadsStylesheets() throws {
        // A function the reader does not know leaves the value before it, also one of another rule; !important is no part of a value.
        let kept = try XCTUnwrap(blocks(try read("<style>p{color:#ff0000;color:color-mix(in srgb,red,blue)} .a{font-size:20pt} p.a{font-size:calc(1pt + 1vw)}</style>"
            + "<p class=a style='text-align:right !important'>x"))[0] as? Paragraph)
        let keptRun = try XCTUnwrap(kept.inlines[0] as? TextRun)
        XCTAssertTrue(keptRun.color?.red == 255 && keptRun.color?.green == 0 && keptRun.color?.blue == 0 && keptRun.fontSize?.points == 20
            && kept.style.alignment == .right, "values before an unknown function")

        // ADR-0049: rules of <style> by type, class, id, compound and descendant; specificity, then order; the style attribute wins.
        let html = """
            <html><head><style type="text/css">
            /* comment */
            html { font-size: 10px }
            @media screen { td { font-size: 30px } }
            @media print { td.name { font-weight: bold } }
            h1 { margin: 0; font-size: 1.7em }
            .wide { width: 60% }
            table.data td.wide { color: #ff0000 }
            #x { font-style: italic }
            td { color: #0000ff }
            p:hover, p { text-align: right }
            div > p { text-decoration: underline }
            @page { margin: 1cm }
            </style></head><body>
            <h1>Title</h1>
            <table class="data"><tr><td class="name wide">Label<td id="x" style="color:#00ff00">Value</table>
            <div><p>child</p><section><p>grandchild</p></section></div>
            </body></html>
            """
        let result = try read(html)
        let b = blocks(result)
        let title = try XCTUnwrap((b[0] as? Heading)?.inlines[0] as? TextRun)
        XCTAssertEqual(title.fontSize?.points, 12.75)
        let table = try XCTUnwrap(b[1] as? TableBlock)
        XCTAssertEqual(table.columnWidthPercents, [60, 40])
        let label = try XCTUnwrap((table.rows[0].cells[0].blocks[0] as? Paragraph)?.inlines[0] as? TextRun)
        XCTAssertEqual(label.bold, true)
        XCTAssertEqual(label.fontSize?.points, 7.5)
        XCTAssertEqual(label.color?.red, 255)
        let value = try XCTUnwrap((table.rows[0].cells[1].blocks[0] as? Paragraph)?.inlines[0] as? TextRun)
        XCTAssertEqual(value.italic, true)
        XCTAssertEqual(value.color?.green, 255)
        let child = try XCTUnwrap(b[2] as? Paragraph)
        let grandchild = try XCTUnwrap(b[3] as? Paragraph)
        XCTAssertEqual(child.style.alignment, .right)
        XCTAssertEqual((child.inlines[0] as? TextRun)?.underline, true)
        XCTAssertNotEqual((grandchild.inlines[0] as? TextRun)?.underline, true)
        XCTAssertTrue(result.warnings.contains { $0.message.contains("pseudo-classes") })
        XCTAssertEqual(text(try XCTUnwrap(blocks(try read("<pre>a<style>p{color:red}</style>b</pre>"))[0] as? Paragraph)), "ab")

        // A stray ";" between rules does not swallow the next one; a <style media="screen"> is left out.
        let stray = try XCTUnwrap(blocks(try read("<style>p{color:#ff0000}; p{font-weight:bold}</style><style media=\"screen\">p{font-style:italic}</style><p>x"))[0] as? Paragraph)
        XCTAssertEqual((stray.inlines[0] as? TextRun)?.bold, true)
        XCTAssertNotEqual((stray.inlines[0] as? TextRun)?.italic, true)

        // Each ancestor search is remembered, so a long descendant selector on a deep tree that never matches is quick.
        let start = Date()
        _ = try read("<style>z * * * * * * * * * * * {color:#ff0000}</style>" + String(repeating: "<div>", count: 250) + "x")
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        let huge = try read("<style>" + String(repeating: "p{color:#ff0000}", count: 20_000) + "</style>" + String(repeating: "<p>x</p>", count: 2_000))
        XCTAssertTrue(huge.warnings.contains { $0.message.contains("too large") })
    }

    func testReadsCraftedStylesheetsQuickly() throws {
        // Review of the Java port: a sheet without ";" (searched to its end for every rule), a long class attribute (split
        // for every rule), many declarations on many elements (copied into every style until the memory ran out).
        func quick(_ html: String, _ what: String, tooLarge: Bool = false) throws {
            let start = Date()
            let result = try read(html)
            XCTAssertLessThan(Date().timeIntervalSince(start), 2, what)
            if tooLarge { XCTAssertTrue(result.warnings.contains { $0.message.contains("too large") }, what) }
        }
        try quick("<style>" + String(repeating: "a{}", count: 400_000) + "</style><p>x</p>", "a long sheet without semicolons")
        try quick("<style>" + String(repeating: ".y{}", count: 16_000) + "</style><p class=\"" + String(repeating: "z ", count: 24_000) + "\">x</p>",
            "many class rules and a long class attribute")
        try quick("<style>*{" + (0..<100_000).map { "x\($0):1" }.joined(separator: ";") + "}</style>" + String(repeating: "<p>x</p>", count: 2_000),
            "many declarations on many elements", tooLarge: true)
    }

    /// What the audit of the whole repository (in .NET) found.
    func testKeepsAuditCases() throws {
        func boldFirst(_ result: ReadResult) -> Bool? {
            (blocks(result).compactMap { $0 as? Paragraph }.first?.inlines.first as? TextRun)?.bold
        }
        // At-rules without a block are skipped one by one without cutting out the text up to the next brace each time.
        let start = Date()
        let bold = try read("<style>" + String(repeating: "@a;", count: 50_000) + "p{font-weight:bold}</style><p>x")
        XCTAssertLessThan(Date().timeIntervalSince(start), 2, "at-rules without a block are not quadratic")
        XCTAssertEqual(boldFirst(bold), true, "the rule after at-rules without a block applies")
        XCTAssertEqual(boldFirst(try read("<style>;@import url(x); ; @charset \"a\";p{font-weight:bold}</style><p>x")), true,
                       "stray semicolons and at-rules before a rule are skipped")

        // The work limit counts the classes of a compound: each is looked up for every element.
        let compound = String(repeating: ".a", count: 2_500) + ".zz{color:red}\n"
        let classes = "<style>" + String(repeating: compound, count: 100) + "</style>" + String(repeating: "<p class=a>x", count: 100)
        XCTAssertTrue(try read(classes).warnings.contains { $0.message.contains("stylesheet is too large") }, "long class compounds count against the work limit")

        // Values that the model refuses are left out instead of ending the read with an error.
        XCTAssertEqual(blocks(try read("<p><a href=' '>x</a></p>")).compactMap { $0 as? Paragraph }.first.map(text), "x", "a link to nothing but a space stays text")
        let huge = try read("<div style='position:relative;height:100pt'><div style='position:absolute;left:1e308pt;width:1e308pt;height:10pt;border:1pt solid red'>x</div></div>")
        XCTAssertTrue(huge.warnings.contains { $0.message.contains("positioned area") }, "a positioned area of no finite width is left out")

        // Warnings do not carry what the file says: many different values give one warning.
        let messages = try read("<input type=t1><input type=t2><img src='data:image/x-a,x'><img src='data:image/x-b,x'><meta charset=x-c>").warnings.map(\.message)
        XCTAssertTrue(messages.filter { $0.contains("form field") }.count == 1 && messages.filter { $0.contains("an image of a type") }.count == 1
                      && !messages.contains { $0.contains("t1") || $0.contains("x-") }, "warnings name no values of the file: \(messages)")
    }

    func testReadsMarginsAndTableLayout() throws {
        let b = blocks(try read("<h1 style=\"margin:0\">A</h1><h2 style=\"margin-top:0\">B</h2><p style=\"margin:2pt 0 4pt\">c</p><p style=\"margin:1em 0 0 18pt;font-size:10pt\">d</p><h3>E</h3>"))
        let none = try XCTUnwrap(b[0] as? Heading).style
        XCTAssertEqual(none.spaceBefore?.points, 0)
        XCTAssertEqual(none.spaceAfter?.points, 0)
        XCTAssertEqual(none.styleName, "Heading1")
        let top = try XCTUnwrap(b[1] as? Heading).style
        XCTAssertEqual(top.spaceBefore?.points, 0)
        XCTAssertEqual(top.spaceAfter, Typography.headingSpaceAfter)
        let paragraph = try XCTUnwrap(b[2] as? Paragraph).style
        XCTAssertEqual(paragraph.spaceBefore?.points, 2)
        XCTAssertEqual(paragraph.spaceAfter?.points, 4)
        let four = try XCTUnwrap(b[3] as? Paragraph).style
        XCTAssertEqual(four.spaceBefore?.points, 10)
        XCTAssertEqual(four.leftIndent?.points, 18)
        XCTAssertNil(try XCTUnwrap(b[4] as? Heading).style.spaceBefore)

        let tables = blocks(try read("<table style=\"table-layout:fixed;width:21cm\"><tr><td>a<td>b</table><table style=\"width:8cm\"><tr><td>a</table><table width=\"50%\"><tr><td>a</table>"))
        let fixed = try XCTUnwrap(tables[0] as? TableBlock)
        XCTAssertTrue(fixed.fixedColumnWidths)
        XCTAssertFalse(fixed.autoFit)
        XCTAssertEqual(fixed.widthPercent, 100)
        let narrow = try XCTUnwrap(tables[1] as? TableBlock)
        XCTAssertTrue(narrow.autoFit)
        XCTAssertEqual(narrow.widthPercent ?? 0, 80 / 159.2 * 100, accuracy: 0.01)
        XCTAssertEqual((tables[2] as? TableBlock)?.widthPercent, 50)
    }

    func testReadsAndWritesFormFields() throws {
        // ADR-0051: form controls are form fields; a field in a paragraph ends it, as DOCX and ODT place a field.
        let result = try read("""
            <p>Name: <input name="name" value="Ada" maxlength="20" required title="Your name" style="width:60mm;font-size:9pt"> rest</p>
            <p><input type="checkbox" name="news" checked> <input type="radio" name="size" value="s"><input type="radio" name="size" value="l" checked></p>
            <select name="country"><option>DE</option><optgroup label="x"><option selected>CH</option></optgroup></select>
            <textarea name="note" readonly>Line 1
            Line 2</textarea>
            <table><tr><td>City</td><td><input name="a.b"></td></tr></table>
            <input type="submit" value="Send"><select name="empty"></select><input>
            """)
        let b = blocks(result)
        XCTAssertEqual(text(try XCTUnwrap(b[0] as? Paragraph)).trimmingCharacters(in: .whitespaces), "Name:")
        XCTAssertEqual(text(try XCTUnwrap(b[2] as? Paragraph)).trimmingCharacters(in: .whitespaces), "rest")
        let name = try XCTUnwrap(b[1] as? FormField)
        XCTAssertEqual(name.kind, .text)
        XCTAssertEqual(name.value, "Ada")
        XCTAssertEqual(name.maxLength, 20)
        XCTAssertTrue(name.required)
        XCTAssertEqual(name.toolTip, "Your name")
        XCTAssertEqual(name.width.points, 60 * 72 / 25.4, accuracy: 0.01)
        XCTAssertEqual(name.fontSize?.points, 9)
        let fields = b.compactMap { $0 as? FormField }
        XCTAssertTrue(fields.first { $0.name == "news" }?.isChecked == true)
        let sizes = fields.filter { $0.name == "size" }
        XCTAssertEqual(sizes.map { $0.exportValue }, ["s", "l"])
        XCTAssertEqual(sizes.map { $0.isChecked }, [false, true])
        let country = try XCTUnwrap(fields.first { $0.name == "country" })
        XCTAssertEqual(country.options, ["DE", "CH"])
        XCTAssertEqual(country.value, "CH")
        let note = try XCTUnwrap(fields.first { $0.name == "note" })
        XCTAssertTrue(note.multiline && note.readOnly && (note.value ?? "").hasPrefix("Line 1"))
        let breaks = try XCTUnwrap(blocks(try read("<textarea name=\"t\">\n\nkeep</textarea>")).compactMap { $0 as? FormField }.first)
        XCTAssertEqual(breaks.value, "\nkeep", "a text area drops one line break after its tag")
        let table = try XCTUnwrap(b.first { $0 is TableBlock } as? TableBlock)
        XCTAssertEqual((table.rows[0].cells[1].blocks.first { $0 is FormField } as? FormField)?.name, "a_b")
        XCTAssertTrue(fields.contains { $0.name == "Field1" })
        XCTAssertTrue(result.warnings.contains { $0.message.contains("type=\"submit\"") })
        XCTAssertTrue(result.warnings.contains { $0.message.contains("without options") })

        // Written as controls and read back the same; the PDF writes them as AcroForm fields without reports.
        func describe(_ f: FormField) -> String {
            "\(f.kind) \(f.name) \(f.value ?? "") \(f.isChecked) \(f.exportValue ?? "") \(f.multiline) \(f.maxLength ?? 0) \(f.readOnly) \(f.required) \(f.toolTip ?? "") \(Int((f.width.points * 100).rounded())) \(f.fontSize?.points ?? 0) \((f.options ?? []).joined(separator: ","))"
        }
        var html: [UInt8] = []
        try DocumentWriter.write(result.document, to: &html, format: .html)
        let again = blocks(try read(String(decoding: html, as: UTF8.self))).compactMap { $0 as? FormField }
        XCTAssertEqual(again.map(describe), fields.map(describe))
        var pdf: [UInt8] = []
        try DocumentWriter.write(result.document, to: &pdf, format: .pdf)
        XCTAssertTrue(String(decoding: pdf, as: UTF8.self).contains("/AcroForm"))

        // A box of a positioned area that holds only a field is the field's frame: the field takes its size and place.
        let area = try read("<div style=\"position:relative;width:100mm;height:20mm\"><p style=\"position:absolute;left:0mm;top:0mm;width:20mm;height:6mm\">City:</p>"
            + "<div style=\"position:absolute;left:22mm;top:2mm;width:50mm;height:6mm\"><input name=\"city\" value=\"Hamburg\"></div></div>").document
        let placed = try XCTUnwrap(area.sections[0].blocks[0] as? PositionedArea)
        let boxed = try XCTUnwrap(placed.items[1].content?.first as? FormField)
        XCTAssertEqual(boxed.width.points, 50 * 72 / 25.4, accuracy: 0.01)
        XCTAssertEqual(boxed.height.points, 6 * 72 / 25.4, accuracy: 0.01)
        var odt: [UInt8] = []
        try DocumentWriter.write(area, to: &odt, format: .odt)
        let odtBack = try DocumentReader.read(odt, format: .odt).document.sections[0].blocks
            .flatMap { ($0 as? PositionedArea).map { $0.items.flatMap { $0.content ?? [] } } ?? [$0] }.compactMap { $0 as? FormField }
        XCTAssertEqual(odtBack.map { "\($0.name)=\($0.value ?? "")" }, ["city=Hamburg"])
    }

    func testWritesXhtml() throws {
        // ADR-0050: HTML 4 as a program writes it becomes XML an XML parser reads, with the same text and style sheet.
        let html = """
            <!DOCTYPE HTML PUBLIC "-//W3C//DTD HTML 4.01 Transitional//EN">
            <HTML><head><meta http-equiv="content-type" content="text/html; charset=UTF-8">
            <style type="text/css">div > p { color: red } /* a & b */</style><title>A &amp; B</title>
            <script>alert(1)</script></head>
            <body><!-- note --><p class=lead>One<br>two &nbsp;<o:p>kept</o:p><p title='say "hi"'>A < B
            <table><tr><td>x<td colspan=2>y</table><img src="data:image/png;base64,AA" alt=pic></body></HTML>
            """
        let xhtml = try HtmlDocumentReader.toXhtml(html)
        // Reglet's own XML parser on every platform (Foundation's XMLDocument is not on Linux); it rejects a DOCTYPE.
        func xml(_ text: String) throws -> XmlElement {
            try XmlPullParser.parse(Array(text.replacingOccurrences(of: "<!DOCTYPE html>", with: "").utf8))
        }
        XCTAssertNoThrow(try xml(xhtml), xhtml)
        XCTAssertTrue(xhtml.hasPrefix("<!DOCTYPE html>") && !xhtml.contains("<script") && !xhtml.contains("note"), xhtml)
        XCTAssertTrue(xhtml.contains("<meta http-equiv=\"content-type\" content=\"text/html; charset=UTF-8\" />"), xhtml)
        XCTAssertTrue(xhtml.contains("div > p { color: red } /* a &amp; b */"), xhtml)
        XCTAssertTrue(xhtml.contains("<p class=\"lead\">") && xhtml.contains("title=\"say &quot;hi&quot;\"") && !xhtml.contains("o:p"), xhtml)
        XCTAssertTrue(xhtml.contains("<td>x</td><td colspan=\"2\">y</td>"), xhtml)
        XCTAssertTrue(xhtml.contains("A &lt; B"), xhtml)
        // "]]>" may not stand in XML text: its > is escaped in a style sheet too, the child combinator stays raw.
        let cdataEnd = try HtmlDocumentReader.toXhtml("<style>a[title=\"]]>\"]{color:red} div > p{}</style><p>x</p>")
        XCTAssertTrue(cdataEnd.contains("]]&gt;") && cdataEnd.contains("div > p"), cdataEnd)
        XCTAssertNoThrow(try xml(cdataEnd))
        // Bytes in their character set: Windows-1252 read as the meta tag says, the XHTML names UTF-8.
        let latin = try HtmlDocumentReader.toXhtml("<html><head><meta http-equiv=\"content-type\" content=\"text/html; charset=windows-1252\"><meta charset=\"ISO-8859-1\"></head><body><p>Grüße</p></body></html>".unicodeScalars.map { UInt8($0.value) })
        XCTAssertTrue(latin.contains("Grüße") && latin.contains("content=\"text/html; charset=utf-8\"") && latin.contains("<meta charset=\"utf-8\" />"), latin)
        let fragment = try xml(try HtmlDocumentReader.toXhtml("<p>a<p>b"))
        XCTAssertEqual(fragment.name.localName, "html")
        let trailing = try xml(try HtmlDocumentReader.toXhtml("<html><body><p>x</p></body></html>tail"))
        XCTAssertEqual(trailing.allText, "xtail")

        func texts(_ result: ReadResult) -> String {
            blocks(result).map { block -> String in
                if let paragraph = block as? Paragraph { return text(paragraph) }
                if let table = block as? TableBlock { return table.rows.flatMap(\.cells).map { text($0.blocks[0] as! Paragraph) }.joined(separator: ",") }
                return String(describing: type(of: block))
            }.joined(separator: "|")
        }
        XCTAssertEqual(texts(try read(html)), texts(try read(xhtml)))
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
