import Foundation
import XCTest
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf

/// Port of the .NET `FieldAndTableFixChecks` (Reglet 1.7.2–1.7.4): fields take the run formatting of their paragraph in
/// DOCX; a table without borders, a full set of widths that reaches into the left margin, a width above 100 percent,
/// the empty paragraph after a table at the end of a footer, a header distance larger than the top margin in the PDF,
/// the formatting of the paragraph mark, and columns sized by content.
final class FieldAndTableFixChecks: XCTestCase {
    private func document(_ section: Section) throws -> PortableDocument { try PortableDocument(DocumentMetadata(), sections: [section]) }

    private func table(_ texts: String...) throws -> TableBlock {
        try TableBlock(rows: [try TableRow(cells: try texts.map { try TableCell(blocks: [Paragraph(TextRun(text: $0))]) })])
    }

    private func docx(_ document: PortableDocument) throws -> [UInt8] {
        var bytes: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &bytes)
        return bytes
    }

    /// The text of the first ZIP entry whose name passes the test.
    private func part(_ package: [UInt8], _ name: (String) -> Bool) throws -> String {
        let zip = try ZipReader(package)
        let entry = try XCTUnwrap(zip.allEntries.first { name($0.name) })
        return String(decoding: try zip.read(entry), as: UTF8.self)
    }

    private func body(_ document: PortableDocument) throws -> String { try part(try docx(document)) { $0 == "word/document.xml" } }

    private func matches(_ text: String, _ pattern: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { String(text[Range($0.range, in: text)!]) }
    }

    func testFieldRunsTakeTheParagraphFormat() throws {
        let style = try ParagraphStyle(bold: true, fontFamily: "Arial", fontSize: Length(points: 8))
        let footer = Paragraph(inlines: [TextRun(text: "Page "), PageNumberField(), TextRun(text: " of "), PageCountField()], style: style)
        let xml = try part(try docx(try document(try Section(blocks: [Paragraph(TextRun(text: "Body"))], footer: HeaderFooter(footer))))) {
            $0.hasPrefix("word/footer")
        }
        let runs = try matches(xml, #"<w:r>.*?</w:r>"#).filter { $0.contains("<w:fldChar") || $0.contains("<w:instrText") }
        XCTAssertEqual(runs.count, 6, "two fields of three runs each")
        for run in runs {
            XCTAssertTrue(run.contains(#"w:ascii="Arial""#) && run.contains(#"<w:sz w:val="16" />"#) && run.contains("<w:b />"),
                          "every run of a field carries the paragraph's font, size and bold: \(run)")
        }
        let plain = try body(try document(try Section(blocks: [Paragraph(PageNumberField())])))
        XCTAssertFalse(plain.contains("<w:rPr"), "a field in an unformatted paragraph writes no run properties")
    }

    func testTableWithoutBorders() throws {
        let grid = try body(try document(try Section(blocks: [try table("A", "B")])))
        let gridSides = try matches(try XCTUnwrap(try matches(grid, "<w:tblBorders>.*?</w:tblBorders>").first), #"w:val="\w+""#)
        XCTAssertEqual(gridSides, Array(repeating: #"w:val="single""#, count: 6), "nil keeps the default grid")

        let none = try TableBlock(rows: try table("A").rows, border: ParagraphBorder.none)
        let sides = try matches(try XCTUnwrap(try matches(try body(try document(try Section(blocks: [none]))), "<w:tblBorders>.*?</w:tblBorders>").first),
                                #"w:val="\w+""#)
        XCTAssertEqual(sides, Array(repeating: #"w:val="nil""#, count: 6), "DOCX: ParagraphBorder.none clears all six sides")

        var odt: [UInt8] = []
        _ = try OdtDocumentWriter.write(try document(try Section(blocks: [none])), to: &odt)
        let content = try part(odt) { $0 == "content.xml" }
        let cellStyle = try XCTUnwrap(try matches(content, #"<table:table-cell table:style-name="[^"]+""#).first)
            .components(separatedBy: "\"")[1]
        let properties = try XCTUnwrap(try matches(content, #"<style:style style:name="\#(cellStyle)".*?</style:style>"#).first)
        for side in ["top", "left", "bottom", "right"] {
            XCTAssertTrue(properties.contains(#"fo:border-\#(side)="none""#), "ODT: the cells of a table without borders have none (\(side))")
        }
    }

    func testWidthsReachIntoTheLeftMargin() throws {
        // A4 with 72 pt margins: 451.28 pt of text; the table starts 20 pt into the left margin and is 20 pt wider.
        let rows = try table("A", "B").rows
        let widths = [try Length(points: 200), try Length(points: 271.28)]
        let indented = try TableBlock(rows: rows, columnWidths: widths, leftIndent: Length(points: -20))
        let grid = try matches(try body(try document(try Section(blocks: [indented]))), #"<w:gridCol w:w="\d+""#)
            .map { Int($0.components(separatedBy: "\"")[1])! }
        XCTAssertEqual(grid, [4000, 5426], "the widths are kept, not shrunk")

        let wider = try TableBlock(rows: rows, columnWidths: widths, leftIndent: Length(points: -10))
        let shrunk = try matches(try body(try document(try Section(blocks: [wider]))), #"<w:gridCol w:w="\d+""#)
            .map { Int($0.components(separatedBy: "\"")[1])! }.reduce(0, +)
        XCTAssertEqual(Double(shrunk), 9226, accuracy: 1, "past the margin room the table shrinks to text plus indent")
    }

    func testWidthPercentAboveHundred() throws {
        XCTAssertThrowsError(try TableBlock(rows: [], widthPercent: 600.5))
        let wide = try TableBlock(rows: try table("A", "B").rows, widthPercent: 120)
        let bytes = try docx(try document(try Section(blocks: [wide])))
        XCTAssertTrue(try part(bytes) { $0 == "word/document.xml" }.contains(#"<w:tblW w:w="6000" w:type="pct" />"#), "DOCX: 120 % as 6000 fiftieths")
        let read = try XCTUnwrap(try DocxDocumentReader.read(bytes).document.sections[0].blocks.compactMap { $0 as? TableBlock }.first)
        XCTAssertEqual(read.widthPercent, 120, "DOCX: 120 % is read back")
    }

    func testFooterEndingWithTableGetsAParagraphWithoutHeight() throws {
        let section = try Section(blocks: [Paragraph(TextRun(text: "Body"))], footer: HeaderFooter(try table("A", "B")))
        let footer = try part(try docx(try document(section))) { $0.hasPrefix("word/footer") }
        XCTAssertTrue(footer.hasSuffix(#"</w:tbl><w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="1" w:lineRule="exact" /></w:pPr></w:p></w:ftr>"#),
                      "the closing paragraph after the table has no height")
    }

    /// A package with one part replaced by `content`.
    private func replacePart(_ package: [UInt8], _ name: String, _ content: String) throws -> [UInt8] {
        let source = try ZipReader(package)
        let target = ZipWriter()
        for entry in source.allEntries {
            _ = try target.add(entry.name, entry.name == name ? Array(content.utf8) : try source.read(entry), store: entry.name == "mimetype")
        }
        return target.finalize()
    }

    /// The baseline of every text piece on the first page (the first one of each text).
    private func baselines(_ document: PortableDocument) throws -> [String: Double] { try positions(document, group: 2) }

    /// The x position of every text piece on the first page (the first one of each text).
    private func lefts(_ document: PortableDocument) throws -> [String: Double] { try positions(document, group: 1) }

    private func positions(_ document: PortableDocument, group coordinate: Int) throws -> [String: Double] {
        var pdf: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &pdf)
        let content = PdfStreams.decompressEach(pdf).first { $0.contains(" Tj") } ?? ""
        let regex = try NSRegularExpression(pattern: #"Tf\s*(-?[\d.]+) (-?[\d.]+) Td\s*\(([^)]*)\) Tj"#)
        var result: [String: Double] = [:]
        for match in regex.matches(in: content, range: NSRange(content.startIndex..., in: content)) {
            func group(_ index: Int) -> String { String(content[Range(match.range(at: index), in: content)!]) }
            if result[group(3)] == nil { result[group(3)] = Double(group(coordinate))! }
        }
        return result
    }

    func testHeaderStartsAtItsDistance() throws {
        func page(_ distance: Double) throws -> [String: Double] {
            try baselines(try document(try Section(
                blocks: [Paragraph(TextRun(text: "BODY"))], margins: PageMargins(Length(points: 72)),
                header: HeaderFooter(Paragraph(TextRun(text: "HDR"))), headerDistance: Length(points: distance))))
        }
        let near = try page(36), far = try page(100)
        let nearHeader = try XCTUnwrap(near["HDR"]), farHeader = try XCTUnwrap(far["HDR"])
        let nearBody = try XCTUnwrap(near["BODY"]), farBody = try XCTUnwrap(far["BODY"])
        XCTAssertEqual(nearHeader - farHeader, 64, accuracy: 0.01, "the header moves down by the extra distance")
        XCTAssertTrue(farBody < farHeader - 10 && farBody < 841.89 - 100, "the body starts below the header (\(farBody))")
        XCTAssertGreaterThan(nearBody, farBody, "a header within the margin leaves the body at the margin")
    }

    func testParagraphMarkSetsTheHeight() throws {
        func gap(_ middle: Paragraph) throws -> Double {
            let lines = try baselines(try document(try Section(blocks: [Paragraph(TextRun(text: "TOP")), middle, Paragraph(TextRun(text: "END"))])))
            return try XCTUnwrap(lines["TOP"]) - XCTUnwrap(lines["END"])
        }
        let thirty = try Length(points: 30)
        let plain = try gap(Paragraph(inlines: []))
        XCTAssertEqual(try gap(Paragraph(try TextRun(text: "", fontSize: Length(points: 40)))), plain, accuracy: 0.01,
                       "an empty run does not size an empty paragraph; its mark does")
        let bigMark = try gap(Paragraph(inlines: [], style: try ParagraphStyle(markFontSize: thirty)))
        XCTAssertGreaterThan(bigMark, plain + 15, "a 30 pt mark makes the empty paragraph taller")

        let smallText = try TextRun(text: "small", fontSize: Length(points: 6))
        // Word: a line with text takes its height from its runs, the mark only sizes an empty paragraph.
        XCTAssertEqual(try gap(Paragraph(inlines: [smallText], style: try ParagraphStyle(markFontSize: thirty))),
                       try gap(Paragraph(smallText)), accuracy: 0.01, "the mark does not raise a line with text")

        let markStyle = try ParagraphStyle(markFontFamily: "Arial", markFontSize: thirty)
        let marked = try body(try document(try Section(blocks: [Paragraph(inlines: [], style: markStyle)])))
        let markProperties = try XCTUnwrap(try matches(marked, "<w:pPr>.*?</w:pPr>").first)
        XCTAssertTrue(markProperties.contains("<w:rPr>") && markProperties.contains(#"w:ascii="Arial""#)
                      && markProperties.contains(#"<w:sz w:val="60" />"#), "DOCX: the mark is written as w:pPr/w:rPr: \(markProperties)")
        let bytes = try docx(try document(try Section(blocks: [Paragraph(inlines: [TextRun(text: "M")], style: markStyle)])))
        let read = try XCTUnwrap(try DocxDocumentReader.read(bytes).document.sections[0].blocks.first as? Paragraph)
        XCTAssertEqual(read.style.markFontSize, thirty, "DOCX: the mark size is read back")
        XCTAssertEqual(read.style.markFontFamily, "Arial", "DOCX: the mark font is read back")

        let sized = try body(try document(try Section(blocks: [Paragraph(inlines: [], style: try ParagraphStyle(fontSize: Length(points: 8)))])))
        XCTAssertTrue(try XCTUnwrap(try matches(sized, "<w:pPr>.*?</w:pPr>").first).contains(#"<w:rPr><w:sz w:val="16" />"#),
                      "DOCX: without its own font the mark takes the paragraph's, as the PDF does")
        XCTAssertThrowsError(try ParagraphStyle(markFontSize: Length(points: 0)), "a mark size must be positive")
    }

    func testAutoFitDistribution() {
        func same(_ actual: [Double], _ expected: [Double]) -> Bool {
            actual.count == expected.count && zip(actual, expected).allSatisfy { abs($0 - $1) < 1e-9 }
        }
        XCTAssertTrue(same(TableLayout.autoFitWidths([10, 20], [30, 40], available: 100, fill: false), [30, 40]), "room for all: each column takes its maximum")
        XCTAssertTrue(same(TableLayout.autoFitWidths([10, 20], [30, 40], available: 140, fill: true), [60, 80]), "a filled table stretches the maximums")
        XCTAssertTrue(same(TableLayout.autoFitWidths([10, 20], [30, 120], available: 70, fill: false), [10 + 20 / 3.0, 20 + 100 / 3.0]),
                      "between: the rest goes by what each still wants")
        XCTAssertTrue(same(TableLayout.autoFitWidths([60, 40], [80, 90], available: 50, fill: false), [30, 20]), "too narrow: the minimums shrink in proportion")
        XCTAssertTrue(same(TableLayout.autoFitWidths([0, 0], [0, 0], available: 50, fill: false), [25, 25]), "without content: equal columns")
    }

    func testAutoFitTable() throws {
        func sheet(_ autoFit: Bool, percent: Double? = nil) throws -> TableBlock {
            try TableBlock(rows: try table("ID", "A long description of the article", "END").rows, widthPercent: percent, autoFit: autoFit)
        }
        func x(_ table: TableBlock, _ text: String) throws -> Double { try XCTUnwrap(try lefts(try document(try Section(blocks: [table])))[text], text) }
        let equal = try x(try sheet(false), "END")
        let fitted = try x(try sheet(true), "END")
        XCTAssertLessThan(try x(try sheet(true), "A"), try x(try sheet(false), "A") - 50, "the short first column gets narrow")
        XCTAssertLessThan(fitted, equal, "the table is only as wide as its content")
        XCTAssertGreaterThan(try x(try sheet(true, percent: 100), "END"), fitted, "with a width percent the table fills it")

        let xml = try body(try document(try Section(blocks: [try sheet(true)])))
        XCTAssertTrue(xml.contains(#"<w:tblLayout w:type="autofit" />"#), "DOCX: automatic layout")
        let cellWidths = try matches(xml, "<w:tcW [^>]*/>")
        XCTAssertEqual(cellWidths, Array(repeating: #"<w:tcW w:w="0" w:type="auto" />"#, count: 3), "DOCX: automatic cell widths")

        let read = try XCTUnwrap(try DocxDocumentReader.read(try docx(try document(try Section(blocks: [try sheet(true)]))))
            .document.sections[0].blocks.compactMap { $0 as? TableBlock }.first)
        XCTAssertTrue(read.autoFit && read.columnWidths == nil, "DOCX: AutoFit is read back")

        var odt: [UInt8] = []
        let result = try OdtDocumentWriter.write(try document(try Section(blocks: [try sheet(true)])), to: &odt)
        XCTAssertTrue(result.warnings.contains { $0.message.contains("AutoFit") }, "ODT reports AutoFit")
    }

    /// The last line of a paragraph beside a square-wrapped picture starts at the margin once the picture has ended,
    /// also when it holds a single word placed right after a wrap (.NET d950e0d).
    func testLastLineBelowAPictureStartsAtTheMargin() throws {
        let png = Array(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!)
        let picture = try ImageBlock(png, mediaType: .png, width: Length(points: 100), height: Length(points: 40), wrap: .square)
        for words in 30...60 {
            let text = (0..<words).map { "w\($0)" }.joined(separator: " ")
            var pdf: [UInt8] = []
            _ = try PdfDocumentWriter.write(try document(try Section(blocks: [picture, Paragraph(TextRun(text: text))])), to: &pdf)
            let content = PdfStreams.decompressEach(pdf).first { $0.contains(" Tj") } ?? ""
            let placement = try XCTUnwrap(try matches(content, #"100 0 0 40 [\d.]+ [\d.]+ cm"#).first)
            let bottom = try XCTUnwrap(Double(placement.split(separator: " ")[5]))
            var starts: [Double: Double] = [:]
            let regex = try NSRegularExpression(pattern: #"Tf\s*(-?[\d.]+) (-?[\d.]+) Td\s*\((w\d+)\) Tj"#)
            for match in regex.matches(in: content, range: NSRange(content.startIndex..., in: content)) {
                func group(_ index: Int) -> Double { Double(content[Range(match.range(at: index), in: content)!])! }
                if starts[group(2)] == nil { starts[group(2)] = group(1) }
            }
            for (y, x) in starts where y + 12 < bottom {
                XCTAssertEqual(x, 72, accuracy: 0.01, "\(words) words: the line at \(y) below the picture (bottom \(bottom)) starts at the margin")
            }
        }
    }

    /// Word: a minimum row height is for the content, the cells' top and bottom padding comes on top; an exact height
    /// includes it.
    func testMinimumRowHeightLeavesThePaddingOnTop() throws {
        func pitch(_ rule: TableRowHeightRule, _ border: ParagraphBorder = ParagraphBorder.none) throws -> Double {
            let style = try ParagraphStyle(fontFamily: "Arial", fontSize: Length(points: 10))
            let rows = try ["ROWA", "ROWB"].map { text in
                try TableRow(cells: [try TableCell(blocks: [Paragraph(inlines: [try TextRun(text: text, bold: true)], style: style)],
                                                   paddingHorizontal: Length(points: 5.4), paddingVertical: Length(points: 1.2))],
                             height: Length(points: 15), heightRule: rule)
            }
            let lines = try baselines(try document(try Section(blocks: [try TableBlock(rows: rows, border: border)])))
            return try XCTUnwrap(lines["ROWA"]) - XCTUnwrap(lines["ROWB"])
        }
        XCTAssertEqual(try pitch(.atLeast), 17.4, accuracy: 0.01, "a minimum row height is for the content")
        XCTAssertEqual(try pitch(.exactly), 15, accuracy: 0.01, "an exact row height includes the padding")
        XCTAssertEqual(try pitch(.atLeast, try ParagraphBorder(style: .single, width: Length(points: 0.5))), 17.9, accuracy: 0.01,
                       "the border above the row comes on top as well")

        // ODT: min-row-height is the whole row, so the padding and the 0.5 pt grid above go into it, and in the table's last
        // row the grid below too (LibreOffice draws it inside the row); they come off again when read.
        for (rule, attribute, written) in [(TableRowHeightRule.atLeast, "min-row-height", "18.4pt"), (.exactly, "row-height", "15pt")] {
            let row = try TableRow(cells: [try TableCell(blocks: [Paragraph(TextRun(text: "R"))], paddingHorizontal: Length(points: 5.4),
                                                         paddingVertical: Length(points: 1.2))], height: Length(points: 15), heightRule: rule)
            var odt: [UInt8] = []
            _ = try OdtDocumentWriter.write(try document(try Section(blocks: [try TableBlock(rows: [row])])), to: &odt)
            XCTAssertTrue(try part(odt) { $0 == "content.xml" }.contains("style:\(attribute)=\"\(written)\""), "ODT: \(rule) writes \(attribute) \(written)")
            let read = try XCTUnwrap(try OdtDocumentReader.read(odt).document.sections[0].blocks.first as? TableBlock).rows[0]
            XCTAssertEqual(read.height, try Length(points: 15), "ODT: \(rule) 15 pt is read back")
            XCTAssertEqual(read.heightRule, rule)
        }
    }

    /// Outside a fixed layout a column widens to its longest word, as Word's automatic layout does; a fixed layout breaks
    /// inside the word. "Material" in Arial 9 pt bold is 34 pt wide, the column leaves 30.95 pt.
    func testColumnWidensToItsLongestWord() throws {
        func lines(_ fixed: Bool) throws -> [String: Double] {
            let style = try ParagraphStyle(fontFamily: "Arial", fontSize: Length(points: 9))
            func cell(_ text: String) throws -> TableCell {
                try TableCell(blocks: [Paragraph(inlines: [try TextRun(text: text, bold: true)], style: style)], paddingHorizontal: Length(points: 1.2))
            }
            let table = try TableBlock(
                rows: [try TableRow(cells: [try cell("Material Group"), try cell("Description"), try cell("Amount")])],
                columnWidths: [try Length(points: 33.35), try Length(points: 300), try Length(points: 118.25)],
                widthPercent: 100, fixedColumnWidths: fixed)
            return try baselines(try document(try Section(blocks: [table])))
        }
        let automatic = try lines(false)
        XCTAssertNotNil(automatic["Group"])
        XCTAssertGreaterThan(try XCTUnwrap(automatic["Material"], "\(automatic.keys)"), try XCTUnwrap(automatic["Group"]),
                             "automatic layout: the column widens and breaks between the words")
        XCTAssertNil(try lines(true)["Material"], "fixed layout: the word breaks inside")
    }

    /// The number of page objects of a PDF (an empty page has no content stream).
    private func pageCount(_ section: Section) throws -> Int {
        var pdf: [UInt8] = []
        _ = try PdfDocumentWriter.write(try document(section), to: &pdf)
        return try matches(String(decoding: pdf, as: UTF8.self), #"/Type\s*/Page(?!s)"#).count
    }

    /// Three exact 20 pt rows on a page with 60 pt of text area plus `extra`.
    private func exactRows(_ extra: Double, _ border: ParagraphBorder) throws -> Section {
        let rows = try ["R1", "R2", "R3"].map { try TableRow(cells: [TableCell($0)], height: Length(points: 20), heightRule: .exactly) }
        return try Section(blocks: [try TableBlock(rows: rows, border: border)],
                           pageSize: PageSize(width: Length(points: 300), height: Length(points: 132 + extra)),
                           margins: PageMargins(Length(points: 36)))
    }

    /// A row that ends on a page needs room for its bottom border, as in Word (.NET 1b0494d).
    func testBottomBorderCountsWhenARowFits() throws {
        XCTAssertEqual(try pageCount(try exactRows(0.3, try ParagraphBorder(style: .single, width: Length(points: 0.625)))), 2,
                       "a 0.625 pt bottom border does not fit into 0.3 pt")
        XCTAssertEqual(try pageCount(try exactRows(0.3, try ParagraphBorder(style: .single, width: Length(points: 0.25)))), 1,
                       "a 0.25 pt one does")
    }

    func testOtherColumnsGiveEqualShares() {
        // Word takes the room for a widened column in equal parts from every other column, whatever its width.
        let even = TableLayout.widenToMinimums([40, 100, 200, 60], [50, 0, 0, 0])
        XCTAssertEqual(even[0], 50)
        XCTAssertEqual(even[1], 100 - 10 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(even[2], 200 - 10 / 3.0, accuracy: 1e-9, "equal shares from the other columns")
        // A column that reaches its own minimum stops giving, the others give the rest.
        XCTAssertEqual(TableLayout.widenToMinimums([40, 100, 200, 61], [70, 99, 0, 60]), [70, 99, 172, 60])
    }

    /// A body that ends with a table gets a paragraph one twip high: in DOCX, read back as nothing, and in the PDF, where
    /// it starts a page after a table that fills the page (.NET 1b0494d).
    func testTableAtTheEndGetsAClosingParagraph() throws {
        let body = try part(try docx(try document(try Section(blocks: [try table("A")])))) { $0 == "word/document.xml" }
        XCTAssertTrue(body.contains(#"</w:tbl><w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="1" w:lineRule="exact" /></w:pPr></w:p><w:sectPr"#),
                      "DOCX: a closing paragraph without height follows the table")
        let read = try DocxDocumentReader.read(try docx(try document(try Section(blocks: [try table("A")])))).document.sections[0].blocks
        XCTAssertTrue(read.count == 1 && read[0] is TableBlock, "DOCX: the closing paragraph is not read as a block")
        let afterParagraph = try part(try docx(try document(try Section(blocks: [try table("A"), Paragraph(TextRun(text: "P"))])))) { $0 == "word/document.xml" }
        XCTAssertTrue(afterParagraph.contains("<w:t>P</w:t></w:r></w:p><w:sectPr"), "DOCX: a body ending with a paragraph gets none")
        XCTAssertEqual(try pageCount(try exactRows(0, ParagraphBorder.none)), 2, "PDF: the closing paragraph after a full page starts a page")
        XCTAssertEqual(try pageCount(try exactRows(0.1, ParagraphBorder.none)), 1, "PDF: with room left it stays on the page")
    }

    /// The distance between the baselines of the second and third row (the first has no border above it).
    private func rowPitch(_ row: (String) throws -> TableRow, _ border: ParagraphBorder, _ defaults: DocumentDefaults? = nil) throws -> Double {
        var document = try document(try Section(blocks: [try TableBlock(rows: [try row("ROWA"), try row("ROWB"), try row("ROWC")], border: border)]))
        if let defaults { document = try PortableDocument(document.metadata, sections: document.sections, defaults: defaults) }
        let lines = try baselines(document)
        return try XCTUnwrap(lines["ROWB"]) - XCTUnwrap(lines["ROWC"])
    }

    /// Word draws a cell's own border inside a minimum row; only the table's grid above comes on top (.NET 10ac5b4).
    func testCellBorderStaysInsideAMinimumRow() throws {
        func row(_ text: String) throws -> TableRow {
            try TableRow(cells: [try TableCell(blocks: [Paragraph(TextRun(text: text))],
                                               paddingHorizontal: Length(points: 5.4), paddingVertical: Length(points: 1.2),
                                               borders: ParagraphBorders(bottom: try ParagraphBorder(style: .single, width: Length(points: 0.625))))],
                         height: Length(points: 34.5), heightRule: .atLeast)
        }
        XCTAssertEqual(try rowPitch(row, ParagraphBorder.none), 36.9, accuracy: 0.01, "a cell's own border stays inside a minimum row")
        XCTAssertEqual(try rowPitch(row, try ParagraphBorder(style: .single, width: Length(points: 0.5))), 37.4, accuracy: 0.01,
                       "the table's grid above the row comes on top")
    }

    /// Word: no grid, rows without a height, cells with their own 0.625 pt bottom border: the border stays inside the row.
    func testCellBorderStaysInsideAnAutomaticRow() throws {
        let arial = try DocumentDefaults(fontFamily: "Arial", fontSize: Length(points: 9))
        func row(_ borders: ParagraphBorders?) -> (String) throws -> TableRow {
            { text in
                try TableRow(cells: [try TableCell(blocks: [Paragraph(TextRun(text: text))],
                                                   paddingHorizontal: Length(points: 5.4), paddingVertical: Length(points: 1.2),
                                                   borders: borders)])
            }
        }
        let bordered = try rowPitch(row(ParagraphBorders(bottom: try ParagraphBorder(style: .single, width: Length(points: 0.625)))),
                                    ParagraphBorder.none, arial)
        XCTAssertEqual(bordered, try rowPitch(row(nil), ParagraphBorder.none, arial), accuracy: 0.01,
                       "a cell's own border stays inside an automatic row")
    }

    /// Word: exactly 21 pt, lines of 6 pt and 10 pt Arial: the baselines are 21 pt apart and 16.8 pt below the top of
    /// each line, whatever the size.
    func testExactLinesShareTheirBaseline() throws {
        let style = try ParagraphStyle(lineSpacing: LineSpacing.exactly(Length(points: 21)), fontFamily: "Arial")
        func address() throws -> Paragraph {
            Paragraph(inlines: [try TextRun(text: "LINEA\n", fontSize: Length(points: 6)),
                                try TextRun(text: "LINEB\nLINEC", fontSize: Length(points: 10))], style: style)
        }
        let margins = try PageMargins(Length(points: 50))
        let page = try baselines(try document(try Section(blocks: [try address()], margins: margins)))
        let top = PageSize.a4.height.points - 50
        XCTAssertEqual(top - (page["LINEA"] ?? 0), 16.8, accuracy: 0.01, "the 6 pt line's baseline lies 16.8 pt below the top")
        XCTAssertEqual((page["LINEA"] ?? 0) - (page["LINEB"] ?? 0), 21, accuracy: 0.01)
        XCTAssertEqual((page["LINEB"] ?? 0) - (page["LINEC"] ?? 0), 21, accuracy: 0.01, "the baselines are 21 pt apart")
        let table = try TableBlock(rows: [try TableRow(cells: [try TableCell(blocks: [try address()])])])
        let cell = try baselines(try document(try Section(blocks: [table], margins: margins)))
        XCTAssertEqual((cell["LINEA"] ?? 0) - (cell["LINEB"] ?? 0), 21, accuracy: 0.01, "in a cell as well")
    }

    /// Word: a line of at least 30 pt with smaller text puts the extra room above the text; the baseline sits at the foot
    /// of the line, and the lines are 30 pt apart.
    func testMinimumLineHeightAddsRoomAboveTheText() throws {
        func lines(_ spacing: LineSpacing?, inCell: Bool) throws -> [String: Double] {
            let paragraph = Paragraph(inlines: [try TextRun(text: "LINEA\nLINEB", bold: true)],
                                      style: try ParagraphStyle(spaceBefore: .zero, lineSpacing: spacing))
            let block: Block = inCell ? try TableBlock(rows: [try TableRow(cells: [try TableCell(blocks: [paragraph])])]) : paragraph
            return try baselines(try document(try Section(blocks: [block], margins: PageMargins(Length(points: 50)))))
        }
        for inCell in [false, true] {
            let plain = try lines(nil, inCell: inCell)
            let natural = (plain["LINEA"] ?? 0) - (plain["LINEB"] ?? 0)
            let atLeast = try lines(try LineSpacing.atLeast(Length(points: 30)), inCell: inCell)
            XCTAssertEqual((plain["LINEA"] ?? 0) - (atLeast["LINEA"] ?? 0), 30 - natural, accuracy: 0.01,
                           "in a cell \(inCell): the first baseline moves down by the extra room")
            XCTAssertEqual((atLeast["LINEA"] ?? 0) - (atLeast["LINEB"] ?? 0), 30, accuracy: 0.01, "in a cell \(inCell): 30 pt apart")
        }
    }

    /// Word: a 9 pt run in a 10 pt document; the row is as high as the 9 pt line, not as the 10 pt mark (.NET 10ac5b4).
    func testRowLineHeightComesFromTheRuns() throws {
        let arial = try DocumentDefaults(fontFamily: "Arial", fontSize: Length(points: 10))
        func row(_ size: Double) -> (String) throws -> TableRow {
            { text in
                try TableRow(cells: [try TableCell(blocks: [Paragraph(try TextRun(text: text, fontSize: Length(points: size)))],
                                                   paddingHorizontal: Length(points: 5.4), paddingVertical: Length(points: 1.2))])
            }
        }
        let nine = try rowPitch(row(9), ParagraphBorder.none, arial) - 2.4
        let ten = try rowPitch(row(10), ParagraphBorder.none, arial) - 2.4
        XCTAssertEqual(nine, ten * 0.9, accuracy: 0.01, "a 9 pt line is 9/10 of a 10 pt one beside a 10 pt mark")
    }

    /// Audit findings (.NET 10ac5b4): inner lines cleared alone keep the outer border; an index needs no closing
    /// paragraph; only the last of repeated ODT rows counts the border below.
    func testAuditFindings() throws {
        var bytes = try docx(try document(try Section(blocks: [try table("A")])))
        var xml = try part(bytes) { $0 == "word/document.xml" }
        let start = try XCTUnwrap(xml.range(of: "<w:tblBorders>")), end = try XCTUnwrap(xml.range(of: "</w:tblBorders>"))
        xml.replaceSubrange(start.upperBound..<end.lowerBound, with: #"<w:insideH w:val="nil" /><w:insideV w:val="nil" />"#)
        bytes = try replacePart(bytes, "word/document.xml", xml)
        let innerOnly = try XCTUnwrap(try DocxDocumentReader.read(bytes).document.sections[0].blocks.first as? TableBlock)
        XCTAssertNotEqual(innerOnly.border, ParagraphBorder.none, "DOCX: inner lines cleared alone keep the outer border")

        let toc = try DocxDocumentReader.read(try docx(try document(try Section(blocks: [
            Heading(.level1, inlines: [TextRun(text: "T")]), try TableOfContents()])))).document.sections[0].blocks
        XCTAssertFalse((toc.last as? Paragraph)?.inlines.isEmpty ?? false, "DOCX: no empty paragraph after a closing index")

        var odt: [UInt8] = []
        _ = try OdtDocumentWriter.write(try document(try Section(blocks: [try TableBlock(rows: [
            try TableRow(cells: [TableCell("R")], height: Length(points: 15), heightRule: .atLeast)])])), to: &odt)
        let content = try part(odt) { $0 == "content.xml" }.replacingOccurrences(of: "<table:table-row ", with: #"<table:table-row table:number-rows-repeated="3" "#)
        odt = try replacePart(odt, "content.xml", content)
        let heights = try XCTUnwrap(try OdtDocumentReader.read(odt).document.sections[0].blocks.first as? TableBlock).rows.map { $0.height?.points }
        XCTAssertEqual(heights, [15.5, 15.5, 15], "ODT: only the last repeated row loses the border below")
    }

    /// Word (compatibility mode 15) keeps the space before after a section break and a hard page or column break; only
    /// the flow drops it (.NET c070695, column break in the commit after it).
    func testSpaceBeforeStaysAfterBreaks() throws {
        func paragraph(_ text: String, _ before: Double, breakBefore: Bool = false) throws -> Paragraph {
            Paragraph(inlines: [TextRun(text: text)], style: try ParagraphStyle(spaceBefore: Length(points: before), pageBreakBefore: breakBefore))
        }
        func top(_ before: Double, _ make: (Double) throws -> [Section]) throws -> Double {
            let document = try PortableDocument(DocumentMetadata(), sections: try make(before))
            var pdf: [UInt8] = []
            _ = try PdfDocumentWriter.write(document, to: &pdf)
            let content = PdfStreams.decompressEach(pdf).filter { $0.contains("(TARGET) Tj") }.first ?? ""
            let match = try XCTUnwrap(try matches(content, #"-?[\d.]+ (-?[\d.]+) Td\s*\(TARGET\) Tj"#).first)
            return try XCTUnwrap(Double(match.split(separator: " ")[1]))
        }
        let cases: [(String, (Double) throws -> [Section])] = [
            ("section break", { [try Section(blocks: [Paragraph(TextRun(text: "one"))]), try Section(blocks: [try paragraph("TARGET", $0)])] }),
            ("page break", { [try Section(blocks: [Paragraph(TextRun(text: "one")), PageBreak(), try paragraph("TARGET", $0)])] }),
            ("page break before", { [try Section(blocks: [Paragraph(TextRun(text: "one")), try paragraph("TARGET", $0, breakBefore: true)])] }),
            ("column break", { [try Section(blocks: [Paragraph(TextRun(text: "one")), ColumnBreak(), try paragraph("TARGET", $0)], textColumns: 2)] }),
        ]
        for (name, make) in cases {
            XCTAssertEqual(try top(0, make) - top(6, make), 6, accuracy: 0.01, "the space before stays after a \(name)")
        }
    }

    /// A table without rows shows in no format; every writer says so once (.NET 28ed850).
    func testEmptyTableIsReported() throws {
        let document = try document(try Section(blocks: [Paragraph(TextRun(text: "Annex")), try TableBlock(rows: []), try TableBlock(rows: [])]))
        var bytes: [UInt8] = []
        XCTAssertEqual(try DocxDocumentWriter.write(document, to: &bytes).warnings.filter { $0.message.contains("table without rows") }.count, 1, "DOCX")
        XCTAssertEqual(try OdtDocumentWriter.write(document, to: &bytes).warnings.filter { $0.message.contains("table without rows") }.count, 1, "ODT")
        XCTAssertEqual(try PdfDocumentWriter.write(document, to: &bytes).warnings.filter { $0.message.contains("table without rows") }.count, 1, "PDF")
        XCTAssertFalse(try DocxDocumentWriter.write(try self.document(try Section(blocks: [try table("A")])), to: &bytes).warnings
            .contains { $0.message.contains("table without rows") }, "a table with rows is not reported")
    }
}
