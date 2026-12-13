import Foundation
import XCTest
import RegletCore
import RegletDocx
import RegletOdt
import RegletPdf
import RegletRtf
import RegletHtml
import RegletMarkdown
import Reglet

/// Port of the .NET `FacadeChecks` and `ReadmeExampleChecks` compatibility
/// suites (phase 13, E04/E09/E10).
final class FacadeChecks: XCTestCase {
    private func writeBytes(
        _ document: PortableDocument, _ format: DocumentFormat
    ) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocumentWriter.write(document, to: &output, format: format)
        return output
    }

    private func latin1(_ bytes: [UInt8]) -> String {
        String(bytes.map { Character(UnicodeScalar($0)) })
    }

    private func temporaryDirectory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("reglet-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Format detection

    /// The formats Reglet writes (DOC is read only).
    private static let writable = DocumentFormat.allCases.filter { $0 != .doc }

    func testFormatFromPath() throws {
        XCTAssertEqual(try DocumentWriter.formatFromPath("REPORT.DOCX"), .docx)
        XCTAssertEqual(try DocumentWriter.formatFromPath("a.odt"), .odt)
        XCTAssertEqual(try DocumentWriter.formatFromPath("a.pdf"), .pdf)
        XCTAssertThrowsError(try DocumentWriter.formatFromPath("bericht"))
        XCTAssertEqual(try DocumentWriter.formatFromPath("bericht.doc"), .doc, "doc recognised (read only)")
        XCTAssertThrowsError(try DocumentWriter.formatFromPath("bericht.wpd"))
        XCTAssertEqual(try DocumentReader.formatFromPath("x.docx"), .docx)
    }

    // MARK: - Writing

    func testWritesToPath() throws {
        let document = try PortableDocumentBuilder().paragraph("Hallo").build()
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        for (extensionName, magic) in [("docx", "PK"), ("odt", "PK"), ("pdf", "%PDF-1.7")] {
            let path = directory.appendingPathComponent("report.\(extensionName)").path
            _ = try DocumentWriter.write(document, toFile: path)
            let bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
            XCTAssertGreaterThan(bytes.count, 0)
            XCTAssertTrue(latin1(bytes).hasPrefix(magic), "\(extensionName) magic")
        }
    }

    func testWritesToStream() throws {
        let document = try PortableDocumentBuilder().paragraph("Stream").build()
        for format in Self.writable {
            let bytes = try writeBytes(document, format)
            XCTAssertGreaterThan(bytes.count, 0, "\(format) writes bytes")
        }
    }

    func testReportsMetrics() throws {
        let document = try PortableDocumentBuilder().paragraph("Hallo").build()

        for format in Self.writable {
            var output: [UInt8] = []
            var options = WriteOptions()
            options.collectMetrics = true
            let result: WriteResult
            switch format {
            case .docx, .flatOpc:
                result = try DocumentWriter.write(
                    document, to: &output, format: format, options: DocxWriteOptions(options: options))
            case .odt:
                result = try DocumentWriter.write(
                    document, to: &output, format: format, options: OdtWriteOptions(options: options))
            case .pdf:
                result = try DocumentWriter.write(
                    document, to: &output, format: format, options: PdfWriteOptions(options: options))
            case .html:
                result = try DocumentWriter.write(
                    document, to: &output, format: format, options: HtmlWriteOptions(options: options))
            case .markdown:
                result = try DocumentWriter.write(
                    document, to: &output, format: format, options: MarkdownWriteOptions(options: options))
            case .text:
                result = try DocumentWriter.write(
                    document, to: &output, format: format, options: TextWriteOptions(options: options))
            case .rtf:
                result = try DocumentWriter.write(
                    document, to: &output, format: format, options: RtfWriteOptions(options: options))
            case .doc:
                continue
            }

            guard let metrics = result.metrics else {
                return XCTFail("\(format): metrics are reported.")
            }
            XCTAssertEqual(metrics.bytes, output.count, "\(format): bytes match the output.")
            XCTAssertGreaterThanOrEqual(metrics.duration, 0)
            if format == .pdf {
                XCTAssertGreaterThanOrEqual(metrics.pages ?? 0, 1, "PDF: page count")
            } else {
                XCTAssertNil(metrics.pages, "\(format): page count unknown")
            }
        }
    }

    func testForeignOptionsAreRejected() throws {
        let document = try PortableDocumentBuilder().paragraph("x").build()
        var output: [UInt8] = []
        XCTAssertThrowsError(
            try DocumentWriter.write(
                document, to: &output, format: .docx, options: OdtWriteOptions()))
        XCTAssertTrue(output.isEmpty, "Foreign options write no data.")
    }

    func testWritesInParallelDeterministically() throws {
        let document = try PortableDocumentBuilder()
            .metadata(title: "Parallel")
            .heading("Title", level: 1)
            .paragraph("Text")
            .bulletList("a", "b")
            .table { t in t.header("A", "B").row("1", "2") }
            .build()

        let expected = Dictionary(uniqueKeysWithValues: try Self.writable.map {
            ($0, try writeBytes(document, $0))
        })

        let lock = NSLock()
        var mismatch = false
        DispatchQueue.concurrentPerform(iterations: 24) { index in
            guard let bytes = try? self.writeBytes(document, Self.writable[index % 3]) else {
                lock.lock(); mismatch = true; lock.unlock()
                return
            }
            if bytes != expected[Self.writable[index % 3]] {
                lock.lock(); mismatch = true; lock.unlock()
            }
        }
        XCTAssertFalse(mismatch, "Parallel output is identical to sequential.")
    }

    func testAtomicWriteKeepsExistingFileOnFailure() throws {
        let document = try PortableDocumentBuilder().paragraph("x").build()
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let existing = directory.appendingPathComponent("existing.docx")
        try Data("Original".utf8).write(to: existing)

        // A cancelled write must fail and leave the existing file untouched.
        XCTAssertThrowsError(
            try DocumentWriter.write(document, toFile: existing.path, isCancelled: { true }))
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "Original")
    }

    // MARK: - Reading

    func testRoundTripThroughFacade() throws {
        let document = try PortableDocumentBuilder()
            .metadata(title: "Facade")
            .heading("Heading", level: 1)
            .paragraph("body")
            .build()

        for format in Self.writable {
            let bytes = try writeBytes(document, format)
            let read = try DocumentReader.read(bytes, format: format)
            XCTAssertGreaterThanOrEqual(read.document.sections.count, 1)
        }
    }

    func testReadsFromPath() throws {
        let document = try PortableDocumentBuilder().paragraph("path").build()
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let path = directory.appendingPathComponent("doc.docx").path
        _ = try DocumentWriter.write(document, toFile: path)
        let result = try DocumentReader.read(path)
        XCTAssertGreaterThanOrEqual(result.document.sections.count, 1)
    }

    func testReadsPdfPagesThroughFacade() throws {
        let document = try PortableDocumentBuilder().paragraph("page text").build()
        var output: [UInt8] = []
        _ = try DocumentWriter.write(document, to: &output, format: .pdf)
        let pages = try DocumentReader.readPdfPages(output)
        XCTAssertEqual(pages.count, 1)
        XCTAssertTrue(pages[0].contains("page text"))
    }

    // MARK: - README example (E10)

    func testReadmeExample() throws {
        let document = try PortableDocumentBuilder()
            .metadata(title: "Monthly report", author: "Example Ltd")
            .page(size: .a4, margins: .normal)
            .heading("September 2026", level: 1)
            .paragraph { p in _ = p.text("Status: ").bold("ready") }
            .bulletList("Windows", "macOS", "Linux")
            .table { t in t.header("Metric", "Value").row("Documents", "42") }
            .build()

        XCTAssertEqual(document.sections.count, 1)
        XCTAssertEqual(document.sections[0].blocks.count, 4)

        for format in Self.writable {
            XCTAssertFalse(try writeBytes(document, format).isEmpty, "README example \(format)")
        }
    }
}
