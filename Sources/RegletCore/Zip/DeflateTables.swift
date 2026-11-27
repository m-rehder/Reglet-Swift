// DEFLATE code tables (RFC 1951, 3.2.5 / 3.2.6).

internal enum DeflateTables {
    /// Base lengths and extra bits for length symbols 257–285.
    static let lengthBase: [Int] = [
        3, 4, 5, 6, 7, 8, 9, 10,
        11, 13, 15, 17,
        19, 23, 27, 31,
        35, 43, 51, 59,
        67, 83, 99, 115,
        131, 163, 195, 227,
        258,
    ]
    static let lengthExtra: [Int] = [
        0, 0, 0, 0, 0, 0, 0, 0,
        1, 1, 1, 1,
        2, 2, 2, 2,
        3, 3, 3, 3,
        4, 4, 4, 4,
        5, 5, 5, 5,
        0,
    ]

    /// Base distances and extra bits for distance symbols 0–29.
    static let distanceBase: [Int] = [
        1, 2, 3, 4, 5, 7, 9, 13,
        17, 25, 33, 49, 65, 97, 129,
        193, 257, 385, 513, 769, 1025,
        1537, 2049, 3073, 4097, 6145,
        8193, 12289, 16385, 24577,
    ]
    static let distanceExtra: [Int] = [
        0, 0, 0, 0, 1, 1, 2, 2,
        3, 3, 4, 4, 5, 5, 6, 6,
        7, 7, 8, 8, 9, 9, 10, 10,
        11, 11, 12, 12, 13, 13,
    ]

    /// Maps a match length (3–258) to (symbol 257–285, extra bits value).
    static func lengthCode(_ length: Int) throws -> (symbol: Int, extra: Int) {
        guard (3...258).contains(length) else {
            throw RegletError.write("Invalid match length \(length).")
        }
        // Bases are strictly increasing: use the last base that is ≤ length.
        var index = lengthBase.count - 1
        while index > 0 && length < lengthBase[index] {
            index -= 1
        }
        return (257 + index, length - lengthBase[index])
    }

    /// Maps a distance (1–32768) to (symbol 0–29, extra bits value).
    static func distanceCode(_ distance: Int) throws -> (symbol: Int, extra: Int) {
        guard (1...32768).contains(distance) else {
            throw RegletError.write("Invalid match distance \(distance).")
        }
        var index = 29
        while index > 0 && distance < distanceBase[index] {
            index -= 1
        }
        let base = distanceBase[index]
        if distance < base {
            throw RegletError.write("Invalid match distance \(distance).")
        }
        return (index, distance - base)
    }

    /// Code lengths of the fixed literal/length Huffman table. The table has
    /// 288 entries: the last two symbols (286, 287) exist in the code space and
    /// must be kept so the canonical codes match RFC 1951.
    static func fixedLiteralLengths() -> [Int] {
        var lengths = [Int](repeating: 0, count: 288)
        for symbol in 0..<144 { lengths[symbol] = 8 }
        for symbol in 144..<256 { lengths[symbol] = 9 }
        for symbol in 256..<280 { lengths[symbol] = 7 }
        for symbol in 280..<288 { lengths[symbol] = 8 }
        return lengths
    }

    /// Code lengths of the fixed distance table (32 entries, all 5 bits;
    /// codes 30–31 never occur in valid data).
    static func fixedDistanceLengths() -> [Int] {
        [Int](repeating: 5, count: 32)
    }

    /// Order in which code-length code lengths are transmitted
    /// (symbols 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15).
    static let codeLengthOrder: [Int] = [
        16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
    ]
}