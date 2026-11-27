import Foundation
import XCTest
@testable import RegletCrypto

final class DigestTests: XCTestCase {
    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    // RFC 1321, appendix A.5.
    func testMD5Vectors() {
        XCTAssertEqual(hex(MD5.hash([])), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(hex(MD5.hash(Array("a".utf8))), "0cc175b9c0f1b6a831c399e269772661")
        XCTAssertEqual(hex(MD5.hash(Array("abc".utf8))), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(hex(MD5.hash(Array("message digest".utf8))), "f96b697d7cb7938d525a2f31aaf161d0")
        XCTAssertEqual(
            hex(MD5.hash(Array("abcdefghijklmnopqrstuvwxyz".utf8))),
            "c3fcd3d76192e4007dfb496cca67e13b")
        XCTAssertEqual(
            hex(MD5.hash(Array("12345678901234567890123456789012345678901234567890123456789012345678901234567890".utf8))),
            "57edf4a22be3c955ac49da2e2107b67a")
    }

    // FIPS 180-4 / NIST examples.
    func testSHA256Vectors() {
        XCTAssertEqual(
            hex(SHA256.hash([])),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(
            hex(SHA256.hash(Array("abc".utf8))),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(
            hex(SHA256.hash(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    func testSHA256MillionA() {
        let message = [UInt8](repeating: UInt8(ascii: "a"), count: 1_000_000)
        XCTAssertEqual(
            hex(SHA256.hash(message)),
            "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testSHA384Vector() {
        XCTAssertEqual(
            hex(SHA384.hash(Array("abc".utf8))),
            "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed"
                + "8086072ba1e7cc2358baeca134c825a7")
    }

    func testSHA512Vector() {
        XCTAssertEqual(
            hex(SHA512.hash(Array("abc".utf8))),
            "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a"
                + "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f")
        XCTAssertEqual(
            hex(SHA512.hash([])),
            "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce"
                + "47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e")
    }

    func testMultipleUpdateChunks() {
        // Feeding in chunks must equal one-shot hashing.
        let message = Array("The quick brown fox jumps over the lazy dog".utf8)
        var context = SHA256Context()
        for byte in message { context.update([byte]) }
        XCTAssertEqual(hex(context.finalize()), hex(SHA256.hash(message)))
    }
}

final class SymmetricTests: XCTestCase {
    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    // FIPS 197, appendix C.1 (AES-128 ECB).
    func testAES128ECBVector() throws {
        let key = stride(from: 0x00, through: 0x0F, by: 1).map { UInt8($0) }
        let plaintext: [UInt8] = [
            0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77,
            0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff,
        ]
        let cipher = try AES.encryptECB(key: key, plaintext: plaintext)
        XCTAssertEqual(hex(cipher), "69c4e0d86a7b0430d8cdb78070b4c55a")
        XCTAssertEqual(try AES.decryptECB(key: key, ciphertext: cipher), plaintext)
    }

    // FIPS 197, appendix C.3 (AES-256 ECB).
    func testAES256ECBVector() throws {
        let key = stride(from: 0x00, through: 0x1F, by: 1).map { UInt8($0) }
        let plaintext: [UInt8] = [
            0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77,
            0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff,
        ]
        let cipher = try AES.encryptECB(key: key, plaintext: plaintext)
        XCTAssertEqual(hex(cipher), "8ea2b7ca516745bfeafc49904b496089")
        XCTAssertEqual(try AES.decryptECB(key: key, ciphertext: cipher), plaintext)
    }

    // NIST SP 800-38A, F.2.1 CBC-AES128.
    func testAES128CBCVector() throws {
        let key: [UInt8] = [
            0x2b, 0x7e, 0x15, 0x16, 0x28, 0xae, 0xd2, 0xa6,
            0xab, 0xf7, 0x15, 0x88, 0x09, 0xcf, 0x4f, 0x3c,
        ]
        let iv = stride(from: 0x00, through: 0x0F, by: 1).map { UInt8($0) }
        let plaintext: [UInt8] = [
            0x6b, 0xc1, 0xbe, 0xe2, 0x2e, 0x40, 0x9f, 0x96,
            0xe9, 0x3d, 0x7e, 0x11, 0x73, 0x93, 0x17, 0x2a,
            0xae, 0x2d, 0x8a, 0x57, 0x1e, 0x03, 0xac, 0x9c,
            0x9e, 0xb7, 0x6f, 0xac, 0x45, 0xaf, 0x8e, 0x51,
            0x30, 0xc8, 0x1c, 0x46, 0xa3, 0x5c, 0xe4, 0x11,
            0xe5, 0xfb, 0xc1, 0x19, 0x1a, 0x0a, 0x52, 0xef,
            0xf6, 0x9f, 0x24, 0x45, 0xdf, 0x4f, 0x9b, 0x17,
            0xad, 0x2b, 0x41, 0x7b, 0xe6, 0x6c, 0x37, 0x10,
        ]
        let expected = "7649abac8119b246cee98e9b12e9197d"
            + "5086cb9b507219ee95db113a917678b2"
            + "73bed6b8e3c1743b7116e69e22229516"
            + "3ff1caa1681fac09120eca307586e1a7"
        let cipher = try AES.encryptCBC(key: key, iv: iv, plaintext: plaintext, padding: .none)
        XCTAssertEqual(hex(cipher), expected)
        XCTAssertEqual(try AES.decryptCBC(key: key, iv: iv, ciphertext: cipher, padding: .none), plaintext)
    }

    func testPKCS7RoundTrip() throws {
        for length in 0...40 {
            let key = stride(from: 0x00, through: 0x1F, by: 1).map { UInt8($0) }
            let iv = stride(from: 0x00, through: 0x0F, by: 1).map { UInt8($0) }
            let plaintext = (0..<length).map { UInt8($0 & 0xFF) }
            let cipher = try AES.encryptCBC(key: key, iv: iv, plaintext: plaintext, padding: .pkcs7)
            XCTAssertEqual(cipher.count % 16, 0)
            XCTAssertEqual(try AES.decryptCBC(key: key, iv: iv, ciphertext: cipher, padding: .pkcs7), plaintext)
        }
    }

    // RFC 6229 (RC4 test vectors), key 0x0102030405.
    func testRC4Vector() {
        let key: [UInt8] = [0x01, 0x02, 0x03, 0x04, 0x05]
        let keystreamPrefix = RC4.apply(key, [UInt8](repeating: 0, count: 16))
        XCTAssertEqual(hex(keystreamPrefix), "b2396305f03dc027ccc3524a0a1118a8")
    }

    func testRC4IsSymmetric() {
        let key = Array("secret".utf8)
        let plaintext = Array("attack at dawn".utf8)
        let cipher = RC4.apply(key, plaintext)
        XCTAssertNotEqual(cipher, plaintext)
        XCTAssertEqual(RC4.apply(key, cipher), plaintext)
    }

    func testInvalidKeySizeThrows() throws {
        XCTAssertThrowsError(try AES.encryptECB(key: [0, 1, 2], plaintext: [0, 1, 2, 3]))
        XCTAssertEqual(
            (try? AES.encryptECB(key: [0, 1, 2], plaintext: [])) == nil, true)
    }

    func testNotBlockAlignedThrows() {
        let key = [UInt8](repeating: 0, count: 16)
        XCTAssertThrowsError(try AES.decryptECB(key: key, ciphertext: [0, 1, 2]))
        XCTAssertThrowsError(
            try AES.encryptCBC(key: key, iv: key, plaintext: [0, 1, 2], padding: .none))
    }

    func testInvalidPaddingThrows() throws {
        let key = [UInt8](repeating: 0, count: 16)
        let iv = [UInt8](repeating: 0, count: 16)
        // A zero block decrypts to a random block; its padding byte is almost
        // certainly invalid. Force a known-bad ciphertext instead: encrypt a
        // full block with PKCS7, then corrupt the last byte.
        let cipher = try AES.encryptCBC(key: key, iv: iv, plaintext: [1, 2, 3], padding: .pkcs7)
        var corrupted = cipher
        corrupted[corrupted.count - 1] ^= 0xFF
        XCTAssertThrowsError(
            try AES.decryptCBC(key: key, iv: iv, ciphertext: corrupted, padding: .pkcs7))
    }
}

final class SecureRandomTests: XCTestCase {
    func testLengthAndVariation() {
        let first = SecureRandom.bytes(32)
        let second = SecureRandom.bytes(32)
        XCTAssertEqual(first.count, 32)
        XCTAssertEqual(second.count, 32)
        XCTAssertNotEqual(first, second)
    }

    func testZeroLength() {
        XCTAssertEqual(SecureRandom.bytes(0), [])
    }
}
