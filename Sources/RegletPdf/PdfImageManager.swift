import RegletCore

/// A placed image in the PDF (resource name and display size in points).
struct PdfImageHandle {
    let resourceName: String
    let width: Double
    let height: Double
}

/// Embeds images as XObjects: JPEG directly via DCTDecode, PNG decoded via
/// deflate (with a soft mask for transparency). Unsupported formats are
/// clearly rejected.
final class PdfImageManager {
    private let file: PdfFileWriter
    private let resources: PdfResourceManager
    private let limits: ResourceLimits
    private var images: [ObjectIdentifier: PdfImageHandle] = [:]

    init(_ file: PdfFileWriter, _ resources: PdfResourceManager, _ limits: ResourceLimits) {
        self.file = file
        self.resources = resources
        self.limits = limits
    }

    func getImage(_ image: ImageBlock) throws -> PdfImageHandle {
        let key = ObjectIdentifier(image)
        if let existing = images[key] { return existing }

        let size = try ImageLayout.resolve(image)
        try ImageGuard.check(image, limits: limits)
        let objectNumber = file.reserveObject()
        let data = image.data

        if image.mediaType == .jpeg {
            try writeJpeg(objectNumber, data)
        } else {
            try writePng(objectNumber, data)
        }

        let resourceName = resources.addImage("image:\(images.count + 1)", objectNumber)
        let handle = PdfImageHandle(
            resourceName: resourceName, width: size.width.points, height: size.height.points)
        images[key] = handle
        return handle
    }

    private func writeJpeg(_ objectNumber: Int, _ data: [UInt8]) throws {
        let metadata = try ImageMetadataReader.read(data: data, mediaType: .jpeg)
        let colorSpace: String
        switch metadata.components {
        case 1: colorSpace = "/DeviceGray"
        case 3: colorSpace = "/DeviceRGB"
        default:
            throw RegletError.unsupported(
                "Only grayscale and RGB JPEG are supported (found: \(metadata.components) components).")
        }

        file.writeStreamObject(
            objectNumber, data,
            "/Type /XObject /Subtype /Image /Width \(metadata.pixelWidth) /Height \(metadata.pixelHeight) "
                + "/ColorSpace \(colorSpace) /BitsPerComponent 8 /Filter /DCTDecode")
    }

    private func writePng(_ objectNumber: Int, _ data: [UInt8]) throws {
        let decoded = try PdfPngDecoder.decode(data)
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
