// DEFLATE codec (RFC 1951) building blocks: CRC32, bit IO, canonical Huffman.

/// IEEE 802.3 CRC32 as used by the ZIP container.
internal enum Crc32 {
    private static let table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) == 1 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
            table[i] = c
        }
        return table
    }()

    static func checksum(_ data: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

// MARK: - Bit IO

/// Bit reader for DEFLATE streams: bits are consumed least significant first.
internal struct BitReader {
    // A slice, so a stream inside a larger buffer is read in place.
    private var data: ArraySlice<UInt8>
    private var byteOffset = 0
    private var bitOffset = 0

    init(_ data: [UInt8]) {
        self.data = data[...]
    }

    init(_ data: ArraySlice<UInt8>) {
        self.data = data
    }

    var isAtEnd: Bool { byteOffset >= data.count }

    /// Reads one bit.
    mutating func readBit() throws -> UInt32 {
        if byteOffset >= data.count {
            throw RegletError.write("Truncated DEFLATE stream.")
        }
        let bit = UInt32(data[data.startIndex + byteOffset] >> bitOffset) & 1
        bitOffset += 1
        if bitOffset == 8 {
            bitOffset = 0
            byteOffset += 1
        }
        return bit
    }

    /// Reads `count` bits (LSB first) into an integer.
    mutating func readBits(_ count: Int) throws -> UInt32 {
        var value: UInt32 = 0
        for i in 0..<count {
            value |= try readBit() << i
        }
        return value
    }

    /// Discards bits until the next byte boundary.
    mutating func alignToByteBoundary() {
        if bitOffset != 0 {
            bitOffset = 0
            byteOffset += 1
        }
    }
}

/// Bit writer: bits are written least significant first.
internal final class BitWriter {
    private var bytes: [UInt8] = []
    private var pending: UInt32 = 0
    private var bitCount = 0

    var data: [UInt8] {
        var result = bytes
        if bitCount > 0 {
            result.append(UInt8(pending & 0xFF))
        }
        return result
    }

    var byteLength: Int { bytes.count + (bitCount > 0 ? 1 : 0) }

    /// Number of bits written (for size comparison between encodings).
    var totalBits: Int { bytes.count * 8 + bitCount }

    func writeBits(_ value: UInt32, count: Int) {
        pending |= value << bitCount
        bitCount += count
        while bitCount >= 8 {
            bytes.append(UInt8(pending & 0xFF))
            pending >>= 8
            bitCount -= 8
        }
    }

    /// Appends raw bytes; only valid at a byte boundary.
    func writeRawBytes(_ raw: [UInt8]) {
        precondition(bitCount == 0, "Raw bytes require a byte boundary.")
        bytes.append(contentsOf: raw)
    }

    /// Writes bits most-significant-bit first (for DEFLATE extra bits).
    func writeBitsMSBFirst(_ value: UInt32, count: Int) {
        var reversed: UInt32 = 0
        for i in 0..<count {
            reversed |= ((value >> i) & 1) << (count - 1 - i)
        }
        writeBits(reversed, count: count)
    }

    func alignToByteBoundary() {
        if bitCount > 0 {
            bytes.append(UInt8(pending & 0xFF))
            pending = 0
            bitCount = 0
        }
    }
}

// MARK: - Huffman tables

/// Canonical Huffman table (RFC 1951, 3.2.2) built from code lengths.
internal struct HuffmanTable {
    /// Code length per symbol; 0 means unused.
    let lengths: [Int]
    /// Canonical code per symbol (valid only where lengths[symbol] > 0).
    private let codes: [UInt32]
    /// Symbols grouped by code length for decoding.
    private let symbolsByLength: [[Int]]

    init(lengths: [Int]) {
        self.lengths = lengths
        var blCount = [Int](repeating: 0, count: 16)
        for length in lengths where length > 0 {
            precondition(length <= 15, "Huffman code length must be 15 or less.")
            blCount[length] += 1
        }
        // Canonical code assignment.
        var code: UInt32 = 0
        var nextCode = [UInt32](repeating: 0, count: 16)
        for bits in 1..<15 {
            code = (code + UInt32(blCount[bits])) << 1
            nextCode[bits + 1] = code
        }
        var builtCodes = [UInt32](repeating: 0, count: lengths.count)
        for (symbol, length) in lengths.enumerated() where length > 0 {
            builtCodes[symbol] = nextCode[length]
            nextCode[length] += 1
        }
        self.codes = builtCodes

        var buckets = [[Int]](repeating: [], count: 16)
        for (symbol, length) in lengths.enumerated() where length > 0 {
            buckets[length].append(symbol)
        }
        self.symbolsByLength = buckets
    }

    /// Decodes one symbol; the first bit read is the MSB of the code.
    func decode(_ reader: inout BitReader) throws -> Int {
        var code: UInt32 = 0
        var first: UInt32 = 0
        for length in 1...15 {
            let bit = try reader.readBit()
            code = (code << 1) | bit
            let count = UInt32(symbolsByLength[length].count)
            if code < first + count {
                return symbolsByLength[length][Int(code - first)]
            }
            first = (first + count) << 1
        }
        throw RegletError.write("Overlong DEFLATE Huffman code.")
    }

    /// Encodes one symbol. Huffman codes are transmitted most-significant bit
    /// first (RFC 1951 §3.1.1), matching `decode`.
    func encode(_ symbol: Int, into writer: BitWriter) {
        writer.writeBitsMSBFirst(codes[symbol], count: lengths[symbol])
    }
}

/// Builds Huffman code lengths from frequencies by pairwise merging of the
/// two smallest nodes (classic Huffman). The result may exceed the DEFLATE
/// 15-bit limit for pathological inputs; callers choose a different block type
/// in that case.
internal enum HuffmanBuilder {
    static func lengths(frequencies: [Int]) -> [Int] {
        let n = frequencies.count
        var result = [Int](repeating: 0, count: n)
        var leaves: [Int] = []
        for (symbol, freq) in frequencies.enumerated() where freq > 0 {
            leaves.append(symbol)
        }
        if leaves.isEmpty {
            return result
        }
        if leaves.count == 1 {
            result[leaves[0]] = 1
            return result
        }

        // Node arrays: frequencies plus child links; a leaf has `leaf >= 0`.
        var freq = leaves.map { frequencies[$0] }
        var left = [Int](repeating: -1, count: leaves.count)
        var right = [Int](repeating: -1, count: leaves.count)
        var leaf = leaves
        var alive = [Bool](repeating: true, count: leaves.count)

        // Repeatedly merge the two smallest alive nodes (O(n²), fine for ≤286).
        while true {
            var a = -1
            var b = -1
            for i in freq.indices where alive[i] {
                if a == -1 || freq[i] < freq[a] {
                    b = a
                    a = i
                } else if b == -1 || freq[i] < freq[b] {
                    b = i
                }
            }
            if b == -1 {
                break
            }
            alive[a] = false
            alive[b] = false
            freq.append(freq[a] + freq[b])
            left.append(a)
            right.append(b)
            leaf.append(-1)
            alive.append(true)
        }

        // Depth-first walk from the root (the last created node).
        let root = freq.count - 1
        var stack: [(node: Int, depth: Int)] = [(root, 0)]
        while let (node, depth) = stack.popLast() {
            if leaf[node] >= 0 {
                result[leaf[node]] = depth
            } else {
                stack.append((left[node], depth + 1))
                stack.append((right[node], depth + 1))
            }
        }
        return result
    }
}