import XCTest
import Foundation
@testable import RegletCore
@testable import RegletDocx

/// Agile encryption of DOCX (port of the .NET `DocxEncryptionChecks`).
final class DocxEncryptionChecks: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("RegletPdfTests/Fixtures/signatures")

    private func encrypted(text: String = "Secret content.", spin: Int = 1000) throws -> [UInt8] {
        var options = try DocxEncryptionOptions(password: "geheim")
        options.spinCount = spin
        let document = try PortableDocument(DocumentMetadata(title: "E"), Section(blocks: [Paragraph(TextRun(text: text))]))
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &output, options: DocxWriteOptions(encryption: options))
        return output
    }

    /// The writer accepts no spin count above the MS-OFFCRYPTO limit, which the reader enforces (like .NET 83cb94d).
    func testSpinCountIsBounded() {
        XCTAssertThrowsError(try encrypted(spin: 10_000_001))
    }

    /// The directory's own FAT entry points back to the directory sector: the chain loops and is rejected instead of
    /// collecting gigabytes (like .NET 7a26672).
    func testLoopingSectorChainIsRejected() throws {
        var file = try encrypted()
        func read32(_ offset: Int) -> Int { Int(file[offset]) | Int(file[offset + 1]) << 8 | Int(file[offset + 2]) << 16 | Int(file[offset + 3]) << 24 }
        let directory = read32(48)
        let firstFat = read32(76)
        let entry = 512 + firstFat * 512 + directory * 4
        file[entry] = UInt8(directory & 0xFF); file[entry + 1] = UInt8((directory >> 8) & 0xFF)
        file[entry + 2] = UInt8((directory >> 16) & 0xFF); file[entry + 3] = UInt8(directory >> 24)
        XCTAssertThrowsError(try CompoundFile.read(file, "EncryptedPackage")) { error in
            XCTAssertTrue("\(error)".contains("loops"), "\(error)")
        }
    }

    func testRoundTrip() throws {
        let file = try encrypted()
        // Dump for the cross check with the .NET reader.
        if let dir = ProcessInfo.processInfo.environment["REGLET_SIGNED_DIR"] {
            try Data(file).write(to: URL(fileURLWithPath: dir + "/swift-encrypted.docx"))
        }
        XCTAssertTrue(CompoundFile.isCompoundFile(file))
        XCTAssertFalse(String(decoding: file, as: UTF8.self).contains("Secret content."))
        let read = try DocxDocumentReader.read(file, password: "geheim")
        let paragraph = try XCTUnwrap(read.document.sections.first?.blocks.first as? Paragraph)
        XCTAssertEqual(paragraph.inlines.compactMap { ($0 as? TextRun)?.text }.joined(), "Secret content.")
    }

    func testLargePackageUsesSeveralSegments() throws {
        let file = try encrypted(text: String(repeating: "Lorem ipsum dolor sit amet. ", count: 4000))
        let read = try DocxDocumentReader.read(file, password: "geheim")
        let paragraph = try XCTUnwrap(read.document.sections.first?.blocks.first as? Paragraph)
        XCTAssertEqual(paragraph.inlines.compactMap { ($0 as? TextRun)?.text }.joined().count, 28 * 4000)
    }

    func testRejectsWrongPasswordMissingPasswordAndTampering() throws {
        let file = try encrypted()
        XCTAssertThrowsError(try DocxDocumentReader.read(file, password: "falsch"))
        XCTAssertThrowsError(try DocxDocumentReader.read(file))
        var tampered = file
        tampered[tampered.count / 2 + 1] ^= 0x01
        // A bit flip lands in the encrypted package or in the directory; either way the read fails.
        XCTAssertThrowsError(try DocxDocumentReader.read(tampered, password: "geheim"))
    }

    func testCompoundFileRoundTripsSmallAndLargeStreams() throws {
        let streams: [(name: String, data: [UInt8])] = [
            ("small", Array(repeating: 7, count: 100)), ("empty", []), ("large", (0..<20_000).map { UInt8($0 % 251) }),
        ]
        let file = try CompoundFile.write(streams)
        for stream in streams { XCTAssertEqual(try CompoundFile.read(file, stream.name), stream.data, stream.name) }
        XCTAssertNil(try CompoundFile.read(file, "missing"))
    }

    func testReadsFileEncryptedByDotNet() throws {
        let bytes = [UInt8](try Data(contentsOf: Self.fixtures.appendingPathComponent("encrypted.docx")))
        let read = try DocxDocumentReader.read(bytes, password: "geheim")
        XCTAssertEqual(read.document.metadata.title, "Signed")
        XCTAssertThrowsError(try DocxDocumentReader.read(bytes, password: "falsch"))
    }
}
