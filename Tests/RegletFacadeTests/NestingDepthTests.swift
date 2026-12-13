import XCTest
import Reglet
import RegletCore
import RegletDocx
import RegletOdt
import RegletPdf

/// Deep nesting is an error, not a stack overflow that ends the process.
final class NestingDepthTests: XCTestCase {
    private func nestedTables(_ depth: Int) throws -> Block {
        var block: Block = Paragraph(TextRun(text: "x"))
        for _ in 0..<depth {
            block = try TableBlock(rows: [try TableRow(cells: [TableCell(blocks: [block])])])
        }
        return block
    }

    private func document(_ block: Block, header: HeaderFooter? = nil) throws -> PortableDocument {
        try PortableDocument(
            DocumentMetadata(), sections: [Section(blocks: [block], header: header)], numbering: TestLists.all)
    }

    func testRejectsDeepNestingInEveryFormat() throws {
        var mixed: Block = Paragraph(TextRun(text: "x"))
        for _ in 0..<100 {
            let note = Paragraph(inlines: [TextRun(text: "n"), Footnote(mixed)])
            let table = try TableBlock(rows: [try TableRow(cells: [TableCell(blocks: [note])])])
            mixed = TestLists.bullet([ListItem(table)])
        }
        let rejected = [
            // Far above the limit; from about 20,000 levels releasing the model itself overflows (ARC).
            try document(try nestedTables(5_000)),
            try document(Paragraph(TextRun(text: "x")), header: HeaderFooter(try nestedTables(300))),
            try document(mixed),
        ]
        for format in [DocumentFormat.docx, .odt, .pdf, .rtf] {
            for doc in rejected {
                var output: [UInt8] = []
                XCTAssertThrowsError(try DocumentWriter.write(doc, to: &output, format: format)) { error in
                    XCTAssertTrue("\(error)".contains("nested deeper"), "\(format): \(error)")
                }
            }
            var output: [UInt8] = []
            XCTAssertNoThrow(try DocumentWriter.write(try document(try nestedTables(256)), to: &output, format: format))
        }
    }
}

/// Images in headers and footers count against the image limits as body images do.
final class BandImageLimitTests: XCTestCase {
    func testHeaderImageOverThePixelLimitIsRejected() throws {
        // A 1×1 PNG whose header claims 100×100 pixels: the limit reads only the IHDR.
        var png: [UInt8] = [
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52,
            0, 0, 0, 1, 0, 0, 0, 1, 8, 0, 0, 0, 0, 0x3A, 0x7E, 0x9B, 0x55, 0, 0, 0, 10,
            0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x60, 0, 0, 0, 2, 0, 1, 0xE5, 0x27, 0xDE, 0xFC,
            0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
        ]
        png[19] = 100
        png[23] = 100
        let header = HeaderFooter(try ImageBlock(png, mediaType: .png))
        let document = try PortableDocument(
            DocumentMetadata(), Section(blocks: [Paragraph(TextRun(text: "x"))], header: header))
        let limits = ResourceLimits(maxImagePixels: 1000)
        var docx = DocxWriteOptions(); docx.limits = limits
        var odt = OdtWriteOptions(); odt.limits = limits
        var pdf = PdfWriteOptions(); pdf.limits = limits
        var output: [UInt8] = []
        XCTAssertThrowsError(try DocumentWriter.write(document, to: &output, format: .docx, options: docx))
        XCTAssertThrowsError(try DocumentWriter.write(document, to: &output, format: .odt, options: odt))
        XCTAssertThrowsError(try DocumentWriter.write(document, to: &output, format: .pdf, options: pdf))
    }
}
