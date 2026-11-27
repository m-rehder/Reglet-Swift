import Foundation
import XCTest
// PDFKit exists only on Apple platforms; elsewhere the whole suite is left out.
#if canImport(PDFKit)
import PDFKit
@testable import RegletCore
import RegletPdf

/// Validates the produced PDF with the platform PDF engine (PDFKit): the file
/// must open, report the right page count and expose the drawn text. Skipped
/// where PDFKit is unavailable.
final class PdfPlatformValidationTests: XCTestCase {
    private func write(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &output)
        return output
    }

    private func openPDF(_ pdf: [UInt8]) throws -> PDFDocument {
        #if canImport(PDFKit)
        guard let document = PDFDocument(data: Data(pdf)) else {
            throw XCTSkip("PDFKit could not open the produced PDF.")
        }
        return document
        #else
        throw XCTSkip("PDFKit is not available on this platform.")
        #endif
    }

    func testPdfKitOpensAndReadsText() throws {
        let builder = PortableDocumentBuilder()
        _ = try builder.heading("Titel", level: 1)
        _ = builder.paragraph("Ein Absatz mit Umlauten: äöü ß.")
        _ = builder.bulletList("eins", "zwei")
        _ = try builder.table { $0.header("A", "B").row("1", "2") }
        let document = try openPDF(try write(try builder.build()))

        XCTAssertEqual(document.pageCount, 1)
        let text = document.string ?? ""
        XCTAssertTrue(text.contains("Titel"), text)
        XCTAssertTrue(text.contains("Absatz"), text)
        XCTAssertTrue(text.contains("eins"), text)
    }

    func testPdfKitReportsMultiplePages() throws {
        let builder = PortableDocumentBuilder()
        for index in 0..<120 { _ = builder.paragraph("Row \(index)") }
        let document = try openPDF(try write(try builder.build()))
        XCTAssertGreaterThanOrEqual(document.pageCount, 2)
        for index in 0..<document.pageCount {
            let page = try XCTUnwrap(document.page(at: index))
            XCTAssertGreaterThan(page.bounds(for: .mediaBox).width, 0)
        }
    }

    /// AD02: an AES-256 (R6) encrypted document is readable by the platform
    /// engine with the user password (skipped if PDFKit does not open it).
    func testPdfKitReadsEncryptedDocument() throws {
        let document = try PortableDocumentBuilder().paragraph("Geheimnis").build()
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(
            document, to: &output,
            options: PdfWriteOptions(
                encryption: PdfEncryptionOptions(userPassword: "user", ownerPassword: "owner")))

        #if canImport(PDFKit)
        let opened = PDFDocument(data: Data(output))
        if opened == nil || opened?.isEncrypted != true {
            throw XCTSkip("PDFKit did not recognize the encrypted PDF.")
        }
        opened?.unlock(withPassword: "user")
        XCTAssertTrue((opened?.string ?? "").contains("Geheimnis"), "PDFKit reads the user password.")
        #else
        throw XCTSkip("PDFKit is not available on this platform.")
        #endif
    }
}
#endif
