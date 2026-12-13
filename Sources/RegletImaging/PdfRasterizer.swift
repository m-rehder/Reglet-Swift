import Foundation
import RegletCore
import RegletFonts
import RegletPdf

/// Options for `PdfRasterizer`.
public struct PdfRasterOptions: Sendable {
    /// The default options: 96 pixels an inch, no password.
    public static let `default` = PdfRasterOptions()

    /// Pixels an inch (1 to 2,400); 96 by default, as a screen shows a page at 100 %.
    public var resolution: Double

    /// The password of an encrypted PDF, or nil.
    public var password: String?

    /// The fonts that stand in for fonts a PDF names but does not embed (Helvetica, Times, Courier and others): the same
    /// family, else one of its class (Arial, Liberation Sans and the like), stretched to the PDF's widths. Nil for the
    /// installed fonts (`FontCollection.fromSystem()`, read once); `FontCollection.empty` leaves such text out with a
    /// warning.
    public var fontCollection: FontCollection?

    public init(resolution: Double = 96, password: String? = nil, fontCollection: FontCollection? = nil) {
        self.resolution = resolution
        self.password = password
        self.fontCollection = fontCollection
    }
}

/// A page drawn as a PNG image.
public struct PdfPageImage: Sendable {
    /// The PNG file: RGB on white, no transparency.
    public let png: [UInt8]

    /// Its width in pixels.
    public let width: Int

    /// Its height in pixels.
    public let height: Int

    /// What the page holds and the image leaves out.
    public let warnings: [ReadWarning]
}

/// Draws PDF pages as PNG images with Reglet's own renderer (ADR-0053 phases 7a to 7c): filled and stroked paths with
/// anti-aliasing, the non-zero and even-odd rules, line widths, caps, joins and dashes, clipping, form XObjects,
/// annotation appearances, grey, RGB and CMYK colours and constant opacity; text in embedded TrueType, CFF, Type 1 and
/// Type 3 fonts, and in installed fonts for those that are not embedded; images (JPEG, CCITT fax and unfiltered or
/// Flate data, with stencil, colour-key and soft masks) placed as poppler places them; shadings and tiling patterns;
/// spot colours through their tint transforms; blend modes, soft masks and transparency groups. JPEG 2000 and JBIG2
/// images are not drawn yet and are reported.
public enum PdfRasterizer {
    /// The installed fonts, read on first use.
    private static let systemFonts = FontCollection.fromSystem()

    /// Counts the pages of a PDF.
    /// - Throws: `RegletError.validation` when the file is not a PDF or is damaged.
    public static func countPages(_ pdf: [UInt8], options: PdfRasterOptions = .default) throws -> Int {
        try ReaderGuard.run("PDF") { try PdfPageOperations.collectPages(try PdfFile.load(pdf, password: options.password)).count }
    }

    /// Draws one page, counted from 1; `isCancelled` stops a long page.
    /// - Throws: `RegletError.invalidArgument` when the page or the resolution is out of range,
    ///   `RegletError.validation` when the file is not a PDF or is damaged, `RegletError.image` when the image would
    ///   exceed `ResourceLimits.maxImagePixels`.
    public static func renderPage(
        _ pdf: [UInt8], pageNumber: Int, options: PdfRasterOptions = .default, isCancelled: @escaping () -> Bool = { false }
    ) throws -> PdfPageImage {
        try checkResolution(options)
        let (file, pages) = try ReaderGuard.run("PDF") { () throws -> (PdfFile, [PdfPageOperations.PageEntry]) in
            let loaded = try PdfFile.load(pdf, password: options.password)
            return (loaded, try PdfPageOperations.collectPages(loaded))
        }

        if pages.isEmpty { throw RegletError.validation("PDF: the file has no pages.") }
        guard pageNumber >= 1 && pageNumber <= pages.count else {
            throw RegletError.invalidArgument("The page number \(pageNumber) is not between 1 and \(pages.count).")
        }

        return try ReaderGuard.run("PDF") { try render(file, pages[pageNumber - 1], options, isCancelled) }
    }

    /// Draws every page.
    /// - Throws: as `renderPage`.
    public static func renderPages(
        _ pdf: [UInt8], options: PdfRasterOptions = .default, isCancelled: @escaping () -> Bool = { false }
    ) throws -> [PdfPageImage] {
        try checkResolution(options)
        return try ReaderGuard.run("PDF") {
            let file = try PdfFile.load(pdf, password: options.password)
            return try PdfPageOperations.collectPages(file).map { try render(file, $0, options, isCancelled) }
        }
    }

    static func checkResolution(_ options: PdfRasterOptions) throws {
        guard options.resolution >= 1 && options.resolution <= 2400 else {
            throw RegletError.invalidArgument("The resolution must be between 1 and 2,400 pixels an inch.")
        }
    }

    /// A page's size in device pixels (and in points) and the mapping from PDF space (y up) to them (y down), turned as
    /// /Rotate says; `scale` is the device pixels a point.
    /// - Throws: `RegletError.image` when the page would exceed `ResourceLimits.maxImagePixels`.
    static func frame(
        _ file: PdfFile, _ page: PdfDictionary, _ inherited: PdfDictionary, scale: Double, warn: (String) -> Void
    ) throws -> (width: Int, height: Int, device: Affine, points: Double, pointsHigh: Double) {
        // The crop box is what a viewer shows; the media box stands in, A4 when neither is usable.
        // ISO 32000-1, 7.7.3.3: the crop box is cut to the media box.
        let media = try pageBox(file, page["MediaBox"] ?? inherited["MediaBox"])
        var box: PdfPagePainter.Box?
        if let crop = try pageBox(file, page["CropBox"] ?? inherited["CropBox"]) {
            if let within = media {
                box = (max(crop.x0, within.x0), max(crop.y0, within.y0), min(crop.x1, within.x1), min(crop.y1, within.y1))
            } else {
                box = crop
            }
        } else {
            box = media
        }
        if let cut = box, cut.x1 <= cut.x0 || cut.y1 <= cut.y0 { box = media }
        if box == nil {
            warn("PDF raster: a page without a usable /MediaBox is drawn as A4.")
            box = (0, 0, 595.276, 841.89)
        }

        let (x0, y0, x1, y1) = box!
        let turn = try file.integer(page["Rotate"] ?? inherited["Rotate"]) ?? 0
        let rotate = Int((turn % 360 + 360) % 360) / 90 * 90
        let (boxWidth, boxHeight) = rotate == 90 || rotate == 270 ? (y1 - y0, x1 - x0) : (x1 - x0, y1 - y0)
        // A part of a pixel counts as a whole one (as poppler does), past rounding noise.
        let width = max(1, Int((boxWidth * scale - 1e-6).rounded(.up)))
        let height = max(1, Int((boxHeight * scale - 1e-6).rounded(.up)))
        if Int64(width) * Int64(height) > Int64(ResourceLimits.default.maxImagePixels) {
            throw RegletError.image("The page image of \(width) × \(height) pixels exceeds the pixel limit.")
        }

        // PDF space (y up) to pixels (y down), turned as /Rotate says (clockwise).
        let device: Affine
        switch rotate {
        case 90: device = Affine(a: 0, b: scale, c: scale, d: 0, e: -y0 * scale, f: -x0 * scale)
        case 180: device = Affine(a: -scale, b: 0, c: 0, d: scale, e: x1 * scale, f: -y0 * scale)
        case 270: device = Affine(a: 0, b: -scale, c: -scale, d: 0, e: y1 * scale, f: x1 * scale)
        default: device = Affine(a: scale, b: 0, c: 0, d: -scale, e: -x0 * scale, f: y1 * scale)
        }

        return (width, height, device, boxWidth, boxHeight)
    }

    private static func render(
        _ file: PdfFile, _ entry: PdfPageOperations.PageEntry, _ options: PdfRasterOptions, _ isCancelled: @escaping () -> Bool
    ) throws -> PdfPageImage {
        let resolution = options.resolution
        if isCancelled() { throw RegletError.write("The render operation was cancelled.") }
        guard let page = try file.dictionary(.reference(entry.page)) else {
            throw RegletError.validation("PDF: a page object is missing.")
        }

        var warnings: [ReadWarning] = []
        let warn: (String) -> Void = { message in
            if !warnings.contains(where: { $0.message == message }) { warnings.append(ReadWarning(message)) }
        }

        let (width, height, device, _, _) = try frame(file, page, entry.inherited, scale: resolution / 72, warn: warn)

        let painter = PdfPagePainter(
            file: file, width: width, height: height, fonts: { options.fontCollection ?? systemFonts }, warn: warn, isCancelled: isCancelled)
        let resources = try file.dictionary(page["Resources"] ?? entry.inherited["Resources"])
        try painter.run(try PdfDocumentReader.readContents(file, page), resources, device)
        try painter.drawAnnotations(page, device)
        return PdfPageImage(png: try painter.toPng(), width: width, height: height, warnings: warnings)
    }

    private static func pageBox(_ file: PdfFile, _ value: PdfValue?) throws -> PdfPagePainter.Box? {
        guard let array = try file.array(value), array.count == 4 else { return nil }
        var numbers: [Double] = []
        for item in array {
            guard let number = try file.number(item), number.isFinite else { return nil }
            numbers.append(number)
        }

        let (left, right) = (min(numbers[0], numbers[2]), max(numbers[0], numbers[2]))
        let (bottom, top) = (min(numbers[1], numbers[3]), max(numbers[1], numbers[3]))

        // ISO 32000-1, annex C: a side of at most 14,400 units.
        return right - left > 0 && right - left <= 14_400 && top - bottom > 0 && top - bottom <= 14_400 ? (left, bottom, right, top) : nil
    }
}
