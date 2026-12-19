import Foundation
import RegletCore
import RegletPdf

/// Images (ADR-0053 phase 7c), port of the .NET `PdfPagePainter.Images`: image XObjects and inline images in every
/// colour space and bit depth, stencil masks, colour-key, explicit and soft masks, placed and scaled as poppler's Splash
/// does: hard pixel edges from the floor of each corner to one past the floor of the other, box averages where an image
/// shrinks, repeated samples where it grows four times or more, bilinear between, and a rotated image scaled to its
/// bounding box and then sampled at each pixel centre.
extension PdfPagePainter {
    /// The pixels one image may have (a page scanned at 600 dpi has 35 million).
    static let maxImageSamples: Int64 = 50_000_000

    /// The samples (pixels times components) a JPEG may have: its coefficients take two bytes each.
    static let maxJpegSamples: Int64 = 128_000_000

    /// The samples a JPEG 2000 image may have: it takes some 12 bytes each while it is decoded.
    static let maxJpxSamples: Int64 = 64_000_000

    /// The bytes of decoded images one page keeps for images it shows again.
    static let maxImageCacheBytes: Int64 = 256 * 1024 * 1024

    /// Above this a rotated image is not scaled first but sampled straight from its source.
    static let maxScaledSamples: Double = 64 * 1024 * 1024

    /// The longest side of the box a rotated image is scaled to before it is sampled straight from its source.
    static let maxScaledSide: Double = 65_536

    /// An image's samples as RGB (nil for a stencil mask, which paints the fill colour) and alpha.
    final class ImageSource {
        let width: Int
        let height: Int
        let rgb: [UInt8]?
        let alpha: [UInt8]?
        let smooth: Bool

        init(_ width: Int, _ height: Int, _ rgb: [UInt8]?, _ alpha: [UInt8]?, smooth: Bool) {
            self.width = width
            self.height = height
            self.rgb = rgb
            self.alpha = alpha
            self.smooth = smooth
        }

        var bytes: Int64 { Int64(rgb?.count ?? 0) + Int64(alpha?.count ?? 0) }
    }

    func drawImageXObject(_ stream: PdfStreamValue, _ resources: PdfDictionary?) throws {
        try drawImage(stream.dictionary, stream.raw, resources, cacheKey: stream.dictionary)
    }

    /// BI … ID … EI: the dictionary with its abbreviations spelled out, the data up to EI.
    func drawInlineImage(_ content: [UInt8], _ parser: PdfObjectParser, _ resources: PdfDictionary?) throws {
        let dictionaryStart = parser.pos
        let id = Self.findOperator(content, UInt8(ascii: "I"), UInt8(ascii: "D"), dictionaryStart)
        guard id >= 0 else {
            parser.resetTo(content.count)
            return
        }

        var entries: [String: PdfValue] = [:]
        let reader = PdfObjectParser(PdfLexer(Array(content[dictionaryStart..<id])))
        while entries.count < 64 && reader.peek(0).kind == .name {
            guard case let .name(key) = try reader.parseValue() else { break }
            if reader.peek(0).kind == .endOfFile || reader.peek(0).kind == .keyword { break }
            entries[Self.abbreviated(key)] = try reader.parseValue()
        }

        let image = PdfDictionary(entries)

        // One white-space byte follows ID. Unfiltered data has a known length; filtered data runs to EI.
        let start = min(id + 3, content.count)
        var searchFrom = start
        if image["Filter"] == nil, let length = try unfilteredLength(image, resources), length <= Int64(content.count - start) {
            searchFrom = start + Int(length)
        }

        let end = Self.findOperator(content, UInt8(ascii: "E"), UInt8(ascii: "I"), searchFrom)
        let dataEnd = end < 0 ? content.count : end
        parser.resetTo(end < 0 ? content.count : end + 2)
        try drawImage(image, Array(content[start..<max(dataEnd, start)]), resources, cacheKey: nil)
    }

    static func abbreviated(_ key: String) -> String {
        switch key {
        case "BPC": return "BitsPerComponent"
        case "CS": return "ColorSpace"
        case "D": return "Decode"
        case "DP": return "DecodeParms"
        case "F": return "Filter"
        case "H": return "Height"
        case "IM": return "ImageMask"
        case "I": return "Interpolate"
        case "W": return "Width"
        case "L": return "Length"
        default: return key
        }
    }

    private func unfilteredLength(_ image: PdfDictionary, _ resources: PdfDictionary?) throws -> Int64? {
        let width = try file.integer(image["Width"]) ?? 0
        let height = try file.integer(image["Height"]) ?? 0
        if width < 1 || height < 1 || width > Self.maxImageSamples || height > Self.maxImageSamples { return nil }

        let stencil = try isTrue(image["ImageMask"])
        let bits = try stencil ? 1 : file.integer(image["BitsPerComponent"]) ?? 8
        var components: Int64 = 1
        if !stencil, let space = try imageSpace(image["ColorSpace"], resources) {
            components = space.kind == "Indexed" ? 1 : Int64(space.components)
        }
        return height * ((width * components * min(max(bits, 1), 16) + 7) / 8)
    }

    func isTrue(_ value: PdfValue?) throws -> Bool {
        if case .boolean(true) = try file.resolve(value) { return true }
        return false
    }

    /// A two-letter operator delimited by white space (or the content's end).
    static func findOperator(_ content: [UInt8], _ first: UInt8, _ second: UInt8, _ start: Int) -> Int {
        func isWhite(_ value: UInt8) -> Bool { value == 0 || value == 9 || value == 10 || value == 12 || value == 13 || value == 32 }
        var index = max(start, 0)
        while index + 1 < content.count {
            if content[index] == first && content[index + 1] == second
                && (index == 0 || isWhite(content[index - 1]))
                && (index + 2 >= content.count || isWhite(content[index + 2])) {
                return index
            }
            index += 1
        }
        return -1
    }

    private func drawImage(_ image: PdfDictionary, _ raw: [UInt8], _ resources: PdfDictionary?, cacheKey: PdfDictionary?) throws {
        guard Self.invertible(state.ctm) else { return }

        let source: ImageSource?
        if let cacheKey, let cached = images[ObjectIdentifier(cacheKey)] {
            source = cached.source
        } else {
            source = try readImage(image, raw, resources, masks: true)
            if let cacheKey, imageBytes + (source?.bytes ?? 0) <= Self.maxImageCacheBytes {
                // The dictionary is kept with its image, so that its identifier cannot be reused by another.
                images[ObjectIdentifier(cacheKey)] = (cacheKey, source)
                imageBytes += source?.bytes ?? 0
            }
        }

        guard let source, !stopped else { return }

        // A stencil mask paints the fill colour, or the fill's pattern.
        var color: Color?
        var pattern: PixelSource?
        if source.rgb == nil {
            guard !state.fillSpace.nonMarking else { return }
            if let fill = state.fillColor {
                color = fill
            } else {
                guard let square = unitSquare(), let fillPattern = try patternSource(fill: true, square) else { return }
                pattern = fillPattern
                color = (0, 0, 0)
            }
        }

        if pattern == nil && native {
            spend(Int64(source.width + source.height))
            try flush()
            try vector!.image(width: source.width, height: source.height, rgb: source.rgb, alpha: source.alpha, color: color, state.ctm,
                              opacity: state.fillAlpha, state.vectorClip)
            return
        }

        stencilPattern = pattern
        defer { stencilPattern = nil }
        place(source, color, interpolate: try isTrue(image["Interpolate"]))
    }

    private func imageSpace(_ value: PdfValue?, _ resources: PdfDictionary?) throws -> ColorSpace? {
        guard let value else { return nil }
        if case let .name(name) = try file.resolve(value) { return try space(name, resources) }
        return try space(value, resources, depth: 0)
    }

    /// An image's samples as RGB and alpha, or nil (with a warning) when it cannot be drawn.
    private func readImage(_ image: PdfDictionary, _ raw: [UInt8], _ resources: PdfDictionary?, masks: Bool) throws -> ImageSource? {
        let width = try file.integer(image["Width"]) ?? 0
        let height = try file.integer(image["Height"]) ?? 0
        if width < 1 || height < 1 { return nil }

        // Each side on its own first: their product could overflow.
        if width > Self.maxImageSamples || height > Self.maxImageSamples || width * height > Self.maxImageSamples {
            warn("PDF raster: images of more than 50 million pixels are left out.")
            return nil
        }

        var (w, h) = (Int(width), Int(height))
        spend(Int64(w * h))
        let stencil = try isTrue(image["ImageMask"])
        var space = try stencil ? nil : imageSpace(image["ColorSpace"], resources)
        if space?.kind == "Pattern" { space = .gray }

        // The filters up to the image filter; JPEG, JPEG 2000, JBIG2 and fax images are decoded here.
        var data: [UInt8]
        var jpxAlpha: [UInt8]?
        var bits = try stencil ? 1 : Int(clamping: file.integer(image["BitsPerComponent"]) ?? 8)
        do {
            let filters = PdfFile.buildFilters(image)
            let imageFilter = filters.firstIndex { ["DCTDecode", "DCT", "JPXDecode", "JBIG2Decode", "CCITTFaxDecode", "CCF"].contains($0.name) }
            data = try PdfStreamFilters.decode(raw, imageFilter.map { Array(filters[..<$0]) } ?? filters)
            spend(Int64(data.count))
            switch imageFilter.map({ filters[$0].name }) {
            case "JPXDecode":
                // Decoded as OpenJPEG does it for poppler: the palette applied unless the colour space is Indexed.
                let indexed = space?.kind == "Indexed"
                let (jpx, jpxWork, jpxExceeded) = JpxDecoder.decode(data, palette: !indexed, maxSamples: Self.maxJpxSamples, maxWork: Swift.max(0, Self.maxWork - root.work))
                spend(jpxWork)
                guard let picture = jpx else { throw RegletError.image(jpxExceeded ? "JPEG 2000: the image exceeds a limit." : "JPEG 2000: the image is damaged.") }
                if Int64(picture.components[0].width * picture.components[0].height) > Self.maxImageSamples {
                    warn("PDF raster: images of more than 50 million pixels are left out.")
                    return nil
                }
                let withAlpha = (try file.integer(image["SMaskInData"]) ?? 0) != 0
                let samples = Self.jpxSamples(picture, indexed, withAlpha)
                (data, w, h, jpxAlpha) = (samples.data, samples.width, samples.height, samples.alpha)
                spend(2 * Int64(data.count))
                bits = 8
                if !stencil && (space == nil || (!indexed && space!.components != samples.components)) {
                    space = samples.components == 1 ? .gray : samples.components == 3 ? .rgb : .cmyk
                }
            case "JBIG2Decode":
                // Global segments shared by the images of a document come in their own stream.
                var globals: [UInt8]?
                if case let .stream(shared) = try file.resolve(filters[imageFilter!].params?["JBIG2Globals"]) { globals = try decoded(shared) }
                let (jbig2, jbig2Work) = Jbig2Decoder.decode(
                    data, globals: globals, width: w, height: h, maxPixels: Self.maxImageSamples, maxWork: Swift.max(0, Self.maxWork - root.work))
                spend(jbig2Work)
                guard let jbig2 else { throw RegletError.image("JBIG2: the image exceeds a limit.") }
                data = jbig2
                bits = 1
            case "CCITTFaxDecode", "CCF":
                let parameters = filters[imageFilter!].params
                func parameter(_ key: String, _ fallback: Int64) throws -> Int {
                    Int(min(max(try file.integer(parameters?[key]) ?? fallback, Int64(Int32.min / 2)), Int64(Int32.max / 2)))
                }
                func flag(_ key: String) throws -> Bool {
                    if case let .boolean(value) = try file.resolve(parameters?[key]) { return value }
                    return false
                }

                // Decoded at its own width (the rows run on from there) and cut or widened to the image's; rows the
                // data does not reach stay white. Each pixel may take a few codes.
                let columns = try parameter("Columns", 1728)
                if columns < 1 || Int64(columns) * Int64(h) > 2 * Self.maxImageSamples {
                    throw RegletError.image("CCITT: the row width is out of range.")
                }

                let blackIs1 = try flag("BlackIs1")
                let fax = CcittDecoder.decode(
                    data, k: try parameter("K", 0), columns: columns, rows: h, endOfLine: try flag("EndOfLine"),
                    byteAlign: try flag("EncodedByteAlign"), blackIs1: blackIs1)
                spend(Int64(fax.count) * 32)
                data = columns == w ? fax : Self.repacked(fax, columns, h, w, blackIs1)
                bits = 1
            case "DCTDecode", "DCT":
                let transform = try file.integer(filters[imageFilter!].params?["ColorTransform"])
                let jpeg = try JpegDecoder.decode(
                    data, colorTransform: transform.map { Int(clamping: $0) }, maxSamples: Self.maxJpegSamples, maxPixels: Self.maxImageSamples)
                spend(2 * Int64(jpeg.samples.count))
                data = jpeg.samples
                bits = 8
                if !stencil && (space == nil || (space!.kind != "Indexed" && space!.components != jpeg.components)) {
                    space = jpeg.components == 1 ? .gray : jpeg.components == 3 ? .rgb : .cmyk
                }

                // The JPEG's own size counts (the dictionary's may be wrong); the decoder kept it within the limit.
                (w, h) = (jpeg.width, jpeg.height)
            default:
                break
            }
        } catch RegletError.validation, RegletError.unsupported, RegletError.image {
            warn("PDF raster: an image that cannot be decoded is left out.")
            return nil
        }

        let colorSpace = space ?? .gray
        guard [1, 2, 4, 8, 16].contains(bits) else {
            warn("PDF raster: an image that cannot be decoded is left out.")
            return nil
        }

        let components = stencil || colorSpace.kind == "Indexed" ? 1 : colorSpace.components
        let samples = ImageSamples(data, w, components, bits)
        let decode = try numbers(image["Decode"], 2 * components)

        if stencil {
            // Samples of 0 paint the fill colour, of 1 not (the other way round with Decode [1 0]).
            let inverted = decode != nil && decode![0] > decode![1]
            var stencilAlpha = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    stencilAlpha[y * w + x] = (samples.get(x, y, 0) == 0) != inverted ? 255 : 0
                }
            }
            return ImageSource(w, h, nil, stencilAlpha, smooth: false)
        }

        var rgb = toRgbSamples(samples, h, colorSpace, decode)
        var alpha: [UInt8]?
        if masks {
            alpha = try softMask(image, w, h, &rgb, colorSpace, resources) ?? jpxAlpha
            if alpha == nil { alpha = try explicitMask(image, samples, w, h, components, resources) }
        }
        return ImageSource(w, h, rgb, alpha, smooth: true)
    }

    /// Rows of fax bits of another width laid into the image's rows: cut, or widened with white.
    static func repacked(_ fax: [UInt8], _ columns: Int, _ rows: Int, _ width: Int, _ blackIs1: Bool) -> [UInt8] {
        let (from, to) = ((columns + 7) / 8, (width + 7) / 8)
        var output = [UInt8](repeating: blackIs1 ? 0 : 0xFF, count: to * rows)
        let copied = min(from, to)
        for row in 0..<rows {
            output.replaceSubrange(row * to..<row * to + copied, with: fax[row * from..<row * from + copied])
        }
        return output
    }

    /// A JPEG 2000 image as poppler reads it (JPXStream): 8 bits a component, more bits rounded down by their top bits
    /// (OpenJPEG's `adjustComp`), fewer shifted up, signed ones offset by half the first component's range, palette
    /// indices as they are. A fourth component of an sRGB or sYCC image, the second of two and the last of more than four
    /// is alpha, which poppler's Splash drops; with `/SMaskInData` it is the soft mask here. Unlike poppler, components of
    /// a smaller size are spread over the first's (poppler draws no image) and sYCC is converted to RGB.
    static func jpxSamples(_ image: JpxImage, _ indexed: Bool, _ withAlpha: Bool) -> (data: [UInt8], width: Int, height: Int, components: Int, alpha: [UInt8]?) {
        var components = image.components
        let first = components[0]
        let hasAlpha = ((image.colorSpace == 16 || image.colorSpace == 18) && components.count == 4) || components.count == 2 || components.count > 4
        let count = hasAlpha ? (components.count == 2 ? 1 : components.count == 4 ? 3 : 4) : components.count
        if count == 3 && image.colorSpace == 18 && !indexed {
            components = sycc(components) + components[3...]
        }

        let (width, height) = (first.width, first.height)
        func sample(_ component: JpxComponent, _ x: Int, _ y: Int) -> Int {
            // The component's sample over this pixel of the first, when it is smaller.
            let cx = component.width == width ? x : Swift.min(x * first.dx / component.dx, component.width - 1)
            let cy = component.height == height ? y : Swift.min(y * first.dy / component.dy, component.height - 1)
            var value = Int(component.data[cy * component.width + cx])
            if !indexed {
                value += component.signed ? 1 << (first.precision - 1) : 0
                if component.precision > 8 {
                    let adjust = component.precision - 8
                    value = (value >> adjust) + (value >> (adjust - 1)) % 2
                } else if component.precision < 8 {
                    value <<= 8 - component.precision
                }
            }
            return Swift.min(value, 255)
        }

        var data = [UInt8](repeating: 0, count: width * height * count)
        var alpha: [UInt8]? = hasAlpha && withAlpha ? [UInt8](repeating: 0, count: width * height) : nil
        for y in 0..<height {
            for x in 0..<width {
                let pixel = y * width + x
                for component in 0..<count { data[pixel * count + component] = UInt8(truncatingIfNeeded: sample(components[component], x, y)) }
                if alpha != nil { alpha![pixel] = UInt8(truncatingIfNeeded: sample(components[components.count - 1], x, y)) }
            }
        }
        return (data, width, height, count, alpha)
    }

    /// sYCC converted to RGB as OpenJPEG's tools convert it (colour.c, without upsampling).
    private static func sycc(_ components: [JpxComponent]) -> [JpxComponent] {
        let (luma, blue, red) = (components[0], components[1], components[2])
        let offset = 1 << (luma.precision - 1)
        let top = (1 << luma.precision) - 1
        var (r, g, b) = ([Int32](repeating: 0, count: luma.data.count), [Int32](repeating: 0, count: luma.data.count), [Int32](repeating: 0, count: luma.data.count))
        for y in 0..<luma.height {
            for x in 0..<luma.width {
                let index = y * luma.width + x
                let cb = Int(blue.data[Swift.min(y * luma.dy / blue.dy, blue.height - 1) * blue.width + Swift.min(x * luma.dx / blue.dx, blue.width - 1)]) - offset
                let cr = Int(red.data[Swift.min(y * luma.dy / red.dy, red.height - 1) * red.width + Swift.min(x * luma.dx / red.dx, red.width - 1)]) - offset
                let value = Int(luma.data[index])
                r[index] = Int32(Swift.min(Swift.max(value + Int(1.402 as Float * Float(cr)), 0), top))
                g[index] = Int32(Swift.min(Swift.max(value - Int(0.344 as Float * Float(cb) + 0.714 as Float * Float(cr)), 0), top))
                b[index] = Int32(Swift.min(Swift.max(value + Int(1.772 as Float * Float(cb)), 0), top))
            }
        }
        return [
            JpxComponent(luma.width, luma.height, luma.dx, luma.dy, luma.precision, false, r),
            JpxComponent(luma.width, luma.height, luma.dx, luma.dy, luma.precision, false, g),
            JpxComponent(luma.width, luma.height, luma.dx, luma.dy, luma.precision, false, b),
        ]
    }

    /// The samples of an image's data: rows of whole bytes, components interleaved, 1 to 16 bits each.
    struct ImageSamples {
        let data: [UInt8]
        let width: Int
        let components: Int
        let bits: Int

        // 16-bit samples count by their high byte, as poppler reads them.
        let max: Int
        let rowBytes: Int

        init(_ data: [UInt8], _ width: Int, _ components: Int, _ bits: Int) {
            self.data = data
            self.width = width
            self.components = components
            self.bits = bits
            max = bits == 16 ? 255 : (1 << bits) - 1
            rowBytes = (width * components * bits + 7) / 8
        }

        /// A sample; data cut short reads as 0.
        func get(_ x: Int, _ y: Int, _ component: Int) -> Int {
            let index = x * components + component
            let row = y * rowBytes
            switch bits {
            case 8: return at(row + index)
            case 16: return at(row + 2 * index)
            default:
                let bit = index * bits
                return at(row + bit / 8) >> (8 - bits - bit % 8) & max
            }
        }

        private func at(_ index: Int) -> Int { index < data.count ? Int(data[index]) : 0 }
    }

    private func toRgbSamples(_ samples: ImageSamples, _ height: Int, _ space: ColorSpace, _ decode: [Double]?) -> [UInt8] {
        let components = space.kind == "Indexed" ? 1 : space.components
        let w = samples.width
        var rgb = [UInt8](repeating: 0, count: w * height * 3)
        let max = samples.max
        func decoded(_ raw: Int, _ component: Int) -> Double {
            if let decode { return decode[2 * component] + Double(raw) * (decode[2 * component + 1] - decode[2 * component]) / Double(max) }
            switch space.kind {
            case "Indexed": return Double(raw)
            case "Lab":
                let (low, range) = Self.defaultRange(space, component)
                return low + Double(raw) * range / Double(max)
            default: return Double(raw) / Double(max)
            }
        }

        // One component: a table of every sample value (Indexed, grey, spot colours), unless the image has fewer pixels.
        if components == 1 && w * height > max {
            var table = [UInt8](repeating: 0, count: (max + 1) * 3)
            for raw in 0...max {
                let (r, g, b) = toRgb(space, [decoded(raw, 0)], warn: raw == 0)
                (table[raw * 3], table[raw * 3 + 1], table[raw * 3 + 2]) = (Self.byte(r), Self.byte(g), Self.byte(b))
            }

            for y in 0..<height {
                for x in 0..<w {
                    let at = (y * w + x) * 3
                    let entry = samples.get(x, y, 0) * 3
                    (rgb[at], rgb[at + 1], rgb[at + 2]) = (table[entry], table[entry + 1], table[entry + 2])
                }
            }
            return rgb
        }

        if space.kind == "RGB" || space.kind == "CMYK" {
            // Poppler's lookup of each component as a byte, then RGB copied or CMYK through the matrix and truncated.
            var lookup: [[Int]] = []
            for component in 0..<components {
                lookup.append((0...max).map { raw in
                    let fixedPoint = Int(clamping: Int64(decoded(raw, component) * 65536))
                    return Swift.min(Swift.max(((fixedPoint << 8) - fixedPoint + 0x8000) >> 16, 0), 255)
                })
            }

            for y in 0..<height {
                for x in 0..<w {
                    let at = (y * w + x) * 3
                    if components == 3 {
                        rgb[at] = UInt8(lookup[0][samples.get(x, y, 0)])
                        rgb[at + 1] = UInt8(lookup[1][samples.get(x, y, 1)])
                        rgb[at + 2] = UInt8(lookup[2][samples.get(x, y, 2)])
                        continue
                    }

                    let (r, g, b) = PdfDeviceColors.cmykToRgb(
                        Double(lookup[0][samples.get(x, y, 0)]) / 255, Double(lookup[1][samples.get(x, y, 1)]) / 255,
                        Double(lookup[2][samples.get(x, y, 2)]) / 255, Double(lookup[3][samples.get(x, y, 3)]) / 255)
                    rgb[at] = UInt8(clampToInt(r * 255, 0, 255))
                    rgb[at + 1] = UInt8(clampToInt(g * 255, 0, 255))
                    rgb[at + 2] = UInt8(clampToInt(b * 255, 0, 255))
                }
            }
            return rgb
        }

        // Each pixel converted on its own (Lab, spot colours of many components): a few units a component.
        spend(8 * Int64(w * height * components))
        var values = [Double](repeating: 0, count: components)
        var warned = false
        for y in 0..<height {
            for x in 0..<w {
                for component in 0..<components { values[component] = decoded(samples.get(x, y, component), component) }
                let at = (y * w + x) * 3
                let (r, g, b) = toRgb(space, values, warn: !warned)
                warned = true
                (rgb[at], rgb[at + 1], rgb[at + 2]) = (Self.byte(r), Self.byte(g), Self.byte(b))
            }
        }
        return rgb
    }

    static func byte(_ value: Double) -> UInt8 { UInt8(channel(value) + 0.5) }

    /// The soft mask (/SMask): a grey image whose samples are the alpha, brought to the image's size.
    private func softMask(_ image: PdfDictionary, _ width: Int, _ height: Int, _ rgb: inout [UInt8], _ space: ColorSpace, _ resources: PdfDictionary?) throws -> [UInt8]? {
        guard let stream = try file.getStream(image["SMask"]) else { return nil }
        guard let mask = try readImage(stream.dictionary, stream.raw, resources, masks: false), let grey = mask.rgb else { return nil }
        let alpha = Self.resampled(grey, 3, mask.width, mask.height, width, height)

        // /Matte: the colours were premultiplied with the matte colour; take it out again.
        if let matte = try numbers(stream.dictionary["Matte"], space.kind == "Indexed" ? 1 : space.components) {
            let (mr, mg, mb) = toRgb(space, matte, warn: false)
            let matteRgb = [Self.channel(mr), Self.channel(mg), Self.channel(mb)]
            for pixel in 0..<alpha.count where alpha[pixel] != 0 && alpha[pixel] != 255 {
                for channel in 0..<3 {
                    let at = pixel * 3 + channel
                    let value = (Float(rgb[at]) - matteRgb[channel]) * 255 / Float(alpha[pixel]) + matteRgb[channel]
                    rgb[at] = UInt8(Swift.min(Swift.max(value + 0.5, 0), 255))
                }
            }
        }
        return alpha
    }

    /// A stencil mask (/Mask as a stream) or a colour-key range (/Mask as an array) as alpha.
    private func explicitMask(_ image: PdfDictionary, _ samples: ImageSamples, _ width: Int, _ height: Int, _ components: Int, _ resources: PdfDictionary?) throws -> [UInt8]? {
        let value = image["Mask"]
        if let stream = try file.getStream(value) {
            var entries = stream.dictionary.entries
            entries["ImageMask"] = .boolean(true)
            guard let mask = try readImage(PdfDictionary(entries), stream.raw, resources, masks: false), let stencil = mask.alpha else { return nil }
            return Self.resampled(stencil, 1, mask.width, mask.height, width, height)
        }

        guard let ranges = try file.array(value), ranges.count == 2 * components else { return nil }
        let shift = samples.bits == 16 ? 8 : 0
        var bounds: [Int] = []
        for item in ranges {
            let raw = (try file.integer(item) ?? 0) >> Int64(shift)
            bounds.append(Int(Swift.min(Swift.max(raw, 0), Int64(samples.max))))
        }

        var alpha = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                var inside = true
                var component = 0
                while component < components && inside {
                    let sample = samples.get(x, y, component)
                    inside = sample >= bounds[2 * component] && sample <= bounds[2 * component + 1]
                    component += 1
                }
                alpha[y * width + x] = inside ? 0 : 255
            }
        }
        return alpha
    }

    /// One channel of a plane brought to another size by the nearest sample.
    static func resampled(_ plane: [UInt8], _ stride: Int, _ width: Int, _ height: Int, _ toWidth: Int, _ toHeight: Int) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: toWidth * toHeight)
        for y in 0..<toHeight {
            let row = (y * height / toHeight) * width
            for x in 0..<toWidth { output[y * toWidth + x] = plane[(row + x * width / toWidth) * stride] }
        }
        return output
    }

    /// How one axis of an image maps to its scaled size, for the visible outputs.
    final class AxisMap {
        var start: [Int] = []
        var end: [Int] = []
        var fraction: [Double] = []
        var bilinear = false

        /// Splash's scaling: shrinking takes the source samples a Bresenham step covers; growing repeats each sample for
        /// its step; bilinear accumulates the source position step by step, as Splash's expandRow does. Only the
        /// outputs from `from` on, `count` of them, are mapped.
        static func create(_ source: Int, _ scaled: Int64, _ from: Int64, _ count: Int, _ bilinear: Bool) -> AxisMap {
            let map = AxisMap()
            map.bilinear = bilinear
            map.start = [Int](repeating: 0, count: count)
            map.end = [Int](repeating: 0, count: count)
            let sourceSize = Int64(source)
            if bilinear {
                // Splash accumulates the position from 0; far into a huge image the product stands in.
                map.fraction = [Double](repeating: 0, count: count)
                let step = Double(source) / Double(scaled)
                var position = 0.0
                if from <= 1 << 20 {
                    var skipped: Int64 = 0
                    while skipped < from {
                        position += step
                        skipped += 1
                    }
                } else {
                    position = Double(from) * step
                }

                for index in 0..<count {
                    let whole = position.rounded(.down)
                    map.start[index] = clampToInt(whole, 0, source - 1)
                    map.end[index] = Swift.min(map.start[index] + 1, source - 1)
                    map.fraction[index] = position - whole
                    position += step
                }
                return map
            }

            if scaled < sourceSize {
                let (p, q) = (sourceSize / scaled, sourceSize % scaled)
                for index in 0..<count {
                    let output = from + Int64(index)
                    map.start[index] = Int(output * p + output * q / scaled)
                    map.end[index] = Int((output + 1) * p + (output + 1) * q / scaled)
                }
                return map
            }

            // Growing: sample j fills the outputs from j·p + ⌊j·q/source⌋ on; the first visible one found by division.
            let (pp, qq) = (scaled / sourceSize, scaled % sourceSize)
            func first(_ sample: Int64) -> Int64 { sample * pp + sample * qq / sourceSize }
            var current = Swift.min(Swift.max(from * sourceSize / scaled, 0), sourceSize - 1)
            while current > 0 && first(current) > from { current -= 1 }
            for index in 0..<count {
                while current + 1 < sourceSize && first(current + 1) <= from + Int64(index) { current += 1 }
                map.start[index] = Int(current)
                map.end[index] = Int(current) + 1
            }
            return map
        }
    }

    /// Places the image through the CTM the way Splash does (see the extension's summary).
    private func place(_ source: ImageSource, _ color: Color?, interpolate: Bool) {
        // Splash's image matrix: the unit square, its first row at the top, in device pixels.
        let ctm = state.ctm
        place(source, color, interpolate: interpolate, (ctm.a, ctm.b, -ctm.c, -ctm.d, ctm.c + ctm.e, ctm.d + ctm.f), tiling: false)
    }

    /// Places the image through Splash's image matrix as Splash::drawImage does; for a tiling pattern's image (`tiling`)
    /// upright placements are not interpolated and others are scaled to Splash's size for tiles.
    func place(_ source: ImageSource, _ color: Color?, interpolate: Bool, _ mat: (Double, Double, Double, Double, Double, Double), tiling: Bool) {
        let (ma, mb, mc, md, me, mf) = mat
        let (vx0, vy0, vx1, vy1) = visible()
        guard vx0 < vx1, vy0 < vy1 else { return }

        if ma > 0 && mb == 0 && mc == 0 && md != 0 {
            // Scaling only, perhaps flipped upside down: a box of whole pixels.
            let x0 = me.rounded(.down)
            let x1 = (ma + me).rounded(.down) + 1
            let flip = md < 0
            let y0 = (flip ? md + mf : mf).rounded(.down)
            let y1 = (flip ? mf : md + mf).rounded(.down) + 1
            if x1 - x0 <= Double(Int32.max / 2) && y1 - y0 <= Double(Int32.max / 2) {
                let (pixelsWide, pixelsHigh) = (Int64(x1 - x0), Int64(y1 - y0))
                let (left, top) = (clampToInt(Swift.max(x0, Double(vx0)), vx0, vx1), clampToInt(Swift.max(y0, Double(vy0)), vy0, vy1))
                let (right, bottom) = (clampToInt(Swift.min(x1, Double(vx1)), vx0, vx1), clampToInt(Swift.min(y1, Double(vy1)), vy0, vy1))
                guard left < right, top < bottom else { return }

                // The maps hold the visible pixels only: an image may be zoomed far beyond the page.
                let bilinear = !tiling && Self.bilinear(source, pixelsWide, pixelsHigh, interpolate)
                let firstRow = flip ? Int64(y1 - Double(bottom)) : Int64(Double(top) - y0)
                let columns = AxisMap.create(source.width, pixelsWide, Int64(Double(left) - x0), right - left, bilinear)
                let rows = AxisMap.create(source.height, pixelsHigh, firstRow, bottom - top, bilinear)
                // A bilinear map steps from the image's edge to the first visible pixel (up to 2^20 steps an axis).
                spend(Int64((right - left) + (bottom - top))
                      + (bilinear ? min(Int64(Double(left) - x0), 1 << 20) + min(firstRow, 1 << 20) : 0))
                composite(source, color, left, top, right, bottom) { x, y in
                    let row = flip ? Int64(y1 - 1 - Double(y)) : Int64(Double(y) - y0)
                    return (columns, x - left, rows, Int(row - firstRow))
                }
                return
            }
        }

        // Any other placement: the bounding box, the image scaled to it, each pixel centre mapped back.
        let corners: [(x: Double, y: Double)] = [(me, mf), (ma + me, mb + mf), (mc + me, md + mf), (ma + mc + me, mb + md + mf)]
        let xMin = corners.map(\.x).min()!.rounded(.down)
        let xMax = corners.map(\.x).max()!.rounded(.down) + 1
        let yMin = corners.map(\.y).min()!.rounded(.down)
        let yMax = corners.map(\.y).max()!.rounded(.down) + 1
        let (boxLeft, boxTop) = (clampToInt(Swift.max(xMin, Double(vx0)), vx0, vx1), clampToInt(Swift.max(yMin, Double(vy0)), vy0, vy1))
        let (boxRight, boxBottom) = (clampToInt(Swift.min(xMax, Double(vx1)), vx0, vx1), clampToInt(Swift.min(yMax, Double(vy1)), vy0, vy1))
        guard boxLeft < boxRight, boxTop < boxBottom else { return }

        let (boxWidth, boxHeight) = (xMax - xMin, yMax - yMin)
        var (width, height) = abs(ma) >= abs(mb) ? (boxWidth, boxHeight) : (boxHeight, boxWidth)
        if width <= 1 || height <= 1 || tiling {
            (width, height) = (Swift.max(1, Self.tileScale(ma, mb, mc, md, me, mf)), Swift.max(1, Self.tileScale(mc, md, ma, mb, me, mf, height: true)))
        }
        let direct = width * height > Self.maxScaledSamples || width > Self.maxScaledSide || height > Self.maxScaledSide
        if direct { (width, height) = (Double(source.width), Double(source.height)) }

        let (r00, r01, r10, r11) = (ma / width, mb / width, mc / height, md / height)
        let determinant = r00 * r11 - r01 * r10
        let (i00, i01, i10, i11) = (r11 / determinant, -r01 / determinant, -r10 / determinant, r00 / determinant)
        let scaledWidth = Int64(clampToInt(width, 0, Int(Self.maxScaledSide)))
        let scaledHeight = Int64(clampToInt(height, 0, Int(Self.maxScaledSide)))
        guard scaledWidth > 0, scaledHeight > 0 else { return }
        let smoothScale = !direct && Self.bilinear(source, scaledWidth, scaledHeight, interpolate)
        let columnMap = AxisMap.create(source.width, scaledWidth, 0, Int(scaledWidth), smoothScale)
        let rowMap = AxisMap.create(source.height, scaledHeight, 0, Int(scaledHeight), smoothScale)
        spend(scaledWidth + scaledHeight + Int64(boxBottom - boxTop))

        // Each row from the floor of the quadrilateral's left edge to one past the floor of its right edge, along the
        // row's middle (clamped to the corners, as Splash's sections paint a pixel where an edge only touches the row).
        let (minY, maxY) = (corners.map(\.y).min()!, corners.map(\.y).max()!)
        let outline = [corners[0], corners[1], corners[3], corners[2]]
        var spans = [(from: Int, to: Int)](repeating: (0, 0), count: boxBottom - boxTop)
        for y in boxTop..<boxBottom {
            let middle = Swift.min(Swift.max(Double(y) + 0.5, minY), maxY)
            var (left, right) = (Double.infinity, -Double.infinity)
            for edge in 0..<4 {
                let (a, b) = (outline[edge], outline[(edge + 1) % 4])
                if middle < Swift.min(a.y, b.y) || middle > Swift.max(a.y, b.y) { continue }
                let x = a.y == b.y ? Swift.min(a.x, b.x) : a.x + (middle - a.y) * (b.x - a.x) / (b.y - a.y)
                let far = a.y == b.y ? Swift.max(a.x, b.x) : x
                (left, right) = (Swift.min(left, x), Swift.max(right, far))
            }

            let from = left.isFinite ? left.rounded(.down) : 0
            let to = right.isFinite ? right.rounded(.down) + 1 : 0
            spans[y - boxTop] = (clampToInt(from, boxLeft, boxRight), clampToInt(to, boxLeft, boxRight))
        }

        composite(source, color, boxLeft, boxTop, boxRight, boxBottom) { x, y in
            let span = spans[y - boxTop]
            if x < span.from || x >= span.to { return (columnMap, -1, rowMap, -1) }

            // Mapped back to the scaled image and kept inside it, as Splash does against rounding.
            let (dx, dy) = (Double(x) + 0.5 - me, Double(y) + 0.5 - mf)
            let u = clampToInt((dx * i00 + dy * i10).rounded(.down), 0, Int(scaledWidth) - 1)
            let v = clampToInt((dx * i01 + dy * i11).rounded(.down), 0, Int(scaledHeight) - 1)
            return (columnMap, u, rowMap, v)
        }
    }

    /// Splash's scaled width (or, with `height`, height) of an image too thin to measure by its box, and of a tiling
    /// pattern's: the larger extent of its side along x and y, for the height at least the shear's.
    static func tileScale(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double, height: Bool = false) -> Double {
        func lower(_ value: Double) -> Double { value.rounded(.down) }
        func upper(_ value: Double) -> Double { value.rounded(.down) + 1 }
        var t0 = a >= 0 ? upper(a + e) - lower(e) : upper(e) - lower(a + e)
        var t1 = b >= 0 ? upper(b + f) - lower(f) : upper(f) - lower(b + f)
        if height {
            // Here (a, b) is the image's second column and (c, d) its first: Splash's th terms use mat[0..3] in order.
            let (m0, m1, m2, m3) = (c, d, a, b)
            if abs(m1) >= 1 { t0 = Swift.max(t0, m2 >= 0 ? upper(m2) - lower(m0 * m3 / m1) : upper(m0 * m3 / m1) - lower(m2)) }
            if abs(m0) >= 1 { t1 = Swift.max(t1, m3 >= 0 ? upper(m3) - lower(m1 * m2 / m0) : upper(m1 * m2 / m0) - lower(m3)) }
        }
        return Swift.max(t0, t1)
    }

    /// Whether Splash interpolates: both axes grow, by less than four times (integer quotients), or /Interpolate.
    static func bilinear(_ source: ImageSource, _ scaledWidth: Int64, _ scaledHeight: Int64, _ interpolate: Bool) -> Bool {
        source.smooth && scaledWidth >= Int64(source.width) && scaledHeight >= Int64(source.height)
            && (interpolate || (scaledWidth / Int64(source.width) < 4 && scaledHeight / Int64(source.height) < 4))
    }

    /// The pixels the page and the clip box leave visible.
    private func visible() -> (Int, Int, Int, Int) {
        var (x0, y0, x1, y1) = (0, 0, width, height)
        if let clip = state.clipBox {
            x0 = Swift.max(x0, clampToInt(Swift.min(Swift.max(clip.x0, 0), Double(width)).rounded(.down), 0, width))
            y0 = Swift.max(y0, clampToInt(Swift.min(Swift.max(clip.y0, 0), Double(height)).rounded(.down), 0, height))
            x1 = Swift.min(x1, clampToInt(Swift.min(Swift.max(clip.x1, 0), Double(width)).rounded(.up), 0, width))
            y1 = Swift.min(y1, clampToInt(Swift.min(Swift.max(clip.y1, 0), Double(height)).rounded(.up), 0, height))
        }
        return (x0, y0, x1, y1)
    }

    /// The image's unit square on the device, cut by the clip's box (poppler clips a stencil's pattern to it).
    private func unitSquare() -> Box? {
        let ctm = state.ctm
        let corners = [ctm.apply(0, 0), ctm.apply(1, 0), ctm.apply(0, 1), ctm.apply(1, 1)]
        return clipBounds((corners.map(\.x).min()!, corners.map(\.y).min()!, corners.map(\.x).max()!, corners.map(\.y).max()!))
    }

    /// Splash's anti-aliasing shapes: a share of the 16 samples of a pixel to the power 1.5, as a byte.
    static let aaGamma: [Int] = (0...16).map { Int((pow(Double($0) / 16, 1.5) * 255 + 0.5).rounded(.down)) }

    /// Paints the box's pixels with the image's values where `locate` finds a scaled pixel: the average of the source
    /// samples it covers (the sum times ⌊2²³/n⌋, shifted back), or the bilinear value, over the page through the clip
    /// and the fill opacity.
    private func composite(
        _ source: ImageSource, _ color: Color?, _ left: Int, _ top: Int, _ right: Int, _ bottom: Int,
        _ locate: (Int, Int) -> (AxisMap, Int, AxisMap, Int)
    ) {
        // Splash's pipe: the fill opacity as a rounded byte, the sample's alpha and the clip as its shape.
        let opacity = Int((min(max(state.fillAlpha, 0), 1) * 255 + 0.5).rounded(.down))
        guard opacity > 0 else { return }

        // A clip box clips an image by whole rows, and across by quarter-pixel samples with Splash's gamma of 1.5.
        var columnShape: [Int]?
        if let clipBox = state.clipBox {
            let (first, last) = ((clipBox.x0 * 4).rounded(.down), (clipBox.x1 * 4).rounded(.down))
            var shapes = [Int](repeating: 0, count: right - left)
            for x in left..<right {
                let kept = Swift.min(Swift.max(Swift.min(last, 4.0 * Double(x) + 3) - Swift.max(first, 4.0 * Double(x)) + 1, 0), 4)
                shapes[x - left] = Self.aaGamma[Int(kept) * 4]
            }
            columnShape = shapes
        }

        let mask = state.clipMask
        let (red, green, blue) = color.map { (Int(Self.channel($0.r) + 0.5), Int(Self.channel($0.g) + 0.5), Int(Self.channel($0.b) + 0.5)) } ?? (0, 0, 0)
        // The samples as buffers once: binding the optional arrays per sample costs a retain each in debug builds.
        let hasRgb = source.rgb != nil
        let hasAlpha = source.alpha != nil
        let rgbData = source.rgb ?? []
        let alphaData = source.alpha ?? []
        let sourceWidth = source.width
        var work: Int64 = 0
        var y = top
        rgbData.withUnsafeBufferPointer { rgb in alphaData.withUnsafeBufferPointer { alpha in
            while y < bottom && !stopped {
                pixels.withUnsafeMutableBufferPointer { pixels in self.alpha.withUnsafeMutableBufferPointer { pageAlpha in
                    for x in left..<right {
                        let (columns, column, rows, row) = locate(x, y)
                        if column < 0 || row < 0 { continue }

                        var clipShape = columnShape?[x - left] ?? 255
                        if let mask { clipShape = Self.div255(clipShape * Int(mask.at(x, y))) }
                        if clipShape <= 0 { continue }

                        var values = (0, 0, 0, 255)
                        if columns.bilinear {
                            work += 4
                            values = Self.interpolate(source, columns, column, rows, row)
                        } else {
                            let (c0, c1, r0, r1) = (columns.start[column], columns.end[column], rows.start[row], rows.end[row])
                            let count = (c1 - c0) * (r1 - r0)
                            work += Int64(count)
                            var (sumR, sumG, sumB, sumA) = (0, 0, 0, 0)
                            for sy in r0..<r1 {
                                for sx in c0..<c1 {
                                    let at = sy * sourceWidth + sx
                                    if hasRgb {
                                        sumR += Int(rgb[at * 3])
                                        sumG += Int(rgb[at * 3 + 1])
                                        sumB += Int(rgb[at * 3 + 2])
                                    }
                                    sumA += hasAlpha ? Int(alpha[at]) : 255
                                }
                            }

                            let d = (1 << 23) / Swift.max(count, 1)
                            // Without an alpha channel there is nothing to average (the sum's truncation would make it 254). A
                            // stencil mask averages its 0s and 1s as Splash's scaleMask does, which keeps full coverage at 255.
                            let coverage = !hasAlpha ? 255 : !hasRgb ? (sumA / 255 * ((255 << 23) / Swift.max(count, 1))) >> 23 : (sumA * d) >> 23
                            values = ((sumR * d) >> 23, (sumG * d) >> 23, (sumB * d) >> 23, coverage)
                        }

                        // The shape a knockout group knocks out by (there even a transparent pixel clears what is under it).
                        var pixelShape = Self.div255(values.3 * clipShape)
                        var a = Self.div255(opacity * pixelShape)
                        let knocksOut = self.knockout != nil
                        if a <= 0 && (!knocksOut || pixelShape <= 0) { continue }
                        var (r, g, b) = hasRgb ? (values.0, values.1, values.2) : (red, green, blue)
                        if !hasRgb, let pattern = self.stencilPattern {
                            work += 4
                            let value = pattern.get(x, y)
                            if value.alpha < 255 { (a, pixelShape) = (Self.div255(a * value.alpha), Self.div255(pixelShape * value.alpha)) }
                            if a <= 0 && (!knocksOut || pixelShape <= 0) { continue }
                            (r, g, b) = (value.r, value.g, value.b)
                        }
                        self.put(pixels, pageAlpha, x, y, a, r, g, b, shape: pixelShape)
                    }
                } }

                spend(Int64(right - left) + work)
                work = 0
                y += 1
            }
        } }
    }

    /// Splash's bilinear value: each of the two source rows expanded across (truncated), then blended down (truncated).
    static func interpolate(_ source: ImageSource, _ columns: AxisMap, _ column: Int, _ rows: AxisMap, _ row: Int) -> (Int, Int, Int, Int) {
        let (c0, c1, fx) = (columns.start[column], columns.end[column], columns.fraction[column])
        let (r0, r1, fy) = (rows.start[row], rows.end[row], rows.fraction[row])
        let width = source.width
        var result = [0, 0, 0, 0]
        for channel in 0..<4 {
            func at(_ y: Int, _ x: Int) -> Double {
                let index = y * width + x
                if channel < 3 { return Double(source.rgb.map { $0[index * 3 + channel] } ?? 0) }
                return Double(source.alpha.map { $0[index] } ?? 255)
            }

            let upper = Int(at(r0, c0) * (1.0 - fx) + at(r0, c1) * fx)
            let lower = Int(at(r1, c0) * (1.0 - fx) + at(r1, c1) * fx)
            result[channel] = Int(Double(upper) * (1.0 - fy) + Double(lower) * fy)
        }
        return (result[0], result[1], result[2], result[3])
    }
}
