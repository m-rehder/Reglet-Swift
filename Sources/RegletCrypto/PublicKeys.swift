// Signature checks with RSA (PKCS#1 v1.5, PSS) and ECDSA (P-256, P-384, P-521) public keys.

package enum HashAlgorithm: Sendable {
    case sha1, sha256, sha384, sha512

    package init?(oid: String) {
        switch oid {
        case "1.3.14.3.2.26": self = .sha1
        case "2.16.840.1.101.3.4.2.1": self = .sha256
        case "2.16.840.1.101.3.4.2.2": self = .sha384
        case "2.16.840.1.101.3.4.2.3": self = .sha512
        default: return nil
        }
    }

    package var length: Int {
        switch self {
        case .sha1: return 20
        case .sha256: return 32
        case .sha384: return 48
        case .sha512: return 64
        }
    }

    package func hash(_ data: [UInt8]) -> [UInt8] {
        switch self {
        case .sha1: return SHA1.hash(data)
        case .sha256: return SHA256.hash(data)
        case .sha384: return SHA384.hash(data)
        case .sha512: return SHA512.hash(data)
        }
    }

    /// The DER prefix of a DigestInfo (RFC 8017, 9.2).
    package var digestInfoPrefix: [UInt8] {
        switch self {
        case .sha1: return [0x30, 0x21, 0x30, 0x09, 0x06, 0x05, 0x2B, 0x0E, 0x03, 0x02, 0x1A, 0x05, 0x00, 0x04, 0x14]
        case .sha256: return [0x30, 0x31, 0x30, 0x0D, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20]
        case .sha384: return [0x30, 0x41, 0x30, 0x0D, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02, 0x05, 0x00, 0x04, 0x30]
        case .sha512: return [0x30, 0x51, 0x30, 0x0D, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03, 0x05, 0x00, 0x04, 0x40]
        }
    }
}

/// Compares without an early exit.
package func fixedTimeEquals(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    var difference: UInt8 = 0
    for i in 0..<a.count { difference |= a[i] ^ b[i] }
    return difference == 0
}

package struct RsaPublicKey: Sendable {
    package let modulus: BigUInt
    package let exponent: BigUInt

    private var size: Int { (modulus.bitWidth + 7) / 8 }

    /// RSASSA-PKCS1-v1_5 with the given digest.
    package func verifyPkcs1(_ data: [UInt8], signature: [UInt8], hash: HashAlgorithm) -> Bool {
        guard let encoded = recover(signature) else { return false }
        let digestInfo = hash.digestInfoPrefix + hash.hash(data)
        guard size >= digestInfo.count + 11 else { return false }
        let expected = [0x00, 0x01] + [UInt8](repeating: 0xFF, count: size - digestInfo.count - 3) + [0x00] + digestInfo
        return fixedTimeEquals(encoded, expected)
    }

    /// RSASSA-PSS (RFC 8017, 9.1.2) with MGF1 over the same digest.
    package func verifyPss(_ data: [UInt8], signature: [UInt8], hash: HashAlgorithm, saltLength: Int) -> Bool {
        guard saltLength >= 0, let encoded = recover(signature) else { return false }
        let emBits = modulus.bitWidth - 1
        let emLength = (emBits + 7) / 8
        // The encoded message has emLength bytes; a leading zero byte appears when emBits is a multiple of 8.
        let em = Array(encoded.suffix(emLength))
        guard emLength >= hash.length + saltLength + 2, em.last == 0xBC else { return false }
        let masked = Array(em[0..<(emLength - hash.length - 1)])
        let h = Array(em[(emLength - hash.length - 1)..<(emLength - 1)])
        let topMask = UInt8(0xFF >> (8 * emLength - emBits))
        guard masked[0] & ~topMask == 0 else { return false }
        let mask = Self.mgf1(h, masked.count, hash)
        var db = zip(masked, mask).map { $0 ^ $1 }
        db[0] &= topMask
        let padding = db.count - saltLength - 1
        guard padding >= 0, db[0..<padding].allSatisfy({ $0 == 0 }), db[padding] == 0x01 else { return false }
        let salt = Array(db[(padding + 1)...])
        let digest = hash.hash([UInt8](repeating: 0, count: 8) + hash.hash(data) + salt)
        return fixedTimeEquals(digest, h)
    }

    private func recover(_ signature: [UInt8]) -> [UInt8]? {
        // A key from a foreign certificate: bound the work (no more than 16384 bits, public exponent up to 64 bits).
        guard modulus.bitWidth >= 512, modulus.bitWidth <= 16_384, exponent.bitWidth <= 64, !exponent.isZero else { return nil }
        let value = BigUInt(bytes: signature)
        guard signature.count == size, value < modulus else { return nil }
        return value.modPow(exponent, modulus).bytes(count: size)
    }

    private static func mgf1(_ seed: [UInt8], _ length: Int, _ hash: HashAlgorithm) -> [UInt8] {
        var out: [UInt8] = []
        var counter: UInt32 = 0
        while out.count < length {
            out += hash.hash(seed + [UInt8(counter >> 24), UInt8((counter >> 16) & 0xFF), UInt8((counter >> 8) & 0xFF), UInt8(counter & 0xFF)])
            counter += 1
        }
        return Array(out.prefix(length))
    }
}

package struct EcCurve: Sendable {
    let p: BigUInt, b: BigUInt, n: BigUInt, gx: BigUInt, gy: BigUInt
    let byteLength: Int

    package static func named(oid: String) -> EcCurve? {
        switch oid {
        case "1.2.840.10045.3.1.7": return p256
        case "1.3.132.0.34": return p384
        case "1.3.132.0.35": return p521
        default: return nil
        }
    }

    private static func make(_ p: String, _ b: String, _ gx: String, _ gy: String, _ n: String, _ length: Int) -> EcCurve {
        EcCurve(p: BigUInt(hex: p)!, b: BigUInt(hex: b)!, n: BigUInt(hex: n)!,
                gx: BigUInt(hex: gx)!, gy: BigUInt(hex: gy)!, byteLength: length)
    }

    static let p256 = make(
        "ffffffff00000001000000000000000000000000ffffffffffffffffffffffff",
        "5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b",
        "6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296",
        "4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5",
        "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551", 32)
    static let p384 = make(
        "fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000ffffffff",
        "b3312fa7e23ee7e4988e056be3f82d19181d9c6efe8141120314088f5013875ac656398d8a2ed19d2a85c8edd3ec2aef",
        "aa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859f741e082542a385502f25dbf55296c3a545e3872760ab7",
        "3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce9da3113b5f0b8c00a60b1ce1d7e819d7a431d7c90ea0e5f",
        "ffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52973", 48)
    static let p521 = make(
        "01ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
        "0051953eb9618e1c9a1f929a21a0b68540eea2da725b99b315f3b8b489918ef109e156193951ec7e937b1652c0bd3bb1bf073573df883d2c34f1ef451fd46b503f00",
        "00c6858e06b70404e9cd9e3ecb662395b4429c648139053fb521f828af606b4d3dbaa14b5e77efe75928fe1dc127a2ffa8de3348b3c1856a429bf97e7e31c2e5bd66",
        "011839296a789a3bc0045c8a5fb42c7d1bd998f54449579b446817afbd17273e662c97ee72995ef42640c550b9013fad0761353c7086a272c24088be94769fd16650",
        "01fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffa51868783bf2f966b7fcc0148f709a5d03bb5c9b8899c47aebb6fb71e91386409", 66)

    // Jacobian points (x, y, z); z == 0 is the point at infinity. All NIST curves have a = -3.
    typealias Point = (x: BigUInt, y: BigUInt, z: BigUInt)

    private func sub(_ a: BigUInt, _ b: BigUInt) -> BigUInt { a >= b ? a - b : a + p - b }
    private func mul(_ a: BigUInt, _ b: BigUInt) -> BigUInt { (a * b) % p }
    private func add(_ a: BigUInt, _ b: BigUInt) -> BigUInt { let s = a + b; return s >= p ? s - p : s }

    private func double(_ q: Point) -> Point {
        if q.z.isZero || q.y.isZero { return (BigUInt(1), BigUInt(1), BigUInt()) }
        let delta = mul(q.z, q.z), gamma = mul(q.y, q.y)
        let beta = mul(q.x, gamma)
        let alpha0 = mul(sub(q.x, delta), add(q.x, delta))
        let alpha = add(add(alpha0, alpha0), alpha0)
        let beta4 = add(add(beta, beta), add(beta, beta))
        let x3 = sub(mul(alpha, alpha), add(beta4, beta4))
        let yz = add(q.y, q.z)
        let z3 = sub(sub(mul(yz, yz), gamma), delta)
        let g2 = mul(gamma, gamma)
        let g8 = add(add(add(g2, g2), add(g2, g2)), add(add(g2, g2), add(g2, g2)))
        let y3 = sub(mul(alpha, sub(beta4, x3)), g8)
        return (x3, y3, z3)
    }

    private func add(_ a: Point, _ b: Point) -> Point {
        if a.z.isZero { return b }
        if b.z.isZero { return a }
        let z1z1 = mul(a.z, a.z), z2z2 = mul(b.z, b.z)
        let u1 = mul(a.x, z2z2), u2 = mul(b.x, z1z1)
        let s1 = mul(mul(a.y, b.z), z2z2), s2 = mul(mul(b.y, a.z), z1z1)
        if u1 == u2 {
            return s1 == s2 ? double(a) : (BigUInt(1), BigUInt(1), BigUInt())
        }
        let h = sub(u2, u1), r = sub(s2, s1)
        let h2 = mul(h, h), h3 = mul(h, h2), v = mul(u1, h2)
        let x3 = sub(sub(mul(r, r), h3), add(v, v))
        let y3 = sub(mul(r, sub(v, x3)), mul(s1, h3))
        return (x3, y3, mul(mul(a.z, b.z), h))
    }

    private func multiply(_ k: BigUInt, _ point: Point) -> Point {
        var result: Point = (BigUInt(1), BigUInt(1), BigUInt())
        for i in stride(from: k.bitWidth - 1, through: 0, by: -1) {
            result = double(result)
            if k.bit(i) { result = add(result, point) }
        }
        return result
    }

    /// A self-check of the constants: n * G must be the point at infinity.
    package func orderTimesGeneratorIsInfinity() -> Bool { multiply(n, (gx, gy, BigUInt(1))).z.isZero }

    package func contains(x: BigUInt, y: BigUInt) -> Bool {
        guard x < p, y < p else { return false }
        // y^2 = x^3 - 3x + b
        let rhs = add(sub(mul(mul(x, x), x), add(add(x, x), x)), b)
        return mul(y, y) == rhs
    }

    package func verify(digest: [UInt8], r: BigUInt, s: BigUInt, qx: BigUInt, qy: BigUInt) -> Bool {
        guard !r.isZero, !s.isZero, r < n, s < n, contains(x: qx, y: qy) else { return false }
        // The digest is truncated to the bit length of n (FIPS 186-4, 6.4).
        var e = BigUInt(bytes: digest)
        let excess = digest.count * 8 - n.bitWidth
        if excess > 0 { e = e >> excess }
        let w = s.modInverse(primeModulus: n)
        let u1 = e.modMul(w, n), u2 = r.modMul(w, n)
        let sum = add(multiply(u1, (gx, gy, BigUInt(1))), multiply(u2, (qx, qy, BigUInt(1))))
        if sum.z.isZero { return false }
        let zInverse = sum.z.modInverse(primeModulus: p)
        let x = mul(sum.x, mul(zInverse, zInverse))
        return x % n == r
    }
}

package struct EcPublicKey: Sendable {
    package let curve: EcCurve
    package let x: BigUInt
    package let y: BigUInt

    /// Checks an ECDSA signature given as DER `SEQUENCE { r INTEGER, s INTEGER }`.
    package func verify(_ data: [UInt8], derSignature: [UInt8], hash: HashAlgorithm) -> Bool {
        guard let node = try? DerNode.parse(derSignature), node.tag == 0x30,
              let parts = try? node.children(), parts.count == 2, parts.allSatisfy({ $0.tag == 0x02 })
        else { return false }
        return curve.verify(
            digest: hash.hash(data), r: BigUInt(bytes: parts[0].unsignedInteger),
            s: BigUInt(bytes: parts[1].unsignedInteger), qx: x, qy: y)
    }
}
