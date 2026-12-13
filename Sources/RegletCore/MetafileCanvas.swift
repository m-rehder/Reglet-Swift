import Foundation

/// Plays GDI drawing calls in logical coordinates into SVG in output coordinates (device pixels for EMF, the
/// placeable bounds for WMF). Arcs and ellipses become Bézier curves before the transformation, so every mapping,
/// sheared or not, stays exact. The SVG text is the same as .NET's for the same records (numbers, order, ids).
final class MetafileCanvas {
    private static let maxClips = 16
    private static let maxSaved = 1024

    private var body = ""
    private var defs = ""
    private var reported: Set<String> = []
    private var saved: [MetafileState] = []
    private var hatches: [String: String] = [:]
    private var decoders: [Int: CodePageDecoder] = [:]
    private let warn: (String) -> Void
    private let viewX, viewY, viewWidth, viewHeight, widthPoints, heightPoints: Double
    private var openClip: MetafileClip?
    private var path: String?
    private var figure = false
    private var ids = 0
    private var pixels = 0

    private(set) var state = MetafileState()

    /// One device pixel in output units: the width of a cosmetic pen.
    let devicePixel: Double

    /// Device pixels a millimetre, for the fixed map modes of EMF.
    /// The budget of the document the picture is read for; its bitmaps count against it.
    var media: ReaderGuard.MediaBudget?
    var pixelsPerMmX = 96 / 25.4
    var pixelsPerMmY = 96 / 25.4

    private(set) var elements = 0

    /// The bounds, in output units, of what was drawn (the size of a WMF that sets no window).
    private(set) var extent: (left: Double, top: Double, right: Double, bottom: Double)?

    init(
        warn: @escaping (String) -> Void, view: (x: Double, y: Double, width: Double, height: Double),
        widthPoints: Double, heightPoints: Double, devicePixel: Double
    ) {
        self.warn = warn
        (viewX, viewY, viewWidth, viewHeight) = view
        self.widthPoints = widthPoints
        self.heightPoints = heightPoints
        self.devicePixel = devicePixel
    }

    func report(_ what: String) {
        if reported.insert(what).inserted { warn(what) }
    }

    /// Stops a picture whose translation grows beyond the image size limit (the SVG must still be written).
    /// Counts UTF-8 bytes (.NET counts UTF-16 units): the SVG is written as UTF-8, and Swift counts those at once.
    func checkSize() throws {
        if body.utf8.count + defs.utf8.count + (path?.utf8.count ?? 0) > ResourceLimits.default.maxImageBytes {
            throw RegletError.image("The translated drawing exceeds the image size limit.")
        }
    }

    func finish() -> [UInt8] {
        closeClipGroups()
        var svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"" + Self.n(widthPoints) + "pt\" height=\""
            + Self.n(heightPoints) + "pt\" viewBox=\"" + Self.n(viewX) + " " + Self.n(viewY) + " "
            + Self.n(viewWidth) + " " + Self.n(viewHeight) + "\" preserveAspectRatio=\"none\">\n"
        if !defs.isEmpty { svg += "<defs>\n" + defs + "</defs>\n" }
        svg += body + "</svg>\n"
        return Array(svg.utf8)
    }

    // MARK: - state

    func save() {
        if saved.count >= Self.maxSaved {
            report("device contexts saved too deeply are not kept")
            return
        }
        saved.append(state.clone())
    }

    /// RestoreDC: a negative number counts back from the last save, a positive one names the save.
    func restore(_ which: Int) {
        let count = which < 0 ? -which : saved.count - which + 1
        guard count > 0, count <= saved.count else { return }
        saved.removeLast(count - 1)
        state = saved.removeLast()
    }

    var transform: Affine {
        let state = self.state
        var scaleX: Double, scaleY: Double
        switch state.mapMode {
        case 2: (scaleX, scaleY) = (pixelsPerMmX * 0.1, -pixelsPerMmY * 0.1)
        case 3: (scaleX, scaleY) = (pixelsPerMmX * 0.01, -pixelsPerMmY * 0.01)
        case 4: (scaleX, scaleY) = (pixelsPerMmX * 0.254, -pixelsPerMmY * 0.254)
        case 5: (scaleX, scaleY) = (pixelsPerMmX * 0.0254, -pixelsPerMmY * 0.0254)
        case 6: (scaleX, scaleY) = (pixelsPerMmX * 25.4 / 1440, -pixelsPerMmY * 25.4 / 1440)
        case 7, 8:
            scaleX = state.viewportWidth / state.windowWidth
            scaleY = state.viewportHeight / state.windowHeight
            if state.mapMode == 7 {
                let scale = netMin(abs(scaleX), abs(scaleY))
                (scaleX, scaleY) = (Double(signOf: scaleX, magnitudeOf: scale), Double(signOf: scaleY, magnitudeOf: scale))
            }
        default: (scaleX, scaleY) = (1, 1)
        }
        let page = Affine(
            a: scaleX, b: 0, c: 0, d: scaleY,
            e: state.viewportX - state.windowX * scaleX, f: state.viewportY - state.windowY * scaleY)
        return page.after(state.world)
    }

    // MARK: - clipping

    func resetClip() { state.clip = .none }

    func intersectClip(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double) {
        addClip(rectanglePath(left, top, right, bottom), false, replace: false)
    }

    func excludeClip(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double) {
        addClip(outsidePath() + rectanglePath(left, top, right, bottom), true, replace: false)
    }

    /// RGN_AND (1), RGN_DIFF (4) and RGN_COPY (5) with a path in output coordinates; the others are reported.
    func clip(_ outputPath: String, _ mode: Int, evenOdd: Bool) {
        switch mode {
        case 1: addClip(outputPath, evenOdd, replace: false)
        case 4: addClip(outsidePath() + outputPath, true, replace: false)
        case 5: addClip(outputPath, evenOdd, replace: true)
        default: report("clipping regions combined by union or exclusive or are left out")
        }
    }

    private func addClip(_ path: String, _ evenOdd: Bool, replace: Bool) {
        if !replace && state.clip.ids.count >= Self.maxClips {
            report("more than 16 nested clipping regions are left out")
            return
        }
        ids += 1
        let id = "c" + String(ids)
        defs += "<clipPath id=\"" + id + "\"><path d=\"" + path + "\"" + (evenOdd ? " clip-rule=\"evenodd\"" : "") + "/></clipPath>\n"
        state.clip = MetafileClip(replace ? [id] : state.clip.ids + [id])
    }

    private func outsidePath() -> String {
        let margin = 10 * netMax(viewWidth, viewHeight)
        return Self.rect(viewX - margin, viewY - margin, viewX + viewWidth + margin, viewY + viewHeight + margin)
    }

    private static func rect(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double) -> String {
        "M" + n(left) + " " + n(top) + "H" + n(right) + "V" + n(bottom) + "H" + n(left) + "Z"
    }

    /// Rectangles in output coordinates (a region of an EMF clip) as one path.
    static func regionPath(_ rectangles: [(left: Double, top: Double, right: Double, bottom: Double)]) -> String {
        rectangles.map { rect($0.left, $0.top, $0.right, $0.bottom) }.joined()
    }

    private func syncClip() {
        if openClip === state.clip || (openClip == nil && state.clip.ids.isEmpty) { return }
        closeClipGroups()
        for id in state.clip.ids { body += "<g clip-path=\"url(#" + id + ")\">\n" }
        openClip = state.clip
    }

    private func closeClipGroups() {
        guard let open = openClip else { return }
        for _ in open.ids { body += "</g>\n" }
        openClip = nil
    }

    // MARK: - paths

    var inPath: Bool { path != nil }

    func beginPath() {
        path = ""
        figure = false
    }

    func abortPath() { path = nil }

    func closeFigure() {
        if path != nil && figure {
            path! += "Z"
            figure = false
        }
    }

    /// The path of the last bracket in output coordinates, taken (nil without one).
    func takePath() -> String? {
        let taken = path
        path = nil
        return taken?.isEmpty == false ? taken : nil
    }

    /// FillPath, StrokePath and StrokeAndFillPath.
    func drawPath(_ path: String, fill: Bool, stroke: Bool) { shape(path, fill: fill, stroke: stroke) }

    func moveTo(_ x: Double, _ y: Double) {
        state.x = x
        state.y = y
        if path != nil {
            path! += "M" + point(x, y)
            figure = true
        }
    }

    func lineTo(_ x: Double, _ y: Double) { polyTo([(x, y)], bezier: false) }

    /// PolylineTo and PolyBezierTo: from the current position, which moves to the last point.
    func polyTo(_ points: [(x: Double, y: Double)], bezier: Bool) {
        guard let last = points.last, !bezier || points.count % 3 == 0 else { return }
        let segments = self.segments(points, 0, bezier)
        if path != nil {
            startFigure()
            path! += segments
        } else {
            shape("M" + point(state.x, state.y) + segments, fill: false, stroke: true)
        }
        (state.x, state.y) = last
    }

    /// Polyline, Polygon, PolyBezier, PolyPolyline and PolyPolygon.
    func poly(_ figures: [[(x: Double, y: Double)]], closed: Bool, bezier: Bool = false) {
        var path = ""
        for points in figures {
            if points.count < 2 || (bezier && (points.count - 1) % 3 != 0) { continue }
            path += "M" + point(points[0].x, points[0].y) + segments(points, 1, bezier)
            if closed { path += "Z" }
        }
        figure(path, closed: closed)
    }

    /// PolyDraw: points with the types move (6), line (2) and Bézier (4, three at a time), each perhaps closing (1).
    func polyDraw(_ points: [(x: Double, y: Double)], _ types: [UInt8]) {
        let own = path == nil
        if own {
            // A line or curve first starts at the current position (StartFigure).
            beginPath()
        }
        var index = 0
        while index < points.count {
            defer { index += 1 }
            switch types[index] & ~1 {
            case 6: moveTo(points[index].x, points[index].y)
            case 2: lineTo(points[index].x, points[index].y)
            case 4 where index + 2 < points.count:
                polyTo([points[index], points[index + 1], points[index + 2]], bezier: true)
                index += 2
            default: continue
            }
            if types[index] & 1 != 0 { closeFigure() }
        }
        if own, let taken = takePath() { shape(taken, fill: false, stroke: true) }
    }

    func rectangle(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double) {
        figure(rectanglePath(left, top, right, bottom), closed: true)
    }

    func roundRectangle(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double, _ width: Double, _ height: Double) {
        let (left, right) = (netMin(left, right), netMax(left, right))
        let (top, bottom) = (netMin(top, bottom), netMax(top, bottom))
        let rx = netMin(abs(width) / 2, (right - left) / 2)
        let ry = netMin(abs(height) / 2, (bottom - top) / 2)
        if rx <= 0 || ry <= 0 {
            rectangle(left, top, right, bottom)
            return
        }
        var path = "M" + point(right - rx, top)
        arc(&path, right - rx, top + ry, rx, ry, Double.pi / 2, -Double.pi / 2)
        path += "L" + point(right, bottom - ry)
        arc(&path, right - rx, bottom - ry, rx, ry, 0, -Double.pi / 2)
        path += "L" + point(left + rx, bottom)
        arc(&path, left + rx, bottom - ry, rx, ry, -Double.pi / 2, -Double.pi / 2)
        path += "L" + point(left, top + ry)
        arc(&path, left + rx, top + ry, rx, ry, Double.pi, -Double.pi / 2)
        path += "Z"
        figure(path, closed: true)
    }

    func ellipse(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double) {
        let (cx, cy, rx, ry) = Self.box(left, top, right, bottom)
        var path = "M" + point(cx + rx, cy)
        arc(&path, cx, cy, rx, ry, 0, 2 * Double.pi)
        path += "Z"
        figure(path, closed: true)
    }

    enum ArcKind { case arc, arcTo, chord, pie }

    /// Arc, ArcTo, Chord and Pie: the radials through the start and end points cut the ellipse of the box.
    func arc(
        _ kind: ArcKind, _ left: Double, _ top: Double, _ right: Double, _ bottom: Double,
        _ startX: Double, _ startY: Double, _ endX: Double, _ endY: Double
    ) {
        let (cx, cy, rx, ry) = Self.box(left, top, right, bottom)
        if rx <= 0 || ry <= 0 { return }
        let start = atan2(-(startY - cy) / ry, (startX - cx) / rx)
        let end = atan2(-(endY - cy) / ry, (endX - cx) / rx)
        var sweep = end - start
        while sweep <= 0 { sweep += 2 * Double.pi }

        // Counterclockwise as seen on the page; a mirroring mapping turns the logical sense round.
        let clockwise = state.clockwise != (transform.determinant < 0)
        if clockwise {
            sweep -= 2 * Double.pi
            if sweep == 0 { sweep = -2 * Double.pi }
        }

        let first = point(cx + rx * cos(start), cy - ry * sin(start))
        var path = ""
        switch kind {
        case .pie:
            path += "M" + point(cx, cy) + "L" + first
        case .arcTo where self.path == nil:
            path += "M" + point(state.x, state.y) + "L" + first
        case .arcTo:
            startFigure()
            path += "L" + first
        default:
            path += "M" + first
        }
        arc(&path, cx, cy, rx, ry, start, sweep)
        if kind == .chord || kind == .pie { path += "Z" }
        if kind == .arcTo {
            (state.x, state.y) = (cx + rx * cos(start + sweep), cy - ry * sin(start + sweep))
            if self.path != nil {
                self.path! += path
                return
            }
        }
        figure(path, closed: kind == .chord || kind == .pie)
    }

    /// AngleArc: a line from the current position to the start of a circular arc (degrees, counterclockwise).
    func angleArc(_ cx: Double, _ cy: Double, _ radius: Double, _ startDegrees: Double, _ sweepDegrees: Double) {
        var start = startDegrees * Double.pi / 180
        var sweep = netClamp(sweepDegrees, -360, 360) * Double.pi / 180
        if transform.determinant < 0 { (start, sweep) = (-start, -sweep) }
        var path = ""
        let first = point(cx + radius * cos(start), cy - radius * sin(start))
        if self.path == nil {
            path += "M" + point(state.x, state.y)
        } else {
            startFigure()
        }
        path += "L" + first
        arc(&path, cx, cy, radius, radius, start, sweep)
        (state.x, state.y) = (cx + radius * cos(start + sweep), cy - radius * sin(start + sweep))
        if self.path != nil {
            self.path! += path
        } else {
            shape(path, fill: false, stroke: true)
        }
    }

    /// SetPixel: one device pixel of a colour.
    func pixel(_ x: Double, _ y: Double, _ color: UInt32) {
        let (px, py) = transform.apply(x, y)
        emit("<rect x=\"\(Self.n(px))\" y=\"\(Self.n(py))\" width=\"\(Self.n(devicePixel))\" height=\"\(Self.n(devicePixel))\" fill=\"\(self.color(color))\"/>")
    }

    /// A rectangle filled with a brush or a colour and no outline (PatBlt, BitBlt without a source, FillRgn).
    func fillArea(_ outputPath: String, _ brush: MetafileBrush) {
        if let fill = fill(brush) { emit("<path d=\"\(outputPath)\" fill=\"\(fill)\"/>") }
    }

    func rectanglePath(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double) -> String {
        "M" + point(left, top) + "L" + point(right, top) + "L" + point(right, bottom) + "L" + point(left, bottom) + "Z"
    }

    private func figure(_ path: String, closed: Bool) {
        if path.isEmpty { return }
        if self.path != nil {
            self.path! += path
            figure = !closed
            return
        }
        shape(path, fill: closed, stroke: true)
    }

    private func startFigure() {
        if !figure {
            path! += "M" + point(state.x, state.y)
            figure = true
        }
    }

    private func segments(_ points: [(x: Double, y: Double)], _ from: Int, _ bezier: Bool) -> String {
        var segments = ""
        for index in from..<max(from, points.count) {
            if !bezier {
                segments += "L"
            } else if (index - from) % 3 == 0 {
                segments += "C"
            } else {
                segments += " "
            }
            segments += point(points[index].x, points[index].y)
        }
        return segments
    }

    private static func box(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double) -> (Double, Double, Double, Double) {
        ((left + right) / 2, (top + bottom) / 2, abs(right - left) / 2, abs(bottom - top) / 2)
    }

    /// Bézier segments of at most a quarter turn along the ellipse (angles counterclockwise on a y-down page).
    private func arc(_ path: inout String, _ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, _ start: Double, _ sweep: Double) {
        // .NET converts NaN to 0 (saturating); at most four parts for the sweeps that reach here.
        let quarters = (abs(sweep) / (Double.pi / 2) - 1e-9).rounded(.up)
        let parts = quarters.isFinite ? max(1, Int(netClamp(quarters, -1e6, 1e6))) : 1
        let step = sweep / Double(parts)
        let k = 4.0 / 3 * tan(step / 4)
        for part in 0..<parts {
            let a = start + Double(part) * step
            let b = a + step
            let (ax, ay) = (cx + rx * cos(a), cy - ry * sin(a))
            let (bx, by) = (cx + rx * cos(b), cy - ry * sin(b))
            path += "C" + point(ax - k * rx * sin(a), ay - k * ry * cos(a))
                + " " + point(bx + k * rx * sin(b), by + k * ry * cos(b))
                + " " + point(bx, by)
        }
    }

    // MARK: - painting

    private func shape(_ path: String, fill: Bool, stroke: Bool) {
        let fillValue = fill ? self.fill(state.brush) : nil
        let strokeValue = stroke ? self.stroke(state.pen) : nil
        if fillValue == nil && strokeValue == nil { return }
        var element = "<path d=\"" + path + "\" fill=\"" + (fillValue ?? "none") + "\""
        if fillValue != nil { element += state.evenOdd ? " fill-rule=\"evenodd\"" : " fill-rule=\"nonzero\"" }
        emit(element + (strokeValue ?? "") + "/>")
    }

    private func fill(_ brush: MetafileBrush) -> String? {
        switch brush.style {
        case 0: return color(brush.color)
        case 1: return nil
        case 2 where brush.hatch >= 0 && brush.hatch <= 5: return hatch(brush.hatch, brush.color)
        default:
            report("pattern brushes are left out")
            return nil
        }
    }

    private func hatch(_ style: Int, _ color: UInt32) -> String {
        let background = state.opaque ? self.color(state.backColor) : nil
        let key = "\(style):\(color):\(background ?? "")"
        if let id = hatches[key] { return "url(#\(id))" }
        ids += 1
        let id = "h" + String(ids)
        hatches[key] = id
        let size = 8 * devicePixel
        let half = Self.n(size / 2)
        let full = Self.n(size)
        let lines: String
        switch style {
        case 0: lines = "M0 \(half)H\(full)"
        case 1: lines = "M\(half) 0V\(full)"
        case 2: lines = "M0 0L\(full) \(full)"
        case 3: lines = "M0 \(full)L\(full) 0"
        case 4: lines = "M0 \(half)H\(full)M\(half) 0V\(full)"
        default: lines = "M0 0L\(full) \(full)M0 \(full)L\(full) 0"
        }
        defs += "<pattern id=\"" + id + "\" patternUnits=\"userSpaceOnUse\" width=\"" + full + "\" height=\"" + full + "\">"
        if let background {
            defs += "<rect width=\"" + full + "\" height=\"" + full + "\" fill=\"" + background + "\"/>"
        }
        defs += "<path d=\"" + lines + "\" fill=\"none\" stroke=\"" + self.color(color) + "\" stroke-width=\"" + Self.n(devicePixel) + "\"/></pattern>\n"
        return "url(#\(id))"
    }

    private func stroke(_ pen: MetafilePen) -> String? {
        if pen.isNull { return nil }
        let width = pen.cosmetic || pen.width <= 0 ? devicePixel : pen.width * scale
        var result = " stroke=\"" + color(pen.color) + "\" stroke-width=\"" + Self.n(width) + "\""
        let cap: String
        switch pen.style & 0xF00 {
        case 0x100: cap = "square"
        case 0x200: cap = "butt"
        default: cap = "round"
        }
        result += " stroke-linecap=\"" + cap + "\""
        let join: String
        switch pen.style & 0xF000 {
        case 0x1000: join = "bevel"
        case 0x2000: join = "miter"
        default: join = "round"
        }
        result += " stroke-linejoin=\"" + join + "\""
        if join == "miter" { result += " stroke-miterlimit=\"" + Self.n(netMax(1, state.miterLimit)) + "\"" }

        // GDI draws cosmetic dashes in device pixels and geometric ones in multiples of the width.
        let unit = pen.cosmetic || pen.width <= 0 ? devicePixel : width
        var dashes: [Double]?
        switch pen.style & 0xF {
        case 1: dashes = pen.cosmetic ? [18, 6] : [3, 1]
        case 2: dashes = pen.cosmetic ? [3, 3] : [1, 1]
        case 3: dashes = pen.cosmetic ? [9, 6, 3, 6] : [3, 1, 1, 1]
        case 4: dashes = pen.cosmetic ? [9, 3, 3, 3, 3, 3] : [3, 1, 1, 1, 1, 1]
        case 7:
            if let user = pen.dashes, !user.isEmpty { dashes = user.map { $0 * scale / unit } }
        default: break
        }
        if let dashes, dashes.contains(where: { $0 > 0 }) {
            result += " stroke-dasharray=\"" + dashes.map { Self.n(netMax(0, $0) * unit) }.joined(separator: " ") + "\""
        }
        return result
    }

    /// The length scale of the current mapping (for pen widths).
    private var scale: Double { abs(transform.determinant).squareRoot() }

    func color(_ value: UInt32) -> String {
        var value = value
        if value >> 24 == 1 {
            if let palette = state.palette, Int(value & 0xFFFF) < palette.count {
                value = palette[Int(value & 0xFFFF)]
            } else {
                report("colours of a palette that is not selected are drawn black")
                return "#000000"
            }
        }
        return "#" + Self.hex2(value & 0xFF) + Self.hex2(value >> 8 & 0xFF) + Self.hex2(value >> 16 & 0xFF)
    }

    private static func hex2(_ value: UInt32) -> String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: [digits[Int(value >> 4 & 0xF)], digits[Int(value & 0xF)]], as: UTF8.self)
    }

    private func emit(_ element: String) {
        syncClip()
        body += element
        body += "\n"
        elements += 1
    }

    private func point(_ x: Double, _ y: Double) -> String {
        let (px, py) = transform.apply(x, y)
        track(px, py)
        return Self.n(px) + " " + Self.n(py)
    }

    private func track(_ x: Double, _ y: Double) {
        guard x.isFinite, y.isFinite else { return }
        if let (left, top, right, bottom) = extent {
            extent = (Swift.min(left, x), Swift.min(top, y), Swift.max(right, x), Swift.max(bottom, y))
        } else {
            extent = (x, y, x, y)
        }
    }

    /// .NET's `(Math.Round(Math.Clamp(value, -1e9, 1e9), 3) + 0.0).ToString("0.###", InvariantCulture)`; "0" for
    /// NaN and infinity. The value is rounded half to even at its thousandths as .NET does (scale, round, scale back);
    /// the scaled integer is printed digit by digit, which is what .NET's 15 significant digits show of it.
    static func n(_ value: Double) -> String { fixed(value, 3, 1e3) }

    static func n6(_ value: Double) -> String { fixed(value, 6, 1e6) }

    private static func fixed(_ value: Double, _ places: Int, _ power: Double) -> String {
        guard value.isFinite else { return "0" }
        let scaled = (netClamp(value, -1e9, 1e9) * power).rounded(.toNearestOrEven)
        let units = Int64(scaled)
        if units == 0 { return "0" }
        let magnitude = units.magnitude
        let whole = magnitude / UInt64(power)
        var fraction = magnitude % UInt64(power)
        var text = units < 0 ? "-" + String(whole) : String(whole)
        if fraction != 0 {
            var digits = places
            while fraction % 10 == 0 {
                fraction /= 10
                digits -= 1
            }
            let part = String(fraction)
            text += "." + String(repeating: "0", count: digits - part.count) + part
        }
        return text
    }

    // MARK: - text

    /// The text of 8-bit characters in the code page of a font's character set (Windows-1252 for none or an unknown one).
    func decodeText(_ bytes: MetafileBytes, charset: Int) -> [UInt16] {
        let page = Charsets.codePage(charset)
        let codePage = page != 0 ? page : 1252
        let decoder: CodePageDecoder
        if let known = decoders[codePage] {
            decoder = known
        } else {
            decoder = CodePageDecoder.make(codePage) ?? .windows1252
            decoders[codePage] = decoder
        }
        return decoder.decode(bytes.bytes)
    }

    typealias Box = (left: Double, top: Double, right: Double, bottom: Double)

    /// ExtTextOut and TextOut at a reference point in logical units. `advances` are the cell widths (the text is
    /// stretched to their sum), `rises` the vertical offsets of ETO_PDY; `opaque` is filled with the background first,
    /// `clip` clips the text.
    func text(
        _ x: Double, _ y: Double, _ text: [UInt16], _ advances: [Double]?, _ rises: [Double]? = nil,
        opaque: Box? = nil, clip: Box? = nil
    ) throws {
        let state = self.state
        let saved = state.clip
        if let bounds = clip { intersectClip(bounds.left, bounds.top, bounds.right, bounds.bottom) }
        if let box = opaque {
            let area = rectanglePath(box.left, box.top, box.right, box.bottom)
            emit("<path d=\"\(area)\" fill=\"\(color(state.backColor))\"/>")
        }
        let (clean, kept) = self.clean(text, state.font)
        if !clean.isEmpty { try drawText(x, y, clean, kept, text.count, advances, rises) }
        state.clip = saved
    }

    private func drawText(
        _ x: Double, _ y: Double, _ text: [UInt16], _ kept: [Int], _ count: Int, _ advances: [Double]?, _ rises: [Double]?
    ) throws {
        let state = self.state
        let font = state.font
        var advances = advances
        if let given = advances, given.count < count { advances = nil }
        var (x, y) = (x, y)

        let transform = self.transform
        // shortcut: a positive height is the cell height, taken as 1.15 em, and the ascent and descent as 0.9 and 0.2 em (Arial); fine until a font's own metrics are wanted.
        let em = font.height < 0 ? -font.height : font.height > 0 ? font.height / 1.15 : 12 * devicePixel / netMax(1e-9, scale)
        let width = advances.map { $0.prefix(count).reduce(0, +) }
        if state.textAlign & 1 != 0 {
            // TA_UPDATECP: the text starts at the current position and moves it on (by half an em a character when the widths are not given).
            (x, y) = (state.x, state.y)
            state.x += width ?? 0.5 * em * Double(text.count)
        }

        let baseline: Double
        switch state.textAlign & 24 {
        case 24: baseline = 0
        case 8: baseline = -0.2 * em
        default: baseline = 0.9 * em
        }
        let anchor: String
        switch state.textAlign & 6 {
        case 6: anchor = "middle"
        case 2: anchor = "end"
        default: anchor = "start"
        }

        // The glyphs stand upright on the page whatever the mapping mirrors; the escapement turns them counterclockwise.
        var linear = transform
        (linear.e, linear.f) = (0, 0)
        if linear.determinant < 0 { (linear.c, linear.d) = (-linear.c, -linear.d) }
        let angle = Double(font.escapement) / 10.0 * Double.pi / 180
        let rotation = Affine(a: cos(angle), b: -sin(angle), c: sin(angle), d: cos(angle), e: 0, f: 0)
        let (originX, originY) = transform.apply(x, y)
        track(originX, originY)
        var matrix = linear.after(rotation)
        (matrix.e, matrix.f) = (originX, originY)
        let matrixText = "matrix(\(Self.n6(matrix.a)) \(Self.n6(matrix.b)) \(Self.n6(matrix.c)) \(Self.n6(matrix.d)) \(Self.n(matrix.e)) \(Self.n(matrix.f)))"
        let color = self.color(state.textColor)
        func start(_ length: Double) -> Double {
            switch anchor {
            case "middle": return -length / 2
            case "end": return -length
            default: return 0
            }
        }
        let left = start(width ?? 0)

        // Widths that jump (backwards, or far beyond a glyph) and vertical offsets place each character on its own.
        if let advances, (rises?.contains { $0 != 0 } ?? false) || advances.prefix(count).contains(where: { $0 < 0 || $0 > 3 * em }) {
            // Running sums: the widths before each kept character.
            var offset = 0.0, rise = 0.0
            var summed = 0
            var index = 0
            while index < kept.count {
                let source = kept[index]
                while summed < source && summed < advances.count {
                    offset += advances[summed]
                    rise += rises.map { summed < $0.count ? $0[summed] : 0 } ?? 0
                    summed += 1
                }
                let length = index + 1 < kept.count && kept[index + 1] == source + 1 && UTF16.isLeadSurrogate(text[index]) ? 2 : 1
                emit(Self.textElement(Array(text[index..<(index + length)]), left + offset, baseline - rise, "start", nil, matrixText, font, em, color))
                try checkSize()
                index += length
            }
        } else {
            emit(Self.textElement(text, 0, baseline, anchor, (width ?? 0) > 0 ? width : nil, matrixText, font, em, color))
        }

        if font.underline || font.strikeOut {
            // shortcut: without character widths the line is half an em a character long; measuring the font would make it exact.
            let lineWidth = width.flatMap { $0 > 0 ? $0 : nil } ?? 0.5 * em * Double(text.count)
            let lineLeft = start(lineWidth)
            for offset in [font.underline ? 0.1 : Double.nan, font.strikeOut ? -0.3 : Double.nan] where !offset.isNaN {
                emit("<rect x=\"\(Self.n6(lineLeft))\" y=\"\(Self.n6(baseline + offset * em))\" width=\"\(Self.n6(lineWidth))\" height=\"\(Self.n6(0.06 * em))\" transform=\"\(matrixText)\" fill=\"\(color)\"/>")
            }
        }
    }

    private static func textElement(
        _ text: [UInt16], _ x: Double, _ y: Double, _ anchor: String, _ length: Double?, _ matrix: String,
        _ font: MetafileFont, _ em: Double, _ color: String
    ) -> String {
        var element = "<text x=\"" + n6(x) + "\" y=\"" + n6(y) + "\" transform=\"" + matrix + "\" font-family=\""
            + escape(Array((font.face.isEmpty ? "Arial" : font.face).utf16)) + "\" font-size=\"" + n6(em) + "\""
        if font.weight >= 600 { element += " font-weight=\"bold\"" }
        if font.italic { element += " font-style=\"italic\"" }
        if anchor != "start" { element += " text-anchor=\"" + anchor + "\"" }
        if let length { element += " textLength=\"" + n6(length) + "\" lengthAdjust=\"spacing\"" }
        return element + " fill=\"" + color + "\" xml:space=\"preserve\">" + escape(text) + "</text>"
    }

    private static let symbolUpper = Array("ΑΒΧΔΕΦΓΗΙϑΚΛΜΝΟΠΘΡΣΤΥςΩΞΨΖ".utf16)
    private static let symbolLower = Array("αβχδεφγηιϕκλμνοπθρστυϖωξψζ".utf16)
    private static let symbolOperators: [UInt16: Character] = [
        0xA3: "≤", 0xA5: "∞", 0xAC: "←", 0xAE: "→", 0xB1: "±", 0xB3: "≥", 0xB4: "×", 0xB6: "∂", 0xB9: "≠", 0xBB: "≈",
        0xD6: "√", 0xD7: "⋅", 0xE5: "∑", 0xF2: "∫", 0xB8: "÷", 0xCE: "∈", 0xC6: "∅", 0xA2: "′",
    ]

    /// Text cut at a NUL, without control characters, and the index in the original text of each character kept;
    /// the Symbol font's letters as the Greek ones they show.
    private func clean(_ text: [UInt16], _ font: MetafileFont) -> (text: [UInt16], kept: [Int]) {
        let symbol = Self.isSymbol(font.face)
        if font.charset == 2 && !symbol {
            report("text in a symbol font is drawn with a substitute font")
        }
        var result: [UInt16] = []
        var kept: [Int] = []
        result.reserveCapacity(text.count)
        kept.reserveCapacity(text.count)
        for (index, raw) in text.enumerated() {
            if raw == 0 { break }
            var character = symbol && raw >= 0xF020 && raw <= 0xF0FF ? raw - 0xF000 : raw
            if character < 0x20 { continue }
            if symbol {
                // shortcut: only the Greek letters and the common operators of the Symbol font are mapped; the rest keeps its code.
                switch character {
                case 0x41...0x5A: character = Self.symbolUpper[Int(character - 0x41)]
                case 0x61...0x7A: character = Self.symbolLower[Int(character - 0x61)]
                default:
                    if let mapped = Self.symbolOperators[character] { character = mapped.utf16.first! }
                }
            }
            result.append(character)
            kept.append(index)
        }
        return (result, kept)
    }

    /// `Equals("Symbol", OrdinalIgnoreCase)`.
    private static func isSymbol(_ face: String) -> Bool {
        let units = Array(face.utf16)
        let symbol = Array("symbol".utf16)
        guard units.count == symbol.count else { return false }
        return zip(units, symbol).allSatisfy { (unit: UInt16, expected: UInt16) -> Bool in
            let lower: UInt16 = unit >= 0x41 && unit <= 0x5A ? unit + 0x20 : unit
            return lower == expected
        }
    }

    /// XML text: markup escaped, characters XML does not allow (lone surrogates) as U+FFFD.
    static func escape(_ text: [UInt16]) -> String {
        var result: [UInt16] = []
        result.reserveCapacity(text.count)
        var index = 0
        while index < text.count {
            let character = text[index]
            defer { index += 1 }
            if UTF16.isLeadSurrogate(character) && index + 1 < text.count && UTF16.isTrailSurrogate(text[index + 1]) {
                result.append(character)
                result.append(text[index + 1])
                index += 1
                continue
            }
            switch character {
            case 0x26: result += Array("&amp;".utf16)
            case 0x3C: result += Array("&lt;".utf16)
            case 0x3E: result += Array("&gt;".utf16)
            case 0x22: result += Array("&quot;".utf16)
            default:
                if (character >= 0xD800 && character <= 0xDFFF) || character == 0xFFFE || character == 0xFFFF
                    || (character < 0x20 && character != 0x09 && character != 0x0A && character != 0x0D) {
                    result.append(0xFFFD)
                } else {
                    result.append(character)
                }
            }
        }
        return String(decoding: result, as: UTF16.self)
    }

    // MARK: - pictures

    /// The raster operations a bitmap is drawn with: copy, or AND and OR, which a clear colour stands in for.
    enum ColorKey { case none, white, black }

    /// The colour key of a raster operation with a source, nil for one that is not translated.
    static func bitmapKey(_ operation: UInt32) -> ColorKey? {
        switch operation {
        case 0xCC0020: return ColorKey.none
        case 0x8800C6: return .white
        case 0xEE0086: return .black
        default: return nil
        }
    }

    /// A device-independent bitmap (its BITMAPINFO and bits) drawn into a logical rectangle; `source` is the part of
    /// the bitmap (left, top from the top row, width, height), `alpha` keeps the alpha of a 32-bit bitmap
    /// (AlphaBlend, premultiplied).
    func picture(
        _ info: MetafileBytes, _ bits: MetafileBytes, _ source: (x: Int, y: Int, width: Int, height: Int)?,
        _ x: Double, _ y: Double, _ width: Double, _ height: Double,
        alpha: Bool = false, opacity: Double = 1, key: ColorKey = .none
    ) throws {
        if info.count < 12 {
            report("a bitmap without a header is left out")
            return
        }
        let headerSize = try info.i32(0)
        let core = headerSize == 12
        let bitmapWidth = core ? Int(try info.u16(4)) : try info.i32(4)
        let bitmapHeight = core ? try info.i16(6) : try info.i32(8)
        let compression = core || info.count < 20 ? 0 : try info.i32(16)
        let mime: String
        let picture: [UInt8]
        if compression == 4 || compression == 5 {
            // BI_JPEG and BI_PNG: the bits are the file.
            mime = compression == 4 ? "image/jpeg" : "image/png"
            picture = bits.bytes
        } else {
            guard let raster = decode(info, bits, bitmapWidth, bitmapHeight) else { return }
            var pixelsData = raster.pixels
            var hasAlpha = raster.hasAlpha
            let bitCount = core ? 0 : Int(try info.u16(14))
            if alpha && bitCount == 32 && compression == 0 {
                hasAlpha = Self.unpremultiply(&pixelsData, bits, raster.width, raster.height, bitmapHeight > 0)
            }

            var (left, top, cropWidth, cropHeight) = (0, 0, raster.width, raster.height)
            if let part = source, part.x != 0 || part.y != 0 || part.width != raster.width || part.height != raster.height {
                left = Swift.min(Swift.max(part.x, 0), raster.width)
                top = Swift.min(Swift.max(part.y, 0), raster.height)
                cropWidth = Swift.min(Swift.max(try Self.abs32(part.width), 0), raster.width - left)
                cropHeight = Swift.min(Swift.max(try Self.abs32(part.height), 0), raster.height - top)
                if cropWidth == 0 || cropHeight == 0 { return }
                var cropped = [UInt8](repeating: 0, count: cropWidth * cropHeight * 4)
                for row in 0..<cropHeight {
                    let from = ((top + row) * raster.width + left) * 4
                    cropped.replaceSubrange((row * cropWidth * 4)..<((row + 1) * cropWidth * 4), with: pixelsData[from..<(from + cropWidth * 4)])
                }
                pixelsData = cropped
            }

            if key != .none {
                // SRCAND leaves the page where the bitmap is white, SRCPAINT where it is black: those pixels become clear.
                let clear: UInt8 = key == .white ? 255 : 0
                for pixel in stride(from: 0, to: pixelsData.count, by: 4)
                where pixelsData[pixel] == clear && pixelsData[pixel + 1] == clear && pixelsData[pixel + 2] == clear {
                    pixelsData[pixel + 3] = 0
                    hasAlpha = true
                }
            }

            mime = "image/png"
            picture = try PngEncoder.encode(width: cropWidth, height: cropHeight, rgba: pixelsData, alpha: hasAlpha)
        }

        let place = transform.after(Affine(a: width, b: 0, c: 0, d: height, e: x, f: y))
        track(place.e, place.f)
        track(place.e + place.a + place.c, place.f + place.b + place.d)
        // The SVG converter places an image through its group's transformation.
        var element = "<g transform=\"matrix(" + Self.n6(place.a) + " " + Self.n6(place.b) + " " + Self.n6(place.c) + " "
            + Self.n6(place.d) + " " + Self.n(place.e) + " " + Self.n(place.f)
            + ")\"><image x=\"0\" y=\"0\" width=\"1\" height=\"1\" preserveAspectRatio=\"none\""
        if opacity < 1 { element += " opacity=\"" + Self.n6(netMax(0, opacity)) + "\"" }
        element += " href=\"data:" + mime + ";base64," + Data(picture).base64EncodedString() + "\"/></g>"
        emit(element)
    }

    /// `Math.Abs` of a 32-bit value: .NET throws an `OverflowException` (damage) for the smallest one.
    static func abs32(_ value: Int) throws -> Int {
        if value == Int(Int32.min) { throw MetafileDamage() }
        return abs(value)
    }

    /// A DIB decoded within the picture's pixel budget; nil (reported) when it cannot be.
    private func decode(_ info: MetafileBytes, _ bits: MetafileBytes, _ bitmapWidth: Int, _ bitmapHeight: Int) -> ImageConversion.Raster? {
        let count = abs(bitmapWidth * bitmapHeight)
        if count > 0 { pixels += count }
        if count <= 0 || pixels > ResourceLimits.default.maxImagePixels {
            report("bitmaps beyond the pixel limit are left out")
            return nil
        }
        let length = 14 + info.count + bits.count
        var file = [UInt8](repeating: 0, count: 14)
        file[0] = 0x42
        file[1] = 0x4D
        for (index, value) in [UInt32(truncatingIfNeeded: length), 0, UInt32(14 + info.count)].enumerated() {
            for byte in 0..<4 { file[2 + index * 4 + byte] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(byte))) }
        }
        file.reserveCapacity(length)
        file += info.base[info.start..<(info.start + info.count)]
        file += bits.base[bits.start..<(bits.start + bits.count)]
        do {
            return try ImageConversion.decode(file, media: media)
        } catch {
            report("a damaged bitmap is left out")
            return nil
        }
    }

    /// PatBlt and a blit without a bitmap: the brush, black or white over a logical rectangle.
    func fill(_ operation: UInt32, _ x: Double, _ y: Double, _ width: Double, _ height: Double) {
        let area = rectanglePath(x, y, x + width, y + height)
        switch operation {
        case 0xF00021: fillArea(area, state.brush)
        case 0x000042: fillArea(area, MetafileBrush(style: 0, color: 0, hatch: 0))
        case 0xFF0062: fillArea(area, .white)
        case 0xAA0029: break
        default: report("raster operations other than copy are left out")
        }
    }

    /// A pattern brush as the average colour of its bitmap (reported when the pattern is not one colour).
    func patternBrush(_ info: MetafileBytes, _ bits: MetafileBytes) throws -> MetafileBrush {
        if info.count < 12 { return MetafileBrush(style: 3, color: 0, hatch: 0) }
        let core = try info.i32(0) == 12
        let width = core ? Int(try info.u16(4)) : try info.i32(4)
        let height = core ? try info.i16(6) : try info.i32(8)
        guard let raster = decode(info, bits, width, height) else { return MetafileBrush(style: 3, color: 0, hatch: 0) }
        var red = 0, green = 0, blue = 0
        let pixels = raster.pixels
        let count = pixels.count / 4
        for pixel in stride(from: 0, to: pixels.count, by: 4) {
            red += Int(pixels[pixel])
            green += Int(pixels[pixel + 1])
            blue += Int(pixels[pixel + 2])
        }
        var uniform = true
        var pixel = 4
        while pixel < pixels.count && uniform {
            uniform = pixels[pixel] == pixels[0] && pixels[pixel + 1] == pixels[1] && pixels[pixel + 2] == pixels[2]
            pixel += 4
        }
        if !uniform { report("pattern brushes are drawn in the average colour of their pattern") }
        return MetafileBrush(style: 0, color: UInt32(red / count) | UInt32(green / count) << 8 | UInt32(blue / count) << 16, hatch: 0)
    }

    /// The alpha of premultiplied 32-bit rows (BGRA, bottom-up unless the height is negative) into RGBA pixels from the top.
    private static func unpremultiply(_ pixels: inout [UInt8], _ bits: MetafileBytes, _ width: Int, _ height: Int, _ bottomUp: Bool) -> Bool {
        let stride = width * 4
        var any = false
        for row in 0..<height {
            let source = (bottomUp ? height - 1 - row : row) * stride
            if source + stride > bits.count { break }
            for column in 0..<width {
                let a = Int(bits.base[bits.start + source + column * 4 + 3])
                let target = (row * width + column) * 4
                if a > 0 && a < 255 {
                    for channel in 0..<3 { pixels[target + channel] = UInt8(Swift.min(255, Int(pixels[target + channel]) * 255 / a)) }
                }
                pixels[target + 3] = UInt8(a)
                any = any || a != 255
            }
        }
        return any
    }
}
