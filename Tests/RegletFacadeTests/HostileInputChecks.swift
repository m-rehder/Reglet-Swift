import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletXml
@testable import RegletPdf

/// Hostile input that the readers take over and the writers then process (ports of the .NET
/// `HugeCellSpansAreBounded`, `SvgReferencesAreBudgeted` and `HugeMediaBoxDoesNotStallRecovery`,
/// f3f19ec, 13c229d and 2a38d61).
final class HostileInputChecks: XCTestCase {
    /// A span of two billion columns was taken over from DOCX and ODT; the PDF and ODT writers then ran indefinitely.
    func testHugeCellSpansAreBounded() throws {
        let cell = try TableCell(blocks: [Paragraph(TextRun(text: "x"))], columnSpan: 2, rowSpan: 2)
        let table = try TableBlock(rows: [try TableRow(cells: [cell]), try TableRow(cells: [])])
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [table])])
        let cases: [(DocumentFormat, String, [(String, String)])] = [
            (.docx, "word/document.xml", [("w:gridSpan w:val=\"2\"", "w:gridSpan w:val=\"2000000000\"")]),
            (.odt, "content.xml", [("table:number-columns-spanned=\"2\"", "table:number-columns-spanned=\"2000000000\""),
                                   ("table:number-rows-spanned=\"2\"", "table:number-rows-spanned=\"2000000000\"")]),
        ]
        for (format, part, replacements) in cases {
            let package = try patch(try write(document, format), part, replacements)
            let read = try DocumentReader.read(package, format: format).document
            let spanned = try XCTUnwrap((read.sections[0].blocks.first as? TableBlock)?.rows.first?.cells.first)
            XCTAssertEqual(spanned.columnSpan, TableCell.maxSpan, "\(format)")
            let start = Date()
            // Written, or rejected as a validation error (no room for 1000 columns): either way quickly.
            for target in [DocumentFormat.pdf, .odt, .docx] {
                do { _ = try write(read, target) } catch is RegletError {}
            }
            XCTAssertLessThan(Date().timeIntervalSince(start), 60, "\(format): the bounded span is handled quickly")
        }
        XCTAssertThrowsError(try TableCell(blocks: [], columnSpan: TableCell.maxSpan + 1))
    }

    /// Each level uses the level below ten times: eight levels are 100 million rectangles from 2 KB of SVG.
    func testSvgReferencesAreBudgeted() throws {
        var svg = "<svg xmlns='http://www.w3.org/2000/svg' xmlns:xlink='http://www.w3.org/1999/xlink' width='10' height='10'><defs><rect id='g0' width='1' height='1'/>"
        for level in 1...8 {
            svg += "<g id='g\(level)'>" + String(repeating: "<use xlink:href='#g\(level - 1)'/>", count: 10) + "</g>"
        }
        svg += "</defs><use xlink:href='#g8'/></svg>"
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [try ImageBlock(Array(svg.utf8), mediaType: .svg)])])
        let start = Date()
        var output: [UInt8] = []
        let result = try DocumentWriter.write(document, to: &output, format: .pdf)
        XCTAssertLessThan(Date().timeIntervalSince(start), 60, "the element budget ends the conversion quickly")
        XCTAssertTrue(result.warnings.contains { $0.message.contains("elements") }, "\(result.warnings.map(\.message))")
    }

    /// Found by fuzzing in .NET: one digit turned the page width 595.27559 into 595027559; the structure
    /// recovery looks for a column gutter in steps of one point and ran for hours on a two-column page.
    func testHugeMediaBoxDoesNotStallRecovery() throws {
        let words = Array(repeating: "column text", count: 15).joined(separator: " ")
        let blocks: [Block] = (0..<40).map { Paragraph(TextRun(text: "Paragraph \($0) " + words)) }
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks, textColumns: 2)])
        var damaged = try write(document, .pdf)
        let width = Array("595.27559".utf8)
        let positions = damaged.indices.dropLast(width.count - 1).filter { damaged[$0..<$0 + width.count].elementsEqual(width) }
        XCTAssertFalse(positions.isEmpty, "test setup: the page width is in the file")
        for position in positions { damaged[position + 3] = UInt8(ascii: "0") }  // same length: xref stays valid

        let start = Date()
        let read = try PdfDocumentReader.read(damaged, options: PdfReadOptions(recoverStructure: true))
        XCTAssertLessThan(Date().timeIntervalSince(start), 30, "a huge MediaBox does not stall the recovery")
        XCTAssertTrue(read.warnings.contains { $0.message.contains("MediaBox") }, "\(read.warnings.map(\.message))")
        XCTAssertLessThan(read.document.sections[0].pageSize.width.points, 1000, "A4 is used instead")
    }

    /// A model length may be any finite value: 10^12 pt became 2 × 10^13 twips, beyond the Int32 Word
    /// reads (.NET ba20c25). An OLE object of huge height trapped the integer conversion of its VML size.
    func testHugeLengthsStayInOoxmlRanges() throws {
        let big = try Length(points: 1e12)
        let negative = try Length(points: -1e12)
        let png = EmbeddedObject.placeholderPreviewPng
        let run = try TextRun(text: "x", characterSpacing: big, position: negative, fontSize: big)
        let blocks: [Block] = [
            Paragraph(inlines: [run], style: try ParagraphStyle(leftIndent: big, firstLineIndent: negative)),
            try TableBlock(
                rows: [try TableRow(cells: [try TableCell(blocks: [Paragraph(TextRun(text: "c"))], padding: big)], height: big)],
                columnWidths: [big], cellPadding: big),
            try ImageBlock(png, mediaType: .png, width: big, height: big),
            try EmbeddedObject([0xD0, 0xCF, 0x11, 0xE0], kind: .oleStorage, width: try Length(points: 10),
                               height: try Length(points: 1e300), progId: "Package"),
        ]
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks)])
        let zip = try ZipReader(try write(document, .docx))
        let entry = try XCTUnwrap(zip.allEntries.first { $0.name == "word/document.xml" })
        let xml = String(decoding: try zip.read(entry), as: UTF8.self)
        let pattern = try NSRegularExpression(pattern: "(w:[A-Za-z]+|cx|cy)=\"(-?[0-9]+)\"")
        let matches = pattern.matches(in: xml, range: NSRange(xml.startIndex..., in: xml))
        XCTAssertFalse(matches.isEmpty)
        for match in matches {
            let name = String(xml[Range(match.range(at: 1), in: xml)!])
            let value = try XCTUnwrap(Int64(xml[Range(match.range(at: 2), in: xml)!]), "\(name) fits Int64")
            let limit: Int64 = name.hasPrefix("w:") ? Int64(Int32.max) : 27_273_042_316_900
            XCTAssertLessThanOrEqual(value.magnitude, UInt64(limit), "\(name)=\(value) is outside the OOXML range")
        }
    }

    /// Huge but finite shape values (rotation, outline width, path points) trapped the integer
    /// conversion in the DOCX and ODT writers; .NET's casts saturate.
    func testHugeShapeValuesDoNotTrap() throws {
        let huge = try Length(points: 1e300)
        let ten = try Length(points: 10)
        let path = [ShapePathStep(.moveTo, x: .zero, y: .zero), ShapePathStep(.lineTo, x: huge, y: huge)]
        let shapes: [Block] = [
            try DrawingShape(.rectangle, width: ten, height: ten, outline: .black, outlineWidth: huge, rotation: 1e300),
            try DrawingShape(.freeform, width: ten, height: ten, path: path, outline: .black),
        ]
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: shapes)])
        for format in [DocumentFormat.docx, .odt] {
            do { _ = try write(document, format) } catch is RegletError {}
        }
    }

    /// Chart parts, ODT objects and custom XML go through the XML guard (no DTD, bounded depth), like .NET ae6c304.
    func testForeignXmlPartsUseTheXmlGuard() throws {
        let payloads = [
            "<!DOCTYPE x [<!ENTITY e \"text\">]><x>&e;</x>",
            String(repeating: "<x>", count: 400) + String(repeating: "</x>", count: 400),
        ]
        let chart = try Chart(.column, [try ChartSeries("s", [1, 2])], categories: ["a", "b"])
        let withChart = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [chart])])
        let withCustomXml = try PortableDocument(
            DocumentMetadata(customXmlParts: [try CustomXmlPart(xml: "<data/>")]),
            sections: [try Section(blocks: [Paragraph(TextRun(text: "Body"))])])
        for payload in payloads {
            let docx = try replaceEntries(try write(withChart, .docx), payload) { $0.hasPrefix("word/charts/chart") }
            var read = try DocumentReader.read(docx, format: .docx)
            XCTAssertFalse(read.document.sections[0].blocks.contains { $0 is Chart }, "DOCX: the chart is skipped")
            XCTAssertFalse(read.warnings.isEmpty, "DOCX: the skipped chart is reported")

            let odt = try replaceEntries(try write(withChart, .odt), payload) { $0.hasSuffix("/content.xml") }
            read = try DocumentReader.read(odt, format: .odt)
            XCTAssertFalse(read.document.sections[0].blocks.contains { $0 is Chart }, "ODT: the object is skipped")
            XCTAssertFalse(read.warnings.isEmpty, "ODT: the skipped object is reported")

            let custom = try replaceEntries(try write(withCustomXml, .docx), payload) {
                $0.hasPrefix("customXml/item") && !$0.contains("Props")
            }
            XCTAssertTrue(try DocumentReader.read(custom, format: .docx).document.metadata.customXmlParts?.isEmpty ?? true,
                          "DOCX: the custom XML part is skipped")
        }
        XCTAssertThrowsError(try CustomXmlPart(xml: payloads[0]), "a custom XML part with a DTD is rejected")
    }

    /// No limit bounded the pages, and cancellation was checked only between top-level blocks: one
    /// paragraph with a large header could run for minutes (.NET ce0b25c).
    func testPdfPagesAreBounded() throws {
        let header = HeaderFooter(Paragraph(TextRun(text: String(repeating: "header ", count: 10_000))))
        let body = Paragraph(
            inlines: [TextRun(text: String(repeating: "ab ", count: 20_000))],
            style: try ParagraphStyle(leftIndent: try Length(points: 347), fontSize: try Length(points: 175)))
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [body], header: header)])

        var options = PdfWriteOptions()
        options.limits = ResourceLimits(maxPages: 5)
        var output: [UInt8] = []
        XCTAssertThrowsError(try PdfDocumentWriter.write(document, to: &output, options: options)) { error in
            guard case RegletError.validation(let message) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("5 pages"), message)
        }

        let start = Date()
        let deadline = start.addingTimeInterval(0.2)
        XCTAssertThrowsError(try PdfDocumentWriter.write(document, to: &output, isCancelled: { Date() > deadline })) { error in
            guard case RegletError.write(let message) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("cancelled"), message)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "cancellation stops a single long block")
    }

    /// A declared point count (DOCX) or repeated cells (ODT) cost no bytes: 4 KB used to occupy gigabytes
    /// (.NET 8025790). Negative counts and repeats trapped the Swift readers.
    func testChartPointsAreBudgeted() throws {
        let chart = try Chart(.column, [try ChartSeries("s", [1, 2])], categories: ["a", "b"])
        let withChart = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [chart])])
        let c = "xmlns:c=\"http://schemas.openxmlformats.org/drawingml/2006/chart\""
        func docxChart(_ series: String) -> String {
            "<c:chartSpace \(c)><c:chart><c:plotArea><c:barChart>\(series)</c:barChart></c:plotArea></c:chart></c:chartSpace>"
        }
        func readDocx(_ part: String) throws -> ReadResult {
            try DocumentReader.read(try replaceEntries(try write(withChart, .docx), part) { $0.hasPrefix("word/charts/chart") }, format: .docx)
        }
        let series = (0..<20).map {
            "<c:ser><c:idx val=\"\($0)\"/><c:val><c:numRef><c:numCache><c:ptCount val=\"100000\"/><c:pt idx=\"0\"><c:v>1</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser>"
        }.joined()
        var read = try readDocx(docxChart(series))
        XCTAssertFalse(read.document.sections[0].blocks.contains { $0 is Chart }, "DOCX: the chart is left out")
        XCTAssertTrue(read.warnings.contains { $0.message.contains("data point limit") }, "\(read.warnings.map(\.message))")
        read = try readDocx(docxChart(
            "<c:ser><c:val><c:numLit><c:ptCount val=\"-5\"/><c:pt idx=\"0\"><c:v>1</c:v></c:pt></c:numLit></c:val></c:ser>"))
        XCTAssertTrue(read.document.sections[0].blocks.contains { $0 is Chart }, "DOCX: a negative ptCount is ignored")

        func odtChart(_ rows: String, range: String = "A1:A1") -> String {
            "<office:document-content xmlns:office=\"urn:oasis:names:tc:opendocument:xmlns:office:1.0\" xmlns:chart=\"urn:oasis:names:tc:opendocument:xmlns:chart:1.0\" xmlns:table=\"urn:oasis:names:tc:opendocument:xmlns:table:1.0\">"
                + "<office:body><office:chart><chart:chart chart:class=\"chart:bar\"><chart:plot-area><chart:series chart:values-cell-range-address=\"\(range)\"/></chart:plot-area>"
                + "<table:table>\(rows)</table:table></chart:chart></office:chart></office:body></office:document-content>"
        }
        func readOdt(_ part: String) throws -> ReadResult {
            try DocumentReader.read(try replaceEntries(try write(withChart, .odt), part) { $0.hasSuffix("/content.xml") }, format: .odt)
        }
        let cells = String(repeating: "<table:table-cell table:number-columns-repeated=\"256\" office:value=\"1\"/>", count: 5000)
        read = try readOdt(odtChart("<table:table-row>\(cells)</table:table-row>"))
        XCTAssertFalse(read.document.sections[0].blocks.contains { $0 is Chart }, "ODT: the chart is left out")
        XCTAssertTrue(read.warnings.contains { $0.message.contains("data point limit") }, "\(read.warnings.map(\.message))")

        let negative = "<table:table-row table:number-rows-repeated=\"-3\"><table:table-cell table:number-columns-repeated=\"-2\" office:value=\"1\"/></table:table-row>"
        read = try readOdt(odtChart(negative))
        XCTAssertTrue(read.document.sections[0].blocks.contains { $0 is Chart }, "ODT: negative repeats count as one")

        let start = Date()
        read = try readOdt(odtChart("<table:table-row><table:table-cell office:value=\"1\"/></table:table-row>", range: "A1:A2000000000"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 60, "ODT: a huge cell range is cut off early")
    }

    /// A formula above the model limit made the whole document unreadable instead of only the formula
    /// (.NET 969761f, ba1a84f).
    func testOversizedFormulaIsLeftOut() throws {
        let after = Paragraph(TextRun(text: "After the formula"))
        let small = try PortableDocument(DocumentMetadata(), sections: [
            try Section(blocks: [Equation(try MathText("x")), after]),
        ])
        func hasAfter(_ read: ReadResult) -> Bool {
            read.document.sections[0].blocks.contains { ($0 as? Paragraph)?.inlines.compactMap { ($0 as? TextRun)?.text }.joined() == "After the formula" }
        }
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let m = "http://schemas.openxmlformats.org/officeDocument/2006/math"
        let runs = String(repeating: "<m:r><m:t>x</m:t></m:r>", count: MathNode.maxNodes + 10)
        let body = "<w:document xmlns:w='\(w)'><w:body><w:p><m:oMath xmlns:m='\(m)'>\(runs)</m:oMath></w:p>"
            + "<w:p><w:r><w:t>After the formula</w:t></w:r></w:p></w:body></w:document>"
        var read = try DocumentReader.read(try replaceEntries(try write(small, .docx), body) { $0 == "word/document.xml" }, format: .docx)
        XCTAssertTrue(hasAfter(read), "DOCX: the rest of the document is read")
        XCTAssertTrue(read.warnings.contains { $0.message.contains("formula has more than") }, "\(read.warnings.map(\.message))")

        let depth = MathNode.maxDepth + 10
        let mathml = "<math xmlns='http://www.w3.org/1998/Math/MathML'>" + String(repeating: "<mfrac><mi>a</mi>", count: depth)
            + "<mi>x</mi>" + String(repeating: "</mfrac>", count: depth) + "</math>"
        read = try DocumentReader.read(try replaceEntries(try write(small, .odt), mathml) {
            $0.hasPrefix("Object ") && $0.hasSuffix("/content.xml")
        }, format: .odt)
        XCTAssertTrue(hasAfter(read), "ODT: the rest of the document is read")
        XCTAssertTrue(read.warnings.contains { $0.message.contains("formula has more than") }, "\(read.warnings.map(\.message))")
    }

    /// A blank style font name trapped the run resolver (`try!`), a PNG with damaged zlib data stopped the
    /// whole PDF (left out and reported since .NET fcc961f), and a block inside an HTML link trapped the reader (.NET 1d02dc1).
    func testWritersRaiseNoRawErrors() throws {
        let paragraph = Paragraph(
            inlines: [try TextRun(text: "x", characterStyleName: "Blank")],
            style: try ParagraphStyle(fontFamily: " ", fontSize: .zero, kerning: try Length(points: -1)))
        let blankFonts = try PortableDocument(
            DocumentMetadata(), sections: [try Section(blocks: [paragraph])],
            characterStyles: [try CharacterStyle(name: "Blank", fontFamily: "  ")])
        for format in [DocumentFormat.docx, .odt, .pdf, .html] {
            do { _ = try write(blankFonts, format) } catch is RegletError {}
        }

        func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
            let length = UInt32(data.count)
            return [UInt8(length >> 24), UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)]
                + Array(type.utf8) + data + [0, 0, 0, 0]  // the CRC is not checked
        }
        let idat = [UInt8](Data(base64Encoded:
            "eD9jYOcTlVHWMrSwd/MNiU7KLCiva+2ZPGvhivXb9h45fenmg+fvvv5h5hKUkFfTNbF28gwIj0vNKa5q7OifNnfJ6k07Dxw/d/XO41cff/xn4xWRVtI0MLdz9QmOSszIL6tt6Z40c8HydVv3HD518cZRZ2+//GbiFBCXU9UxtnL08A+LTckuqmxo75s6Z/GqjTv2Hzt75fajlx++/2PlEZZS1NA3s3XxDopMSM8rrWnumjhj/rK1W3YfOnnh+r2nbz7/YuTgF5NV0TaydHD3C41JziqsqG/rnTJ70coN2/cdPXP51sMX77/9ZeEWklRQ2zO1cfYKjIhPyy2pbuqcMH3e0jWbdx08cf7a3SevP/1kIMH/AF2akl8=")!)
        let png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", [0, 0, 0, 10, 0, 0, 0, 10, 8, 2, 0, 0, 0])
            + chunk("IDAT", idat) + chunk("IEND", [])
        let image = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [try ImageBlock(png, mediaType: .png)])])
        var output: [UInt8] = []
        let damaged = try PdfDocumentWriter.write(image, to: &output)
        XCTAssertEqual(damaged.warnings.filter { $0.message.contains("damaged PNG") }.count, 1)
        var strict = PdfWriteOptions()
        strict.unsupportedContent = .fail
        XCTAssertThrowsError(try PdfDocumentWriter.write(image, to: &output, options: strict)) { error in
            guard case RegletError.unsupported = error else { return XCTFail("\(error)") }
        }

        for source in ["<div>x<a href=\"https://example.com\"><div>in</div></a></div>",
                       "<div>x<a href=\"https://example.com\"><h1>in</h1>after</a></div>"] {
            let html = try DocumentReader.read(Array(source.utf8), format: .html)
            XCTAssertGreaterThanOrEqual(html.document.sections[0].blocks.count, 2, source)
        }
    }

    /// Names, field codes and the language went to the XML writer uncleaned: one character XML forbids
    /// failed the whole document although `.replace` is the default (.NET 80d1f57).
    func testInvalidCharactersInNamesAreReplaced() throws {
        let bad = "a\u{1}b\u{FFFE}c"
        let paragraph = Paragraph(
            inlines: [
                try Bookmark(name: "b" + bad), TextRun(text: "x"), try BookmarkEnd(name: "b" + bad),
                try Field(instruction: "PAGE " + bad, result: "1"), try DocPropertyField(name: "p" + bad),
                try DocVariableField(name: "v" + bad), try PageRefField(bookmarkName: "b" + bad),
                try IndexEntry(text: "i\u{FFFE}x"), try TextRun(text: "y", characterStyleName: "c" + bad),
            ],
            style: try ParagraphStyle(styleName: "s" + bad))
        let document = try PortableDocument(DocumentMetadata(language: bad), sections: [try Section(blocks: [paragraph])])
        for format in [DocumentFormat.docx, .odt] {
            let zip = try ZipReader(try write(document, format))
            for entry in zip.allEntries where entry.name.hasSuffix(".xml") || entry.name.hasSuffix(".rels") {
                let text = String(decoding: try zip.read(entry), as: UTF8.self)
                XCTAssertTrue(text.unicodeScalars.allSatisfy { XmlText.isXml10Allowed($0.value) }, "\(format): \(entry.name)")
                XCTAssertNoThrow(try XmlPullParser.parse(Array(text.utf8)), "\(format): \(entry.name)")
            }
        }
        var docx = DocxWriteOptions()
        docx.invalidXmlCharacters = .fail
        var odt = OdtWriteOptions()
        odt.invalidXmlCharacters = .fail
        var output: [UInt8] = []
        XCTAssertThrowsError(try DocumentWriter.write(document, to: &output, format: .docx, options: docx), "DOCX: fail still fails")
        XCTAssertThrowsError(try DocumentWriter.write(document, to: &output, format: .odt, options: odt), "ODT: fail still fails")
    }

    /// A header was laid out again on every page and in every layout pass (.NET 041c7c6); the cached
    /// layout must still reach every page. Small here: the debug build spends its time in DEFLATE.
    func testRepeatedBandIsLaidOutOnce() throws {
        let header = HeaderFooter(Paragraph(TextRun(text: "HEAD " + String(repeating: "ab ", count: 3_000))))
        let blocks: [Block] = (0..<20).flatMap { [Paragraph(TextRun(text: "page \($0)")), PageBreak()] as [Block] }
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks, header: header)])
        let pdf = try write(document, .pdf)
        let pages = try DocumentReader.readPdfPages(pdf)
        XCTAssertGreaterThanOrEqual(pages.count, 20)
        XCTAssertTrue(pages.allSatisfy { $0.contains("HEAD") }, "every page has the header")
    }

    /// A link or a form field made a header page-dependent (.NET 1a7cf27); cached, it keeps both on every page.
    func testCachedBandKeepsItsLinksAndFields() throws {
        let header = HeaderFooter(blocks: [
            try FormField(.text, name: "name", value: "value"),
            try Paragraph(inlines: [try Hyperlink(target: "https://example.org/", text: "Link"), TextRun(text: " HEAD")]),
        ])
        let blocks: [Block] = (0..<20).flatMap { [Paragraph(TextRun(text: "page \($0)")), PageBreak()] as [Block] }
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks, header: header)])
        let pdf = try write(document, .pdf)
        let pages = try DocumentReader.readPdfPages(pdf).count
        let text = String(decoding: pdf, as: UTF8.self)
        let links = text.components(separatedBy: "/Subtype /Link").count - 1
        let widgets = text.components(separatedBy: "/Subtype /Widget").count - 1
        XCTAssertGreaterThanOrEqual(pages, 20)
        XCTAssertEqual(links, pages, "a link on every page")
        XCTAssertEqual(widgets, pages, "a widget on every page")
    }

    /// A footer with a page number is laid out on every page; a long text in it was wrapped whole each time (.NET 77e4a1b).
    func testLongPageNumberFooterStopsAtTheClip() throws {
        let footer = HeaderFooter(Paragraph(inlines: [
            PageNumberField(), TextRun(text: " FOOT " + String(repeating: "ab ", count: 3_000) + "TAIL"), PageCountField(),
        ]))
        let blocks: [Block] = (0..<5).flatMap { [Paragraph(TextRun(text: "page \($0)")), PageBreak()] as [Block] }
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks, footer: footer)])
        let pages = try DocumentReader.readPdfPages(try write(document, .pdf))
        XCTAssertGreaterThanOrEqual(pages.count, 5)
        XCTAssertTrue(pages.allSatisfy { $0.contains("FOOT") && !$0.contains("TAIL") }, "the top of the footer on every page, nothing below the clip")
    }

    /// A table in a header taller than its third of the page was drawn whole on every page and clipped (.NET 1a7cf27).
    func testTallBandTableStopsAtTheClip() throws {
        let cell = TableCell("HEAD " + String(repeating: "ab ", count: 3_000) + "TAIL")
        let header = HeaderFooter(try TableBlock(rows: [TableRow(cells: [cell]), TableRow(cells: [TableCell("LASTROW")])]))
        let blocks: [Block] = (0..<5).flatMap { [Paragraph(TextRun(text: "page \($0)")), PageBreak()] as [Block] }
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks, header: header)])
        let pages = try DocumentReader.readPdfPages(try write(document, .pdf))
        XCTAssertGreaterThanOrEqual(pages.count, 5)
        XCTAssertTrue(pages.allSatisfy { $0.contains("HEAD") && !$0.contains("TAIL") && !$0.contains("LASTROW") },
                      "the top of the table on every page, nothing below the clip")
    }

    /// Copies a package and replaces the content of every entry whose name matches.
    private func replaceEntries(_ package: [UInt8], _ content: String, where match: (String) -> Bool) throws -> [UInt8] {
        let source = try ZipReader(package)
        let target = ZipWriter()
        var replaced = 0
        for entry in source.allEntries {
            let data: [UInt8]
            if match(entry.name) {
                replaced += 1
                data = Array(content.utf8)
            } else {
                data = try source.read(entry)
            }
            _ = try target.add(entry.name, data, store: entry.name == "mimetype")
        }
        XCTAssertGreaterThan(replaced, 0, "test setup: the package has the entry to replace")
        return target.finalize()
    }

    private func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocumentWriter.write(document, to: &output, format: format)
        return output
    }

    private func patch(_ package: [UInt8], _ part: String, _ replacements: [(String, String)]) throws -> [UInt8] {
        let source = try ZipReader(package)
        let target = ZipWriter()
        for entry in source.allEntries {
            var data = try source.read(entry)
            if entry.name == part {
                var text = String(decoding: data, as: UTF8.self)
                for (from, to) in replacements {
                    XCTAssertTrue(text.contains(from), "test setup: \(part) contains \(from)")
                    text = text.replacingOccurrences(of: from, with: to)
                }
                data = Array(text.utf8)
            }
            _ = try target.add(entry.name, data, store: entry.name == "mimetype")
        }
        return target.finalize()
    }
}
