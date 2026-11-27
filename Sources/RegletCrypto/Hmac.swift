/// HMAC (RFC 2104) and PBKDF2 (RFC 8018) over the hash functions of this module, and random bytes.
package enum Hmac {
    package static func compute(_ hash: HashAlgorithm, key: [UInt8], data: [UInt8]) -> [UInt8] {
        let blockSize = (hash == .sha384 || hash == .sha512) ? 128 : 64
        var keyBlock = key.count > blockSize ? hash.hash(key) : key
        keyBlock += [UInt8](repeating: 0, count: blockSize - keyBlock.count)
        let inner = hash.hash(keyBlock.map { $0 ^ 0x36 } + data)
        return hash.hash(keyBlock.map { $0 ^ 0x5C } + inner)
    }

    /// PBKDF2 with HMAC; `length` bytes of derived key.
    package static func pbkdf2(
        _ hash: HashAlgorithm, password: [UInt8], salt: [UInt8], iterations: Int, length: Int
    ) -> [UInt8] {
        var result: [UInt8] = []
        var block: UInt32 = 1
        while result.count < length {
            var u = compute(hash, key: password, data: salt + [UInt8(block >> 24), UInt8((block >> 16) & 0xFF),
                                                              UInt8((block >> 8) & 0xFF), UInt8(block & 0xFF)])
            var t = u
            if iterations > 1 {
                for _ in 1..<iterations {
                    u = compute(hash, key: password, data: u)
                    for index in t.indices { t[index] ^= u[index] }
                }
            }
            result += t
            block += 1
        }
        return Array(result.prefix(length))
    }

    /// Cryptographically secure random bytes (the system generator).
    package static func randomBytes(_ count: Int) -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
    }

    /// Constant-time comparison of equal-length byte arrays.
    package static func equal(_ left: [UInt8], _ right: [UInt8]) -> Bool {
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices { difference |= left[index] ^ right[index] }
        return difference == 0
    }
}
