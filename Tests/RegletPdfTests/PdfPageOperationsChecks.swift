import XCTest
@testable import RegletCore
@testable import RegletPdf

/// Page operations and the rewriter (port of the .NET `PdfRewriterChecks` and the page-operation checks).
final class PdfPageOperationsChecks: XCTestCase {
    private func threePages(_ title: String = "Doc") throws -> [UInt8] {
        let document = try PortableDocumentBuilder()
            .metadata(title: title)
            .heading("Alpha chapter", level: 1).paragraph("first page text")
            .pageBreak().heading("Beta chapter", level: 1).paragraph("second page text")
            .pageBreak().heading("Gamma chapter", level: 1).paragraph("third page text")
            .build()
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &output)
        return output
    }

    private func texts(_ pdf: [UInt8]) throws -> [String] { try PdfDocumentReader.readPageTexts(pdf) }

    private func text(_ pdf: [UInt8]) -> String { String(decoding: pdf, as: UTF8.self) }

    func testRewritePreservesContentAndOutline() throws {
        let source = try threePages()
        XCTAssertTrue(text(source).contains("/Outlines"))
        let rewritten = try PdfRewriter.rewrite(source)
        XCTAssertTrue(text(rewritten).contains("/Outlines"))
        XCTAssertEqual(try texts(rewritten), try texts(source))
        XCTAssertEqual(try PdfRewriter.rewrite(source), rewritten, "deterministic")
    }

    func testRewriteReplacesMetadata() throws {
        let rewritten = try PdfRewriter.rewrite(try threePages("Old"), metadata: DocumentMetadata(title: "New title", author: "Me"))
        let content = text(rewritten)
        XCTAssertTrue(content.contains("New title"))
        XCTAssertFalse(content.contains("(Old)"))
        XCTAssertEqual(try texts(rewritten).count, 3)
    }

    func testRewriteDecryptsEncryptedSource() throws {
        let document = try PortableDocumentBuilder().paragraph("secret text").build()
        var options = PdfWriteOptions()
        options.encryption = PdfEncryptionOptions(userPassword: "pw")
        var encrypted: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &encrypted, options: options)
        XCTAssertThrowsError(try PdfRewriter.rewrite(encrypted))
        let plain = try PdfRewriter.rewrite(encrypted, options: PdfReadOptions(password: "pw"))
        XCTAssertFalse(text(plain).contains("/Encrypt"))
        XCTAssertTrue(try texts(plain).joined().contains("secret text"))
    }

    func testExtractRangeAndListKeepOutlineOfCopiedPages() throws {
        let source = try threePages()
        let second = try PdfPageOperations.extract(source, fromPage: 2, toPage: 3)
        XCTAssertEqual(try texts(second).count, 2)
        XCTAssertTrue(try texts(second)[0].contains("second page"))
        XCTAssertTrue(text(second).contains("Beta chapter"))
        XCTAssertFalse(text(second).contains("Alpha chapter"))

        let reversed = try PdfPageOperations.extract(source, pages: [3, 1])
        let reversedTexts = try texts(reversed)
        XCTAssertTrue(reversedTexts[0].contains("third") && reversedTexts[1].contains("first"))

        XCTAssertThrowsError(try PdfPageOperations.extract(source, fromPage: 2, toPage: 9))
        XCTAssertThrowsError(try PdfPageOperations.extract(source, fromPage: 0, toPage: 1))
        XCTAssertThrowsError(try PdfPageOperations.extract(source, pages: [4]))
    }

    func testMergeConcatenatesPagesAndOutlines() throws {
        let merged = try PdfPageOperations.merge([try threePages("A"), try threePages("B")])
        if let dir = ProcessInfo.processInfo.environment["REGLET_SIGNED_DIR"] { try Data(merged).write(to: URL(fileURLWithPath: dir + "/merged.pdf")) }
        XCTAssertEqual(try texts(merged).count, 6)
        XCTAssertTrue(text(merged).contains("/Outlines"))
        XCTAssertEqual(try PdfPageOperations.merge([try threePages(), try threePages()]).count, try PdfPageOperations.merge([try threePages(), try threePages()]).count)
        _ = try PdfFile.load(merged)
    }

    func testPageOperationsRefuseEncryptedSource() throws {
        let document = try PortableDocumentBuilder().paragraph("x").build()
        var options = PdfWriteOptions()
        options.encryption = PdfEncryptionOptions(userPassword: "pw")
        var encrypted: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &encrypted, options: options)
        XCTAssertThrowsError(try PdfPageOperations.extract(encrypted, fromPage: 1, toPage: 1))
    }

    func testRewriteRejectsFilesWithoutCatalog() {
        XCTAssertThrowsError(try PdfRewriter.rewrite(Array("not a pdf".utf8)))
    }
}
