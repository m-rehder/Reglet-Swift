import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf

/// Additional ports of the .NET `PdfWriterChecks` layout checks: table row
/// splitting, section page numbering, oversized images, indents/justification
/// and image embedding.
final class PdfLayoutChecks: XCTestCase {
    // .NET LayoutFidelityChecks.AppliesSpacingInCells / CropsAndTagsCellImage.
    func testCellParagraphSpacingAndLineHeight() throws {
        for lineSpacing in [try LineSpacing.multiple(2), try .atLeast(Length(points: 40)),
                            try .exactly(Length(points: 40))] {
            let style = try ParagraphStyle(spaceBefore: Length(points: 7), spaceAfter: Length(points: 30),
                                           lineSpacing: lineSpacing)
            let cell = try TableCell(blocks: [Paragraph(inlines: [TextRun(text: "One")], style: style),
                                         Paragraph(TextRun(text: "Two"))])
            let table = try TableBlock(rows: [TableRow(cells: [cell])])
            let content = PdfStreams.decompress(try write(PortableDocument(DocumentMetadata(), Section(table))))
            func y(_ word: String) throws -> Double {
                let regex = try NSRegularExpression(pattern: "[0-9.]+ ([0-9.]+) Td\\n\\(" + word + "\\) Tj")
                let match = try XCTUnwrap(regex.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)))
                return try XCTUnwrap(Double(content[Range(match.range(at: 1), in: content)!]))
            }
            // The 30 pt space after applies (an exact line keeps 8 pt below its baseline, as in Word).
            XCTAssertGreaterThanOrEqual(try y("One") - y("Two"), 40)
        }
    }

    /// Each page names only the images it draws in its resources (.NET FieldAndTableFixChecks.PageCarriesOnlyItsOwnImages).
    func testPageCarriesOnlyItsOwnImages() throws {
        let section = try Section(blocks: [try ImageBlock(rgbPng(1, 1), mediaType: .png), PageBreak(),
                                           try ImageBlock(rgbPng(2, 1), mediaType: .png), PageBreak(), Paragraph(TextRun(text: "none"))])
        let text = latin1(try write(PortableDocument(DocumentMetadata(), section)))
        let pages = try NSRegularExpression(pattern: "/Type /Page /Parent.*?/MediaBox", options: .dotMatchesLineSeparators)
            .matches(in: text, range: NSRange(text.startIndex..., in: text)).map { String(text[Range($0.range, in: text)!]) }
        let images = try pages.map { page in
            try NSRegularExpression(pattern: #"/Im\d+"#).numberOfMatches(in: page, range: NSRange(page.startIndex..., in: page))
        }
        XCTAssertEqual(images, [1, 1, 0], "each page names only the images it draws")
    }

    func testCropsAndTagsCellImage() throws {
        let image = try ImageBlock(rgbPng(4, 2), mediaType: .png, altText: "CellPicture",
                                   width: Length(points: 100), height: Length(points: 50),
                                   crop: ImageCrop(left: 0, top: 0, right: 0.5, bottom: 0))
        let table = try TableBlock(rows: [TableRow(cells: [TableCell(blocks: [image])])])
        let pdf = try write(PortableDocument(DocumentMetadata(), Section(table)))
        let content = PdfStreams.decompress(pdf)
        XCTAssertTrue(content.contains("W n"))
        XCTAssertTrue(content.contains("/Figure <</MCID"))
        XCTAssertTrue(latin1(pdf).contains("CellPicture"))
    }

    func testThroughWrapFollowsTransparentBands() throws {
        // The image's anchor paragraph takes the first line (as in Word), so the narrow band starts the text at 14.4 pt.
        let width = 80, height = 60
        var png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var ihdr = [UInt8](repeating: 0, count: 13)
        ihdr[3] = UInt8(width); ihdr[7] = UInt8(height); ihdr[8] = 8; ihdr[9] = 6
        appendChunk(&png, "IHDR", ihdr)
        var raw: [UInt8] = []
        for row in 0..<height {
            raw.append(0)
            for column in 0..<width {
                let visible = row < 34 ? column < 20 : (row < 40 ? false : column < 60)
                raw.append(contentsOf: [255, 0, 0, visible ? 255 : 0])
            }
        }
        appendChunk(&png, "IDAT", try PdfStreamCompressor.compress(raw))
        appendChunk(&png, "IEND", [])
        let image = try ImageBlock(png, mediaType: .png, width: Length(points: 80),
                                   height: Length(points: 60), wrap: .through)
        let contour = try XCTUnwrap(ImageContour.read(image))
        XCTAssertEqual(contour.extents(top: 0, bottom: 0.3).right, 0.25)
        let empty = contour.extents(top: 0.59, bottom: 0.65)
        XCTAssertLessThanOrEqual(empty.right, empty.left)
        XCTAssertEqual(contour.extents(top: 0.7, bottom: 1).right, 0.75)
        let section = try Section(
            blocks: [image, Paragraph(TextRun(text: String(repeating: "word ", count: 50)))],
            pageSize: PageSize(width: Length(points: 220), height: Length(points: 300)),
            margins: PageMargins(Length(points: 10)))
        let content = PdfStreams.decompress(try write(PortableDocument(DocumentMetadata(), section)))
        let regex = try NSRegularExpression(pattern: #"([0-9.]+) [0-9.]+ Td\n\(word\) Tj"#)
        let matches = regex.matches(in: content, range: NSRange(content.startIndex..., in: content))
        let xs = matches.compactMap { Range($0.range(at: 1), in: content).flatMap { Double(content[$0]) } }
        XCTAssertTrue(xs.contains { abs($0 - 36) < 0.01 }, "First band: \(xs)")
        XCTAssertTrue(xs.contains { abs($0 - 76) < 0.01 }, "Second band: \(xs)")
        XCTAssertTrue(xs.contains { abs($0 - 10) < 0.01 }, "Below image: \(xs)")
        let square = try ImageBlock(png, mediaType: .png, width: Length(points: 80),
                                    height: Length(points: 40), wrap: .square)
        let squareSection = try Section(
            blocks: [square, Paragraph(TextRun(text: "word"))],
            pageSize: PageSize(width: Length(points: 220), height: Length(points: 300)),
            margins: PageMargins(Length(points: 10)))
        let squareContent = PdfStreams.decompress(try write(PortableDocument(DocumentMetadata(), squareSection)))
        let squareMatch = try XCTUnwrap(regex.firstMatch(in: squareContent, range: NSRange(squareContent.startIndex..., in: squareContent)))
        let squareX = try XCTUnwrap(Range(squareMatch.range(at: 1), in: squareContent).flatMap { Double(squareContent[$0]) })
        XCTAssertEqual(squareX, 96, accuracy: 0.01)
    }
    /// The y of the text move before a shown string.
    private func textY(_ content: String, _ text: String) throws -> Double {
        let regex = try NSRegularExpression(pattern: #"-?[\d.]+ (-?[\d.]+) Td\s*\("# + NSRegularExpression.escapedPattern(for: text) + #"\) Tj"#)
        let match = try XCTUnwrap(regex.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)), text)
        return try XCTUnwrap(Range(match.range(at: 1), in: content).flatMap { Double(content[$0]) })
    }

    /// A logo in front of the text as the first block of a header: Word and LibreOffice give its anchor
    /// paragraph an empty line, so the header text below it sits one empty paragraph lower (.NET 8fec720).
    func testHeaderLogoKeepsItsAnchorLine() throws {
        func headerBaseline(_ first: Block) throws -> Double {
            let header = HeaderFooter(blocks: [first, Paragraph(TextRun(text: "HEADERTEXT"))])
            let section = try Section(blocks: [Paragraph(TextRun(text: "Body"))], header: header)
            return try textY(PdfStreams.decompress(try write(PortableDocument(DocumentMetadata(), section))), "HEADERTEXT")
        }
        let logo = try ImageBlock(
            rgbPng(40, 20), mediaType: .png, width: Length(points: 80), height: Length(points: 40), wrap: .inFront,
            offsetY: Length(millimeters: 15), horizontalRelativeTo: .page, verticalRelativeTo: .page, horizontalAlignment: .right)
        XCTAssertEqual(try headerBaseline(logo), try headerBaseline(Paragraph(inlines: [])), accuracy: 0.01)
    }

    /// Word (and LibreOffice) give a horizontal border its width: rows are a border wider apart, the
    /// table ends a border lower (.NET 8fec720).
    func testHorizontalBordersTakeTheirWidthLikeWord() throws {
        func table(_ border: Double) throws -> String {
            let table = try TableBlock(
                rows: [try TableRow(cells: [TableCell("Top")]), try TableRow(cells: [TableCell("Bottom")])],
                border: try ParagraphBorder(style: .single, width: Length(points: border)))
            let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [table, Paragraph(TextRun(text: "After"))])])
            return PdfStreams.decompress(try write(document))
        }
        let thin = try table(0.5), thick = try table(1.5)
        let line = DocumentDefaults.default.fontSize.points * Typography.lineHeightFactor
        XCTAssertEqual(try textY(thick, "Top") - textY(thick, "Bottom"), line + 1.5, accuracy: 0.01, "the row pitch is the line plus the border")
        XCTAssertEqual(try textY(thin, "Top") - textY(thick, "Top"), 1.0, accuracy: 0.01, "the first row starts below the top border")
        // Three bands (top, between, bottom) of 1.5 instead of 0.5 pt move the following paragraph 3 pt down.
        XCTAssertEqual(try textY(thin, "After") - textY(thick, "After"), 3.0, accuracy: 0.01, "the bottom border adds to the height")
    }

    func testImageLayersDoNotMoveText() throws {
        // The text is not pushed below the image: like Word and LibreOffice, the PDF gives only the image's own
        // (empty) anchor paragraph a line, so the baseline is that of the text after an empty paragraph.
        let paragraph = Paragraph(TextRun(text: "AFTERIMAGE"))
        let plain = PdfStreams.decompress(try write(PortableDocument(DocumentMetadata(), Section(blocks: [Paragraph(inlines: []), paragraph]))))
        for wrap: ImageWrap in [.behind, .inFront] {
            let image = try ImageBlock(rgbPng(8, 4), mediaType: .png, width: Length(points: 40), height: Length(points: 20), wrap: wrap)
            let doc = try PortableDocument(DocumentMetadata(), Section(blocks: [image, paragraph]))
            let content = PdfStreams.decompress(try write(doc))
            let imagePosition = try XCTUnwrap(content.range(of: "/Im1 Do"))
            let textPosition = try XCTUnwrap(content.range(of: "(AFTERIMAGE) Tj"))
            XCTAssertEqual(imagePosition.lowerBound > textPosition.lowerBound, wrap == .inFront)
            let regex = try NSRegularExpression(pattern: #"[0-9.]+ ([0-9.]+) Td\n\(AFTERIMAGE\) Tj"#)
            func baseline(_ text: String) throws -> String {
                let match = try XCTUnwrap(regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)))
                return String(text[try XCTUnwrap(Range(match.range(at: 1), in: text))])
            }
            XCTAssertEqual(try baseline(content), try baseline(plain))
        }
    }
    private func write(_ document: PortableDocument, _ options: PdfWriteOptions = .default) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &output, options: options)
        return output
    }

    private func count(_ text: String, _ needle: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    private func rgbPng(_ width: Int, _ height: Int) -> [UInt8] {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var ihdr = [UInt8](repeating: 0, count: 13)
        ihdr[0] = UInt8((width >> 24) & 0xFF); ihdr[1] = UInt8((width >> 16) & 0xFF)
        ihdr[2] = UInt8((width >> 8) & 0xFF); ihdr[3] = UInt8(width & 0xFF)
        ihdr[4] = UInt8((height >> 24) & 0xFF); ihdr[5] = UInt8((height >> 16) & 0xFF)
        ihdr[6] = UInt8((height >> 8) & 0xFF); ihdr[7] = UInt8(height & 0xFF)
        ihdr[8] = 8; ihdr[9] = 2
        appendChunk(&bytes, "IHDR", ihdr)
        var raw: [UInt8] = []
        for _ in 0..<height {
            raw.append(0)
            for _ in 0..<width { raw.append(contentsOf: [255, 0, 0]) }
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

    // .NET LayoutFidelityChecks.KeepsBackgroundAndBorderOnEachPage.
    func testKeepsParagraphBackgroundAndBorderOnEachPage() throws {
        let edge = try ParagraphBorder(style: .single, width: Length(points: 1), color: Color(r: 255, g: 0, b: 0))
        let style = try ParagraphStyle(borders: ParagraphBorders(top: edge, right: edge, bottom: edge, left: edge),
                                       background: Color(r: 255, g: 255, b: 0))
        let paragraph = Paragraph(inlines: [TextRun(text: String(repeating: "word ", count: 300))], style: style)
        let section = try Section(blocks: [paragraph],
            pageSize: PageSize(width: Length(points: 200), height: Length(points: 200)),
            margins: PageMargins(Length(points: 10)))
        let pages = PdfStreams.decompressEach(try write(PortableDocument(DocumentMetadata(), section)))
            .filter { $0.contains(" Tj") }
        XCTAssertGreaterThan(pages.count, 1)
        let rectangles = try NSRegularExpression(pattern: #"(-?[0-9.]+) (-?[0-9.]+) (-?[0-9.]+) (-?[0-9.]+) re"#)
        for page in pages {
            XCTAssertTrue(page.contains("1 1 0 rg"))
            XCTAssertTrue(page.contains("1 0 0 RG"))
            XCTAssertEqual(count(page, "BDC") + count(page, "BMC"), count(page, "EMC"))
            for match in rectangles.matches(in: page, range: NSRange(page.startIndex..., in: page)) {
                let bottom = try XCTUnwrap(Double(page[Range(match.range(at: 2), in: page)!]))
                XCTAssertGreaterThanOrEqual(bottom, 0)
            }
        }
    }

    // .NET LayoutFidelityChecks.DrawsHighlightBehindText; a run border uses the same line box.
    func testHighlightAndRunBorderSurroundGlyphs() throws {
        let edge = try ParagraphBorder(style: .single, width: Length(points: 1), color: Color(r: 255, g: 0, b: 0))
        let run = try TextRun(text: "Marked", highlight: Color(r: 255, g: 255, b: 0),
                              fontSize: Length(points: 24), border: edge)
        let content = PdfStreams.decompress(try write(PortableDocument(DocumentMetadata(), Section(Paragraph(run)))))
        func numbers(_ pattern: String) throws -> [Double] {
            let regex = try NSRegularExpression(pattern: pattern)
            let match = try XCTUnwrap(regex.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)))
            return try (1..<match.numberOfRanges).map {
                try XCTUnwrap(Double(content[Range(match.range(at: $0), in: content)!]))
            }
        }
        let fill = try numbers(#"1 1 0 rg\s+(-?[0-9.]+) (-?[0-9.]+) (-?[0-9.]+) (-?[0-9.]+) re"#)
        let stroke = try numbers(#"1 0 0 RG\s+1 w\s+(-?[0-9.]+) (-?[0-9.]+) (-?[0-9.]+) (-?[0-9.]+) re"#)
        let baseline = try numbers(#"-?[0-9.]+ (-?[0-9.]+) Td"#)[0]
        XCTAssertEqual(fill, stroke)
        XCTAssertLessThan(fill[1], baseline)
        XCTAssertGreaterThan(fill[1] + fill[3], baseline + 12)
    }

    func testEmptyLinesAcrossPagesWithFloat() throws {
        let image = try ImageBlock(rgbPng(4, 2), mediaType: .png,
                                   width: Length(points: 50), height: Length(points: 60), wrap: .square)
        let section = try Section(blocks: [image, Paragraph(TextRun(text: String(repeating: "\n", count: 40)))],
            pageSize: PageSize(width: Length(points: 200), height: Length(points: 200)),
            margins: PageMargins(Length(points: 10)))
        let pdf = try write(PortableDocument(DocumentMetadata(), section))
        XCTAssertGreaterThan(count(latin1(pdf), "/Type /Page "), 1)
    }

    func testMovesParagraphBelowBlockingFloat() throws {
        let image = try ImageBlock(rgbPng(4, 2), mediaType: .png,
                                   width: Length(points: 180), height: Length(points: 60), wrap: .square)
        let section = try Section(blocks: [image, Paragraph(TextRun(text: "Below"))],
            pageSize: PageSize(width: Length(points: 200), height: Length(points: 200)),
            margins: PageMargins(Length(points: 10)))
        let content = PdfStreams.decompress(try write(PortableDocument(DocumentMetadata(), section)))
        let regex = try NSRegularExpression(pattern: #"([0-9.]+) ([0-9.]+) Td\n\(Below\) Tj"#)
        let match = try XCTUnwrap(regex.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)))
        let x = try XCTUnwrap(Double(content[Range(match.range(at: 1), in: content)!]))
        let y = try XCTUnwrap(Double(content[Range(match.range(at: 2), in: content)!]))
        XCTAssertEqual(x, 10, accuracy: 0.001)
        XCTAssertLessThan(y, 190 - 60 - 6)
    }

    func testEndsMarkedContentOnEachPage() throws {
        // A paragraph across a page break: marked content must not span the page boundary.
        let paragraph = Paragraph(TextRun(text: String(repeating: "Wort ", count: 2000)))
        let pages = PdfStreams.decompressEach(try write(PortableDocument(DocumentMetadata(), Section(paragraph))))
            .filter { $0.contains(" Tj") }
        XCTAssertGreaterThan(pages.count, 1)
        for content in pages {
            XCTAssertEqual(count(content, "BDC") + count(content, "BMC"), count(content, "EMC"))
        }
    }

    func testKeepsCellTextBelowTopBorder() throws {
        // Helvetica capitals with an umlaut reach about 0.9 em; the AFM ascender (0.718) let them cross the border.
        let document = try PortableDocumentBuilder().table { $0.row("Äpfel") }.build()
        let content = PdfStreams.decompress(try write(document))
        func numbers(_ pattern: String) throws -> [Double] {
            let match = try XCTUnwrap(try NSRegularExpression(pattern: pattern)
                .firstMatch(in: content, range: NSRange(content.startIndex..., in: content)))
            return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: content).flatMap { Double(content[$0]) } }
        }
        let cell = try numbers(#"(-?[0-9.]+) (-?[0-9.]+) (-?[0-9.]+) (-?[0-9.]+) re"#)
        let baseline = try numbers(#"-?[0-9.]+ (-?[0-9.]+) Td"#)[0]
        XCTAssertGreaterThanOrEqual(cell[1] + cell[3] - baseline, 0.9 * 11)
    }

    /// A list in a cell hangs its marker 18 pt before the text, which is indented 36 pt per level;
    /// wrapped lines align with the text, not with the marker.
    func testHangsListMarkersInCells() throws {
        func pieces(_ content: Block) throws -> [(x: Double, y: Double, text: String)] {
            let table = try TableBlock(rows: [TableRow(cells: [TableCell(blocks: [content])])])
            let document = try PortableDocument(
                DocumentMetadata(), sections: [try Section(blocks: [table])], numbering: TestLists.all)
            let text = PdfStreams.decompress(try write(document))
            let regex = try NSRegularExpression(pattern: #"([0-9.]+) ([0-9.]+) Td\n\(([^)]*)\) Tj"#)
            return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
                let group = { (index: Int) in String(text[Range(match.range(at: index), in: text)!]) }
                let piece = group(3)
                return piece.trimmingCharacters(in: .whitespaces).isEmpty ? nil : (Double(group(1))!, Double(group(2))!, piece)
            }
        }

        let left = try pieces(Paragraph(TextRun(text: "Plain")))[0].x
        let nested = TestLists.number([ListItem(Paragraph(TextRun(text: "Inner")))], nestingLevel: 2)
        let words = Array(repeating: "Wort", count: 40).joined(separator: " ")
        let found = try pieces(TestLists.number([ListItem(blocks: [Paragraph(TextRun(text: words)), nested])]))

        let marker = try XCTUnwrap(found.first { $0.text == "1." })
        let firstWord = try XCTUnwrap(found.first { $0.text.hasPrefix("Wort") })
        let secondLine = try XCTUnwrap(found.filter { $0.y < firstWord.y - 1 && $0.text.hasPrefix("Wort") }.map(\.x).min())
        let inner = try XCTUnwrap(found.first { $0.text == "Inner" })
        let innerMarker = try XCTUnwrap(found.last { $0.text == "1." })
        XCTAssertEqual(marker.x - left, 18, accuracy: 0.01)
        XCTAssertEqual(firstWord.x - left, 36, accuracy: 0.01)
        XCTAssertEqual(secondLine - left, 36, accuracy: 0.01)
        XCTAssertEqual(innerMarker.x - left, 54, accuracy: 0.01)
        XCTAssertEqual(inner.x - left, 72, accuracy: 0.01)
    }

    func testNumbersPagesAcrossSections() throws {
        let footer = HeaderFooter(Paragraph(inlines: [TextRun(text: "Page "), PageNumberField()]))
        let first = try Section(blocks: [Paragraph(TextRun(text: "One"))], footer: footer)
        let second = try Section(blocks: [Paragraph(TextRun(text: "Two"))], footer: footer)
        let document = try PortableDocument(DocumentMetadata(), sections: [first, second])
        let content = PdfStreams.decompress(try write(document))
        XCTAssertTrue(content.contains("(1) Tj"))
        XCTAssertTrue(content.contains("(2) Tj"))
    }

    func testSplitsTallTableRowsAcrossPages() throws {
        let words = (1...30).map { String(format: "W%02d", $0) }
        let section = try Section(
            blocks: [try TableBlock(
                rows: [try TableRow(cells: [TableCell(words.joined(separator: " "))])],
                columnWidths: [try Length(points: 50)])],
            pageSize: try PageSize(width: try Length(points: 100), height: try Length(points: 100)),
            margins: try PageMargins(try Length(points: 10)))
        let pdf = try write(try PortableDocument(DocumentMetadata(), section))
        XCTAssertGreaterThan(count(latin1(pdf), "/Type /Page "), 1)
        let content = PdfStreams.decompress(pdf)
        for word in words { XCTAssertTrue(content.contains("(\(word)) Tj")) }
    }

    func testFitsOversizedImageOnPage() throws {
        let image = try ImageBlock(
            rgbPng(4, 2), mediaType: .png,
            width: try Length(points: 300), height: try Length(points: 300))
        let section = try Section(
            blocks: [image],
            pageSize: try PageSize(width: try Length(points: 100), height: try Length(points: 100)),
            margins: try PageMargins(try Length(points: 10)))
        let pdf = try write(try PortableDocument(DocumentMetadata(), section))
        let content = PdfStreams.decompress(pdf)
        let regex = try NSRegularExpression(pattern: #"([0-9.]+) 0 0 ([0-9.]+) ([0-9.]+) ([0-9.]+) cm\n/Im1 Do"#)
        let range = NSRange(content.startIndex..., in: content)
        let match = try XCTUnwrap(regex.firstMatch(in: content, range: range))
        func number(_ index: Int) -> Double {
            Double(content[Range(match.range(at: index), in: content)!])!
        }
        XCTAssertLessThanOrEqual(number(1), 80)
        XCTAssertLessThanOrEqual(number(2), 80)
    }

    func testRendersParagraphIndents() throws {
        let style = try ParagraphStyle(
            leftIndent: try Length(points: 20), rightIndent: try Length(points: 10),
            firstLineIndent: try Length(points: 5))
        let paragraph = Paragraph(inlines: [TextRun(text: String(repeating: "W", count: 44))], style: style)
        let document = try PortableDocument(DocumentMetadata(), Section(paragraph))
        let content = PdfStreams.decompress(try write(document))
        let regex = try NSRegularExpression(pattern: #"([0-9.]+) ([0-9.]+) Td\n\(W+\) Tj"#)
        let range = NSRange(content.startIndex..., in: content)
        let match = try XCTUnwrap(regex.firstMatch(in: content, range: range))
        let x = Double(content[Range(match.range(at: 1), in: content)!])!
        XCTAssertEqual(x, 72 + 20 + 5, accuracy: 0.01)
        XCTAssertGreaterThan(count(content, ") Tj"), 1)
    }

    func testJustifiesParagraphLines() throws {
        let text = "aaaa bbbb cccc dddd eeee ffff gggg hhhh iiii jjjj"
        let run = try TextRun(text: text, fontFamily: "Courier New", fontSize: try Length(points: 10))
        let style = ParagraphStyle.default.with(alignment: .justify)
        let paragraph = Paragraph(inlines: [run], style: style)
        let section = try Section(
            blocks: [paragraph],
            pageSize: try PageSize(width: try Length(points: 200), height: try Length(points: 200)),
            margins: try PageMargins(try Length(points: 10)))
        let content = PdfStreams.decompress(try write(try PortableDocument(DocumentMetadata(), section)))

        func position(_ word: String) -> Double? {
            let pattern = #"([0-9.]+) ([0-9.]+) Td\n\("# + word + #"\) Tj"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            let range = NSRange(content.startIndex..., in: content)
            guard let match = regex.firstMatch(in: content, range: range) else { return nil }
            return Double(content[Range(match.range(at: 1), in: content)!])
        }
        XCTAssertEqual(try XCTUnwrap(position("ffff")), 166, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(position("gggg")), 10, accuracy: 0.01)

        // As in Word, a line with a tab widens only the gaps after it, from the tab stop (36 pt from the margin) to the limit:
        // "aa", a tab to 46, then six words of 18 pt and five gaps of 6 pt, 1.2 pt wider each.
        let tabbed = try Section(
            blocks: [Paragraph(inlines: [try TextRun(text: "aa\tbbb ccc ddd eee fff ggg hhh iii", fontFamily: "Courier New", fontSize: try Length(points: 10))], style: style)],
            pageSize: try PageSize(width: try Length(points: 200), height: try Length(points: 200)),
            margins: try PageMargins(try Length(points: 10)))
        let tabbedContent = PdfStreams.decompress(try write(try PortableDocument(DocumentMetadata(), tabbed)))
        func at(_ word: String) throws -> Double {
            let regex = try NSRegularExpression(pattern: #"([0-9.]+) [0-9.]+ Td\n\("# + word + #"\) Tj"#)
            let match = try XCTUnwrap(regex.firstMatch(in: tabbedContent, range: NSRange(tabbedContent.startIndex..., in: tabbedContent)))
            return Double(tabbedContent[Range(match.range(at: 1), in: tabbedContent)!])!
        }
        XCTAssertEqual(try at("bbb"), 46, accuracy: 0.01)
        XCTAssertEqual(try at("ggg") + 18, 190, accuracy: 0.01, "a justified line with a tab ends at the limit")
        XCTAssertEqual(try at("hhh"), 10, accuracy: 0.01)
    }

    /// A decimal tab lines up the last "." or "," of the text after it, as .NET's `AlignsDecimalTab`; without one the text
    /// ends at the stop.
    func testAlignsDecimalTab() throws {
        let style = try ParagraphStyle(tabStops: [try TabStop(position: try Length(points: 100), alignment: .decimal)])
        let lines = try ["\t123.45", "\t1,5", "\t77"].map {
            Paragraph(inlines: [try TextRun(text: $0, fontFamily: "Courier New", fontSize: try Length(points: 10))], style: style)
        }
        let section = try Section(
            blocks: lines,
            pageSize: try PageSize(width: try Length(points: 200), height: try Length(points: 200)),
            margins: try PageMargins(try Length(points: 10)))
        let content = PdfStreams.decompress(try write(try PortableDocument(DocumentMetadata(), section)))
        func at(_ word: String) throws -> Double {
            let regex = try NSRegularExpression(pattern: #"([0-9.]+) [0-9.]+ Td\n\("# + NSRegularExpression.escapedPattern(for: word) + #"\) Tj"#)
            let match = try XCTUnwrap(regex.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)), content)
            return Double(content[Range(match.range(at: 1), in: content)!])!
        }
        // Courier: 6 pt a character at 10 pt; the stop stands at 110.
        XCTAssertEqual(try at("123.45"), 110 - 18, accuracy: 0.01)
        XCTAssertEqual(try at("1,5"), 110 - 6, accuracy: 0.01)
        XCTAssertEqual(try at("77"), 110 - 12, accuracy: 0.01)
    }

    /// A word too wide for its line is split as .NET splits it: one piece at a time to the width of the line at that moment,
    /// and a piece that wraps goes whole onto the next line. Here the first line (5 pt after a 25 pt indent) is narrower than
    /// a letter: "a" stays there, and "bcdef" fits the 30 pt of the next line whole.
    func testSplitsAWordWiderThanItsLine() throws {
        let style = ParagraphStyle.default.with(firstLineIndent: try Length(points: 25))
        let section = try Section(
            blocks: [Paragraph(inlines: [try TextRun(text: "abcdef", fontFamily: "Courier New", fontSize: try Length(points: 10))], style: style)],
            pageSize: try PageSize(width: try Length(points: 50), height: try Length(points: 200)),
            margins: try PageMargins(try Length(points: 10)))
        let content = PdfStreams.decompress(try write(try PortableDocument(DocumentMetadata(), section)))
        let words = try NSRegularExpression(pattern: #"\(([a-z]+)\) Tj"#)
            .matches(in: content, range: NSRange(content.startIndex..., in: content))
            .map { String(content[Range($0.range(at: 1), in: content)!]) }
        XCTAssertEqual(words, ["a", "bcdef"], content)
    }

    /// A bookmark is a target where it stands in its line (the top of that line's text), also alone in an empty paragraph,
    /// as .NET places it; a character outside the BMP is two "?" in a standard font, one per UTF-16 unit as in .NET.
    func testPlacesBookmarksInTheirLine() throws {
        let style = ParagraphStyle.default
        let run = try TextRun(text: "aaaa bbbb cccc dddd eeee ffff gggg hhhh iiii jjjj", fontFamily: "Courier New", fontSize: try Length(points: 10))
        let section = try Section(
            blocks: [Paragraph(inlines: [run, try Bookmark(name: "second"), try TextRun(text: "x", fontFamily: "Courier New", fontSize: try Length(points: 10))], style: style),
                     Paragraph(inlines: [try Bookmark(name: "alone")]), Paragraph(TextRun(text: "\u{1F600}"))],
            pageSize: try PageSize(width: try Length(points: 200), height: try Length(points: 200)),
            margins: try PageMargins(try Length(points: 10)))
        let pdf = String(decoding: try write(try PortableDocument(DocumentMetadata(), section)), as: UTF8.self)
        let content = PdfStreams.decompress(try write(try PortableDocument(DocumentMetadata(), section)))
        // "jjjjx" is on the second line; its target is that line's top, not the paragraph's.
        let second = try NSRegularExpression(pattern: #"\(second\) \[\d+ 0 R /XYZ 0 ([\d.]+) 0 \]"#)
        let match = try XCTUnwrap(second.firstMatch(in: pdf, range: NSRange(pdf.startIndex..., in: pdf)))
        let y = try XCTUnwrap(Double(pdf[Range(match.range(at: 1), in: pdf)!]))
        XCTAssertLessThan(y, 185, "below the first line")
        XCTAssertTrue(pdf.contains("(alone) ["), "a bookmark in an empty paragraph is a target")
        XCTAssertTrue(content.contains("(??) Tj"), content)
    }

    func testEmbedsImages() throws {
        let png = rgbPng(4, 2)
        let decoded = try PdfPngDecoder.decode(png)
        XCTAssertEqual(decoded.width, 4)
        XCTAssertEqual(decoded.height, 2)
        XCTAssertEqual(decoded.colorSpace, "/DeviceRGB")
        XCTAssertEqual(decoded.samples.count, 4 * 2 * 3)
        XCTAssertEqual(decoded.samples[0], 255)
        XCTAssertEqual(decoded.samples[1], 0)

        let document = try PortableDocument(DocumentMetadata(), Section(try ImageBlock(png, mediaType: .png)))
        let pdf = try write(document)
        let text = latin1(pdf)
        XCTAssertTrue(text.contains("/Subtype /Image "))
        XCTAssertTrue(text.contains("/ColorSpace /DeviceRGB "))
        XCTAssertTrue(text.contains("/Filter /FlateDecode "))
        XCTAssertTrue(PdfStreams.decompress(pdf).contains("/Im1 Do"))
    }

    func testRejectsPagesWithoutContentArea() throws {
        let section = try Section(
            blocks: [Paragraph(TextRun(text: "Text"))],
            pageSize: try PageSize(width: try Length(points: 100), height: try Length(points: 100)),
            margins: try PageMargins(try Length(points: 60)))
        let document = try PortableDocument(DocumentMetadata(), section)
        XCTAssertThrowsError(try write(document))
    }

    func testProducesStructuredPdf() throws {
        let document = try PortableDocumentBuilder()
            .heading("Title", level: 1)
            .paragraph("Body")
            .build()
        let pdf = try write(document)
        XCTAssertEqual(PdfValidator.validate(pdf), [])
    }
}
