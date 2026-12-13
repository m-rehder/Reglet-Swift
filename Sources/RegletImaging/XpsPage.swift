import Foundation
import RegletCore

/// A clip of the XPS page: its geometry in device units, inside the clips before it.
final class XpsClip {
    let parent: XpsClip?
    let data: String
    let depth: Int

    init(_ parent: XpsClip?, _ data: String, _ depth: Int) {
        self.parent = parent
        self.data = data
        self.depth = depth
    }
}

/// Collects the markup of one XPS fixed page while `PdfPagePainter` runs a PDF page in vector mode (ADR-0053 phase 8):
/// paths, strokes, images and text as XPS elements, and what the painter could only draw as pixels as images.
/// Coordinates are the painter's device units, `deviceScale` of them a point; the page's root canvas scales them to XPS's
/// 1/96 inch.
final class XpsPage {
    private let resources: XpsResources
    private let deviceScale: Double
    private var body = ""
    private var open: [XpsClip] = []

    /// The parts (images, fonts) the page draws, for its required-resource relationships.
    private(set) var parts: Set<String> = []

    /// The markup so far, in UTF-8 bytes (counted without walking the string).
    var length: Int { body.utf8.count }

    init(_ resources: XpsResources, deviceScale: Double) {
        self.resources = resources
        self.deviceScale = deviceScale
    }

    func fill(_ path: RasterPath, _ ctm: Affine, evenOdd: Bool, _ color: PdfPagePainter.Color, _ alpha: Double, _ clip: XpsClip?) {
        enter(clip)
        body += "<Path Data=\"\(Self.geometry(path, ctm, evenOdd: evenOdd))\" Fill=\"\(Self.color(color, alpha))\"/>"
    }

    func stroke(
        _ path: RasterPath, _ ctm: Affine, width: Double, cap: Int, join: Int, miterLimit: Double, dashes: [Double], phase: Double,
        _ color: PdfPagePainter.Color, _ alpha: Double, _ clip: XpsClip?
    ) {
        enter(clip)

        // Drawn in user space through the CTM, so that a stretched mapping widens the line as in the PDF. A width of 0 is the
        // thinnest line the device shows: a quarter of a point here.
        let minScale = Self.minScale(ctm)
        if minScale <= 0 { return }
        let width = width <= 0 ? 0.25 * deviceScale / minScale : width
        let capName = cap == 1 ? "Round" : cap == 2 ? "Square" : "Flat"
        body += "<Path Data=\"\(Self.geometry(path, .identity, evenOdd: false))\" RenderTransform=\"\(Self.matrix(ctm))\" Stroke=\"\(Self.color(color, alpha))\""
            + " StrokeThickness=\"\(Self.number(width))\" StrokeStartLineCap=\"\(capName)\" StrokeEndLineCap=\"\(capName)\""
            + " StrokeLineJoin=\"\(join == 1 ? "Round" : join == 2 ? "Bevel" : "Miter")\""
        if join == 0 {
            // XPS measures the miter against half the line's width, PDF against all of it.
            body += " StrokeMiterLimit=\"\(Self.number(max(miterLimit, 1) * 2))\""
        }

        if !dashes.isEmpty {
            // XPS counts dashes in line widths.
            body += " StrokeDashArray=\"\(dashes.map { Self.number($0 / width) }.joined(separator: " "))\" StrokeDashOffset=\"\(Self.number(phase / width))\""
                + " StrokeDashCap=\"\(capName)\""
        }

        body += "/>"
    }

    /// An image on the unit square of `ctm`, its first row at the top (PDF's image space).
    func image(
        width: Int, height: Int, rgb: [UInt8]?, alpha: [UInt8]?, color: PdfPagePainter.Color?, _ ctm: Affine, opacity: Double, _ clip: XpsClip?
    ) throws {
        let part = try resources.image(width: width, height: height, rgb: rgb, alpha: alpha, color: color)
        enter(clip)
        parts.insert(part)
        let placement = ctm.after(Affine(a: 1, b: 0, c: 0, d: -1, e: 0, f: 1))
        body += "<Path Data=\"M 0,0 L 1,0 1,1 0,1 Z\" RenderTransform=\"\(Self.matrix(placement))\""
        if opacity < 1 { body += " Opacity=\"\(Self.number(opacity))\"" }
        body += "><Path.Fill><ImageBrush ImageSource=\"\(part)\" Viewbox=\"0,0,\(width),\(height)\" ViewboxUnits=\"Absolute\""
            + " Viewport=\"0,0,1,1\" ViewportUnits=\"Absolute\" TileMode=\"None\"/></Path.Fill></Path>"
    }

    /// What the painter drew as pixels, at its device position (already clipped).
    func pixels(left: Int, top: Int, width: Int, height: Int, rgba: [UInt8]) throws {
        let part = try resources.image(width: width, height: height, rgba: rgba)
        enter(nil)
        parts.insert(part)
        body += "<Path Data=\"M \(left),\(top) L \(left + width),\(top) \(left + width),\(top + height) \(left),\(top + height) Z\">"
            + "<Path.Fill><ImageBrush ImageSource=\"\(part)\" Viewbox=\"0,0,\(width),\(height)\" ViewboxUnits=\"Absolute\""
            + " Viewport=\"\(left),\(top),\(width),\(height)\" ViewportUnits=\"Absolute\" TileMode=\"None\"/></Path.Fill></Path>"
    }

    /// A run of glyphs of an embedded or stand-in TrueType font, placed one by one: `glyphs` holds each glyph's index, its
    /// origin along the baseline in text space, how much it is stretched across (a stand-in to the PDF's widths, as the
    /// rasterizer draws it) and the text it shows; `ctm` maps text space (the font size included, y up) to device units.
    /// Glyphs stretched alike share one element.
    func glyphs(
        _ xpsFont: XpsFont, _ ctm: Affine, _ glyphs: [(glyph: Int, x: Double, stretch: Double, text: String)],
        _ color: PdfPagePainter.Color, _ alpha: Double, _ clip: XpsClip?
    ) {
        if glyphs.isEmpty { return }
        let font = resources.font(xpsFont, glyphs.map(\.glyph))
        enter(clip)
        parts.insert(font)
        var first = 0
        while first < glyphs.count {
            let stretch = glyphs[first].stretch
            var last = first
            while last + 1 < glyphs.count && abs(glyphs[last + 1].stretch - stretch) < 0.005 { last += 1 }
            element(xpsFont, font, ctm, glyphs, first, last, color, alpha)
            first = last + 1
        }
    }

    private func element(
        _ xpsFont: XpsFont, _ font: String, _ ctm: Affine, _ glyphs: [(glyph: Int, x: Double, stretch: Double, text: String)], _ first: Int, _ last: Int,
        _ color: PdfPagePainter.Color, _ alpha: Double
    ) {
        // XPS's glyph space runs down; an em of 100 keeps the advances (in hundredths of an em) whole enough.
        let (start, stretch) = (glyphs[first].x, glyphs[first].stretch)
        let placement = ctm.after(Affine(a: 0.01 * stretch, b: 0, c: 0, d: -0.01, e: start, f: 0))
        body += "<Glyphs RenderTransform=\"\(Self.matrix(placement))\" OriginX=\"0\" OriginY=\"0\" FontRenderingEmSize=\"100\" FontUri=\"\(font)\""
            + " Fill=\"\(Self.color(color, alpha))\"" + (xpsFont.italic ? " StyleSimulations=\"ItalicSimulation\"" : "") + " Indices=\""

        // One cluster per glyph: "(characters:1)index,advance".
        var text = ""
        for index in first...last {
            let (glyph, x, _, shown) = glyphs[index]
            if index > first { body += ";" }
            let characters = shown.isEmpty ? 1 : shown.utf16.count
            if characters != 1 { body += "(\(characters):1)" }

            // The last glyph moves nothing after it: it keeps the font's own advance (MuPDF reports an advance there as an error).
            body += String(glyph)
            if index < last { body += "," + Self.number((glyphs[index + 1].x - x) / stretch * 100) }
            text += shown.isEmpty ? "\u{FFFD}" : shown
        }

        // A string starting with "{" would be read as an escape.
        body += "\" UnicodeString=\"" + (text.hasPrefix("{") ? "{}" : "") + Self.escape(text) + "\"/>"
    }

    /// A transparent area that leads to `address` when clicked.
    func link(left: Double, top: Double, width: Double, height: Double, address: String) {
        enter(nil)
        body += "<Path Data=\"\(Self.rectangle(left, top, width, height))\" Fill=\"#00FFFFFF\" FixedPage.NavigateUri=\"\(Self.escape(address))\"/>"
    }

    /// A named element at the page's left edge at height `y`, which links lead to.
    func target(_ name: String, y: Double) {
        enter(nil)
        body += "<Path Name=\"\(name)\" Data=\"\(Self.rectangle(0, y, 1, 1))\" Fill=\"#00FFFFFF\"/>"
    }

    private static func rectangle(_ left: Double, _ top: Double, _ width: Double, _ height: Double) -> String {
        "M \(number(left)),\(number(top)) L \(number(left + width)),\(number(top)) \(number(left + width)),\(number(top + height)) \(number(left)),\(number(top + height)) Z"
    }

    /// The page's markup: its size in XPS units, its content in device units scaled down.
    func markup(width: Double, height: Double, language: String) -> String {
        enter(nil)
        let scale = Self.number(96 / 72.0 / deviceScale)
        return "<FixedPage xmlns=\"http://schemas.microsoft.com/xps/2005/06\" xml:lang=\"\(language)\" Width=\"\(Self.number(width))\""
            + " Height=\"\(Self.number(height))\"><Canvas RenderTransform=\"\(scale),0,0,\(scale),0,0\">" + body + "</Canvas></FixedPage>"
    }

    /// Closes the clip canvases `clip` does not share and opens its own.
    private func enter(_ clip: XpsClip?) {
        var chain: [XpsClip] = []
        var node = clip
        while let current = node {
            chain.append(current)
            node = current.parent
        }

        chain.reverse()
        var shared = 0
        while shared < open.count && shared < chain.count && open[shared] === chain[shared] { shared += 1 }
        while open.count > shared {
            body += "</Canvas>"
            open.removeLast()
        }

        for index in shared..<chain.count {
            body += "<Canvas Clip=\"\(chain[index].data)\">"
            open.append(chain[index])
        }
    }

    /// A path in XPS's abbreviated geometry, through `map`; F 0 is even-odd, F 1 non-zero.
    static func geometry(_ path: RasterPath, _ map: Affine, evenOdd: Bool) -> String {
        var data = evenOdd ? "F 0" : "F 1"
        func point(_ point: RasterPoint) {
            let (x, y) = map.apply(point.x, point.y)
            data += number(x) + "," + number(y)
        }

        for figure in path.figures {
            data += " M "
            point(figure.start)
            for segment in figure.segments {
                data += segment.curve ? " C " : " L "
                if segment.curve {
                    point(segment.c1)
                    data += " "
                    point(segment.c2)
                    data += " "
                }

                point(segment.to)
            }

            if figure.closed { data += " Z" }
        }

        // A path of no figures still needs one, to clip everything away or draw nothing.
        return path.isEmpty ? data + " M 0,0 Z" : data
    }

    /// How much the mapping shrinks along the axis it shrinks most.
    private static func minScale(_ m: Affine) -> Double {
        let sum = (m.a * m.a + m.b * m.b + m.c * m.c + m.d * m.d) / 2
        let spread = pow((m.a * m.a + m.b * m.b - m.c * m.c - m.d * m.d) / 2, 2) + pow(m.a * m.c + m.b * m.d, 2)
        let largest = (sum + spread.squareRoot()).squareRoot()
        return largest > 0 ? abs(m.a * m.d - m.b * m.c) / largest : 0
    }

    private static func matrix(_ m: Affine) -> String {
        "\(number(m.a)),\(number(m.b)),\(number(m.c)),\(number(m.d)),\(number(m.e)),\(number(m.f))"
    }

    private static func color(_ color: PdfPagePainter.Color, _ alpha: Double) -> String {
        func byte(_ value: Double) -> Int { Int((min(max(value.isFinite ? value : 0, 0), 1) * 255).rounded(.toNearestOrEven)) }
        return "#" + [alpha, color.r, color.g, color.b].map { String(format: "%02X", byte($0)) }.joined()
    }

    /// At most four decimals, rounded half to even and without trailing zeros (as .NET's "0.####" after Math.Round).
    static func number(_ value: Double) -> String {
        let rounded = ((value.isFinite ? value : 0) * 10000).rounded(.toNearestOrEven) / 10000
        if rounded == 0 { return "0" }
        var text = String(format: "%.4f", rounded)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    static func escape(_ text: String) -> String {
        let clean = (try? XmlText.clean(text, .replace)) ?? text
        var escaped = ""
        for character in clean.unicodeScalars {
            switch character {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case "\"": escaped += "&quot;"
            case "\t": escaped += "&#9;"
            case "\n": escaped += "&#10;"
            case "\r": escaped += "&#13;"
            default: escaped.unicodeScalars.append(character)
            }
        }

        return escaped
    }
}
