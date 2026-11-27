/// Checks image data against the configured `ResourceLimits`.
package enum ImageGuard {
    /// Validates the byte size and, for raster images, the pixel count.
    /// - Throws: `RegletError.image` if a limit is exceeded.
    package static func check(_ image: ImageBlock, limits: ResourceLimits) throws {
        let byteCount = image.data.count
        if byteCount > limits.maxImageBytes {
            throw RegletError.image(
                "The image is \(byteCount) bytes and exceeds the limit of \(limits.maxImageBytes) bytes.")
        }

        if image.mediaType == .svg {
            // SVG has no pixel metadata; only the byte limit applies.
            return
        }

        let metadata = try ImageMetadataReader.read(data: image.data, mediaType: image.mediaType)
        let (pixels, overflow) = metadata.pixelWidth.multipliedReportingOverflow(by: metadata.pixelHeight)
        if overflow || Int64(pixels) > Int64(limits.maxImagePixels) {
            throw RegletError.image(
                "The image exceeds the limit of \(limits.maxImagePixels) pixels.")
        }
    }
}
