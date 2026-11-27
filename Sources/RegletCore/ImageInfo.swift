/// The intrinsic size of a PNG or JPEG image, read from its header without decoding the pixels.
public struct ImageInfo: Hashable, Sendable {
    /// PNG or JPEG, recognised from the file signature.
    public let mediaType: ImageMediaType
    /// Width in pixels.
    public let pixelWidth: Int
    /// Height in pixels.
    public let pixelHeight: Int
    /// Horizontal resolution (PNG `pHYs`, JPEG JFIF density); nil when the file carries none.
    public let dpiX: Double?
    /// Vertical resolution; nil when the file carries none.
    public let dpiY: Double?

    /// Reads the header of a PNG or JPEG image.
    /// - Throws: `RegletError.image` if the bytes are neither a valid PNG nor a valid JPEG.
    public static func read(_ data: [UInt8]) throws -> ImageInfo {
        let mediaType: ImageMediaType
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            mediaType = .png
        } else if data.starts(with: [0xFF, 0xD8]) {
            mediaType = .jpeg
        } else {
            throw RegletError.image("The image is neither PNG nor JPEG.")
        }
        let metadata = try ImageMetadataReader.read(data: data, mediaType: mediaType)
        return ImageInfo(
            mediaType: mediaType, pixelWidth: metadata.pixelWidth, pixelHeight: metadata.pixelHeight,
            dpiX: metadata.dpiX > 0 ? metadata.dpiX : nil, dpiY: metadata.dpiY > 0 ? metadata.dpiY : nil)
    }
}

/// A page drawn at fixed coordinates (`PdfCanvas`). Only the PDF writer knows the drawing; the flow
/// layout carries it as the single block of a margin-less section.
package final class CanvasBlock: Block {
    package let drawing: AnyObject

    package init(_ drawing: AnyObject) {
        self.drawing = drawing
    }
}
