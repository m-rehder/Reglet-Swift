import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf

/// Port of the .NET `PdfAChecks`: phase R, PDF/A. Checks the archive output
/// (R02), attachments (R03), XMP consistency (R04) and — if configured — the
/// external validator (R01/R05).
final class PdfAChecks: XCTestCase {
    /// R02: the supplied ICC profile is structurally valid (header, tag table, tags).
    func testBuildsValidSrgbIccProfile() {
        let profile = PdfIccProfile.srgb()
        XCTAssertEqual(readU32(profile, 0), UInt32(profile.count), "Profile size matches.")
        XCTAssertEqual(readU32(profile, 8), 0x0210_0000, "ICC version 2.1.")
        XCTAssertEqual(ascii(profile, 36, 4), "acsp")
        XCTAssertEqual(ascii(profile, 12, 4), "mntr")
        XCTAssertEqual(ascii(profile, 16, 4), "RGB ")
        XCTAssertEqual(ascii(profile, 20, 4), "XYZ ")

        let tagCount = Int(readU32(profile, 128))
        XCTAssertGreaterThanOrEqual(tagCount, 9, "At least 9 tags.")

        var signatures = Set<String>()
        for index in 0..<tagCount {
            let entry = 132 + index * 12
            signatures.insert(ascii(profile, entry, 4))
            let tagOffset = Int(readU32(profile, entry + 4))
            let tagSize = Int(readU32(profile, entry + 8))
            XCTAssertTrue(
                tagOffset >= 0 && tagSize > 0 && tagOffset + tagSize <= profile.count,
                "Tag lies in the profile.")
        }
        for required in ["desc", "wtpt", "rXYZ", "gXYZ", "bXYZ", "rTRC", "gTRC", "bTRC", "cprt"] {
            XCTAssertTrue(signatures.contains(required), "Tag '\(required)' present.")
        }
    }

    /// R02: PDF/A-2b with OutputIntent, trailer ID and consistent XMP.
    func testWritesPdfA2b() throws {
        let bytes = try write(.pdfA2b, attachments: nil)
        let text = latin1(bytes)

        XCTAssertTrue(text.contains("/OutputIntents ["))
        XCTAssertTrue(text.contains("/S /GTS_PDFA1"))
        XCTAssertTrue(text.contains("/DestOutputProfile "))
        XCTAssertTrue(text.contains("/N 3 "))
        XCTAssertTrue(text.contains("/ID [<"))
        XCTAssertTrue(text.contains("<pdfaid:part>2</pdfaid:part>"))
        XCTAssertTrue(text.contains("<pdfaid:conformance>B</pdfaid:conformance>"))

        // PDF/A forbids the standard 14 fonts; only the embedded font may occur.
        XCTAssertFalse(text.contains("/BaseFont /Helvetica"), "No default font in PDF/A.")
        XCTAssertTrue(text.contains("/FontFile2 "))
        XCTAssertEqual(PdfValidator.validate(bytes), [])
    }

    /// R02: without an embedded font PDF/A is rejected.
    func testRejectsPdfAWithoutEmbeddedFont() throws {
        let document = try PortableDocumentBuilder().paragraph("Hallo").build()
        var output: [UInt8] = []
        XCTAssertThrowsError(
            try PdfDocumentWriter.write(
                document, to: &output, options: PdfWriteOptions(pdfA: .pdfA2b)),
            "PDF/A without an embedded font must fail."
        ) { error in
            guard case .unsupported = error as? RegletError else {
                return XCTFail("Expected an unsupported error, got \(error).")
            }
        }
    }

    /// PDF/A and PDF/UA forbid the replacement glyph: text the embedded font cannot draw fails (catch-up §130).
    func testRejectsMissingGlyph() throws {
        func write(_ text: String, _ options: PdfWriteOptions) throws -> [UInt8] {
            var options = options
            options.fonts = ["": PdfHalloFont.build()]
            var output: [UInt8] = []
            _ = try PdfDocumentWriter.write(try PortableDocumentBuilder().metadata(title: "Report", language: "en").paragraph(text).build(), to: &output, options: options)
            return output
        }
        func rejects(_ text: String, _ options: PdfWriteOptions, _ message: String) {
            XCTAssertThrowsError(try write(text, options), message) { error in
                guard case .unsupported(let reason) = error as? RegletError, reason.contains("no glyph") else {
                    return XCTFail("\(message): \(error)")
                }
            }
        }
        rejects("HalloZ", PdfWriteOptions(pdfA: .pdfA2b), "PDF/A: no Z in the font")
        rejects("Hallo漢", PdfWriteOptions(pdfUA: true), "PDF/UA: no 漢 in the font")
        // Right to left goes through the shaper: glyph 0 among the shaped glyphs.
        rejects("Hallo\u{05D0}", PdfWriteOptions(pdfA: .pdfA2b), "PDF/A: no alef in the font (shaped)")
        XCTAssertNoThrow(try write("HalloZ", PdfWriteOptions()), "without PDF/A or PDF/UA the replacement glyph is drawn.")

        // A tab and invisible characters are no missing glyphs; a strict run must not stop at them.
        var strict = PdfWriteOptions(pdfA: .pdfA2b)
        strict.unsupportedContent = .fail
        XCTAssertNoThrow(try write("Hal\tlo", strict))
        XCTAssertNoThrow(try write("Ha\u{FEFF}llo\u{01}\u{AD}", strict))
        for separator in ["\u{2028}", "\u{2029}", "\r\n"] {
            let lines = try PdfDocumentReader.readPageTexts(try write("Hal\(separator)lo", PdfWriteOptions(pdfA: .pdfA2b)))[0]
            XCTAssertTrue(lines.contains("Hal\nlo"), "\(separator.unicodeScalars.map { String($0.value, radix: 16) }) breaks the line once: \(lines)")
        }
    }

    /// R03: PDF/A-3 embeds attachments as /EmbeddedFile with a relationship.
    func testWritesPdfA3Attachments() throws {
        let attachment = PdfAttachment(
            name: "daten.txt", data: Array("Anhang".utf8),
            mimeType: "text/plain", description: "Sample data", relationship: "Data")

        let bytes = try write(.pdfA3b, attachments: [attachment])
        let text = latin1(bytes)
        XCTAssertTrue(text.contains("<pdfaid:part>3</pdfaid:part>"))
        XCTAssertTrue(text.contains("/Type /EmbeddedFile "))
        XCTAssertTrue(text.contains("/Subtype /text#2Fplain"))
        XCTAssertTrue(text.contains("/Type /Filespec"))
        XCTAssertTrue(text.contains("/AFRelationship /Data"))
        XCTAssertTrue(text.contains("/EmbeddedFiles "))
        XCTAssertTrue(text.contains("(daten.txt)"))
        XCTAssertEqual(PdfValidator.validate(bytes), [])
    }

    /// R03: PDF/A-2 rejects attachments.
    func testRejectsAttachmentsInPdfA2() throws {
        let attachment = PdfAttachment(name: "a.txt", data: Array("x".utf8))
        let document = try PortableDocumentBuilder().paragraph("Hallo").build()
        var output: [UInt8] = []
        XCTAssertThrowsError(
            try PdfDocumentWriter.write(
                document, to: &output,
                options: PdfWriteOptions(pdfA: .pdfA2b, attachments: [attachment])),
            "Attachments in PDF/A-2 must fail."
        ) { error in
            guard case .invalidArgument = error as? RegletError else {
                return XCTFail("Expected an invalidArgument error, got \(error).")
            }
        }
    }

    /// R01/R05: use veraPDF from PATH, with an optional explicit executable path.
    func testValidatesWithVeraPdfWhenConfigured() throws {
        let environment = ProcessInfo.processInfo.environment
        let verapdf = environment["REGLET_VERAPDF"] ?? environment["PATH"]?
            .split(separator: ":").map { "\($0)/verapdf" }
            .first(where: FileManager.default.isExecutableFile(atPath:))
        guard let verapdf, FileManager.default.isExecutableFile(atPath: verapdf)
        else {
            throw XCTSkip("PDF/A validator skipped (veraPDF not installed or not on PATH).")
        }

        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("reglet-pdfa-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: path) }
        try Data(try write(.pdfA2b, attachments: nil)).write(to: path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: verapdf)
        process.arguments = ["--format", "text", path.path]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "veraPDF reports deviations.")
    }

    /// Phase 11a: PDF/UA-1 is claimed only on request, needs embedded fonts and warns about gaps.
    func testClaimsPdfUAOnRequest() throws {
        func latin(_ pdf: [UInt8]) -> String { String(decoding: pdf, as: UTF8.self) }
        XCTAssertFalse(latin(try write(.none, attachments: nil)).contains("pdfuaid"), "no PDF/UA claim by default.")

        var warnings: [String] = []
        let ua = try uaDocument(PdfWriteOptions(pdfUA: true), title: "Report", &warnings)
        XCTAssertTrue(latin(ua).contains("<pdfuaid:part>1</pdfuaid:part>"))
        XCTAssertFalse(latin(ua).contains("pdfaExtension"), "without PDF/A no extension schema.")
        XCTAssertEqual(warnings, [], "a titled document without images has no warnings.")

        // With PDF/A the pdfuaid schema must be described (PDF/A-2, 6.6.2.3).
        let both = latin(try uaDocument(PdfWriteOptions(pdfA: .pdfA2b, pdfUA: true), title: "Report", &warnings))
        XCTAssertTrue(both.contains("<pdfaid:part>2</pdfaid:part>"))
        XCTAssertTrue(both.contains("<pdfaSchema:namespaceURI>http://www.aiim.org/pdfua/ns/id/</pdfaSchema:namespaceURI>"))

        _ = try uaDocument(PdfWriteOptions(pdfUA: true), title: nil, &warnings, image: true)
        XCTAssertTrue(warnings.contains { $0.contains("no title") }, "a missing title is reported.")
        XCTAssertTrue(warnings.contains { $0.contains("alternative text") }, "an image without alternative text is reported.")

        // Standard fonts cannot be embedded: the file is written without the claim and says so; PDF/A still refuses them.
        let document = try PortableDocumentBuilder().metadata(title: "Report", language: "en").paragraph("Hallo").build()
        var output: [UInt8] = []
        let standard = try PdfDocumentWriter.write(document, to: &output, options: PdfWriteOptions(pdfUA: true))
        XCTAssertTrue(!latin(output).contains("pdfuaid") && standard.warnings.contains { $0.message.contains("does not claim PDF/UA") }, "standard fonts: no claim, a warning.")
        output = []
        XCTAssertThrowsError(try PdfDocumentWriter.write(document, to: &output, options: PdfWriteOptions(pdfA: .pdfA2b, pdfUA: true)))

        // A metadata edit keeps the claim; copied pages lose the structure tree and with it the claim.
        XCTAssertTrue(latin(try PdfRewriter.rewrite(ua, metadata: DocumentMetadata(title: "New"))).contains("<pdfuaid:part>1</pdfuaid:part>"))
        for copied in [try PdfPageOperations.extract(ua, fromPage: 1, toPage: 1), try PdfPageOperations.merge([ua, ua])] {
            XCTAssertTrue(!latin(copied).contains("pdfuaid:part") && latin(copied).contains("<x:xmpmeta"), "copied pages keep the XMP without the PDF/UA claim.")
        }

        // A compressed XMP (other producers) is decoded to find and drop the claim; plain "<x:xmpmeta" shows it was decoded.
        let compressed = try withCompressedXmp(ua)
        let merged = latin(try PdfPageOperations.merge([compressed]))
        XCTAssertTrue(!merged.contains("pdfuaid:part") && merged.contains("<x:xmpmeta"), "a compressed XMP loses the claim when pages are copied.")
        XCTAssertTrue(latin(try PdfRewriter.rewrite(compressed, metadata: DocumentMetadata(title: "New"))).contains("<pdfuaid:part>1</pdfuaid:part>"), "a rewrite finds the claim in a compressed XMP.")
    }

    // MARK: - Helpers

    private func uaDocument(_ options: PdfWriteOptions, title: String?, _ warnings: inout [String], image: Bool = false) throws -> [UInt8] {
        var builder = PortableDocumentBuilder().metadata(title: title, language: "en").paragraph("Hallo")
        if image {
            builder = try builder.image(Array(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!), mediaType: .png)
        }
        var options = options
        options.fonts = ["": PdfHalloFont.build()]
        var output: [UInt8] = []
        let result = try PdfDocumentWriter.write(try builder.build(), to: &output, options: options)
        warnings = result.warnings.map(\.message)
        return output
    }

    /// The PDF with its XMP replaced, in an incremental update, by a Flate-compressed copy.
    private func withCompressedXmp(_ pdf: [UInt8]) throws -> [UInt8] {
        let text = String(decoding: pdf, as: UTF8.self)
        func first(_ pattern: String, in string: String) -> [String] {
            let expression = try! NSRegularExpression(pattern: pattern)
            let match = expression.matches(in: string, range: NSRange(string.startIndex..., in: string)).last!
            return (0..<match.numberOfRanges).map { String(string[Range(match.range(at: $0), in: string)!]) }
        }
        let header = first(#"(\d+) 0 obj\n<< /Length (\d+) /Type /Metadata /Subtype /XML >>\nstream\n"#, in: text)
        let start = pdf.firstRange(of: Array(header[0].utf8))!.upperBound
        let xmp = Array(pdf[start..<(start + Int(header[2])!)])
        let packed = try PdfStreamCompressor.compress(xmp)
        let size = first(#"/Size (\d+)"#, in: text)[1]
        let root = first(#"/Root (\d+ 0 R)"#, in: text)[1]
        let previous = first(#"startxref\s+(\d+)"#, in: text)[1]
        var output = pdf
        output += Array("\n".utf8)
        let offset = output.count
        output += Array("\(header[1]) 0 obj\n<< /Length \(packed.count) /Type /Metadata /Subtype /XML /Filter /FlateDecode >>\nstream\n".utf8)
        output += packed
        output += Array("\nendstream\nendobj\n".utf8)
        let xref = output.count
        let paddedOffset = String(repeating: "0", count: max(0, 10 - String(offset).count)) + String(offset)
        output += Array("xref\n\(header[1]) 1\n\(paddedOffset) 00000 n \ntrailer\n<< /Size \(size) /Root \(root) /Prev \(previous) >>\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return output
    }

    private func write(_ conformance: PdfAConformance, attachments: [PdfAttachment]?) throws -> [UInt8] {
        let document = try PortableDocumentBuilder().paragraph("Hallo").build()
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(
            document, to: &output,
            options: PdfWriteOptions(
                fonts: ["" : PdfHalloFont.build()], pdfA: conformance, attachments: attachments))
        return output
    }

    /// R02: the trailer document ID is derived stably from the metadata.
    func testDocumentIdIsStable() {
        var metadata = DocumentMetadata(
            title: "Titel", author: "Autor", subject: "Thema", language: "de-DE")
        metadata = DocumentMetadata(
            title: metadata.title, author: metadata.author, subject: metadata.subject,
            language: metadata.language, created: Date(timeIntervalSince1970: 1_700_000_000))

        let first = PdfAWriter.documentId(metadata)
        let second = PdfAWriter.documentId(metadata)
        XCTAssertEqual(first.original, second.original)
        XCTAssertEqual(first.changing, second.changing)
        XCTAssertEqual(first.original.count, 16)
        XCTAssertEqual(first.changing.count, 16)
        XCTAssertNotEqual(first.original, first.changing)

        let changed = PdfAWriter.documentId(
            DocumentMetadata(title: "Anders", author: "Autor", subject: "Thema", language: "de-DE"))
        XCTAssertNotEqual(first.original, changed.original)
    }

    /// The .NET `"O"` round-trip format for the ID seed.
    func testIsoTimestampMatchesDotNetRoundTrip() {
        XCTAssertEqual(
            PdfAWriter.isoTimestamp(Date(timeIntervalSince1970: 1_700_000_000)),
            "2023-11-14T22:13:20.0000000+00:00")
    }

    private func readU32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }

    private func ascii(_ bytes: [UInt8], _ offset: Int, _ count: Int) -> String {
        String(decoding: bytes[offset..<(offset + count)], as: UTF8.self)
    }
}
