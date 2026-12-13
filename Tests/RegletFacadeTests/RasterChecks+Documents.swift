import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
import RegletFonts
@testable import RegletImaging
@testable import RegletPdf

/// Documents as PNG (ADR-0053 phase 7c, fourth step), port of the .NET `RasterChecks.Documents`: a document laid out by
/// the PDF writer and drawn by the rasterizer, built in code and read back from DOCX, ODT and HTML, its standard fonts
/// drawn by a stand-in.
extension RasterChecks {
    func testDocumentsAsImages() throws {
        let document = try PortableDocumentBuilder()
            .heading("AOA", level: 1)
            .paragraph("AOAOA OAOAO")
            .pageBreak()
            .paragraph("AAAA OOOO")
            .build()
        // The writer leaves the standard fonts unembedded by default; the test font stands in for Helvetica and, as HTML
        // is read with a serif font, for Times (A a square, O a diamond).
        let fonts = try FontCollection.empty.add("Arimo", try FontFace.load(testTrueType())).add("Tinos", try FontFace.load(testTrueType()))
        let options = PdfRasterOptions(resolution: 36, fontCollection: fonts)

        let images = try DocumentRasterizer.renderPages(document, options: options)
        XCTAssertTrue(images.warnings.isEmpty && images.pages.count == 2 && images.pages.allSatisfy { $0.width == 298 && $0.warnings.isEmpty }, "two A4 pages at 36 dpi, no warning")
        XCTAssertTrue(try images.pages.allSatisfy { try Self.ink($0) > 50 }, "text is drawn on both pages")

        // The same images as drawing the PDF the writer writes.
        var pdf: [UInt8] = []
        try PdfDocumentWriter.write(document, to: &pdf)
        let direct = try PdfRasterizer.renderPages(pdf, options: options)
        XCTAssertEqual(images.pages.map(\.png), direct.map(\.png), "the same images as the written PDF")

        XCTAssertEqual(try DocumentRasterizer.renderPage(document, pageNumber: 2, options: options).pages.map(\.png), [images.pages[1].png], "one page drawn alone")
        XCTAssertThrowsError(try DocumentRasterizer.renderPage(document, pageNumber: 3, options: options), "a page beyond the last")
        XCTAssertThrowsError(try DocumentRasterizer.renderPage(document, pageNumber: 0), "page 0")
        XCTAssertThrowsError(try DocumentRasterizer.renderPages(document, options: PdfRasterOptions(resolution: 0)), "a resolution of 0")

        // Encryption is not applied to the PDF the images come from.
        var encrypting = PdfWriteOptions.default
        encrypting.encryption = PdfEncryptionOptions(userPassword: "secret")
        XCTAssertEqual(try DocumentRasterizer.renderPage(document, pageNumber: 1, options: options, writeOptions: encrypting).pages.map(\.png), [images.pages[0].png], "encryption is ignored")

        // Read back from each format and drawn.
        for format in [DocumentFormat.docx, .odt, .html] {
            var file: [UInt8] = []
            _ = try DocumentWriter.write(document, to: &file, format: format)
            let read = try DocumentReader.read(file, format: format).document
            let pages = try DocumentRasterizer.renderPages(read, options: options)
            XCTAssertTrue(try pages.pages.count == 2 && pages.pages.allSatisfy { try Self.ink($0) > 50 && $0.warnings.isEmpty }, "\(format): two pages with text")
        }
    }

    /// The samples darker than a light grey.
    private static func ink(_ page: PdfPageImage) throws -> Int {
        try PdfPngDecoder.decode(page.png).samples.filter { $0 < 128 }.count
    }
}
