import RegletCore

/// A filter to apply to a stream, with an optional `/DecodeParms` dictionary.
package struct PdfFilter {
    package let name: String
    package let params: PdfDictionary?

    init(_ name: String, _ params: PdfDictionary?) {
        self.name = name
        self.params = params
    }
}

/// Applies PDF stream filters: FlateDecode, LZWDecode, ASCII85Decode,
/// ASCIIHexDecode and RunLengthDecode. For FlateDecode and LZWDecode the
/// `/DecodeParms` predictor (TIFF 2 and PNG 10–15) is applied. Image filters
/// (DCT, JPX, CCITT) are clearly rejected.
package enum PdfStreamFilters {
    package static func decode(_ data: [UInt8], _ filters: [PdfFilter]) throws -> [UInt8] {
        var result = data
        for filter in filters {
            switch filter.name {
            case "FlateDecode", "Fl":
                result = try predictor(try inflate(result), filter.params)
            case "LZWDecode", "LZW":
                result = try predictor(try lzw(result, try earlyChange(filter.params)), filter.params)
            case "ASCII85Decode", "A85":
                result = try ascii85(result)
            case "ASCIIHexDecode", "AHx":
                result = try asciiHex(result)
            case "RunLengthDecode", "RL":
                result = try runLength(result)
            default:
                throw RegletError.unsupported(
                    "PDF filter '\(filter.name)' is not supported when reading.")
            }
            try ReaderGuard.checkDecodedLength(result.count, "PDF-Stream")
        }
        return result
    }

    /// Inflates a zlib-framed stream (RFC 1950). The two-byte header and the
    /// four-byte Adler-32 trailer are stripped before the raw DEFLATE inflater.
    private static func inflate(_ data: [UInt8]) throws -> [UInt8] {
        // zlib header: the low nibble of CMF must be 8 (deflate). Like .NET's
        // `ZLibStream`, a missing/invalid frame is a validation error.
        guard data.count >= 6, data[0] & 0x0F == 8, (data[0] >> 4) <= 7 else {
            throw RegletError.validation("PDF stream is corrupted (FlateDecode).")
        }
        var start = 2
        if data[1] & 0x20 != 0 { start += 4 } // FDICT: 4-byte dictionary id
        let end = data.count - 4
        guard end >= start else {
            throw RegletError.validation("PDF stream is corrupted (FlateDecode).")
        }
        do {
            return try DeflateInflater.inflate(Array(data[start..<end]))
        } catch {
            throw RegletError.validation("PDF stream is corrupted (FlateDecode).")
        }
    }

    private static func asciiHex(_ data: [UInt8]) throws -> [UInt8] {
        var hex: [UInt8] = []
        for value in data {
            if value == UInt8(ascii: ">") { break }
            if PdfLexer.hexValue(value) != nil { hex.append(value) }
        }
        if hex.count % 2 != 0 { hex.append(UInt8(ascii: "0")) }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = 0
        while index < hex.count {
            guard let high = PdfLexer.hexValue(hex[index]),
                  let low = PdfLexer.hexValue(hex[index + 1]) else {
                throw RegletError.validation("Invalid character in PDF hex stream.")
            }
            bytes.append(UInt8((high << 4) | low))
            index += 2
        }
        return bytes
    }

    private static func ascii85(_ data: [UInt8]) throws -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(data.count)
        var tuple = [Int](repeating: 0, count: 5)
        var count = 0

        for value in data {
            if value == 0 || value == 9 || value == 10 || value == 12 || value == 13 || value == 32 {
                continue
            }
            if value == UInt8(ascii: "~") { break }
            if value == UInt8(ascii: "z"), count == 0 {
                output.append(contentsOf: [0, 0, 0, 0])
                try ReaderGuard.checkDecodedLength(output.count, "PDF-Stream (ASCII85Decode)")
                continue
            }
            if value < UInt8(ascii: "!") || value > UInt8(ascii: "u") {
                throw RegletError.validation("Invalid character in ASCII85 stream.")
            }
            tuple[count] = Int(value - UInt8(ascii: "!"))
            count += 1
            if count == 5 {
                writeAscii85Tuple(&output, tuple, 4)
                count = 0
            }
        }

        if count > 0 {
            for index in count..<5 { tuple[index] = 84 }
            writeAscii85Tuple(&output, tuple, count - 1)
        }
        return output
    }

    private static func writeAscii85Tuple(_ output: inout [UInt8], _ tuple: [Int], _ byteCount: Int) {
        var value: Int64 = 0
        for index in 0..<5 {
            value = value * 85 + Int64(tuple[index])
        }
        for index in 0..<4 {
            let shift = (3 - index) * 8
            let current = UInt8(truncatingIfNeeded: (value >> Int64(shift)) & 0xFF)
            if index < byteCount { output.append(current) }
        }
    }

    private static func runLength(_ data: [UInt8]) throws -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(data.count)
        var position = 0
        while position < data.count {
            let length = data[position]
            position += 1
            if length == 128 { break }
            if length < 128 {
                let count = min(Int(length) + 1, data.count - position)
                for index in 0..<count { output.append(data[position + index]) }
                position += count
            } else if position < data.count {
                let value = data[position]
                position += 1
                for _ in 0..<(257 - Int(length)) { output.append(value) }
                try ReaderGuard.checkDecodedLength(output.count, "PDF-Stream (RunLengthDecode)")
            }
        }
        return output
    }

    private static func lzw(_ data: [UInt8], _ earlyChange: Bool) throws -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(data.count * 2)
        var table: [[UInt8]] = []
        resetTable(&table)

        var codeWidth = 9
        var reader = BitReader(data)
        var previous: [UInt8]? = nil

        while true {
            let code = reader.read(codeWidth)
            if code < 0 { break }

            if code == 256 {
                resetTable(&table)
                codeWidth = 9
                previous = nil
                continue
            }
            if code == 257 { break }

            let entry: [UInt8]
            if code < table.count, !table[code].isEmpty {
                entry = table[code]
            } else if code == table.count, let prior = previous {
                entry = prior + [prior[0]]
            } else {
                throw RegletError.validation("LZW code is outside the table.")
            }

            output.append(contentsOf: entry)
            try ReaderGuard.checkDecodedLength(output.count, "PDF-Stream (LZWDecode)")

            if let prior = previous, table.count < 4096 {
                table.append(prior + [entry[0]])
            }
            previous = entry
            if table.count + (earlyChange ? 1 : 0) == (1 << codeWidth) && codeWidth < 12 {
                codeWidth += 1
            }
        }
        return output
    }

    private static func resetTable(_ table: inout [[UInt8]]) {
        table.removeAll(keepingCapacity: true)
        for index in 0..<256 { table.append([UInt8(index)]) }
        table.append([]) // 256 Clear
        table.append([]) // 257 EOD
    }

    private static func earlyChange(_ params: PdfDictionary?) throws -> Bool {
        try int(params, "EarlyChange") != 0
    }

    private static func predictor(_ data: [UInt8], _ params: PdfDictionary?) throws -> [UInt8] {
        let predictor = try int(params, "Predictor") ?? 1
        if predictor <= 1 { return data }

        let colors = try int(params, "Colors") ?? 1
        let bitsPerComponent = try int(params, "BitsPerComponent") ?? 8
        let columns = try int(params, "Columns") ?? 1
        if colors < 1 || colors > 32
            || !(bitsPerComponent == 1 || bitsPerComponent == 2 || bitsPerComponent == 4
                || bitsPerComponent == 8 || bitsPerComponent == 16)
            || columns < 1 {
            throw RegletError.validation(
                "PDF /DecodeParms contains invalid predictor values.")
        }

        let rowBits = Int64(colors) * Int64(bitsPerComponent) * Int64(columns)
        if rowBits > Int64(ReaderGuard.maxDecodedBytes) * 8 {
            throw RegletError.validation("PDF /DecodeParms describes a row that is too long.")
        }

        let bytesPerPixel = max(1, (colors * bitsPerComponent + 7) / 8)
        let rowLength = Int((rowBits + 7) / 8)

        if predictor == 2 {
            return try tiffPredictor(data, colors, bitsPerComponent, rowLength)
        }
        if predictor >= 10 && predictor <= 15 {
            return try pngPredictor(data, bytesPerPixel, rowLength)
        }
        throw RegletError.unsupported("PDF predictor \(predictor) is not supported.")
    }

    private static func pngPredictor(
        _ data: [UInt8], _ bytesPerPixel: Int, _ rowLength: Int
    ) throws -> [UInt8] {
        let rowSize = rowLength + 1
        let rows = data.count / rowSize
        var result = [UInt8](repeating: 0, count: rows * rowLength)
        var previous = [UInt8](repeating: 0, count: rowLength)
        var position = 0

        for row in 0..<rows {
            let filter = data[position]
            position += 1
            let target = row * rowLength
            for index in 0..<rowLength {
                let raw = data[position + index]
                let left = index >= bytesPerPixel ? result[target + index - bytesPerPixel] : 0
                let up = previous[index]
                let upLeft = index >= bytesPerPixel ? previous[index - bytesPerPixel] : 0
                let value: UInt8
                switch filter {
                case 0: value = raw
                case 1: value = raw &+ left
                case 2: value = raw &+ up
                case 3: value = raw &+ ((UInt16(left) + UInt16(up)) >> 1).byte
                case 4: value = raw &+ paeth(left, up, upLeft)
                default:
                    throw RegletError.validation(
                        "Unknown PNG predictor filter \(filter).")
                }
                result[target + index] = value
            }
            position += rowLength
            previous = Array(result[target..<(target + rowLength)])
        }
        return result
    }

    private static func tiffPredictor(
        _ data: [UInt8], _ colors: Int, _ bitsPerComponent: Int, _ rowLength: Int
    ) throws -> [UInt8] {
        if bitsPerComponent != 8 && bitsPerComponent != 16 {
            throw RegletError.unsupported(
                "TIFF predictor with \(bitsPerComponent) bits is not supported.")
        }
        let rows = data.count / rowLength
        var result = data
        let sampleSize = bitsPerComponent / 8

        for row in 0..<rows {
            let start = row * rowLength
            var column = colors * sampleSize
            while column + sampleSize <= rowLength {
                for part in 0..<sampleSize {
                    result[start + column + part] = result[start + column + part]
                        &+ result[start + column - (colors * sampleSize) + part]
                }
                column += sampleSize
            }
        }
        return result
    }

    private static func paeth(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> UInt8 {
        let p = Int(a) + Int(b) - Int(c)
        let pa = abs(p - Int(a))
        let pb = abs(p - Int(b))
        let pc = abs(p - Int(c))
        if pa <= pb && pa <= pc { return a }
        return pb <= pc ? b : c
    }

    private static func int(_ dictionary: PdfDictionary?, _ key: String) throws -> Int? {
        guard let value = dictionary?[key] else { return nil }
        switch value {
        case let .integer(integer):
            if integer >= Int64(Int.min) && integer <= Int64(Int.max) { return Int(integer) }
            throw RegletError.validation("PDF value /\(key) is outside the valid range.")
        case let .real(real):
            if abs(real.truncatingRemainder(dividingBy: 1)) < 1e-9,
               real >= Double(Int.min), real <= Double(Int.max) {
                return Int(real)
            }
            throw RegletError.validation("PDF value /\(key) is outside the valid range.")
        default:
            return nil
        }
    }

    private struct BitReader {
        let data: [UInt8]
        var position = 0

        init(_ data: [UInt8]) { self.data = data }

        mutating func read(_ width: Int) -> Int {
            var value = 0
            for _ in 0..<width {
                let byteIndex = position >> 3
                if byteIndex >= data.count { return -1 }
                let bit = (data[byteIndex] >> (7 - (position & 7))) & 1
                value = (value << 1) | Int(bit)
                position += 1
            }
            return value
        }
    }
}

private extension UInt16 {
    var byte: UInt8 { UInt8(truncatingIfNeeded: self) }
}
