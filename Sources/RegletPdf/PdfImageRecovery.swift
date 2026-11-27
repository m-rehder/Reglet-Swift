import Foundation
import RegletCore

/// Turns a PDF image XObject into a JPEG or PNG image block (ADR-0033); anything else is reported.
enum PdfImageRecovery {
    static func decode(_ file: PdfFile, _ stream: PdfStreamValue, _ warnings: inout [ReadWarning]) -> ImageBlock? {
        do {
            let dictionary = stream.dictionary
            let filters = try filterNames(file, dictionary["Filter"])
            if filters == ["DCTDecode"] || filters == ["DCT"] {
                let meta = try ImageMetadataReader.read(data: stream.raw, mediaType: .jpeg)
                if meta.components == 1 || meta.components == 3 {
                    return try ImageBlock(stream.raw, mediaType: .jpeg)
                }
                return skip(&warnings, "a JPEG image that is neither gray nor RGB")
            }

            guard try file.number(dictionary["BitsPerComponent"]) == 8,
                  let width = try file.number(dictionary["Width"]),
                  let height = try file.number(dictionary["Height"]),
                  width >= 1, height >= 1, width * height <= 50_000_000 else {
                return skip(&warnings, "an image that is not 8 bits per component")
            }

            guard let components = try components(file, dictionary["ColorSpace"]),
                  !filters.contains(where: { ["DCTDecode", "DCT", "JPXDecode", "JBIG2Decode", "CCITTFaxDecode"].contains($0) }) else {
                return skip(&warnings, "an image with an unsupported color space or filter")
            }

            let samples = try file.decodeStream(stream)
            let w = Int(width)
            let h = Int(height)
            if samples.count < w * h * components {
                return skip(&warnings, "an image whose data is shorter than its size")
            }

            var alpha: [UInt8]?
            if let mask = try file.getStream(dictionary["SMask"]),
               try file.number(mask.dictionary["Width"]) == width,
               try file.number(mask.dictionary["Height"]) == height,
               try file.number(mask.dictionary["BitsPerComponent"]) == 8 {
                let decoded = try file.decodeStream(mask)
                alpha = decoded.count >= w * h ? decoded : nil
            }

            return try ImageBlock(try pngEncode(w, h, components, samples, alpha), mediaType: .png)
        } catch is RegletError {
            return skip(&warnings, "an image that cannot be decoded")
        } catch {
            return skip(&warnings, "an image that cannot be decoded")
        }
    }

    private static func skip(_ warnings: inout [ReadWarning], _ what: String) -> ImageBlock? {
        let message = "PDF: \(what) is not recovered."
        if !warnings.contains(where: { $0.message == message }) {
            warnings.append(ReadWarning(message))
        }
        return nil
    }

    private static func filterNames(_ file: PdfFile, _ value: PdfValue?) throws -> [String] {
        if let single = try file.name(value) { return [single] }
        if let array = try file.array(value) { return try array.compactMap { try file.name($0) } }
        return []
    }

    private static func components(_ file: PdfFile, _ colorSpace: PdfValue?) throws -> Int? {
        if let name = try file.name(colorSpace) {
            switch name {
            case "DeviceGray", "G", "CalGray": return 1
            case "DeviceRGB", "RGB", "CalRGB": return 3
            default: return nil
            }
        }
        if let array = try file.array(colorSpace), array.count >= 2, try file.name(array[0]) == "ICCBased",
           let profile = try file.getStream(array[1]), let n = try file.number(profile.dictionary["N"]), n == 1 || n == 3 {
            return Int(n)
        }
        return nil
    }

    private static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    private static func chunk(_ output: inout [UInt8], _ type: String, _ data: [UInt8]) {
        func be(_ value: UInt32) -> [UInt8] {
            [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
        }
        output += be(UInt32(data.count))
        let typed = Array(type.utf8) + data
        output += typed
        var crc: UInt32 = 0xFFFFFFFF
        for b in typed { crc = crcTable[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        output += be(crc ^ 0xFFFFFFFF)
    }

    private static func pngEncode(_ width: Int, _ height: Int, _ components: Int, _ samples: [UInt8], _ alpha: [UInt8]?) throws -> [UInt8] {
        let channels = components + (alpha == nil ? 0 : 1)
        var raw = [UInt8](repeating: 0, count: height * (1 + width * channels))
        var o = 0
        for y in 0..<height {
            raw[o] = 0
            o += 1
            for x in 0..<width {
                for c in 0..<components {
                    raw[o] = samples[(y * width + x) * components + c]
                    o += 1
                }
                if let alpha {
                    raw[o] = alpha[y * width + x]
                    o += 1
                }
            }
        }

        var png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var header = [UInt8](repeating: 0, count: 13)
        for (i, v) in [UInt32(width), UInt32(height)].enumerated() {
            header[i * 4] = UInt8(v >> 24); header[i * 4 + 1] = UInt8((v >> 16) & 0xFF)
            header[i * 4 + 2] = UInt8((v >> 8) & 0xFF); header[i * 4 + 3] = UInt8(v & 0xFF)
        }
        header[8] = 8
        header[9] = components == 1 ? (alpha == nil ? 0 : 4) : (alpha == nil ? 2 : 6)
        chunk(&png, "IHDR", header)
        chunk(&png, "IDAT", try PdfStreamCompressor.compress(raw))
        chunk(&png, "IEND", [])
        return png
    }
}
