import Foundation
import RegletCore
import RegletFonts
import RegletPdf

/// Runs a page's content stream onto RGB pixels (ADR-0053 phases 7a to 7c: paths, clipping, forms, colours, text, images).
final class PdfPagePainter {
    static let maxFormDepth = 16
    static let maxSavedStates = 1024
    static let maxOperands = 4096

    /// The points one painting operation may flatten and outline into (dashes and joins included).
    static let maxShapePoints = 4_000_000

    /// The bytes of clip masks one page may allocate; further clips stand in by their bounding box.
    static let maxMaskBytes: Int64 = 256 * 1024 * 1024

    /// How far a curve's chords may stray from it, in pixels.
    static let tolerance = 0.2

    /// The work one page may cost (pixels and edge crossings visited); a hostile file could ask for more.
    static var maxWork: Int64 = 1_000_000_000

    /// The clips one XPS element may sit in, as nested canvases.
    static let maxVectorClips = 64

    /// The bytes of XPS markup one page may write.
    static let maxMarkup = 64_000_000

    typealias Box = (x0: Double, y0: Double, x1: Double, y1: Double)
    typealias Color = (r: Double, g: Double, b: Double)

    /// Clip coverage for the pixels of a box; outside it nothing is visible.
    final class Mask {
        let x, y, width, height: Int
        let data: [UInt8]

        init(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ data: [UInt8]) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.data = data
        }

        func at(_ px: Int, _ py: Int) -> UInt8 {
            px >= x && px < x + width && py >= y && py < y + height ? data[(py - y) * width + (px - x)] : 0
        }
    }

    /// A colour space as far as the rasterizer maps it to RGB.
    final class ColorSpace {
        let kind: String
        let components: Int
        let base: ColorSpace?
        let high: Int
        let lookup: [UInt8]?

        /// A spot colour's tint transform.
        let function: PdfFunction?

        /// Separation /None: paints nothing.
        let nonMarking: Bool

        /// CIE-based spaces: the white point, then CalGray's gamma; CalRGB's three gammas and its matrix; Lab's ranges of a* and b*.
        let calibration: [Double]?

        /// - Parameter base: an indexed space's base, a spot colour's alternate, a pattern space's underlying space.
        init(_ kind: String, _ components: Int, base: ColorSpace? = nil, high: Int = 0, lookup: [UInt8]? = nil, function: PdfFunction? = nil, nonMarking: Bool = false,
             calibration: [Double]? = nil) {
            self.calibration = calibration
            self.kind = kind
            self.components = components
            self.base = base
            self.high = high
            self.lookup = lookup
            self.function = function
            self.nonMarking = nonMarking
        }

        static let gray = ColorSpace("Gray", 1)
        static let rgb = ColorSpace("RGB", 3)
        static let cmyk = ColorSpace("CMYK", 4)
        static let pattern = ColorSpace("Pattern", 0)

        var initial: [Double] {
            switch kind {
            case "CMYK": return [0, 0, 0, 1]
            case "Lab" where calibration != nil:
                let lab = calibration!
                return [0, PdfPagePainter.labDefault(lab[3], lab[4]), PdfPagePainter.labDefault(lab[5], lab[6])]
            case "Spot": return [Double](repeating: 1, count: components)
            default: return [Double](repeating: 0, count: components)
            }
        }
    }

    struct GraphicsState {
        var ctm = Affine.identity

        /// The space patterns map into (ISO 32000-1, 8.7.3.1): the page's, or a form's where a form uses them.
        var patternBase = Affine.identity
        var fillSpace = ColorSpace.gray
        var strokeSpace = ColorSpace.gray
        var fillColor: Color? = (0, 0, 0)
        var strokeColor: Color? = (0, 0, 0)
        var lineWidth = 1.0
        var cap = 0
        var join = 0
        var miterLimit = 10.0
        var dashes: [Double] = []
        var dashPhase = 0.0
        var fillAlpha = 1.0

        /// The blend mode (0 Normal, then as `blendModes`) and the soft mask (ISO 32000-1, 11.6).
        var blend = 0
        var softMask: StateMask?
        var strokeAlpha = 1.0

        // Patterns: the pattern object and the colour of an uncoloured one.
        var fillPattern: PdfValue?
        var strokePattern: PdfValue?
        var fillPatternColor: Color?
        var strokePatternColor: Color?

        // The text state (ISO 32000-1, 9.3).
        var font: RasterFont?
        var fontSize = 0.0
        var charSpacing = 0.0
        var wordSpacing = 0.0
        var horizontalScale = 1.0
        var leading = 0.0
        var rise = 0.0
        var render = 0

        /// The clip as a rectangle in pixels and, for any other shape, a coverage mask.
        var clipBox: Box?
        var clipMask: Mask?

        /// In vector mode, the clip as XPS geometry.
        var vectorClip: XpsClip?
    }

    let file: PdfFile
    let width: Int
    let height: Int
    var pixels: [UInt8]

    /// How opaque each pixel is: the page starts transparent and is laid on white paper at the end, as pdftoppm does.
    var alpha: [UInt8]

    /// The pixels the buffer being drawn into covers: the page, or a group's box.
    var bufferLeft = 0
    var bufferTop = 0
    var bufferWidth: Int
    var bufferHeight: Int

    /// Within a non-isolated group, the alpha of what lies under it (Splash's alpha0).
    var alpha0: [UInt8]?

    /// Within a knockout group, the buffer the group is drawn over: each element replaces what the group drew before it
    /// by its shape, and blends with this backdrop (Splash's `groupBackBitmap`).
    var knockout: Backdrop?

    /// Whether hairlines are set on pixel centres (stroke adjustment): poppler does so on the page only; groups, soft
    /// masks and pattern tiles are drawn by a Splash of their own without it.
    var strokeAdjust = true

    /// Blend mode arrays read on this page, by their ExtGState.
    var blendArrays: [ObjectIdentifier: (key: PdfDictionary, mode: Int?)] = [:]

    /// Isolated soft masks made on this page, by their dictionary (kept alive with them), with the state their group inherited (16 each at most).
    var softMasks: [ObjectIdentifier: (key: PdfDictionary, entries: [(state: GraphicsState, resources: PdfDictionary?, mask: StateMask)])] = [:]
    let raster: ScanlineRasterizer
    let warn: (String) -> Void
    let isCancelled: () -> Bool
    var fontCache: FontCache!
    var loadedFonts: [ObjectIdentifier: RasterFont] = [:]
    var textMatrix = Affine.identity
    var lineMatrix = Affine.identity
    var textClip: RasterPath?
    var state = GraphicsState()
    var path = RasterPath()
    var pendingClip: Bool?
    var work: Int64 = 0
    var operations = 0
    var maskBytes: Int64 = 0
    var stopped = false

    /// The page's device pixels a point (poppler's resolution over 72), on the root painter.
    var deviceScale = 1.0

    /// Pattern tiles kept for the page, by pattern, scale and bitmap size (on the root painter).
    var tiles: [TileKey: (key: PdfDictionary, pixels: [UInt8], alpha: [UInt8])] = [:]

    /// The page's painter: pattern tiles are drawn by painters of their own that share its work and memory limits.
    weak var parentRoot: PdfPagePainter?
    var root: PdfPagePainter { parentRoot ?? self }
    let fonts: () -> FontCollection

    /// PDF functions read on this page (the root's is shared with the tiles).
    let functionCache = PdfFunction.Cache()

    /// Pattern tiles and shading sources kept for reuse, by their dictionary (kept alive with them).
    var patternCache: [ObjectIdentifier: (key: PdfDictionary, matrix: Affine, color: Color?, source: PixelSource)] = [:]
    var patternCacheBytes: Int64 = 0
    var patternDepth = 0

    /// The nesting the content runs at: a pattern's tile drawn from there goes on counting from it.
    var currentDepth = 0

    /// The pattern a stencil mask being drawn paints with, if its fill is one.
    var stencilPattern: PixelSource?

    /// Decoded images by their dictionary (nil for one that cannot be drawn), up to `maxImageCacheBytes`.
    var images: [ObjectIdentifier: (key: PdfDictionary, source: ImageSource?)] = [:]
    var imageBytes: Int64 = 0

    /// The XPS page in vector mode (ADR-0053 phase 8): what XPS can draw goes there as elements; the rest is drawn as pixels,
    /// which go there as an image before the next element, so that the order stays. Only the page's root painter has it.
    let vector: XpsPage?

    /// The device pixels drawn since the last element went to the XPS page (empty while x0 > x1).
    var dirty = (x0: Int.max, y0: Int.max, x1: Int.min, y1: Int.min)

    /// Transparency groups (and soft masks being drawn) open on their own surfaces: what they hold is drawn as pixels.
    var surfaces = 0

    /// The XPS markup charged to the work so far.
    var markupCharged = 0

    init(file: PdfFile, width: Int, height: Int, fonts: @escaping () -> FontCollection, warn: @escaping (String) -> Void, isCancelled: @escaping () -> Bool,
         vector: XpsPage? = nil) {
        self.vector = vector
        self.file = file
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 255, count: width * height * 3)
        alpha = [UInt8](repeating: 0, count: width * height)
        (bufferWidth, bufferHeight) = (width, height)
        raster = ScanlineRasterizer(width: width, height: height)
        self.warn = warn
        self.isCancelled = isCancelled
        self.fonts = fonts
        fontCache = FontCache(fonts) { [unowned self] stream in try self.decoded(stream) }
    }

    /// A painter for a pattern's tile, sharing the page's limits.
    convenience init(parent: PdfPagePainter, width: Int, height: Int) {
        self.init(file: parent.file, width: width, height: height, fonts: parent.fonts, warn: parent.warn, isCancelled: parent.isCancelled)
        parentRoot = parent.root
        patternDepth = parent.patternDepth + 1
        strokeAdjust = false
    }

    func run(_ content: [UInt8], _ resources: PdfDictionary?, _ device: Affine) throws {
        state = GraphicsState(ctm: device, patternBase: device)
        deviceScale = abs(device.a * device.d - device.b * device.c).squareRoot()
        try execute(content, resources, depth: 0)
    }

    func toPng() throws -> [UInt8] {
        // Splash's compositeBackground: what is not opaque is laid on white, rounded.
        var paper = [UInt8](repeating: 255, count: pixels.count)
        for pixel in 0..<alpha.count {
            let opacity = Int(alpha[pixel])
            for channel in 0..<3 {
                let at = pixel * 3 + channel
                switch opacity {
                case 0: paper[at] = 255
                case 255: paper[at] = pixels[at]
                default: paper[at] = UInt8(Self.div255((255 - opacity) * 255 + opacity * Int(pixels[at])))
                }
            }
        }
        return try PngEncoder.encode(width: width, height: height, components: 3, samples: paper, alpha: nil)
    }

    static func div255(_ value: Int) -> Int { (value + (value >> 8) + 0x80) >> 8 }

    /// Splash's pipe for one pixel: the source's alpha over the destination's, the colour weighted by them and divided
    /// (truncated) by the resulting alpha.
    static func put(
        _ pixels: UnsafeMutableBufferPointer<UInt8>, _ alpha: UnsafeMutableBufferPointer<UInt8>, _ pixel: Int,
        _ source: Int, _ red: Int, _ green: Int, _ blue: Int
    ) {
        let at = pixel * 3
        if source >= 255 {
            (pixels[at], pixels[at + 1], pixels[at + 2]) = (UInt8(red), UInt8(green), UInt8(blue))
            alpha[pixel] = 255
            return
        }

        let under = Int(alpha[pixel])
        let result = source + under - div255(source * under)
        if result == 0 { return }
        pixels[at] = UInt8(((result - source) * Int(pixels[at]) + source * red) / result)
        pixels[at + 1] = UInt8(((result - source) * Int(pixels[at + 1]) + source * green) / result)
        pixels[at + 2] = UInt8(((result - source) * Int(pixels[at + 2]) + source * blue) / result)
        alpha[pixel] = UInt8(result)
    }

    /// Draws the normal appearance of each visible annotation (form fields, stamps, comments' icons).
    func drawAnnotations(_ page: PdfDictionary, _ device: Affine) throws {
        guard let annotations = try file.array(page["Annots"]) else { return }
        for item in annotations {
            spend(1)
            guard !stopped, let annotation = try file.dictionary(item), try file.name(annotation["Subtype"]) != "Popup" else { continue }

            // Hidden (2) and NoView (32) annotations are not shown.
            guard (try file.integer(annotation["F"]) ?? 0) & (2 | 32) == 0,
                  let appearances = try file.dictionary(annotation["AP"]),
                  let rect = try numbers(annotation["Rect"], 4) else { continue }

            let normal = appearances["N"]
            var form = try file.getStream(normal)
            if form == nil, let state = try file.name(annotation["AS"]) {
                form = try file.getStream(try file.dictionary(normal)?[state])
            }
            guard let form else { continue }

            // ISO 32000-1, 12.5.5: the form's box, through its matrix, is fitted into the annotation's rectangle.
            let matrix = try self.matrix(form.dictionary["Matrix"]) ?? .identity
            guard let box = try numbers(form.dictionary["BBox"], 4) else { continue }
            let corners = [matrix.apply(box[0], box[1]), matrix.apply(box[2], box[1]), matrix.apply(box[0], box[3]), matrix.apply(box[2], box[3])]
            let xs = corners.map { $0.x }, ys = corners.map { $0.y }
            let (left, right) = (xs.min()!, xs.max()!)
            let (bottom, top) = (ys.min()!, ys.max()!)
            let (rectLeft, rectBottom) = (min(rect[0], rect[2]), min(rect[1], rect[3]))
            let (rectWidth, rectHeight) = (abs(rect[2] - rect[0]), abs(rect[3] - rect[1]))
            guard right - left > 0 && top - bottom > 0 else { continue }

            var fit = Affine(a: rectWidth / (right - left), b: 0, c: 0, d: rectHeight / (top - bottom), e: 0, f: 0)
            fit.e = rectLeft - left * fit.a
            fit.f = rectBottom - bottom * fit.d
            state = GraphicsState(ctm: device.after(fit))
            try drawForm(form, nil, depth: 0)
        }
    }

    func execute(_ content: [UInt8], _ resources: PdfDictionary?, depth: Int) throws {
        let outerDepth = currentDepth
        currentDepth = depth
        defer { currentDepth = outerDepth }
        try executeAt(content, resources, depth: depth)
    }

    private func executeAt(_ content: [UInt8], _ resources: PdfDictionary?, depth: Int) throws {
        let parser = PdfObjectParser(PdfLexer(content))
        var operands: [PdfValue] = []
        var saved: [GraphicsState] = []
        while !stopped {
            let token = parser.peek(0)
            if token.kind == .endOfFile { break }
            if token.kind != .keyword {
                if operands.count > Self.maxOperands { operands.removeAll(keepingCapacity: true) }
                // Damage keeps what was drawn, as viewers do: a stray "]" or ">>" is skipped, operands cut short end the stream.
                if token.kind == .arrayClose || token.kind == .dictionaryClose {
                    _ = parser.advance()
                    spend(16)
                    warn("PDF raster: damaged content is skipped.")
                    continue
                }
                do {
                    operands.append(try parser.parseValue())
                } catch RegletError.validation {
                    warn("PDF raster: damaged content is left out from where it cannot be read.")
                    break
                }
                continue
            }

            let operation = parser.advance().text ?? ""
            operations += 1
            if operations % 256 == 0 && isCancelled() {
                throw RegletError.write("The render operation was cancelled.")
            }

            // Every operator costs (as much as a few pixels take), so that forms drawing forms cannot run on without painting.
            spend(16)

            if operation == "BI" {
                try drawInlineImage(content, parser, resources)
            } else {
                try operate(operation, operands, resources, &saved, depth)
            }

            operands.removeAll(keepingCapacity: true)
        }
    }

    func operate(_ operation: String, _ operands: [PdfValue], _ resources: PdfDictionary?, _ saved: inout [GraphicsState], _ depth: Int) throws {
        func n(_ index: Int) -> Double {
            guard index >= 0 && index < operands.count else { return .nan }
            switch operands[index] {
            case let .integer(value): return Double(value)
            case let .real(value): return value
            default: return .nan
            }
        }

        func has(_ count: Int) -> Bool {
            operands.count >= count && (operands.count - count..<operands.count).allSatisfy { n($0).isFinite }
        }

        // Operands are taken from the end, as viewers do when a stream has stray values before them.
        func a(_ count: Int, _ index: Int) -> Double { n(operands.count - count + index) }

        func lastName() -> String? {
            if case let .name(name)? = operands.last { return name }
            return nil
        }

        switch operation {
        case "q":
            if saved.count < Self.maxSavedStates {
                saved.append(state)
            } else {
                warn("PDF raster: graphics states nested too deep are not saved.")
            }
        case "Q":
            if let last = saved.popLast() { state = last }
        case "cm" where has(6):
            state.ctm = state.ctm.after(Affine(a: a(6, 0), b: a(6, 1), c: a(6, 2), d: a(6, 3), e: a(6, 4), f: a(6, 5)))
        case "w" where has(1): state.lineWidth = abs(a(1, 0))
        case "J" where has(1): state.cap = clampToInt(a(1, 0), 0, 2)
        case "j" where has(1): state.join = clampToInt(a(1, 0), 0, 2)
        case "M" where has(1): state.miterLimit = max(1, a(1, 0))
        case "d" where operands.count >= 2:
            if case let .array(items) = operands[operands.count - 2] { try setDash(items, n(operands.count - 1)) }
        case "gs":
            if let name = lastName() { try applyExtGState(try resource(resources, "ExtGState", name), resources, depth: depth) }

        // Path construction.
        case "m" where has(2): path.moveTo(a(2, 0), a(2, 1))
        case "l" where has(2): path.lineTo(a(2, 0), a(2, 1))
        case "c" where has(6): path.curveTo(a(6, 0), a(6, 1), a(6, 2), a(6, 3), a(6, 4), a(6, 5))
        case "v" where has(4):
            if let current = path.current { path.curveTo(current.x, current.y, a(4, 0), a(4, 1), a(4, 2), a(4, 3)) }
        case "y" where has(4): path.curveTo(a(4, 0), a(4, 1), a(4, 2), a(4, 3), a(4, 2), a(4, 3))
        case "h": path.close()
        case "re" where has(4): path.rectangle(a(4, 0), a(4, 1), a(4, 2), a(4, 3))

        // Painting.
        case "f", "F": try fill(evenOdd: false); try endPath()
        case "f*": try fill(evenOdd: true); try endPath()
        case "S": try stroke(); try endPath()
        case "s": path.close(); try stroke(); try endPath()
        case "B": try fill(evenOdd: false); try stroke(); try endPath()
        case "B*": try fill(evenOdd: true); try stroke(); try endPath()
        case "b": path.close(); try fill(evenOdd: false); try stroke(); try endPath()
        case "b*": path.close(); try fill(evenOdd: true); try stroke(); try endPath()
        case "n": try endPath()
        case "W": pendingClip = false
        case "W*": pendingClip = true

        // Colour.
        case "g" where has(1): setColor(fill: true, .gray, [a(1, 0)])
        case "G" where has(1): setColor(fill: false, .gray, [a(1, 0)])
        case "rg" where has(3): setColor(fill: true, .rgb, [a(3, 0), a(3, 1), a(3, 2)])
        case "RG" where has(3): setColor(fill: false, .rgb, [a(3, 0), a(3, 1), a(3, 2)])
        case "k" where has(4): setColor(fill: true, .cmyk, [a(4, 0), a(4, 1), a(4, 2), a(4, 3)])
        case "K" where has(4): setColor(fill: false, .cmyk, [a(4, 0), a(4, 1), a(4, 2), a(4, 3)])
        case "cs", "CS":
            if let name = lastName() {
                let space = try self.space(name, resources)
                setColor(fill: operation == "cs", space, space.initial)
            }
        case "sc", "scn", "SC", "SCN":
            let fill = operation.hasPrefix("s")
            let target = fill ? state.fillSpace : state.strokeSpace
            if target.kind == "Pattern", let patternName = lastName() {
                // An uncoloured pattern's colour comes first, in the underlying space.
                let numbers = operands.dropLast().compactMap { operand -> Double? in
                    switch operand {
                    case let .integer(value): return Double(value)
                    case let .real(value): return value.isFinite ? value : nil
                    default: return nil
                    }
                }
                setPattern(fill: fill, target, try resource(resources, "Pattern", patternName), Array(numbers.suffix(target.base?.components ?? 0)))
            } else if target.kind == "Pattern" || lastName() != nil {
                setColor(fill: fill, target, nil)
            } else if target.components > 0 && has(target.components) {
                setColor(fill: fill, target, (0..<target.components).map { a(target.components, $0) })
            }

        // XObjects, text and the rest.
        case "Do":
            if let name = lastName() { try drawXObject(try resource(resources, "XObject", name), resources, depth) }
        // Text (ISO 32000-1, 9.4).
        case "BT":
            textMatrix = .identity
            lineMatrix = .identity
            textClip = nil
        case "ET":
            try endText()
        case "Tc" where has(1): state.charSpacing = a(1, 0)
        case "Tw" where has(1): state.wordSpacing = a(1, 0)
        case "Tz" where has(1): state.horizontalScale = a(1, 0) / 100
        case "TL" where has(1): state.leading = a(1, 0)
        case "Ts" where has(1): state.rise = a(1, 0)
        case "Tr" where has(1): state.render = clampToInt(a(1, 0), 0, 7)
        case "Tf" where operands.count >= 2 && n(operands.count - 1).isFinite:
            if case let .name(fontName) = operands[operands.count - 2] {
                state.font = try loadFont(try resource(resources, "Font", fontName))
                state.fontSize = n(operands.count - 1)
            }
        case "Td" where has(2): moveLine(a(2, 0), a(2, 1))
        case "TD" where has(2):
            state.leading = -a(2, 1)
            moveLine(a(2, 0), a(2, 1))
        case "Tm" where has(6):
            textMatrix = Affine(a: a(6, 0), b: a(6, 1), c: a(6, 2), d: a(6, 3), e: a(6, 4), f: a(6, 5))
            lineMatrix = textMatrix
        case "T*": moveLine(0, -state.leading)
        case "Tj":
            if case .string? = operands.last { try showText([operands.last!], resources, depth) }
        case "'":
            if case .string? = operands.last {
                moveLine(0, -state.leading)
                try showText([operands.last!], resources, depth)
            }
        case "\"" where operands.count >= 3 && n(operands.count - 3).isFinite && n(operands.count - 2).isFinite:
            if case .string? = operands.last {
                state.wordSpacing = n(operands.count - 3)
                state.charSpacing = n(operands.count - 2)
                moveLine(0, -state.leading)
                try showText([operands.last!], resources, depth)
            }
        case "TJ":
            if case let .array(parts)? = operands.last { try showText(parts, resources, depth) }
        case "sh":
            if let name = lastName() { try drawShading(try resource(resources, "Shading", name)) }
        default:
            break
        }
    }

    func moveLine(_ x: Double, _ y: Double) {
        lineMatrix = lineMatrix.after(Affine(a: 1, b: 0, c: 0, d: 1, e: x, f: y))
        textMatrix = lineMatrix
    }

    func loadFont(_ value: PdfValue?) throws -> RasterFont? {
        guard let font = try file.dictionary(value) else { return nil }
        let key = ObjectIdentifier(font)
        if let loaded = loadedFonts[key] { return loaded }

        // A font costs what reading its program takes: ten thousand pixels' worth and its bytes.
        spend(10_000)
        let loaded: RasterFont
        do {
            loaded = try RasterFont.load(file, font, fontCache)
        } catch {
            loaded = RasterFont.broken("PDF raster: text in a damaged font is left out.")
        }
        loadedFonts[key] = loaded
        return loaded
    }

    /// Shows strings and the position adjustments between them (TJ): the glyphs of one call are filled, stroked or
    /// added to the text clip together, as the rendering mode says.
    func showText(_ parts: [PdfValue], _ resources: PdfDictionary?, _ depth: Int) throws {
        guard let font = state.font else {
            warn("PDF raster: text in a font missing from the resources is left out.")
            return
        }
        if let problem = font.problem { warn(problem) }
        if let note = font.note { warn(note) }

        let size = state.fontSize
        let scale = state.horizontalScale
        let shapes = RasterPath()

        // In vector mode text in a TrueType font becomes XPS glyphs, placed along the baseline from where the call starts;
        // invisible text (OCR layers) stays as transparent glyphs, so that it can still be found.
        let embeddable = native ? font.embeddable : nil
        let em = size * scale
        var run: [(glyph: Int, x: Double, stretch: Double, text: String)]? =
            embeddable != nil && font.charProcs == nil && !font.vertical && (state.render == 0 || state.render == 3)
            && state.fillColor != nil && !state.fillSpace.nonMarking && em.isFinite && abs(em) > 1e-9 && state.rise.isFinite ? [] : nil
        let runStart = textMatrix
        var along = 0.0
        for part in parts {
            var number: Double?
            if case let .integer(value) = part { number = Double(value) }
            if case let .real(value) = part { number = value }
            if let number {
                let adjust = number / 1000 * size
                if adjust.isFinite {
                    textMatrix = textMatrix.after(font.vertical
                        ? Affine(a: 1, b: 0, c: 0, d: 1, e: 0, f: -adjust)
                        : Affine(a: 1, b: 0, c: 0, d: 1, e: -adjust * scale, f: 0))
                    along -= adjust * scale
                }
                continue
            }

            guard case let .string(bytes) = part else { continue }
            for (code, cid, space) in font.codes(bytes) {
                spend(16)
                if stopped { return }

                let width = font.width(code, cid)
                var textSpace = Affine(a: size * scale, b: 0, c: 0, d: size, e: 0, f: state.rise)
                if font.vertical {
                    // The glyph hangs from its vertical origin (ISO 32000-1, 9.7.4.3).
                    textSpace = textSpace.after(Affine(a: 1, b: 0, c: 0, d: 1, e: -width / 2, f: -font.verticalMetrics.originY / 1000))
                }

                if run != nil {
                    if let index = font.glyphIndex(code, cid) { run!.append((index, along / em, font.stretch(code, cid, index), font.text(code))) }
                } else if font.charProcs != nil {
                    if state.render != 3 && state.render != 7 { try drawType3Glyph(font, code, textSpace, resources, depth) }
                } else {
                    // Reading a glyph's program counts as work, so that a font of costly glyphs cannot run on.
                    let effort = font.effort
                    let glyph = font.glyph(code, cid)
                    spend(font.effort - effort)
                    if let glyph {
                        // Placing a glyph copies its points: four units each (measured), also for a cached glyph and invisible text.
                        spend(4 * Int64(glyph.outline.pointCount))
                        shapes.append(glyph.outline, textMatrix.after(textSpace).after(glyph.matrix))
                    }
                }

                let spacing = state.charSpacing + (space ? state.wordSpacing : 0)
                textMatrix = textMatrix.after(font.vertical
                    ? Affine(a: 1, b: 0, c: 0, d: 1, e: 0, f: font.verticalMetrics.advance / 1000 * size + spacing)
                    : Affine(a: 1, b: 0, c: 0, d: 1, e: (width * size + spacing) * scale, f: 0))
                along += (width * size + spacing) * scale
            }
        }

        if font.missing { warn("PDF raster: characters the installed stand-in font lacks are left out.") }
        if let run, let embeddable, let fillColor = state.fillColor {
            if !run.isEmpty && Self.invertible(state.ctm) {
                try flush()
                let placement = state.ctm.after(runStart).after(Affine(a: em, b: 0, c: 0, d: size, e: 0, f: state.rise))
                vector!.glyphs(embeddable, placement, run, fillColor, state.render == 3 ? 0 : state.fillAlpha, state.vectorClip)
            }
            return
        }

        try paintText(shapes)
    }

    func paintText(_ shapes: RasterPath) throws {
        if shapes.overflowed { warn("PDF raster: paths with more than a million points are cut short.") }
        let render = state.render
        if render >= 4 {
            spend(4 * Int64(shapes.pointCount))
            if textClip == nil { textClip = RasterPath() }
            textClip!.append(shapes, .identity)
        }
        if shapes.isEmpty || render == 3 || render == 7 { return }

        let outerPath = path, outerClip = pendingClip
        defer {
            path = outerPath
            pendingClip = outerClip
        }
        path = shapes
        pendingClip = nil
        if render == 0 || render == 2 || render == 4 || render == 6 { try fill(evenOdd: false) }
        if render == 1 || render == 2 || render == 5 || render == 6 { try stroke() }
    }

    /// ET: text shown with a clipping mode clips what follows, all of it together (nothing shown clips all).
    func endText() throws {
        guard let clip = textClip else { return }
        textClip = nil
        let outerPath = path, outerClip = pendingClip
        defer {
            path = outerPath
            pendingClip = outerClip
        }
        path = clip
        try self.clip(evenOdd: false)
    }

    /// A Type 3 glyph: its procedure runs like a form, in glyph space through the font matrix.
    func drawType3Glyph(_ font: RasterFont, _ code: Int, _ textSpace: Affine, _ resources: PdfDictionary?, _ depth: Int) throws {
        guard let name = font.name(code), let procedure = try file.getStream(font.charProcs?[name]) else { return }
        guard depth < Self.maxFormDepth else {
            warn("PDF raster: forms nested more than 16 deep are left out.")
            return
        }

        ReaderGuard.ensureStack()
        let saved = state
        let outerPath = path, outerClip = pendingClip, outerText = textMatrix, outerLine = lineMatrix, outerTextClip = textClip
        defer {
            state = saved
            path = outerPath
            pendingClip = outerClip
            textMatrix = outerText
            lineMatrix = outerLine
            textClip = outerTextClip
        }
        state.ctm = state.ctm.after(textMatrix.after(textSpace).after(font.fontMatrix))
        path = RasterPath()
        pendingClip = nil
        textClip = nil
        let content = try file.decodeStream(procedure)
        spend(10_000 + Int64(content.count))
        try execute(content, font.resources ?? resources, depth: depth + 1)
    }

    func endPath() throws {
        if path.overflowed { warn("PDF raster: paths with more than a million points are cut short.") }
        if let evenOdd = pendingClip { try clip(evenOdd: evenOdd) }
        pendingClip = nil
        path = RasterPath()
    }

    func fill(evenOdd: Bool) throws {
        guard !path.isEmpty, Self.invertible(state.ctm) else { return }
        guard !state.fillSpace.nonMarking else { return }
        var source: PixelSource?
        var color: Color = (0, 0, 0)
        if let fillColor = state.fillColor {
            color = fillColor
        } else {
            guard let bounds = pathBounds(state.ctm, 0), let pattern = try patternSource(fill: true, bounds) else { return }
            source = pattern
        }

        if source == nil && native {
            spend(Int64(path.pointCount))
            try flush()
            vector!.fill(path, state.ctm, evenOdd: evenOdd, color, state.fillAlpha, state.vectorClip)
            return
        }

        guard let lines = flatten(state.ctm, Self.tolerance) else { return }
        raster.clear()
        if strokeAdjust && source == nil && lines.count == 1, let box = Self.rectangle(lines[0].points) {
            // Splash's stroke adjustment of a filled rectangle: each edge rounded to the pixel grid (at least a pixel wide);
            // a pattern's fill clips instead, and clips are not adjusted.
            let (x0, y0) = ((box.x0 + 0.5).rounded(.down), (box.y0 + 0.5).rounded(.down))
            var (x1, y1) = ((box.x1 + 0.5).rounded(.down), (box.y1 + 0.5).rounded(.down))
            if x1 == x0 { x1 += 1 }
            if y1 == y0 { y1 += 1 }
            raster.addPolygon([(x0, y0), (x1, y0), (x1, y1), (x0, y1)])
        } else {
            for (points, _) in lines where points.count > 2 { raster.addPolygon(points) }
        }
        paint(evenOdd: evenOdd, color, state.fillAlpha, source)
    }

    func stroke() throws {
        let ctm = state.ctm
        guard !path.isEmpty, Self.invertible(ctm) else { return }
        guard !state.strokeSpace.nonMarking else { return }
        var source: PixelSource?
        var color: Color = (0, 0, 0)
        if let strokeColor = state.strokeColor {
            color = strokeColor
        } else {
            // The cells reach the clip's box poppler takes (half the width out); the layer reaches as far as miters may.
            let scale = abs(ctm.a * ctm.d - ctm.b * ctm.c).squareRoot()
            guard let bounds = pathBounds(ctm, state.lineWidth),
                  let pattern = try patternSource(fill: false, bounds, pathBounds(ctm, max(state.lineWidth, 1 / scale) * max(state.miterLimit, 1) + 2)) else { return }
            source = pattern
        }

        if source == nil && native {
            spend(Int64(path.pointCount))
            try flush()
            vector!.stroke(path, ctm, width: state.lineWidth, cap: state.cap, join: state.join, miterLimit: state.miterLimit, dashes: state.dashes,
                           phase: state.dashPhase, color, state.strokeAlpha, state.vectorClip)
            return
        }

        // The stroke is outlined in user space, so that a stretched mapping widens it as it should.
        let (a, b, c, d) = (ctm.a, ctm.b, ctm.c, ctm.d)
        let sum: Double = (a * a + b * b + c * c + d * d) / 2
        let difference: Double = (a * a + b * b - c * c - d * d) / 2
        let product: Double = a * c + b * d
        let maxScale = (sum + (difference * difference + product * product).squareRoot()).squareRoot()
        let tolerance = Self.tolerance / maxScale

        // No line is thinner than one pixel (a width of 0 included), as Acrobat and poppler draw them; thinner ones would fade.
        // The widest a line can show is across the axis the mapping stretches most, the thinnest across the other.
        // Without stroke adjustment (tiles, groups: Splash draws them without it) a line keeps its width, but for width 0.
        let minScale = abs(a * d - b * c) / maxScale
        let width = strokeAdjust || state.lineWidth <= 0 ? max(state.lineWidth, 1 / minScale) : state.lineWidth
        var budget = Self.maxShapePoints
        var outlines: [[RasterPoint]]
        if width * maxScale <= 1.5 && strokeAdjust {
            // A hairline is one pixel wide through pixel centres (stroke adjustment, as viewers do), else it smears over two rows.
            guard var lines = flatten(ctm, Self.tolerance) else { return }
            for line in lines.indices {
                for index in lines[line].points.indices {
                    let point = lines[line].points[index]
                    lines[line].points[index] = (point.x.rounded(.down) + 0.5, point.y.rounded(.down) + 0.5)
                }
            }

            let scale = abs(a * d - b * c).squareRoot()
            outlines = Stroker.outline(
                lines, width: 1, cap: state.cap, join: state.join, miterLimit: state.miterLimit,
                dashes: state.dashes.map { $0 * scale }, phase: state.dashPhase * scale, tolerance: Self.tolerance, budget: &budget)
        } else {
            guard let lines = flatten(.identity, tolerance) else { return }
            outlines = Stroker.outline(
                lines, width: width, cap: state.cap, join: state.join, miterLimit: state.miterLimit,
                dashes: state.dashes, phase: state.dashPhase, tolerance: tolerance, budget: &budget)
            for polygon in outlines.indices {
                for index in outlines[polygon].indices {
                    let point = outlines[polygon][index]
                    outlines[polygon][index] = ctm.apply(point.x, point.y)
                }
            }
        }

        if budget < 0 { warn("PDF raster: strokes of more than four million outline points are cut short.") }
        spend(Int64(Self.maxShapePoints - max(budget, 0)))
        raster.clear()
        for polygon in outlines { raster.addPolygon(polygon) }
        paint(evenOdd: false, color, state.strokeAlpha, source)
    }

    /// The clip's box once the path clips, as poppler's GfxState keeps it: the path's points through the mapping (widened
    /// by half the line width for a stroke, by the mapping's x and y scales as poppler takes them), cut by the clip's box.
    func pathBounds(_ map: Affine, _ lineWidth: Double) -> Box? {
        var (x0, y0, x1, y1) = (Double.infinity, Double.infinity, -Double.infinity, -Double.infinity)
        func add(_ point: RasterPoint) {
            let (x, y) = map.apply(point.x, point.y)
            (x0, y0, x1, y1) = (min(x0, x), min(y0, y), max(x1, x), max(y1, y))
        }
        for figure in path.figures {
            add(figure.start)
            for segment in figure.segments {
                if segment.curve {
                    add(segment.c1)
                    add(segment.c2)
                }
                add(segment.to)
            }
        }
        if lineWidth > 0 {
            let across = 0.5 * lineWidth * max(abs(map.a), abs(map.c))
            let down = 0.5 * lineWidth * max(abs(map.a), abs(map.d))
            (x0, y0, x1, y1) = (x0 - across, y0 - down, x1 + across, y1 + down)
        }
        return clipBounds((x0, y0, x1, y1))
    }

    /// A device box cut by the clip's box (the page, each clip's box), or nil where nothing is left.
    func clipBounds(_ box: Box) -> Box? {
        var (x0, y0, x1, y1) = state.clipBox ?? (0, 0, Double(width), Double(height))
        (x0, y0, x1, y1) = (max(max(x0, 0), box.x0), max(max(y0, 0), box.y0), min(min(x1, Double(width)), box.x1), min(min(y1, Double(height)), box.y1))
        if let mask = state.clipMask {
            (x0, y0, x1, y1) = (max(x0, Double(mask.x)), max(y0, Double(mask.y)), min(x1, Double(mask.x + mask.width)), min(y1, Double(mask.y + mask.height)))
        }
        return x0 <= x1 && y0 <= y1 ? (x0, y0, x1, y1) : nil
    }

    /// Paints the rasterized shape in the colour, or in the source's colours where it has them.
    func paint(evenOdd: Bool, _ color: Color, _ alpha: Double, _ pattern: PixelSource? = nil) {
        let (red, green, blue) = (Self.channel(color.r), Self.channel(color.g), Self.channel(color.b))
        let box = state.clipBox
        let mask = state.clipMask
        let opacity = Float(min(max(alpha, 0), 1))
        // In a knockout group even a transparent shape clears what the group drew under it.
        let knocksOut = knockout != nil
        guard opacity > 0 || knocksOut else { return }

        let (redByte, greenByte, blueByte) = (Int(red + 0.5), Int(green + 0.5), Int(blue + 0.5))
        let imageWidth = width
        rasterize(evenOdd: evenOdd) { y, x0, x1, cover in
            // Past the work limit the rest of the shape is left out (a pattern's colours may cost much a pixel).
            if self.stopped { return }

            // The clip box limits the row and its columns; only its edge pixels are partly covered.
            var rowCover: Float = 1
            var (first, last) = (x0, x1)
            var (boxLeft, boxRight) = (0.0, Double(imageWidth))
            if let clip = box {
                rowCover = Float(Self.overlap(y, clip.y0, clip.y1))
                if rowCover <= 0 { return }
                (boxLeft, boxRight) = (clip.x0, clip.x1)
                first = max(first, clampToInt(max(boxLeft, 0).rounded(.down), 0, imageWidth))
                last = min(last, clampToInt(min(boxRight, Double(imageWidth)).rounded(.up), 0, imageWidth) - 1)
            }

            guard first <= last else { return }
            let rowOpacity = opacity * rowCover

            // A pattern's colour costs more than a fixed one: a few units a pixel.
            if pattern != nil { self.spend(4 * Int64(last - first + 1)) }
            self.pixels.withUnsafeMutableBufferPointer { pixels in self.alpha.withUnsafeMutableBufferPointer { alpha in cover.withUnsafeBufferPointer { cover in
                for x in first...last {
                    var coverage = cover[x] * rowOpacity
                    let edge: Float = Double(x) < boxLeft + 1 || Double(x + 1) > boxRight ? Float(Self.overlap(x, boxLeft, boxRight)) : 1
                    coverage *= edge
                    if let mask { coverage *= Float(mask.at(x, y)) / 255 }

                    // The shape a knockout group knocks out by: the coverage without opacity.
                    var shape = 255
                    if knocksOut {
                        let area = cover[x] * rowCover * edge * (mask.map { Float($0.at(x, y)) / 255 } ?? 1)
                        shape = area >= 1 ? 255 : Int(area * 255 + 0.5)
                    }

                    if coverage <= 0 && (!knocksOut || shape <= 0) { continue }
                    var source = coverage >= 1 ? 255 : Int(coverage * 255 + 0.5)
                    if let pattern, source > 0 || knocksOut {
                        if self.stopped { return }
                        let value = pattern.get(x, y)
                        if value.alpha < 255 { (source, shape) = (Self.div255(source * value.alpha), Self.div255(shape * value.alpha)) }
                        if source > 0 || (knocksOut && shape > 0) { self.put(pixels, alpha, x, y, source, value.r, value.g, value.b, shape: shape) }
                    } else if source > 0 || knocksOut {
                        self.put(pixels, alpha, x, y, source, redByte, greenByte, blueByte, shape: shape)
                    }
                }
            } } }
        }
    }

    func clip(evenOdd: Bool) throws {
        try rasterClip(evenOdd: evenOdd)
        guard vector != nil else { return }
        let depth = (state.vectorClip?.depth ?? 0) + 1
        if depth <= Self.maxVectorClips {
            let geometry = Self.invertible(state.ctm) ? XpsPage.geometry(path, state.ctm, evenOdd: evenOdd) : "F 1 M 0,0 Z"
            state.vectorClip = XpsClip(state.vectorClip, geometry, depth)
            return
        }

        // Nested deeper than an XPS reader may follow, the deepest clip becomes the box of all of them, as the painter keeps it.
        warn("PDF raster: clips nested more than 64 deep clip by their bounding box.")
        let (x0, y0, x1, y1) = clipBounds((0, 0, Double(width), Double(height))) ?? (0, 0, 0, 0)
        let box = RasterPath()
        box.rectangle(x0, y0, x1 - x0, y1 - y0)
        state.vectorClip = XpsClip(state.vectorClip!.parent, XpsPage.geometry(box, .identity, evenOdd: false), Self.maxVectorClips)
    }

    private func rasterClip(evenOdd: Bool) throws {
        guard Self.invertible(state.ctm), let points = flatten(state.ctm, Self.tolerance) else {
            state.clipBox = (0, 0, 0, 0)
            state.clipMask = nil
            return
        }

        // An axis-aligned rectangle (the common case: tables, pages, forms) needs no mask.
        if points.count == 1, let rectangle = Self.rectangle(points[0].points) {
            intersectBox(rectangle)
            return
        }

        // The mask covers the shape's box within the current clip only.
        var bounds: Box = (.infinity, .infinity, -.infinity, -.infinity)
        var any = false
        for line in points {
            for point in line.points {
                any = true
                bounds = (min(bounds.x0, point.x), min(bounds.y0, point.y), max(bounds.x1, point.x), max(bounds.y1, point.y))
            }
        }
        if !any { bounds = (0, 0, 0, 0) }

        let current = state.clipBox ?? (0, 0, Double(width), Double(height))
        var left = clampToInt(max(bounds.x0, current.x0).rounded(.down), 0, width)
        var top = clampToInt(max(bounds.y0, current.y0).rounded(.down), 0, height)
        var right = clampToInt(min(bounds.x1, current.x1).rounded(.up), 0, width)
        var bottom = clampToInt(min(bounds.y1, current.y1).rounded(.up), 0, height)
        if let outer = state.clipMask {
            (left, top) = (max(left, outer.x), max(top, outer.y))
            (right, bottom) = (min(right, outer.x + outer.width), min(bottom, outer.y + outer.height))
        }

        guard right > left && bottom > top else {
            state.clipBox = (0, 0, 0, 0)
            state.clipMask = nil
            return
        }

        let size = Int64(right - left) * Int64(bottom - top)
        if root.maskBytes + size > Self.maxMaskBytes {
            warn("PDF raster: clips beyond the memory limit for masks clip by their bounding box.")
            intersectBox((Double(left), Double(top), Double(right), Double(bottom)))
            return
        }

        root.maskBytes += size
        spend(size)
        var data = [UInt8](repeating: 0, count: Int(size))
        let maskWidth = right - left
        raster.clear()
        for (polygon, _) in points where polygon.count > 2 { raster.addPolygon(polygon) }
        let (maskLeft, maskTop, maskRight, maskBottom) = (left, top, right, bottom)
        rasterize(evenOdd: evenOdd) { y, x0, x1, cover in
            guard y >= maskTop && y < maskBottom else { return }
            let row = (y - maskTop) * maskWidth
            let (from, to) = (max(x0, maskLeft), min(x1, maskRight - 1))
            guard from <= to else { return }
            for x in from...to { data[row + x - maskLeft] = UInt8(cover[x] * 255 + 0.5) }
        }

        if let previous = state.clipMask {
            for y in top..<bottom {
                for x in left..<right {
                    let at = (y - top) * maskWidth + x - left
                    data[at] = UInt8((Int(data[at]) * Int(previous.at(x, y)) + 127) / 255)
                }
            }
        }

        state.clipMask = Mask(left, top, maskWidth, bottom - top, data)
    }

    func intersectBox(_ box: Box) {
        let current = state.clipBox ?? (0, 0, Double(width), Double(height))
        state.clipBox = (max(current.x0, box.x0), max(current.y0, box.y0), min(current.x1, box.x1), min(current.y1, box.y1))
    }

    /// The current path flattened, or nil (with a warning) when it would exceed the point limit.
    func flatten(_ map: Affine, _ tolerance: Double) -> [(points: [RasterPoint], closed: Bool)]? {
        guard let lines = path.flatten(map, tolerance, maxPoints: Self.maxShapePoints) else {
            warn("PDF raster: paths of more than four million points once curves are flattened are left out.")
            return nil
        }

        spend(Int64(lines.reduce(0) { $0 + $1.points.count }))
        return lines
    }

    /// Whether the current state draws as an XPS element: no blend mode, soft mask or group surface in the way.
    var native: Bool { vector != nil && surfaces == 0 && state.blend == 0 && state.softMask == nil }

    @inline(__always)
    func mark(_ x: Int, _ y: Int) {
        dirty = (min(dirty.x0, x), min(dirty.y0, y), max(dirty.x1, x), max(dirty.y1, y))
    }

    /// Hands the pixels drawn since the last element to the XPS page as an image, and clears them.
    func flush() throws {
        let (x0, y0, x1, y1) = (max(dirty.x0, 0), max(dirty.y0, 0), min(dirty.x1, width - 1), min(dirty.y1, height - 1))
        dirty = (Int.max, Int.max, Int.min, Int.min)
        guard let vector, x0 <= x1, y0 <= y1 else { return }

        // Only the pixels something covers: a shape's box often reaches past what it drew.
        var (left, top, right, bottom) = (Int.max, Int.max, -1, -1)
        for y in y0...y1 {
            for x in x0...x1 where alpha[y * width + x] != 0 {
                (left, top, right, bottom) = (min(left, x), min(top, y), max(right, x), max(bottom, y))
            }
        }

        spend(Int64(x1 - x0 + 1) * Int64(y1 - y0 + 1))
        if right >= 0 {
            let (boxWidth, boxHeight) = (right - left + 1, bottom - top + 1)
            var rgba = [UInt8](repeating: 0, count: boxWidth * boxHeight * 4)
            for y in 0..<boxHeight {
                for x in 0..<boxWidth {
                    let pixel = (top + y) * width + left + x
                    let at = (y * boxWidth + x) * 4
                    (rgba[at], rgba[at + 1], rgba[at + 2], rgba[at + 3]) = (pixels[pixel * 3], pixels[pixel * 3 + 1], pixels[pixel * 3 + 2], alpha[pixel])
                }
            }
            try vector.pixels(left: left, top: top, width: boxWidth, height: boxHeight, rgba: rgba)
        }

        for y in y0...y1 {
            let row = y * width
            for x in x0...x1 {
                (pixels[(row + x) * 3], pixels[(row + x) * 3 + 1], pixels[(row + x) * 3 + 2]) = (255, 255, 255)
                alpha[row + x] = 0
            }
        }
    }

    /// In vector mode, hands what is left drawn as pixels to the XPS page.
    func finish() throws { try flush() }

    func spend(_ units: Int64) {
        let root = self.root
        var units = units

        // The XPS markup a page writes counts as work too, a unit a byte, and is bounded.
        if let vector = root.vector, vector.length > root.markupCharged {
            units += Int64(vector.length - root.markupCharged)
            root.markupCharged = vector.length
            if vector.length > Self.maxMarkup && !root.stopped {
                root.stopped = true
                warn("PDF raster: the page's XPS markup exceeds 64 million characters; the rest is left out.")
            }
        }

        root.work += units
        if root.work > Self.maxWork && !root.stopped {
            root.stopped = true
            warn("PDF raster: the page draws more than the work limit allows; the rest is left out.")
        }
        stopped = root.stopped
    }

    func rasterize(evenOdd: Bool, _ row: (Int, Int, Int, [Float]) -> Void) {
        guard !stopped else { return }
        spend(raster.fill(evenOdd: evenOdd, budget: Self.maxWork - root.work, row))
    }

    func drawXObject(_ value: PdfValue?, _ resources: PdfDictionary?, _ depth: Int) throws {
        guard let stream = try file.getStream(value) else { return }
        switch try file.name(stream.dictionary["Subtype"]) {
        case "Form":
            let saved = state
            defer { state = saved }
            if try !drawGroup(stream, resources, depth: depth) { try drawForm(stream, resources, depth: depth) }
        case "Image":
            try drawImageXObject(stream, resources)
        default:
            break
        }
    }

    /// A form XObject: its matrix, clipped to its box, with its own resources (or the caller's). A group's form is not
    /// clipped to its box: its buffer is the box's pixels (poppler clips the page, not the group).
    func drawForm(_ form: PdfStreamValue, _ resources: PdfDictionary?, depth: Int, clipToBox: Bool = true) throws {
        guard depth < Self.maxFormDepth else {
            warn("PDF raster: forms nested more than 16 deep are left out.")
            return
        }

        ReaderGuard.ensureStack()
        state.ctm = state.ctm.after(try matrix(form.dictionary["Matrix"]) ?? .identity)
        state.patternBase = state.ctm
        let outerPath = path
        let outerClip = pendingClip
        defer {
            path = outerPath
            pendingClip = outerClip
        }

        path = RasterPath()
        pendingClip = nil
        if clipToBox, let box = try numbers(form.dictionary["BBox"], 4) {
            path.rectangle(box[0], box[1], box[2] - box[0], box[3] - box[1])
            pendingClip = false
            try endPath()
        }

        // A form costs what decoding and setting it up takes, about ten thousand pixels' worth.
        let content = try file.decodeStream(form)
        spend(10_000 + Int64(content.count))
        try execute(content, try file.dictionary(form.dictionary["Resources"]) ?? resources, depth: depth + 1)
    }

    func setDash(_ items: [PdfValue], _ phase: Double) throws {
        let values = try items.map { try file.number($0) }

        // A pattern that cannot be drawn (negative, all zero, too long) draws a solid line, as viewers do.
        if values.count > 64 || values.contains(where: { $0 == nil || !$0!.isFinite || $0! < 0 }) || values.allSatisfy({ $0 == 0 }) {
            state.dashes = []
            return
        }

        let dashes = values.map { $0! }
        state.dashes = dashes.count % 2 == 1 ? dashes + dashes : dashes
        state.dashPhase = phase.isFinite ? phase : 0
    }

    func applyExtGState(_ value: PdfValue?, _ resources: PdfDictionary?, depth: Int) throws {
        guard let graphics = try file.dictionary(value) else { return }
        if let width = try file.number(graphics["LW"]), width.isFinite { state.lineWidth = abs(width) }
        if let cap = try file.integer(graphics["LC"]) { state.cap = Int(min(max(cap, 0), 2)) }
        if let join = try file.integer(graphics["LJ"]) { state.join = Int(min(max(join, 0), 2)) }
        if let miter = try file.number(graphics["ML"]), miter.isFinite { state.miterLimit = max(1, miter) }
        if let dash = try file.array(graphics["D"]), dash.count == 2, let pattern = try file.array(dash[0]) {
            try setDash(pattern, try file.number(dash[1]) ?? 0)
        }
        if let strokeAlpha = try file.number(graphics["CA"]), strokeAlpha.isFinite { state.strokeAlpha = min(max(strokeAlpha, 0), 1) }
        if let fillAlpha = try file.number(graphics["ca"]), fillAlpha.isFinite { state.fillAlpha = min(max(fillAlpha, 0), 1) }
        if let blend = try blendMode(graphics) {
            state.blend = blend
            if blend != 0 && vector != nil { warn("PDF raster: what a blend mode paints is drawn as an image that does not blend with what lies under it.") }
        }
        if let softMask = graphics["SMask"] { try setSoftMask(softMask, resources, depth: depth) }
    }

    func setColor(fill: Bool, _ space: ColorSpace, _ values: [Double]?) {
        // A pattern space set anew (or a colour without a pattern) paints nothing until a pattern is named.
        let color: Color? = values == nil || space.kind == "Pattern" ? nil : toRgb(space, values!)
        if fill {
            (state.fillSpace, state.fillColor, state.fillPattern, state.fillPatternColor) = (space, color, nil, nil)
        } else {
            (state.strokeSpace, state.strokeColor, state.strokePattern, state.strokePatternColor) = (space, color, nil, nil)
        }
    }

    func toRgb(_ space: ColorSpace, _ values: [Double], warn shouldWarn: Bool = true) -> Color {
        func v(_ index: Int) -> Double { index < values.count ? min(max(values[index], 0), 1) : 0 }
        func raw(_ index: Int) -> Double { index < values.count && values[index].isFinite ? values[index] : 0 }
        switch space.kind {
        case "Gray":
            return (v(0), v(0), v(0))
        case "RGB":
            return (v(0), v(1), v(2))
        case "CMYK":
            return Self.cmykToRgb(v(0), v(1), v(2), v(3))
        case "Indexed" where space.base != nil && space.lookup != nil:
            let base = space.base!, lookup = space.lookup!
            let first = values.first.flatMap { $0.isFinite ? $0 : nil } ?? 0
            let entry = clampToInt(first.rounded(.toNearestOrEven), 0, space.high)
            // The table's bytes over the base's default ranges (Lab's L* 0 to 100, a* and b* their ranges), as poppler maps them.
            let components = (0..<base.components).map { index -> Double in
                let at = entry * base.components + index
                let (low, range) = Self.defaultRange(base, index)
                return low + (at < lookup.count ? Double(lookup[at]) / 255 : 0) * range
            }
            return toRgb(base, components, warn: shouldWarn)
        case "Lab" where space.calibration != nil:
            // L*a*b* to XYZ, by the white point, as poppler's GfxLabColorSpace (the values not clamped).
            let lab = space.calibration!
            func cie(_ value: Double) -> Double { value >= 6.0 / 29.0 ? value * value * value : 108.0 / 841.0 * (value - 4.0 / 29.0) }
            let t1 = (Self.fixed(raw(0)) + 16) / 116
            return Self.cieToRgb(cie(t1 + Self.fixed(raw(1)) / 500) * lab[0], cie(t1) * lab[1], cie(t1 - Self.fixed(raw(2)) / 200) * lab[2], lab)
        case "CalGray" where space.calibration != nil:
            let gray = space.calibration!
            let level = pow(Self.fixed(v(0)), gray[3])
            return Self.cieToRgb(gray[0] * level, gray[1] * level, gray[2] * level, gray)
        case "CalRGB" where space.calibration != nil:
            let cal = space.calibration!
            let (a, b, c) = (pow(Self.fixed(v(0)), cal[3]), pow(Self.fixed(v(1)), cal[4]), pow(Self.fixed(v(2)), cal[5]))
            let x = cal[6] * a + cal[9] * b + cal[12] * c
            let y = cal[7] * a + cal[10] * b + cal[13] * c
            let z = cal[8] * a + cal[11] * b + cal[14] * c
            return Self.cieToRgb(x, y, z, cal)
        case "Spot" where space.function != nil && space.base != nil:
            // The tint transform gives the colour in the alternate space, as viewers show spot colours.
            let tint = space.function!, alternate = space.base!
            var output = [Double](repeating: 0, count: max(tint.outputs, alternate.components))
            tint.evaluate(values, &output)
            return toRgb(alternate, output, warn: shouldWarn)
        default:
            // Spot colours whose tint transform cannot be read: the more ink, the darker.
            if shouldWarn { warn("PDF raster: spot colours are drawn grey.") }
            let ink = values.filter(\.isFinite).map { min(max($0, 0), 1) }.max() ?? 0
            return (1 - ink, 1 - ink, 1 - ink)
        }
    }

    /// A component's default range: Lab's L* from 0 to 100 and a* and b* over their ranges, others 0 to 1.
    static func defaultRange(_ space: ColorSpace, _ component: Int) -> (low: Double, range: Double) {
        guard space.kind == "Lab", let lab = space.calibration else { return (0, 1) }
        switch component {
        case 0: return (0, 100)
        case 1: return (lab[3], lab[4] - lab[3])
        default: return (lab[5], lab[6] - lab[5])
        }
    }

    /// Lab's default a* or b*: 0, or the end of the range nearest to it.
    static func labDefault(_ low: Double, _ high: Double) -> Double { low > 0 ? fixed(low) : high < 0 ? fixed(high) : 0 }

    /// A colour value as poppler holds it: 16.16 fixed point, cut towards zero (and kept within its range).
    static func fixed(_ value: Double) -> Double { Double(Int((min(max(value.isNaN ? 0 : value, -32767), 32767) * 65536).rounded(.towardZero))) / 65536 }

    /// XYZ relative to a white point to sRGB as poppler converts CIE-based colours without a colour management profile:
    /// Bradford-adapted to D65 (unless the white point is D65), its XYZ-to-sRGB matrix, clipped, then the sRGB curve.
    static func cieToRgb(_ x: Double, _ y: Double, _ z: Double, _ white: [Double]) -> Color {
        var (x, y, z) = (x, y, z)
        let (wx, wy, wz) = (white[0], white[1], white[2])
        if wx != 0.9505 || wy != 1.0 || wz != 1.0890 {
            let rho = (0.8951000 * x + 0.2664000 * y - 0.1614000 * z) / (0.8951000 * wx + 0.2664000 * wy - 0.1614000 * wz)
            let gamma = (-0.7502000 * x + 1.7135000 * y + 0.0367000 * z) / (-0.7502000 * wx + 1.7135000 * wy + 0.0367000 * wz)
            let beta = (0.0389000 * x - 0.0685000 * y + 1.0296000 * z) / (0.0389000 * wx - 0.0685000 * wy + 1.0296000 * wz)
            x = 0.92918329 * rho - 0.15299782 * gamma + 0.17428453 * beta
            y = 0.40698452 * rho + 0.53931108 * gamma + 0.05370440 * beta
            z = -0.00802913 * rho + 0.04166125 * gamma + 1.05519788 * beta
        }
        func curve(_ value: Double) -> Double {
            let value = value.isNaN ? 0 : min(max(value, 0), 1)
            return value <= 0.03928 / 12.92321 ? value * 12.92321 : 1.055 * pow(value, 1.0 / 2.4) - 0.055
        }
        let r = 3.240449 * x - 1.537136 * y - 0.498531 * z
        let g = -0.969265 * x + 1.876011 * y + 0.041556 * z
        let b = 0.055643 * x - 0.204026 * y + 1.057229 * z
        return (curve(r), curve(g), curve(b))
    }

    func space(_ name: String, _ resources: PdfDictionary?, depth: Int = 0) throws -> ColorSpace {
        switch name {
        case "DeviceGray", "G", "CalGray": return .gray
        case "DeviceRGB", "RGB", "CalRGB": return .rgb
        case "DeviceCMYK", "CMYK": return .cmyk
        case "Pattern": return .pattern
        default:
            guard let value = try resource(resources, "ColorSpace", name) else { return .gray }
            return try space(value, resources, depth: depth)
        }
    }

    func space(_ value: PdfValue, _ resources: PdfDictionary?, depth: Int) throws -> ColorSpace {
        guard depth <= 4 else { return .gray }
        if case let .name(name) = try file.resolve(value) { return try space(name, nil, depth: depth + 1) }
        guard let array = try file.array(value), !array.isEmpty, let family = try file.name(array[0]) else { return .gray }
        switch family {
        case "ICCBased" where array.count > 1:
            guard let profile = try file.getStream(array[1]) else { return try space(family, nil, depth: depth + 1) }
            switch try file.integer(profile.dictionary["N"]) ?? 3 {
            case 1: return .gray
            case 4: return .cmyk
            default: return .rgb
            }
        case "CalRGB", "CalGray", "Lab":
            // CIE-based spaces: the parameters poppler reads, its defaults where they are missing.
            let parameters = array.count > 1 ? try file.dictionary(array[1]) : nil
            func numbers(_ key: String, _ count: Int, _ fallback: Double) throws -> [Double] {
                let items = try file.array(parameters?[key])
                return try (0..<count).map { index in
                    guard let items, items.count == count, let number = try file.number(items[index]), number.isFinite else { return fallback }
                    return number
                }
            }
            let white = try numbers("WhitePoint", 3, 1)
            switch family {
            case "CalGray":
                let gamma = try file.number(parameters?["Gamma"]).flatMap { $0.isFinite ? $0 : nil } ?? 1
                return ColorSpace("CalGray", 1, calibration: white + [gamma])
            case "CalRGB":
                let matrix = try numbers("Matrix", 9, .nan).enumerated().map { $1.isNaN ? ($0 % 4 == 0 ? 1 : 0) : $1 }
                return ColorSpace("CalRGB", 3, calibration: white + (try numbers("Gamma", 3, 1)) + matrix)
            default:
                let range = try numbers("Range", 4, .nan).enumerated().map { $1.isNaN ? ($0 % 2 == 0 ? -100 : 100) : $1 }
                return ColorSpace("Lab", 3, calibration: white + range)
            }
        case "Pattern":
            guard array.count > 1 else { return .pattern }
            return ColorSpace("Pattern", 0, base: try space(array[1], resources, depth: depth + 1))
        case "Indexed" where array.count >= 4, "I" where array.count >= 4:
            let base = try space(array[1], resources, depth: depth + 1)
            let high = Int(min(max(try file.integer(array[2]) ?? 0, 0), 255))
            let lookup: [UInt8]
            switch try file.resolve(array[3]) {
            case let .string(bytes): lookup = bytes
            case let .stream(stream): lookup = try decoded(stream)
            default: lookup = []
            }
            return ColorSpace("Indexed", 1, base: base, high: high, lookup: lookup)
        case "Separation" where array.count >= 4, "DeviceN" where array.count >= 4:
            // The tint transform is read once a page (by its object), so the space need not be kept.
            let names = family == "Separation" ? [array[1]] : try file.array(array[1]) ?? []
            let count = min(max(names.count, 1), 32)
            let alternate = try space(array[2], resources, depth: depth + 1)
            let tint = PdfFunction.read(file, array[3], spend: { [unowned self] in self.spend($0) }, cache: root.functionCache)
            let none = try !names.isEmpty && names.allSatisfy { try file.name($0) == "None" }
            return ColorSpace("Spot", count, base: alternate, function: tint?.inputs == count ? tint : nil, nonMarking: none)
        case "Separation": return ColorSpace("Spot", 1)
        case "DeviceN" where array.count > 1:
            return ColorSpace("Spot", min(max(try file.array(array[1])?.count ?? 1, 1), 32))
        default:
            return try space(family, nil, depth: depth + 1)
        }
    }

    func decoded(_ stream: PdfStreamValue) throws -> [UInt8] {
        let data = try file.decodeStream(stream)
        spend(Int64(data.count))
        return data
    }

    func resource(_ resources: PdfDictionary?, _ category: String, _ name: String) throws -> PdfValue? {
        try file.dictionary(resources?[category])?[name]
    }

    func numbers(_ value: PdfValue?, _ count: Int) throws -> [Double]? {
        guard let array = try file.array(value), array.count == count else { return nil }
        var numbers: [Double] = []
        for item in array {
            guard let number = try file.number(item), number.isFinite else { return nil }
            numbers.append(number)
        }

        return numbers
    }

    func matrix(_ value: PdfValue?) throws -> Affine? {
        guard let m = try numbers(value, 6) else { return nil }
        return Affine(a: m[0], b: m[1], c: m[2], d: m[3], e: m[4], f: m[5])
    }

    static func invertible(_ m: Affine) -> Bool {
        let determinant = m.a * m.d - m.b * m.c
        return determinant.isFinite && abs(determinant) > 1e-12 && m.e.isFinite && m.f.isFinite
    }

    /// The rectangle a closed polygon of four corners with axis-aligned sides covers, or nil.
    static func rectangle(_ points: [RasterPoint]) -> Box? {
        guard points.count == 4 || (points.count == 5 && points[4] == points[0]) else { return nil }

        // The sides run across and down in turn (a shape like 0 0, 10 0, 0 0, 0 10 encloses nothing).
        let firstAcross = abs(points[0].y - points[1].y) <= 1e-6
        for index in 0..<4 {
            let (a, b) = (points[index], points[(index + 1) % 4])
            let across = abs(a.y - b.y) <= 1e-6 && abs(a.x - b.x) > 1e-6
            let down = abs(a.x - b.x) <= 1e-6 && abs(a.y - b.y) > 1e-6
            let wantAcross = (index % 2 == 0) == firstAcross
            if !(wantAcross ? across : down) { return nil }
        }

        let xs = points.prefix(4).map { $0.x }, ys = points.prefix(4).map { $0.y }
        return (xs.min()!, ys.min()!, xs.max()!, ys.max()!)
    }

    /// How much of the pixel `at` (0 to 1) lies between `from` and `to`.
    static func overlap(_ at: Int, _ from: Double, _ to: Double) -> Double {
        min(max(min(Double(at + 1), to) - max(Double(at), from), 0), 1)
    }

    /// A colour component as poppler quantizes it: to 16.16 fixed point (truncated), then to a byte (rounded).
    static func channel(_ value: Double) -> Float {
        let fixedPoint = Int(min(max(value, 0), 1) * 65536)
        return Float(((fixedPoint << 8) - fixedPoint + 0x8000) >> 16)
    }

    /// CMYK to RGB as xpdf and poppler convert device CMYK without a colour profile: the RGB of each of the sixteen
    /// ink combinations (a press's cyan is 0/173/239, its black 35/31/32), weighted by how much of each the colour has.
    static func cmykToRgb(_ c: Double, _ m: Double, _ y: Double, _ k: Double) -> Color {
        let (c1, m1, y1, k1) = (1 - c, 1 - m, 1 - y, 1 - k)
        var x = c1 * m1 * y1 * k1
        var (r, g, b) = (x, x, x)
        x = c1 * m1 * y1 * k
        r += 0.1373 * x
        g += 0.1216 * x
        b += 0.1255 * x
        x = c1 * m1 * y * k1
        r += x
        g += 0.9490 * x
        x = c1 * m1 * y * k
        r += 0.1098 * x
        g += 0.1020 * x
        x = c1 * m * y1 * k1
        r += 0.9255 * x
        b += 0.5490 * x
        x = c1 * m * y1 * k
        r += 0.1412 * x
        x = c1 * m * y * k1
        r += 0.9294 * x
        g += 0.1098 * x
        b += 0.1412 * x
        x = c1 * m * y * k
        r += 0.1333 * x
        x = c * m1 * y1 * k1
        g += 0.6784 * x
        b += 0.9373 * x
        x = c * m1 * y1 * k
        g += 0.0588 * x
        b += 0.1412 * x
        x = c * m1 * y * k1
        g += 0.6510 * x
        b += 0.3137 * x
        x = c * m1 * y * k
        g += 0.0745 * x
        x = c * m * y1 * k1
        r += 0.1804 * x
        g += 0.1922 * x
        b += 0.5725 * x
        x = c * m * y1 * k
        b += 0.0078 * x
        x = c * m * y * k1
        r += 0.2118 * x
        g += 0.2119 * x
        b += 0.2235 * x
        return (r, g, b)
    }
}
