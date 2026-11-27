/// A text-based watermark that is placed behind the page content.
public struct Watermark: Hashable, Sendable {
    /// The displayed text.
    public let text: String
    /// Opacity between 0 (invisible) and 1 (opaque). Default is 0.1.
    public let opacity: Double
    /// Rotation in degrees (counterclockwise), e.g. 45 for a diagonal.
    /// Default is 45.
    public let rotation: Double
    /// Font size of the watermark. Default is 48 points.
    public let fontSize: Length
    /// Watermark color. Default is a medium gray.
    public let color: Color

    /// Creates a watermark with the specified text.
    /// - Throws: `RegletError.invalidArgument` if the text is empty or a
    ///   value is out of range.
    public init(
        _ text: String,
        opacity: Double = 0.1,
        rotation: Double = 45,
        fontSize: Length? = nil,
        color: Color = Color(r: 0x80, g: 0x80, b: 0x80)
    ) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The watermark text must not be empty.")
        }
        guard opacity.isFinite, (0...1).contains(opacity) else {
            throw RegletError.invalidArgument("Opacity must be between 0 and 1.")
        }
        guard rotation.isFinite, (-360...360).contains(rotation) else {
            throw RegletError.invalidArgument("Rotation must be between -360 and 360 degrees.")
        }
        let size = fontSize ?? (try! Length(points: 48))
        guard size.points > 0 else {
            throw RegletError.invalidArgument("Font size must be positive.")
        }
        self.text = text
        self.opacity = opacity
        self.rotation = rotation
        self.fontSize = size
        self.color = color
    }
}

/// An image placed behind the page content.
public struct PictureWatermark: Sendable {
    public let data: [UInt8]
    public let mediaType: ImageMediaType
    public let width: Length?
    public let height: Length?
    public let opacity: Double
    public let offsetX: Length?
    public let offsetY: Length?

    public init(_ data: [UInt8], mediaType: ImageMediaType, width: Length? = nil,
                height: Length? = nil, opacity: Double = 0.1,
                offsetX: Length? = nil, offsetY: Length? = nil) throws {
        guard !data.isEmpty, width.map({ $0.points > 0 }) ?? true,
              height.map({ $0.points > 0 }) ?? true,
              opacity.isFinite, (0...1).contains(opacity) else {
            throw RegletError.invalidArgument("Invalid picture watermark settings.")
        }
        self.data = data
        self.mediaType = mediaType
        self.width = width
        self.height = height
        self.opacity = opacity
        self.offsetX = offsetX
        self.offsetY = offsetY
    }
}

/// A frame at the paper edge. The frame lies `inset` from the paper edge
/// removed and is drawn with `width`.
public struct PageFrame: Hashable, Sendable {
    /// Line width of the border. Default is 1 point.
    public let width: Length
    /// Distance of the frame from the paper edge. Default is 18 points.
    public let inset: Length
    /// Border color. Default is black.
    public let color: Color

    /// Creates a page frame.
    /// - Throws: `RegletError.invalidArgument` if the width is not
    ///   positive or the inset is negative.
    public init(width: Length? = nil, inset: Length? = nil, color: Color = .black) throws {
        let w = width ?? (try! Length(points: 1))
        let i = inset ?? (try! Length(points: 18))
        guard w.points > 0 else {
            throw RegletError.invalidArgument("Border width must be positive.")
        }
        guard i.points >= 0 else {
            throw RegletError.invalidArgument("Border spacing must not be negative.")
        }
        self.width = w
        self.inset = i
        self.color = color
    }
}

/// A page template: design elements applied to every page. Unlike
/// `DocumentTemplate` it is not file-based, but is built from the model.
///
/// The page template extends the PDF writer's options with headers/footers, a
/// watermark and a page frame. Individual specifications remain optional;
/// missing elements are not drawn.
public struct PageTemplate: @unchecked Sendable {
    /// Optional header for all pages.
    public let header: HeaderFooter?
    /// Optional footer for all pages.
    public let footer: HeaderFooter?
    /// Optional watermark behind the content.
    public let watermark: Watermark?
    /// Optional picture watermark behind the content.
    public let pictureWatermark: PictureWatermark?
    /// Optional page frame around the type area.
    public let pageFrame: PageFrame?

    /// Creates a page template.
    public init(
        header: HeaderFooter? = nil,
        footer: HeaderFooter? = nil,
        watermark: Watermark? = nil,
        pictureWatermark: PictureWatermark? = nil,
        pageFrame: PageFrame? = nil
    ) {
        self.header = header
        self.footer = footer
        self.watermark = watermark
        self.pictureWatermark = pictureWatermark
        self.pageFrame = pageFrame
    }
}
