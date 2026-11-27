import XCTest
@testable import RegletCrypto

/// Big integers, SHA-1 and the NIST curves behind the signature checks.
final class PublicKeyChecks: XCTestCase {
    func testSha1() {
        XCTAssertEqual(SHA1.hash(Array("abc".utf8)).map { String(format: "%02x", $0) }.joined(),
                       "a9993e364706816aba3e25717850c26c9cd0d89d")
        XCTAssertEqual(SHA1.hash([]).map { String(format: "%02x", $0) }.joined(),
                       "da39a3ee5e6b4b0d3255bfef95601890afd80709")
    }

    func testBigArithmetic() {
        XCTAssertEqual(BigUInt(4).modPow(BigUInt(13), BigUInt(497)), BigUInt(445))
        let a = BigUInt(hex: "ffffffffffffffffffffffffffffffff0000000000000001")!
        let b = BigUInt(hex: "123456789abcdef0123456789abcdef1")!
        let (q, r) = (a * b + BigUInt(12345)).divMod(b)
        XCTAssertEqual(q, a)
        XCTAssertEqual(r, BigUInt(12345))
        XCTAssertEqual((a << 77) >> 77, a)
        XCTAssertEqual(BigUInt(bytes: a.bytes()), a)
        XCTAssertEqual(a - a, BigUInt())
        // Inverse in a prime field: 3 * 3^-1 = 1 mod 101.
        XCTAssertEqual(BigUInt(3).modMul(BigUInt(3).modInverse(primeModulus: BigUInt(101)), BigUInt(101)), BigUInt(1))
    }

    func testCurvesAreConsistent() {
        for curve in [EcCurve.p256, EcCurve.p384, EcCurve.p521] {
            XCTAssertTrue(curve.contains(x: curve.gx, y: curve.gy), "the generator is on the curve")
            XCTAssertEqual(curve.n.bitWidth, curve.byteLength * 8 - (curve.byteLength == 66 ? 7 : 0))
            // n * G is the point at infinity: verifying with the order as the scalar would give z == 0.
            XCTAssertTrue(curve.orderTimesGeneratorIsInfinity())
        }
    }
}
