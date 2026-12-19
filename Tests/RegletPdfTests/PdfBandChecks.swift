import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf

/// Port of the .NET `PdfBandChecks` and `PdfTemplateChecks` suites: headers and
/// footers with the full block layout, page decoration and field resolution.
final class PdfBandChecks: XCTestCase {
    func testGeneralFieldsAndBookmarkText() throws {
        let paragraph = Paragraph(inlines: [try Bookmark(name: "Target"), TextRun(text: "source"),
                                             try BookmarkEnd(name: "Target"), TextRun(text: " "),
                                             try Field(instruction: "REF Target"), TextRun(text: " "),
                                             try Field(instruction: "NUMPAGES")])
        let document = try PortableDocument(DocumentMetadata(), Section(paragraph))
        let (pdf, _) = try write(document)
        let text = try PdfDocumentReader.readPageTexts(pdf).joined()
        XCTAssertTrue(text.contains("source"))
        XCTAssertGreaterThanOrEqual(text.components(separatedBy: "source").count - 1, 2)
        XCTAssertTrue(text.contains("1"))
    }

    func testGeneralSequenceFieldsCountOncePerOccurrence() throws {
        let paragraph = Paragraph(inlines: [try Field(instruction: "SEQ Figure"), TextRun(text: ","),
                                             try Field(instruction: "SEQ Figure")])
        let (pdf, _) = try write(PortableDocument(DocumentMetadata(), Section(paragraph)))
        let text = try PdfDocumentReader.readPageTexts(pdf).joined()
        XCTAssertTrue(text.contains("1,2"), text)
    }
    private func write(_ document: PortableDocument, _ options: PdfWriteOptions = .default) throws -> ([UInt8], WriteResult) {
        var output: [UInt8] = []
        let result = try PdfDocumentWriter.write(document, to: &output, options: options)
        return (output, result)
    }

    private func count(_ text: String, _ needle: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    private func png(width: Int, height: Int, alpha: Bool = false) -> [UInt8] {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var ihdr = [UInt8](repeating: 0, count: 13)
        ihdr[0] = UInt8((width >> 24) & 0xFF); ihdr[1] = UInt8((width >> 16) & 0xFF)
        ihdr[2] = UInt8((width >> 8) & 0xFF); ihdr[3] = UInt8(width & 0xFF)
        ihdr[4] = UInt8((height >> 24) & 0xFF); ihdr[5] = UInt8((height >> 16) & 0xFF)
        ihdr[6] = UInt8((height >> 8) & 0xFF); ihdr[7] = UInt8(height & 0xFF)
        ihdr[8] = 8; ihdr[9] = alpha ? 6 : 2
        appendChunk(&bytes, "IHDR", ihdr)

        var raw: [UInt8] = []
        for _ in 0..<height {
            raw.append(0)
            for x in 0..<width {
                raw.append(contentsOf: [200, 0, 0] + (alpha ? [x < width / 2 ? 0 : 255] : []))
            }
        }
        appendChunk(&bytes, "IDAT", try! PdfStreamCompressor.compress(raw))
        appendChunk(&bytes, "IEND", [])
        return bytes
    }

    private func appendChunk(_ target: inout [UInt8], _ type: String, _ data: [UInt8]) {
        let length = data.count
        target.append(UInt8((length >> 24) & 0xFF)); target.append(UInt8((length >> 16) & 0xFF))
        target.append(UInt8((length >> 8) & 0xFF)); target.append(UInt8(length & 0xFF))
        target.append(contentsOf: Array(type.utf8))
        target.append(contentsOf: data)
        target.append(contentsOf: [0, 0, 0, 0])
    }

    private func baseline(_ content: String, _ text: String) -> Double? {
        let pattern = #"([0-9.]+) ([0-9.]+) Td\n\("# + NSRegularExpression.escapedPattern(for: text) + #"\) Tj"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(content.startIndex..., in: content)
        guard let match = regex.firstMatch(in: content, range: range) else { return nil }
        guard let yRange = Range(match.range(at: 2), in: content) else { return nil }
        return Double(content[yRange])
    }

    func testColumnsStartBelowAContinuousBreak() throws {
        // A headline across the page, then a continuous section in two columns: both columns start below the headline
        // (the right one used to start at the top of the page and overlapped it).
        let head = try Section(blocks: [Paragraph(TextRun(text: "Kopfzeile des Artikels")),
                                        Paragraph(TextRun(text: "Vorspann über die ganze Breite."))])
        let words = Array(repeating: "wort", count: 60).joined(separator: " ")
        let columns = try Section(blocks: (0..<12).map { Paragraph(TextRun(text: String(format: "Spalte%02d ", $0) + words)) },
                                  textColumns: 2, startType: .continuous)
        let (pdf, _) = try write(PortableDocument(DocumentMetadata(), sections: [head, columns]))
        let page = PdfStreams.decompress(pdf)
        let below = try XCTUnwrap(position(page, "Vorspann")).y
        // Every text line in the right column, including the continuation of a paragraph at its top.
        let regex = try NSRegularExpression(pattern: #"([0-9.]+) ([0-9.]+) Td\n\("#)
        let right = regex.matches(in: page, range: NSRange(page.startIndex..., in: page)).compactMap { match -> Double? in
            guard let x = Double(page[Range(match.range(at: 1), in: page)!]), x > 280 else { return nil }
            return Double(page[Range(match.range(at: 2), in: page)!])
        }
        XCTAssertFalse(right.isEmpty, "some text reaches the right column on the first page")
        XCTAssertTrue(right.allSatisfy { $0 < below }, "the right column starts below the full-width text: \(right.max() ?? 0) vs \(below)")
    }

    private func position(_ content: String, _ prefix: String) -> (x: Double, y: Double)? {
        let pattern = #"([0-9.]+) ([0-9.]+) Td\n\("# + NSRegularExpression.escapedPattern(for: prefix)
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)),
              let x = Range(match.range(at: 1), in: content), let y = Range(match.range(at: 2), in: content) else { return nil }
        return (Double(content[x])!, Double(content[y])!)
    }

    func testSectionStartsAndLineNumbering() throws {
        let first = try Section(blocks: [Paragraph(TextRun(text: "Erster"))],
                                lineNumbering: LineNumbering())
        let second = try Section(blocks: [Paragraph(TextRun(text: "Zweiter"))], startType: .continuous)
        let third = try Section(blocks: [Paragraph(TextRun(text: "Dritter"))], startType: .oddPage)
        let (pdf, _) = try write(PortableDocument(DocumentMetadata(), sections: [first, second, third]))
        let pages = try PdfDocumentReader.readPageTexts(pdf)
        XCTAssertEqual(pages.count, 3)
        XCTAssertTrue(pages[0].contains("Erster"))
        XCTAssertTrue(pages[0].contains("Zweiter"))
        XCTAssertTrue(pages[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertTrue(pages[2].contains("Dritter"))
        XCTAssertTrue(PdfStreams.decompress(pdf).contains("(1) Tj"))
    }

    func testPictureWatermark() throws {
        var options = PdfWriteOptions.default
        options.pageTemplate = PageTemplate(pictureWatermark: try PictureWatermark(
            png(width: 40, height: 20), mediaType: .png, width: Length(points: 100), opacity: 0.25))
        let (pdf, _) = try write(PortableDocumentBuilder().paragraph("Content").build(), options)
        let content = PdfStreams.decompress(pdf)
        XCTAssertTrue(content.contains("100 0 0 50 247.638 395.945 cm"))
        XCTAssertNotNil(content.range(of: #"q\s+/\S+ gs\s+q\s+[^\n]+ cm\s+/\S+ Do\s+Q\s+Q\s+EMC"#,
                                      options: .regularExpression))
        XCTAssertTrue(String(decoding: pdf, as: UTF8.self).contains("/ca 0.25"))
    }

    func testConditionalTableText() throws {
        let style = try TableStyle(name: "Raster", headerRow: TableStyleArea(bold: true),
                                   bandRow: TableStyleArea(italic: true))
        let table = try TableBlock(rows: [TableRow(cells: [TableCell("Kopf")], isHeader: true),
                                          TableRow(cells: [TableCell("Zeile")]),
                                          TableRow(cells: [TableCell("Letzte")])], style: style)
        let (pdf, _) = try write(PortableDocument(DocumentMetadata(), Section(blocks: [table])))
        let text = String(decoding: pdf, as: UTF8.self)
        XCTAssertTrue(text.contains("/BaseFont /Helvetica-Bold"))
        XCTAssertTrue(text.contains("/BaseFont /Helvetica-Oblique"))
    }

    func testRoundedTableCorners() throws {
        let cell = try TableCell(blocks: [Paragraph(TextRun(text: "a"))], background: Color(hex: "EEEEEE"))
        let rows = try [TableRow(cells: [cell, cell]), TableRow(cells: [cell, cell])]
        let table = try TableBlock(rows: rows, border: ParagraphBorder(), cornerRadius: Length(points: 6))
        let (pdf, _) = try write(PortableDocument(DocumentMetadata(), Section(blocks: [table])))
        let content = PdfStreams.decompress(pdf)
        XCTAssertTrue(content.contains("h\nf\n"))
        XCTAssertEqual(count(content, "c\nS\n"), 4)
    }

    func testClampsLargeTableCornerRadii() throws {
        let rows = try [TableRow(cells: [TableCell("a"), TableCell("b")]),
                        TableRow(cells: [TableCell("c"), TableCell("d")])]
        let table = try TableBlock(rows: rows, border: ParagraphBorder(), cornerRadius: Length(points: 1000))
        let (pdf, _) = try write(PortableDocument(DocumentMetadata(), Section(blocks: [table])))
        let content = PdfStreams.decompress(pdf)
        let regex = try NSRegularExpression(pattern: #"(?m)^((?:-?[0-9.]+ ){2,6})(?:m|l|c)$"#)
        let matches = regex.matches(in: content, range: NSRange(content.startIndex..., in: content))
        XCTAssertFalse(matches.isEmpty)
        for match in matches {
            let values = content[try XCTUnwrap(Range(match.range(at: 1), in: content))]
            for value in values.split(separator: " ") {
                let point = try XCTUnwrap(Double(value))
                XCTAssertTrue((0...PageSize.a4.height.points).contains(point))
            }
        }
    }

    func testReportsSvgPictureWatermark() throws {
        var options = PdfWriteOptions.default
        options.pageTemplate = PageTemplate(pictureWatermark: try PictureWatermark(
            Array("<svg/>".utf8), mediaType: .svg))
        let (_, result) = try write(PortableDocumentBuilder().paragraph("Content").build(), options)
        XCTAssertTrue(result.warnings.contains { $0.message.contains("SVG picture watermark") })
    }

    func testSectionAbsorbsFinalPageBreak() throws {
        let first = try Section(blocks: [Paragraph(TextRun(text: "Erster")), PageBreak()])
        for (start, count) in [(SectionStartType.nextPage, 2), (.oddPage, 3), (.continuous, 2)] {
            let second = try Section(blocks: [Paragraph(TextRun(text: "Zweiter"))], startType: start)
            let (pdf, _) = try write(PortableDocument(DocumentMetadata(), sections: [first, second]))
            XCTAssertEqual(try PdfDocumentReader.readPageTexts(pdf).count, count)
        }
    }

    func testPlacesBandsLikeWord() throws {
        let section = try Section(
            blocks: [Paragraph(TextRun(text: "Body"))],
            header: HeaderFooter(Paragraph(TextRun(text: "Head"))),
            footer: HeaderFooter(Paragraph(TextRun(text: "Foot"))))
        let (pdf, _) = try write(try PortableDocument(DocumentMetadata(), section))
        let content = PdfStreams.decompress(pdf)
        let pageHeight = PageSize.a4.height.points

        let head = try XCTUnwrap(baseline(content, "Head"))
        let foot = try XCTUnwrap(baseline(content, "Foot"))
        let body = try XCTUnwrap(baseline(content, "Body"))
        XCTAssertTrue(head < pageHeight - 36 && head > pageHeight - 36 - 14)
        XCTAssertTrue(foot > 36 && foot < 36 + 14)
        XCTAssertTrue(body < pageHeight - 72 && body > pageHeight - 72 - 14)
    }

    func testPushesBodyBelowTallHeader() throws {
        let tall = try ImageBlock(png(width: 4, height: 4), mediaType: .png,
                                  width: try Length(points: 100), height: try Length(points: 100))
        let footer = HeaderFooter(blocks: (1...4).map { Paragraph(TextRun(text: "Line\($0)")) })
        let section = try Section(
            blocks: [Paragraph(TextRun(text: "Body"))],
            header: HeaderFooter(tall), footer: footer)
        let (pdf, _) = try write(try PortableDocument(DocumentMetadata(), section))
        let content = PdfStreams.decompress(pdf)
        let pageHeight = PageSize.a4.height.points
        let body = try XCTUnwrap(baseline(content, "Body"))
        XCTAssertTrue(body < pageHeight - 36 - 100)
        XCTAssertTrue(try XCTUnwrap(baseline(content, "Line4")) > 36 - 1e-6)
        let line1 = try XCTUnwrap(baseline(content, "Line1"))
        let line4 = try XCTUnwrap(baseline(content, "Line4"))
        XCTAssertTrue(line1 > line4)
    }

    func testKeepsBandsOutOfStructureAndOutline() throws {
        let header = HeaderFooter(blocks: [
            Heading(.level1, inlines: [try Bookmark(name: "InHeader"), TextRun(text: "HeaderHeading")]),
            try TableBlock(rows: [try TableRow(cells: [TableCell("Cell")])]),
        ])
        let section = try Section(blocks: [Paragraph(TextRun(text: "Body"))], header: header)
        let (pdf, _) = try write(try PortableDocument(DocumentMetadata(), section))
        let raw = latin1(pdf)
        let content = PdfStreams.decompress(pdf)
        XCTAssertFalse(raw.contains("/Outlines"))
        XCTAssertTrue(raw.contains("(InHeader)"), "a bookmark in the header gets a named destination (.NET ReferenceScan)")
        XCTAssertFalse(raw.contains("/S /H1") && raw.contains("HeaderHeading"))
        let artifact = try XCTUnwrap(content.range(of: "/Artifact BMC")).lowerBound
        let heading = try XCTUnwrap(content.range(of: "(HeaderHeading) Tj")).lowerBound
        XCTAssertTrue(artifact < heading)
    }

    func testResolvesPageReferences() throws {
        let blocks: [Block] = [
            Paragraph(inlines: [TextRun(text: "See "), try PageRefField(bookmarkName: "Target"),
                                TextRun(text: " and "), try PageRefField(bookmarkName: "Early")]),
            Paragraph(inlines: [try Bookmark(name: "Early"), TextRun(text: "Early")]),
            PageBreak(), PageBreak(),
            Paragraph(inlines: [try Bookmark(name: "Target"), TextRun(text: "Target")]),
        ]
        let section = try Section(blocks: blocks, pageNumberStart: 10)
        let (pdf, result) = try write(try PortableDocument(DocumentMetadata(), section))
        let content = PdfStreams.decompress(pdf)
        XCTAssertEqual(result.warnings.count, 0)
        XCTAssertTrue(content.contains("(12) Tj"))
        XCTAssertTrue(content.contains("(10) Tj"))
        XCTAssertFalse(content.contains("(0) Tj"))
    }

    func testResolvesDocumentProperties() throws {
        let metadata = DocumentMetadata(
            title: "Offer", author: "Jane", subject: "Pricing",
            keywords: ["alpha", "beta"], created: Date(timeIntervalSince1970: 1_790_000_000),
            customProperties: ["Client": "ACME"])
        let inlines: [Inline] = [
            try DocPropertyField(name: "Title"), TextRun(text: " "),
            try DocPropertyField(name: "author"), TextRun(text: " "),
            try DocPropertyField(name: "Subject"), TextRun(text: " "),
            try DocPropertyField(name: "Keywords"), TextRun(text: " "),
            try DocPropertyField(name: "CreateTime"), TextRun(text: " "),
            try DocPropertyField(name: "client"),
        ]
        let document = try PortableDocument(metadata, Section(Paragraph(inlines: inlines)))
        let (pdf, result) = try write(document)
        let text = PdfStreams.extractText(pdf)
        XCTAssertEqual(result.warnings.count, 0)
        for expected in ["Offer", "Jane", "Pricing", "alpha,", "beta", "ACME"] {
            XCTAssertTrue(text.contains(expected), "Missing \(expected) in \(text)")
        }
    }

    func testResolvesDocumentVariables() throws {
        let metadata = DocumentMetadata(variables: ["CaseNumber": "AZ-4711"])
        let section = try Section(
            blocks: [Paragraph(try DocVariableField(name: "casenumber"))],
            header: HeaderFooter(Paragraph(try DocVariableField(name: "CaseNumber"))))
        let (pdf, result) = try write(try PortableDocument(metadata, section))
        XCTAssertEqual(result.warnings.count, 0)
        XCTAssertEqual(count(PdfStreams.decompress(pdf), "(AZ-4711) Tj"), 2)
    }

    func testReportsUnresolvableFields() throws {
        let inlines: [Inline] = [
            try PageRefField(bookmarkName: "Missing"),
            try DocPropertyField(name: "Nope"),
            try DocVariableField(name: "Unset"),
        ]
        let document = try PortableDocument(DocumentMetadata(), Section(Paragraph(inlines: inlines)))
        let (_, result) = try write(document)
        XCTAssertTrue(result.warnings.contains { $0.message.contains("bookmark 'Missing'") })
        XCTAssertTrue(result.warnings.contains { $0.message.contains("document property 'Nope'") })
        XCTAssertTrue(result.warnings.contains { $0.message.contains("document variable 'Unset'") })

        var options = PdfWriteOptions()
        options.unsupportedContent = .fail
        XCTAssertThrowsError(try write(document, options)) { error in
            guard case RegletError.unsupported = error else {
                return XCTFail("expected unsupported, got \(error)")
            }
        }
    }

    func testWritesWatermark() throws {
        let document = try PortableDocumentBuilder().paragraph("Content").build()
        var options = PdfWriteOptions()
        options.pageTemplate = PageTemplate(watermark: try Watermark("ENTWURF"))
        let (pdf, _) = try write(document, options)
        let content = PdfStreams.decompress(pdf)
        XCTAssertTrue(content.contains("(ENTWURF) Tj"))
        XCTAssertTrue(content.contains(" gs\n"))
        XCTAssertTrue(latin1(pdf).contains("/ExtGState"))
        XCTAssertTrue(latin1(pdf).contains("/ca 0.1"))
    }

    func testWritesPageFrame() throws {
        let document = try PortableDocumentBuilder().paragraph("Content").build()
        var options = PdfWriteOptions()
        options.pageTemplate = PageTemplate(pageFrame: try PageFrame(inset: try Length(points: 24)))
        let (pdf, _) = try write(document, options)
        let content = PdfStreams.decompress(pdf)
        XCTAssertTrue(content.contains("24 24 547.276 793.89 re\nS\n"), content)
    }

    func testDrawsOnEveryPage() throws {
        let builder = PortableDocumentBuilder()
        for index in 0..<120 { _ = builder.paragraph("Row \(index)") }
        var options = PdfWriteOptions()
        options.pageTemplate = PageTemplate(watermark: try Watermark("KOPIE"), pageFrame: try PageFrame())
        let (pdf, _) = try write(try builder.build(), options)
        let content = PdfStreams.decompress(pdf)
        let watermarks = count(content, "(KOPIE) Tj")
        let frames = count(content, " re\n")
        XCTAssertGreaterThanOrEqual(watermarks, 2)
        XCTAssertEqual(frames, watermarks)
    }
}
