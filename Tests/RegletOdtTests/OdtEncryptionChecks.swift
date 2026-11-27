import XCTest
import Foundation
@testable import RegletCore
@testable import RegletOdt

/// ODF package encryption (port of the .NET `OdtEncryptionChecks`).
final class OdtEncryptionChecks: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("RegletPdfTests/Fixtures")

    private func encrypted(signed: Bool = false) throws -> [UInt8] {
        var encryption = try OdtEncryptionOptions(password: "geheim")
        encryption.iterationCount = 1000
        var options = OdtWriteOptions(encryption: encryption)
        if signed {
            let certificate = try X509Certificate(der: [UInt8](Data(contentsOf: Self.fixtures.appendingPathComponent("keys/signer.cer"))))
            let key = try RsaPrivateKey(pem: String(contentsOf: Self.fixtures.appendingPathComponent("keys/signer-pkcs8.pem"), encoding: .utf8))
            options.signature = try OdtSignatureOptions(certificate: certificate, privateKey: key)
        }
        let document = try PortableDocument(DocumentMetadata(title: "E"), Section(blocks: [Paragraph(TextRun(text: "Secret content."))]))
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(document, to: &output, options: options)
        return output
    }

    private func text(_ result: ReadResult) throws -> String {
        let paragraph = try XCTUnwrap(result.document.sections.first?.blocks.first as? Paragraph)
        return paragraph.inlines.compactMap { ($0 as? TextRun)?.text }.joined()
    }

    /// The manifest sets the PBKDF2 cost per entry: sixty entries at the per-entry maximum are rejected before any
    /// key is derived, and the writer accepts no count above it (like .NET 83cb94d).
    func testKeyDerivationCostIsBounded() throws {
        let manifest = OdtNamespaces.manifest
        let entries = (0..<60).map { index in
            "<manifest:file-entry manifest:full-path=\"part\(index).xml\"><manifest:encryption-data>"
                + "<manifest:key-derivation manifest:iteration-count=\"\(OdtEncryption.maxIterations)\" manifest:key-size=\"32\"/>"
                + "</manifest:encryption-data></manifest:file-entry>"
        }.joined()
        let zip = ZipWriter()
        _ = try zip.add("META-INF/manifest.xml", Array(("<manifest:manifest xmlns:manifest=\"\(manifest)\">" + entries + "</manifest:manifest>").utf8))
        XCTAssertThrowsError(try OdtEncryption.tryDecryptPackage(zip.finalize(), password: "pw")) { error in
            XCTAssertTrue("\(error)".contains("in total"), "\(error)")
        }

        var encryption = try OdtEncryptionOptions(password: "pw")
        encryption.iterationCount = OdtEncryption.maxIterations + 1
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: [Paragraph(TextRun(text: "x"))]))
        var output: [UInt8] = []
        XCTAssertThrowsError(try OdtDocumentWriter.write(document, to: &output, options: OdtWriteOptions(encryption: encryption)))
    }

    func testRoundTrip() throws {
        let file = try encrypted()
        // Dump for the cross check with the .NET reader.
        if let dir = ProcessInfo.processInfo.environment["REGLET_SIGNED_DIR"] {
            try Data(file).write(to: URL(fileURLWithPath: dir + "/swift-encrypted.odt"))
        }
        XCTAssertFalse(String(decoding: file, as: UTF8.self).contains("Secret"))
        XCTAssertEqual(try text(OdtDocumentReader.read(file, password: "geheim")), "Secret content.")
    }

    func testRejectsWrongAndMissingPassword() throws {
        let file = try encrypted()
        XCTAssertThrowsError(try OdtDocumentReader.read(file, password: "falsch"))
        XCTAssertThrowsError(try OdtDocumentReader.read(file))
    }

    func testRejectsEmptyPassword() throws {
        XCTAssertThrowsError(try OdtEncryptionOptions(password: ""))
    }

    func testSignedAndEncryptedPackageVerifies() throws {
        let file = try encrypted(signed: true)
        let info = try XCTUnwrap(OdtSignatureReader.read(file).first)
        XCTAssertTrue(info.isValid, "\(info.problems)")
        XCTAssertEqual(try text(OdtDocumentReader.read(file, password: "geheim")), "Secret content.")
    }

    func testReadsFileEncryptedByDotNet() throws {
        let bytes = [UInt8](try Data(contentsOf: Self.fixtures.appendingPathComponent("signatures/encrypted.odt")))
        XCTAssertEqual(try text(OdtDocumentReader.read(bytes, password: "geheim")), "Signed content.")
        XCTAssertThrowsError(try OdtDocumentReader.read(bytes, password: "falsch"))
    }
}
