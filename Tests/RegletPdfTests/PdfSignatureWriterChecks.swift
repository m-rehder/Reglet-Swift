import XCTest
import Foundation
@testable import RegletCore
@testable import RegletCrypto
@testable import RegletPdf

/// Writing signed PDFs (port of the .NET `PdfSignatureChecks`): the Swift writer signs, the Swift reader
/// verifies; `build/cross-parity.sh`-style checks against .NET and OpenSSL were done by hand.
final class PdfSignatureWriterChecks: XCTestCase {
    private static let keys = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("Fixtures/keys")

    private func certificate() throws -> X509Certificate {
        try X509Certificate(der: [UInt8](Data(contentsOf: Self.keys.appendingPathComponent("signer.cer"))))
    }

    private func key(_ name: String = "signer-pkcs8.pem") throws -> RsaPrivateKey {
        try RsaPrivateKey(pem: String(contentsOf: Self.keys.appendingPathComponent(name), encoding: .utf8))
    }

    private func document() throws -> PortableDocument {
        try PortableDocument(
            DocumentMetadata(title: "Signed"),
            Section(blocks: [Paragraph(TextRun(text: "The content of the signed document."))]))
    }

    private func sign(
        pades: Bool = false, timestamp: PdfTimestampOptions? = nil, configure: (inout PdfSignatureOptions) -> Void = { _ in }
    ) throws -> [UInt8] {
        var signature = try PdfSignatureOptions(certificate: certificate(), privateKey: key())
        signature.name = "Tester"
        signature.reason = "Automated test"
        signature.pades = pades
        signature.timestamp = timestamp
        configure(&signature)
        var output: [UInt8] = []
        var options = PdfWriteOptions()
        options.signature = signature
        _ = try PdfDocumentWriter.write(document(), to: &output, options: options)
        return output
    }

    func testSignsAndTheReaderVerifies() throws {
        let data = try sign()
        if let path = ProcessInfo.processInfo.environment["REGLET_SIGNED_PDF"] { try Data(data).write(to: URL(fileURLWithPath: path)) }
        let info = try XCTUnwrap(PdfSignatureReader.read(data, options: PdfSignatureReadOptions(trustedRoots: [certificate()])).first)
        XCTAssertTrue(info.isValid, "\(info.problems)")
        XCTAssertEqual(info.subFilter, "adbe.pkcs7.detached")
        XCTAssertEqual(info.subject, "O=PortableDocs Tests, CN=Swift Signer")
        XCTAssertEqual(info.signerName, "Tester")
        XCTAssertEqual(info.reason, "Automated test")
        XCTAssertTrue(info.coversWholeFile)
        XCTAssertEqual(info.isTrusted, true, "\(info.chainProblems)")
        XCTAssertLessThan(abs(try XCTUnwrap(info.signingTime).timeIntervalSinceNow), 300)
        // The file is still a readable PDF with the text.
        XCTAssertTrue(try PdfDocumentReader.readPageTexts(data).joined().contains("signed document"))
    }

    func testPkcs1KeyAndPades() throws {
        var signature = try PdfSignatureOptions(certificate: certificate(), privateKey: key("signer-pkcs1.pem"))
        signature.pades = true
        var output: [UInt8] = []
        var options = PdfWriteOptions()
        options.signature = signature
        _ = try PdfDocumentWriter.write(document(), to: &output, options: options)
        let info = try XCTUnwrap(PdfSignatureReader.read(output).first)
        XCTAssertTrue(info.isValid, "\(info.problems)")
        XCTAssertEqual(info.subFilter, "ETSI.CAdES.detached")
        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("/DSS"))
    }

    func testTamperedFileIsDetected() throws {
        var data = try sign()
        let needle = Array("Signed".utf8)
        let index = try XCTUnwrap((0...(data.count - needle.count)).first { Array(data[$0..<$0 + needle.count]) == needle })
        data[index] = UInt8(ascii: "X")
        XCTAssertFalse(try XCTUnwrap(PdfSignatureReader.read(data).first).isValid)
    }

    /// A time-stamp authority: signs the requested imprint with the test key.
    private func authority(imprintOverride: [UInt8]? = nil) throws -> PdfTimestampOptions {
        let certificate = try certificate(), key = try key()
        return PdfTimestampOptions(responder: { request in
            let elements = try DerNode.parse(request).children()
            let imprint = imprintOverride.map {
                DerWriter.sequence([DerWriter.sequence([DerWriter.oid("2.16.840.1.101.3.4.2.1"), DerWriter.null]), DerWriter.octetString($0)])
            } ?? elements[1].raw
            let info = DerWriter.sequence([
                DerWriter.integer(1), DerWriter.oid("1.2.3.4.1"), imprint, DerWriter.integer(42),
                DerWriter.generalizedTime(Date()),
            ])
            let attributes = DerWriter.setOf([
                DerWriter.sequence([DerWriter.oid("1.2.840.113549.1.9.3"), DerWriter.setOf([DerWriter.oid("1.2.840.113549.1.9.16.1.4")])]),
                DerWriter.sequence([DerWriter.oid("1.2.840.113549.1.9.4"), DerWriter.setOf([DerWriter.octetString(SHA256.hash(info))])]),
            ])
            let signerInfo = DerWriter.sequence([
                DerWriter.integer(1),
                DerWriter.sequence([certificate.issuerRaw, DerWriter.unsignedInteger(certificate.serialNumber)]),
                DerWriter.sequence([DerWriter.oid("2.16.840.1.101.3.4.2.1"), DerWriter.null]),
                DerWriter.context(0, constructed: true, DerWriter.contentOf(attributes)),
                DerWriter.sequence([DerWriter.oid("1.2.840.113549.1.1.1"), DerWriter.null]),
                DerWriter.octetString(try key.signPkcs1(attributes, hash: .sha256)),
            ])
            let signedData = DerWriter.sequence([
                DerWriter.integer(3),
                DerWriter.setOf([DerWriter.sequence([DerWriter.oid("2.16.840.1.101.3.4.2.1"), DerWriter.null])]),
                DerWriter.sequence([DerWriter.oid("1.2.840.113549.1.9.16.1.4"),
                                    DerWriter.context(0, constructed: true, DerWriter.octetString(info))]),
                DerWriter.context(0, constructed: true, certificate.der),
                DerWriter.setOf([signerInfo]),
            ])
            let token = DerWriter.sequence([
                DerWriter.oid("1.2.840.113549.1.7.2"), DerWriter.context(0, constructed: true, signedData)])
            return DerWriter.sequence([DerWriter.sequence([DerWriter.integer(0)]), token])
        })
    }

    func testEmbedsTimestampToken() throws {
        let info = try XCTUnwrap(PdfSignatureReader.read(sign(pades: true, timestamp: authority())).first)
        XCTAssertTrue(info.isValid, "\(info.problems)")
        XCTAssertLessThan(abs(try XCTUnwrap(info.timestampTime).timeIntervalSinceNow), 300)
    }

    func testRejectsWrongTimestampImprint() throws {
        let info = try XCTUnwrap(PdfSignatureReader.read(sign(pades: true, timestamp: authority(imprintOverride: SHA256.hash([1, 2, 3])))).first)
        XCTAssertFalse(info.isValid)
        XCTAssertTrue(info.problems.contains { $0.contains("imprint") }, "\(info.problems)")
    }

    func testRefusesInvalidSetups() throws {
        // A key that does not belong to the certificate.
        XCTAssertThrowsError(try PdfSignatureOptions(
            certificate: X509Certificate(der: [UInt8](Data(contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().appendingPathComponent("Fixtures/signatures/rsa.cer")))),
            privateKey: key()))
        // The signature does not fit the reserved space.
        XCTAssertThrowsError(try sign { $0.reservedSize = 100 })
        // A signed document cannot be encrypted.
        var options = PdfWriteOptions()
        options.signature = try PdfSignatureOptions(certificate: certificate(), privateKey: key())
        options.encryption = PdfEncryptionOptions(userPassword: "a", ownerPassword: "b")
        var output: [UInt8] = []
        XCTAssertThrowsError(try PdfDocumentWriter.write(document(), to: &output, options: options))
    }

    func testSignedOutputWithLayoutPasses() throws {
        // A table of contents makes the builder lay out more than once; only the final pass signs.
        var signature = try PdfSignatureOptions(certificate: certificate(), privateKey: key())
        signature.name = "Passes"
        let document = try PortableDocument(
            DocumentMetadata(title: "TOC"),
            Section(blocks: [TableOfContents(), Heading(.level1, inlines: [TextRun(text: "One")]),
                             Paragraph(TextRun(text: "Page "))]))
        var options = PdfWriteOptions()
        options.signature = signature
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &output, options: options)
        let all = try PdfSignatureReader.read(output)
        XCTAssertEqual(all.count, 1)
        XCTAssertTrue(all[0].isValid, "\(all[0].problems)")
    }

    func testWritesLongTermValidationMaterial() throws {
        let material = try PdfValidationData(certificates: [certificate()], ocspResponses: [[1, 2, 3]], crls: [[4, 5]])
        let data = try sign(pades: true) { $0.longTermValidation = material }
        let info = try XCTUnwrap(PdfSignatureReader.read(data).first)
        XCTAssertTrue(info.isValid, "\(info.problems)")
        XCTAssertFalse(info.coversWholeFile, "the validation material is a later revision")
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("/VRI") && text.contains("/OCSPs") && text.contains("/CRLs"))
        // The long-term material needs the PAdES baseline.
        XCTAssertThrowsError(try sign(pades: false) { $0.longTermValidation = material })
    }

    /// The copies break the signature: it is left out (with the DSS), not kept for viewers to report as tampered with
    /// (.NET ceba156).
    func testCopiesLeaveOutBrokenSignatures() throws {
        let material = try PdfValidationData(certificates: [certificate()], ocspResponses: [[1, 2, 3]], crls: [[4, 5]])
        let data = try sign(pades: true) { $0.longTermValidation = material }
        let copies = [
            ("extracted", try PdfPageOperations.extract(data, fromPage: 1, toPage: 1)),
            ("merged", try PdfPageOperations.merge([data, data])),
            ("rewritten", try PdfRewriter.rewrite(data)),
        ]
        for (label, copy) in copies {
            XCTAssertTrue(try PdfSignatureReader.read(copy).isEmpty, "no broken signature is left in the \(label) file")
            XCTAssertFalse(String(decoding: copy, as: UTF8.self).contains("/DSS"), "the \(label) file has no DSS")
            XCTAssertTrue(try PdfDocumentReader.readPageTexts(copy).joined().contains("signed document"), "the \(label) file is readable")
        }
    }

    func testAddsDocumentTimestamp() throws {
        let signed = try sign(pades: true)
        let stamped = try PdfDocumentTimestamp.add(to: signed, timestamp: authority())
        let all = try PdfSignatureReader.read(stamped)
        XCTAssertEqual(all.count, 2)
        let original = try XCTUnwrap(all.first { !$0.isDocumentTimestamp })
        let stamp = try XCTUnwrap(all.first { $0.isDocumentTimestamp })
        XCTAssertTrue(original.isValid, "\(original.problems)")
        XCTAssertFalse(original.coversWholeFile)
        XCTAssertTrue(stamp.isValid, "\(stamp.problems)")
        XCTAssertTrue(stamp.coversWholeFile)
        XCTAssertNotNil(stamp.timestampTime)
        XCTAssertTrue(try PdfDocumentReader.readPageTexts(stamped).joined().contains("signed document"))
        // A second timestamp gets the next field name.
        let twice = try PdfDocumentTimestamp.add(to: stamped, timestamp: authority())
        XCTAssertEqual(try PdfSignatureReader.read(twice).filter(\.isDocumentTimestamp).count, 2)
        XCTAssertTrue(try PdfSignatureReader.read(twice).allSatisfy(\.isValid))

        var tampered = stamped
        let needle = Array("Signed".utf8)
        let index = try XCTUnwrap((0...(tampered.count - needle.count)).first { Array(tampered[$0..<$0 + needle.count]) == needle })
        tampered[index] = UInt8(ascii: "X")
        XCTAssertFalse(try XCTUnwrap(PdfSignatureReader.read(tampered).first { $0.isDocumentTimestamp }).isValid)
        XCTAssertThrowsError(try PdfDocumentTimestamp.add(to: signed, timestamp: PdfTimestampOptions()))
    }
}
