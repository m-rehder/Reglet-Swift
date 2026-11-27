import Foundation
import XCTest
@testable import RegletCrypto

/// Cross-validation against OpenSSL. Skipped when the tool is unavailable.
final class CryptoInteropTests: XCTestCase {
    private func openssl() -> String? {
        ["/usr/bin/openssl", "/opt/homebrew/bin/openssl", "/usr/local/bin/openssl"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func run(_ executable: String, _ arguments: [String], stdin: Data) -> (Int32, Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        let input = Pipe()
        process.standardInput = input
        try? process.run()
        input.fileHandleForWriting.write(stdin)
        input.fileHandleForWriting.closeFile()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data)
    }

    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    func testDigestsMatchOpenSSL() throws {
        guard let openssl = openssl() else { throw XCTSkip("openssl not available") }
        let message = Array("The quick brown fox jumps over the lazy dog".utf8)
        for (algorithm, name) in [("md5", "md5"), ("sha256", "sha256"), ("sha384", "sha384"), ("sha512", "sha512")] {
            let (status, output) = run(openssl, ["dgst", "-\(algorithm)"], stdin: Data(message))
            guard status == 0 else { throw XCTSkip("openssl dgst \(algorithm) failed") }
            let expected = String(decoding: output, as: UTF8.self)
                .split(separator: "=").last.map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let actual: String
            switch name {
            case "md5": actual = hex(MD5.hash(message))
            case "sha256": actual = hex(SHA256.hash(message))
            case "sha384": actual = hex(SHA384.hash(message))
            default: actual = hex(SHA512.hash(message))
            }
            XCTAssertEqual(actual, expected, "\(algorithm) mismatch")
        }
    }

    func testAESCBCMatchesOpenSSL() throws {
        guard let openssl = openssl() else { throw XCTSkip("openssl not available") }
        let key = SecureRandom.bytes(32)
        let iv = SecureRandom.bytes(16)
        let plaintext = SecureRandom.bytes(64) // block-aligned
        let (status, output) = run(
            openssl, ["enc", "-aes-256-cbc", "-K", hex(key), "-iv", hex(iv), "-nopad"],
            stdin: Data(plaintext))
        guard status == 0 else { throw XCTSkip("openssl enc failed") }
        let expected = [UInt8](output)
        XCTAssertEqual(try AES.encryptCBC(key: key, iv: iv, plaintext: plaintext, padding: .none), expected)
        XCTAssertEqual(
            try AES.decryptCBC(key: key, iv: iv, ciphertext: expected, padding: .none),
            plaintext)
    }

    func testAESECBMatchesOpenSSL() throws {
        guard let openssl = openssl() else { throw XCTSkip("openssl not available") }
        let key = SecureRandom.bytes(16)
        let plaintext = SecureRandom.bytes(32)
        let (status, output) = run(
            openssl, ["enc", "-aes-128-ecb", "-K", hex(key), "-nopad"], stdin: Data(plaintext))
        guard status == 0 else { throw XCTSkip("openssl enc failed") }
        XCTAssertEqual(try AES.encryptECB(key: key, plaintext: plaintext), [UInt8](output))
    }
}
