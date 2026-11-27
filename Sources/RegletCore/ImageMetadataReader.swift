/// Pixel dimensions and resolution of an image.
package struct ImageMetadata {
    package var pixelWidth: Int
    package var pixelHeight: Int
    package var dpiX: Double
    package var dpiY: Double
    package var components: Int

    package init(pixelWidth: Int, pixelHeight: Int, dpiX: Double, dpiY: Double, components: Int = 0) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.dpiX = dpiX
        self.dpiY = dpiY
        self.components = components
    }
}

/// Reads pixel dimensions and DPI from PNG (IHDR/pHYs) and JPEG headers
/// (SOFn/APP0). Missing DPI values are replaced by the caller with the
/// default value.
package enum ImageMetadataReader {
    /// Documented default when the image specifies no resolution.
    package static let defaultDpi = 96.0

    private static let pixelsPerMeterPerDpi = 39.37007874015748

    package static func read(data: [UInt8], mediaType: ImageMediaType) throws -> ImageMetadata {
        switch mediaType {
        case .png: return try readPng(data)
        case .jpeg: return try readJpeg(data)
        case .svg:
            throw RegletError.image(
                "SVG images carry no raster dimensions; PNG or JPEG is required.")
        }
    }

    /// Reads a big-endian signed 32-bit integer. Mirrors .NET's
    /// `BinaryPrimitives.ReadInt32BigEndian`, so a high bit set yields a
    /// negative value that the dimension check rejects.
    private static func int32BE(_ data: [UInt8], _ offset: Int) -> Int {
        let value = UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16
            | UInt32(data[offset + 2]) << 8 | UInt32(data[offset + 3])
        return Int(Int32(bitPattern: value))
    }

    private static func uint16BE(_ data: [UInt8], _ offset: Int) -> Int {
        Int(data[offset]) << 8 | Int(data[offset + 1])
    }

    package static func readPng(_ data: [UInt8]) throws -> ImageMetadata {
        guard data.count >= 24,
              data[0] == 0x89, data[1] == 0x50, data[2] == 0x4E, data[3] == 0x47 else {
            throw RegletError.image("Not a valid PNG file.")
        }
        guard data[12] == 0x49, data[13] == 0x48, data[14] == 0x44, data[15] == 0x52 else {
            throw RegletError.image("PNG does not start with an IHDR chunk.")
        }
        let width = int32BE(data, 16)
        let height = int32BE(data, 20)
        guard width > 0, height > 0 else {
            throw RegletError.image("PNG has no valid dimensions.")
        }

        var dpiX = 0.0
        var dpiY = 0.0
        var offset = 8
        while offset + 8 <= data.count {
            let length = int32BE(data, offset)
            if length < 0 || offset + 12 + length > data.count { break }

            let type = [data[offset + 4], data[offset + 5], data[offset + 6], data[offset + 7]]
            if type == [0x70, 0x48, 0x59, 0x73], length >= 9 { // pHYs
                let ppmX = int32BE(data, offset + 8)
                let ppmY = int32BE(data, offset + 12)
                if data[offset + 16] == 1 {
                    dpiX = Double(ppmX) / pixelsPerMeterPerDpi
                    dpiY = Double(ppmY) / pixelsPerMeterPerDpi
                }
                break
            }
            if type == [0x49, 0x44, 0x41, 0x54] { // IDAT
                break
            }
            offset += 12 + length
        }
        return ImageMetadata(pixelWidth: width, pixelHeight: height, dpiX: dpiX, dpiY: dpiY)
    }

    package static func readJpeg(_ data: [UInt8]) throws -> ImageMetadata {
        guard data.count >= 4, data[0] == 0xFF, data[1] == 0xD8 else {
            throw RegletError.image("Not a valid JPEG file.")
        }
        var width = 0
        var height = 0
        var components = 0
        var dpiX = 0.0
        var dpiY = 0.0
        var offset = 2

        while offset + 4 <= data.count {
            if data[offset] != 0xFF { offset += 1; continue }
            let marker = data[offset + 1]
            offset += 2
            if marker == 0xD8 || marker == 0xD9 || marker == 0x01
                || (0xD0...0xD7).contains(marker) {
                continue
            }
            guard offset + 2 <= data.count else { break }
            let length = uint16BE(data, offset)
            if length < 2 || offset + length > data.count { break }

            // segment = data[(offset+2) ..< (offset+length)] (length - 2 bytes).
            let segmentStart = offset + 2
            let segmentLength = length - 2

            switch marker {
            case 0xE0: // APP0 (JFIF)
                if segmentLength >= 12,
                   data[segmentStart] == 0x4A, data[segmentStart + 1] == 0x46, // "JF"
                   data[segmentStart + 2] == 0x49, data[segmentStart + 3] == 0x46, // "IF"
                   data[segmentStart + 4] == 0x00 {
                    let units = data[segmentStart + 7]
                    let x = uint16BE(data, segmentStart + 8)
                    let y = uint16BE(data, segmentStart + 10)
                    if units == 1 {
                        dpiX = Double(x)
                        dpiY = Double(y)
                    } else if units == 2 {
                        // dots per cm -> dots per inch
                        dpiX = Double(x) * 2.54
                        dpiY = Double(y) * 2.54
                    }
                }
            case 0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7,
                0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF: // SOFn
                if segmentLength >= 6 {
                    height = uint16BE(data, segmentStart + 1)
                    width = uint16BE(data, segmentStart + 3)
                    components = Int(data[segmentStart + 5])
                }
                offset += length
                if width <= 0 || height <= 0 {
                    throw RegletError.image("JPEG dimensions could not be read.")
                }
                return ImageMetadata(
                    pixelWidth: width, pixelHeight: height, dpiX: dpiX, dpiY: dpiY,
                    components: components)
            default:
                break
            }
            offset += length
        }
        throw RegletError.image("JPEG dimensions could not be read.")
    }
}
