import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf

/// Port of the .NET `PdfWriterChecks` compatibility suite.
final class PdfWriterChecks: XCTestCase {
    private func write(_ document: PortableDocument, _ options: PdfWriteOptions = .default) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &output, options: options)
        return output
    }

    private func count(_ text: String, _ needle: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    /// Decodes bytes as Latin-1 so PDF structure tokens (which are ASCII) can be
    /// searched without lossy UTF-8 repair.
    private func latin1(_ bytes: [UInt8]) -> String {
        String(bytes.map { Character(UnicodeScalar($0)) })
    }

    private func png(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) -> [UInt8] {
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
            for _ in 0..<width { raw.append(contentsOf: [red, green, blue]) }
        }
        let compressed = try! PdfStreamCompressor.compress(raw)
        appendChunk(&bytes, "IDAT", compressed)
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

    // MARK: - Checks

    func testWritesPageTree() throws {
        let document = try PortableDocumentBuilder().paragraph("x").build()
        let pdf = try write(document)
        let text = latin1(pdf)

        XCTAssertTrue(text.hasPrefix("%PDF-1.7"))
        XCTAssertTrue(text.contains("/Type /Catalog "))
        XCTAssertTrue(text.contains("/Type /Pages "))
        XCTAssertTrue(text.contains("/Type /Page "))
        XCTAssertTrue(text.contains("/Count 1 "))
        XCTAssertTrue(text.contains("/MediaBox"))
        XCTAssertTrue(text.contains("/Producer"))
        XCTAssertEqual(PdfValidator.validate(pdf), [])
    }

    func testCompressesStreams() throws {
        let data = Array(repeating: UInt8(ascii: "a"), count: 1000)
        let compressed = try PdfStreamCompressor.compress(data)
        XCTAssertLessThan(compressed.count, data.count)
        XCTAssertEqual(try PdfStreamCompressor.decompress(compressed), data)
    }

    func testWritesResources() throws {
        let manager = PdfResourceManager()
        XCTAssertEqual(manager.addFont("font:Helvetica", 10), "F1")
        XCTAssertEqual(manager.addFont("font:Helvetica", 10), "F1")
        XCTAssertEqual(manager.addFont("font:Times", 11), "F2")
        XCTAssertEqual(manager.addImage("image:1", 20), "Im1")

        let tokens = PdfTokenWriter()
        manager.write(tokens)
        let text = String(decoding: tokens.bytes, as: UTF8.self)
        XCTAssertTrue(text.contains("/Font"))
        XCTAssertTrue(text.contains("/F1 10 0 R"))
        XCTAssertTrue(text.contains("/F2 11 0 R"))
        XCTAssertTrue(text.contains("/XObject"))
        XCTAssertTrue(text.contains("/Im1 20 0 R"))
    }

    func testWritesContentOperators() throws {
        let content = PdfContentWriter()
        content.saveState()
        content.concatMatrix(1, 0, 0, 1, 0, 0)
        content.setStrokeColor(try Color(hex: "#FF0000"))
        content.setLineWidth(1)
        content.moveTo(10, 10)
        content.lineTo(100, 10)
        content.stroke()
        content.rectangle(10, 20, 50, 30)
        content.setFillColor(.black)
        content.fill()
        content.beginText()
        content.setFont("F1", 12)
        content.moveText(72, 700)
        content.showText(Array("Hallo (Welt)".utf8))
        content.endText()
        content.restoreState()

        let text = String(decoding: content.data, as: UTF8.self)
        XCTAssertTrue(text.contains("q\n1 0 0 1 0 0 cm\n"))
        XCTAssertTrue(text.contains("1 0 0 RG\n"))
        XCTAssertTrue(text.contains("1 w\n"))
        XCTAssertTrue(text.contains("10 10 m\n"))
        XCTAssertTrue(text.contains("100 10 l\n"))
        XCTAssertTrue(text.contains("S\n"))
        XCTAssertTrue(text.contains("10 20 50 30 re\n"))
        XCTAssertTrue(text.contains("0 0 0 rg\n"))
        XCTAssertTrue(text.contains("f\n"))
        XCTAssertTrue(text.contains("BT\n/F1 12 Tf\n72 700 Td\n(Hallo \\(Welt\\)) Tj\nET\n"))
        XCTAssertTrue(text.contains("Q\n"))
    }

    func testWritesStandardFonts() throws {
        XCTAssertEqual(PdfWinAnsi.encode("\u{00FC}")[0], 0xFC)
        XCTAssertEqual(PdfWinAnsi.encode("\u{2013}")[0], 0x96)
        XCTAssertEqual(PdfWinAnsi.encode("\u{20AC}")[0], 0x80)
        XCTAssertEqual(PdfWinAnsi.encode("\u{4E2D}")[0], UInt8(ascii: "?"))

        XCTAssertEqual(PdfStandardFonts.resolve("Times New Roman", true, false), "Times-Bold")
        XCTAssertEqual(PdfStandardFonts.resolve(nil, false, false), "Helvetica")
        XCTAssertEqual(PdfStandardFonts.resolve("Courier New", false, true), "Courier-Oblique")

        let file = PdfFileWriter()
        let resources = PdfResourceManager()
        let fonts = PdfStandardFontManager(file, resources)
        XCTAssertEqual(fonts.getFont("Helvetica"), "F1")
        XCTAssertEqual(fonts.getFont("Helvetica"), "F1")

        let text = String(decoding: file.data, as: UTF8.self)
        XCTAssertTrue(text.contains("/BaseFont /Helvetica "))
        XCTAssertTrue(text.contains("/Encoding /WinAnsiEncoding "))
    }

    func testMeasuresText() throws {
        let courier = PdfStandardFontMetrics("Courier")
        XCTAssertEqual(PdfTextMeasurer.measure(courier, "ii", 10), 12, accuracy: 1e-9)
        let helvetica = PdfStandardFontMetrics("Helvetica")
        XCTAssertEqual(helvetica.width(Int(Character("i").unicodeScalars.first!.value)), 222)
        XCTAssertEqual(helvetica.width(32), 278)
        XCTAssertEqual(helvetica.width(Int(Character("A").unicodeScalars.first!.value)), 667)
    }

    func testRendersBlocks() throws {
        let document = try PortableDocumentBuilder()
            .heading("Title", level: 1)
            .paragraph("One bold")
            .bulletList("one", "two")
            .numberedList("first", "second")
            .table { $0.header("A", "B").row("1", "2") }
            .pageBreak()
            .paragraph("After the break")
            .build()
        let pdf = try write(document)
        let content = PdfStreams.decompress(pdf)
        XCTAssertTrue(content.contains("Title"))
        XCTAssertTrue(content.contains("One"))
        XCTAssertTrue(content.contains("one"))
        XCTAssertTrue(content.contains("first"))
        XCTAssertTrue(content.contains("After"))
        XCTAssertTrue(content.contains("break"))
        XCTAssertGreaterThanOrEqual(count(latin1(pdf), "/Type /Page "), 2)
    }

    func testUsesTypographyBaseline() throws {
        let document = try PortableDocumentBuilder()
            .heading("Title", level: 2)
            .paragraph("Text")
            .build()
        let content = PdfStreams.decompress(try write(document))
        XCTAssertTrue(content.contains("14 Tf"))
    }

    func testUsesSameRgbColors() throws {
        let paragraph = Paragraph(inlines: [try TextRun(text: "x", color: try Color(hex: "#1A2B3C"))])
        let document = try PortableDocument(DocumentMetadata(), Section(paragraph))
        let content = PdfStreams.decompress(try write(document))
        XCTAssertTrue(content.contains("0.102 0.169 0.235 rg"))
    }

    func testPreservesParagraphSpacingAndHardBreaks() throws {
        let paragraph = Paragraph(inlines: [TextRun(text: "A  "), TextRun(text: "B\r\nC")])
        let document = try PortableDocument(DocumentMetadata(), Section(paragraph))
        let content = PdfStreams.decompress(try write(document))
        XCTAssertTrue(content.contains("(  ) Tj"))
        XCTAssertTrue(content.contains("(B) Tj"))
        XCTAssertTrue(content.contains("(C) Tj"))
    }

    func testWrapsLongParagraphToken() throws {
        let word = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        let section = try Section(
            blocks: [Paragraph(TextRun(text: word))],
            pageSize: try PageSize(width: Length(points: 90), height: Length(points: 200)),
            margins: try PageMargins(Length(points: 10)))
        let document = try PortableDocument(DocumentMetadata(), section)
        let content = PdfStreams.decompress(try write(document))
        XCTAssertTrue(count(content, ") Tj") > 1)
    }

    func testWritesMetadataLanguageAndCreationDate() throws {
        var metadata = DocumentMetadata()
        metadata = DocumentMetadata(
            language: "de-DE",
            created: Date(timeIntervalSince1970: 1_774_000_000))
        let document = try PortableDocument(metadata, Section(Paragraph(TextRun(text: "x"))))
        let text = latin1(try write(document))
        XCTAssertTrue(text.contains("/Lang (de-DE) "))
        XCTAssertTrue(text.contains("/CreationDate ("))
    }

    func testWritesImageAltTextAsMarkedContent() throws {
        let image = try ImageBlock(png(width: 4, height: 2, red: 255, green: 0, blue: 0),
                                   mediaType: .png, altText: "Diagramm")
        let document = try PortableDocument(DocumentMetadata(), Section(image))
        let pdf = try write(document)
        let content = PdfStreams.decompress(pdf)
        XCTAssertTrue(content.contains("/Figure <</MCID 0>> BDC\n"))
        XCTAssertTrue(content.contains("EMC\n"))
        let bdc = content.range(of: "BDC")!.lowerBound
        let emc = content.range(of: "EMC")!.lowerBound
        let doIndex = content.range(of: "/Im1 Do")!.lowerBound
        XCTAssertTrue(bdc < doIndex && doIndex < emc)
    }

    func testDrawsTableBorders() throws {
        let document = try PortableDocumentBuilder()
            .table { $0.header("A", "B").row("1", "2") }
            .build()
        let content = PdfStreams.decompress(try write(document))
        XCTAssertTrue(content.contains("0.5 w\n"))
        XCTAssertGreaterThanOrEqual(count(content, " re\n"), 4)
        XCTAssertTrue(content.contains("S\n"))
    }

    func testProducesDeterministicBytes() throws {
        let document = try PortableDocumentBuilder()
            .heading("Title", level: 1)
            .paragraph("One paragraph")
            .bulletList("a", "b")
            .build()
        XCTAssertEqual(try write(document), try write(document))
    }

    func testKeepsCallerOutputUnchanged() throws {
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(
            try PortableDocumentBuilder().paragraph("x").build(), to: &output)
        XCTAssertGreaterThan(output.count, 0)
    }
}
