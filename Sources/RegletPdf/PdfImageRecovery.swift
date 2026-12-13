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

            return try ImageBlock(try PngEncoder.encode(width: w, height: h, components: components, samples: samples, alpha: alpha), mediaType: .png)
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
}
