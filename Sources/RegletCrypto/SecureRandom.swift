// Cryptographically secure random bytes. Swift's `SystemRandomNumberGenerator`
// is backed by the platform CSPRNG (arc4random / getrandom), so it is used
// directly rather than reimplementing one.

import Foundation

/// Cryptographically secure random bytes for PDF encryption salts, keys and IVs.
package enum SecureRandom {
    /// Returns `count` cryptographically secure random bytes.
    package static func bytes(_ count: Int) -> [UInt8] {
        precondition(count >= 0, "Byte count must not be negative.")
        var generator = SystemRandomNumberGenerator()
        var result = [UInt8]()
        result.reserveCapacity(count)
        for _ in 0..<count {
            result.append(UInt8.random(in: .min ... .max, using: &generator))
        }
        return result
    }
}
