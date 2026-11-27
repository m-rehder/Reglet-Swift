import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf

/// Port of the PDF parts of the .NET `ReaderChecks` and `MalformedInputChecks`
/// compatibility suites.
final class PdfReaderChecks: XCTestCase {
    // MARK: - Helpers

    private func write(
        _ document: PortableDocument, _ options: PdfWriteOptions = .default
    ) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &output, options: options)
        return output
    }

    private func read(_ bytes: [UInt8]) throws -> ReadResult {
        try PdfDocumentReader.read(bytes)
    }

    private func allText(_ document: PortableDocument) -> String {
        var builder = ""
        for section in document.sections { appendBlocks(&builder, section.blocks) }
        return builder
    }

    private func appendBlocks(_ builder: inout String, _ blocks: [Block]) {
        for block in blocks {
            switch block {
            case let paragraph as Paragraph:
                appendInlines(&builder, paragraph.inlines)
            case let heading as Heading:
                appendInlines(&builder, heading.inlines)
            case let list as ListBlock:
                for item in list.items { appendBlocks(&builder, item.blocks) }
            case let table as TableBlock:
                for row in table.rows {
                    for cell in row.cells { appendBlocks(&builder, cell.blocks) }
                }
            default:
                break
            }
        }
    }

    private func appendInlines(_ builder: inout String, _ inlines: [Inline]) {
        for inline in inlines {
            switch inline {
            case let run as TextRun: builder += run.text
            case is PageNumberField: builder += " "
            default: break
            }
        }
    }

    private func plainText(_ result: ReadResult) -> String {
        result.document.sections
            .flatMap(\.blocks)
            .map { block in
                switch block {
                case let p as Paragraph:
                    return p.inlines.compactMap { ($0 as? TextRun)?.text }.joined()
                case let h as Heading:
                    return h.inlines.compactMap { ($0 as? TextRun)?.text }.joined()
                default:
                    return ""
                }
            }
            .joined(separator: " ")
    }

    func testControlCharactersInMetadataKeepXmpWellFormed() throws {
        let document = try PortableDocumentBuilder()
            .metadata(title: "Ti\u{1}tel & Co", author: "Au\u{2}tor", language: "de\u{3}")
            .paragraph("Hallo").build()
        let pdf = try write(document)
        let text = String(decoding: pdf, as: UTF8.self)
        let start = try XCTUnwrap(text.range(of: "<x:xmpmeta"))
        let end = try XCTUnwrap(text.range(of: "</x:xmpmeta>"))
        let xmp = text[start.lowerBound..<end.upperBound]
        XCTAssertTrue(xmp.contains("Ti\u{FFFD}tel &amp; Co"), String(xmp))
        XCTAssertFalse(xmp.unicodeScalars.contains { $0.value < 0x20 && $0 != "\n" }, "XML 1.0 forbids control characters.")
        // The Info entries mirror XMP, as PDF/A requires.
        let metadata = try read(pdf).document.metadata
        XCTAssertEqual(metadata.title, "Ti\u{FFFD}tel & Co")
        XCTAssertEqual(metadata.author, "Au\u{FFFD}tor")
    }

    // MARK: - O04: text and metadata

    func testReadsPdfTextAndMetadata() throws {
        let document = try PortableDocumentBuilder()
            .metadata(
                title: "Title", author: "Autor", subject: "Betreff",
                keywords: ["one", "two"],
                created: Date(timeIntervalSince1970: 1_790_000_000))
            .heading("Heading", level: 1)
            .paragraph { p in _ = p.text("Hallo ").bold("Welt") }
            .build()

        let result = try read(try write(document))
        XCTAssertEqual(result.document.metadata.title, "Title")
        XCTAssertEqual(result.document.metadata.author, "Autor")
        XCTAssertEqual(result.document.metadata.subject, "Betreff")
        XCTAssertEqual(result.document.metadata.keywords, ["one", "two"])
        XCTAssertEqual(
            result.document.metadata.created?.timeIntervalSince1970 ?? 0,
            1_790_000_000, accuracy: 0.5)

        let text = allText(result.document)
        XCTAssertTrue(text.contains("Heading"), "Unicode text read: \(text)")
        XCTAssertTrue(text.contains("Hallo Welt"), "Formatted text read: \(text)")
    }

    /// O04: Identity-H text is decoded via the ToUnicode CMap.
    func testReadsPdfEmbeddedFontViaToUnicode() throws {
        let fontData = PdfSyntheticTrueTypeFont.build([
            ("head", PdfSyntheticTrueTypeFont.head(
                unitsPerEm: 1000, xMin: 0, yMin: 0, xMax: 500, yMax: 800)),
            ("hhea", PdfSyntheticTrueTypeFont.hhea(
                ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: 1)),
            ("maxp", PdfSyntheticTrueTypeFont.maxp(numGlyphs: 5)),
            ("hmtx", PdfSyntheticTrueTypeFont.hmtx([(advance: 500, lsb: 0)])),
            ("name", PdfSyntheticTrueTypeFont.name("ReaderFont")),
            ("cmap", PdfSyntheticTrueTypeFont.cmap4()),
        ])

        let document = try PortableDocumentBuilder()
            .paragraph { p in _ = try p.span("AA", fontFamily: "Test") }
            .build()

        var options = PdfWriteOptions()
        options.fonts = ["Test": fontData]
        let result = try read(try write(document, options))
        XCTAssertTrue(allText(result.document).contains("AA"),
                      "Identity-H/ToUnicode text read: \(allText(result.document))")
    }

    // MARK: - O04/AC05: page texts

    func testReadsPageTexts() throws {
        let document = try PortableDocumentBuilder()
            .paragraph("first page")
            .build()
        let texts = try PdfDocumentReader.readPageTexts(try write(document))
        XCTAssertEqual(texts.count, 1)
        XCTAssertTrue(texts[0].contains("first page"))
    }

    // MARK: - AD: encryption

    func testReadsEncryptedPdfWithPassword() throws {
        let document = try PortableDocumentBuilder().paragraph("secret").build()
        var options = PdfWriteOptions()
        options.encryption = PdfEncryptionOptions(userPassword: "open", ownerPassword: "owner")
        let pdf = try write(document, options)

        var readOptions = PdfReadOptions()
        readOptions.password = "open"
        let result = try PdfDocumentReader.read(pdf, options: readOptions)
        XCTAssertTrue(allText(result.document).contains("secret"))

        // The wrong/missing password is a validation error.
        XCTAssertThrowsError(try PdfDocumentReader.read(pdf)) { error in
            guard case RegletError.validation = error else {
                return XCTFail("expected validation, got \(error)")
            }
        }
    }

    // MARK: - Malformed input: page tree

    func testPdfPageTreeCycleIsRejected() throws {
        let pdf = pdf(
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [2 0 R] /Count 1 >>")
        XCTAssertThrowsError(try read(pdf))
    }

    func testPdfSelfContainedObjectStreamIsRejected() throws {
        var builder = "%PDF-1.7\n"
        let xrefOffset = builder.utf8.count
        let entries: [UInt8] = [2, 0, 0, 0, 1, 0, 0]
        builder += "2 0 obj\n<< /Type /XRef /W [1 4 2] /Index [1 1] /Size 3 /Root 1 0 R /Length 7 >>\nstream\n"
        var pdf = Array(builder.utf8)
        pdf.append(contentsOf: entries)
        pdf.append(contentsOf: Array("\nendstream\nendobj\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8))
        XCTAssertThrowsError(try read(pdf))
    }

    func testPdfStrayDelimiterDoesNotHang() throws {
        let pdf = singlePagePdf("BT } { ) ET")
        // Individual separators in the content stream must not loop forever.
        let expectation = expectation(description: "read completes")
        DispatchQueue.global().async {
            _ = try? self.read(pdf)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 10)
    }

    func testPdfHugeBfRangeWithSurrogateTargetIsBounded() throws {
        let cmap = "begincmap 1 beginbfrange <0000> <FFFFFFFF> <D83DDE00> endbfrange endcmap"
        let pdf = pdf(
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
            stream("BT /F1 12 Tf <00000001> Tj ET"),
            "<< /Type /Font /Subtype /Type0 /BaseFont /X /ToUnicode 6 0 R >>",
            stream(cmap))
        XCTAssertEqual(plainText(try read(pdf)), "\u{1F600}\u{1F601}")
    }

    func testPdfFlateBombIsRejected() throws {
        var zeros = [UInt8](repeating: 0, count: 1 << 20)
        var payload: [UInt8] = []
        for _ in 0..<300 { payload.append(contentsOf: zeros) }
        let compressed = try PdfStreamCompressor.compress(payload)
        XCTAssertThrowsError(
            try PdfStreamFilters.decode(compressed, [PdfFilter("FlateDecode", nil)]))
        zeros.removeAll()
    }

    func testPdfInvalidPredictorIsRejected() throws {
        let compressed = try PdfStreamCompressor.compress([1, 2, 3])
        let parameters = PdfDictionary()
        parameters["Predictor"] = .integer(2)
        parameters["Columns"] = .integer(0)
        XCTAssertThrowsError(
            try PdfStreamFilters.decode(compressed, [PdfFilter("FlateDecode", parameters)]))
    }

    func testPdfIncrementalUpdateUsesNewestObject() throws {
        let original = singlePagePdf("BT /F1 12 Tf (OLD) Tj ET")
        let text = String(decoding: original, as: UTF8.self)
        let startIndex = text.range(of: "startxref")!.upperBound
        let previous = text[startIndex...].split(separator: "\n")[0]

        var update = ""
        let objectOffset = original.count
        update += "4 0 obj\n\(stream("BT /F1 12 Tf (NEW) Tj ET"))\nendobj\n"
        let xrefOffset = objectOffset + update.utf8.count
        update += "xref\n4 1\n\(String(format: "%010d", objectOffset)) 00000 n \ntrailer\n<< /Size 5 /Root 1 0 R /Prev \(previous) >>\nstartxref\n\(xrefOffset)\n%%EOF\n"

        var updated = original
        updated.append(contentsOf: Array(update.utf8))
        XCTAssertEqual(plainText(try read(updated)), "NEW")
    }

    func testPdfStreamWithoutLengthDropsCrLf() throws {
        // /Length as an indirect reference: the reader searches for
        // "endstream"; a CRLF before it is not part of the data.
        let pdf = pdf(
            "<< /Type /Catalog >>",
            "<< /Length 3 0 R >>\nstream\r\nabc\r\nendstream",
            "3")
        let file = try PdfFile.load(pdf)
        let stream = try file.getStream(.reference(2))
        XCTAssertEqual(stream?.raw, Array("abc".utf8))
    }

    func testPdfFlippedCtmKeepsLineOrder() throws {
        let pdf = singlePagePdf(
            "1 0 0 -1 0 792 cm BT /F1 12 Tf 1 0 0 -1 72 100 Tm (First) Tj 1 0 0 -1 72 114 Tm (Second) Tj ET")
        let result = try read(pdf)
        let blocks = result.document.sections[0].blocks
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(plainText(result), "First Second")
    }

    func testPdfWrittenAtStreamOffsetIsReadable() throws {
        let document = try PortableDocumentBuilder().paragraph("hello").build()
        var output = [UInt8](repeating: 0, count: 100)
        _ = try PdfDocumentWriter.write(document, to: &output)
        let pdf = Array(output[100...])
        XCTAssertEqual(plainText(try read(pdf)), "hello")
    }

    func testGarbageInputRaisesValidation() throws {
        let garbage = Array("this is not a document".utf8)
        XCTAssertThrowsError(try read(garbage))

        let brokenObjectStream = pdf(
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] >>",
            "<< /Type /Page /Contents [ 99999999999 0 R ] >>")
        XCTAssertThrowsError(try read(brokenObjectStream))
    }

    func testActualTextAndRightToLeftLines() throws {
        // The glyphs "xx" are replaced by the ActualText; the line is right-to-left throughout and
        // stored in visual order, so it is reversed, the number keeps its logical order.
        let content = "BT /F1 12 Tf 72 700 Td /Span << /ActualText <FEFF064506270644063300200032003000320036> >> BDC (xx) Tj EMC ET"
        XCTAssertEqual(plainText(try read(singlePagePdf(content))), "2026 سلام")
        XCTAssertEqual(try PdfDocumentReader.readPageTexts(singlePagePdf(content)), ["2026 سلام"])
        XCTAssertTrue(PdfDocumentReader.isReversibleRightToLeft("سلام"))
        XCTAssertFalse(PdfDocumentReader.isReversibleRightToLeft("سلام abc"), "Latin letters keep the visual order.")
    }

    func testSortsLinesAndJoinsHyphenatedWords() throws {
        // The second line is drawn first; the first line ends with a hyphen.
        let content = "BT /F1 12 Tf 72 686 Td (trennung am Ende) Tj ET BT /F1 12 Tf 72 700 Td (Silben-) Tj ET"
        XCTAssertEqual(plainText(try read(singlePagePdf(content))), "Silbentrennung am Ende")
    }

    func testReadsAnnotationsAndCustomProperties() throws {
        let bytes = pdf(
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Annots [5 0 R 6 0 R] >>",
            stream("BT /F1 12 Tf 72 700 Td (x) Tj ET"),
            "<< /Type /Annot /Subtype /Text /Rect [100 200 80 230] /Contents (Notiz) /T (Anna) /C [1 0 0] /Name /Comment >>",
            "<< /Type /Annot /Subtype /Link /Rect [0 0 10 10] >>",
            "<< /Title (T) /Projekt (X) /Producer (P) >>",
            info: 7)
        let annotations = try PdfDocumentReader.readAnnotations(bytes)
        XCTAssertEqual(annotations.count, 1, "A link is not an annotation of the model.")
        let note = try XCTUnwrap(annotations.first)
        XCTAssertEqual(note.kind, .text)
        XCTAssertEqual(note.page, 1)
        XCTAssertEqual(note.x, 80)
        XCTAssertEqual(note.width, 20)
        XCTAssertEqual(note.content, "Notiz")
        XCTAssertEqual(note.author, "Anna")
        XCTAssertEqual(note.color, Color(r: 255, g: 0, b: 0))
        XCTAssertEqual(note.icon, "Comment")
        XCTAssertEqual(try read(bytes).document.metadata.customProperties, ["Projekt": "X"])
    }

    // MARK: - Helpers

    private func singlePagePdf(_ content: String) -> [UInt8] {
        pdf(
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /Contents 4 0 R >>",
            stream(content))
    }

    private func stream(_ content: String) -> String {
        "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
    }

    /// Builds a PDF with a classic xref table from the given objects (number = index + 1).
    private func pdf(_ objects: String..., info: Int? = nil) -> [UInt8] {
        var builder = "%PDF-1.7\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(builder.utf8.count)
            builder += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = builder.utf8.count
        builder += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets {
            builder += String(format: "%010d", offset) + " 00000 n \n"
        }
        let infoEntry = info.map { " /Info \($0) 0 R" } ?? ""
        builder += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R\(infoEntry) >>\nstartxref\n\(xref)\n%%EOF\n"
        return Array(builder.utf8)
    }
}
