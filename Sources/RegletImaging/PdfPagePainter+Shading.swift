import Foundation
import RegletCore
import RegletPdf

/// Shadings and patterns (ADR-0053 phase 7c, second step), port of the .NET `PdfPagePainter.Shading`: the sh operator
/// and shading patterns of all seven types, tiling patterns (coloured and uncoloured), for fills, strokes, text and
/// stencil masks. As poppler's Splash does, an axial, radial or function-based shading takes its colour at each pixel's
/// corner mapped back into shading space; meshes are filled triangle by triangle, every pixel each touches (patches cut
/// into triangles first); tiling patterns are laid out as poppler lays them out (see `PdfPagePainter+Tiling`).
extension PdfPagePainter {
    static let maxPatternDepth = 3

    /// The bytes of pattern tiles and shading buffers one page keeps for reuse.
    static let maxPatternCacheBytes: Int64 = 64 * 1024 * 1024

    /// The colours a univariate shading samples along its axis, interpolated between.
    static let shadingSamples = 1024
    /// The most vertices in a row of a lattice mesh: two rows are kept, and no page has that many pixels a side.
    static let maxLatticeRow = 65_536

    /// A colour for each pixel, and how much of it there is (0 where the source has none).
    class PixelSource {
        var bytes: Int64 = 0

        func get(_ x: Int, _ y: Int) -> (alpha: Int, r: Int, g: Int, b: Int) { (0, 0, 0, 0) }
    }

    static func sameMatrix(_ m: Affine, _ n: Affine) -> Bool { m.a == n.a && m.b == n.b && m.c == n.c && m.d == n.d && m.e == n.e && m.f == n.f }

    static func sameColor(_ a: Color?, _ b: Color?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return a.r == b.r && a.g == b.g && a.b == b.b
        default: return false
        }
    }

    static func inverse(_ m: Affine) -> Affine? {
        let determinant = m.a * m.d - m.b * m.c
        guard determinant.isFinite, abs(determinant) >= 1e-12 else { return nil }
        let (a, b, c, d) = (m.d / determinant, -m.b / determinant, -m.c / determinant, m.a / determinant)
        return Affine(a: a, b: b, c: c, d: d, e: -(a * m.e + c * m.f), f: -(b * m.e + d * m.f))
    }

    static func byteColor(_ color: Color) -> (Int, Int, Int) {
        (Int(channel(color.r) + 0.5), Int(channel(color.g) + 0.5), Int(channel(color.b) + 0.5))
    }

    /// Whether a cached source still covers the visible pixels (a mesh's buffer is cut to the clip it was made under).
    func covers(_ source: PixelSource) -> Bool {
        guard let buffer = source as? BufferShaded else { return true }
        let (x0, y0, x1, y1) = state.clipBox ?? (0, 0, Double(width), Double(height))
        return buffer.covers(clampToInt(x0.rounded(.down), 0, width), clampToInt(y0.rounded(.down), 0, height),
                             clampToInt(x1.rounded(.up), 0, width), clampToInt(y1.rounded(.up), 0, height))
    }

    func keep(_ key: PdfDictionary, _ matrix: Affine, _ color: Color?, _ source: PixelSource) {
        guard root.patternCacheBytes + source.bytes <= Self.maxPatternCacheBytes else { return }
        root.patternCacheBytes += source.bytes
        patternCache[ObjectIdentifier(key)] = (key, matrix, color, source)
    }

    func cached(_ key: PdfDictionary, _ matrix: Affine, _ color: Color?) -> PixelSource? {
        guard let entry = patternCache[ObjectIdentifier(key)], Self.sameMatrix(entry.matrix, matrix), Self.sameColor(entry.color, color),
              covers(entry.source) else { return nil }
        return entry.source
    }

    /// sh: the shading over the whole clip (and its box, if it has one).
    func drawShading(_ value: PdfValue?) throws {
        guard Self.invertible(state.ctm), state.fillAlpha > 0 else { return }

        // A shading drawn again through the same matrix reuses its colours.
        let key = try file.getStream(value)?.dictionary ?? file.dictionary(value)
        let source: PixelSource
        if let key, let known = cached(key, state.ctm, nil) {
            source = known
        } else if let made = try shadingSource(value, state.ctm) {
            source = made
            if let key { keep(key, state.ctm, nil, made) }
        } else {
            return
        }

        var (x0, y0, x1, y1) = state.clipBox ?? (0, 0, Double(width), Double(height))
        (x0, y0, x1, y1) = (max(x0, 0), max(y0, 0), min(x1, Double(width)), min(y1, Double(height)))
        guard x0 < x1, y0 < y1 else { return }
        raster.clear()
        raster.addPolygon([(x0, y0), (x1, y0), (x1, y1), (x0, y1)])
        paint(evenOdd: false, (0, 0, 0), state.fillAlpha, source)
    }

    /// scn with a pattern name: the pattern and, for an uncoloured one, the colour in the underlying space.
    func setPattern(fill: Bool, _ space: ColorSpace, _ pattern: PdfValue?, _ components: [Double]) {
        var color: Color?
        if let underlying = space.base, components.count >= underlying.components { color = toRgb(underlying, components) }
        if fill {
            (state.fillSpace, state.fillColor, state.fillPattern, state.fillPatternColor) = (space, nil, pattern, color)
        } else {
            (state.strokeSpace, state.strokeColor, state.strokePattern, state.strokePatternColor) = (space, nil, pattern, color)
        }
    }

    /// The fill's or stroke's pattern as a colour source over the device box `area` (the clip's box with the shape's) and
    /// the pixels of `pixels` (the area if not given), or nil (with a warning) when it cannot be drawn.
    func patternSource(fill: Bool, _ area: Box, _ pixels: Box? = nil) throws -> PixelSource? {
        let (value, color) = fill ? (state.fillPattern, state.fillPatternColor) : (state.strokePattern, state.strokePatternColor)
        let stream = try file.getStream(value)
        guard let dictionary = try stream?.dictionary ?? file.dictionary(value) else {
            warn("PDF raster: a pattern that cannot be read is left out.")
            return nil
        }

        let matrix = state.patternBase.after(try self.matrix(dictionary["Matrix"]) ?? .identity)
        guard Self.invertible(matrix) else { return nil }

        // An uncoloured pattern in a None separation paints nothing.
        if (fill ? state.fillSpace : state.strokeSpace).base?.nonMarking == true { return nil }

        // A tiling pattern is drawn for the area each time (poppler lays its tiles out from the clip's box).
        let type = try file.integer(dictionary["PatternType"])
        if type == 1 {
            guard let stream, let device = Self.popplerPattern(try self.matrix(dictionary["Matrix"]) ?? .identity, state.patternBase, state.ctm) else { return nil }
            return try tileSource(stream, device.pattern, device.inverse, color, area, pixels ?? area, cellState(fill: fill))
        }

        if let known = cached(dictionary, matrix, color) { return known }
        let source = type == 2 ? try withBackground(dictionary["Shading"], try shadingSource(dictionary["Shading"], matrix)) : nil

        guard let source else { return nil }
        keep(dictionary, matrix, color, source)
        return source
    }

    /// The state a tiling pattern's cell starts in when drawn as a form: poppler's Gfx draws it in the filling state, its
    /// colours black, the line width 0 for a fill.
    private func cellState(fill: Bool) -> () -> GraphicsState {
        let (width, cap, join, miter, dashes, phase) = (fill ? 0 : state.lineWidth, state.cap, state.join, state.miterLimit, state.dashes, state.dashPhase)
        return {
            var start = GraphicsState()
            (start.lineWidth, start.cap, start.join, start.miterLimit, start.dashes, start.dashPhase) = (width, cap, join, miter, dashes, phase)
            return start
        }
    }

    private func shadingSpace(_ shading: PdfDictionary) throws -> ColorSpace? {
        guard let value = shading["ColorSpace"] else { return nil }
        if case let .name(name) = try file.resolve(value) { return try space(name, nil) }
        return try space(value, nil, depth: 0)
    }

    /// A shading pattern's shading with its /Background where the shading paints nothing, as poppler fills it.
    private func withBackground(_ value: PdfValue?, _ source: PixelSource?) throws -> PixelSource? {
        guard let source, let shading = try file.getStream(value)?.dictionary ?? file.dictionary(value),
              let background = try file.array(shading["Background"]) else { return source }
        guard let space = try shadingSpace(shading), !space.nonMarking,
              let values = try numbers(.array(background), space.kind == "Indexed" ? 1 : space.components) else { return source }
        let backed = Backed(source, Self.byteColor(toRgb(space, values)))
        backed.bytes = source.bytes
        return backed
    }

    final class Backed: PixelSource {
        let inner: PixelSource
        let background: (Int, Int, Int)

        init(_ inner: PixelSource, _ background: (Int, Int, Int)) {
            self.inner = inner
            self.background = background
        }

        override func get(_ x: Int, _ y: Int) -> (alpha: Int, r: Int, g: Int, b: Int) {
            let value = inner.get(x, y)
            if value.alpha > 0 { return value }
            return (255, background.0, background.1, background.2)
        }
    }

    /// A shading through `matrix` (shading space to device), or nil with a warning.
    func shadingSource(_ value: PdfValue?, _ matrix: Affine) throws -> PixelSource? {
        let stream = try file.getStream(value)
        let shading = try stream?.dictionary ?? file.dictionary(value)
        let type = shading == nil ? 0 : Int(min(max(try file.integer(shading!["ShadingType"]) ?? 0, 0), 8))
        guard let shading, (1...7).contains(type), type < 4 || stream != nil, let inverse = Self.inverse(matrix) else {
            warn("PDF raster: a shading that cannot be read is left out.")
            return nil
        }

        let space = try shadingSpace(shading)
        let function = shading["Function"].flatMap { PdfFunction.readAny(file, $0, spend: { [unowned self] in self.spend($0) }, cache: root.functionCache) }
        guard let space, space.kind != "Pattern", !(space.kind == "Indexed" && function != nil), shading["Function"] == nil || function != nil,
              function == nil || (type != 1 && function!.inputs == 1) || (type == 1 && function!.inputs == 2) else {
            warn("PDF raster: a shading that cannot be read is left out.")
            return nil
        }

        // A shading in a None separation paints nothing.
        if space.nonMarking { return nil }

        let box = try numbers(shading["BBox"], 4)
        let converter = ShadingColor(self, space, function)
        let source: Shaded?
        switch type {
        case 1: source = try functionShading(shading, converter)
        case 2, 3: source = try univariate(shading, type, converter)
        default: source = try meshShading(stream!, type, space, function, matrix, converter)
        }

        guard let source else {
            warn("PDF raster: a shading that cannot be read is left out.")
            return nil
        }

        source.inverse = inverse
        if let box { source.box = (min(box[0], box[2]), min(box[1], box[3]), max(box[0], box[2]), max(box[1], box[3])) }
        return source
    }

    /// A shading's colours: its components (or its function's outputs) to RGB bytes as poppler quantizes them.
    final class ShadingColor {
        unowned let painter: PdfPagePainter
        let space: ColorSpace
        let function: PdfFunction?
        var components: [Double]
        var warned = false

        init(_ painter: PdfPagePainter, _ space: ColorSpace, _ function: PdfFunction?) {
            self.painter = painter
            self.space = space
            self.function = function
            components = [Double](repeating: 0, count: max(space.components, function?.outputs ?? 0))
        }

        var inputs: Int { function?.inputs ?? space.components }

        func convert(_ values: [Double]) -> (Int, Int, Int) {
            if let function {
                function.evaluate(values, &components)
            } else {
                for index in 0..<min(values.count, components.count) { components[index] = values[index] }
            }
            let color = painter.toRgb(space, components, warn: !warned)
            warned = true
            return PdfPagePainter.byteColor(color)
        }
    }

    /// A shading's colour at a point of shading space, within its box.
    class Shaded: PixelSource {
        var inverse = Affine.identity
        var box: Box?

        override func get(_ x: Int, _ y: Int) -> (alpha: Int, r: Int, g: Int, b: Int) {
            let (u, v) = inverse.apply(Double(x), Double(y))
            if let box, u < box.x0 || u > box.x1 || v < box.y0 || v > box.y1 { return (0, 0, 0, 0) }
            return at(u, v)
        }

        func at(_ u: Double, _ v: Double) -> (alpha: Int, r: Int, g: Int, b: Int) { (0, 0, 0, 0) }
    }

    /// Type 1: a function of the point over its domain.
    private func functionShading(_ shading: PdfDictionary, _ converter: ShadingColor) throws -> Shaded? {
        let domain = try numbers(shading["Domain"], 4) ?? [0, 1, 0, 1]
        let inner = try matrix(shading["Matrix"]) ?? .identity
        guard converter.inputs == 2, let toDomain = Self.inverse(inner) else { return nil }
        return FunctionShaded(converter, toDomain, domain)
    }

    final class FunctionShaded: Shaded {
        let converter: ShadingColor
        let toDomain: Affine
        let domain: [Double]

        init(_ converter: ShadingColor, _ toDomain: Affine, _ domain: [Double]) {
            self.converter = converter
            self.toDomain = toDomain
            self.domain = domain
        }

        override func at(_ u: Double, _ v: Double) -> (alpha: Int, r: Int, g: Int, b: Int) {
            // The shading's own matrix maps its domain into shading space; the point goes back through it.
            let (s, t) = toDomain.apply(u, v)
            if s < domain[0] || s > domain[1] || t < domain[2] || t > domain[3] { return (0, 0, 0, 0) }
            let (r, g, b) = converter.convert([s, t])
            return (255, r, g, b)
        }
    }

    /// Types 2 and 3: colours along an axis or between two circles, sampled at `shadingSamples` places.
    private func univariate(_ shading: PdfDictionary, _ type: Int, _ converter: ShadingColor) throws -> Shaded? {
        let coords = try numbers(shading["Coords"], type == 2 ? 4 : 6)
        let domain = try numbers(shading["Domain"], 2) ?? [0, 1]
        var extend = (false, false)
        if let flags = try file.array(shading["Extend"]), flags.count == 2 {
            func isTrue(_ value: PdfValue) -> Bool { if case .boolean(true) = value { return true } else { return false } }
            extend = (isTrue(flags[0]), isTrue(flags[1]))
        }
        guard let coords, converter.inputs == 1, type != 3 || (coords[2] >= 0 && coords[5] >= 0) else { return nil }

        var samples: [(Int, Int, Int)] = []
        for index in 0..<Self.shadingSamples {
            samples.append(converter.convert([domain[0] + Double(index) * (domain[1] - domain[0]) / Double(Self.shadingSamples - 1)]))
        }

        spend(Int64(Self.shadingSamples))
        return type == 2 ? Axial(coords, extend, samples) : Radial(coords, extend, samples)
    }

    class UnivariateShaded: Shaded {
        let samples: [(Int, Int, Int)]
        let coords: [Double]
        let extend: (before: Bool, after: Bool)

        init(_ coords: [Double], _ extend: (Bool, Bool), _ samples: [(Int, Int, Int)]) {
            self.coords = coords
            self.extend = extend
            self.samples = samples
        }

        /// The colour at s (0 to 1 along the shading), the samples interpolated.
        func color(_ s: Double) -> (alpha: Int, r: Int, g: Int, b: Int) {
            let position = min(max(s, 0), 1) * Double(samples.count - 1)
            let low = Int(position)
            let high = min(low + 1, samples.count - 1)
            let fraction = position - Double(low)
            let (a, b) = (samples[low], samples[high])
            return (255, Int(Double(a.0) + Double(b.0 - a.0) * fraction + 0.5), Int(Double(a.1) + Double(b.1 - a.1) * fraction + 0.5),
                    Int(Double(a.2) + Double(b.2 - a.2) * fraction + 0.5))
        }
    }

    final class Axial: UnivariateShaded {
        override func at(_ u: Double, _ v: Double) -> (alpha: Int, r: Int, g: Int, b: Int) {
            let c = coords
            let length = (c[2] - c[0]) * (c[2] - c[0]) + (c[3] - c[1]) * (c[3] - c[1])
            let s = length == 0 ? 0 : ((u - c[0]) * (c[2] - c[0]) + (v - c[1]) * (c[3] - c[1])) / length
            if (s < 0 && !extend.before) || (s > 1 && !extend.after) || !s.isFinite { return (0, 0, 0, 0) }
            return color(s)
        }
    }

    /// The largest s whose circle passes through the point and has no negative radius (ISO 32000-1, 8.7.4.5.4).
    final class Radial: UnivariateShaded {
        override func at(_ u: Double, _ v: Double) -> (alpha: Int, r: Int, g: Int, b: Int) {
            let c = coords
            let (dx, dy, dr) = (c[3] - c[0], c[4] - c[1], c[5] - c[2])
            let (px, py) = (u - c[0], v - c[1])
            let a = dx * dx + dy * dy - dr * dr
            let b = px * dx + py * dy + c[2] * dr
            let k = px * px + py * py - c[2] * c[2]
            var first: Double, second: Double
            if abs(a) < 1e-12 {
                if b == 0 { return (0, 0, 0, 0) }
                first = k / (2 * b)
                second = first
            } else {
                let discriminant = b * b - a * k
                if discriminant < 0 { return (0, 0, 0, 0) }
                let root = discriminant.squareRoot()
                (first, second) = ((b + root) / a, (b - root) / a)
                if first < second { (first, second) = (second, first) }
            }

            func usable(_ s: Double) -> Bool {
                s.isFinite && c[2] + s * dr >= 0 && ((s >= 0 && s <= 1) || (s > 1 && extend.after) || (s < 0 && extend.before))
            }
            return usable(first) ? color(first) : usable(second) ? color(second) : (0, 0, 0, 0)
        }
    }

    /// A mesh's triangles filled into a buffer over the visible pixels.
    final class BufferShaded: Shaded {
        let left: Int, top: Int, bufferWidth: Int, bufferHeight: Int
        let rgb: [UInt8]
        let set: [UInt8]

        init(_ left: Int, _ top: Int, _ width: Int, _ rgb: [UInt8], _ set: [UInt8]) {
            (self.left, self.top, self.bufferWidth, self.rgb, self.set) = (left, top, width, rgb, set)
            bufferHeight = width == 0 ? 0 : set.count / width
        }

        func covers(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Bool {
            x0 >= left && y0 >= top && x1 <= left + bufferWidth && y1 <= top + bufferHeight
        }

        override func get(_ x: Int, _ y: Int) -> (alpha: Int, r: Int, g: Int, b: Int) {
            let index = (y - top) * bufferWidth + (x - left)
            guard x >= left, x < left + bufferWidth, y >= top, index < set.count, set[index] != 0 else { return (0, 0, 0, 0) }
            if let box {
                let (u, v) = inverse.apply(Double(x) + 0.5, Double(y) + 0.5)
                if u < box.x0 || u > box.x1 || v < box.y0 || v > box.y1 { return (0, 0, 0, 0) }
            }
            return (255, Int(rgb[index * 3]), Int(rgb[index * 3 + 1]), Int(rgb[index * 3 + 2]))
        }
    }

    /// A vertex of a mesh: device position and colour values (components, or the function's input).
    struct Vertex {
        let x: Double
        let y: Double
        let values: [Double]
    }

    /// Types 4 to 7: triangles (patches cut into them), each colour interpolated across it.
    private func meshShading(_ stream: PdfStreamValue, _ type: Int, _ space: ColorSpace, _ function: PdfFunction?, _ matrix: Affine, _ converter: ShadingColor) throws -> Shaded? {
        let dictionary = stream.dictionary
        let coordinateBits = Int(clamping: try file.integer(dictionary["BitsPerCoordinate"]) ?? 0)
        let componentBits = Int(clamping: try file.integer(dictionary["BitsPerComponent"]) ?? 0)
        let flagBits = Int(clamping: try file.integer(dictionary["BitsPerFlag"]) ?? 8)
        let values = function == nil ? space.components : 1
        let decode = try numbers(dictionary["Decode"], 4 + 2 * values)
        let perRow = Int(clamping: try file.integer(dictionary["VerticesPerRow"]) ?? 0)
        guard [1, 2, 4, 8, 12, 16, 24, 32].contains(coordinateBits), [1, 2, 4, 8, 12, 16].contains(componentBits),
              type == 5 || [2, 4, 8].contains(flagBits), let decode, values >= 1, type != 5 || (perRow >= 2 && perRow <= Self.maxLatticeRow) else { return nil }

        // The visible pixels (the clip's box on the page): the mesh is drawn into them once.
        let (cx0, cy0, cx1, cy1) = state.clipBox ?? (0, 0, Double(width), Double(height))
        let left = clampToInt(cx0.rounded(.down), 0, width)
        let top = clampToInt(cy0.rounded(.down), 0, height)
        let right = clampToInt(cx1.rounded(.up), 0, width)
        let bottom = clampToInt(cy1.rounded(.up), 0, height)
        guard left < right, top < bottom else { return BufferShaded(0, 0, 0, [], []) }

        let (bufferWidth, bufferHeight) = (right - left, bottom - top)
        spend(Int64(bufferWidth) * Int64(bufferHeight))
        let data = try decoded(stream)
        let buffer = MeshBuffer(self, left, top, bufferWidth, bufferHeight, converter, function != nil ? Array(decode[4..<6]) : nil)

        // Each vertex starts on a byte: a lattice row longer than the data has no complete row to draw.
        if !(type == 5 && perRow > data.count) {
            let reader = MeshReader(data, coordinateBits, componentBits, flagBits, decode, values, matrix)
            switch type {
            case 4: freeFormTriangles(reader, buffer)
            case 5: latticeTriangles(reader, buffer, perRow)
            default: patches(reader, buffer, tensor: type == 7)
            }
        }

        let source = BufferShaded(left, top, bufferWidth, buffer.rgb, buffer.set)
        source.bytes = Int64(buffer.rgb.count + buffer.set.count)
        return source
    }

    private func freeFormTriangles(_ reader: MeshReader, _ buffer: MeshBuffer) {
        var a: Vertex?, b: Vertex?, c: Vertex?
        while !stopped && reader.hasMore {
            let flag = reader.flag()
            guard let vertex = reader.vertex() else { break }
            reader.align()
            switch flag {
            case 0:
                // A new triangle: this vertex and the next two (whose flags do not matter).
                _ = reader.flag()
                let second = reader.vertex()
                reader.align()
                _ = reader.flag()
                let third = reader.vertex()
                reader.align()
                guard let second, let third else { return }
                (a, b, c) = (vertex, second, third)
            case 1 where b != nil && c != nil:
                (a, b, c) = (b, c, vertex)
            case 2 where a != nil && c != nil:
                (b, c) = (c, vertex)
            default:
                continue
            }
            buffer.triangle(a!, b!, c!)
        }
    }

    private func latticeTriangles(_ reader: MeshReader, _ buffer: MeshBuffer, _ perRow: Int) {
        var previous: [Vertex]?
        while !stopped && reader.hasMore {
            var row: [Vertex] = []
            row.reserveCapacity(perRow)
            for _ in 0..<perRow {
                guard let vertex = reader.vertex() else { return }
                // Each vertex starts on a byte, as poppler reads them.
                row.append(vertex)
                reader.align()
            }
            if let previous {
                for index in 0..<(perRow - 1) {
                    buffer.triangle(previous[index], previous[index + 1], row[index])
                    buffer.triangle(previous[index + 1], row[index + 1], row[index])
                }
            }
            previous = row
        }
    }

    /// Coons (12 points) and tensor-product (16) patches, cut into a grid of triangles fine enough to look smooth.
    private func patches(_ reader: MeshReader, _ buffer: MeshBuffer, tensor: Bool) {
        // Points in the file's order, as p(u, v) indices: around the edge from (0, 0) up, across, down and back, then the inner four.
        let order: [(u: Int, v: Int)] = [(0, 0), (0, 1), (0, 2), (0, 3), (1, 3), (2, 3), (3, 3), (3, 2), (3, 1), (3, 0), (2, 0), (1, 0), (1, 1), (1, 2), (2, 2), (2, 1)]
        var last: [RasterPoint]?
        var lastColors: [[Double]]?
        let count = tensor ? 16 : 12
        while !stopped && reader.hasMore {
            let flag = reader.flag()
            var points = [RasterPoint](repeating: (0, 0), count: 16)
            var colors = [[Double]](repeating: [], count: 4)
            var first = 0
            if flag != 0, let last, let lastColors {
                // The new patch shares an edge of the last one (ISO 32000-1, table 85).
                let shared = flag == 1 ? [3, 4, 5, 6] : flag == 2 ? [6, 7, 8, 9] : [9, 10, 11, 0]
                for index in 0..<4 { points[index] = last[shared[index]] }
                (colors[0], colors[1]) = flag == 1 ? (lastColors[1], lastColors[2]) : flag == 2 ? (lastColors[2], lastColors[3]) : (lastColors[3], lastColors[0])
                first = 4
            }

            for index in first..<count {
                guard let point = reader.point() else { return }
                points[index] = point
            }
            for index in (first == 0 ? 0 : 2)..<4 {
                guard let color = reader.values() else { return }
                colors[index] = color
            }

            reader.align()
            var grid = [[RasterPoint]](repeating: [RasterPoint](repeating: (0, 0), count: 4), count: 4)
            for index in 0..<count { grid[order[index].u][order[index].v] = points[index] }
            if !tensor { Self.coonsInterior(&grid) }
            last = points
            lastColors = colors
            drawPatch(grid, colors, buffer)
        }
    }

    /// The inner points of a Coons patch from its boundary (ISO 32000-1, 8.7.4.5.8).
    private static func coonsInterior(_ p: inout [[RasterPoint]]) {
        func inner(_ i: Int, _ j: Int) -> RasterPoint {
            // p11 from its corner p00, the edge points beside it and the far corners, mirrored for the others.
            let (ci, cj) = (i == 1 ? 0 : 3, j == 1 ? 0 : 3)
            let (ni, nj) = (i == 1 ? 1 : 2, j == 1 ? 1 : 2)
            let (fi, fj) = (3 - ci, 3 - cj)
            func coordinate(_ c: (RasterPoint) -> Double) -> Double {
                let corner = -4 * c(p[ci][cj])
                let near = 6 * (c(p[ci][nj]) + c(p[ni][cj]))
                let far = -2 * (c(p[ci][fj]) + c(p[fi][cj]))
                let across = 3 * (c(p[fi][nj]) + c(p[ni][fj]))
                return (corner + near + far + across - c(p[fi][fj])) / 9
            }
            return (coordinate { $0.x }, coordinate { $0.y })
        }

        let (p11, p12, p22, p21) = (inner(1, 1), inner(1, 2), inner(2, 2), inner(2, 1))
        (p[1][1], p[1][2], p[2][2], p[2][1]) = (p11, p12, p22, p21)
    }

    private func drawPatch(_ p: [[RasterPoint]], _ colors: [[Double]], _ buffer: MeshBuffer) {
        // Fine enough that each cell is about two pixels across its control points' extent, at most 64 a side.
        let xs = p.flatMap { $0.map(\.x) }
        let ys = p.flatMap { $0.map(\.y) }
        let extent = max(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
        let n = extent.isFinite ? clampToInt((extent / 2).rounded(.up), 1, 64) : 1
        spend(Int64(n * n * 8))
        func bernstein(_ i: Int, _ t: Double) -> Double {
            switch i {
            case 0: return (1 - t) * (1 - t) * (1 - t)
            case 1: return 3 * t * (1 - t) * (1 - t)
            case 2: return 3 * t * t * (1 - t)
            default: return t * t * t
            }
        }

        var vertices = [[Vertex]]()
        let components = colors[0].count
        for iu in 0...n {
            var column: [Vertex] = []
            for iv in 0...n {
                let (u, v) = (Double(iu) / Double(n), Double(iv) / Double(n))
                var (x, y) = (0.0, 0.0)
                for i in 0..<4 {
                    for j in 0..<4 {
                        let weight = bernstein(i, u) * bernstein(j, v)
                        x += weight * p[i][j].x
                        y += weight * p[i][j].y
                    }
                }

                // The colour is bilinear in u and v between the corners c1 (0, 0), c2 (0, 1), c3 (1, 1), c4 (1, 0).
                var values = [Double](repeating: 0, count: components)
                for k in 0..<components {
                    let low = (1 - u) * (1 - v) * colors[0][k] + (1 - u) * v * colors[1][k]
                    values[k] = low + u * v * colors[2][k] + u * (1 - v) * colors[3][k]
                }
                column.append(Vertex(x: x, y: y, values: values))
            }
            vertices.append(column)
        }

        for iu in 0..<n where !stopped {
            for iv in 0..<n {
                buffer.triangle(vertices[iu][iv], vertices[iu + 1][iv], vertices[iu][iv + 1])
                buffer.triangle(vertices[iu + 1][iv], vertices[iu + 1][iv + 1], vertices[iu][iv + 1])
            }
        }
    }

    /// Reads a mesh's packed values: flags, coordinates (through the matrix to device) and colour values.
    final class MeshReader {
        let data: [UInt8]
        let coordinateBits: Int, componentBits: Int, flagBits: Int
        let decode: [Double]
        let valueCount: Int
        let matrix: Affine
        var bit = 0

        init(_ data: [UInt8], _ coordinateBits: Int, _ componentBits: Int, _ flagBits: Int, _ decode: [Double], _ values: Int, _ matrix: Affine) {
            (self.data, self.coordinateBits, self.componentBits, self.flagBits) = (data, coordinateBits, componentBits, flagBits)
            (self.decode, self.valueCount, self.matrix) = (decode, values, matrix)
        }

        var hasMore: Bool { bit + 8 <= data.count * 8 }

        private func bits(_ count: Int) -> UInt64? {
            guard bit + count <= data.count * 8 else {
                bit = data.count * 8
                return nil
            }
            var value: UInt64 = 0
            for _ in 0..<count {
                value = value << 1 | UInt64((data[bit >> 3] >> UInt8(7 - (bit & 7))) & 1)
                bit += 1
            }
            return value
        }

        func align() { bit = (bit + 7) / 8 * 8 }

        func flag() -> Int { Int(bits(flagBits) ?? 0) }

        private static func decoded(_ raw: UInt64, _ bits: Int, _ low: Double, _ high: Double) -> Double {
            low + Double(raw) * (high - low) / Double(bits == 32 ? UInt64(UInt32.max) : (UInt64(1) << UInt64(bits)) - 1)
        }

        func point() -> RasterPoint? {
            guard let x = bits(coordinateBits), let y = bits(coordinateBits) else { return nil }
            return matrix.apply(Self.decoded(x, coordinateBits, decode[0], decode[1]), Self.decoded(y, coordinateBits, decode[2], decode[3]))
        }

        func values() -> [Double]? {
            var result = [Double](repeating: 0, count: valueCount)
            for index in 0..<valueCount {
                guard let raw = bits(componentBits) else { return nil }
                result[index] = Self.decoded(raw, componentBits, decode[4 + 2 * index], decode[5 + 2 * index])
            }
            return result
        }

        func vertex() -> Vertex? {
            guard let point = point(), let color = values() else { return nil }
            return Vertex(x: point.x, y: point.y, values: color)
        }
    }

    /// Fills triangles into the buffer as Splash does (measured with pdftoppm): every pixel the triangle touches, from the
    /// floor of its extent to the floor of the other end, as images are placed; the values affine across the triangle,
    /// taken at the pixel's top left corner and kept within the triangle.
    final class MeshBuffer {
        unowned let painter: PdfPagePainter
        let left: Int, top: Int, width: Int, height: Int
        var rgb: [UInt8]
        var set: [UInt8]
        let converter: ShadingColor
        let functionRange: [Double]?
        let samples: [(Int, Int, Int)]?

        init(_ painter: PdfPagePainter, _ left: Int, _ top: Int, _ width: Int, _ height: Int, _ converter: ShadingColor, _ functionRange: [Double]?) {
            (self.painter, self.left, self.top, self.width, self.height) = (painter, left, top, width, height)
            rgb = [UInt8](repeating: 0, count: width * height * 3)
            set = [UInt8](repeating: 0, count: width * height)
            self.converter = converter
            self.functionRange = functionRange

            // A function of one input is sampled along its range, as for axial shadings.
            if let range = functionRange {
                samples = (0..<PdfPagePainter.shadingSamples).map { index in
                    converter.convert([range[0] + Double(index) * (range[1] - range[0]) / Double(PdfPagePainter.shadingSamples - 1)])
                }
            } else {
                samples = nil
            }
        }

        func triangle(_ a: Vertex, _ b: Vertex, _ c: Vertex) {
            let area = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)
            guard area.isFinite, abs(area) >= 1e-12 else { return }
            let (minY, maxY) = (min(a.y, min(b.y, c.y)), max(a.y, max(b.y, c.y)))
            let y0 = clampToInt(minY.rounded(.down), top, top + height)
            let y1 = clampToInt(maxY.rounded(.down) + 1, top, top + height)
            let components = a.values.count
            var values = [Double](repeating: 0, count: components)
            var y = y0
            while y < y1 {
                defer { y += 1 }

                // The triangle's extent across the row's band: every pixel it touches, from floor to floor.
                let (low, high) = (max(Double(y), minY), min(Double(y + 1), maxY))
                var (from, to) = (Double.infinity, -Double.infinity)
                PdfPagePainter.extent(a, b, low, high, &from, &to)
                PdfPagePainter.extent(b, c, low, high, &from, &to)
                PdfPagePainter.extent(c, a, low, high, &from, &to)
                guard from.isFinite else { continue }

                let corner = Double(y)
                let x0 = clampToInt(from.rounded(.down), left, left + width)
                let x1 = clampToInt(to.rounded(.down) + 1, left, left + width)
                painter.spend(2 * Int64(x1 - x0) + 4)
                for x in x0..<max(x0, x1) {
                    // Barycentric weights of the pixel's corner.
                    let (px, py) = (Double(x), corner)
                    var wb = ((px - a.x) * (c.y - a.y) - (c.x - a.x) * (py - a.y)) / area
                    var wc = ((b.x - a.x) * (py - a.y) - (px - a.x) * (b.y - a.y)) / area
                    (wb, wc) = (max(wb, 0), max(wc, 0))
                    var wa = 1 - wb - wc
                    if wa < 0 { (wb, wc, wa) = (wb / (wb + wc), wc / (wb + wc), 0) }
                    for k in 0..<components { values[k] = wa * a.values[k] + wb * b.values[k] + wc * c.values[k] }

                    let color: (Int, Int, Int)
                    if let samples, let range = functionRange {
                        let span = range[1] - range[0]
                        let position = span == 0 ? 0 : min(max((values[0] - range[0]) / span, 0), 1) * Double(PdfPagePainter.shadingSamples - 1)
                        color = samples[Int(position + 0.5)]
                    } else {
                        color = converter.convert(values)
                    }

                    let index = (y - top) * width + (x - left)
                    (rgb[index * 3], rgb[index * 3 + 1], rgb[index * 3 + 2]) = (UInt8(color.0), UInt8(color.1), UInt8(color.2))
                    set[index] = 1
                }
            }
        }
    }

    /// Widens [from, to] by where an edge runs within the band of rows from low to high.
    static func extent(_ p: Vertex, _ q: Vertex, _ low: Double, _ high: Double, _ from: inout Double, _ to: inout Double) {
        let (top, bottom) = (min(p.y, q.y), max(p.y, q.y))
        guard bottom >= low, top <= high else { return }
        if p.y == q.y {
            (from, to) = (min(from, min(p.x, q.x)), max(to, max(p.x, q.x)))
            return
        }
        for y in [max(top, low), min(bottom, high)] {
            let x = p.x + (y - p.y) * (q.x - p.x) / (q.y - p.y)
            (from, to) = (min(from, x), max(to, x))
        }
    }

    /// A tile's cell: a fresh state (or `start`) in pattern space, clipped to the pattern's box if one is given.
    func runTile(_ content: [UInt8], _ resources: PdfDictionary?, _ device: Affine, _ box: Box?, depth: Int, start: GraphicsState? = nil) throws {
        guard depth < Self.maxFormDepth else {
            warn("PDF raster: forms nested more than 16 deep are left out.")
            return
        }

        ReaderGuard.ensureStack()
        state = start ?? GraphicsState()
        (state.ctm, state.patternBase) = (device, device)
        path = RasterPath()
        if let box {
            path.rectangle(box.x0, box.y0, box.x1 - box.x0, box.y1 - box.y0)
            pendingClip = false
            try endPath()
        }
        try execute(content, resources, depth: depth)
    }
}
