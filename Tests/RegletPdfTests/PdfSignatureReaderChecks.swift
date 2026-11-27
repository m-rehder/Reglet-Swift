import XCTest
import Foundation
import RegletCore
import RegletPdf

/// Reading and verifying PDF signatures (port of the .NET `PdfSignatureReaderChecks`). The files in
/// `Fixtures/signatures` come from `build/make-signature-fixtures.sh`: the .NET library signs, here the
/// Swift reader verifies, with RSA (PKCS#1, PSS), ECDSA (P-256/384/521), a chain, a B-T token and a
/// document timestamp.
final class PdfSignatureReaderChecks: XCTestCase {
    private static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("Fixtures/signatures")

    private func bytes(_ name: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: Self.folder.appendingPathComponent(name)))
    }

    private func certificate(_ name: String) throws -> X509Certificate {
        try X509Certificate(der: bytes(name + ".cer"))
    }

    private func single(_ name: String, _ options: PdfSignatureReadOptions = .default) throws -> PdfSignatureInfo {
        let all = try PdfSignatureReader.read(bytes(name + ".pdf"), options: options)
        XCTAssertEqual(all.count, 1, name)
        return try XCTUnwrap(all.first)
    }

    private func index(of text: String, in data: [UInt8]) throws -> Int {
        let needle = Array(text.utf8)
        return try XCTUnwrap((0...(data.count - needle.count)).first { Array(data[$0..<$0 + needle.count]) == needle })
    }

    func testReadsValidRsaSignature() throws {
        let info = try single("rsa")
        XCTAssertTrue(info.isValid, "\(info.problems)")
        XCTAssertFalse(info.isDocumentTimestamp)
        XCTAssertEqual(info.subject, try certificate("rsa").subject)
        XCTAssertEqual(info.subject, "CN=Swift RSA")
        XCTAssertTrue(info.coversWholeFile)
        XCTAssertEqual(info.signerName, "Tester")
        XCTAssertEqual(info.reason, "Automated test")
        XCTAssertNotNil(info.signingTime)
        XCTAssertNil(info.isTrusted, "without trusted roots the trust stays open")
        XCTAssertEqual(info.fieldName?.isEmpty, false)
    }

    func testReadsPadesAndOtherKeyTypes() throws {
        XCTAssertEqual(try single("rsa-pades").subFilter, "ETSI.CAdES.detached")
        for name in ["rsa-pades", "rsa3072", "rsa-pss", "p256", "p384", "p521"] {
            let info = try single(name)
            XCTAssertTrue(info.isValid, "\(name): \(info.problems)")
        }
    }

    func testReportsUnsignedPdfAsEmpty() throws {
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(
            PortableDocument(DocumentMetadata(), Section(blocks: [Paragraph(TextRun(text: "x"))])), to: &output)
        XCTAssertTrue(try PdfSignatureReader.read(output).isEmpty)
    }

    func testDetectsChangedContent() throws {
        for name in ["rsa", "p256", "rsa-pss"] {
            var data = try bytes(name + ".pdf")
            data[try index(of: "Signed", in: data)] = UInt8(ascii: "X")
            let info = try XCTUnwrap(try PdfSignatureReader.read(data).first)
            XCTAssertFalse(info.isValid, name)
            XCTAssertTrue(info.problems.contains { $0.contains("changed") }, "\(name): \(info.problems)")
        }
    }

    func testDetectsChangedSignatureValue() throws {
        for name in ["rsa", "p256", "p521", "rsa-pss"] {
            var data = try bytes(name + ".pdf")
            let start = try index(of: "/Contents <", in: data) + "/Contents <".count
            var last = try XCTUnwrap(data[start...].firstIndex(of: UInt8(ascii: ">"))) - 1
            while data[last] == UInt8(ascii: "0") { last -= 1 }
            data[last] = data[last] == UInt8(ascii: "1") ? UInt8(ascii: "2") : UInt8(ascii: "1")
            XCTAssertFalse(try XCTUnwrap(try PdfSignatureReader.read(data).first).isValid, name)
        }
    }

    func testJudgesTrustOnlyWithRoots() throws {
        let trusted = try single("rsa", PdfSignatureReadOptions(trustedRoots: [certificate("rsa")]))
        XCTAssertEqual(trusted.isTrusted, true, "\(trusted.chainProblems)")
        let untrusted = try single("rsa", PdfSignatureReadOptions(trustedRoots: [certificate("p256")]))
        XCTAssertEqual(untrusted.isTrusted, false)
        XCTAssertTrue(untrusted.isValid, "the signature itself stays valid")
        XCTAssertTrue(untrusted.chainProblems.contains { $0.hasPrefix("UntrustedRoot") }, "\(untrusted.chainProblems)")
    }

    func testBuildsChainThroughEmbeddedIntermediate() throws {
        let root = try certificate("chain-root")
        let good = try single("chain", PdfSignatureReadOptions(trustedRoots: [root]))
        XCTAssertEqual(good.isTrusted, true, "\(good.chainProblems)")
        XCTAssertEqual(good.subject, "CN=Swift Chain Leaf")
        let other = try single("chain", PdfSignatureReadOptions(trustedRoots: [certificate("rsa")]))
        XCTAssertEqual(other.isTrusted, false)
        XCTAssertTrue(other.isValid)
    }

    func testRejectsExpiredCertificate() throws {
        let info = try single("expired", PdfSignatureReadOptions(trustedRoots: [certificate("expired")]))
        XCTAssertTrue(info.isValid)
        XCTAssertEqual(info.isTrusted, false)
        XCTAssertTrue(info.chainProblems.contains { $0.hasPrefix("NotTimeValid") }, "\(info.chainProblems)")
    }

    func testChecksTimestampOfBaselineT() throws {
        let info = try single("bt")
        XCTAssertTrue(info.isValid, "\(info.problems)")
        let time = try XCTUnwrap(info.timestampTime)
        XCTAssertLessThan(abs(time.timeIntervalSinceNow), 3 * 365 * 86_400)
        let trusted = try single("bt", PdfSignatureReadOptions(trustedRoots: [certificate("rsa")]))
        XCTAssertEqual(trusted.isTrusted, true, "\(trusted.chainProblems)")
    }

    /// An expired signer and a self-made authority claiming a time when the certificate was still valid: that time used
    /// to decide the chain check, so the expired certificate counted as trusted (like .NET 9b0448f).
    func testTrustsATimestampOnlyFromATrustedAuthority() throws {
        let foreign = try single("bt-lapsed", PdfSignatureReadOptions(trustedRoots: [certificate("lapsed")]))
        XCTAssertTrue(foreign.isValid, "\(foreign.problems)")
        XCTAssertEqual(foreign.isTrusted, false, "\(foreign.chainProblems)")
        XCTAssertTrue(foreign.chainProblems.contains { $0.contains("time-stamp authority") }, "\(foreign.chainProblems)")

        let trusted = try single("bt-lapsed", PdfSignatureReadOptions(trustedRoots: [certificate("lapsed"), certificate("rogue-tsa")]))
        XCTAssertEqual(trusted.isTrusted, true, "\(trusted.chainProblems)")
    }

    func testRejectsTimestampForOtherSignature() throws {
        let info = try single("bt-wrong-imprint")
        XCTAssertFalse(info.isValid)
        XCTAssertTrue(info.problems.contains { $0.contains("imprint") }, "\(info.problems)")
    }

    func testChecksDocumentTimestamp() throws {
        let data = try bytes("doc-timestamp.pdf")
        let all = try PdfSignatureReader.read(data)
        XCTAssertEqual(all.count, 2)
        let original = try XCTUnwrap(all.first { !$0.isDocumentTimestamp })
        let stamp = try XCTUnwrap(all.first { $0.isDocumentTimestamp })
        XCTAssertTrue(original.isValid, "\(original.problems)")
        XCTAssertFalse(original.coversWholeFile)
        XCTAssertTrue(stamp.isValid, "\(stamp.problems)")
        XCTAssertTrue(stamp.coversWholeFile)
        XCTAssertNotNil(stamp.timestampTime)
        XCTAssertEqual(stamp.subject, try certificate("tsa").subject)

        var tampered = data
        tampered[try index(of: "Signed", in: tampered)] = UInt8(ascii: "X")
        let broken = try PdfSignatureReader.read(tampered)
        XCTAssertFalse(try XCTUnwrap(broken.first { $0.isDocumentTimestamp }).isValid)
    }
}
