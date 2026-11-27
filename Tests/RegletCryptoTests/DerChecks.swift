import XCTest
@testable import RegletCrypto

final class DerChecks: XCTestCase {
    /// A constructed OCTET STRING nested 200,000 times (1.2 MB): joining it recursed once per level and overflowed
    /// the stack, which ends the whole process instead of marking the signature invalid (like .NET 85129e8).
    func testDeeplyNestedOctetStringIsRejected() throws {
        let levels = 200_000
        var der = [UInt8](repeating: 0, count: levels * 6 + 3)
        for level in 0..<levels {
            let length = UInt32((levels - 1 - level) * 6 + 3)
            der[level * 6] = 0x24
            der[level * 6 + 1] = 0x84
            der[level * 6 + 2] = UInt8(length >> 24)
            der[level * 6 + 3] = UInt8((length >> 16) & 0xFF)
            der[level * 6 + 4] = UInt8((length >> 8) & 0xFF)
            der[level * 6 + 5] = UInt8(length & 0xFF)
        }
        der[der.count - 3] = 0x04
        der[der.count - 2] = 0x01
        der[der.count - 1] = 0x41
        XCTAssertThrowsError(try DerNode.parse(der).octetValue()) { error in
            XCTAssertTrue("\(error)".contains("nested too deeply"), "\(error)")
        }
    }
}
