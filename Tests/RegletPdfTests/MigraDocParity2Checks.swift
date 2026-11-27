import Foundation
import XCTest
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf

/// N1–N7 (port of the .NET `MigraDocParity2Checks`): rows kept on one page, inline images, breaks
/// after hyphens, fixed column widths, a header that does not push the body, kerning and ligatures
/// off, and the header and footer distance.
final class MigraDocParity2Checks: XCTestCase {
    struct Piece {
        let size, x, y: Double
        let text: String
    }

    /// The text pieces of every page (content streams in page order): font size, x, baseline and text.
    func pages(_ document: PortableDocument, _ options: PdfWriteOptions = .default) throws -> [[Piece]] {
        var pdf: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &pdf, options: options)
        let regex = try NSRegularExpression(pattern: #"/F\d+ ([\d.]+) Tf\s*(-?[\d.]+) (-?[\d.]+) Td\s*\(([^)]*)\) Tj"#)
        return PdfStreams.decompressEach(pdf).filter { $0.contains(" Tf") }.map { content in
            regex.matches(in: content, range: NSRange(content.startIndex..., in: content)).map { match in
                func group(_ index: Int) -> String { String(content[Range(match.range(at: index), in: content)!]) }
                return Piece(size: Double(group(1))!, x: Double(group(2))!, y: Double(group(3))!, text: group(4))
            }
        }
    }

    func pageOf(_ pages: [[Piece]], _ text: String) -> Int? {
        pages.firstIndex { $0.contains { $0.text == text } }
    }

    func document(_ section: Section) throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), sections: [section])
    }

    func testRowKeptOnOnePage() throws {
        func sheet(_ fillers: Int, keep: Bool) throws -> PortableDocument {
            var rows = [try TableRow(cells: [try TableCell(blocks: [Paragraph(TextRun(text: "HEAD"))])], isHeader: true)]
            for index in 0..<fillers { rows.append(try TableRow(cells: [try TableCell(blocks: [Paragraph(TextRun(text: "row\(index)"))])])) }
            let lines: [Block] = (1...5).map { Paragraph(TextRun(text: "L\($0)")) }
            rows.append(try TableRow(cells: [try TableCell(blocks: lines)], keepTogether: keep))
            return try document(try Section(blocks: [try TableBlock(rows: rows)]))
        }
        // Find a table whose five-line row is split at the page end today.
        let fillers = try XCTUnwrap(try (20..<80).first { count in
            let pages = try pages(try sheet(count, keep: false))
            return pageOf(pages, "L1") == 0 && pageOf(pages, "L5") == 1
        })
        let kept = try pages(try sheet(fillers, keep: true))
        XCTAssertTrue((1...5).allSatisfy { pageOf(kept, "L\($0)") == 1 }, "the kept row starts whole on the next page")
        let head = try XCTUnwrap(kept[1].first { $0.text == "HEAD" }), first = try XCTUnwrap(kept[1].first { $0.text == "L1" })
        XCTAssertGreaterThan(head.y, first.y, "below the repeated header row")

        for format in ["DOCX", "ODT"] {
            var output: [UInt8] = []
            let rows: [TableRow]
            if format == "DOCX" {
                _ = try DocxDocumentWriter.write(try sheet(3, keep: true), to: &output)
                rows = try XCTUnwrap(try DocxDocumentReader.read(output).document.sections[0].blocks.first as? TableBlock).rows
            } else {
                _ = try OdtDocumentWriter.write(try sheet(3, keep: true), to: &output)
                rows = try XCTUnwrap(try OdtDocumentReader.read(output).document.sections[0].blocks.first as? TableBlock).rows
            }
            XCTAssertTrue(rows.last?.keepTogether == true && !rows[1].keepTogether, "\(format): keepTogether survives on its row only")
        }
    }

    /// Word 16, measured: a paragraph of N lines (line breaks) with room for k of them at the foot of the page keeps at
    /// least two lines on each page, in the text and in a table row, also without w:widowControl; with
    /// w:widowControl="0" it splits where the room ends.
    func testWidowControlKeepsTwoLinesOnEachPage() throws {
        func linesOnFirstPage(_ lines: Int, _ room: Int, inCell: Bool, _ widowControl: Bool?) throws -> Int {
            func exact(_ height: Double, widowControl: Bool? = nil) throws -> ParagraphStyle {
                try ParagraphStyle(spaceBefore: .zero, spaceAfter: .zero, lineSpacing: LineSpacing.exactly(Length(points: height)),
                                   widowControl: widowControl)
            }
            let spacer = Paragraph(inlines: [TextRun(text: "top")], style: try exact(PageSize.a4.height.points - 144 - Double(room * 12) - 2))
            let paragraph = Paragraph(inlines: [TextRun(text: (1...lines).map { "L\($0)" }.joined(separator: "\n"))],
                                      style: try exact(12, widowControl: widowControl))
            let block: Block = inCell
                ? try TableBlock(rows: [try TableRow(cells: [try TableCell(blocks: [paragraph], paddingVertical: .zero)])])
                : paragraph
            let section = try Section(blocks: [spacer, block], margins: PageMargins(Length(points: 72)))
            return try pages(try document(section))[0].filter { $0.text.hasPrefix("L") }.count
        }
        let word = [(2, 1, 0), (3, 1, 0), (3, 2, 0), (4, 1, 0), (4, 2, 2), (4, 3, 2), (5, 1, 0), (5, 2, 2), (5, 3, 3), (5, 4, 3)]
        for inCell in [false, true] {
            for (lines, room, first) in word {
                XCTAssertEqual(try linesOnFirstPage(lines, room, inCell: inCell, nil), first,
                               "\(lines) lines, room for \(room), in a cell \(inCell): as in Word")
                XCTAssertEqual(try linesOnFirstPage(lines, room, inCell: inCell, false), room,
                               "\(lines) lines, room for \(room), in a cell \(inCell), widow control off: split where the room ends")
            }
        }
    }

    /// Word: a row whose paragraphs keep with the next moves to the next page with the next row when that one no longer
    /// fits; without keepNext the row stays alone at the foot of the page.
    func testKeepNextRowMovesWithTheNextRow() throws {
        func pageOfTitle(_ keepNext: Bool) throws -> Int? {
            let spacer = Paragraph(inlines: [TextRun(text: "top")], style: try ParagraphStyle(
                spaceBefore: .zero, spaceAfter: .zero, lineSpacing: LineSpacing.exactly(Length(points: PageSize.a4.height.points - 144 - 20))))
            func row(_ text: String, _ keep: Bool) throws -> TableRow {
                try TableRow(cells: [try TableCell(blocks: [Paragraph(inlines: [TextRun(text: text)],
                    style: try ParagraphStyle(spaceBefore: .zero, spaceAfter: .zero, keepWithNext: keep ? true : nil))])])
            }
            let table = try TableBlock(rows: [try row("TITLE", keepNext), try row("ITEM", false)])
            let section = try Section(blocks: [spacer, table], margins: PageMargins(Length(points: 72)))
            return try pages(try document(section)).firstIndex { $0.contains { $0.text == "TITLE" } }
        }
        XCTAssertEqual(try pageOfTitle(true), 1, "a keepNext row moves to the next page with the next row")
        XCTAssertEqual(try pageOfTitle(false), 0, "without keepNext it stays at the foot of the page")
    }

    func testWidowControlSurvivesDocxAndOdt() throws {
        let source = try document(try Section(blocks: [
            Paragraph(inlines: [TextRun(text: "off")], style: try ParagraphStyle(widowControl: false)),
            Paragraph(TextRun(text: "default")),
        ]))
        var docx: [UInt8] = []
        _ = try DocxDocumentWriter.write(source, to: &docx)
        var odt: [UInt8] = []
        _ = try OdtDocumentWriter.write(source, to: &odt)
        for (format, read) in [("DOCX", try DocxDocumentReader.read(docx).document), ("ODT", try OdtDocumentReader.read(odt).document)] {
            let paragraphs = read.sections[0].blocks.compactMap { $0 as? Paragraph }
            XCTAssertEqual(paragraphs[0].style.widowControl, false, "\(format): an explicit off is read back")
            XCTAssertNil(paragraphs[1].style.widowControl, "\(format): the default stays unset")
        }
        let body = String(decoding: try XCTUnwrap(try ZipReader(docx).read("word/document.xml")), as: UTF8.self)
        XCTAssertTrue(body.contains("<w:widowControl w:val=\"0\"") && body.components(separatedBy: "widowControl").count == 2,
                      "DOCX: only the explicit off is written")
        let styles = String(decoding: try XCTUnwrap(try ZipReader(odt).read("styles.xml")), as: UTF8.self)
        let content = String(decoding: try XCTUnwrap(try ZipReader(odt).read("content.xml")), as: UTF8.self)
        XCTAssertTrue(styles.contains("fo:widows=\"2\"") && content.contains("fo:widows=\"0\""),
                      "ODT: the default style keeps two lines, the paragraph switches it off")
    }

    /// Word: "Date: " right aligned ends with the colon at the edge, the space hangs over it; centered likewise.
    func testTrailingSpacesHangOverTheEdge() throws {
        func x(_ text: String, _ alignment: TextAlignment, inCell: Bool) throws -> Double {
            let paragraph = Paragraph(inlines: [try TextRun(text: text, bold: true)], style: try ParagraphStyle(alignment: alignment))
            let block: Block = inCell
                ? try TableBlock(rows: [try TableRow(cells: [try TableCell(blocks: [paragraph])])]) : paragraph
            return try XCTUnwrap(try pages(try document(try Section(blocks: [block])))[0].first { $0.text == "Date:" }).x
        }
        for alignment in [TextAlignment.right, .center] {
            for inCell in [false, true] {
                XCTAssertEqual(try x("Date: ", alignment, inCell: inCell), try x("Date:", alignment, inCell: inCell), accuracy: 0.01,
                               "\(alignment), in a cell \(inCell): the trailing space does not count")
            }
        }
    }

    func testLineBreaksAfterHyphen() throws {
        func cell(_ text: String) throws -> [Piece] {
            let table = try TableBlock(
                rows: [try TableRow(cells: [try TableCell(blocks: [Paragraph(TextRun(text: text))])])],
                columnWidths: [try Length(centimeters: 7.5)])
            return try pages(try document(try Section(blocks: [table])))[0]
        }
        let pieces = try cell("Typ: UP-Lochung, handelsübliche UP-Kombination, Blindabdeckung 80x80mm")
        let hyphen = try XCTUnwrap(pieces.enumerated().first { $0.offset > 2 && $0.element.text == "UP-" }?.element)
        let word = try XCTUnwrap(pieces.first { $0.text == "Kombination," })
        XCTAssertLessThan(word.y, hyphen.y - 5, "the line breaks after 'UP-'")
        XCTAssertEqual(word.x, pieces[0].x, accuracy: 0.01, "'Kombination' starts the next line")

        // A minus before a number and a hyphen at the start of a word stay with what follows.
        XCTAssertTrue(try cell("Temperatur zwischen aaaaaaaaaaaaaaaaa -5 und +5 Grad").contains { $0.text == "-5" }, "'-5' is not split")
        // Word also breaks after a hyphen before a slash: "Staub-" / "/Putzschutzabdeckung.".
        let slash = try cell("Kabel und weitere Staub-/Putzschutzabdeckung.")
        let head = try XCTUnwrap(slash.firstIndex { $0.text == "Staub-" }, "\(slash.map(\.text))")
        XCTAssertEqual(slash[head + 1].text, "/Putzschutzabdeckung.")
        XCTAssertLessThan(slash[head + 1].y, slash[head].y - 5, "the line breaks after 'Staub-' before the slash")
        // Word also breaks after a hyphen before a digit: "DIN EN ISO 9170-" / "2", "12-12-" / "2022".
        let dates = try cell("Daten " + Array(repeating: "12-12-2022", count: 6).joined(separator: "-"))
        let last = try XCTUnwrap(dates.last)
        XCTAssertTrue(dates.count > 2 && dates.dropLast().dropFirst().allSatisfy { $0.text.hasSuffix("-") || $0.text == " " },
                      "the line breaks after a hyphen before a digit: \(dates.map(\.text))")
        XCTAssertTrue(last.text.first?.isNumber == true)
        XCTAssertLessThan(last.y, dates[dates.count - 2].y - 5)
    }

    func testFixedColumnWidthsOverflow() throws {
        // Four columns 0.8 cm wider than the 451.28 pt of A4 with normal margins.
        let widths = try [4.0, 4.0, 4.0, 4.72].map { try Length(centimeters: $0) }
        func header(_ fixed: Bool) throws -> TableBlock {
            try TableBlock(
                rows: [try TableRow(cells: try ["A", "B", "C", "PAGE"].map { try TableCell(blocks: [Paragraph(TextRun(text: $0))]) })],
                columnWidths: widths, fixedColumnWidths: fixed)
        }
        func pageX(_ fixed: Bool) throws -> Double {
            try XCTUnwrap(try pages(try document(try Section(blocks: [try header(fixed)])))[0].first { $0.text == "PAGE" }).x
        }
        let expected = 72 + widths.prefix(3).reduce(0) { $0 + $1.points } + 5.4
        XCTAssertEqual(try pageX(true), expected, accuracy: 0.01, "fixed widths are kept past the margin")
        XCTAssertLessThan(try pageX(false), expected - 10, "by default the table is shrunk to the text width")

        var docx: [UInt8] = []
        _ = try DocxDocumentWriter.write(try document(try Section(blocks: [try header(true)])), to: &docx)
        let read = try XCTUnwrap(try DocxDocumentReader.read(docx).document.sections[0].blocks.first as? TableBlock)
        XCTAssertTrue(read.fixedColumnWidths)
        XCTAssertEqual(read.columnWidths?.reduce(0) { $0 + $1.points } ?? 0, widths.reduce(0) { $0 + $1.points }, accuracy: 0.1)
    }

    /// Column widths in percent of the table follow the section's text width in every writer.
    func testColumnWidthsInPercent() throws {
        func table(_ percents: Double...) throws -> TableBlock {
            try TableBlock(
                rows: [try TableRow(cells: try ["A", "B", "C"].map { try TableCell(blocks: [Paragraph(TextRun(text: $0))]) })],
                columnWidthPercents: percents)
        }
        // A4 with 72 pt margins: a 451.28 pt text width; 20 % listed, the other two share 80 %.
        let page = try pages(try document(try Section(blocks: [try table(20)])))[0]
        func x(_ text: String) throws -> Double { try XCTUnwrap(page.first { $0.text == text }, text).x }
        let text = 595.28 - 144
        XCTAssertEqual(try x("B"), 72 + text * 0.2 + 5.4, accuracy: 0.01, "PDF: 20 %")
        XCTAssertEqual(try x("C"), 72 + text * 0.6 + 5.4, accuracy: 0.01, "PDF: two columns of 40 %")

        let landscape = try document(try Section(blocks: [try table(20, 30, 50)], orientation: .landscape))
        var docx: [UInt8] = []
        _ = try DocxDocumentWriter.write(landscape, to: &docx)
        let body = String(decoding: try XCTUnwrap(try ZipReader(docx).read("word/document.xml")), as: UTF8.self)
        for expected in [#"w:tblW w:w="5000" w:type="pct""#, #"w:tcW w:w="1000" w:type="pct""#, #"w:tcW w:w="2500" w:type="pct""#] {
            XCTAssertTrue(body.contains(expected), "DOCX: \(expected)")
        }
        let grid = Int64(((841.89 - 144) * 20 * 0.5).rounded(.toNearestOrAwayFromZero))
        XCTAssertTrue(body.contains("w:gridCol w:w=\"\(grid)\""), "DOCX: the grid comes from the section's text width")
        let read = try XCTUnwrap(try DocxDocumentReader.read(docx).document.sections[0].blocks.first as? TableBlock)
        XCTAssertEqual(read.columnWidthPercents, [20, 30, 50], "DOCX: the column percents are read back")

        var odt: [UInt8] = []
        XCTAssertNoThrow(try OdtDocumentWriter.write(landscape, to: &odt))
        XCTAssertThrowsError(try table(60, 50), "column percents past 100 are rejected")
        XCTAssertThrowsError(try table(20, -1))
        XCTAssertThrowsError(try pages(try document(try Section(blocks: [try table(50, 50)]))), "no room left for the third column")
    }

    func testHeaderDistanceAndBodyStart() throws {
        let margins = try PageMargins(top: Length(centimeters: 4), right: Length(points: 72), bottom: Length(points: 72), left: Length(points: 72))
        func page(_ headerLines: Int, distance: Length? = nil, pushes: Bool = true) throws -> [Piece] {
            let header = HeaderFooter(blocks: (1...headerLines).map { Paragraph(TextRun(text: "H\($0)")) })
            let section = try Section(
                blocks: [Paragraph(TextRun(text: "BODY"))], margins: margins, header: header,
                headerDistance: distance, headerPushesBody: pushes)
            return try pages(try document(section))[0]
        }
        func y(_ page: [Piece], _ text: String) throws -> Double { try XCTUnwrap(page.first { $0.text == text }, text).y }

        // N7: the header starts at its distance from the top edge.
        let defaultTop = try y(try page(1), "H1")
        let near = try y(try page(1, distance: try Length(centimeters: 1.25)), "H1")
        XCTAssertEqual(near - defaultTop, 36 - (try Length(centimeters: 1.25)).points, accuracy: 0.01, "a 1.25 cm distance lifts the header")

        // N5: a header taller than the top margin pushes the body, unless headerPushesBody is false.
        let bodyAtMargin = try y(try page(1), "BODY")
        XCTAssertLessThan(try y(try page(8), "BODY"), bodyAtMargin - 10, "by default a tall header pushes the body down")
        XCTAssertEqual(try y(try page(8, pushes: false), "BODY"), bodyAtMargin, accuracy: 0.01, "without pushing, the body stays")

        let section = try Section(
            blocks: [Paragraph(TextRun(text: "BODY"))], headerDistance: try Length(centimeters: 1.25),
            footerDistance: try Length(points: 20), headerPushesBody: false)
        var docx: [UInt8] = []
        let written = try DocxDocumentWriter.write(try document(section), to: &docx)
        XCTAssertTrue(written.warnings.contains { $0.message.contains("does not push the body") }, "DOCX reports headerPushesBody = false")
        let read = try DocxDocumentReader.read(docx).document.sections[0]
        XCTAssertEqual(try XCTUnwrap(read.headerDistance).points, (try Length(centimeters: 1.25)).points, accuracy: 0.05)
        XCTAssertEqual(read.footerDistance?.points, 20)
        var plain: [UInt8] = []
        _ = try DocxDocumentWriter.write(try document(try Section(blocks: [Paragraph(TextRun(text: "x"))])), to: &plain)
        XCTAssertNil(try DocxDocumentReader.read(plain).document.sections[0].headerDistance, "Word's 0.5 in default reads as nil")
        var odt: [UInt8] = []
        XCTAssertTrue(try OdtDocumentWriter.write(try document(section), to: &odt).warnings.contains { $0.message.contains("does not push the body") })
    }

    func testInlineImageStandsOnTheBaseline() throws {
        let ten = try ParagraphStyle(spaceAfter: .zero, fontSize: Length(points: 10))
        let tenRight = try ParagraphStyle(alignment: .right, spaceAfter: .zero, fontSize: Length(points: 10))
        let picture = try InlineImage(TestPng.rgb(4, 4), mediaType: .png, width: Length(points: 100), height: Length(points: 227.2))
        func paragraph(_ text: String) -> Paragraph { Paragraph(inlines: [TextRun(text: text)], style: ten) }
        let mixed = Paragraph(inlines: [TextRun(text: "A "), picture, TextRun(text: " B")], style: tenRight)
        func sheet(_ middle: Paragraph) throws -> (gap: Double, content: String, pieces: [Piece]) {
            let doc = try document(try Section(blocks: [paragraph("TOP"), middle, paragraph("NEXT")]))
            var pdf: [UInt8] = []
            _ = try PdfDocumentWriter.write(doc, to: &pdf)
            let pieces = try pages(doc)[0]
            let gap = try XCTUnwrap(pieces.first { $0.text == "TOP" }).y - XCTUnwrap(pieces.first { $0.text == "NEXT" }).y
            return (gap, PdfStreams.decompressEach(pdf).first { $0.contains(" Do") } ?? "", pieces)
        }
        let text = try sheet(paragraph("MID"))
        let image = try sheet(mixed)
        // Line gap, image and descent: 227.2 pt more than a text line, less the 9.05 pt ascent of 10 pt Helvetica.
        XCTAssertEqual(image.gap - text.gap, 227.2 - 9.05, accuracy: 0.02, "the image line is 218.15 pt higher than a text line")

        // The image's bottom stands on the baseline of its line, right-aligned with the text around it.
        let regex = try NSRegularExpression(pattern: #"([\d.]+) 0 0 ([\d.]+) (-?[\d.]+) (-?[\d.]+) cm\s*/\w+ Do"#)
        let match = try XCTUnwrap(regex.firstMatch(in: image.content, range: NSRange(image.content.startIndex..., in: image.content)))
        let draw = (1...4).map { Double(image.content[Range(match.range(at: $0), in: image.content)!])! }
        XCTAssertEqual(draw[0], 100, accuracy: 0.01)
        XCTAssertEqual(draw[1], 227.2, accuracy: 0.01, "the image is drawn at its size")
        let b = try XCTUnwrap(image.pieces.first { $0.text == "B" })
        XCTAssertEqual(draw[3], b.y, accuracy: 0.01, "the image's bottom is on the text's baseline")
        XCTAssertGreaterThan(b.x, draw[2] + 100, "text, image and text follow each other in the line")

        // In a table cell the image raises its own line only.
        let table = try TableBlock(rows: [try TableRow(cells: [
            try TableCell(blocks: [paragraph("L1"), Paragraph(inlines: [picture], style: ten), paragraph("L3")]),
            try TableCell(blocks: [paragraph("R1"), paragraph("R2")]),
        ])])
        let cell = try pages(try document(try Section(blocks: [table])))[0]
        func y(_ name: String) throws -> Double { try XCTUnwrap(cell.first { $0.text == name }, name).y }
        let pitch = try y("R1") - y("R2")
        XCTAssertEqual(try y("L1") - y("L3"), 2 * pitch + 227.2 - 9.05, accuracy: 0.02, "only the image line grows, as in a paragraph")

        // An image wider than its cell overflows instead of looping in the line breaker.
        let narrow = try TableBlock(
            rows: [try TableRow(cells: [try TableCell(blocks: [Paragraph(inlines: [TextRun(text: "x "), picture, TextRun(text: " y")])])])],
            columnWidths: [try Length(centimeters: 1)])
        XCTAssertNoThrow(try pages(try document(try Section(blocks: [narrow]))))

        // DOCX: written as wp:inline in a run; read back in its paragraph. A paragraph of a picture alone stays an image block.
        let both = try document(try Section(blocks: [
            Paragraph(inlines: [TextRun(text: "A "), picture, TextRun(text: " B")]),
            try ImageBlock(TestPng.rgb(2, 2), mediaType: .png),
        ]))
        var docx: [UInt8] = []
        _ = try DocxDocumentWriter.write(both, to: &docx)
        let blocks = try DocxDocumentReader.read(docx).document.sections[0].blocks
        let read = try XCTUnwrap(blocks.first as? Paragraph).inlines
        XCTAssertEqual(read.count, 3)
        XCTAssertEqual(try XCTUnwrap((read[1] as? InlineImage)?.image.height).points, 227.2, accuracy: 0.01, "DOCX: the inline image survives in its paragraph")
        XCTAssertEqual(blocks.filter { $0 is ImageBlock }.count, 1, "DOCX: an image block stays an image block")

        // ODT anchors it as a character in the paragraph.
        var odt: [UInt8] = []
        _ = try OdtDocumentWriter.write(both, to: &odt)
        let content = String(decoding: try XCTUnwrap(try ZipReader(odt).read("content.xml")), as: UTF8.self)
        XCTAssertNotNil(content.range(of: #"<text:p[^>]*>(<text:span[^>]*>)?A( |<text:s ?/>)(</text:span>)?<draw:frame[^>]*text:anchor-type="as-char""#,
                                      options: .regularExpression), "ODT: the frame stands in the text, as a character")
    }
}
