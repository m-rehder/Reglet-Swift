// DEFLATE decompressor (RFC 1951): stored, fixed and dynamic Huffman blocks.

package enum DeflateInflater {
    /// Maximum decoded size accepted, to bound compression bombs.
    static let maxDecodedBytes = 256 * 1024 * 1024

    /// Decompresses a raw DEFLATE stream (no zlib/gzip wrapper).
    /// - Throws: `RegletError.validation` for malformed input.
    package static func inflate(_ data: [UInt8], limit: Int = maxDecodedBytes) throws -> [UInt8] {
        try inflate(data[...], limit: limit, stopAtLimit: false)
    }

    /// Thrown inside when `stopAtLimit` asks for the output so far once the limit is reached.
    private struct LimitReached: Error {}

    /// Decompresses a raw DEFLATE stream read in place; with `stopAtLimit` the output ends at `limit` bytes instead of
    /// failing (for a caller that needs only that many, such as the visible rows of a TIFF tile).
    package static func inflate(_ data: ArraySlice<UInt8>, limit: Int, stopAtLimit: Bool) throws -> [UInt8] {
        var reader = BitReader(data)
        var output: [UInt8] = []
        output.reserveCapacity(min(data.count * 4, limit))
        do {
            try inflateBlocks(&reader, into: &output, limit: limit, stopAtLimit: stopAtLimit)
        } catch is LimitReached {
            // The caller asked for no more than `limit` bytes.
        }
        return output
    }

    private static func inflateBlocks(_ reader: inout BitReader, into output: inout [UInt8], limit: Int, stopAtLimit: Bool) throws {
        while true {
            let isFinal = try reader.readBit() == 1
            let type = try reader.readBits(2)
            switch type {
            case 0:
                try readStored(&reader, into: &output, limit: limit, stopAtLimit: stopAtLimit)
            case 1:
                let tables = fixedTables()
                try decodeBlock(&reader, literals: tables.literals, distances: tables.distances,
                                into: &output, limit: limit, stopAtLimit: stopAtLimit)
            case 2:
                let tables = try readDynamicTables(&reader)
                try decodeBlock(&reader, literals: tables.literals, distances: tables.distances,
                                into: &output, limit: limit, stopAtLimit: stopAtLimit)
            default:
                throw RegletError.validation("Invalid DEFLATE block type.")
            }
            if isFinal {
                break
            }
        }
    }

    // MARK: - Block readers

    private static func readStored(
        _ reader: inout BitReader, into output: inout [UInt8], limit: Int, stopAtLimit: Bool
    ) throws {
        reader.alignToByteBoundary()
        let length = Int(try reader.readBits(16))
        let inverse = Int(try reader.readBits(16))
        guard length == (~inverse & 0xFFFF) else {
            throw RegletError.validation("Invalid stored block length.")
        }
        guard output.count + length <= limit else {
            guard stopAtLimit else { throw RegletError.validation("Decompressed data exceeds the limit.") }
            for _ in 0..<(limit - output.count) {
                output.append(UInt8(try reader.readBits(8)))
            }
            throw LimitReached()
        }
        for _ in 0..<length {
            output.append(UInt8(try reader.readBits(8)))
        }
    }

    private static func decodeBlock(
        _ reader: inout BitReader,
        literals: HuffmanTable,
        distances: HuffmanTable,
        into output: inout [UInt8],
        limit: Int,
        stopAtLimit: Bool
    ) throws {
        while true {
            let symbol = try literals.decode(&reader)
            if symbol < 256 {
                guard output.count < limit else {
                    if stopAtLimit { throw LimitReached() }
                    throw RegletError.validation("Decompressed data exceeds the limit.")
                }
                output.append(UInt8(symbol))
            } else if symbol == 256 {
                return
            } else {
                guard symbol >= 257, symbol <= 285 else {
                    throw RegletError.validation("Invalid DEFLATE length symbol.")
                }
                let lengthIndex = symbol - 257
                let length = DeflateTables.lengthBase[lengthIndex]
                    + Int(try reader.readBits(DeflateTables.lengthExtra[lengthIndex]))
                let distanceSymbol = try distances.decode(&reader)
                guard distanceSymbol >= 0, distanceSymbol <= 29 else {
                    throw RegletError.validation("Invalid DEFLATE distance symbol.")
                }
                let distance = DeflateTables.distanceBase[distanceSymbol]
                    + Int(try reader.readBits(DeflateTables.distanceExtra[distanceSymbol]))
                guard distance <= output.count else {
                    throw RegletError.validation("DEFLATE match refers before the output.")
                }
                guard output.count + length <= limit else {
                    guard stopAtLimit else { throw RegletError.validation("Decompressed data exceeds the limit.") }
                    let start = output.count - distance
                    for offset in 0..<(limit - output.count) {
                        output.append(output[start + offset])
                    }
                    throw LimitReached()
                }
                let start = output.count - distance
                for offset in 0..<length {
                    output.append(output[start + offset])
                }
            }
        }
    }

    // MARK: - Huffman table construction

    private static func fixedTables() -> (literals: HuffmanTable, distances: HuffmanTable) {
        (
            HuffmanTable(lengths: DeflateTables.fixedLiteralLengths()),
            HuffmanTable(lengths: DeflateTables.fixedDistanceLengths())
        )
    }

    private static func readDynamicTables(
        _ reader: inout BitReader
    ) throws -> (literals: HuffmanTable, distances: HuffmanTable) {
        let literalCount = Int(try reader.readBits(5)) + 257
        let distanceCount = Int(try reader.readBits(5)) + 1
        let codeLengthCount = Int(try reader.readBits(4)) + 4
        guard literalCount <= 286, distanceCount <= 30 else {
            throw RegletError.validation("Invalid DEFLATE table size.")
        }

        var codeLengths = [Int](repeating: 0, count: 19)
        for index in 0..<codeLengthCount {
            codeLengths[DeflateTables.codeLengthOrder[index]] = Int(try reader.readBits(3))
        }
        let codeLengthTable = HuffmanTable(lengths: codeLengths)

        var lengths = [Int](repeating: 0, count: literalCount + distanceCount)
        var index = 0
        while index < lengths.count {
            let symbol = try codeLengthTable.decode(&reader)
            switch symbol {
            case 0..<16:
                lengths[index] = symbol
                index += 1
            case 16:
                guard index > 0 else {
                    throw RegletError.validation("DEFLATE repeat with no previous length.")
                }
                let repeatCount = 3 + Int(try reader.readBits(2))
                let previous = lengths[index - 1]
                guard index + repeatCount <= lengths.count else {
                    throw RegletError.validation("DEFLATE length repeat overflows.")
                }
                for _ in 0..<repeatCount { lengths[index] = previous; index += 1 }
            case 17:
                let repeatCount = 3 + Int(try reader.readBits(3))
                guard index + repeatCount <= lengths.count else {
                    throw RegletError.validation("DEFLATE length repeat overflows.")
                }
                index += repeatCount
            case 18:
                let repeatCount = 11 + Int(try reader.readBits(7))
                guard index + repeatCount <= lengths.count else {
                    throw RegletError.validation("DEFLATE length repeat overflows.")
                }
                index += repeatCount
            default:
                throw RegletError.validation("Invalid DEFLATE code-length symbol.")
            }
        }

        let literalLengths = Array(lengths[0..<literalCount])
        let distanceLengths = Array(lengths[literalCount...])
        guard literalLengths.contains(where: { $0 > 0 }) else {
            throw RegletError.validation("DEFLATE literal table is empty.")
        }
        return (
            HuffmanTable(lengths: literalLengths),
            HuffmanTable(lengths: distanceLengths)
        )
    }
}
