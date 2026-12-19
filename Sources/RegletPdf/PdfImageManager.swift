import RegletCore

/// A placed image in the PDF (resource name and display size in points).
struct PdfImageHandle {
    let resourceName: String
    let width: Double
    let height: Double
}

/// Embeds images as XObjects: JPEG directly via DCTDecode, PNG decoded via
/// deflate (with a soft mask for transparency). Unsupported formats are
/// clearly rejected; the place of a PNG with damaged data stays empty (reported).
final class PdfImageManager {
    private let file: PdfFileWriter
    private let resources: PdfResourceManager
    private let limits: ResourceLimits
    private let handler: UnsupportedFeatureHandler
    private let pdfA: Bool
    // The block is kept with its handle: once freed, another block could take its address and so its picture.
    private var images: [ObjectIdentifier: (block: ImageBlock, handle: PdfImageHandle)] = [:]

    // The resource of each picture written, by its type and bytes: two blocks of one picture (an image that stands twice in an
    // HTML document) share it.
    private struct Picture: Hashable {
        let type: ImageMediaType
        let data: [UInt8]
    }
    private var written: [Picture: String] = [:]

    init(_ file: PdfFileWriter, _ resources: PdfResourceManager, _ limits: ResourceLimits, handler: UnsupportedFeatureHandler, pdfA: Bool = false) {
        self.file = file
        self.resources = resources
        self.limits = limits
        self.handler = handler
        self.pdfA = pdfA
    }

    func getImage(_ image: ImageBlock) throws -> PdfImageHandle {
        let key = ObjectIdentifier(image)
        if let existing = images[key] { return existing.handle }

        let size = try ImageLayout.resolve(image)
        try ImageGuard.check(image, limits: limits)
        let picture = Picture(type: image.mediaType, data: image.data)
        let resourceName: String
        if let known = written[picture] {
            resourceName = known
        } else {
            let objectNumber = file.reserveObject()
            if image.mediaType == .jpeg {
                try writeJpeg(objectNumber, image.data)
            } else {
                try writePng(objectNumber, image.data)
            }
            resourceName = resources.addImage("image:\(written.count + 1)", objectNumber)
            written[picture] = resourceName
        }

        let handle = PdfImageHandle(
            resourceName: resourceName, width: size.width.points, height: size.height.points)
        images[key] = (image, handle)
        return handle
    }

    private func writeJpeg(_ objectNumber: Int, _ data: [UInt8]) throws {
        let metadata = try ImageMetadataReader.read(data: data, mediaType: .jpeg)
        let colorSpace: String
        switch metadata.components {
        case 1: colorSpace = "/DeviceGray"
        case 3: colorSpace = "/DeviceRGB"
        // Adobe's programs store CMYK inverted and mark it (APP14).
        case 4 where !pdfA:
            colorSpace = "/DeviceCMYK" + (Self.hasAdobeMarker(data) ? " /Decode [1 0 1 0 1 0 1 0]" : "")
        default:
            try writeDecodedJpeg(objectNumber, data, metadata)
            return
        }

        file.writeStreamObject(
            objectNumber, data,
            "/Type /XObject /Subtype /Image /Width \(metadata.pixelWidth) /Height \(metadata.pixelHeight) "
                + "/ColorSpace \(colorSpace) /BitsPerComponent 8 /Filter /DCTDecode")
    }

    /// A JPEG the PDF cannot take as it is: CMYK in PDF/A (its output intent is sRGB, which allows no DeviceCMYK) becomes RGB as
    /// the pages are drawn; one that cannot be decoded, or with another number of components, leaves its place empty.
    private func writeDecodedJpeg(_ objectNumber: Int, _ data: [UInt8], _ metadata: ImageMetadata) throws {
        let message: String
        do {
            guard metadata.components == 4 else {
                throw RegletError.image("only grayscale, RGB and CMYK JPEG are supported, found \(metadata.components) components")
            }
            let jpeg = try JpegDecoder.decode(
                data, colorTransform: nil, maxSamples: 4 * Int64(metadata.pixelWidth) * Int64(metadata.pixelHeight),
                maxPixels: Int64(limits.maxImagePixels))
            let inverted = Self.hasAdobeMarker(data)
            var rgb = [UInt8](repeating: 0, count: jpeg.width * jpeg.height * 3)
            for pixel in 0..<(jpeg.width * jpeg.height) {
                func ink(_ component: Int) -> Double {
                    let sample = jpeg.samples[pixel * 4 + component]
                    return Double(inverted ? 255 - sample : sample) / 255
                }
                let (r, g, b) = PdfDeviceColors.cmykToRgb(ink(0), ink(1), ink(2), ink(3))
                rgb[pixel * 3] = UInt8(min(max(r * 255, 0), 255))
                rgb[pixel * 3 + 1] = UInt8(min(max(g * 255, 0), 255))
                rgb[pixel * 3 + 2] = UInt8(min(max(b * 255, 0), 255))
            }
            file.writeStreamObject(
                objectNumber, try PdfStreamCompressor.compress(rgb),
                "/Type /XObject /Subtype /Image /Width \(jpeg.width) /Height \(jpeg.height) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode")
            return
        } catch let RegletError.image(text) {
            message = text
        } catch let RegletError.unsupported(text) {
            message = text
        }

        // As a damaged PNG: an empty form XObject keeps its place and alternative text.
        try handler.reportOnce("PDF: a JPEG image is left out (\(message))")
        file.writeStreamObject(objectNumber, [], "/Type /XObject /Subtype /Form /BBox [0 0 1 1]")
    }

    private static func hasAdobeMarker(_ data: [UInt8]) -> Bool {
        var offset = 2
        while offset + 9 <= data.count, data[offset] == 0xFF, data[offset + 1] != 0xDA {
            if data[offset + 1] == 0xFF {
                offset += 1 // a fill byte
                continue
            }
            if data[offset + 1] == 0xEE, data[(offset + 4)..<(offset + 9)].elementsEqual("Adobe".utf8) { return true }
            offset += 2 + (Int(data[offset + 2]) << 8 | Int(data[offset + 3]))
        }
        return false
    }

    private func writePng(_ objectNumber: Int, _ data: [UInt8]) throws {
        let decoded: PdfImageData
        do {
            decoded = try PdfPngDecoder.decode(data)
        } catch let RegletError.image(message) {
            // One damaged picture does not cost the document: an empty form XObject keeps its place and alternative text.
            try handler.reportOnce("PDF: a damaged PNG image is left out (\(message))")
            file.writeStreamObject(objectNumber, [], "/Type /XObject /Subtype /Form /BBox [0 0 1 1]")
            return
        }
        let compressed = try PdfStreamCompressor.compress(decoded.samples)

        // Transparency becomes a soft mask (ISO 32000-1, 11.6.5.3) instead of
        // being laid over white, so a logo keeps its background.
        var softMask = ""
        if let alpha = decoded.alpha {
            let maskObject = file.reserveObject()
            file.writeStreamObject(
                maskObject, try PdfStreamCompressor.compress(alpha),
                "/Type /XObject /Subtype /Image /Width \(decoded.width) /Height \(decoded.height) "
                    + "/ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode")
            softMask = " /SMask \(maskObject) 0 R"
        }

        file.writeStreamObject(
            objectNumber, compressed,
            "/Type /XObject /Subtype /Image /Width \(decoded.width) /Height \(decoded.height) "
                + "/ColorSpace \(decoded.colorSpace) /BitsPerComponent 8 /Filter /FlateDecode\(softMask)")
    }
}
