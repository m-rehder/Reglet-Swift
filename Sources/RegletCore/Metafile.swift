// EMF and WMF translated to SVG (ADR-0053 phase 6, as .NET `Metafile`, `EmfPlayer`, `WmfPlayer`). Every read of the
// foreign bytes goes through `MetafileBytes`, which throws `MetafileDamage` where .NET throws an index or argument
// exception; a damaged record is skipped and reported, never a trap.

/// Translates EMF and WMF pictures into SVG: every writer takes the SVG, and the PDF draws it as vectors through the
/// SVG converter. GDI records become paths, text and embedded images in the coordinates of the picture; what cannot be
/// translated is reported.
enum Metafile {
    static func isMetafile(_ data: [UInt8]) -> Bool { isEmf(data) || isWmf(data) }

    static func isEmf(_ data: [UInt8]) -> Bool {
        data.count >= 88 && le32(data, 0) == 1 && le32(data, 40) == 0x464D4520
    }

    static func isWmf(_ data: [UInt8]) -> Bool {
        (data.count >= 40 && le32(data, 0) == 0x9AC6CDD7)
            || (data.count >= 18 && (le16(data, 0) == 1 || le16(data, 0) == 2) && le16(data, 2) == 9
                && (le16(data, 4) == 0x100 || le16(data, 4) == 0x300))
    }

    /// The picture as SVG; `warn` gets what is not translated. `RegletError.image` when nothing can be drawn.
    static func toSvg(_ data: [UInt8], media: ReaderGuard.MediaBudget? = nil, warn: @escaping (String) -> Void) throws -> [UInt8] {
        do {
            if isEmf(data) { return try EmfPlayer.play(data, warn, media) }
            if isWmf(data) { return try WmfPlayer.play(data, warn, media) }
            throw RegletError.image("The picture is not an EMF or WMF file.")
        } catch is MetafileDamage {
            throw RegletError.image("The picture is damaged.")
        }
    }

    private static func le16(_ data: [UInt8], _ at: Int) -> UInt16 { UInt16(data[at]) | UInt16(data[at + 1]) << 8 }

    private static func le32(_ data: [UInt8], _ at: Int) -> UInt32 {
        UInt32(le16(data, at)) | UInt32(le16(data, at + 2)) << 16
    }
}

/// What .NET's index, argument, overflow and invalid-data exceptions are while records are read and drawn.
struct MetafileDamage: Error {}

/// A checked view of the picture's bytes (a record, its parameters, a bitmap), without copying them.
struct MetafileBytes {
    let base: [UInt8]
    let start: Int
    let count: Int

    init(_ base: [UInt8]) {
        self.base = base
        start = 0
        count = base.count
    }

    private init(_ base: [UInt8], _ start: Int, _ count: Int) {
        self.base = base
        self.start = start
        self.count = count
    }

    /// `Slice(at, length)`.
    func slice(_ at: Int, _ length: Int) throws -> MetafileBytes {
        guard at >= 0, length >= 0, at <= count - length else { throw MetafileDamage() }
        return MetafileBytes(base, start + at, length)
    }

    /// `[at..]`.
    func from(_ at: Int) throws -> MetafileBytes { try slice(at, count - at) }

    /// `[..length]`.
    func prefix(_ length: Int) throws -> MetafileBytes { try slice(0, length) }

    var bytes: [UInt8] { Array(base[start..<(start + count)]) }

    func u8(_ at: Int) throws -> UInt8 {
        guard at >= 0, at < count else { throw MetafileDamage() }
        return base[start + at]
    }

    func u16(_ at: Int) throws -> UInt16 {
        guard at >= 0, at <= count - 2 else { throw MetafileDamage() }
        return UInt16(base[start + at]) | UInt16(base[start + at + 1]) << 8
    }

    func u32(_ at: Int) throws -> UInt32 {
        guard at >= 0, at <= count - 4 else { throw MetafileDamage() }
        let i = start + at
        return UInt32(base[i]) | UInt32(base[i + 1]) << 8 | UInt32(base[i + 2]) << 16 | UInt32(base[i + 3]) << 24
    }

    func i16(_ at: Int) throws -> Int { Int(Int16(bitPattern: try u16(at))) }

    func i32(_ at: Int) throws -> Int { Int(Int32(bitPattern: try u32(at))) }

    func f32(_ at: Int) throws -> Double { Double(Float(bitPattern: try u32(at))) }

    /// The index of the first zero byte, or nil.
    func firstZero() -> Int? {
        (0..<count).first { base[start + $0] == 0 }
    }

    /// The bytes as UTF-16LE text (`Encoding.Unicode`): ill-formed units and a trailing odd byte become U+FFFD.
    func utf16() -> [UInt16] {
        var units: [UInt16] = []
        units.reserveCapacity(count / 2)
        var i = 0
        while i + 1 < count {
            units.append(UInt16(base[start + i]) | UInt16(base[start + i + 1]) << 8)
            i += 2
        }
        var result = Array(String(decoding: units, as: UTF16.self).utf16)
        if count % 2 != 0 { result.append(0xFFFD) }
        return result
    }
}

/// x' = a·x + c·y + e, y' = b·x + d·y + f.
package struct Affine {
    package var a, b, c, d, e, f: Double

    package init(a: Double, b: Double, c: Double, d: Double, e: Double, f: Double) {
        (self.a, self.b, self.c, self.d, self.e, self.f) = (a, b, c, d, e, f)
    }

    package static let identity = Affine(a: 1, b: 0, c: 0, d: 1, e: 0, f: 0)

    package func apply(_ x: Double, _ y: Double) -> (x: Double, y: Double) { (a * x + c * y + e, b * x + d * y + f) }

    /// This after `first`: first is applied to a point, then this.
    package func after(_ first: Affine) -> Affine {
        Affine(
            a: a * first.a + c * first.b, b: b * first.a + d * first.b,
            c: a * first.c + c * first.d, d: b * first.c + d * first.d,
            e: a * first.e + c * first.f + e, f: b * first.e + d * first.f + f)
    }

    package var determinant: Double { a * d - b * c }
}

struct MetafilePen {
    var style: Int
    var width: Double
    var color: UInt32
    var cosmetic: Bool
    var dashes: [Double]? = nil

    static let black = MetafilePen(style: 0, width: 0, color: 0, cosmetic: true)
    var isNull: Bool { style & 0xF == 5 }
}

struct MetafileBrush {
    var style: Int
    var color: UInt32
    var hatch: Int

    static let white = MetafileBrush(style: 0, color: 0xFFFFFF, hatch: 0)
}

struct MetafileFont {
    var height: Double
    var escapement: Int
    var weight: Int
    var italic, underline, strikeOut: Bool
    var charset: Int
    var face: String

    static let `default` = MetafileFont(
        height: 0, escapement: 0, weight: 400, italic: false, underline: false, strikeOut: false, charset: 0, face: "Arial")
}

/// A GDI object of the picture's object table: a palette names the colours of PALETTEINDEX values; a region is kept
/// only so that its slot is taken.
enum MetafileObject {
    case pen(MetafilePen)
    case brush(MetafileBrush)
    case font(MetafileFont)
    case palette([UInt32])
    case region
}

/// The ids of the clipping paths in effect. A class: the canvas compares clips by identity (as .NET its arrays), so
/// that a group is not closed and opened again for the same clip.
final class MetafileClip {
    let ids: [String]
    init(_ ids: [String]) { self.ids = ids }
    static let none = MetafileClip([])
}

/// The device context: what SaveDC keeps and RestoreDC brings back.
final class MetafileState {
    var pen = MetafilePen.black
    var brush = MetafileBrush.white
    var font = MetafileFont.default
    var textColor: UInt32 = 0
    var backColor: UInt32 = 0xFFFFFF
    var opaque = true
    var evenOdd = true
    var textAlign = 0
    var miterLimit = 10.0
    var clockwise = false
    var mapMode = 1
    var windowX = 0.0, windowY = 0.0, windowWidth = 1.0, windowHeight = 1.0
    var viewportX = 0.0, viewportY = 0.0, viewportWidth = 1.0, viewportHeight = 1.0
    var world = Affine.identity
    var clip = MetafileClip.none
    var palette: [UInt32]?
    var x = 0.0, y = 0.0

    func clone() -> MetafileState {
        let copy = MetafileState()
        copy.pen = pen
        copy.brush = brush
        copy.font = font
        copy.textColor = textColor
        copy.backColor = backColor
        copy.opaque = opaque
        copy.evenOdd = evenOdd
        copy.textAlign = textAlign
        copy.miterLimit = miterLimit
        copy.clockwise = clockwise
        copy.mapMode = mapMode
        (copy.windowX, copy.windowY, copy.windowWidth, copy.windowHeight) = (windowX, windowY, windowWidth, windowHeight)
        (copy.viewportX, copy.viewportY, copy.viewportWidth, copy.viewportHeight) = (viewportX, viewportY, viewportWidth, viewportHeight)
        copy.world = world
        copy.clip = clip
        copy.palette = palette
        (copy.x, copy.y) = (x, y)
        return copy
    }
}

/// .NET's `Math.Max`/`Math.Min`/`Math.Clamp` for doubles: NaN in, NaN out (Swift's `max` would drop it).
func netMax(_ a: Double, _ b: Double) -> Double { a.isNaN || b.isNaN ? .nan : Swift.max(a, b) }

func netMin(_ a: Double, _ b: Double) -> Double { a.isNaN || b.isNaN ? .nan : Swift.min(a, b) }

func netClamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
    value < low ? low : value > high ? high : value
}
