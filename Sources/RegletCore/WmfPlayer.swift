/// Plays the records of a WMF picture onto a `MetafileCanvas` (ADR-0053 phase 6). The window of the file is mapped
/// onto the placeable bounds (or, without a placeable header, onto the first window the file sets, or else onto what
/// its records draw), as applications play a WMF into a rectangle.
enum WmfPlayer {
    /// Units an inch of a WMF without a placeable header: screen pixels.
    private static let pixelsPerInch = 96.0

    static func play(_ bytes: [UInt8], _ warn: @escaping (String) -> Void, _ media: ReaderGuard.MediaBudget? = nil) throws -> [UInt8] {
        let data = MetafileBytes(bytes)
        var start = 0
        var box: MetafileCanvas.Box?
        var unitsPerInch = pixelsPerInch
        if try data.u32(0) == 0x9AC6_CDD7 {
            box = (Double(try data.i16(6)), Double(try data.i16(8)), Double(try data.i16(10)), Double(try data.i16(12)))
            let inch = try data.u16(14)
            unitsPerInch = inch > 0 ? Double(inch) : pixelsPerInch
            start = 22
        }
        if try data.count < start + 18 || data.u16(start + 2) != 9 {
            throw RegletError.image("The WMF picture has no valid header.")
        }

        let first = start + 18
        if let given = box, given.right != given.left, given.bottom != given.top {
        } else {
            guard let found = try firstWindow(data, first) ?? (try run(data, first, (0, 0, 1, 1), unitsPerInch, { _ in }).extent) else {
                throw RegletError.image("The WMF picture has no size.")
            }
            box = found
        }
        guard let bounds = box else { throw RegletError.image("The WMF picture has no size.") }
        return try run(data, first, bounds, unitsPerInch, warn, media).finish()
    }

    private static func run(
        _ data: MetafileBytes, _ first: Int, _ box: MetafileCanvas.Box, _ unitsPerInch: Double, _ warn: @escaping (String) -> Void,
        _ media: ReaderGuard.MediaBudget? = nil
    ) throws -> MetafileCanvas {
        let (left, top, right, bottom) = box
        let view = (x: Swift.min(left, right), y: Swift.min(top, bottom), width: abs(right - left), height: abs(bottom - top))
        let canvas = MetafileCanvas(
            warn: warn, view: view, widthPoints: view.width / unitsPerInch * 72, heightPoints: view.height / unitsPerInch * 72,
            devicePixel: unitsPerInch / pixelsPerInch)
        canvas.media = media
        let state = canvas.state
        state.mapMode = 8
        (state.windowX, state.windowY, state.windowWidth, state.windowHeight) = (left, top, right - left, bottom - top)
        // The picture is played into the upright box: a window with a negative extent turns its axis round.
        (state.viewportX, state.viewportY, state.viewportWidth, state.viewportHeight) = view

        var objects = ObjectTable()
        var offset = first
        while offset + 6 <= data.count {
            let size = Int(try data.u32(offset)) * 2
            if size < 6 || size > data.count - offset {
                canvas.report("damaged records at the end are left out")
                break
            }
            let function = Int(try data.u16(offset + 4))
            let parameters = try data.slice(offset + 6, size - 6)
            offset += size
            if function == 0 { break }
            do {
                try record(canvas, &objects, function, parameters)
            } catch is MetafileDamage {
                canvas.report("damaged records are left out")
            }
            try canvas.checkSize()
        }
        return canvas
    }

    /// The first SetWindowOrg and SetWindowExt of the file, as bounds.
    private static func firstWindow(_ data: MetafileBytes, _ start: Int) throws -> MetafileCanvas.Box? {
        var x: Double?, y: Double?, width: Double?, height: Double?
        var offset = start
        while offset + 6 <= data.count && (width == nil || x == nil) {
            let size = Int(try data.u32(offset)) * 2
            if size < 6 || size > data.count - offset { break }
            let function = try data.u16(offset + 4)
            if size >= 10 && function == 0x20B && x == nil {
                (y, x) = (Double(try data.i16(offset + 6)), Double(try data.i16(offset + 8)))
            } else if size >= 10 && function == 0x20C, try data.i16(offset + 6) != 0, try data.i16(offset + 8) != 0 {
                (height, width) = (Double(try data.i16(offset + 6)), Double(try data.i16(offset + 8)))
            }
            offset += size
        }
        guard let width, let height else { return nil }
        return (x ?? 0, y ?? 0, (x ?? 0) + width, (y ?? 0) + height)
    }

    private static func record(_ canvas: MetafileCanvas, _ objects: inout ObjectTable, _ function: Int, _ p: MetafileBytes) throws {
        let state = canvas.state
        func d(_ at: Int) throws -> Double { Double(try p.i16(at)) }
        switch function {
        case 0x20B: (state.windowY, state.windowX) = (try d(0), try d(2))
        case 0x20C: if try p.i16(0) != 0, try p.i16(2) != 0 { (state.windowHeight, state.windowWidth) = (try d(0), try d(2)) }
        case 0x20F: (state.windowY, state.windowX) = (state.windowY + (try d(0)), state.windowX + (try d(2)))
        case 0x410:
            if try p.i16(0) != 0, try p.i16(2) != 0, try p.i16(4) != 0, try p.i16(6) != 0 {
                state.windowHeight = state.windowHeight * (try d(2)) / (try d(0))
                state.windowWidth = state.windowWidth * (try d(6)) / (try d(4))
            }
        case 0x102: state.opaque = try p.u16(0) == 2
        case 0x106: state.evenOdd = try p.u16(0) != 2
        case 0x12E: state.textAlign = Int(try p.u16(0))
        case 0x209: state.textColor = try p.u32(0)
        case 0x201: state.backColor = try p.u32(0)
        case 0x1E: canvas.save()
        case 0x127: canvas.restore(try p.i16(0))
        case 0x2FA:
            objects.create(canvas, .pen(MetafilePen(style: Int(try p.u16(0)), width: try d(2), color: try p.u32(6), cosmetic: try p.i16(2) == 0)))
        case 0x2FC: objects.create(canvas, .brush(EmfPlayer.brush(Int(try p.u16(0)), try p.u32(2), Int(try p.u16(6)))))
        case 0x2FB: objects.create(canvas, .font(try font(p)))
        case 0xF7: objects.create(canvas, try palette(p, 4, Int(try p.u16(2))))
        case 0x234:
            if case let .palette(colors)? = objects[Int(try p.u16(0))] { state.palette = colors }
        case 0x142:
            // DIBCreatePatternBrush: the bitmap's average colour.
            let usage = try p.u16(0)
            if try (usage == 5 || usage == 6) && p.u16(2) == 0, let (info, _) = try split(try p.from(4)) {
                objects.create(canvas, .brush(try canvas.patternBrush(try p.slice(4, info), try p.from(4 + info))))
            } else {
                objects.create(canvas, .brush(MetafileBrush(style: 3, color: 0, hatch: 0)))
            }
        case 0x1F9: objects.create(canvas, .brush(MetafileBrush(style: 3, color: 0, hatch: 0)))
        case 0x6FF: objects.create(canvas, .region)
        case 0x12D:
            switch objects[Int(try p.u16(0))] {
            case let .pen(pen)?: state.pen = pen
            case let .brush(brush)?: state.brush = brush
            case let .font(font)?: state.font = font
            case .region?: canvas.report("clipping regions are left out")
            default: break
            }
        case 0x1F0: objects.delete(Int(try p.u16(0)))
        case 0x214: canvas.moveTo(try d(2), try d(0))
        case 0x213: canvas.lineTo(try d(2), try d(0))
        case 0x325: canvas.poly([try points(p, 2, try p.i16(0))], closed: false)
        case 0x324: canvas.poly([try points(p, 2, try p.i16(0))], closed: true)
        case 0x538:
            let count = Int(try p.u16(0))
            var figures: [[(x: Double, y: Double)]] = []
            var at = 2 + count * 2
            for figure in 0..<count {
                let points = Int(try p.u16(2 + figure * 2))
                figures.append(try self.points(p, at, points))
                at += points * 4
            }
            canvas.poly(figures, closed: true)
        case 0x41B: canvas.rectangle(try d(6), try d(4), try d(2), try d(0))
        case 0x418: canvas.ellipse(try d(6), try d(4), try d(2), try d(0))
        case 0x61C: canvas.roundRectangle(try d(10), try d(8), try d(6), try d(4), try d(2), try d(0))
        case 0x817, 0x81A, 0x830:
            let kind: MetafileCanvas.ArcKind = function == 0x817 ? .arc : function == 0x81A ? .pie : .chord
            canvas.arc(kind, try d(14), try d(12), try d(10), try d(8), try d(6), try d(4), try d(2), try d(0))
        case 0x41F: canvas.pixel(try d(6), try d(4), try p.u32(0))
        case 0x416: canvas.intersectClip(try d(6), try d(4), try d(2), try d(0))
        case 0x415: canvas.excludeClip(try d(6), try d(4), try d(2), try d(0))
        case 0x521:
            let length = Swift.max(0, try p.i16(0))
            let after = 2 + ((length + 1) & ~1)
            let (x, y) = (try d(after + 2), try d(after))
            try canvas.text(x, y, canvas.decodeText(try p.slice(2, length), charset: state.font.charset), nil)
        case 0xA32: try text(canvas, p)
        case 0x61D: canvas.fill(try p.u32(0), try d(10), try d(8), try d(6), try d(4))
        case 0xF43:
            try picture(canvas, try p.u32(0), try p.from(22), Int(try p.u16(4)), try p.i16(12), try p.i16(10), try p.i16(8), try p.i16(6),
                        try d(20), try d(18), try d(16), try d(14))

        // DIBStretchBlt and DIBBitBlt carry a bitmap when the record is longer than their parameters.
        case 0xB41 where p.count > 22:
            try picture(canvas, try p.u32(0), try p.from(20), 0, try p.i16(10), try p.i16(8), try p.i16(6), try p.i16(4),
                        try d(18), try d(16), try d(14), try d(12))
        case 0xB41: canvas.fill(try p.u32(0), try d(20), try d(18), try d(16), try d(14))
        case 0x940 where p.count > 18:
            try picture(canvas, try p.u32(0), try p.from(16), 0, try p.i16(6), try p.i16(4), try p.i16(10), try p.i16(8),
                        try d(14), try d(12), try d(10), try d(8))
        case 0x940: canvas.fill(try p.u32(0), try d(16), try d(14), try d(12), try d(10))

        // Without effect on the drawing: map mode (the window decides), mixing modes, mapper flags, character
        // spacing and justification, palettes, escapes (comments, embedded EMF copies), the viewport, layout.
        case 0x103, 0x104, 0x105, 0x107, 0x108, 0x20A, 0x231, 0x35, 0x37, 0x436, 0x139, 0x626, 0x20D, 0x20E, 0x211, 0x412, 0x149:
            break
        default:
            switch function {
            case 0x419, 0x548: canvas.report("flood fills are left out")
            case 0x228, 0x429, 0x12A, 0x12B: canvas.report("filled, framed and inverted regions are left out")
            case 0x12C, 0x220: canvas.report("clipping regions are left out")
            case 0x922, 0xB23, 0xD33: canvas.report("device-dependent bitmaps are left out")
            default:
                let hex = String(function, radix: 16, uppercase: true)
                canvas.report("WMF records of function 0x\(String(repeating: "0", count: Swift.max(0, 3 - hex.count)) + hex) are left out")
            }
        }
    }

    /// LOGPALETTE entries (red, green, blue, flags) as colours.
    static func palette(_ p: MetafileBytes, _ at: Int, _ count: Int) throws -> MetafileObject {
        let length = Swift.min(count, (p.count - at) / 4)
        if length < 0 { throw MetafileDamage() }
        return .palette(try (0..<length).map { index in
            let entry = at + index * 4
            return UInt32(try p.u8(entry)) | UInt32(try p.u8(entry + 1)) << 8 | UInt32(try p.u8(entry + 2)) << 16
        })
    }

    /// The object table with its free slots (a min-heap), so that a full table is not searched for each new object.
    private struct ObjectTable {
        private var slots: [MetafileObject?] = []
        private var free: [Int] = []

        subscript(index: Int) -> MetafileObject? { index < slots.count ? slots[index] : nil }

        /// A new object takes the lowest free slot of the object table.
        mutating func create(_ canvas: MetafileCanvas, _ created: MetafileObject) {
            if let lowest = free.first {
                slots[lowest] = created
                removeLowest()
            } else if slots.count < Int(UInt16.max) {
                slots.append(created)
            } else {
                canvas.report("objects beyond the object table are left out")
            }
        }

        mutating func delete(_ slot: Int) {
            guard slot < slots.count, slots[slot] != nil else { return }
            slots[slot] = nil
            free.append(slot)
            var child = free.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                if free[parent] <= free[child] { break }
                free.swapAt(parent, child)
                child = parent
            }
        }

        private mutating func removeLowest() {
            free.swapAt(0, free.count - 1)
            free.removeLast()
            var parent = 0
            while true {
                let left = 2 * parent + 1, right = left + 1
                var smallest = parent
                if left < free.count && free[left] < free[smallest] { smallest = left }
                if right < free.count && free[right] < free[smallest] { smallest = right }
                if smallest == parent { break }
                free.swapAt(parent, smallest)
                parent = smallest
            }
        }
    }

    private static func font(_ p: MetafileBytes) throws -> MetafileFont {
        var face = p.count > 18 ? try p.slice(18, Swift.min(32, p.count - 18)) : try p.slice(0, 0)
        if let end = face.firstZero() { face = try face.prefix(end) }
        // Latin-1: each byte is its character.
        let name = String(decoding: face.bytes.map { UInt16($0) }, as: UTF16.self)
        return MetafileFont(
            height: Double(try p.i16(0)), escapement: try p.i16(4), weight: try p.i16(8), italic: try p.u8(10) != 0,
            underline: try p.u8(11) != 0, strikeOut: try p.u8(12) != 0, charset: Int(try p.u8(13)), face: name)
    }

    private static func text(_ canvas: MetafileCanvas, _ p: MetafileBytes) throws {
        let (y, x, count, options) = (try p.i16(0), try p.i16(2), Swift.max(0, try p.i16(4)), Int(try p.u16(6)))
        var at = 8
        var box: MetafileCanvas.Box?
        if options & 0x6 != 0 {
            box = (Double(try p.i16(8)), Double(try p.i16(10)), Double(try p.i16(12)), Double(try p.i16(14)))
            at += 8
        }
        let text = canvas.decodeText(try p.slice(at, count), charset: canvas.state.font.charset)
        let dx = at + ((count + 1) & ~1)
        let pairs = options & 0x2000 != 0
        var advances: [Double]?, rises: [Double]?
        if count > 0 && dx + count * (pairs ? 4 : 2) <= p.count {
            var widths: [Double] = [], offsets: [Double] = []
            widths.reserveCapacity(count)
            for index in 0..<count {
                widths.append(Double(try p.i16(dx + index * (pairs ? 4 : 2))))
                if pairs { offsets.append(Double(try p.i16(dx + index * 4 + 2))) }
            }
            advances = widths
            rises = pairs ? offsets : nil
        }
        try canvas.text(Double(x), Double(y), text, advances, rises, opaque: options & 0x2 != 0 ? box : nil, clip: options & 0x4 != 0 ? box : nil)
    }

    /// A DIB (BITMAPINFO and bits together) into a logical rectangle.
    private static func picture(
        _ canvas: MetafileCanvas, _ operation: UInt32, _ dib: MetafileBytes, _ usage: Int,
        _ sourceX: Int, _ sourceY: Int, _ sourceWidth: Int, _ sourceHeight: Int,
        _ x: Double, _ y: Double, _ width: Double, _ height: Double
    ) throws {
        guard let key = MetafileCanvas.bitmapKey(operation) else {
            canvas.report("bitmaps drawn with a raster operation other than copy are left out")
            return
        }
        if usage != 0 {
            canvas.report("bitmaps with palette indices are left out")
            return
        }
        guard let (info, bitmapHeight) = try split(dib) else {
            canvas.report("a damaged bitmap is left out")
            return
        }
        // 32-bit arithmetic, wrapping as in .NET.
        let top = bitmapHeight > 0 ? Int(Int32(bitmapHeight) &- Int32(sourceY) &- Int32(abs(sourceHeight))) : sourceY
        try canvas.picture(try dib.prefix(info), try dib.from(info), (sourceX, top, sourceWidth, sourceHeight), x, y, width, height, key: key)
    }

    /// The length of a DIB's BITMAPINFO (header, masks and colours) and its height; nil for an unknown header.
    private static func split(_ dib: MetafileBytes) throws -> (info: Int, height: Int)? {
        let headerSize = try dib.i32(0)
        if headerSize == 12 {
            let bits = Int(try dib.u16(10))
            return (12 + (bits <= 8 ? (1 << bits) * 3 : 0), try dib.i16(6))
        }
        if headerSize >= 40 {
            let bits = Int(try dib.u16(14))
            let compression = try dib.i32(16)
            let used = try dib.i32(32)
            let colors = used > 0 && used <= 256 ? used : bits <= 8 ? 1 << bits : 0
            let masks = headerSize == 40 && compression == 3 ? 12 : headerSize == 40 && compression == 6 ? 16 : 0
            // 32-bit arithmetic, wrapping as in .NET (a negative length is damage when the DIB is cut).
            return (Int(Int32(headerSize) &+ Int32(colors * 4) &+ Int32(masks)), try dib.i32(8))
        }
        return nil
    }

    private static func points(_ p: MetafileBytes, _ at: Int, _ count: Int) throws -> [(x: Double, y: Double)] {
        try EmfPlayer.readPoints(p, at, count, true)
    }
}
