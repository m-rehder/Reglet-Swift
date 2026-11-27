import Foundation
import RegletCore

/// Decoded image data for a PDF image XObject: 8-bit color samples and, when the
/// image has transparency, an 8-bit alpha channel for a soft mask (`/SMask`).
struct PdfImageData {
    let width: Int
    let height: Int
    let colorSpace: String
    let samples: [UInt8]
    let alpha: [UInt8]?
}

/// Decodes PNG images for PDF embedding: all color types and bit depths
/// (1, 2, 4, 8 and 16 bit), with and without Adam7 interlacing. Palettes are
/// expanded to RGB, 16-bit samples are reduced to 8 bit. Transparency (alpha
/// channel or tRNS) becomes a separate alpha channel written as a soft mask.
enum PdfPngDecoder {
    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    private static let adam7Passes: [(x: Int, y: Int, dx: Int, dy: Int)] = [
        (0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2),
    ]

    static func decode(_ data: [UInt8]) throws -> PdfImageData {
        guard data.count >= 8, Array(data[0..<8]) == signature else {
            throw RegletError.image("Not a valid PNG file.")
        }

        var width = 0
        var height = 0
        var bitDepth = 0
        var colorType = 0
        var interlace = 0
        var palette: [UInt8]?
        var transparency: [UInt8]?
        var idat: [UInt8] = []

        var offset = 8
        while offset + 12 <= data.count {
            let length = int32BE(data, offset)
            if length < 0 || offset + 12 + length > data.count { break }
            let type = String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)
            let chunk = Array(data[(offset + 8)..<(offset + 8 + length)])

            switch type {
            case "IHDR":
                if offset != 8 {
                    throw RegletError.image("PNG contains an IHDR chunk at an invalid position.")
                }
                guard length >= 13 else {
                    throw RegletError.image("PNG IHDR chunk is too short.")
                }
                width = int32BE(chunk, 0)
                height = int32BE(chunk, 4)
                bitDepth = Int(chunk[8])
                colorType = Int(chunk[9])
                interlace = Int(chunk[12])
            case "PLTE": palette = chunk
            case "tRNS": transparency = chunk
            case "IDAT": idat.append(contentsOf: chunk)
            default: break
            }

            if type == "IEND" { break }
            offset += 12 + length
        }

        if width == 0 && height == 0 && bitDepth == 0 {
            throw RegletError.image("PNG does not start with an IHDR chunk.")
        }
        guard width > 0, height > 0 else {
            throw RegletError.image("PNG has no valid dimensions.")
        }
        guard interlace == 0 || interlace == 1 else {
            throw RegletError.image("PNG interlace method \(interlace) is invalid.")
        }

        let channels: Int
        switch colorType {
        case 0: channels = 1
        case 2: channels = 3
        case 3: channels = 1
        case 4: channels = 2
        case 6: channels = 4
        default: throw RegletError.image("PNG color type \(colorType) is invalid.")
        }

        let validDepth: Bool
        switch colorType {
        case 0: validDepth = [1, 2, 4, 8, 16].contains(bitDepth)
        case 3: validDepth = [1, 2, 4, 8].contains(bitDepth)
        default: validDepth = bitDepth == 8 || bitDepth == 16
        }
        guard validDepth else {
            throw RegletError.image("PNG bit depth \(bitDepth) is invalid for color type \(colorType).")
        }
        if colorType == 3, palette == nil {
            throw RegletError.image("PNG palette is missing.")
        }

        let bitsPerPixel = channels * bitDepth
        let passes = interlace == 1 ? adam7Passes : [(0, 0, 1, 1)]
        var expectedLength = 0
        for pass in passes {
            let passWidth = passExtent(width, pass.x, pass.dx)
            let passHeight = passExtent(height, pass.y, pass.dy)
            if passWidth > 0 && passHeight > 0 {
                expectedLength += passHeight * (rowBytes(passWidth, bitsPerPixel) + 1)
            }
        }

        let outputChannels = (colorType == 2 || colorType == 3 || colorType == 6) ? 3 : 1
        guard expectedLength <= 0x7FFF_FFFF || width * height * outputChannels <= 0x7FFF_FFFF else {
            throw RegletError.image("PNG is too large to decode.")
        }

        let raw = try inflateExact(idat, expectedLength)
        let target = PixelTarget(
            width: width, height: height, colorType: colorType, bitDepth: bitDepth,
            palette: palette, transparency: transparency)
        var position = 0
        for pass in passes {
            let passWidth = passExtent(width, pass.x, pass.dx)
            let passHeight = passExtent(height, pass.y, pass.dy)
            if passWidth == 0 || passHeight == 0 { continue }

            let rowSize = rowBytes(passWidth, bitsPerPixel)
            let bytesPerPixel = max(1, bitsPerPixel / 8)
            var previous = [UInt8](repeating: 0, count: rowSize)
            var current = [UInt8](repeating: 0, count: rowSize)
            for row in 0..<passHeight {
                let filter = raw[position]
                let source = Array(raw[(position + 1)..<(position + 1 + rowSize)])
                unfilter(filter, source, &current, previous, bytesPerPixel)
                position += rowSize + 1
                try target.writeRow(current, passWidth, pass.y + row * pass.dy, pass.x, pass.dx)
                swap(&previous, &current)
            }
        }

        return target.toImageData()
    }

    private static func inflateExact(_ data: [UInt8], _ expected: Int) throws -> [UInt8] {
        // PNG IDAT is a zlib stream (RFC 1950): a two-byte header and a four-byte
        // Adler-32 checksum around the raw DEFLATE data.
        guard data.count >= 6 else {
            throw RegletError.image("PNG data is incomplete or corrupted.")
        }
        let payload = Array(data[2..<(data.count - 4)])
        do {
            let decoded = try DeflateInflater.inflate(payload, limit: max(expected, 1))
            if decoded.count < expected {
                throw RegletError.image("PNG data is incomplete or corrupted.")
            }
            return decoded
        } catch {
            throw RegletError.image("PNG data is incomplete or corrupted.")
        }
    }

    private static func passExtent(_ size: Int, _ start: Int, _ step: Int) -> Int {
        size <= start ? 0 : (size - start + step - 1) / step
    }

    private static func rowBytes(_ pixels: Int, _ bitsPerPixel: Int) -> Int {
        (pixels * bitsPerPixel + 7) / 8
    }

    private static func unfilter(
        _ filter: UInt8, _ source: [UInt8], _ result: inout [UInt8], _ previous: [UInt8], _ bpp: Int
    ) {
        for x in 0..<source.count {
            let value = source[x]
            let left = x >= bpp ? result[x - bpp] : 0
            let up = previous[x]
            let upLeft = x >= bpp ? previous[x - bpp] : 0
            switch filter {
            case 0: result[x] = value
            case 1: result[x] = value &+ left
            case 2: result[x] = value &+ up
            case 3: result[x] = value &+ UInt8((Int(left) + Int(up)) >> 1)
            case 4: result[x] = value &+ paeth(left, up, upLeft)
            default: result[x] = value
            }
        }
    }

    private static func paeth(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> UInt8 {
        let p = Int(a) + Int(b) - Int(c)
        let pa = abs(p - Int(a))
        let pb = abs(p - Int(b))
        let pc = abs(p - Int(c))
        if pa <= pb && pa <= pc { return a }
        return pb <= pc ? b : c
    }

    private static func int32BE(_ data: [UInt8], _ offset: Int) -> Int {
        let value = UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16
            | UInt32(data[offset + 2]) << 8 | UInt32(data[offset + 3])
        return Int(Int32(bitPattern: value))
    }

    private static func uint16BE(_ data: [UInt8], _ offset: Int) -> Int {
        Int(data[offset]) << 8 | Int(data[offset + 1])
    }

    /// Collects the decoded pixels as 8-bit color samples and an alpha channel.
    /// The alpha channel is dropped when every pixel is opaque.
    private final class PixelTarget {
        private let width: Int
        private let height: Int
        private let colorType: Int
        private let bitDepth: Int
        private let palette: [UInt8]?
        private let transparency: [UInt8]?
        private let channels: Int
        private let outputChannels: Int
        private var samples: [UInt8]
        private var alpha: [UInt8]
        private let colorKey: [Int]?
        private var hasTransparency = false

        init(width: Int, height: Int, colorType: Int, bitDepth: Int, palette: [UInt8]?, transparency: [UInt8]?) {
            self.width = width
            self.height = height
            self.colorType = colorType
            self.bitDepth = bitDepth
            self.palette = palette
            self.transparency = transparency
            switch colorType {
            case 0, 3: channels = 1
            case 2: channels = 3
            case 4: channels = 2
            default: channels = 4
            }
            outputChannels = (colorType == 2 || colorType == 3 || colorType == 6) ? 3 : 1
            samples = [UInt8](repeating: 0, count: width * height * outputChannels)
            alpha = [UInt8](repeating: 0, count: width * height)

            let keyChannels = colorType == 0 ? 1 : colorType == 2 ? 3 : 0
            if keyChannels > 0, let transparency, transparency.count >= keyChannels * 2 {
                var keys = [Int]()
                for channel in 0..<keyChannels {
                    keys.append(Self.uint16BE(transparency, channel * 2))
                }
                colorKey = keys
            } else {
                colorKey = nil
            }
        }

        func writeRow(_ row: [UInt8], _ pixels: Int, _ y: Int, _ startX: Int, _ stepX: Int) throws {
            var values = [Int](repeating: 0, count: 4)
            for index in 0..<pixels {
                for channel in 0..<channels {
                    values[channel] = readSample(row, index * channels + channel)
                }

                let pixel = y * width + startX + index * stepX
                let output = pixel * outputChannels
                let alphaValue: Int
                switch colorType {
                case 0:
                    samples[output] = scale(values[0])
                    alphaValue = (colorKey != nil && values[0] == colorKey![0]) ? 0 : 255
                case 2:
                    samples[output] = scale(values[0])
                    samples[output + 1] = scale(values[1])
                    samples[output + 2] = scale(values[2])
                    alphaValue = (colorKey != nil && values[0] == colorKey![0]
                        && values[1] == colorKey![1] && values[2] == colorKey![2]) ? 0 : 255
                case 3:
                    let entry = values[0] * 3
                    guard entry + 2 < palette!.count else {
                        throw RegletError.image("PNG palette index is outside the palette.")
                    }
                    samples[output] = palette![entry]
                    samples[output + 1] = palette![entry + 1]
                    samples[output + 2] = palette![entry + 2]
                    alphaValue = (transparency != nil && values[0] < transparency!.count)
                        ? Int(transparency![values[0]]) : 255
                case 4:
                    samples[output] = scale(values[0])
                    alphaValue = Int(scale(values[1]))
                default:
                    samples[output] = scale(values[0])
                    samples[output + 1] = scale(values[1])
                    samples[output + 2] = scale(values[2])
                    alphaValue = Int(scale(values[3]))
                }

                alpha[pixel] = UInt8(alphaValue)
                if alphaValue != 255 { hasTransparency = true }
            }
        }

        func toImageData() -> PdfImageData {
            PdfImageData(
                width: width, height: height,
                colorSpace: outputChannels == 3 ? "/DeviceRGB" : "/DeviceGray",
                samples: samples, alpha: hasTransparency ? alpha : nil)
        }

        private func readSample(_ row: [UInt8], _ sampleIndex: Int) -> Int {
            switch bitDepth {
            case 8: return Int(row[sampleIndex])
            case 16: return Int(row[sampleIndex * 2]) << 8 | Int(row[sampleIndex * 2 + 1])
            default:
                let bit = sampleIndex * bitDepth
                let shift = 8 - bitDepth - (bit & 7)
                return (Int(row[bit >> 3]) >> shift) & ((1 << bitDepth) - 1)
            }
        }

        private func scale(_ value: Int) -> UInt8 {
            switch bitDepth {
            case 8: return UInt8(value & 0xFF)
            case 16: return UInt8((value >> 8) & 0xFF)
            default: return UInt8(value * 255 / ((1 << bitDepth) - 1))
            }
        }

        private static func uint16BE(_ data: [UInt8], _ offset: Int) -> Int {
            Int(data[offset]) << 8 | Int(data[offset + 1])
        }
    }
}
