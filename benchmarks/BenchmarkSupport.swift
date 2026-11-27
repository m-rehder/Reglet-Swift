import Foundation

/// Single-color RGB PNG (valid zlib IDAT) so the PDF writer can decode it. Uses
/// stored DEFLATE blocks and an own CRC-32/Adler-32, keeping the benchmark free
/// of dependencies on the package's compressor.
func solidPng(_ width: Int, _ height: Int, _ red: UInt8, _ green: UInt8, _ blue: UInt8) -> [UInt8] {
    var raw: [UInt8] = []
    raw.reserveCapacity(height * (1 + width * 3))
    for _ in 0..<height {
        raw.append(0)
        for _ in 0..<width {
            raw.append(red); raw.append(green); raw.append(blue)
        }
    }

    var png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    var ihdr = [UInt8](repeating: 0, count: 13)
    ihdr[0] = UInt8((width >> 24) & 0xFF); ihdr[1] = UInt8((width >> 16) & 0xFF)
    ihdr[2] = UInt8((width >> 8) & 0xFF); ihdr[3] = UInt8(width & 0xFF)
    ihdr[4] = UInt8((height >> 24) & 0xFF); ihdr[5] = UInt8((height >> 16) & 0xFF)
    ihdr[6] = UInt8((height >> 8) & 0xFF); ihdr[7] = UInt8(height & 0xFF)
    ihdr[8] = 8; ihdr[9] = 2
    appendPngChunk(&png, "IHDR", ihdr)
    appendPngChunk(&png, "IDAT", zlibStored(raw))
    appendPngChunk(&png, "IEND", [])
    return png
}

private func zlibStored(_ data: [UInt8]) -> [UInt8] {
    var output: [UInt8] = [0x78, 0x01]
    var offset = 0
    repeat {
        let chunk = min(65535, data.count - offset)
        let isFinal = offset + chunk >= data.count
        output.append(isFinal ? 1 : 0)
        output.append(UInt8(chunk & 0xFF))
        output.append(UInt8((chunk >> 8) & 0xFF))
        let inverted = UInt16(chunk) ^ 0xFFFF
        output.append(UInt8(inverted & 0xFF))
        output.append(UInt8((inverted >> 8) & 0xFF))
        output.append(contentsOf: Array(data[offset..<(offset + chunk)]))
        offset += chunk
    } while offset < data.count

    var a: UInt32 = 1
    var b: UInt32 = 0
    for byte in data {
        a = (a + UInt32(byte)) % 65521
        b = (b + a) % 65521
    }
    let checksum = (b << 16) | a
    output.append(UInt8((checksum >> 24) & 0xFF))
    output.append(UInt8((checksum >> 16) & 0xFF))
    output.append(UInt8((checksum >> 8) & 0xFF))
    output.append(UInt8(checksum & 0xFF))
    return output
}

private func appendPngChunk(_ target: inout [UInt8], _ type: String, _ data: [UInt8]) {
    let length = data.count
    target.append(UInt8((length >> 24) & 0xFF)); target.append(UInt8((length >> 16) & 0xFF))
    target.append(UInt8((length >> 8) & 0xFF)); target.append(UInt8(length & 0xFF))
    target.append(contentsOf: Array(type.utf8))
    target.append(contentsOf: data)
    target.append(contentsOf: crc32(Array(type.utf8) + data))
}

private func crc32(_ data: [UInt8]) -> [UInt8] {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in data {
        crc ^= UInt32(byte)
        for _ in 0..<8 {
            crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
        }
    }
    crc ^= 0xFFFF_FFFF
    return [
        UInt8((crc >> 24) & 0xFF), UInt8((crc >> 16) & 0xFF),
        UInt8((crc >> 8) & 0xFF), UInt8(crc & 0xFF),
    ]
}
