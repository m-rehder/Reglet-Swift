import XCTest
import Foundation
@testable import RegletCore
@testable import RegletDocx
@testable import RegletCrypto
@testable import RegletXml

/// DOCX signatures (port of the .NET `DocxSignatureChecks`): Swift signs and verifies, and verifies
/// files the .NET library signed (`build/make-signature-fixtures.sh`).
final class DocxSignatureChecks: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("RegletPdfTests/Fixtures")

    private func bytes(_ path: String) throws -> [UInt8] { [UInt8](try Data(contentsOf: Self.fixtures.appendingPathComponent(path))) }
    private func certificate(_ name: String = "keys/signer") throws -> X509Certificate { try X509Certificate(der: bytes(name + ".cer")) }
    private func key() throws -> RsaPrivateKey {
        try RsaPrivateKey(pem: String(contentsOf: Self.fixtures.appendingPathComponent("keys/signer-pkcs8.pem"), encoding: .utf8))
    }

    private func document() throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(title: "Signed"), Section(blocks: [Paragraph(TextRun(text: "Signed content."))]))
    }

    private func signed(_ configure: (inout DocxSignatureOptions) -> Void = { _ in }) throws -> [UInt8] {
        var signature = try DocxSignatureOptions(certificate: certificate(), privateKey: key())
        configure(&signature)
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(document(), to: &output, options: DocxWriteOptions(signature: signature))
        return output
    }

    func testSignsAndVerifies() throws {
        let package = try signed()
        // Dump for the cross check with the .NET reader.
        if let dir = ProcessInfo.processInfo.environment["REGLET_SIGNED_DIR"] {
            try Data(package).write(to: URL(fileURLWithPath: dir + "/swift.docx"))
        }
        let info = try XCTUnwrap(DocxSignatureReader.read(package, options: DocxSignatureReadOptions(trustedRoots: [certificate()])).first)
        XCTAssertTrue(info.isValid, "\(info.problems)")
        XCTAssertEqual(info.subject, try certificate().subject)
        XCTAssertTrue(info.signedParts.contains("word/document.xml"), "\(info.signedParts)")
        XCTAssertEqual(info.isTrusted, true, "\(info.chainProblems)")
        // The package is still a readable document.
        XCTAssertTrue(try DocxDocumentReader.read(package).document.sections.first?.blocks.isEmpty == false)
    }

    /// The signature is added before the package is encrypted; the reader decrypts with the password itself, and without
    /// it an encrypted package is refused, not read as damaged (.NET 2198646).
    func testCombinesWithEncryption() throws {
        var encryption = try DocxEncryptionOptions(password: "Secret123")
        encryption.spinCount = 100
        var encrypted: [UInt8] = []
        _ = try DocxDocumentWriter.write(document(), to: &encrypted, options: DocxWriteOptions(
            signature: try DocxSignatureOptions(certificate: certificate(), privateKey: key()), encryption: encryption))
        let decrypted = try DocxAgileEncryption.decrypt(encrypted, password: "Secret123")
        XCTAssertEqual(try DocxSignatureReader.read(decrypted).first?.isValid, true)
        let withPassword = try XCTUnwrap(DocxSignatureReader.read(encrypted, options: DocxSignatureReadOptions(password: "Secret123")).first)
        XCTAssertTrue(withPassword.isValid, "\(withPassword.problems)")
        XCTAssertThrowsError(try DocxSignatureReader.read(encrypted)) { error in
            XCTAssertEqual("\(error)", "\(RegletError.validation("The DOCX is encrypted; a password is required."))")
        }
    }

    /// A carried certificate in KeyInfo that is not Base64 is left out instead of failing the read (.NET 72109f6).
    func testIgnoresAnUnreadableCarriedCertificate() throws {
        let package = try signed()
        let zip = try ZipReader(package)
        let writer = ZipWriter()
        var inserted = false
        for entry in zip.allEntries {
            var data = try zip.read(entry)
            if entry.name == "_xmlsignatures/sig1.xml" {
                var text = String(decoding: data, as: UTF8.self)
                if let end = text.range(of: "</X509Certificate>") {
                    text.insert(contentsOf: "<X509Certificate>not Base64!</X509Certificate>", at: end.upperBound)
                    inserted = true
                }
                data = Array(text.utf8)
            }
            try writer.add(entry.name, data)
        }
        XCTAssertTrue(inserted, "test setup: the signature carries a certificate")
        let info = try XCTUnwrap(DocxSignatureReader.read(writer.finalize(), options: DocxSignatureReadOptions(trustedRoots: [certificate()])).first)
        XCTAssertEqual(info.isTrusted, true, "\(info.chainProblems)")
    }

    func testDetectsChangedPart() throws {
        let package = try signed()
        let zip = try ZipReader(package)
        let writer = ZipWriter()
        for entry in zip.allEntries {
            var data = try zip.read(entry)
            if entry.name == "word/document.xml" {
                data = Array(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "Signed content.", with: "Changed content.").utf8)
            }
            try writer.add(entry.name, data)
        }
        let info = try XCTUnwrap(DocxSignatureReader.read(writer.finalize()).first)
        XCTAssertFalse(info.isValid)
        XCTAssertTrue(info.problems.contains { $0.contains("word/document.xml") && $0.contains("digest") }, "\(info.problems)")
    }

    /// An OPC signature as Word writes it: SignedInfo references the package object, whose manifest names the part
    /// digests. Only the object was checked, so a changed document.xml still read as valid (like .NET 36b6782).
    func testDoesNotTrustAnUncheckedManifest() throws {
        let plain: [UInt8] = try {
            var output: [UInt8] = []
            _ = try DocxDocumentWriter.write(document(), to: &output)
            return output
        }()
        let documentXml = try XCTUnwrap(try ZipReader(plain).read("word/document.xml"))
        let ds = "http://www.w3.org/2000/09/xmldsig#"
        func signatureXml(objectDigest: String, value: String) -> String {
            "<Signature xmlns=\"\(ds)\" Id=\"idPackageSignature\"><SignedInfo>"
                + "<CanonicalizationMethod Algorithm=\"http://www.w3.org/TR/2001/REC-xml-c14n-20010315\"/>"
                + "<SignatureMethod Algorithm=\"http://www.w3.org/2001/04/xmldsig-more#rsa-sha256\"/>"
                + "<Reference URI=\"#idPackageObject\" Type=\"http://www.w3.org/2000/09/xmldsig#Object\">"
                + "<DigestMethod Algorithm=\"http://www.w3.org/2001/04/xmlenc#sha256\"/><DigestValue>\(objectDigest)</DigestValue></Reference>"
                + "</SignedInfo><SignatureValue>\(value)</SignatureValue>"
                + "<KeyInfo><X509Data><X509Certificate>\(Data(try! certificate().der).base64EncodedString())</X509Certificate></X509Data></KeyInfo>"
                + "<Object Id=\"idPackageObject\"><Manifest><Reference URI=\"/word/document.xml?ContentType=application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\">"
                + "<DigestMethod Algorithm=\"http://www.w3.org/2001/04/xmlenc#sha256\"/><DigestValue>\(XmlDsig.digest(documentXml))</DigestValue></Reference></Manifest></Object>"
                + "</Signature>"
        }
        let draft = try XmlPullParser.parse(Array(signatureXml(objectDigest: "", value: "").utf8))
        let objectDigest = XmlDsig.digest(XmlCanonicalizer.canonicalize(try XCTUnwrap(draft.firstElement(ds, "Object"))))
        let withDigest = try XmlPullParser.parse(Array(signatureXml(objectDigest: objectDigest, value: "").utf8))
        let value = try key().signPkcs1(XmlCanonicalizer.canonicalize(try XCTUnwrap(withDigest.firstElement(ds, "SignedInfo"))), hash: .sha256)

        let zip = try ZipReader(plain)
        let writer = ZipWriter()
        for entry in zip.allEntries {
            var data = try zip.read(entry)
            if entry.name == "word/document.xml" {
                data = Array(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "Signed content.", with: "Changed content.").utf8)
            }
            try writer.add(entry.name, data)
        }
        try writer.add("_xmlsignatures/sig1.xml", Array(signatureXml(objectDigest: objectDigest, value: Data(value).base64EncodedString()).utf8))
        let info = try XCTUnwrap(DocxSignatureReader.read(writer.finalize()).first)
        XCTAssertFalse(info.isValid, "\(info.problems)")
        XCTAssertTrue(info.problems.contains { $0.contains("manifest") }, "\(info.problems)")
    }

    func testSecondSignatureKeepsFirstValid() throws {
        // A package that already carries a signature gets a second one next to it.
        let first = try signed()
        var again = try DocxSignatureOptions(certificate: certificate(), privateKey: key())
        again.parts = ["/word/document.xml"]
        let both = try DocxSignatureWriter.sign(first, again)
        let all = try DocxSignatureReader.read(both)
        XCTAssertEqual(all.count, 2)
        XCTAssertTrue(all.allSatisfy(\.isValid), "\(all.map(\.problems))")
        XCTAssertEqual(all.map(\.signedParts.count).sorted().first, 1)
    }

    func testRefusesUnknownPartAndWrongKey() throws {
        XCTAssertThrowsError(try signed { $0.parts = ["/word/missing.xml"] })
        XCTAssertThrowsError(try DocxSignatureOptions(certificate: certificate("signatures/rsa"), privateKey: key()))
    }

    func testVerifiesFilesSignedByDotNet() throws {
        let direct = try XCTUnwrap(DocxSignatureReader.read(bytes("signatures/signed.docx"),
            options: DocxSignatureReadOptions(trustedRoots: [certificate("signatures/rsa")])).first)
        XCTAssertTrue(direct.isValid, "\(direct.problems)")
        XCTAssertEqual(direct.isTrusted, true, "\(direct.chainProblems)")

        let chain = try XCTUnwrap(DocxSignatureReader.read(bytes("signatures/signed-chain.docx"),
            options: DocxSignatureReadOptions(trustedRoots: [certificate("signatures/chain-root")])).first)
        XCTAssertTrue(chain.isValid, "\(chain.problems)")
        XCTAssertEqual(chain.isTrusted, true, "\(chain.chainProblems)")
        let wrongRoot = try XCTUnwrap(DocxSignatureReader.read(bytes("signatures/signed-chain.docx"),
            options: DocxSignatureReadOptions(trustedRoots: [certificate("signatures/rsa")])).first)
        XCTAssertEqual(wrongRoot.isTrusted, false)
    }
}
