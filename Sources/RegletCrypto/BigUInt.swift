// Unsigned big integers for the public-key checks (RSA, ECDSA). Not constant-time: only public
// values (signatures, public keys) go through it, never a secret.

package struct BigUInt: Equatable, Comparable, Sendable {
    /// Little-endian 32-bit limbs without leading zero limbs.
    private(set) var limbs: [UInt32]

    package init(_ value: UInt64 = 0) {
        limbs = [UInt32(truncatingIfNeeded: value), UInt32(truncatingIfNeeded: value >> 32)]
        normalize()
    }

    /// Big-endian bytes.
    package init(bytes: [UInt8]) {
        limbs = []
        var index = bytes.count
        while index > 0 {
            var limb: UInt32 = 0
            for shift in 0..<4 where index - 1 - shift >= 0 {
                limb |= UInt32(bytes[index - 1 - shift]) << UInt32(8 * shift)
            }
            limbs.append(limb)
            index -= 4
        }
        normalize()
    }

    package init?(hex: String) {
        var bytes: [UInt8] = []
        var digits = Array(hex.utf8)
        if digits.count % 2 == 1 { digits.insert(UInt8(ascii: "0"), at: 0) }
        for i in stride(from: 0, to: digits.count, by: 2) {
            guard let high = Self.nibble(digits[i]), let low = Self.nibble(digits[i + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        self.init(bytes: bytes)
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 97...102: return c - 87
        case 65...70: return c - 55
        default: return nil
        }
    }

    private mutating func normalize() {
        while let last = limbs.last, last == 0 { limbs.removeLast() }
    }

    package var isZero: Bool { limbs.isEmpty }
    package var isOdd: Bool { (limbs.first ?? 0) & 1 == 1 }

    package var bitWidth: Int {
        guard let last = limbs.last else { return 0 }
        return (limbs.count - 1) * 32 + (32 - last.leadingZeroBitCount)
    }

    package func bit(_ index: Int) -> Bool {
        let limb = index / 32
        return limb < limbs.count && (limbs[limb] >> UInt32(index % 32)) & 1 == 1
    }

    /// Big-endian bytes, left-padded with zeros to `count` (or minimal when `count` is nil).
    package func bytes(count: Int? = nil) -> [UInt8] {
        var out: [UInt8] = []
        for limb in limbs {
            for shift in 0..<4 { out.append(UInt8((limb >> UInt32(8 * shift)) & 0xFF)) }
        }
        while let last = out.last, last == 0 { out.removeLast() }
        if let count {
            while out.count < count { out.append(0) }
            if out.count > count { out = Array(out.prefix(count)) }
        }
        return out.reversed()
    }

    package static func < (a: BigUInt, b: BigUInt) -> Bool { compare(a, b) < 0 }

    private static func compare(_ a: BigUInt, _ b: BigUInt) -> Int {
        if a.limbs.count != b.limbs.count { return a.limbs.count < b.limbs.count ? -1 : 1 }
        for i in stride(from: a.limbs.count - 1, through: 0, by: -1) where a.limbs[i] != b.limbs[i] {
            return a.limbs[i] < b.limbs[i] ? -1 : 1
        }
        return 0
    }

    package static func + (a: BigUInt, b: BigUInt) -> BigUInt {
        var result = BigUInt()
        var carry: UInt64 = 0
        for i in 0..<max(a.limbs.count, b.limbs.count) {
            let sum = UInt64(i < a.limbs.count ? a.limbs[i] : 0) + UInt64(i < b.limbs.count ? b.limbs[i] : 0) + carry
            result.limbs.append(UInt32(truncatingIfNeeded: sum))
            carry = sum >> 32
        }
        if carry > 0 { result.limbs.append(UInt32(carry)) }
        return result
    }

    /// `a - b`; requires `a >= b`.
    package static func - (a: BigUInt, b: BigUInt) -> BigUInt {
        precondition(a >= b, "BigUInt underflow")
        var result = BigUInt()
        var borrow: Int64 = 0
        for i in 0..<a.limbs.count {
            var diff = Int64(a.limbs[i]) - Int64(i < b.limbs.count ? b.limbs[i] : 0) - borrow
            if diff < 0 { diff += 1 << 32; borrow = 1 } else { borrow = 0 }
            result.limbs.append(UInt32(diff))
        }
        result.normalize()
        return result
    }

    package static func * (a: BigUInt, b: BigUInt) -> BigUInt {
        if a.isZero || b.isZero { return BigUInt() }
        var out = [UInt32](repeating: 0, count: a.limbs.count + b.limbs.count)
        for i in 0..<a.limbs.count {
            var carry: UInt64 = 0
            let x = UInt64(a.limbs[i])
            for j in 0..<b.limbs.count {
                let t = x * UInt64(b.limbs[j]) + UInt64(out[i + j]) + carry
                out[i + j] = UInt32(truncatingIfNeeded: t)
                carry = t >> 32
            }
            out[i + b.limbs.count] = UInt32(carry)
        }
        var result = BigUInt()
        result.limbs = out
        result.normalize()
        return result
    }

    package static func << (a: BigUInt, shift: Int) -> BigUInt {
        if a.isZero { return a }
        let limbShift = shift / 32, bitShift = UInt32(shift % 32)
        var out = [UInt32](repeating: 0, count: limbShift)
        var carry: UInt32 = 0
        for limb in a.limbs {
            out.append(bitShift == 0 ? limb : (limb << bitShift) | carry)
            carry = bitShift == 0 ? 0 : limb >> (32 - bitShift)
        }
        if carry > 0 { out.append(carry) }
        var result = BigUInt()
        result.limbs = out
        return result
    }

    package static func >> (a: BigUInt, shift: Int) -> BigUInt {
        let limbShift = shift / 32, bitShift = UInt32(shift % 32)
        if limbShift >= a.limbs.count { return BigUInt() }
        var out: [UInt32] = []
        for i in limbShift..<a.limbs.count {
            var limb = a.limbs[i] >> bitShift
            if bitShift > 0, i + 1 < a.limbs.count { limb |= a.limbs[i + 1] << (32 - bitShift) }
            out.append(limb)
        }
        var result = BigUInt()
        result.limbs = out
        result.normalize()
        return result
    }

    /// Quotient and remainder (Knuth, algorithm D).
    package func divMod(_ divisor: BigUInt) -> (quotient: BigUInt, remainder: BigUInt) {
        precondition(!divisor.isZero, "division by zero")
        if self < divisor { return (BigUInt(), self) }
        if divisor.limbs.count == 1 {
            let d = UInt64(divisor.limbs[0])
            var q = [UInt32](repeating: 0, count: limbs.count)
            var rem: UInt64 = 0
            for i in stride(from: limbs.count - 1, through: 0, by: -1) {
                let cur = rem << 32 | UInt64(limbs[i])
                q[i] = UInt32(cur / d)
                rem = cur % d
            }
            var quotient = BigUInt()
            quotient.limbs = q
            quotient.normalize()
            return (quotient, BigUInt(rem))
        }
        let shift = divisor.limbs.last!.leadingZeroBitCount
        let v = (divisor << shift).limbs
        var u = (self << shift).limbs
        if u.count == limbs.count { u.append(0) }
        let n = v.count, m = u.count - n
        var q = [UInt32](repeating: 0, count: m)
        let base: UInt64 = 1 << 32
        for j in stride(from: m - 1, through: 0, by: -1) {
            let top = UInt64(u[j + n]) << 32 | UInt64(u[j + n - 1])
            var qhat = top / UInt64(v[n - 1])
            var rhat = top % UInt64(v[n - 1])
            while qhat >= base || qhat * UInt64(v[n - 2]) > (rhat << 32 | UInt64(u[j + n - 2])) {
                qhat -= 1
                rhat += UInt64(v[n - 1])
                if rhat >= base { break }
            }
            var borrow: Int64 = 0
            var carry: UInt64 = 0
            for i in 0..<n {
                let p = qhat * UInt64(v[i]) + carry
                carry = p >> 32
                let t = Int64(u[i + j]) - borrow - Int64(p & 0xFFFF_FFFF)
                u[i + j] = UInt32(truncatingIfNeeded: t)
                borrow = t < 0 ? 1 : 0
            }
            let t = Int64(u[j + n]) - borrow - Int64(carry)
            u[j + n] = UInt32(truncatingIfNeeded: t)
            if t < 0 {
                qhat -= 1
                var c: UInt64 = 0
                for i in 0..<n {
                    let s = UInt64(u[i + j]) + UInt64(v[i]) + c
                    u[i + j] = UInt32(truncatingIfNeeded: s)
                    c = s >> 32
                }
                u[j + n] = UInt32(truncatingIfNeeded: UInt64(u[j + n]) + c)
            }
            q[j] = UInt32(truncatingIfNeeded: qhat)
        }
        var quotient = BigUInt()
        quotient.limbs = q
        quotient.normalize()
        var remainder = BigUInt()
        remainder.limbs = Array(u.prefix(n))
        remainder.normalize()
        return (quotient, remainder >> shift)
    }

    package static func % (a: BigUInt, b: BigUInt) -> BigUInt { a.divMod(b).remainder }

    package func modMul(_ other: BigUInt, _ modulus: BigUInt) -> BigUInt { (self * other) % modulus }

    package func modPow(_ exponent: BigUInt, _ modulus: BigUInt) -> BigUInt {
        var result = BigUInt(1) % modulus
        let base = self % modulus
        for i in stride(from: exponent.bitWidth - 1, through: 0, by: -1) {
            result = result.modMul(result, modulus)
            if exponent.bit(i) { result = result.modMul(base, modulus) }
        }
        return result
    }

    /// The inverse modulo a prime (Fermat).
    package func modInverse(primeModulus p: BigUInt) -> BigUInt { modPow(p - BigUInt(2), p) }
}
