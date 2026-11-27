import XCTest
@testable import RegletCrypto

final class HmacChecks: XCTestCase {
    private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    func testHmacVectors() {
        // RFC 4231, test case 1 (key 20 x 0x0b, "Hi There").
        let key = [UInt8](repeating: 0x0B, count: 20)
        let data = Array("Hi There".utf8)
        XCTAssertEqual(hex(Hmac.compute(.sha256, key: key, data: data)),
            "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
        XCTAssertEqual(hex(Hmac.compute(.sha512, key: key, data: data)),
            "87aa7cdea5ef619d4ff0b4241a1d6cb02379f4e2ce4ec2787ad0b30545e17cdedaa833b7d6b8a702038b274eaea3f4e4be9d914eeb61f1702e696c203a126854")
        // RFC 2202, test case 1.
        XCTAssertEqual(hex(Hmac.compute(.sha1, key: key, data: data)), "b617318655057264e28bc0b6fb378c8ef146be00")
    }

    func testPbkdf2Vectors() {
        // RFC 6070.
        let password = Array("password".utf8), salt = Array("salt".utf8)
        XCTAssertEqual(hex(Hmac.pbkdf2(.sha1, password: password, salt: salt, iterations: 1, length: 20)),
            "0c60c80f961f0e71f3a9b524af6012062fe037a6")
        XCTAssertEqual(hex(Hmac.pbkdf2(.sha1, password: password, salt: salt, iterations: 4096, length: 20)),
            "4b007901b765489abead49d926f721d065a429c1")
        XCTAssertEqual(Hmac.randomBytes(16).count, 16)
    }
}
