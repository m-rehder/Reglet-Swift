import RegletCore

/// A font of a `PdfCanvas`: a family of the font collection and its style. Without a matching font
/// in `PdfWriteOptions.fontCollection`, a standard font is used.
public struct PdfCanvasFont: Hashable, Sendable {
    public let family: String
    public let bold: Bool
    public let italic: Bool

    public init(_ family: String, bold: Bool = false, italic: Bool = false) {
        self.family = family
        self.bold = bold
        self.italic = italic
    }
}

/// Which point of the text `PdfCanvasPage.drawText` places at the given position. The line box runs
/// from the ascender above the baseline to the descender below it (hhea of the font file; for a
/// standard font the values of Arial, Times New Roman and Courier New).
public enum TextAnchor: Sendable, CaseIterable {
    /// Left end of the baseline.
    case baselineLeft
    /// Centre of the baseline.
    case baselineCenter
    /// Right end of the baseline.
    case baselineRight
    /// Top left of the line box (the baseline lies one ascender lower).
    case topLeft
    /// Top centre of the line box.
    case topCenter
    /// Top right of the line box.
    case topRight
    /// Left end of the line box's vertical centre (half way between ascender and descender).
    case centerLeft
    /// Centre of the line box.
    case center
    /// Right end of the line box's vertical centre.
    case centerRight
}

/// A PDF drawn page by page at fixed coordinates, without the flow layout: text, lines, rectangles
/// and images (ADR-0037 of the .NET reference). Units are points, the origin is the top left of the
/// page and y points down. The file is written with the same `PdfWriteOptions` as a flow document
/// (fonts embedded and subset, PDF/A, encryption, viewer settings), and its text is extracted by
/// `PdfDocumentReader`.
public final class PdfCanvas {
    /// Title, author, creator and the other metadata of the file.
    public var metadata = DocumentMetadata()
    /// The pages added so far.
    public private(set) var pages: [PdfCanvasPage] = []

    private let options: PdfWriteOptions
    private let shared: PdfCanvasShared

    /// Creates an empty canvas document; the fonts of `PdfWriteOptions.fontCollection` are drawn
    /// and measured.
    /// - Throws: `RegletError` if a font of the options cannot be used.
    public init(options: PdfWriteOptions = .default) throws {
        self.options = options
        // Measuring goes through the same kind of catalog the writer builds, so width and drawing agree.
        let file = PdfFileWriter(counting: true)
        let resources = PdfResourceManager()
        shared = PdfCanvasShared(PdfFontCatalog(
            PdfStandardFontManager(file, resources), embeddedFonts: PdfTrueTypeFontManager(file, resources, kerning: options.kerning, ligatures: options.ligatures),
            embeddedSources: try PdfDocumentBuilder.resolveFonts(options),
            requireEmbeddedFonts: options.pdfA != .none, defaultFamily: DocumentDefaults.default.fontFamily,
            requireGlyphs: options.pdfUA))
    }

    /// Adds a page; landscape swaps width and height.
    @discardableResult
    public func addPage(_ size: PageSize, orientation: PageOrientation = .portrait) -> PdfCanvasPage {
        let landscape = orientation == .landscape
        let page = PdfCanvasPage(
            shared, size: size, orientation: orientation,
            width: landscape ? size.height.points : size.width.points,
            height: landscape ? size.width.points : size.height.points)
        pages.append(page)
        return page
    }

    /// The width of a text in points, exactly as `PdfCanvasPage.drawText` draws it (shaping,
    /// kerning, same font).
    public func measureText(_ text: String, font: PdfCanvasFont, size: Double) -> Double {
        shared.measureText(text, font, size)
    }

    /// The vertical metrics of a font as the writer will draw it (the CSS layout).
    package func fontMetrics(_ font: PdfCanvasFont) -> PdfCanvasFontMetrics { shared.metrics(font) }

    /// Writes the pages as PDF.
    /// - Throws: `RegletError.invalidArgument` if no page was added; the errors of the PDF writer.
    @discardableResult
    public func write(to output: inout [UInt8], isCancelled: @escaping () -> Bool = { false }) throws -> WriteResult {
        let (document, options) = try toDocument()
        return try PdfDocumentWriter.write(document, to: &output, options: options, isCancelled: isCancelled)
    }

    /// The pages as a document of margin-less sections, and the options to write it with.
    /// - Throws: `RegletError.invalidArgument` if no page was added.
    func toDocument() throws -> (PortableDocument, PdfWriteOptions) {
        guard !pages.isEmpty else {
            throw RegletError.invalidArgument("The canvas has no page; call addPage first.")
        }
        let sections = try pages.map { page in
            try Section(
                blocks: [CanvasBlock(page)], pageSize: page.size, orientation: page.orientation,
                margins: PageMargins(.zero))
        }
        return (try PortableDocument(metadata, sections: sections), options)
    }

}

/// The vertical metrics of a canvas font in em, and whether its file is embedded.
package struct PdfCanvasFontMetrics: Sendable {
    package let ascentEm: Double
    package let descentEm: Double
    package let lineHeightEm: Double
    package let isEmbedded: Bool
}

/// What a canvas and its pages share (held by both, so no reference cycle).
private final class PdfCanvasShared {
    private let measureFonts: PdfFontCatalog
    private var images: [[UInt8]: ImageBlock] = [:]

    init(_ measureFonts: PdfFontCatalog) { self.measureFonts = measureFonts }

    func measureText(_ text: String, _ font: PdfCanvasFont, _ size: Double) -> Double {
        measureFonts.getFont(font.family, font.bold, font.italic).measure(text, size)
    }

    func metrics(_ font: PdfCanvasFont) -> PdfCanvasFontMetrics {
        let handle = measureFonts.getFont(font.family, font.bold, font.italic)
        return PdfCanvasFontMetrics(
            ascentEm: handle.metrics.ascentEm, descentEm: handle.metrics.descentEm,
            lineHeightEm: handle.metrics.lineHeightEm, isEmbedded: handle.isEmbedded)
    }

    /// One image block per distinct content, so the same bytes are embedded once.
    func image(_ data: [UInt8]) throws -> ImageBlock {
        if let existing = images[data] { return existing }
        let image = try ImageBlock(data, mediaType: try ImageInfo.read(data).mediaType)
        images[data] = image
        return image
    }
}

/// A page of a `PdfCanvas`. Coordinates are points from the top left of the page, y pointing down,
/// shifted by `translate(dx:dy:)`.
public final class PdfCanvasPage {
    /// The paper size.
    public let size: PageSize
    /// The orientation.
    public let orientation: PageOrientation
    /// The width of the page in points (after the orientation).
    public let width: Double
    /// The height of the page in points (after the orientation).
    public let height: Double

    private let shared: PdfCanvasShared
    private var operations: [(PdfPageRenderer, PdfImageManager) throws -> Void] = []
    private var bookmarks: [(name: String, y: Double)] = []
    private var states: [(x: Double, y: Double)] = []
    private var offsetX = 0.0
    private var offsetY = 0.0

    fileprivate init(_ shared: PdfCanvasShared, size: PageSize, orientation: PageOrientation, width: Double, height: Double) {
        self.shared = shared
        self.size = size
        self.orientation = orientation
        self.width = width
        self.height = height
    }

    /// Moves the origin of the following drawing.
    /// - Throws: `RegletError.invalidArgument` if a value is not finite.
    public func translate(dx: Double, dy: Double) throws {
        try Self.requireFinite(dx, dy)
        offsetX += dx
        offsetY += dy
    }

    /// Saves the current origin.
    public func saveState() { states.append((offsetX, offsetY)) }

    /// Restores the origin saved by the matching `saveState()`.
    /// - Throws: `RegletError.invalidArgument` if there is no saved state.
    public func restoreState() throws {
        guard let state = states.popLast() else {
            throw RegletError.invalidArgument("restoreState without a matching saveState.")
        }
        (offsetX, offsetY) = state
    }

    /// The width of a text in points, exactly as `drawText` draws it.
    public func measureText(_ text: String, font: PdfCanvasFont, size: Double) -> Double {
        shared.measureText(text, font, size)
    }

    /// Draws a single line of text; line breaks are not interpreted.
    /// - Parameters:
    ///   - anchor: Which point of the text lies at (x, y).
    ///   - color: Text colour; black by default.
    /// - Throws: `RegletError.invalidArgument` if the size is not positive or a value is not finite.
    public func drawText(
        _ text: String, font: PdfCanvasFont, size: Double, x: Double, y: Double,
        anchor: TextAnchor = .baselineLeft, color: Color = .black
    ) throws {
        try Self.requireFinite(size, x, y)
        guard size > 0 else { throw RegletError.invalidArgument("The font size must be positive.") }
        let left = x + offsetX, top = y + offsetY, pageHeight = height
        operations.append { renderer, _ in
            Self.writeText(renderer, text, font, size, left, top, anchor, color, pageHeight)
        }
    }

    /// Draws a straight line.
    /// - Throws: `RegletError.invalidArgument` if the width is negative or a value is not finite.
    public func drawLine(x1: Double, y1: Double, x2: Double, y2: Double, width: Double = 1, color: Color = .black) throws {
        try Self.requireFinite(x1, y1, x2, y2, width)
        guard width >= 0 else { throw RegletError.invalidArgument("The line width must not be negative.") }
        let ax = x1 + offsetX, ay = height - (y1 + offsetY), bx = x2 + offsetX, by = height - (y2 + offsetY)
        artifact { renderer in renderer.drawLine(ax, ay, bx, by, color, width, .single) }
    }

    /// Draws a rectangle, filled and/or outlined; with neither colour nothing is drawn.
    /// - Throws: `RegletError.invalidArgument` if the outline width is negative or a value is not finite.
    public func drawRectangle(
        x: Double, y: Double, width: Double, height: Double, fill: Color? = nil, stroke: Color? = nil,
        strokeWidth: Double = 1
    ) throws {
        try Self.requireFinite(x, y, width, height, strokeWidth)
        guard strokeWidth >= 0 else { throw RegletError.invalidArgument("The outline width must not be negative.") }
        let left = x + offsetX, bottom = self.height - (y + offsetY) - height
        artifact { renderer in
            if let fill { renderer.fillRectangle(left, bottom, width, height, fill) }
            if let stroke { renderer.strokeRectangle(left, bottom, width, height, strokeWidth, stroke) }
        }
    }

    /// Draws a PNG or JPEG image stretched into a rectangle. The same bytes drawn several times are
    /// embedded once.
    /// - Throws: `RegletError.image` if the bytes are neither PNG nor JPEG;
    ///   `RegletError.invalidArgument` if a value is not finite.
    public func drawImage(_ data: [UInt8], x: Double, y: Double, width: Double, height: Double) throws {
        try Self.requireFinite(x, y, width, height)
        let image = try shared.image(data)
        let left = x + offsetX, bottom = self.height - (y + offsetY) - height
        operations.append { (renderer: PdfPageRenderer, images: PdfImageManager) in
            let handle = try images.getImage(image)
            renderer.beginArtifact()
            renderer.drawImage(handle.resourceName, width, height, left, bottom)
            renderer.endArtifact()
        }
    }

    private static func writeText(
        _ renderer: PdfPageRenderer, _ text: String, _ font: PdfCanvasFont, _ size: Double, _ left: Double,
        _ top: Double, _ anchor: TextAnchor, _ color: Color, _ pageHeight: Double
    ) {
        let handle = renderer.fontCatalog.getFont(font.family, font.bold, font.italic)
        let textWidth = handle.measure(text, size)
        let startX: Double
        switch anchor {
        case .baselineCenter, .topCenter, .center: startX = left - textWidth / 2
        case .baselineRight, .topRight, .centerRight: startX = left - textWidth
        default: startX = left
        }
        let ascent = handle.metrics.ascentEm * size
        let descent = handle.metrics.descentEm * size
        let baseline: Double
        switch anchor {
        case .topLeft, .topCenter, .topRight: baseline = top + ascent
        case .centerLeft, .center, .centerRight: baseline = top + (ascent - descent) / 2
        default: baseline = top
        }
        renderer.beginStructure("P", nil)
        renderer.writeLine(handle, text, size, color, startX, pageHeight - baseline)
        renderer.endStructure()
    }

    /// Draws the recorded operations onto the current PDF page and registers its named destinations.
    func render(_ renderer: PdfPageRenderer, _ images: PdfImageManager, bookmark: ((String, Double) -> Void)? = nil) throws {
        for operation in operations { try operation(renderer, images) }
        for (name, y) in bookmarks { bookmark?(name, height - y) }
    }

    // The drawing of the CSS layout (RegletCss): PDF coordinates of the page (origin bottom left), no checks, no offset.

    /// Text on a baseline, with letter spacing; the font comes from the page's own catalog when it is drawn.
    package func layoutText(_ text: String, font: PdfCanvasFont, size: Double, color: Color, x: Double, baseline: Double, characterSpacing: Double = 0) {
        operations.append { renderer, _ in
            let handle = renderer.fontCatalog.getFont(font.family, font.bold, font.italic)
            renderer.writeLine(handle, text, size, color, x, baseline, characterSpacing)
        }
    }

    /// A filled rectangle, its corners rounded by `radius`.
    package func layoutFill(x: Double, y: Double, width: Double, height: Double, radius: Double = 0, color: Color) {
        artifact { renderer in renderer.fillRoundedRectangle(x, y, width, height, (radius, radius, radius, radius), color) }
    }

    /// The outline of a rectangle with rounded corners.
    package func layoutStrokeRounded(x: Double, y: Double, width: Double, height: Double, radius: Double, lineWidth: Double, color: Color) {
        artifact { renderer in renderer.strokeRoundedRectangle(x, y, width, height, radius, lineWidth, color) }
    }

    /// A straight line, solid, dashed or dotted.
    package func layoutLine(x1: Double, y1: Double, x2: Double, y2: Double, width: Double, color: Color, style: TextUnderlineStyle) {
        artifact { renderer in renderer.drawLine(x1, y1, x2, y2, color, width, style) }
    }

    /// An underline, line-through or overline.
    package func layoutRule(x1: Double, x2: Double, y: Double, thickness: Double, color: Color) {
        artifact { renderer in renderer.drawRule(color, x1, x2, y, thickness, .single) }
    }

    /// A picture (PNG, JPEG or SVG) stretched into a rectangle; the warnings of an SVG go to `warn`.
    /// `tag` is the picture's figure element; without one it is an artifact.
    package func layoutImage(_ data: [UInt8], type: ImageMediaType, x: Double, y: Double, width: Double, height: Double, tag: PdfTag? = nil, warn: @escaping (String) -> Void) {
        operations.append { renderer, images in
            if let tag { renderer.beginTagged(tag, tag.key) } else { renderer.beginArtifact() }
            defer { if tag != nil { renderer.endTagged() } else { renderer.endArtifact() } }
            if type == .svg {
                let (drawing, warnings) = SvgConverter.tryConvert(data, alphaState: renderer.alphaState, registerGradient: renderer.registerSvgGradient,
                    registerForm: renderer.registerSvgForm,
                    registerMask: renderer.registerSvgMask,
                    renderText: renderer.renderSvgText,
                    registerImage: { data, mediaType in
                        guard let block = try? ImageBlock(data, mediaType: mediaType), let handle = try? images.getImage(block) else { return nil }
                        return (handle.resourceName, handle.width, handle.height)
                    },
                    registerPattern: renderer.registerSvgPattern,
                    registerAlphaMask: renderer.registerSvgAlphaMask)
                for warning in warnings { warn(warning) }
                if let drawing { renderer.drawVector(drawing, width, height, x, y) }
                return
            }
            let handle = try images.getImage(try ImageBlock(data, mediaType: type))
            renderer.drawImage(handle.resourceName, width, height, x, y)
        }
    }

    /// A link over the text from `x1` to `x2` on a baseline; a target `#name` goes to a named destination.
    package func layoutLink(_ target: String, x1: Double, x2: Double, baseline: Double, fontSize: Double, tag: PdfTag? = nil) {
        operations.append { renderer, _ in renderer.addLinkAnnotation(target, x1, x2, baseline, fontSize, tag: tag) }
    }

    /// A named destination at a height from the top of the page.
    package func layoutBookmark(_ name: String, y: Double) { bookmarks.append((name, y)) }

    /// Clips what follows to a rectangle until `layoutEndClip`.
    package func layoutBeginClip(x: Double, y: Double, width: Double, height: Double) {
        operations.append { renderer, _ in renderer.beginClip(x, y, width, height) }
    }

    package func layoutEndClip() { operations.append { renderer, _ in renderer.endClip() } }

    /// Moves what follows, links included, until `layoutEndTranslation`.
    package func layoutBeginTranslation(dx: Double, dy: Double) {
        operations.append { renderer, _ in renderer.beginTranslation(dx, dy) }
    }

    package func layoutEndTranslation() { operations.append { renderer, _ in renderer.endTranslation() } }

    /// Starts drawings that are no content of the document (a margin box: a pagination of the page).
    package func layoutBeginArtifact() { operations.append { renderer, _ in renderer.beginArtifact() } }

    /// Ends what `layoutBeginArtifact` started.
    package func layoutEndArtifact() { operations.append { renderer, _ in renderer.endArtifact() } }

    /// Starts content of a structure element (the tagged PDF of the CSS layout); `key` places it among the element's kids.
    package func layoutBeginTagged(_ tag: PdfTag, key: Int64) { operations.append { renderer, _ in renderer.beginTagged(tag, key) } }

    /// Ends what `layoutBeginTagged` started.
    package func layoutEndTagged() { operations.append { renderer, _ in renderer.endTagged() } }

    /// Graphics carry no content, so a tagged reader skips them.
    private func artifact(_ draw: @escaping (PdfPageRenderer) -> Void) {
        operations.append { renderer, _ in
            renderer.beginArtifact()
            draw(renderer)
            renderer.endArtifact()
        }
    }

    // A non-finite number would make the content stream unreadable.
    private static func requireFinite(_ values: Double...) throws {
        guard values.allSatisfy(\.isFinite) else { throw RegletError.invalidArgument("A canvas value must be finite.") }
    }
}
