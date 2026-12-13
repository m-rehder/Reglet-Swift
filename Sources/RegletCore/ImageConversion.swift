// BMP, GIF and TIFF converted to PNG (ADR-0053 phase 3, as .NET `ImageConversion`). Every access to the
// foreign bytes goes through a checked view: an index outside the data is an image error, never a trap.

/// Converts the raster formats Reglet does not embed as they are (BMP, GIF, TIFF) into PNG, which every writer
/// takes (ADR-0053 phase 3), and the metafiles EMF and WMF into SVG (phase 6). The readers of DOCX, ODT, RTF and HTML
/// use it for such pictures.
public enum ImageConversion {
    /// Whether the bytes start like an EMF or WMF picture (placeable or not).
    public static func isMetafile(_ data: [UInt8]) -> Bool { Metafile.isMetafile(data) }

    /// Translates an EMF or WMF picture into SVG: lines, curves, shapes, text and bitmaps of its GDI records, with
    /// pens, brushes (solid and hatched), fonts, clipping and mappings. EMF+ records, gradient fills, pattern brushes,
    /// raster operations other than copy and region outlines are not translated; `warnings` receives what is left out.
    /// - Returns: The SVG, sized in points as the picture.
    /// - Throws: `RegletError.image` when the bytes are not a metafile, it has no size, holds EMF+ records only or its
    ///   translation exceeds `ResourceLimits.maxImageBytes`.
    public static func toSvg(_ data: [UInt8], warnings: inout [String]) throws -> [UInt8] {
        var collected: [String] = []
        defer { warnings += collected }
        return try Metafile.toSvg(data) { collected.append($0) }
    }

    /// Translates an EMF or WMF picture into SVG, ignoring what is not translated (see `toSvg(_:warnings:)`).
    public static func toSvg(_ data: [UInt8]) throws -> [UInt8] {
        try Metafile.toSvg(data) { _ in }
    }

    /// Whether the bytes start like a BMP, GIF or TIFF file (by their signature, not their extension).
    public static func canConvert(_ data: [UInt8]) -> Bool { detect(data) != nil }

    /// Decodes a BMP (1–32 bits, RLE, bit fields), GIF (the first frame, with transparency) or baseline TIFF (the
    /// first page; uncompressed, PackBits, LZW or Deflate, strips or tiles; grey, palette, RGB, CMYK, with alpha)
    /// and encodes it as PNG.
    /// - Throws: `RegletError.image` when the format is not one of these, is damaged, uses a variant that is not
    ///   decoded (such as TIFF with JPEG compression) or exceeds `ResourceLimits.maxImagePixels`.
    public static func toPng(_ data: [UInt8]) throws -> [UInt8] {
        var more = false
        return try toPng(data, moreFrames: &more)
    }

    /// Decodes and encodes as PNG; `moreFrames` tells that frames or pages after the first were left out.
    package static func toPng(_ data: [UInt8], moreFrames: inout Bool, media: ReaderGuard.MediaBudget? = nil) throws -> [UInt8] {
        let raster = try decode(data, media: media)
        moreFrames = raster.moreFrames
        return try PngEncoder.encode(width: raster.width, height: raster.height, rgba: raster.pixels, alpha: raster.hasAlpha)
    }

    /// For the readers: the picture and its type as the bytes show it, whatever the part name or MIME type said.
    /// BMP, GIF and TIFF become PNG (frames or pages after the first reported), EMF and WMF SVG; PNG and JPEG keep
    /// their bytes; an SVG declared as such stays SVG. Nil, with a warning, for a picture that cannot be read: a writer
    /// would fail on it. The pixels decoded count against `media`, the budget of the document being read.
    package static func forReading(
        _ data: [UInt8], declared: ImageMediaType, format: String, name: String, media: ReaderGuard.MediaBudget, warn: (String) -> Void
    ) -> (data: [UInt8], type: ImageMediaType)? {
        if Metafile.isMetafile(data) {
            var messages: [String] = []
            var failure: RegletError?
            var svg: [UInt8]?
            do {
                svg = try Metafile.toSvg(data, media: media) { messages.append($0) }
            } catch {
                failure = error as? RegletError ?? .image("The picture is damaged.")
            }
            for message in messages { warn("\(format): in the picture '\(name)', \(message).") }
            if let svg { return (svg, .svg) }
            warn("\(format): the image '\(name)' cannot be read (\(failure?.detail ?? "")).")
            return nil
        }
        if canConvert(data) {
            do {
                var more = false
                let png = try toPng(data, moreFrames: &more, media: media)
                if more { warn("\(format): only the first frame or page of the image '\(name)' is read.") }
                return (png, .png)
            } catch let error as RegletError {
                warn("\(format): the image '\(name)' cannot be read (\(error.detail)).")
                return nil
            } catch {
                warn("\(format): the image '\(name)' cannot be read.")
                return nil
            }
        }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return (data, .png) }
        if data.count >= 3, data[0] == 0xFF, data[1] == 0xD8, data[2] == 0xFF { return (data, .jpeg) }
        if declared == .svg { return (data, .svg) }
        warn("\(format): the image '\(name)' is not in a format that can be read.")
        return nil
    }

    /// The image as RGBA, 4 bytes a pixel, rows from the top.
    package struct Raster {
        package let width: Int
        package let height: Int
        package let pixels: [UInt8]
        package let hasAlpha: Bool
        package let moreFrames: Bool
    }

    private enum Format { case bmp, gif, tiff }

    private static func detect(_ data: [UInt8]) -> Format? {
        if data.count >= 14, data[0] == 0x42, data[1] == 0x4D { return .bmp }
        if data.count >= 6, data.starts(with: Array("GIF87a".utf8)) || data.starts(with: Array("GIF89a".utf8)) { return .gif }
        if data.count >= 8, data.starts(with: [0x49, 0x49, 0x2A, 0x00]) || data.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return .tiff }
        return nil
    }

    package static func decode(_ data: [UInt8], media: ReaderGuard.MediaBudget? = nil) throws -> Raster {
        do {
            switch detect(data) {
            case .bmp: return try BmpDecoder.decode(Bytes(data), media)
            case .gif: return try GifDecoder.decode(Bytes(data), media)
            case .tiff: return try TiffDecoder.decode(Bytes(data, little: data[0] == 0x49), media)
            case nil: throw RegletError.image("The image is not a BMP, GIF or TIFF file.")
            }
        } catch let error as RegletError {
            // Inflate and other validation errors of the image data (as .NET maps ZLibException and the rest).
            if case .image = error { throw error }
            throw RegletError.image("The image is damaged: \(error.detail)")
        }
    }

    /// The RGBA buffer, after checking the size against the pixel limit and the document's budget.
    static func allocate(_ width: Int, _ height: Int, _ media: ReaderGuard.MediaBudget?) throws -> [UInt8] {
        guard width > 0, height > 0 else { throw RegletError.image("The image has no size.") }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixels <= ResourceLimits.default.maxImagePixels else {
            throw RegletError.image("The image has \(width) × \(height) pixels, more than the limit of \(ResourceLimits.default.maxImagePixels).")
        }
        try media?.chargePixels(pixels)
        return [UInt8](repeating: 0, count: pixels * 4)
    }
}

extension RegletError {
    /// The message without the "Reglet:" prefix of `description`.
    fileprivate var detail: String {
        switch self {
        case let .invalidArgument(message), let .image(message), let .validation(message), let .unsupported(message),
            let .write(message), let .font(message), let .invalidXmlCharacter(message), let .formula(message):
            return message
        }
    }
}

/// Checked reads of foreign bytes.
/// A slice indexed from 0, without copying it.
struct Bytes0 {
    let slice: ArraySlice<UInt8>
    init(_ slice: ArraySlice<UInt8>) { self.slice = slice }
    var count: Int { slice.count }
    subscript(index: Int) -> UInt8 { slice[slice.startIndex + index] }
}

struct Bytes {
    let data: [UInt8]
    var little = true

    init(_ data: [UInt8], little: Bool = true) {
        self.data = data
        self.little = little
    }

    var count: Int { data.count }

    func u8(_ i: Int) throws -> UInt8 {
        guard i >= 0, i < data.count else { throw RegletError.image("The image is damaged: the data ends early.") }
        return data[i]
    }

    func u16(_ i: Int) throws -> UInt16 {
        let a = UInt16(try u8(i)), b = UInt16(try u8(i + 1))
        return little ? a | b << 8 : a << 8 | b
    }

    func u32(_ i: Int) throws -> UInt32 {
        let a = UInt32(try u16(i)), b = UInt32(try u16(i + 2))
        return little ? a | b << 16 : a << 16 | b
    }

    func slice(_ start: Int, _ length: Int) throws -> [UInt8] {
        guard start >= 0, length >= 0, start <= data.count - length else {
            throw RegletError.image("The image is damaged: the data ends early.")
        }
        return Array(data[start..<(start + length)])
    }
}

/// Writes 8-bit PNG (greyscale, RGB, with or without alpha); shared by the image conversion and the PDF reader.
package enum PngEncoder {
    private static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    /// RGBA pixels (4 bytes each) as PNG; without alpha the alpha bytes are dropped. The rows are filtered straight
    /// from the RGBA buffer, without a further copy of the pixels.
    package static func encode(width: Int, height: Int, rgba: [UInt8], alpha: Bool) throws -> [UInt8] {
        let channels = alpha ? 4 : 3
        var raw = [UInt8](repeating: 0, count: height * (1 + width * channels))
        var o = 0, i = 0
        rgba.withUnsafeBufferPointer { source in
            for _ in 0..<height {
                raw[o] = 0
                o += 1
                for _ in 0..<width {
                    raw[o] = source[i]
                    raw[o + 1] = source[i + 1]
                    raw[o + 2] = source[i + 2]
                    if alpha { raw[o + 3] = source[i + 3] }
                    o += channels
                    i += 4
                }
            }
        }
        return try png(width, height, alpha ? 6 : 2, raw)
    }

    /// Samples of 1 (grey) or 3 (RGB) components a pixel and an optional alpha plane as PNG.
    package static func encode(width: Int, height: Int, components: Int, samples: [UInt8], alpha: [UInt8]?) throws -> [UInt8] {
        let channels = components + (alpha == nil ? 0 : 1)
        var raw = [UInt8](repeating: 0, count: height * (1 + width * channels))
        var o = 0
        for y in 0..<height {
            raw[o] = 0
            o += 1
            for x in 0..<width {
                for c in 0..<components {
                    raw[o] = samples[(y * width + x) * components + c]
                    o += 1
                }
                if let alpha {
                    raw[o] = alpha[y * width + x]
                    o += 1
                }
            }
        }
        return try png(width, height, components == 1 ? (alpha == nil ? 0 : 4) : (alpha == nil ? 2 : 6), raw)
    }

    private static func png(_ width: Int, _ height: Int, _ colorType: UInt8, _ raw: [UInt8]) throws -> [UInt8] {
        var png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var header = be(UInt32(width)) + be(UInt32(height))
        header += [8, colorType, 0, 0, 0]
        chunk(&png, "IHDR", header)
        chunk(&png, "IDAT", [0x78, 0x9C] + (try DeflateCompressor.compress(raw)) + be(adler32(raw)))
        chunk(&png, "IEND", [])
        return png
    }

    private static func be(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }

    private static func adler32(_ data: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        for value in data {
            a = (a &+ UInt32(value)) % 65521
            b = (b &+ a) % 65521
        }
        return (b << 16) | a
    }

    private static func chunk(_ output: inout [UInt8], _ type: String, _ data: [UInt8]) {
        output += be(UInt32(data.count))
        let typed = Array(type.utf8) + data
        output += typed
        var crc: UInt32 = 0xFFFFFFFF
        for b in typed { crc = crcTable[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        output += be(crc ^ 0xFFFFFFFF)
    }
}

/// Windows bitmaps: core and info headers up to V5, 1/4/8-bit palettes, 16/24/32 bits, bit fields, RLE4/RLE8.
enum BmpDecoder {
    static func decode(_ data: Bytes, _ media: ReaderGuard.MediaBudget?) throws -> ImageConversion.Raster {
        let pixelOffset = Int(try data.u32(10))
        let headerSize = Int(try data.u32(14))
        var width: Int, height: Int, bitCount: Int
        var compression: UInt32 = 0, colorsUsed: UInt32 = 0
        var paletteEntry = 4
        var red: UInt32 = 0, green: UInt32 = 0, blue: UInt32 = 0, alpha: UInt32 = 0
        if headerSize == 12 {
            width = Int(try data.u16(18))
            height = Int(Int16(bitPattern: try data.u16(20)))
            bitCount = Int(try data.u16(24))
            paletteEntry = 3
        } else if headerSize >= 40 {
            width = Int(Int32(bitPattern: try data.u32(18)))
            height = Int(Int32(bitPattern: try data.u32(22)))
            bitCount = Int(try data.u16(28))
            compression = try data.u32(30)
            colorsUsed = try data.u32(46)
            // Bit fields follow a 40-byte header (3 or, with BI_ALPHABITFIELDS, 4 masks) or are part of a V2+ header.
            if compression == 3 || compression == 6 {
                red = try data.u32(54)
                green = try data.u32(58)
                blue = try data.u32(62)
                alpha = compression == 6 || headerSize >= 56 ? try data.u32(66) : 0
            }
        } else {
            throw RegletError.image("BMP: a header of \(headerSize) bytes is not known.")
        }

        guard width > 0, height != 0, height != Int(Int32.min) else { throw RegletError.image("BMP: the image has no size.") }
        let topDown = height < 0
        height = abs(height)
        let image = Array(data.data[min(pixelOffset, data.count)...])
        let stride = (width * bitCount + 31) / 32 * 4
        // Before the buffer is made: a header alone must not cost a large image (run-length data may be short).
        guard compression == 0 || compression == 1 || compression == 2 || compression == 3 || compression == 6 else {
            throw RegletError.image("BMP: compression \(compression) (embedded JPEG or PNG) is not decoded.")
        }
        if compression != 1 && compression != 2 {
            let (total, overflow) = stride.multipliedReportingOverflow(by: height)
            guard !overflow, total <= image.count else { throw RegletError.image("BMP: the pixel data is shorter than the image.") }
        }
        var pixels = try ImageConversion.allocate(width, height, media)
        var paletteStart = 14 + headerSize
        if headerSize == 40 && compression == 3 { paletteStart += 12 }
        if headerSize == 40 && compression == 6 { paletteStart += 16 }
        var palette: [UInt8] = []
        if bitCount <= 8 {
            let count = colorsUsed > 0 && colorsUsed <= 256 ? Int(colorsUsed) : 1 << bitCount
            let available = max(0, data.count - paletteStart)
            palette = paletteStart < data.count ? try data.slice(paletteStart, min(count * paletteEntry, available)) : []
        }

        func setIndex(_ x: Int, _ y: Int, _ index: Int) {
            let row = topDown ? y : height - 1 - y
            let p = (row * width + x) * 4
            let entry = index * paletteEntry
            if entry + 2 < palette.count {
                pixels[p] = palette[entry + 2]
                pixels[p + 1] = palette[entry + 1]
                pixels[p + 2] = palette[entry]
            }
            pixels[p + 3] = 255
        }

        if compression == 1 || compression == 2 {
            guard bitCount == (compression == 1 ? 8 : 4), !topDown else {
                throw RegletError.image("BMP: run-length compression does not match the bit depth.")
            }
            // Pixels the runs skip stay index 0, as Windows shows them.
            for y in 0..<height { for x in 0..<width { setIndex(x, y, 0) } }
            decodeRle(image, rle8: compression == 1, width: width, height: height, set: setIndex)
            return ImageConversion.Raster(width: width, height: height, pixels: pixels, hasAlpha: false, moreFrames: false)
        }

        guard [1, 2, 4, 8, 16, 24, 32].contains(bitCount) else { throw RegletError.image("BMP: \(bitCount) bits a pixel are not known.") }
        if (bitCount == 16 || bitCount == 32) && compression == 0 {
            (red, green, blue, alpha) = bitCount == 16 ? (0x7C00, 0x03E0, 0x001F, 0) : (0x00FF_0000, 0x0000_FF00, 0x0000_00FF, 0)
        }

        for y in 0..<height {
            let line = y * stride
            let row = topDown ? y : height - 1 - y
            for x in 0..<width {
                switch bitCount {
                case 1, 2, 4, 8:
                    let bit = x * bitCount
                    let index = (Int(image[line + bit / 8]) >> (8 - bitCount - bit % 8)) & ((1 << bitCount) - 1)
                    setIndex(x, y, index)
                case 24:
                    let p = (row * width + x) * 4, s = line + x * 3
                    pixels[p] = image[s + 2]
                    pixels[p + 1] = image[s + 1]
                    pixels[p + 2] = image[s]
                    pixels[p + 3] = 255
                default:
                    let s = line + x * (bitCount / 8)
                    let value = bitCount == 16
                        ? UInt32(image[s]) | UInt32(image[s + 1]) << 8
                        : UInt32(image[s]) | UInt32(image[s + 1]) << 8 | UInt32(image[s + 2]) << 16 | UInt32(image[s + 3]) << 24
                    let p = (row * width + x) * 4
                    pixels[p] = channel(value, red)
                    pixels[p + 1] = channel(value, green)
                    pixels[p + 2] = channel(value, blue)
                    pixels[p + 3] = alpha == 0 ? 255 : channel(value, alpha)
                }
            }
        }
        return ImageConversion.Raster(width: width, height: height, pixels: pixels, hasAlpha: alpha != 0, moreFrames: false)
    }

    /// The value under a bit mask, scaled to 8 bits.
    private static func channel(_ value: UInt32, _ mask: UInt32) -> UInt8 {
        guard mask != 0 else { return 0 }
        let shift = mask.trailingZeroBitCount
        let bits = mask.nonzeroBitCount
        let v = UInt64((value & mask) >> UInt32(shift))
        let maximum = (UInt64(1) << UInt64(min(bits, 31))) - 1
        // A mask with gaps can give more than 8 bits: cut to a byte, as .NET's (byte) does.
        return UInt8(truncatingIfNeeded: bits >= 8 ? v >> UInt64(bits - 8) : v * 255 / maximum)
    }

    private static func decodeRle(_ data: [UInt8], rle8: Bool, width: Int, height: Int, set: (Int, Int, Int) -> Void) {
        var x = 0, y = 0, i = 0
        func put(_ index: Int) {
            if x < width && y < height { set(x, y, index) }
            x += 1
        }
        while i + 1 < data.count && y < height {
            let count = Int(data[i]), value = Int(data[i + 1])
            i += 2
            if count > 0 {
                var n = 0
                while n < count && x < width {
                    put(rle8 ? value : n % 2 == 0 ? value >> 4 : value & 0x0F)
                    n += 1
                }
                continue
            }
            switch value {
            case 0:
                x = 0
                y += 1
            case 1:
                return
            case 2:
                guard i + 1 < data.count else { return }
                x += Int(data[i])
                y += Int(data[i + 1])
                i += 2
            default:
                let bytes = rle8 ? value : (value + 1) / 2
                var n = 0
                while n < value && i + (rle8 ? n : n / 2) < data.count {
                    let b = Int(data[i + (rle8 ? n : n / 2)])
                    put(rle8 ? b : n % 2 == 0 ? b >> 4 : b & 0x0F)
                    n += 1
                }
                i += (bytes + 1) & ~1
            }
        }
    }
}

/// GIF87a/89a: the first frame on the logical screen, with its transparent color; LZW, interlacing.
enum GifDecoder {
    static func decode(_ data: Bytes, _ media: ReaderGuard.MediaBudget?) throws -> ImageConversion.Raster {
        var width = Int(try data.u16(6))
        var height = Int(try data.u16(8))
        let flags = try data.u8(10)
        var position = 13
        var global: [UInt8] = []
        if flags & 0x80 != 0 {
            let size = 3 * (1 << (Int(flags & 7) + 1))
            global = try data.slice(position, size)
            position += size
        }

        var transparent = -1
        while position < data.count {
            let block = try data.u8(position)
            position += 1
            if block == 0x3B { break }
            if block == 0x21 {
                let label = try data.u8(position)
                position += 1
                if label == 0xF9, try data.u8(position) >= 4 {
                    transparent = try data.u8(position + 1) & 1 != 0 ? Int(try data.u8(position + 4)) : -1
                }
                position = skipSubBlocks(data, position)
                continue
            }
            guard block == 0x2C else { throw RegletError.image("GIF: unknown block \(block).") }

            let left = Int(try data.u16(position))
            let top = Int(try data.u16(position + 2))
            let frameWidth = Int(try data.u16(position + 4))
            let frameHeight = Int(try data.u16(position + 6))
            let frameFlags = try data.u8(position + 8)
            position += 9
            // Without a colour table the indices are grey levels (as Pillow shows them).
            var palette = global.isEmpty ? (0..<256).flatMap { [UInt8($0), UInt8($0), UInt8($0)] } : global
            if frameFlags & 0x80 != 0 {
                let size = 3 * (1 << (Int(frameFlags & 7) + 1))
                palette = try data.slice(position, size)
                position += size
            }

            // A screen of 0 × 0 (some encoders) takes the frame's size.
            if width == 0 || height == 0 { (width, height) = (left + frameWidth, top + frameHeight) }
            var pixels = try ImageConversion.allocate(width, height, media)
            guard frameWidth * frameHeight <= ResourceLimits.default.maxImagePixels else {
                throw RegletError.image("GIF: the frame exceeds the pixel limit.")
            }

            let minimum = Int(try data.u8(position))
            position += 1
            let end = skipSubBlocks(data, position)
            // Rows below the screen are not needed (unless interlaced, where they come between visible ones).
            let interlaced = frameFlags & 0x40 != 0
            let neededRows = interlaced ? frameHeight : max(0, min(frameHeight, height - top))
            let indices = try lzw(Array(data.data[min(position, data.count)..<min(end, data.count)]), minimum, frameWidth * neededRows)
            let rows = interlaced ? interlacedRows(frameHeight) : Array(0..<frameHeight)
            var source = 0
            rowLoop: for row in rows {
                for x in 0..<frameWidth {
                    guard source < indices.count else { break rowLoop }
                    let index = Int(indices[source]), px = left + x, py = top + row
                    source += 1
                    if index == transparent || px >= width || py >= height || index * 3 + 2 >= palette.count { continue }
                    let p = (py * width + px) * 4
                    pixels[p] = palette[index * 3]
                    pixels[p + 1] = palette[index * 3 + 1]
                    pixels[p + 2] = palette[index * 3 + 2]
                    pixels[p + 3] = 255
                }
            }

            // The screen outside the frame and the transparent color are see-through.
            let hasAlpha = transparent >= 0 || left > 0 || top > 0 || frameWidth < width || frameHeight < height
            return ImageConversion.Raster(width: width, height: height, pixels: pixels, hasAlpha: hasAlpha,
                                          moreFrames: hasAnotherFrame(data, end))
        }
        throw RegletError.image("GIF: the file has no image.")
    }

    private static func hasAnotherFrame(_ data: Bytes, _ start: Int) -> Bool {
        var position = start
        while position < data.count {
            let block = data.data[position]
            position += 1
            if block == 0x2C { return true }
            guard block == 0x21, position < data.count else { return false }
            position = skipSubBlocks(data, position + 1)
        }
        return false
    }

    private static func skipSubBlocks(_ data: Bytes, _ start: Int) -> Int {
        var position = start
        while position >= 0, position < data.count, data.data[position] != 0 {
            position += Int(data.data[position]) + 1
        }
        return min(position + 1, data.count)
    }

    private static func interlacedRows(_ height: Int) -> [Int] {
        var rows: [Int] = []
        rows.reserveCapacity(height)
        for (start, step) in [(0, 8), (4, 8), (2, 4), (1, 2)] {
            var row = start
            while row < height {
                rows.append(row)
                row += step
            }
        }
        return rows
    }

    /// GIF LZW (codes least significant bit first, in sub-blocks) up to `count` indices.
    private static func lzw(_ blocks: [UInt8], _ minimum: Int, _ count: Int) throws -> [UInt8] {
        guard minimum >= 1, minimum <= 11 else { throw RegletError.image("GIF: the LZW code size is not valid.") }
        // The sub-blocks joined: a length byte before each.
        var bytes: [UInt8] = []
        bytes.reserveCapacity(blocks.count)
        var i = 0
        while i < blocks.count, blocks[i] != 0 {
            let length = Int(blocks[i])
            let take = min(length, blocks.count - i - 1)
            bytes.append(contentsOf: blocks[(i + 1)..<(i + 1 + take)])
            i += length + 1
        }

        var output = [UInt8](repeating: 0, count: count)
        var written = 0
        let clear = 1 << minimum, end = clear + 1
        var size = minimum + 1, next = clear + 2, old = -1, first = 0
        var prefix = [Int](repeating: 0, count: 4096)
        var suffix = [UInt8](repeating: 0, count: 4096)
        var stack = [UInt8](repeating: 0, count: 4097)
        // Codes of a size up to 11 reach beyond a byte: they are cut to one, as .NET's (byte) does.
        for c in 0..<clear { suffix[c] = UInt8(truncatingIfNeeded: c) }
        var bitPosition = 0
        let totalBits = bytes.count * 8
        while written < count && bitPosition + size <= totalBits {
            var code = 0
            for b in 0..<size {
                code |= ((Int(bytes[bitPosition >> 3]) >> (bitPosition & 7)) & 1) << b
                bitPosition += 1
            }
            if code == clear {
                size = minimum + 1
                next = clear + 2
                old = -1
                continue
            }
            if code == end { break }
            if old == -1 {
                guard code < clear else { break }
                output[written] = UInt8(truncatingIfNeeded: code)
                written += 1
                old = code
                first = Int(UInt8(truncatingIfNeeded: code))
                continue
            }
            let incoming = code
            var top = 0
            if code >= next {
                guard code == next else { break }
                stack[top] = UInt8(first)
                top += 1
                code = old
            }
            while code >= clear {
                stack[top] = suffix[code]
                top += 1
                code = prefix[code]
            }
            first = Int(suffix[code])
            stack[top] = UInt8(first)
            top += 1
            while top > 0 && written < count {
                top -= 1
                output[written] = stack[top]
                written += 1
            }
            if next < 4096 {
                prefix[next] = old
                suffix[next] = UInt8(first)
                next += 1
                if next == 1 << size && size < 12 { size += 1 }
            }
            old = incoming
        }
        return output
    }
}

/// Baseline TIFF and the common extensions: the first image, strips or tiles, no/PackBits/LZW/Deflate compression
/// with the horizontal predictor, white- or black-is-zero grey, palette, RGB, CMYK, 1–16 bits, extra alpha samples,
/// fill order and orientation.
enum TiffDecoder {
    private static let usedTags: Set<Int> = [256, 257, 258, 259, 262, 266, 273, 274, 277, 278, 279, 284, 317, 320, 322, 323, 324, 325, 338, 339]

    static func decode(_ data: Bytes, _ media: ReaderGuard.MediaBudget?) throws -> ImageConversion.Raster {
        let ifd = Int(try data.u32(4))
        let count = Int(try data.u16(ifd))
        guard count <= 4096 else { throw RegletError.image("TIFF: the directory has too many entries.") }

        // Only the tags the decoder uses, each once (the first, as libtiff): a directory of many large arrays must
        // not be read whole.
        var tags: [Int: [UInt32]] = [:]
        for i in 0..<count {
            let entry = ifd + 2 + i * 12
            let tag = Int(try data.u16(entry))
            guard usedTags.contains(tag), tags[tag] == nil else { continue }
            let type = try data.u16(entry + 2)
            let values = Int(try data.u32(entry + 4))
            let size: Int
            switch type {
            case 1, 2, 6, 7: size = 1
            case 3, 8: size = 2
            case 4, 9: size = 4
            default: size = 0
            }
            // Offsets and byte counts are 16 or 32 bits wide; of the other tags only as many values as they can mean
            // are kept (8 samples, a colour map of 3 × 65,536): twenty tags of bytes over the whole file took 80 times it.
            let blocks = tag == 273 || tag == 279 || tag == 324 || tag == 325
            guard size > 0, values <= data.count / size, !(blocks && size == 1) else { continue }
            let at = size * values <= 4 ? entry + 8 : Int(try data.u32(entry + 8))
            var array = [UInt32](repeating: 0, count: blocks ? values : min(values, tag == 320 ? 3 << 16 : 8))
            for v in 0..<array.count {
                switch size {
                case 1: array[v] = UInt32(try data.u8(at + v))
                case 2: array[v] = UInt32(try data.u16(at + v * 2))
                default: array[v] = try data.u32(at + v * 4)
                }
            }
            tags[tag] = array
        }

        func one(_ tag: Int, _ fallback: UInt32) -> UInt32 { tags[tag]?.first ?? fallback }
        let more = (try? data.u32(ifd + 2 + count * 12)).map { $0 != 0 } ?? false
        let width = Int(one(256, 0)), height = Int(one(257, 0))
        var pixels = try ImageConversion.allocate(width, height, media)
        let compression = one(259, 1), photometric = one(262, 1)
        let samples = Int(one(277, 1))
        let bits = Int(tags[258]?.first ?? 1)
        let predictor = one(317, 1)
        guard one(284, 1) == 1 else { throw RegletError.image("TIFF: separate planes are not decoded.") }
        guard [1, 2].contains(one(339, 1)), [1, 2, 4, 8, 16].contains(bits), (1...8).contains(samples) else {
            throw RegletError.image("TIFF: \(bits)-bit samples of this format are not decoded.")
        }
        guard [1, 5, 8, 32946, 32773].contains(compression) else {
            throw RegletError.image("TIFF: compression \(compression) (such as JPEG or fax) is not decoded.")
        }
        guard [0, 1, 2, 3, 5].contains(photometric) else {
            throw RegletError.image("TIFF: the colour model \(photometric) is not decoded.")
        }
        let colorSamples = photometric == 2 ? 3 : photometric == 5 ? 4 : 1
        guard samples >= colorSamples else { throw RegletError.image("TIFF: fewer samples than the colour model needs.") }
        let extra = tags[338]?.first ?? (samples > colorSamples ? 2 : 0)
        let hasAlpha = samples > colorSamples && (extra == 1 || extra == 2)
        let colorMap = tags[320]

        // Strips are tiles as wide as the image.
        var blockWidth: Int, blockHeight: Int
        var offsets: [UInt32], counts: [UInt32]
        if let tileOffsets = tags[324] {
            blockWidth = Int(one(322, 0))
            blockHeight = Int(one(323, 0))
            offsets = tileOffsets
            counts = tags[325] ?? []
        } else {
            blockWidth = width
            blockHeight = min(Int(one(278, UInt32(height))), height)
            offsets = tags[273] ?? []
            counts = tags[279] ?? []
        }
        guard blockWidth > 0, blockHeight > 0, !offsets.isEmpty else { throw RegletError.image("TIFF: the image data is not described.") }
        // Without byte counts (as libtiff allows) a strip may run to the end of the file; it is decoded only as far as needed.
        if counts.count < offsets.count {
            // A strip ends where the next one begins, the last at the end of the file.
            let sorted = Array(Set(offsets)).sorted()
            var following: [UInt32: UInt32] = [:]
            for (index, offset) in sorted.enumerated() where index + 1 < sorted.count { following[offset] = sorted[index + 1] }
            counts = offsets.map { offset in following[offset].map { $0 - offset } ?? UInt32(max(0, data.count - Int(offset))) }
        }
        // Tiles may reach past the image to a multiple of 16; far beyond is not an image.
        guard blockWidth <= width + 4096, blockHeight <= height + 4096 else {
            throw RegletError.image("TIFF: the tiles are far larger than the image.")
        }
        guard blockWidth * blockHeight <= ResourceLimits.default.maxImagePixels else {
            throw RegletError.image("TIFF: a strip or tile exceeds the pixel limit.")
        }

        var values = [Int](repeating: 0, count: 8)
        let across = (width + blockWidth - 1) / blockWidth
        let rowBytes = (blockWidth * samples * bits + 7) / 8
        let fillOrder = one(266, 1)
        var copied = 0
        for block in 0..<offsets.count {
            let x0 = block % across * blockWidth, y0 = block / across * blockHeight
            if y0 >= height { break }
            let start = Int(offsets[block])
            guard start < data.count else { continue }
            let length = min(Int(counts[block]), data.count - start)
            // Only the rows inside the image are decoded.
            let rows = min(blockHeight, height - y0)
            // Read in place: strips may share their bytes, and a copy per strip would be quadratic.
            var stored = data.data[start..<(start + length)]
            // Strips may share their bytes: what is copied or decompressed is bounded, or many strips over one long run
            // would be quadratic (packed and LZW data can be read to its end without giving a pixel).
            if fillOrder == 2 || compression != 1 {
                copied += length
                guard copied <= 4 * data.count + 65536 else { throw RegletError.image("TIFF: the strips overlap too much.") }
            }
            if fillOrder == 2 {
                // Bits from least to most significant in each byte.
                stored = ArraySlice(stored.map { reversedBits[Int($0)] })
            }
            var raw = try decompress(stored, compression, rowBytes * rows)
            if predictor == 2 { undoPredictor(&raw, rowBytes, rows, samples, bits, data.little) }

            for y in 0..<rows {
                var x = 0
                while x < blockWidth && x0 + x < width {
                    let p = ((y0 + y) * width + x0 + x) * 4
                    for s in 0..<samples {
                        values[s] = sample(raw, y * rowBytes, x * samples + s, bits, data.little)
                    }
                    // A palette is indexed by the stored value, not by one scaled to 8 bits.
                    if photometric == 3 { values[0] = index(raw, y * rowBytes, x * samples, bits, data.little) }
                    color(values, photometric, bits, colorMap, &pixels, p)
                    if hasAlpha {
                        let a = values[colorSamples]
                        pixels[p + 3] = UInt8(a)
                        // Associated alpha: the colour was multiplied by it.
                        if extra == 1, a > 0, a < 255 {
                            for c in 0..<3 { pixels[p + c] = UInt8(min(255, Int(pixels[p + c]) * 255 / a)) }
                        }
                    }
                    x += 1
                }
            }
        }

        let oriented = orient(pixels, width, height, one(274, 1))
        return ImageConversion.Raster(width: oriented.width, height: oriented.height, pixels: oriented.pixels,
                                      hasAlpha: hasAlpha, moreFrames: more)
    }

    /// The pixels turned upright as the Orientation tag says (1: rows from the top, columns from the left; 2–8 the
    /// mirrored and rotated variants).
    private static func orient(_ pixels: [UInt8], _ width: Int, _ height: Int, _ orientation: UInt32) -> (pixels: [UInt8], width: Int, height: Int) {
        guard orientation >= 2, orientation <= 8 else { return (pixels, width, height) }
        let swap = orientation >= 5
        let outWidth = swap ? height : width, outHeight = swap ? width : height
        var result = [UInt8](repeating: 0, count: pixels.count)
        for y in 0..<height {
            for x in 0..<width {
                // Stored row y, column x is shown at (tx, ty).
                let (tx, ty): (Int, Int)
                switch orientation {
                case 2: (tx, ty) = (width - 1 - x, y)
                case 3: (tx, ty) = (width - 1 - x, height - 1 - y)
                case 4: (tx, ty) = (x, height - 1 - y)
                case 5: (tx, ty) = (y, x)
                case 6: (tx, ty) = (height - 1 - y, x)
                case 7: (tx, ty) = (height - 1 - y, width - 1 - x)
                default: (tx, ty) = (y, width - 1 - x)
                }
                let from = (y * width + x) * 4, to = (ty * outWidth + tx) * 4
                result[to] = pixels[from]
                result[to + 1] = pixels[from + 1]
                result[to + 2] = pixels[from + 2]
                result[to + 3] = pixels[from + 3]
            }
        }
        return (result, outWidth, outHeight)
    }

    /// Sample `index` of a row, scaled to 8 bits.
    private static func sample(_ raw: [UInt8], _ rowStart: Int, _ index: Int, _ bits: Int, _ little: Bool) -> Int {
        let bit = index * bits, at = rowStart + bit / 8
        guard at < raw.count else { return 0 }
        switch bits {
        case 8: return Int(raw[at])
        case 16: return at + 1 < raw.count ? Int(raw[little ? at + 1 : at]) : 0
        default: return ((Int(raw[at]) >> (8 - bits - bit % 8)) & ((1 << bits) - 1)) * 255 / ((1 << bits) - 1)
        }
    }

    /// The stored value of sample `index` of a row (a palette index).
    private static func index(_ raw: [UInt8], _ rowStart: Int, _ index: Int, _ bits: Int, _ little: Bool) -> Int {
        let bit = index * bits, at = rowStart + bit / 8
        guard at < raw.count else { return 0 }
        switch bits {
        case 8: return Int(raw[at])
        case 16:
            guard at + 1 < raw.count else { return 0 }
            return little ? Int(raw[at]) | Int(raw[at + 1]) << 8 : Int(raw[at]) << 8 | Int(raw[at + 1])
        default: return (Int(raw[at]) >> (8 - bits - bit % 8)) & ((1 << bits) - 1)
        }
    }

    /// A pixel from its samples (scaled to 8 bits; for a palette the stored index).
    private static func color(_ values: [Int], _ photometric: UInt32, _ bits: Int, _ colorMap: [UInt32]?, _ pixels: inout [UInt8], _ p: Int) {
        switch photometric {
        case 0, 1:
            let grey = UInt8(photometric == 0 ? 255 - values[0] : values[0])
            pixels[p] = grey
            pixels[p + 1] = grey
            pixels[p + 2] = grey
        case 2:
            pixels[p] = UInt8(values[0])
            pixels[p + 1] = UInt8(values[1])
            pixels[p + 2] = UInt8(values[2])
        case 3:
            let index = values[0], entries = 1 << bits
            if let colorMap, colorMap.count >= 3 * entries, index < entries {
                pixels[p] = UInt8((colorMap[index] >> 8) & 0xFF)
                pixels[p + 1] = UInt8((colorMap[entries + index] >> 8) & 0xFF)
                pixels[p + 2] = UInt8((colorMap[2 * entries + index] >> 8) & 0xFF)
            }
        default:
            let k = values[3]
            pixels[p] = UInt8((255 - values[0]) * (255 - k) / 255)
            pixels[p + 1] = UInt8((255 - values[1]) * (255 - k) / 255)
            pixels[p + 2] = UInt8((255 - values[2]) * (255 - k) / 255)
        }
        pixels[p + 3] = 255
    }

    private static func undoPredictor(_ raw: inout [UInt8], _ rowBytes: Int, _ rows: Int, _ samples: Int, _ bits: Int, _ little: Bool) {
        guard bits == 8 || bits == 16 else { return }
        var row = 0
        while row < rows && (row + 1) * rowBytes <= raw.count {
            let start = row * rowBytes
            if bits == 8 {
                var i = start + samples
                while i < start + rowBytes {
                    raw[i] = raw[i] &+ raw[i - samples]
                    i += 1
                }
            } else {
                var i = start + samples * 2
                while i + 1 < start + rowBytes {
                    let previous = little ? Int(raw[i - samples * 2]) | Int(raw[i - samples * 2 + 1]) << 8 : Int(raw[i - samples * 2]) << 8 | Int(raw[i - samples * 2 + 1])
                    let current = little ? Int(raw[i]) | Int(raw[i + 1]) << 8 : Int(raw[i]) << 8 | Int(raw[i + 1])
                    let sum = (previous + current) & 0xFFFF
                    if little {
                        raw[i] = UInt8(sum & 0xFF)
                        raw[i + 1] = UInt8(sum >> 8)
                    } else {
                        raw[i] = UInt8(sum >> 8)
                        raw[i + 1] = UInt8(sum & 0xFF)
                    }
                    i += 2
                }
            }
            row += 1
        }
    }

    private static let reversedBits: [UInt8] = (0..<256).map { value in
        var v = UInt8(value), r: UInt8 = 0
        for _ in 0..<8 {
            r = r << 1 | v & 1
            v >>= 1
        }
        return r
    }

    /// One strip or tile, decompressed to `expected` bytes, the rows inside the image (missing bytes stay zero).
    private static func decompress(_ data: ArraySlice<UInt8>, _ compression: UInt32, _ expected: Int) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: expected)
        let base = data.startIndex
        switch compression {
        case 1:
            let n = min(data.count, expected)
            output.replaceSubrange(0..<n, with: data[base..<(base + n)])
        case 32773:
            packBits(data, &output)
        case 5:
            try lzw(data, &output)
        default:
            // zlib: a header of two bytes; a preset dictionary is not part of TIFF's Deflate.
            guard data.count >= 2, data[base] & 0x0F == 8, data[base + 1] & 0x20 == 0 else {
                throw RegletError.image("TIFF: the Deflate data is not a zlib stream without a dictionary.")
            }
            // Inflated in place and only up to the rows that are shown, as .NET reads its stream.
            let inflated = try DeflateInflater.inflate(data[(base + 2)...], limit: expected, stopAtLimit: true)
            let n = min(inflated.count, expected)
            output.replaceSubrange(0..<n, with: inflated[0..<n])
        }
        return output
    }

    private static func packBits(_ slice: ArraySlice<UInt8>, _ output: inout [UInt8]) {
        let data = Bytes0(slice)
        var i = 0, o = 0
        while i < data.count && o < output.count {
            let n = Int(Int8(bitPattern: data[i]))
            i += 1
            if n >= 0 {
                var k = 0
                while k <= n && i < data.count && o < output.count {
                    output[o] = data[i]
                    o += 1
                    i += 1
                    k += 1
                }
            } else if n != -128 && i < data.count {
                let value = data[i]
                i += 1
                var k = 0
                while k < 1 - n && o < output.count {
                    output[o] = value
                    o += 1
                    k += 1
                }
            }
        }
    }

    /// TIFF LZW: codes most significant bit first, 9 to 12 bits, one code early.
    private static func lzw(_ slice: ArraySlice<UInt8>, _ output: inout [UInt8]) throws {
        let data = Bytes0(slice)
        if data.count >= 2, data[0] == 0, data[1] & 1 != 0 {
            throw RegletError.image("TIFF: the old LZW variant is not decoded.")
        }
        var prefix = [Int](repeating: 0, count: 4096)
        var suffix = [UInt8](repeating: 0, count: 4096)
        var stack = [UInt8](repeating: 0, count: 4097)
        for c in 0..<256 { suffix[c] = UInt8(c) }
        var size = 9, next = 258, old = -1, first = 0, o = 0, bit = 0
        let totalBits = data.count * 8
        while o < output.count && bit + size <= totalBits {
            var code = 0
            for _ in 0..<size {
                code = code << 1 | ((Int(data[bit >> 3]) >> (7 - (bit & 7))) & 1)
                bit += 1
            }
            if code == 256 {
                size = 9
                next = 258
                old = -1
                continue
            }
            if code == 257 { break }
            if old == -1 {
                guard code <= 255 else { break }
                output[o] = UInt8(code)
                o += 1
                old = code
                first = code
                continue
            }
            let incoming = code
            var top = 0
            if code >= next {
                guard code == next else { break }
                stack[top] = UInt8(first)
                top += 1
                code = old
            }
            while code > 257 {
                stack[top] = suffix[code]
                top += 1
                code = prefix[code]
            }
            first = Int(suffix[code])
            stack[top] = UInt8(first)
            top += 1
            while top > 0 && o < output.count {
                top -= 1
                output[o] = stack[top]
                o += 1
            }
            if next < 4096 {
                prefix[next] = old
                suffix[next] = UInt8(first)
                next += 1
                if next + 1 == 1 << size && size < 12 { size += 1 }
            }
            old = incoming
        }
    }
}
