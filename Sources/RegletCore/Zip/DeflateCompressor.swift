// DEFLATE compressor: LZ77 (hash chain) + block-level stored/fixed/dynamic
// selection. Follows RFC 1951. Huffman codes are written most-significant bit
// first, non-Huffman extra bits least-significant bit first.

package enum DeflateCompressor {
    package static let maxMatch = 258
    package static let minMatch = 3
    package static let maxDistance = 32768
    private static let hashSize = 1 << 15
    private static let maxChain = 128

    /// Compresses data as a raw DEFLATE stream (no zlib wrapper).
    package static func compress(_ data: [UInt8]) throws -> [UInt8] {
        let writer = BitWriter()
        if data.isEmpty {
            // A single final stored block of length zero.
            writer.writeBits(1, count: 1) // BFINAL
            writer.writeBits(0, count: 2) // stored
            writer.alignToByteBoundary()
            writer.writeBits(0, count: 16) // LEN
            writer.writeBits(0xFFFF, count: 16) // NLEN
            return writer.data
        }
        var position = 0
        var isFinal = false
        while position < data.count || !isFinal {
            let end = min(position + 65535, data.count)
            isFinal = end == data.count
            let blockData = Array(data[position..<end])
            let tokens = matchAll(blockData)
            try encodeBlock(tokens, blockData, isFinal: isFinal, into: writer)
            position = end
        }
        return writer.data
    }

    // MARK: - LZ77

    /// A token: either a literal byte (length 1, distance 0) or a match
    /// (length 3–258, distance 1–32768).
    struct Token {
        var length: Int
        var distance: Int
    }

    /// Produces LZ77 tokens for `data` (at most 65535 bytes).
    static func matchAll(_ data: [UInt8]) -> [Token] {
        var tokens: [Token] = []
        tokens.reserveCapacity(data.count)
        var heads = [Int](repeating: -1, count: hashSize)
        var previous = [Int](repeating: -1, count: data.count)
        let count = data.count
        var i = 0
        while i < count {
            var bestLength = minMatch - 1
            var bestDistance = 0

            if i + 2 < count {
                let minStart = max(0, i - maxDistance)
                let hash = hash3(data, i)
                var candidate = heads[hash]
                var chain = 0
                while candidate >= minStart && chain < maxChain {
                    let maxHere = min(maxMatch, count - i)
                    var length = 0
                    while length < maxHere && data[candidate + length] == data[i + length] {
                        length += 1
                    }
                    if length > bestLength {
                        bestLength = length
                        bestDistance = i - candidate
                        if bestLength == maxMatch { break }
                    }
                    candidate = previous[candidate]
                    chain += 1
                }
                previous[i] = heads[hash]
                heads[hash] = i
            }

            if bestLength >= minMatch {
                tokens.append(Token(length: bestLength, distance: bestDistance))
                i += bestLength
            } else {
                tokens.append(Token(length: 1, distance: 0))
                i += 1
            }
        }
        return tokens
    }

    private static func hash3(_ data: [UInt8], _ index: Int) -> Int {
        let value = UInt32(data[index]) << 16
            | UInt32(data[index + 1]) << 8 | UInt32(data[index + 2])
        return Int((value &* 0x1F1F_1F1F) & (UInt32(hashSize) - 1))
    }

    // MARK: - Block encoding

    /// Encodes one block into `writer`, choosing the smallest of stored, fixed
    /// and dynamic. The candidates are measured in a scratch writer and only
    /// the winner is written, because blocks must share one bit-continuous
    /// stream.
    static func encodeBlock(
        _ tokens: [Token], _ raw: [UInt8], isFinal: Bool, into writer: BitWriter
    ) throws {
        // Frequency tables (single parallel walk over tokens and raw bytes).
        var literalFreq = [Int](repeating: 0, count: 286)
        var distanceFreq = [Int](repeating: 0, count: 30)
        var offset = 0
        for token in tokens {
            if token.length == 1 {
                literalFreq[Int(raw[offset])] += 1
                offset += 1
            } else {
                offset += token.length
                let code = try DeflateTables.lengthCode(token.length)
                literalFreq[code.symbol] += 1
                let dCode = try DeflateTables.distanceCode(token.distance)
                distanceFreq[dCode.symbol] += 1
            }
        }
        literalFreq[256] += 1 // end-of-block symbol

        let candidates: [(BitWriter) -> Void] = [
            { w in encodeStored(raw, isFinal: isFinal, into: w) },
            { w in encodeFixed(tokens, raw, isFinal: isFinal, into: w) },
            { w in
                encodeDynamic(tokens, raw, isFinal: isFinal, literalFreq: literalFreq,
                              distanceFreq: distanceFreq, into: w)
            },
        ]

        var best: ((BitWriter) -> Void)?
        var bestBits = Int.max
        for candidate in candidates {
            let scratch = BitWriter()
            candidate(scratch)
            if scratch.totalBits < bestBits {
                bestBits = scratch.totalBits
                best = candidate
            }
        }
        best?(writer)
    }

    private static func encodeStored(_ raw: [UInt8], isFinal: Bool, into writer: BitWriter) {
        writer.writeBits(isFinal ? 1 : 0, count: 1)
        writer.writeBits(0, count: 2)
        writer.alignToByteBoundary()
        let length = raw.count
        writer.writeBits(UInt32(length), count: 16)
        writer.writeBits(UInt32(0xFFFF - length), count: 16)
        writer.alignToByteBoundary()
        writer.writeRawBytes(raw)
    }

    private static func encodeFixed(
        _ tokens: [Token], _ raw: [UInt8], isFinal: Bool, into writer: BitWriter
    ) {
        writer.writeBits(isFinal ? 1 : 0, count: 1)
        writer.writeBits(1, count: 2) // fixed
        let literals = HuffmanTable(lengths: DeflateTables.fixedLiteralLengths())
        let distances = HuffmanTable(lengths: DeflateTables.fixedDistanceLengths())

        var offset = 0
        for token in tokens {
            if token.length == 1 {
                literals.encode(Int(raw[offset]), into: writer)
                offset += 1
            } else {
                emitMatch(token, literals: literals, distances: distances, into: writer)
                offset += token.length
            }
        }
        literals.encode(256, into: writer) // end of block
    }

    /// Encodes a dynamic block; falls back to a fixed block if the code lengths
    /// would exceed the DEFLATE limits.
    private static func encodeDynamic(
        _ tokens: [Token],
        _ raw: [UInt8],
        isFinal: Bool,
        literalFreq: [Int],
        distanceFreq: [Int],
        into writer: BitWriter
    ) {
        var literalLengths = HuffmanBuilder.lengths(frequencies: literalFreq) // 286
        var distanceLengths = HuffmanBuilder.lengths(frequencies: distanceFreq) // 30

        // Trim trailing unused literal (down to 257) and distance (down to 1) codes.
        var usedLiterals = 286
        while usedLiterals > 257 && literalLengths[usedLiterals - 1] == 0 {
            usedLiterals -= 1
        }
        var usedDistances = 30
        while usedDistances > 1 && distanceLengths[usedDistances - 1] == 0 {
            usedDistances -= 1
        }
        // A valid DEFLATE stream needs at least one distance code; if no match
        // occurred at all, provide a single dummy code of length 1.
        if distanceLengths.allSatisfy({ $0 == 0 }) {
            distanceLengths[0] = 1
            usedDistances = 1
        }
        literalLengths = Array(literalLengths[0..<usedLiterals])
        distanceLengths = Array(distanceLengths[0..<usedDistances])

        guard literalLengths.allSatisfy({ $0 <= 15 }), distanceLengths.allSatisfy({ $0 <= 15 }) else {
            encodeFixed(tokens, raw, isFinal: isFinal, into: writer)
            return
        }

        // Build the combined code-length run-length stream.
        let combined = literalLengths + distanceLengths
        let encodedLengths = runLengthEncode(combined)

        // Frequency of the code-length symbols (0–18).
        var clFrequencies = [Int](repeating: 0, count: 19)
        for item in encodedLengths {
            clFrequencies[item.symbol] += 1
        }
        let clLengths = HuffmanBuilder.lengths(frequencies: clFrequencies)
        guard clLengths.allSatisfy({ $0 <= 7 }) else {
            encodeFixed(tokens, raw, isFinal: isFinal, into: writer)
            return
        }

        // Determine HCLEN: highest transmitted code-length-code plus one.
        var codeLengthCount = 19
        while codeLengthCount > 4 && clLengths[DeflateTables.codeLengthOrder[codeLengthCount - 1]] == 0 {
            codeLengthCount -= 1
        }

        writer.writeBits(isFinal ? 1 : 0, count: 1)
        writer.writeBits(2, count: 2) // dynamic
        writer.writeBits(UInt32(usedLiterals - 257), count: 5) // HLIT
        writer.writeBits(UInt32(usedDistances - 1), count: 5) // HDIST
        writer.writeBits(UInt32(codeLengthCount - 4), count: 4) // HCLEN

        for index in 0..<codeLengthCount {
            writer.writeBits(UInt32(clLengths[DeflateTables.codeLengthOrder[index]]), count: 3)
        }

        let clTable = HuffmanTable(lengths: clLengths)
        for item in encodedLengths {
            clTable.encode(item.symbol, into: writer)
            if item.extraBits > 0 {
                writer.writeBits(UInt32(item.extra), count: item.extraBits)
            }
        }

        let litTable = HuffmanTable(lengths: literalLengths)
        let distTable = HuffmanTable(lengths: distanceLengths)
        // The distance table needs at least one code for a valid stream; when no
        // match occurs, add a synthetic single-code distance table.
        var offset = 0
        for token in tokens {
            if token.length == 1 {
                litTable.encode(Int(raw[offset]), into: writer)
                offset += 1
            } else {
                emitMatch(token, literals: litTable, distances: distTable, into: writer)
                offset += token.length
            }
        }
        litTable.encode(256, into: writer)
    }

    private struct LengthCode {
        let symbol: Int
        let extra: Int
        let extraBits: Int
    }

    /// Run-length encodes a combined code-length sequence using symbols 16, 17
    /// and 18, as required by the DEFLATE dynamic block header.
    private static func runLengthEncode(_ lengths: [Int]) -> [LengthCode] {
        var result: [LengthCode] = []
        var index = 0
        while index < lengths.count {
            let value = lengths[index]
            var run = 1
            while index + run < lengths.count && lengths[index + run] == value {
                run += 1
            }
            index += run

            if value == 0 {
                while run >= 3 {
                    if run >= 11 {
                        let take = min(run, 138)
                        result.append(LengthCode(symbol: 18, extra: take - 11, extraBits: 7))
                        run -= take
                    } else {
                        let take = min(run, 10)
                        result.append(LengthCode(symbol: 17, extra: take - 3, extraBits: 3))
                        run -= take
                    }
                }
                for _ in 0..<run {
                    result.append(LengthCode(symbol: 0, extra: 0, extraBits: 0))
                }
            } else {
                result.append(LengthCode(symbol: value, extra: 0, extraBits: 0))
                run -= 1
                while run >= 3 {
                    let take = min(run, 6)
                    result.append(LengthCode(symbol: 16, extra: take - 3, extraBits: 2))
                    run -= take
                }
                for _ in 0..<run {
                    result.append(LengthCode(symbol: value, extra: 0, extraBits: 0))
                }
            }
        }
        return result
    }

    /// Emits a match token. Huffman codes are packed MSB-first, the non-Huffman
    /// extra bits LSB-first (RFC 1951 §3.1.1).
    private static func emitMatch(
        _ token: Token,
        literals: HuffmanTable,
        distances: HuffmanTable,
        into writer: BitWriter
    ) {
        let code = try! DeflateTables.lengthCode(token.length)
        literals.encode(code.symbol, into: writer)
        writer.writeBits(UInt32(code.extra), count: DeflateTables.lengthExtra[code.symbol - 257])
        let dCode = try! DeflateTables.distanceCode(token.distance)
        distances.encode(dCode.symbol, into: writer)
        writer.writeBits(UInt32(dCode.extra), count: DeflateTables.distanceExtra[dCode.symbol])
    }
}