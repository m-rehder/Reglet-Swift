/// Plays the GDI records of an EMF picture onto a `MetafileCanvas` (ADR-0053 phase 6).
enum EmfPlayer {
    static func play(_ bytes: [UInt8], _ warn: @escaping (String) -> Void, _ media: ReaderGuard.MediaBudget? = nil) throws -> [UInt8] {
        let data = MetafileBytes(bytes)
        let (deviceX, deviceY, mmX, mmY) = (try data.i32(72), try data.i32(76), try data.i32(80), try data.i32(84))
        let measured: Bool = deviceX > 0 && deviceY > 0 && mmX > 0 && mmY > 0
        let pixelsPerMmX: Double = measured ? Double(deviceX) / Double(mmX) : 96 / 25.4
        let pixelsPerMmY: Double = measured ? Double(deviceY) / Double(mmY) : 96 / 25.4
        let (frameLeft, frameTop, frameRight, frameBottom) = (try data.i32(24), try data.i32(28), try data.i32(32), try data.i32(36))
        let (boundsLeft, boundsTop, boundsRight, boundsBottom) = (try data.i32(8), try data.i32(12), try data.i32(16), try data.i32(20))

        // The frame (hundredths of a millimetre) is the picture; the bounds (device pixels) stand in when it is empty.
        let view: (x: Double, y: Double, width: Double, height: Double)
        if frameRight > frameLeft && frameBottom > frameTop {
            view = (Double(frameLeft) / 100.0 * pixelsPerMmX, Double(frameTop) / 100.0 * pixelsPerMmY,
                    (Double(frameRight) - Double(frameLeft)) / 100 * pixelsPerMmX, (Double(frameBottom) - Double(frameTop)) / 100 * pixelsPerMmY)
        } else if boundsRight >= boundsLeft && boundsBottom >= boundsTop {
            view = (Double(boundsLeft), Double(boundsTop), Double(boundsRight) - Double(boundsLeft) + 1, Double(boundsBottom) - Double(boundsTop) + 1)
        } else {
            throw RegletError.image("The EMF picture has no size.")
        }

        let canvas = MetafileCanvas(
            warn: warn, view: view, widthPoints: view.width / pixelsPerMmX / 25.4 * 72,
            heightPoints: view.height / pixelsPerMmY / 25.4 * 72, devicePixel: 1)
        canvas.pixelsPerMmX = pixelsPerMmX
        canvas.media = media
        canvas.pixelsPerMmY = pixelsPerMmY
        var objects: [UInt32: MetafileObject] = [:]
        var emfPlus = false
        var offset = 0
        while offset + 8 <= data.count {
            let type = try data.u32(offset)
            let size = Int(try data.u32(offset + 4))
            if size < 8 || size % 4 != 0 || size > data.count - offset {
                canvas.report("damaged records at the end are left out")
                break
            }
            let record = try data.slice(offset, size)
            offset += size
            if type == 14 { break }
            do {
                try self.record(canvas, &objects, type, record, &emfPlus)
            } catch is MetafileDamage {
                canvas.report("damaged records are left out")
            }
            try canvas.checkSize()
        }

        // A dual picture is drawn from its GDI records; when they draw nothing, the picture is in the EMF+ records.
        if emfPlus && canvas.elements == 0 {
            throw RegletError.image("The picture is drawn by EMF+ records, which are not translated.")
        }
        return canvas.finish()
    }

    private static func record(
        _ canvas: MetafileCanvas, _ objects: inout [UInt32: MetafileObject], _ type: UInt32, _ r: MetafileBytes, _ emfPlus: inout Bool
    ) throws {
        let state = canvas.state
        func d(_ at: Int) throws -> Double { Double(try r.i32(at)) }
        switch type {
        case 2, 85: canvas.poly([try points(r, type == 85)], closed: false, bezier: true)
        case 3, 86: canvas.poly([try points(r, type == 86)], closed: true)
        case 4, 87: canvas.poly([try points(r, type == 87)], closed: false)
        case 5, 88: canvas.polyTo(try points(r, type == 88), bezier: true)
        case 6, 89: canvas.polyTo(try points(r, type == 89), bezier: false)
        case 7, 90: canvas.poly(try polyPoints(r, type == 90), closed: false)
        case 8, 91: canvas.poly(try polyPoints(r, type == 91), closed: true)
        case 9: if try r.i32(8) != 0, try r.i32(12) != 0 { (state.windowWidth, state.windowHeight) = (try d(8), try d(12)) }
        case 10: (state.windowX, state.windowY) = (try d(8), try d(12))
        case 11: if try r.i32(8) != 0, try r.i32(12) != 0 { (state.viewportWidth, state.viewportHeight) = (try d(8), try d(12)) }
        case 12: (state.viewportX, state.viewportY) = (try d(8), try d(12))
        case 15: canvas.pixel(try d(8), try d(12), try r.u32(16))
        case 17: state.mapMode = try r.i32(8)
        case 18: state.opaque = try r.i32(8) == 2
        case 19: state.evenOdd = try r.i32(8) != 2
        case 22: state.textAlign = try r.i32(8)
        case 24: state.textColor = try r.u32(8)
        case 25: state.backColor = try r.u32(8)
        case 27: canvas.moveTo(try d(8), try d(12))
        case 29: canvas.excludeClip(try d(8), try d(12), try d(16), try d(20))
        case 30: canvas.intersectClip(try d(8), try d(12), try d(16), try d(20))
        case 31:
            if try r.i32(12) != 0, try r.i32(20) != 0, try r.i32(8) != 0, try r.i32(16) != 0 {
                state.viewportWidth = state.viewportWidth * (try d(8)) / (try d(12))
                state.viewportHeight = state.viewportHeight * (try d(16)) / (try d(20))
            }
        case 32:
            if try r.i32(12) != 0, try r.i32(20) != 0, try r.i32(8) != 0, try r.i32(16) != 0 {
                state.windowWidth = state.windowWidth * (try d(8)) / (try d(12))
                state.windowHeight = state.windowHeight * (try d(16)) / (try d(20))
            }
        case 33: canvas.save()
        case 34: canvas.restore(try r.i32(8))
        case 35: state.world = try transform(r, 8)
        case 36:
            switch try r.i32(32) {
            case 1: state.world = .identity
            case 2: state.world = state.world.after(try transform(r, 8))
            case 3: state.world = try transform(r, 8).after(state.world)
            case 4: state.world = try transform(r, 8)
            default: break
            }
        case 37: try select(canvas, objects, try r.u32(8))
        case 38:
            objects[try r.u32(8)] = .pen(MetafilePen(
                style: try r.i32(12), width: try d(16), color: try r.u32(24), cosmetic: try r.i32(16) == 0))
        case 39: objects[try r.u32(8)] = .brush(brush(try r.i32(12), try r.u32(16), try r.i32(20)))
        case 40: objects[try r.u32(8)] = nil
        case 41: canvas.angleArc(try d(8), try d(12), Double(try r.u32(16)), try r.f32(20), try r.f32(24))
        case 42: canvas.ellipse(try d(8), try d(12), try d(16), try d(20))
        case 43: canvas.rectangle(try d(8), try d(12), try d(16), try d(20))
        case 44: canvas.roundRectangle(try d(8), try d(12), try d(16), try d(20), try d(24), try d(28))
        case 45, 46, 47, 55:
            let kind: MetafileCanvas.ArcKind = type == 45 ? .arc : type == 46 ? .chord : type == 47 ? .pie : .arcTo
            canvas.arc(kind, try d(8), try d(12), try d(16), try d(20), try d(24), try d(28), try d(32), try d(36))
        case 48:
            if case let .palette(colors)? = objects[try r.u32(8)] { canvas.state.palette = colors } else { canvas.state.palette = nil }
        case 49: objects[try r.u32(8)] = try WmfPlayer.palette(r, 16, Int(try r.u16(14)))
        case 56, 92:
            let drawn = try points(r, type == 92)
            let types = try r.slice(28 + drawn.count * (type == 92 ? 4 : 8), drawn.count)
            canvas.polyDraw(drawn, types.bytes)
        case 108: try smallText(canvas, r)
        case 54: canvas.lineTo(try d(8), try d(12))
        case 57: state.clockwise = try r.i32(8) == 2
        case 58: state.miterLimit = Double(try r.u32(8))
        case 59: canvas.beginPath()
        case 60: break
        case 61: canvas.closeFigure()
        case 62, 63, 64:
            if let path = canvas.takePath() { canvas.drawPath(path, fill: type != 64, stroke: type != 62) }
        case 67:
            if let clip = canvas.takePath() { canvas.clip(clip, try r.i32(8), evenOdd: canvas.state.evenOdd) }
        case 68: canvas.abortPath()
        case 70: emfPlus = try isEmfPlus(r) || emfPlus
        case 71, 74:
            var brush: MetafileBrush?
            if type == 71 {
                let handle = try r.u32(28)
                if case let .brush(found)? = objects[handle] ?? stock(handle) { brush = found }
            } else {
                brush = state.brush
            }
            if let brush, let fills = try region(r, type == 71 ? 32 : 28, try r.i32(24)), !fills.isEmpty {
                canvas.fillArea(fills.map { canvas.rectanglePath($0.left, $0.top, $0.right, $0.bottom) }.joined(), brush)
            }
        case 75:
            let size = try r.i32(8)
            let mode = try r.i32(12)
            if size == 0 {
                if mode == 5 { canvas.resetClip() }
            } else if let region = try region(r, 16, size) {
                // A clipping region is in device units, which are the output's.
                canvas.clip(region.isEmpty ? "M0 0Z" : MetafileCanvas.regionPath(region), mode, evenOdd: false)
            }
        case 76, 77, 114: try blit(canvas, r, type)
        case 80:
            // SetDIBitsToDevice: the source rectangle drawn at its own size.
            try picture(canvas, r, 48, 56, try r.i32(32), try r.i32(36), try r.i32(40), try r.i32(44),
                        try d(24), try d(28), try d(40), try d(44), try r.u32(64))
        case 81:
            guard let key = MetafileCanvas.bitmapKey(try r.u32(68)) else {
                canvas.report("bitmaps drawn with a raster operation other than copy are left out")
                break
            }
            try picture(canvas, r, 48, 56, try r.i32(32), try r.i32(36), try r.i32(40), try r.i32(44),
                        try d(24), try d(28), try d(72), try d(76), try r.u32(64), key: key)
        case 82: objects[try r.u32(8)] = .font(try font(r))
        case 83, 84: try text(canvas, r, wide: type == 84)
        case 93, 94:
            // CreateMonoBrush and CreateDIBPatternBrushPt: the bitmap's average colour.
            let handle = try r.u32(8)
            objects[handle] = .brush(try r.u32(12) != 0 && type == 94
                ? MetafileBrush(style: 3, color: 0, hatch: 0)
                : try canvas.patternBrush(try r.slice(try r.i32(16), try r.i32(20)), try r.slice(try r.i32(24), try r.i32(28))))
        case 95: objects[try r.u32(8)] = .pen(try extendedPen(r))

        // Without effect on the drawing: brush origin, mapper flags, mixing modes, colour adjustment, the meta region,
        // palettes, flattening, colour management, layout and justification, end of path.
        case 1, 13, 16, 20, 21, 23, 28, 50, 51, 52, 65, 98, 99, 100, 101, 104, 109, 111, 112, 113, 115, 119, 120, 121, 122:
            break
        default:
            switch type {
            case 26: canvas.report("moved clipping regions are left out")
            case 53: canvas.report("flood fills are left out")
            case 66: canvas.report("widened paths are left out")
            case 72, 73: canvas.report("framed and inverted regions are left out")
            case 78, 79, 116: canvas.report("masked, parallelogram and transparent bitmap transfers are left out")
            case 96, 97: canvas.report("PolyTextOut records are left out")
            case 118: canvas.report("gradient fills are left out")
            default: canvas.report("EMF records of an unknown type are left out")
            }
        }
    }

    private static func select(_ canvas: MetafileCanvas, _ objects: [UInt32: MetafileObject], _ handle: UInt32) throws {
        switch handle & 0x8000_0000 != 0 ? stock(handle) : objects[handle] {
        case let .pen(pen)?: canvas.state.pen = pen
        case let .brush(brush)?: canvas.state.brush = brush
        case let .font(font)?: canvas.state.font = font
        default: break
        }
    }

    private static func stock(_ handle: UInt32) -> MetafileObject? {
        switch handle & 0x7FFF_FFFF {
        case 0: return .brush(.white)
        case 1: return .brush(MetafileBrush(style: 0, color: 0xC0C0C0, hatch: 0))
        case 2: return .brush(MetafileBrush(style: 0, color: 0x808080, hatch: 0))
        case 3: return .brush(MetafileBrush(style: 0, color: 0x404040, hatch: 0))
        case 4: return .brush(MetafileBrush(style: 0, color: 0, hatch: 0))
        case 5: return .brush(MetafileBrush(style: 1, color: 0, hatch: 0))
        case 6: return .pen(MetafilePen(style: 0, width: 0, color: 0xFFFFFF, cosmetic: true))
        case 7: return .pen(.black)
        case 8: return .pen(MetafilePen(style: 5, width: 0, color: 0, cosmetic: true))
        case 10...17: return .font(.default)
        case 18: return .brush(.white)
        case 19: return .pen(.black)
        default: return nil
        }
    }

    /// A brush of LOGBRUSH: solid, null, hatched; other styles are kept as pattern brushes (reported when used).
    static func brush(_ style: Int, _ color: UInt32, _ hatch: Int) -> MetafileBrush {
        style == 0 || style == 1 || style == 2
            ? MetafileBrush(style: style, color: color, hatch: hatch)
            : MetafileBrush(style: 3, color: color, hatch: 0)
    }

    private static func extendedPen(_ r: MetafileBytes) throws -> MetafilePen {
        let style = try r.i32(28)
        let geometric = style & 0xF0000 == 0x10000
        let width = try r.u32(32)
        let brushStyle = try r.i32(36)
        let count = try r.u32(48)
        var dashes: [Double]?
        if style & 0xF == 7 && count > 0 && count <= 16 {
            dashes = try (0..<Int(count)).map { Double(try r.u32(52 + $0 * 4)) }
        }
        // A pen of the null brush draws nothing; hatched and pattern pens are drawn in their colour.
        return MetafilePen(
            style: brushStyle == 1 ? 5 : style, width: Double(width), color: try r.u32(40), cosmetic: !geometric || width == 0,
            dashes: dashes)
    }

    private static func font(_ r: MetafileBytes) throws -> MetafileFont {
        var face = try r.slice(40, Swift.min(64, r.count - 40)).utf16()
        if let end = face.firstIndex(of: 0) { face = Array(face[..<end]) }
        return MetafileFont(
            height: Double(try r.i32(12)), escapement: try r.i32(20), weight: try r.i32(28), italic: try r.u8(32) != 0,
            underline: try r.u8(33) != 0, strikeOut: try r.u8(34) != 0, charset: Int(try r.u8(35)),
            face: String(decoding: face, as: UTF16.self))
    }

    private static func text(_ canvas: MetafileCanvas, _ r: MetafileBytes, wide: Bool) throws {
        var count = Swift.max(0, try r.i32(44))
        let options = try r.i32(52)
        let box: MetafileCanvas.Box? = try r.i32(64) > r.i32(56) && r.i32(68) > r.i32(60)
            ? (Double(r.i32(56)), Double(r.i32(60)), Double(r.i32(64)), Double(r.i32(68))) : nil
        if options & 0x10 != 0 {
            canvas.report("text given as glyph numbers is left out")
            count = 0
        }

        let stringOffset = try r.i32(48)
        let text: [UInt16] = count == 0 ? []
            : wide ? try r.slice(stringOffset, try checkedDouble(count)).utf16()
            : canvas.decodeText(try r.slice(stringOffset, count), charset: canvas.state.font.charset)
        var advances: [Double]?, rises: [Double]?
        let dxOffset = try r.i32(72)
        let pairs = options & 0x2000 != 0
        if count > 0 && dxOffset > 0 && dxOffset + count * (pairs ? 8 : 4) <= r.count {
            var widths: [Double] = [], offsets: [Double] = []
            widths.reserveCapacity(count)
            for index in 0..<count {
                widths.append(Double(try r.i32(dxOffset + index * (pairs ? 8 : 4))))
                if pairs { offsets.append(Double(try r.i32(dxOffset + index * 8 + 4))) }
            }
            advances = widths
            rises = pairs ? offsets : nil
        }
        try canvas.text(
            Double(try r.i32(36)), Double(try r.i32(40)), text, advances, rises,
            opaque: options & 0x2 != 0 ? box : nil, clip: options & 0x4 != 0 ? box : nil)
    }

    /// `checked(count * 2)` of a 32-bit count: an overflow is damage.
    private static func checkedDouble(_ count: Int) throws -> Int {
        if count > Int(Int32.max) / 2 { throw MetafileDamage() }
        return count * 2
    }

    /// EMR_SMALLTEXTOUT: a reference point, the options, an optional rectangle, 8- or 16-bit characters.
    private static func smallText(_ canvas: MetafileCanvas, _ r: MetafileBytes) throws {
        let count = Swift.max(0, try r.i32(16))
        let options = try r.i32(20)
        let hasBox = options & 0x100 == 0
        let box: MetafileCanvas.Box? = hasBox
            ? (Double(try r.i32(36)), Double(try r.i32(40)), Double(try r.i32(44)), Double(try r.i32(48))) : nil
        let at = hasBox ? 52 : 36
        let text = options & 0x200 != 0
            ? canvas.decodeText(try r.slice(at, count), charset: canvas.state.font.charset)
            : try r.slice(at, try checkedDouble(count)).utf16()
        try canvas.text(
            Double(try r.i32(8)), Double(try r.i32(12)), text, nil, nil,
            opaque: options & 0x2 != 0 ? box : nil, clip: options & 0x4 != 0 ? box : nil)
    }

    private static func blit(_ canvas: MetafileCanvas, _ r: MetafileBytes, _ type: UInt32) throws {
        let (x, y, width, height) = (try r.i32(24), try r.i32(28), try r.i32(32), try r.i32(36))
        let operation = try r.u32(40)
        let infoSize = try r.i32(88)
        if type == 114 {
            // AlphaBlend: the constant alpha, and the bitmap's own when AC_SRC_ALPHA is set.
            let constant = Double(try r.u8(42)) / 255.0
            try picture(canvas, r, 84, 92, try r.i32(44), try r.i32(48), try r.i32(100), try r.i32(104),
                        Double(x), Double(y), Double(width), Double(height), try r.u32(80),
                        alpha: try r.u8(43) == 1, opacity: constant)
            return
        }
        if infoSize == 0 {
            canvas.fill(operation, Double(x), Double(y), Double(width), Double(height))
            return
        }
        guard let key = MetafileCanvas.bitmapKey(operation) else {
            canvas.report("bitmaps drawn with a raster operation other than copy are left out")
            return
        }
        let (sourceWidth, sourceHeight) = type == 77 ? (try r.i32(100), try r.i32(104)) : (width, height)
        try picture(canvas, r, 84, 92, try r.i32(44), try r.i32(48), sourceWidth, sourceHeight,
                    Double(x), Double(y), Double(width), Double(height), try r.u32(80), key: key)
    }

    /// A bitmap whose BITMAPINFO offset and size are at `infoAt`, its bits' at `bitsAt`.
    private static func picture(
        _ canvas: MetafileCanvas, _ r: MetafileBytes, _ infoAt: Int, _ bitsAt: Int,
        _ sourceX: Int, _ sourceY: Int, _ sourceWidth: Int, _ sourceHeight: Int,
        _ x: Double, _ y: Double, _ width: Double, _ height: Double, _ usage: UInt32,
        alpha: Bool = false, opacity: Double = 1, key: MetafileCanvas.ColorKey = .none
    ) throws {
        if try r.i32(infoAt + 4) == 0 { return }
        if usage != 0 {
            canvas.report("bitmaps with palette indices are left out")
            return
        }
        let info = try r.slice(try r.i32(infoAt), try r.i32(infoAt + 4))
        let bits = try r.slice(try r.i32(bitsAt), try r.i32(bitsAt + 4))

        // The source's y counts from the bottom row of a bottom-up bitmap (32-bit arithmetic, wrapping as in .NET).
        let bitmapHeight = try info.count >= 12 && info.i32(0) != 12 ? info.i32(8) : 0
        let top = bitmapHeight > 0
            ? Int(Int32(bitmapHeight) &- Int32(sourceY) &- Int32(try MetafileCanvas.abs32(sourceHeight)))
            : sourceY
        try canvas.picture(info, bits, (sourceX, top, sourceWidth, sourceHeight), x, y, width, height, alpha: alpha, opacity: opacity, key: key)
    }

    /// An EMR_COMMENT with EMF+ records.
    private static func isEmfPlus(_ r: MetafileBytes) throws -> Bool { try r.count >= 16 && r.u32(12) == 0x2B46_4D45 }

    /// The rectangles of RGNDATA at `at`; nil for a damaged one.
    private static func region(_ r: MetafileBytes, _ at: Int, _ size: Int) throws -> [MetafileCanvas.Box]? {
        if size < 32 || at + size > r.count { return nil }
        let count = try r.i32(at + 8)
        if count < 0 || count > maxRecordItems || 32 + count * 16 > size { return nil }
        return try (0..<count).map { index in
            let at16 = at + 32 + index * 16
            return (Double(try r.i32(at16)), Double(try r.i32(at16 + 4)), Double(try r.i32(at16 + 8)), Double(try r.i32(at16 + 12)))
        }
    }

    /// The points of a Poly… record: bounds, count, points (32- or 16-bit).
    private static func points(_ r: MetafileBytes, _ small: Bool) throws -> [(x: Double, y: Double)] {
        try readPoints(r, 28, try r.i32(24), small)
    }

    private static func polyPoints(_ r: MetafileBytes, _ small: Bool) throws -> [[(x: Double, y: Double)]] {
        let polygons = try r.i32(24)
        let total = try r.i32(28)
        if polygons < 0 || 32 + polygons * 4 > r.count { throw MetafileDamage() }
        let all = try readPoints(r, 32 + polygons * 4, total, small)
        var result: [[(x: Double, y: Double)]] = []
        result.reserveCapacity(polygons)
        var start = 0
        for index in 0..<polygons {
            let count = try r.i32(32 + index * 4)
            if count < 0 || start + count > all.count { throw MetafileDamage() }
            result.append(Array(all[start..<(start + count)]))
            start += count
        }
        return result
    }

    /// Points or rectangles one record may hold: the size limit of the picture is checked after a record, and a point
    /// of four bytes becomes up to thirty characters, copied several times on the way.
    static let maxRecordItems = 1_000_000

    static func readPoints(_ r: MetafileBytes, _ at: Int, _ count: Int, _ small: Bool) throws -> [(x: Double, y: Double)] {
        let size = small ? 4 : 8
        if count < 0 || count > maxRecordItems || at + count * size > r.count { throw MetafileDamage() }
        var points: [(x: Double, y: Double)] = []
        points.reserveCapacity(count)
        for index in 0..<count {
            let point = at + index * size
            points.append(small
                ? (Double(try r.i16(point)), Double(try r.i16(point + 2)))
                : (Double(try r.i32(point)), Double(try r.i32(point + 4))))
        }
        return points
    }

    private static func transform(_ r: MetafileBytes, _ at: Int) throws -> Affine {
        let transform = Affine(
            a: try r.f32(at), b: try r.f32(at + 4), c: try r.f32(at + 8), d: try r.f32(at + 12), e: try r.f32(at + 16), f: try r.f32(at + 20))
        return (transform.a + transform.b + transform.c + transform.d + transform.e + transform.f).isFinite ? transform : .identity
    }
}
