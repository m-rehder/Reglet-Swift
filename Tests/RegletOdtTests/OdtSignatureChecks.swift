import XCTest
import Foundation
@testable import RegletCore
@testable import RegletOdt

/// ODT signatures (port of the .NET `OdtSignatureChecks`).
final class OdtSignatureChecks: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("RegletPdfTests/Fixtures")

    private func bytes(_ path: String) throws -> [UInt8] { [UInt8](try Data(contentsOf: Self.fixtures.appendingPathComponent(path))) }
    private func certificate() throws -> X509Certificate { try X509Certificate(der: bytes("keys/signer.cer")) }
    private func key() throws -> RsaPrivateKey {
        try RsaPrivateKey(pem: String(contentsOf: Self.fixtures.appendingPathComponent("keys/signer-pkcs8.pem"), encoding: .utf8))
    }

    private func signed() throws -> [UInt8] {
        let document = try PortableDocument(DocumentMetadata(title: "Signed"), Section(blocks: [Paragraph(TextRun(text: "Signed content."))]))
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(
            document, to: &output,
            options: OdtWriteOptions(signature: OdtSignatureOptions(certificate: certificate(), privateKey: key())))
        return output
    }

    func testSignsAndVerifies() throws {
        let package = try signed()
        // Dump for the cross check with the .NET reader.
        if let dir = ProcessInfo.processInfo.environment["REGLET_SIGNED_DIR"] {
            try Data(package).write(to: URL(fileURLWithPath: dir + "/swift.odt"))
        }
        let info = try XCTUnwrap(OdtSignatureReader.read(package).first)
        XCTAssertTrue(info.isValid, "\(info.problems)")
        XCTAssertEqual(info.subject, try certificate().subject)
        XCTAssertTrue(info.signedParts.contains("content.xml") && info.signedParts.contains("mimetype"), "\(info.signedParts)")
        XCTAssertTrue(try OdtDocumentReader.read(package).document.sections.first?.blocks.isEmpty == false)
        XCTAssertTrue(try OdtSignatureReader.read(OdtDocumentWriterFixture.unsigned()).isEmpty)

        // LibreOffice verifies the signature element rebuilt without the declarations of the root: a prefix declared there
        // (dsig:version) changed the canonical SignedInfo, and LibreOffice reported the signature as invalid (.NET fca217b).
        let file = String(decoding: try XCTUnwrap(try ZipReader(package).read("META-INF/documentsignatures.xml")), as: UTF8.self)
        let rootTag = try XCTUnwrap(file.range(of: "<document-signatures[^>]*>", options: .regularExpression).map { String(file[$0]) })
        XCTAssertEqual(rootTag, "<document-signatures xmlns=\"urn:oasis:names:tc:opendocument:xmlns:digitalsignature:1.0\">")
    }

    func testDetectsChangedPart() throws {
        let zip = try ZipReader(signed())
        let writer = ZipWriter()
        for entry in zip.allEntries {
            var data = try zip.read(entry)
            if entry.name == "content.xml" {
                data = Array(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "content.", with: "kontent.").utf8)
            }
            try writer.add(entry.name, data)
        }
        let info = try XCTUnwrap(OdtSignatureReader.read(writer.finalize()).first)
        XCTAssertFalse(info.isValid)
        XCTAssertTrue(info.problems.contains { $0.contains("content.xml") }, "\(info.problems)")
    }

    func testSecondSignatureKeepsFirstValid() throws {
        // Signing a signed package adds a signature; the first one covers the other parts and stays valid.
        let twice = try OdtSignatureWriter.sign(signed(), OdtSignatureOptions(certificate: certificate(), privateKey: key()))
        let all = try OdtSignatureReader.read(twice)
        XCTAssertEqual(all.count, 2)
        XCTAssertTrue(all.allSatisfy(\.isValid), "\(all.map(\.problems))")
    }

    func testVerifiesFileSignedByDotNet() throws {
        let info = try XCTUnwrap(OdtSignatureReader.read(bytes("signatures/signed.odt")).first)
        XCTAssertTrue(info.isValid, "\(info.problems)")
        XCTAssertTrue(info.signedParts.contains("content.xml"))
    }
}

enum OdtDocumentWriterFixture {
    static func unsigned() throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(
            PortableDocument(DocumentMetadata(), Section(blocks: [Paragraph(TextRun(text: "x"))])), to: &output)
        return output
    }
}
