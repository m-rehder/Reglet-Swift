// RC4 (used only for legacy PDF encryption revisions R2–R4) and AES-128/256 in
// CBC and ECB modes (FIPS 197). Pure Swift, no platform crypto.

import Foundation

/// Errors from the symmetric primitives when decrypting foreign data.
package enum CryptoError: Error, Equatable, CustomStringConvertible, Sendable {
    /// The input length is not a multiple of the AES block size.
    case notBlockAligned
    /// The PKCS#7 padding is malformed.
    case invalidPadding
    /// The key size is not 16 or 32 bytes.
    case invalidKeySize(Int)

    public var description: String {
        switch self {
        case .notBlockAligned: return "AES input is not block-aligned."
        case .invalidPadding: return "Invalid PKCS#7 padding."
        case let .invalidKeySize(size): return "Invalid AES key size \(size); expected 16 or 32 bytes."
        }
    }
}

/// The RC4 stream cipher (symmetric: the same call encrypts and decrypts).
package enum RC4 {
    package static func apply(_ key: [UInt8], _ data: [UInt8]) -> [UInt8] {
        precondition(!key.isEmpty, "RC4 requires a non-empty key.")
        var state = (0...255).map(UInt8.init)
        var j = 0
        for i in 0..<256 {
            j = (j + Int(state[i]) + Int(key[i % key.count])) & 0xFF
            state.swapAt(i, j)
        }

        var output = [UInt8]()
        output.reserveCapacity(data.count)
        var i = 0
        j = 0
        for byte in data {
            i = (i + 1) & 0xFF
            j = (j + Int(state[i])) & 0xFF
            state.swapAt(i, j)
            let k = state[(Int(state[i]) + Int(state[j])) & 0xFF]
            output.append(byte ^ k)
        }
        return output
    }
}

/// AES block size in bytes.
let aesBlockSize = 16

/// AES-128/256 with CBC and ECB modes. Keys of 16 or 32 bytes are supported.
package enum AES {
    /// CBC encryption. `iv` must be 16 bytes; `padding` decides the final block.
    package static func encryptCBC(
        key: [UInt8], iv: [UInt8], plaintext: [UInt8], padding: Padding
    ) throws -> [UInt8] {
        precondition(iv.count == aesBlockSize, "IV must be 16 bytes.")
        let input: [UInt8]
        switch padding {
        case .none:
            guard plaintext.count % aesBlockSize == 0 else { throw CryptoError.notBlockAligned }
            input = plaintext
        case .pkcs7:
            let pad = aesBlockSize - (plaintext.count % aesBlockSize)
            input = plaintext + [UInt8](repeating: UInt8(pad), count: pad)
        }

        let schedule = try KeySchedule(key: key)
        var output = [UInt8]()
        output.reserveCapacity(input.count)
        var previous = iv
        for start in stride(from: 0, to: input.count, by: aesBlockSize) {
            var block = Array(input[start..<(start + aesBlockSize)])
            for index in 0..<aesBlockSize { block[index] ^= previous[index] }
            let encrypted = schedule.encryptBlock(block)
            output.append(contentsOf: encrypted)
            previous = encrypted
        }
        return output
    }

    /// CBC decryption. `iv` must be 16 bytes.
    package static func decryptCBC(
        key: [UInt8], iv: [UInt8], ciphertext: [UInt8], padding: Padding
    ) throws -> [UInt8] {
        precondition(iv.count == aesBlockSize, "IV must be 16 bytes.")
        guard ciphertext.count % aesBlockSize == 0 else {
            throw CryptoError.notBlockAligned
        }
        let schedule = try KeySchedule(key: key)
        var output = [UInt8]()
        output.reserveCapacity(ciphertext.count)
        var previous = iv
        for start in stride(from: 0, to: ciphertext.count, by: aesBlockSize) {
            let block = Array(ciphertext[start..<(start + aesBlockSize)])
            var decrypted = schedule.decryptBlock(block)
            for index in 0..<aesBlockSize { decrypted[index] ^= previous[index] }
            output.append(contentsOf: decrypted)
            previous = block
        }
        switch padding {
        case .none:
            return output
        case .pkcs7:
            guard let last = output.last, last >= 1, Int(last) <= aesBlockSize,
                  output.count >= Int(last), output.suffix(Int(last)).allSatisfy({ $0 == last }) else {
                throw CryptoError.invalidPadding
            }
            return Array(output.dropLast(Int(last)))
        }
    }

    /// ECB encryption (used for the PDF `/Perms` entry).
    package static func encryptECB(key: [UInt8], plaintext: [UInt8]) throws -> [UInt8] {
        guard plaintext.count % aesBlockSize == 0 else { throw CryptoError.notBlockAligned }
        let schedule = try KeySchedule(key: key)
        var output = [UInt8]()
        output.reserveCapacity(plaintext.count)
        for start in stride(from: 0, to: plaintext.count, by: aesBlockSize) {
            output.append(contentsOf: schedule.encryptBlock(Array(plaintext[start..<(start + aesBlockSize)])))
        }
        return output
    }

    /// ECB decryption.
    package static func decryptECB(key: [UInt8], ciphertext: [UInt8]) throws -> [UInt8] {
        guard ciphertext.count % aesBlockSize == 0 else {
            throw CryptoError.notBlockAligned
        }
        let schedule = try KeySchedule(key: key)
        var output = [UInt8]()
        output.reserveCapacity(ciphertext.count)
        for start in stride(from: 0, to: ciphertext.count, by: aesBlockSize) {
            output.append(contentsOf: schedule.decryptBlock(Array(ciphertext[start..<(start + aesBlockSize)])))
        }
        return output
    }

    /// Block padding scheme.
    package enum Padding: Sendable {
        /// No padding; the input must already be block-aligned.
        case none
        /// PKCS#7 padding.
        case pkcs7
    }
}

/// The AES key schedule (FIPS 197, section 5.2) and block transforms.
struct KeySchedule {
    private let roundKeys: [[UInt8]]
    private let rounds: Int

    init(key: [UInt8]) throws {
        switch key.count {
        case 16: rounds = 10
        case 32: rounds = 14
        default:
            throw CryptoError.invalidKeySize(key.count)
        }

        let nk = key.count / 4
        let totalWords = 4 * (rounds + 1)
        var words = [[UInt8]]()
        for index in 0..<nk {
            words.append(Array(key[(index * 4)..<(index * 4 + 4)]))
        }

        var rcon: UInt8 = 1
        for index in nk..<totalWords {
            var temp = words[index - 1]
            if index % nk == 0 {
                temp = Self.subWord(Self.rotWord(temp))
                temp[0] ^= rcon
                rcon = Self.xtime(rcon)
            } else if nk > 6 && index % nk == 4 {
                temp = Self.subWord(temp)
            }
            words.append(zip(words[index - nk], temp).map(^))
        }

        self.roundKeys = words
    }

    func encryptBlock(_ input: [UInt8]) -> [UInt8] {
        var state = input
        addRoundKey(&state, 0)
        for round in 1..<rounds {
            subBytes(&state)
            shiftRows(&state)
            mixColumns(&state)
            addRoundKey(&state, round)
        }
        subBytes(&state)
        shiftRows(&state)
        addRoundKey(&state, rounds)
        return state
    }

    func decryptBlock(_ input: [UInt8]) -> [UInt8] {
        var state = input
        addRoundKey(&state, rounds)
        for round in stride(from: rounds - 1, through: 1, by: -1) {
            invShiftRows(&state)
            invSubBytes(&state)
            addRoundKey(&state, round)
            invMixColumns(&state)
        }
        invShiftRows(&state)
        invSubBytes(&state)
        addRoundKey(&state, 0)
        return state
    }

    // MARK: - Round operations

    private func addRoundKey(_ state: inout [UInt8], _ round: Int) {
        for column in 0..<4 {
            let key = roundKeys[round * 4 + column]
            for row in 0..<4 {
                state[column * 4 + row] ^= key[row]
            }
        }
    }

    private func subBytes(_ state: inout [UInt8]) {
        for index in 0..<16 { state[index] = Self.sbox[Int(state[index])] }
    }

    private func invSubBytes(_ state: inout [UInt8]) {
        for index in 0..<16 { state[index] = Self.invSbox[Int(state[index])] }
    }

    private func shiftRows(_ state: inout [UInt8]) {
        // The state is column-major: state[column * 4 + row].
        var copy = state
        for row in 1..<4 {
            for column in 0..<4 {
                copy[column * 4 + row] = state[((column + row) % 4) * 4 + row]
            }
        }
        state = copy
    }

    private func invShiftRows(_ state: inout [UInt8]) {
        var copy = state
        for row in 1..<4 {
            for column in 0..<4 {
                copy[((column + row) % 4) * 4 + row] = state[column * 4 + row]
            }
        }
        state = copy
    }

    private func mixColumns(_ state: inout [UInt8]) {
        for column in 0..<4 {
            let offset = column * 4
            let a0 = state[offset], a1 = state[offset + 1]
            let a2 = state[offset + 2], a3 = state[offset + 3]
            state[offset] = Self.xtime(a0) ^ (Self.xtime(a1) ^ a1) ^ a2 ^ a3
            state[offset + 1] = a0 ^ Self.xtime(a1) ^ (Self.xtime(a2) ^ a2) ^ a3
            state[offset + 2] = a0 ^ a1 ^ Self.xtime(a2) ^ (Self.xtime(a3) ^ a3)
            state[offset + 3] = (Self.xtime(a0) ^ a0) ^ a1 ^ a2 ^ Self.xtime(a3)
        }
    }

    private func invMixColumns(_ state: inout [UInt8]) {
        for column in 0..<4 {
            let offset = column * 4
            let a0 = state[offset], a1 = state[offset + 1]
            let a2 = state[offset + 2], a3 = state[offset + 3]
            state[offset] = Self.mul(a0, 0x0e) ^ Self.mul(a1, 0x0b) ^ Self.mul(a2, 0x0d) ^ Self.mul(a3, 0x09)
            state[offset + 1] = Self.mul(a0, 0x09) ^ Self.mul(a1, 0x0e) ^ Self.mul(a2, 0x0b) ^ Self.mul(a3, 0x0d)
            state[offset + 2] = Self.mul(a0, 0x0d) ^ Self.mul(a1, 0x09) ^ Self.mul(a2, 0x0e) ^ Self.mul(a3, 0x0b)
            state[offset + 3] = Self.mul(a0, 0x0b) ^ Self.mul(a1, 0x0d) ^ Self.mul(a2, 0x09) ^ Self.mul(a3, 0x0e)
        }
    }

    // MARK: - Helpers

    private static func rotWord(_ word: [UInt8]) -> [UInt8] {
        [word[1], word[2], word[3], word[0]]
    }

    private static func subWord(_ word: [UInt8]) -> [UInt8] {
        word.map { sbox[Int($0)] }
    }

    private static func xtime(_ value: UInt8) -> UInt8 {
        (value << 1) ^ ((value & 0x80) != 0 ? 0x1B : 0)
    }

    private static func mul(_ a: UInt8, _ b: UInt8) -> UInt8 {
        var result: UInt8 = 0
        var x = a
        var y = b
        while y != 0 {
            if (y & 1) != 0 { result ^= x }
            x = xtime(x)
            y >>= 1
        }
        return result
    }

    static let sbox: [UInt8] = [
        0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
        0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
        0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
        0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
        0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
        0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
        0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
        0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
        0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
        0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
        0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
        0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
        0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
        0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
        0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
        0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
    ]

    static let invSbox: [UInt8] = [
        0x52, 0x09, 0x6a, 0xd5, 0x30, 0x36, 0xa5, 0x38, 0xbf, 0x40, 0xa3, 0x9e, 0x81, 0xf3, 0xd7, 0xfb,
        0x7c, 0xe3, 0x39, 0x82, 0x9b, 0x2f, 0xff, 0x87, 0x34, 0x8e, 0x43, 0x44, 0xc4, 0xde, 0xe9, 0xcb,
        0x54, 0x7b, 0x94, 0x32, 0xa6, 0xc2, 0x23, 0x3d, 0xee, 0x4c, 0x95, 0x0b, 0x42, 0xfa, 0xc3, 0x4e,
        0x08, 0x2e, 0xa1, 0x66, 0x28, 0xd9, 0x24, 0xb2, 0x76, 0x5b, 0xa2, 0x49, 0x6d, 0x8b, 0xd1, 0x25,
        0x72, 0xf8, 0xf6, 0x64, 0x86, 0x68, 0x98, 0x16, 0xd4, 0xa4, 0x5c, 0xcc, 0x5d, 0x65, 0xb6, 0x92,
        0x6c, 0x70, 0x48, 0x50, 0xfd, 0xed, 0xb9, 0xda, 0x5e, 0x15, 0x46, 0x57, 0xa7, 0x8d, 0x9d, 0x84,
        0x90, 0xd8, 0xab, 0x00, 0x8c, 0xbc, 0xd3, 0x0a, 0xf7, 0xe4, 0x58, 0x05, 0xb8, 0xb3, 0x45, 0x06,
        0xd0, 0x2c, 0x1e, 0x8f, 0xca, 0x3f, 0x0f, 0x02, 0xc1, 0xaf, 0xbd, 0x03, 0x01, 0x13, 0x8a, 0x6b,
        0x3a, 0x91, 0x11, 0x41, 0x4f, 0x67, 0xdc, 0xea, 0x97, 0xf2, 0xcf, 0xce, 0xf0, 0xb4, 0xe6, 0x73,
        0x96, 0xac, 0x74, 0x22, 0xe7, 0xad, 0x35, 0x85, 0xe2, 0xf9, 0x37, 0xe8, 0x1c, 0x75, 0xdf, 0x6e,
        0x47, 0xf1, 0x1a, 0x71, 0x1d, 0x29, 0xc5, 0x89, 0x6f, 0xb7, 0x62, 0x0e, 0xaa, 0x18, 0xbe, 0x1b,
        0xfc, 0x56, 0x3e, 0x4b, 0xc6, 0xd2, 0x79, 0x20, 0x9a, 0xdb, 0xc0, 0xfe, 0x78, 0xcd, 0x5a, 0xf4,
        0x1f, 0xdd, 0xa8, 0x33, 0x88, 0x07, 0xc7, 0x31, 0xb1, 0x12, 0x10, 0x59, 0x27, 0x80, 0xec, 0x5f,
        0x60, 0x51, 0x7f, 0xa9, 0x19, 0xb5, 0x4a, 0x0d, 0x2d, 0xe5, 0x7a, 0x9f, 0x93, 0xc9, 0x9c, 0xef,
        0xa0, 0xe0, 0x3b, 0x4d, 0xae, 0x2a, 0xf5, 0xb0, 0xc8, 0xeb, 0xbb, 0x3c, 0x83, 0x53, 0x99, 0x61,
        0x17, 0x2b, 0x04, 0x7e, 0xba, 0x77, 0xd6, 0x26, 0xe1, 0x69, 0x14, 0x63, 0x55, 0x21, 0x0c, 0x7d,
    ]
}
