import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf

/// Port of the .NET `PdfEncryptionChecks`: phase AD (AD02), PDF encryption with
/// the standard security handler and AES-256 (R6). Round trip, password handling,
/// permissions and the encryption dictionary.
final class PdfEncryptionChecks: XCTestCase {
    private func write(
        _ text: String, user: String, owner: String, permissions: PdfPermissions = .all
    ) throws -> [UInt8] {
        let document = try PortableDocumentBuilder()
            .metadata(title: "SecretTitle")
            .paragraph(text)
            .build()
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(
            document, to: &output,
            options: PdfWriteOptions(
                encryption: PdfEncryptionOptions(
                    userPassword: user, ownerPassword: owner, permissions: permissions)))
        return output
    }

    private func latin1(_ bytes: [UInt8]) -> String {
        String(bytes.map { Character(UnicodeScalar($0)) })
    }

    func testWritesEncryptDictionary() throws {
        let bytes = try write("Body", user: "user", owner: "owner")
        let text = latin1(bytes)

        XCTAssertTrue(text.contains("/Encrypt "), "Trailer references /Encrypt.")
        XCTAssertTrue(text.contains("/Filter /Standard"), "Standard security handler.")
        XCTAssertTrue(text.contains("/V 5 "), "Version V 5.")
        XCTAssertTrue(text.contains("/R 6 "), "Revision R 6.")
        XCTAssertTrue(text.contains("/CFM /AESV3"), "AES-256 (AESV3).")
        XCTAssertTrue(text.contains("/OE <") && text.contains("/UE <"), "Encrypted file keys /OE and /UE.")
        XCTAssertTrue(text.contains("/Perms <"), "Encrypted permissions /Perms.")
        XCTAssertTrue(text.contains("/ExtensionLevel 8 "), "Adobe extension level 8.")
        XCTAssertTrue(text.contains("/StmF /StdCF"), "Streams use StdCF.")
        XCTAssertTrue(text.contains("/StrF /StdCF"), "Strings use StdCF.")
        XCTAssertTrue(text.contains("/ID [<"), "Trailer has a document ID.")
        XCTAssertEqual(PdfValidator.validate(bytes), [], "Encrypted output keeps a valid xref/trailer.")
    }

    func testRoundTripsWithUserPassword() throws {
        let bytes = try write("Body text", user: "user", owner: "owner")
        let mini = try MiniPdf(bytes, password: "user")
        XCTAssertTrue(try mini.allText().contains("Body text"), "User password reads the text.")
    }

    func testRoundTripsWithOwnerPassword() throws {
        let bytes = try write("Body text", user: "user", owner: "owner")
        let mini = try MiniPdf(bytes, password: "owner")
        XCTAssertTrue(try mini.allText().contains("Body text"), "Owner password reads the text.")
    }

    func testAllowsEmptyUserPassword() throws {
        let bytes = try write("EncryptedBody", user: "", owner: "owner")
        let mini = try MiniPdf(bytes, password: nil)
        XCTAssertTrue(try mini.allText().contains("EncryptedBody"), "Empty user password opens the file.")
    }

    func testRejectsWrongPassword() throws {
        let bytes = try write("Body text", user: "user", owner: "owner")
        XCTAssertThrowsError(try MiniPdf(bytes, password: "wrong")) { error in
            XCTAssertEqual(error as? RegletError, .validation(
                "The PDF is encrypted and the password is wrong or missing."))
        }
        XCTAssertThrowsError(try MiniPdf(bytes, password: nil), "Missing password is rejected.")
    }

    func testEncryptsStringsAndStreams() throws {
        let bytes = try write("SecretBodyText", user: "user", owner: "owner")
        let text = latin1(bytes)
        XCTAssertFalse(text.contains("SecretBodyText"), "Streams are encrypted.")
        XCTAssertFalse(text.contains("SecretTitle"), "Strings are encrypted.")
        XCTAssertFalse(text.contains("xpacket"), "Metadata stream is encrypted.")
    }

    func testAppliesPermissions() throws {
        let bytes = try write("Body", user: "user", owner: "owner", permissions: .print)
        let mini = try MiniPdf(bytes, password: "user")
        let encrypt = try XCTUnwrap(mini.encryptDictionary, "Encryption dictionary is missing.")
        guard case let .integer(permissions)? = encrypt["P"] else {
            return XCTFail("/P is missing.")
        }
        let expected = Int64(PdfStandardSecurity.toPermissionBits(.print))

        XCTAssertEqual(permissions, expected)
        XCTAssertNotEqual(permissions & (1 << 2), 0, "Printing is allowed.")
        XCTAssertEqual(permissions & (1 << 4), 0, "Copying is forbidden.")
        XCTAssertEqual(permissions & 0xC0, 0xC0, "Reserved bits 7-8 stay set.")
        let upperMask = Int64(bitPattern: 0xFFFF_FFFF_FFFF_F000)
        XCTAssertEqual(permissions & upperMask, Int64(bitPattern: 0xFFFF_FFFF_FFFF_F000),
                       "Reserved upper bits stay set.")
    }

    /// AD02: the AES per-object key mixes in the "sAlT" suffix (Algorithm 1).
    func testMixesAesSaltIntoObjectKey() throws {
        let fileKey = (0...15).map(UInt8.init)
        let rc4 = PdfStandardSecurity.computeObjectKey(fileKey, 42, 0, false)
        let aes = PdfStandardSecurity.computeObjectKey(fileKey, 42, 0, true)

        // Known answers computed independently: MD5(fileKey || obj(3 LE) || gen(2 LE) [|| "sAlT"]).
        XCTAssertEqual(hex(rc4), "063ab06f16f31162b6d841f9f65dc7ca", "RC4 object key.")
        XCTAssertEqual(hex(aes), "2919ac0df76d4bb433a76f28b3c63f40", "AES object key with sAlT.")
    }

    /// A hostile `/Encrypt` dictionary with absurd values must not crash the reader.
    func testRejectsHostileEncryptionDictionary() throws {
        func dictionary(_ entries: [String: PdfValue]) -> PdfDictionary {
            let value = PdfDictionary()
            for (key, item) in entries { value[key] = item }
            return value
        }

        let trailer = dictionary([:])
        let hostile: [PdfDictionary] = [
            dictionary(["Filter": .name("Standard"), "V": .real(1e300), "R": .real(1e300)]),
            dictionary(["Filter": .name("Standard"), "V": .integer(4), "R": .real(9.3e18)]),
            dictionary(["Filter": .name("Standard"), "V": .integer(1), "R": .integer(2)]),
            dictionary(["Filter": .name("Standard"), "V": .integer(5), "R": .integer(6)]),
            dictionary(["Filter": .name("Standard"), "V": .integer(4), "R": .integer(4),
                        "Length": .real(1e300)]),
        ]
        for encrypt in hostile {
            XCTAssertThrowsError(
                try PdfDecryptor.open(encrypt, trailer, "user"),
                "A hostile dictionary must throw, not trap.")
        }
    }

    func testRejectsEncryptionWithPdfA() throws {
        let document = try PortableDocumentBuilder().paragraph("Body").build()
        var output: [UInt8] = []
        XCTAssertThrowsError(
            try PdfDocumentWriter.write(
                document, to: &output,
                options: PdfWriteOptions(
                    pdfA: .pdfA2b,
                    encryption: PdfEncryptionOptions(userPassword: "user"))),
            "Encryption and PDF/A are mutually exclusive."
        ) { error in
            guard case .invalidArgument = error as? RegletError else {
                return XCTFail("Expected an invalidArgument error, got \(error).")
            }
        }
    }

    /// AD01/AF: a pypdf-generated AES-256 (V5/R6, AESV3) PDF is read with the
    /// user/owner password.
    func testReadsAes256Fixture() throws {
        let pdf = Array(Data(base64Encoded: Self.aes256Fixture)!)

        let user = try MiniPdf(pdf, password: "user")
        XCTAssertTrue(try user.allText().contains("Aes256BodyText"), "User password reads the text.")

        let owner = try MiniPdf(pdf, password: "owner")
        XCTAssertTrue(try owner.allText().contains("Aes256BodyText"), "Owner password reads the text.")

        XCTAssertThrowsError(try MiniPdf(pdf, password: "wrong"),
                             "AES-256 (R6): wrong password is rejected.")
    }

    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static let aes256Fixture =
        "JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovVHlwZSAvQ2F0YWxvZwovUGFnZXMgMiAwIFIKL1N0cnVjdFRyZWVSb290IDcgMCBS" +
        "Ci9NYXJrSW5mbyA8PAovTWFya2VkIHRydWUKPj4KL1ZpZXdlclByZWZlcmVuY2VzIDw8Ci9EaXNwbGF5RG9jVGl0bGUgdHJ1ZQo+" +
        "PgovTWV0YWRhdGEgMTEgMCBSCj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9UeXBlIC9QYWdlcwovS2lkcyBbIDMgMCBSIF0KL0NvdW50" +
        "IDEKPj4KZW5kb2JqCjMgMCBvYmoKPDwKL1R5cGUgL1BhZ2UKL1BhcmVudCAyIDAgUgovUmVzb3VyY2VzIDQgMCBSCi9NZWRpYUJv" +
        "eCBbIDAgMCA1OTUuMjc1NTkgODQxLjg4OTc2IF0KL1N0cnVjdFBhcmVudHMgMAovQ29udGVudHMgNiAwIFIKPj4KZW5kb2JqCjQg" +
        "MCBvYmoKPDwKL0ZvbnQgPDwKL0YxIDUgMCBSCj4+Cj4+CmVuZG9iago1IDAgb2JqCjw8Ci9UeXBlIC9Gb250Ci9TdWJ0eXBlIC9U" +
        "eXBlMQovQmFzZUZvbnQgL0hlbHZldGljYQovRW5jb2RpbmcgL1dpbkFuc2lFbmNvZGluZwo+PgplbmRvYmoKNiAwIG9iago8PAov" +
        "RmlsdGVyIC9GbGF0ZURlY29kZQovTGVuZ3RoIDExMgo+PgpzdHJlYW0KYR1nTSvHa1OV1oTlZjbMC1Qk3EuVxnTTeHUrsJO6m/JX" +
        "GDkDieWuSVPVlLUr+bg/dJKGB775A/3FhskNDzHj3y732qc+5ZwA3GTEinGZRpAbqdBIH6JBs11SKbe4ogTIqfhAKbcAIuyfXr4T" +
        "7pwjmQplbmRzdHJlYW0KZW5kb2JqCjcgMCBvYmoKPDwKL1R5cGUgL1N0cnVjdFRyZWVSb290Ci9LIFsgOCAwIFIgXQovUGFyZW50" +
        "VHJlZSAxMCAwIFIKL1BhcmVudFRyZWVOZXh0S2V5IDEKPj4KZW5kb2JqCjggMCBvYmoKPDwKL1R5cGUgL1N0cnVjdEVsZW0KL1Mg" +
        "L0RvY3VtZW50Ci9QIDcgMCBSCi9LIFsgOSAwIFIgXQo+PgplbmRvYmoKOSAwIG9iago8PAovVHlwZSAvU3RydWN0RWxlbQovUyAv" +
        "UAovUCA4IDAgUgovUGcgMyAwIFIKL0sgPDwKL1R5cGUgL01DUgovUGcgMyAwIFIKL01DSUQgMAo+Pgo+PgplbmRvYmoKMTAgMCBv" +
        "YmoKPDwKL051bXMgWyAwIFsgOSAwIFIgXSBdCj4+CmVuZG9iagoxMSAwIG9iago8PAovVHlwZSAvTWV0YWRhdGEKL1N1YnR5cGUg" +
        "L1hNTAovTGVuZ3RoIDQ4MAo+PgpzdHJlYW0KrzA8kPMy77YxS23rgpuxvRZ7nbqL146ya9xHfts7KRjUa1ipdND/9aGJBXw9uxnx" +
        "+NGgVLlN4+Q4EQBEvIHnLxZt4tyw3r/A4kQ7PNHXJoqBIcjBzoS0jFso6wV37BFrA8bOFGxZYkr3OxlyzudpBOl5PeQt23bZgNis" +
        "Rv3UhwBFG2nwX/K385RpPwxjc5dYK3nyesAevhFtCkeKs2kNxgotyA0Nc78bUwhkXo3G3+0uN0h9KGduWE0YQJeNknUyYicoAXIt" +
        "NBy4bOnqnsTtDE9Fxw+jo71HcCpaS4wGBb/c2ZZ6MqJsXHZF/ln5M9gJnDjvqrtdSIwXaHjTiGclxbSz4/jeroKfWIjiPfX0DfGZ" +
        "D4nUwbZaZQnnln6bDjMJ72rlNKYlgs1dljfUkLHWZpIC45FBJhhQlJYyeFAZNelwAioKmpuf5s8B98NZwNlp1CvI1UonpEioET6K" +
        "skr1u2DOA3wXisRzrzv9yneQxPcRffg1ob7GbhkFyVvKapz4BNaEejMypdVmoffzQBgEaPTLUzAV8un0rCLHmUYJabYForvegX6t" +
        "9sIn1ivtOe76f5yLTDbDsaYPO/n7KRI0XMFY4tYiFOabqnOGUXPIKJteB8F6ZzxX8+v5YH9COHuNCmVuZHN0cmVhbQplbmRvYmoK" +
        "MTIgMCBvYmoKPDwKL1RpdGxlIDw3NmQxZWEzODkwNmE2YTEyZmQyMTY3M2U4Y2EyYzdmOGQ1YzcyYTczNGMxYzUwZWU1OTRlNjBk" +
        "NTUwYWUxODdjPgovUHJvZHVjZXIgPDg1ZjU3M2Y0MDNiNzE4OTZjZWY4MDE3MGQ2ZGY2ZjFhYzdjNGM5ZWRjYjIxYjUyNWYzYWU0" +
        "ZjIwOGVlNzVkNzQ+Cj4+CmVuZG9iagoxMyAwIG9iago8PAovViA1Ci9SIDYKL0xlbmd0aCAyNTYKL1AgNDI5NDk2NzI5MgovRmls" +
        "dGVyIC9TdGFuZGFyZAovTyA8NzI3YTcwZjIyYzRmOTgyNmY3NzZhNjA3YTYzMjExM2ZhNmJhYTRjMTI0ZjI4Zjc4ZThmZmMzYTRm" +
        "Nzk4YzIyMjNkYTE5MmQxOTg4MTc4MTExZDY0N2IyMDQxOTA4ZWYzPgovVSA8OGM3YWIzZGJkNmM1NjE4MjBiZWI5NGNlMDM0YzRl" +
        "YzUxOTI2Nzk1OTM3ZWMwODc1YzYxZTU0OWVjMjM0OGQyZTE1MDcyMjgxNDQxMDg0ZDJhNTg0Y2U3OGY5NWM2NzNhPgovQ0YgPDwK" +
        "L1N0ZENGIDw8Ci9BdXRoRXZlbnQgL0RvY09wZW4KL0NGTSAvQUVTVjMKL0xlbmd0aCAzMgo+Pgo+PgovU3RtRiAvU3RkQ0YKL1N0" +
        "ckYgL1N0ZENGCi9PRSA8ZmE3YjljN2NhZDcyN2NkZDI2YzZkMjg4YTE2YjIyZDgyYjRjYjUzN2U4Nzg4NjNkYmUyYWJmZjNiMjk3" +
        "OWQzMj4KL1VFIDxhMDZkMTEyOTUyN2Q3ZjgyMjhmOWZmMGZkYmRiNWRhNDhkMjI2YWI4MjQ1M2VkMWZlMzA2YzE0ODhiYzcxMWFj" +
        "PgovUGVybXMgPGM0YjA0MzgyMTM1MDFlYzcxNzI4ODI4Mjg4OTdlYWM2Pgo+PgplbmRvYmoKeHJlZgowIDE0CjAwMDAwMDAwMDAg" +
        "NjU1MzUgZiAKMDAwMDAwMDAxNSAwMDAwMCBuIAowMDAwMDAwMTc5IDAwMDAwIG4gCjAwMDAwMDAyMzggMDAwMDAgbiAKMDAwMDAw" +
        "MDM3MyAwMDAwMCBuIAowMDAwMDAwNDE2IDAwMDAwIG4gCjAwMDAwMDA1MTMgMDAwMDAgbiAKMDAwMDAwMDY5NyAwMDAwMCBuIAow" +
        "MDAwMDAwNzkzIDAwMDAwIG4gCjAwMDAwMDA4NjcgMDAwMDAgbiAKMDAwMDAwMDk2OSAwMDAwMCBuIAowMDAwMDAxMDEzIDAwMDAw" +
        "IG4gCjAwMDAwMDE1NzUgMDAwMDAgbiAKMDAwMDAwMTc0OCAwMDAwMCBuIAp0cmFpbGVyCjw8Ci9TaXplIDE0Ci9Sb290IDEgMCBS" +
        "Ci9JbmZvIDEyIDAgUgovSUQgWyA8NjY2MTM4MzMzODYzMzYzNjM4NjQzNTMwNjIzMTM4MzI2MjY0MzczNTMyMzE2MjY2MzI2MjY0" +
        "MzYzNzM3NjQzNz4gPDY2NjEzODMzMzg2MzM2MzYzODY0MzUzMDYyMzEzODMyNjI2NDM3MzUzMjMxNjI2NjMyNjI2NDM2MzczNzY0" +
        "Mzc+IF0KL0VuY3J5cHQgMTMgMCBSCj4+CnN0YXJ0eHJlZgoyMzA0CiUlRU9GCg=="
}
