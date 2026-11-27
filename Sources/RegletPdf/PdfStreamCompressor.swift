import RegletCore

/// Compresses streams for the PDF `FlateDecode` filter. The .NET writer uses
/// `ZLibStream`, which produces the zlib frame (RFC 1950); the shared Swift
/// DEFLATE compressor emits a raw stream, so the two-byte zlib header and the
/// Adler-32 checksum are added here.
enum PdfStreamCompressor {
    static func compress(_ data: [UInt8]) throws -> [UInt8] {
        let deflated = try DeflateCompressor.compress(data)
        var output: [UInt8] = [0x78, 0x9C]
        output.append(contentsOf: deflated)
        let checksum = adler32(data)
        output.append(UInt8((checksum >> 24) & 0xFF))
        output.append(UInt8((checksum >> 16) & 0xFF))
        output.append(UInt8((checksum >> 8) & 0xFF))
        output.append(UInt8(checksum & 0xFF))
        return output
    }

    /// Inflates a zlib-framed stream (used by tests and image decoding).
    static func decompress(_ data: [UInt8]) throws -> [UInt8] {
        guard data.count >= 2 else {
            throw RegletError.validation("Empty zlib stream.")
        }
        let payload = Array(data[2..<(data.count - 4)])
        return try DeflateInflater.inflate(payload)
    }

    static func adler32(_ data: [UInt8]) -> UInt32 {
        let modulus: UInt32 = 65521
        var a: UInt32 = 1
        var b: UInt32 = 0
        for value in data {
            a = (a &+ UInt32(value)) % modulus
            b = (b &+ a) % modulus
        }
        return (b << 16) | a
    }
}
