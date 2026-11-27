/// An embedded image.
public final class ImageBlock: Block {
    /// The image bytes (defensive copy).
    public let data: [UInt8]
    /// The media type of the image bytes.
    public let mediaType: ImageMediaType
    /// Alternative text for accessibility.
    public let altText: String?
    /// Display width; nil means automatic.
    public let width: Length?
    /// Display height; nil means automatic.
    public let height: Length?
    /// Scaling mode.
    public let scaleMode: ImageScaleMode
    /// Cropping cut off on each side; nil means no cropping.
    public let crop: ImageCrop?
    /// Wrapping of the text around a floating image; `.none` is inline.
    public let wrap: ImageWrap
    /// Horizontal offset of a floating image; nil means 0.
    public let offsetX: Length?
    /// Vertical offset of a floating image; nil means 0.
    public let offsetY: Length?
    /// Whether a floating image takes an empty line of its own (its anchor paragraph), as Word and
    /// LibreOffice lay it out; false places it without one, as MigraDoc does, so the next block starts
    /// where the image starts. The PDF writer honours it; DOCX and ODT need the anchor paragraph and
    /// report that they keep it.
    public let takesAnchorLine: Bool
    /// What `offsetX` or `horizontalAlignment` of a floating object counts from; the column by default.
    public let horizontalRelativeTo: HorizontalAnchor
    /// What `offsetY` or `verticalAlignment` of a floating object counts from; the paragraph by default.
    public let verticalRelativeTo: VerticalAnchor
    /// Aligns a floating object within `horizontalRelativeTo`; when set, `offsetX` is ignored.
    public let horizontalAlignment: HorizontalFloatAlignment?
    /// Aligns a floating object within `verticalRelativeTo`; when set, `offsetY` is ignored. The PDF
    /// writer aligns within the page or the margin; relative to the paragraph or line it places the
    /// object at the top.
    public let verticalAlignment: VerticalFloatAlignment?
    /// Optional PNG or JPEG used by DOCX readers that do not support SVG.
    public let rasterFallback: ImageBlock?

    /// Creates an image from bytes and media type.
    /// - Throws: `RegletError.image` if the data is empty;
    ///   `RegletError.invalidArgument` if an attribute is invalid.
    public init(
        _ data: [UInt8],
        mediaType: ImageMediaType,
        altText: String? = nil,
        width: Length? = nil,
        height: Length? = nil,
        scaleMode: ImageScaleMode = .original,
        crop: ImageCrop? = nil,
        wrap: ImageWrap = .none,
        offsetX: Length? = nil,
        offsetY: Length? = nil,
        horizontalRelativeTo: HorizontalAnchor = .column,
        verticalRelativeTo: VerticalAnchor = .paragraph,
        horizontalAlignment: HorizontalFloatAlignment? = nil,
        verticalAlignment: VerticalFloatAlignment? = nil,
        takesAnchorLine: Bool = true,
        rasterFallback: ImageBlock? = nil
    ) throws {
        if let rasterFallback, mediaType != .svg || rasterFallback.mediaType == .svg {
            throw RegletError.invalidArgument(
                "A raster fallback is only supported for SVG images and must be PNG or JPEG.")
        }
        guard !data.isEmpty else {
            throw RegletError.image("Image data must not be empty.")
        }
        if let width, width.points <= 0 {
            throw RegletError.invalidArgument("Image width must be positive.")
        }
        if let height, height.points <= 0 {
            throw RegletError.invalidArgument("Image height must be positive.")
        }
        if let crop {
            if crop.left < 0 || crop.left > 0.5 || crop.top < 0 || crop.top > 0.5
                || crop.right < 0 || crop.right > 0.5 || crop.bottom < 0 || crop.bottom > 0.5 {
                throw RegletError.invalidArgument(
                    "A crop fraction must be between 0 and 0.5.")
            }
            if crop.left + crop.right >= 1 || crop.top + crop.bottom >= 1 {
                throw RegletError.invalidArgument(
                    "The crop fractions must leave part of the image.")
            }
        }
        if let offsetX, !offsetX.points.isFinite {
            throw RegletError.invalidArgument("The offset must be finite.")
        }
        if let offsetY, !offsetY.points.isFinite {
            throw RegletError.invalidArgument("The offset must be finite.")
        }
        self.data = data
        self.mediaType = mediaType
        self.altText = altText
        self.width = width
        self.height = height
        self.scaleMode = scaleMode
        self.crop = crop
        self.wrap = wrap
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.horizontalRelativeTo = horizontalRelativeTo
        self.verticalRelativeTo = verticalRelativeTo
        self.horizontalAlignment = horizontalAlignment
        self.verticalAlignment = verticalAlignment
        self.takesAnchorLine = takesAnchorLine
        self.rasterFallback = rasterFallback
    }
}
