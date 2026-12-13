import Foundation
import RegletCore
import RegletPdf

/// Transparency (ADR-0053 phase 7c, third step), port of the .NET `PdfPagePainter.Transparency`: blend modes, soft masks
/// in the graphics state and transparency groups, as poppler's Splash composes them (its pipe, blend functions,
/// `beginTransparencyGroup`, `setSoftMask` and `composite`): a group is drawn into a buffer of its box's pixels,
/// unclipped within it, then laid onto the page through the clip, its opacity, blend mode and soft mask; a soft mask is
/// the luminosity or alpha of its group.
extension PdfPagePainter {
    /// The blend modes by number (ISO 32000-1, 11.3.5); 0 is Normal.
    static let blendModes = [
        "Normal", "Multiply", "Screen", "Overlay", "Darken", "Lighten", "ColorDodge", "ColorBurn", "HardLight", "SoftLight",
        "Difference", "Exclusion", "Hue", "Saturation", "Color", "Luminosity",
    ]

    /// A soft mask of the graphics state over the page: its values within a box, `fill` outside it.
    final class StateMask {
        let left: Int, top: Int, width: Int, height: Int
        let data: [UInt8]
        let fill: UInt8

        init(_ left: Int, _ top: Int, _ width: Int, _ height: Int, _ data: [UInt8], _ fill: UInt8) {
            (self.left, self.top, self.width, self.height, self.data, self.fill) = (left, top, width, height, data, fill)
        }

        func at(_ x: Int, _ y: Int) -> Int {
            x >= left && x < left + width && y >= top && y < top + height ? Int(data[(y - top) * width + (x - left)]) : Int(fill)
        }
    }

    /// An ExtGState's blend mode as poppler reads it: a known name, or the first known name of an array (else Normal).
    /// An array is read once a page (it may hold many names), remembered by its ExtGState.
    func blendMode(_ graphics: PdfDictionary) throws -> Int? {
        switch try file.resolve(graphics["BM"]) {
        case let .name(name):
            return name == "Compatible" ? 0 : Self.blendModes.firstIndex(of: name)
        case let .array(items):
            if let known = blendArrays[ObjectIdentifier(graphics)] { return known.mode }
            spend(Int64(items.count))
            var mode: Int? = 0
            for item in items {
                guard case let .name(entry) = try file.resolve(item) else {
                    mode = nil
                    break
                }
                if entry == "Compatible" || Self.blendModes.contains(entry) {
                    mode = Self.blendModes.firstIndex(of: entry) ?? 0
                    break
                }
            }
            blendArrays[ObjectIdentifier(graphics)] = (graphics, mode)
            return mode
        default:
            return nil
        }
    }

    /// Splash's pipe for one pixel of the buffer being drawn into, at page coordinates: the fast way when nothing of
    /// transparency is in force, else the general one (the soft mask applied to the source alpha).
    /// `shape` is the pixel's coverage without opacity or soft mask, which a knockout group knocks out by.
    @inline(__always)
    func put(
        _ pixels: UnsafeMutableBufferPointer<UInt8>, _ alpha: UnsafeMutableBufferPointer<UInt8>, _ x: Int, _ y: Int,
        _ source: Int, _ red: Int, _ green: Int, _ blue: Int, shape: Int = 255
    ) {
        guard x >= bufferLeft, y >= bufferTop, x < bufferLeft + bufferWidth, y < bufferTop + bufferHeight else { return }
        if vector != nil { mark(x, y) }
        let pixel = (y - bufferTop) * bufferWidth + (x - bufferLeft)
        if state.blend == 0 && state.softMask == nil && alpha0 == nil && knockout == nil {
            Self.put(pixels, alpha, pixel, source, red, green, blue)
            return
        }

        let masked = state.softMask.map { Self.div255(source * $0.at(x, y)) } ?? source
        if masked > 0 || (knockout != nil && shape > 0) { putGeneral(pixels, alpha, pixel, masked, red, green, blue, shape: shape, x: x, y: y) }
    }

    /// A buffer's colours by page coordinates.
    struct Backdrop {
        let pixels: [UInt8], left: Int, top: Int, width: Int
    }

    /// Splash's general pipe for one pixel, the source alpha final (soft mask applied): the blend mode against what is
    /// there, and within a non-isolated group the alpha of what lies under the group (alphaI and alphaIm1).
    func putGeneral(
        _ pixels: UnsafeMutableBufferPointer<UInt8>, _ alpha: UnsafeMutableBufferPointer<UInt8>, _ pixel: Int,
        _ aSrc: Int, _ red: Int, _ green: Int, _ blue: Int, shape: Int, x: Int, y: Int
    ) {
        let at = pixel * 3
        let (dr, dg, db) = (Int(pixels[at]), Int(pixels[at + 1]), Int(pixels[at + 2]))
        var (kr, kg, kb) = (dr, dg, db)
        let aDest = Int(alpha[pixel])
        let aResult: Int
        var alphaI: Int, alphaIm1: Int
        if let back = knockout {
            // Knockout: what the group drew here gives way by the element's shape; blending is against the backdrop.
            aResult = min(255, aSrc + Self.div255(aDest * (255 - shape)))
            let from = ((y - back.top) * back.width + (x - back.left)) * 3
            (kr, kg, kb) = (Int(back.pixels[from]), Int(back.pixels[from + 1]), Int(back.pixels[from + 2]))
            if let under = alpha0 {
                let a0 = Int(under[pixel])
                (alphaI, alphaIm1) = (aResult + a0 - Self.div255(aResult * a0), a0)
            } else {
                (alphaI, alphaIm1) = (aResult, 0)
            }
        } else {
            aResult = aSrc + aDest - Self.div255(aSrc * aDest)
            (alphaI, alphaIm1) = (aResult, aDest)
            if let under = alpha0 {
                let a0 = Int(under[pixel])
                alphaI = aResult + a0 - Self.div255(aResult * a0)
                alphaIm1 = a0 + aDest - Self.div255(a0 * aDest)
            }
        }

        if alphaI == 0 {
            (pixels[at], pixels[at + 1], pixels[at + 2]) = (0, 0, 0)
        } else if state.blend == 0 {
            pixels[at] = UInt8(((alphaI - aSrc) * dr + aSrc * red) / alphaI)
            pixels[at + 1] = UInt8(((alphaI - aSrc) * dg + aSrc * green) / alphaI)
            pixels[at + 2] = UInt8(((alphaI - aSrc) * db + aSrc * blue) / alphaI)
        } else {
            let (br, bg, bb) = Self.blend(state.blend, red, green, blue, kr, kg, kb)
            func mixed(_ dest: Int, _ src: Int, _ blended: Int) -> UInt8 {
                // As Splash: aSrc times the mix, then divided by 255 (not the mix divided first).
                let mix = (255 - alphaIm1) * src + alphaIm1 * blended
                return UInt8(((alphaI - aSrc) * dest + aSrc * mix / 255) / alphaI)
            }
            (pixels[at], pixels[at + 1], pixels[at + 2]) = (mixed(dr, red, br), mixed(dg, green, bg), mixed(db, blue, bb))
        }

        alpha[pixel] = UInt8(aResult)
    }

    /// A blend mode's colour of a source over a destination, as poppler's `splashOutBlend` functions compute it.
    static func blend(_ mode: Int, _ sr: Int, _ sg: Int, _ sb: Int, _ dr: Int, _ dg: Int, _ db: Int) -> (Int, Int, Int) {
        switch mode {
        case 12:
            let (r, g, b) = setSaturation(sr, sg, sb, saturation(dr, dg, db))
            return setLuminosity(r, g, b, luminosity(dr, dg, db))
        case 13:
            let (r, g, b) = setSaturation(dr, dg, db, saturation(sr, sg, sb))
            return setLuminosity(r, g, b, luminosity(dr, dg, db))
        case 14:
            return setLuminosity(sr, sg, sb, luminosity(dr, dg, db))
        case 15:
            return setLuminosity(dr, dg, db, luminosity(sr, sg, sb))
        default:
            return (separable(mode, sr, dr), separable(mode, sg, dg), separable(mode, sb, db))
        }
    }

    static func separable(_ mode: Int, _ src: Int, _ dest: Int) -> Int {
        switch mode {
        case 1: return dest * src / 255
        case 2: return dest + src - dest * src / 255
        case 3: return dest < 0x80 ? src * 2 * dest / 255 : 255 - 2 * ((255 - src) * (255 - dest)) / 255
        case 4: return min(dest, src)
        case 5: return max(dest, src)
        case 6: return src == 255 ? 255 : min(dest * 255 / (255 - src), 255)
        case 7:
            if src == 0 { return 0 }
            let burn = (255 - dest) * 255 / src
            return burn <= 255 ? 255 - burn : 0
        case 8: return src < 0x80 ? dest * 2 * src / 255 : 255 - 2 * ((255 - dest) * (255 - src)) / 255
        case 9:
            if src < 0x80 { return dest - (255 - 2 * src) * dest * (255 - dest) / (255 * 255) }
            let x = dest < 0x40 ? ((16 * dest - 12 * 255) * dest / 255 + 4 * 255) * dest / 255 : Int((255.0 * Double(dest)).squareRoot())
            return dest + (2 * src - 255) * (x - dest) / 255
        case 10: return abs(dest - src)
        case 11: return dest + src - 2 * dest * src / 255
        default: return src
        }
    }

    static func luminosity(_ r: Int, _ g: Int, _ b: Int) -> Int { (r * 77 + g * 151 + b * 28 + 0x80) >> 8 }

    static func saturation(_ r: Int, _ g: Int, _ b: Int) -> Int { max(r, max(g, b)) - min(r, min(g, b)) }

    static func setLuminosity(_ r: Int, _ g: Int, _ b: Int, _ target: Int) -> (Int, Int, Int) {
        let d = target - luminosity(r, g, b)
        let (r, g, b) = (r + d, g + d, b + d)
        let lum = luminosity(r, g, b)
        let (low, high) = (min(r, min(g, b)), max(r, max(g, b)))
        if low < 0 {
            func clip(_ c: Int) -> Int { min(max(lum + (c - lum) * lum / (lum - low), 0), 255) }
            return (clip(r), clip(g), clip(b))
        }
        if high > 255 {
            func clip(_ c: Int) -> Int { min(max(lum + (c - lum) * (255 - lum) / (high - lum), 0), 255) }
            return (clip(r), clip(g), clip(b))
        }
        return (r, g, b)
    }

    /// poppler's `setSat`: the smallest component 0, the largest the saturation, the middle scaled (ties as it sorts them).
    static func setSaturation(_ r: Int, _ g: Int, _ b: Int, _ saturation: Int) -> (Int, Int, Int) {
        var result = [0, 0, 0]
        var (low, lowAt, mid, midAt) = r < g ? (r, 0, g, 1) : (g, 1, r, 0)
        var high: Int, highAt: Int
        if b > mid {
            (high, highAt) = (b, 2)
        } else if b > low {
            (high, highAt, mid, midAt) = (mid, midAt, b, 2)
        } else {
            (high, highAt, mid, midAt, low, lowAt) = (mid, midAt, low, lowAt, b, 2)
        }

        if high > low {
            result[midAt] = min(max((mid - low) * saturation / (high - low), 0), 255)
            result[highAt] = min(max(saturation, 0), 255)
        } else {
            result[midAt] = 0
            result[highAt] = 0
        }
        result[lowAt] = 0
        return (result[0], result[1], result[2])
    }

    /// Whether a form's transparency group needs a buffer of its own, as poppler decides (`checkTransparencyGroup`).
    func needsGroup(_ group: PdfDictionary, _ resources: PdfDictionary?) throws -> Bool {
        if try isTrue(group["I"]) || isTrue(group["K"]) || state.fillAlpha != 1 || state.strokeAlpha != 1 || state.blend != 0 || state.softMask != nil {
            return true
        }

        guard let states = try file.dictionary(resources?["ExtGState"]) else { return false }
        for (_, value) in states.entries {
            spend(1)
            guard let graphics = try file.dictionary(value) else { continue }
            if let mode = try blendMode(graphics), mode > 0 { return true }
            if let fill = try file.number(graphics["ca"]), min(max(fill, 0), 1) != 1 { return true }
            if let stroke = try file.number(graphics["CA"]), min(max(stroke, 0), 1) != 1 { return true }
            if try isTrue(graphics["AIS"]) { return true }
            if let mask = graphics["SMask"], try file.name(mask) != "None" { return true }
        }
        return false
    }

    typealias Area = (x: Int, y: Int, width: Int, height: Int)

    /// The pixels a group's box covers within the buffer being drawn into (the page, or an enclosing group's box), as
    /// poppler's `beginTransparencyGroup` rounds and clamps them.
    func groupBox(_ ctm: Affine, _ box: [Double]) -> Area {
        let corners = [ctm.apply(box[0], box[1]), ctm.apply(box[0], box[3]), ctm.apply(box[2], box[1]), ctm.apply(box[2], box[3])]
        // As .NET's Min and Max: a NaN among the values wins.
        func lowest(_ values: [Double]) -> Double { values.contains { $0.isNaN } ? .nan : values.min()! }
        func highest(_ values: [Double]) -> Double { values.contains { $0.isNaN } ? .nan : values.max()! }
        let (xMin, xMax) = (lowest(corners.map(\.x)), highest(corners.map(\.x)))
        let (yMin, yMax) = (lowest(corners.map(\.y)), highest(corners.map(\.y)))
        let x = clampToInt(min(max(xMin.isNaN ? 0 : xMin, -1e9), 1e9).rounded(.down), bufferLeft, bufferLeft + bufferWidth - 1)
        let y = clampToInt(min(max(yMin.isNaN ? 0 : yMin, -1e9), 1e9).rounded(.down), bufferTop, bufferTop + bufferHeight - 1)
        let right = min(max(xMax.isNaN ? 0 : xMax, -1e9), 1e9).rounded(.up)
        let bottom = min(max(yMax.isNaN ? 0 : yMax, -1e9), 1e9).rounded(.up)
        return (x, y, clampToInt(right - Double(x - 1), 1, bufferLeft + bufferWidth - x), clampToInt(bottom - Double(y - 1), 1, bufferTop + bufferHeight - y))
    }

    /// The buffer being drawn into, to put back after a group.
    struct Surface {
        let pixels: [UInt8], alpha: [UInt8], alpha0: [UInt8]?, knockout: Backdrop?
        let left: Int, top: Int, width: Int, height: Int
    }

    /// Starts a group's buffer over `area`: transparent for an isolated group, else the colours under it with no alpha
    /// of its own (and what lies under kept as alpha0). Nil when the page's memory limit is reached.
    func beginGroup(_ area: Area, isolated: Bool, knockout groupKnocksOut: Bool) -> Surface? {
        let count = area.width * area.height
        let bytes = Int64(count) * (isolated ? 4 : 5)
        guard root.maskBytes + bytes <= Self.maxMaskBytes else {
            warn("PDF raster: transparency past the page's memory limit is drawn without its group.")
            return nil
        }

        root.maskBytes += bytes
        // Everything drawn in a knockout group takes the general pipe; its buffer's pixels once more stand for that (roughly:
        // the cost falls on each pixel drawn, as for non-isolated groups).
        spend(Int64(groupKnocksOut ? 2 * count : count))
        let outer = Surface(pixels: pixels, alpha: alpha, alpha0: alpha0, knockout: knockout, left: bufferLeft, top: bufferTop, width: bufferWidth, height: bufferHeight)
        var groupPixels = [UInt8](repeating: 0, count: count * 3)
        var groupAlpha0: [UInt8]?
        if !isolated {
            // Splash's blitTransparent: the colours under the group; within another non-isolated group, its alpha
            // corrected by what lies under that one (blitCorrectedAlpha).
            var under = [UInt8](repeating: 0, count: count)
            for row in 0..<area.height {
                let from = (area.y + row - bufferTop) * bufferWidth + (area.x - bufferLeft)
                for index in 0..<(area.width * 3) { groupPixels[row * area.width * 3 + index] = pixels[from * 3 + index] }
                for column in 0..<area.width {
                    let below = Int(alpha[from + column])
                    if let outerUnder = alpha0 {
                        let a0 = Int(outerUnder[from + column])
                        under[row * area.width + column] = UInt8(a0 + below - Self.div255(a0 * below))
                    } else {
                        under[row * area.width + column] = UInt8(below)
                    }
                }
            }
            groupAlpha0 = under
        }

        // The buffer under the group stays as it is while the group is drawn, so it serves as the knockout backdrop.
        knockout = groupKnocksOut ? Backdrop(pixels: pixels, left: bufferLeft, top: bufferTop, width: bufferWidth) : nil
        (pixels, alpha, alpha0, bufferLeft, bufferTop, bufferWidth, bufferHeight) = (groupPixels, [UInt8](repeating: 0, count: count), groupAlpha0, area.x, area.y, area.width, area.height)
        surfaces += 1
        return outer
    }

    func endGroup(_ outer: Surface, _ area: Area, isolated: Bool) -> Surface {
        let group = Surface(pixels: pixels, alpha: alpha, alpha0: alpha0, knockout: knockout, left: bufferLeft, top: bufferTop, width: bufferWidth, height: bufferHeight)
        (pixels, alpha, alpha0, knockout, bufferLeft, bufferTop, bufferWidth, bufferHeight) = (outer.pixels, outer.alpha, outer.alpha0, outer.knockout, outer.left, outer.top, outer.width, outer.height)
        root.maskBytes -= Int64(area.width * area.height) * (isolated ? 4 : 5)
        surfaces -= 1
        return group
    }

    /// The state a group's content starts in: the caller's colours and text state, but Normal, opaque, without soft mask,
    /// unclipped within the box, and with the line settings a new Splash starts with (poppler copies only the colours).
    func groupState(_ area: Area) {
        state.lineWidth = 1
        (state.cap, state.join, state.miterLimit) = (0, 0, 10)
        (state.dashes, state.dashPhase) = ([], 0)
        state.blend = 0
        state.fillAlpha = 1
        state.strokeAlpha = 1
        state.softMask = nil
        state.clipBox = (Double(area.x), Double(area.y), Double(area.x + area.width), Double(area.y + area.height))
        state.clipMask = nil
    }

    /// A form that is a transparency group needing its own buffer: drawn there, then laid onto the page.
    func drawGroup(_ form: PdfStreamValue, _ resources: PdfDictionary?, depth: Int) throws -> Bool {
        guard let group = try file.dictionary(form.dictionary["Group"]), try file.name(group["S"]) == "Transparency",
              let box = try numbers(form.dictionary["BBox"], 4), depth < Self.maxFormDepth,
              try needsGroup(group, try file.dictionary(form.dictionary["Resources"])) else { return false }

        let isolated = try isTrue(group["I"])
        let knocksOut = try isTrue(group["K"])
        let outerState = state
        let area = groupBox(state.ctm.after(try matrix(form.dictionary["Matrix"]) ?? .identity), box)
        guard let outer = beginGroup(area, isolated: isolated, knockout: knocksOut) else { return false }

        groupState(area)
        do {
            let adjust = strokeAdjust
            strokeAdjust = false
            defer { strokeAdjust = adjust }
            try drawForm(form, resources, depth: depth, clipToBox: false)
        } catch {
            _ = endGroup(outer, area, isolated: isolated)
            state = outerState
            throw error
        }

        let drawn = endGroup(outer, area, isolated: isolated)
        state = outerState
        composite(drawn, area, nonIsolated: !isolated)
        return true
    }

    /// Splash's `composite`: each pixel of the group the clip lets through, its alpha as shape, with the state's opacity,
    /// soft mask and blend mode; for a non-isolated group the colour under it taken back out first.
    func composite(_ group: Surface, _ area: Area, nonIsolated: Bool) {
        let aInput = Int((state.fillAlpha * 255).rounded(.toNearestOrAwayFromZero))
        let box = state.clipBox
        let mask = state.clipMask
        let softMask = state.softMask
        spend(2 * Int64(area.width * area.height))
        group.pixels.withUnsafeBufferPointer { groupPixels in group.alpha.withUnsafeBufferPointer { groupAlpha in
            pixels.withUnsafeMutableBufferPointer { pixels in alpha.withUnsafeMutableBufferPointer { alpha in
                for y in area.y..<(area.y + area.height) where !stopped {
                    if let clip = box, Double(y + 1) <= clip.y0 || Double(y) >= clip.y1 { continue }
                    for x in area.x..<(area.x + area.width) {
                        if let clip = box, Double(x + 1) <= clip.x0 || Double(x) >= clip.x1 { continue }
                        if let mask, mask.at(x, y) == 0 { continue }
                        let source = (y - area.y) * area.width + (x - area.x)
                        let shape = Int(groupAlpha[source])
                        if shape == 0 || x < bufferLeft || y < bufferTop || x >= bufferLeft + bufferWidth || y >= bufferTop + bufferHeight { continue }

                        let pixel = (y - bufferTop) * bufferWidth + (x - bufferLeft)
                        var (r, g, b) = (Int(groupPixels[source * 3]), Int(groupPixels[source * 3 + 1]), Int(groupPixels[source * 3 + 2]))
                        if nonIsolated {
                            let aDest = Int(alpha[pixel])
                            let t = aDest * 255 / shape - aDest
                            func correct(_ c: Int, _ dest: UInt8) -> Int { min(max(c + (c - Int(dest)) * t / 255, 0), 255) }
                            (r, g, b) = (correct(r, pixels[pixel * 3]), correct(g, pixels[pixel * 3 + 1]), correct(b, pixels[pixel * 3 + 2]))
                        }

                        let aSrc = softMask.map { Self.div255(Self.div255(aInput * $0.at(x, y)) * shape) } ?? Self.div255(aInput * shape)
                        if vector != nil { mark(x, y) }
                        putGeneral(pixels, alpha, pixel, aSrc, r, g, b, shape: shape, x: x, y: y)
                    }
                }
            } }
        } }
    }

    /// An ExtGState's /SMask: its group drawn as poppler's `setSoftMask` does (the luminosity over the backdrop colour
    /// when the group names its colour space, or the alpha), through the transfer function.
    func setSoftMask(_ value: PdfValue, _ resources: PdfDictionary?, depth: Int) throws {
        if try file.name(value) == "None" {
            state.softMask = nil
            return
        }

        guard let dictionary = try file.dictionary(value), let form = try file.getStream(dictionary["G"]),
              let group = try file.dictionary(form.dictionary["Group"]), let box = try numbers(form.dictionary["BBox"], 4) else { return }
        guard depth < Self.maxFormDepth else {
            warn("PDF raster: forms nested more than 16 deep are left out.")
            return
        }

        let alphaMask = try file.name(dictionary["S"]) == "Alpha"
        var transfer: PdfFunction?
        if let transferValue = dictionary["TR"], try !["Identity", "Default"].contains(file.name(transferValue) ?? "") {
            let function = PdfFunction.readAny(file, transferValue, spend: { [unowned self] in self.spend($0) }, cache: root.functionCache)
            transfer = function?.inputs == 1 && function?.outputs == 1 ? function : nil
        }
        let isolated = try isTrue(group["I"])
        var space: ColorSpace?
        if let spaceValue = group["CS"] {
            if case let .name(name) = try file.resolve(spaceValue) { space = try self.space(name, resources) } else { space = try self.space(spaceValue, resources, depth: 0) }
        }

        // A mask drawn again under the same inherited state is the same (a non-isolated group's depends on the page under it).
        if isolated, let known = softMasks[ObjectIdentifier(dictionary)]?.entries {
            spend(Int64(known.count))
            if let same = known.first(where: { $0.resources === resources && sameInherited($0.state, state) }) {
                state.softMask = same.mask
                return
            }
        }

        // The backdrop colour: /BC in the group's space, else that space's initial colour (black).
        var backdrop = space?.initial ?? []
        if let colour = try file.array(dictionary["BC"]), let space {
            backdrop = [Double](repeating: 0, count: max(space.components, 1))
            for index in 0..<min(colour.count, backdrop.count) { backdrop[index] = min(max(try file.number(colour[index]) ?? 0, 0), 1) }
        }

        let area = groupBox(state.ctm.after(try self.matrix(form.dictionary["Matrix"]) ?? .identity), box)
        let count = area.width * area.height
        guard let outer = beginGroup(area, isolated: isolated, knockout: try isTrue(group["K"])) else {
            // Past the memory limit (warned) the mask is not applied, nor kept from before.
            state.softMask = nil
            return
        }

        let outerState = state
        groupState(area)
        do {
            let adjust = strokeAdjust
            strokeAdjust = false
            defer { strokeAdjust = adjust }
            try drawForm(form, resources, depth: depth, clipToBox: false)
        } catch {
            _ = endGroup(outer, area, isolated: isolated)
            state = outerState
            throw error
        }
        let drawn = endGroup(outer, area, isolated: isolated)
        state = outerState

        // Splash's compositeBackground with the backdrop colour, then each pixel's luminosity or alpha.
        let (br, bg, bb) = space.map { Self.byteColor(toRgb($0, backdrop, warn: false)) } ?? (0, 0, 0)
        var data = [UInt8](repeating: 0, count: count)
        spend(2 * Int64(count))
        var output = [0.0]
        for pixel in 0..<count {
            let a = Int(drawn.alpha[pixel])
            var level: Double
            if alphaMask {
                guard transfer != nil else {
                    data[pixel] = UInt8(a)
                    continue
                }
                level = Double(a) / 255
            } else {
                var (r, g, b) = (Int(drawn.pixels[pixel * 3]), Int(drawn.pixels[pixel * 3 + 1]), Int(drawn.pixels[pixel * 3 + 2]))
                if space != nil && a != 255 {
                    (r, g, b) = a == 0 ? (br, bg, bb)
                        : (Self.div255((255 - a) * br + a * r), Self.div255((255 - a) * bg + a * g), Self.div255((255 - a) * bb + a * b))
                }
                level = 0.3 / 255.0 * Double(r) + 0.59 / 255.0 * Double(g) + 0.11 / 255.0 * Double(b)
            }

            if let transfer {
                transfer.evaluate([level], &output)
                level = output[0]
            }
            data[pixel] = UInt8(Int(min(max(level * 255 + 0.5, 0), 255)))
        }

        // Outside the group's box, the backdrop's grey where the group names its space (else none). A mask's memory is
        // not held against the page's mask limit: each of its pixels costs work, which bounds them.
        let fill = space.map { UInt8(Int(min(max(grey($0, backdrop), 0), 1) * 255 + 0.5)) } ?? 0
        let softMask = StateMask(area.x, area.y, area.width, area.height, data, fill)
        state.softMask = softMask
        if isolated {
            let list = softMasks[ObjectIdentifier(dictionary)] ?? (dictionary, [])
            if list.entries.count < 16 { softMasks[ObjectIdentifier(dictionary)] = (list.key, list.entries + [(outerState, resources, softMask)]) }
        }
    }

    /// Whether a mask group would start from the same state: the matrix, colours, patterns and text state it inherits.
    func sameInherited(_ a: GraphicsState, _ b: GraphicsState) -> Bool {
        func same(_ x: PdfValue?, _ y: PdfValue?) -> Bool {
            switch (x, y) {
            case (nil, nil): return true
            case let (.reference(m)?, .reference(n)?): return m == n
            case let (.dictionary(m)?, .dictionary(n)?): return m === n
            case let (.stream(m)?, .stream(n)?): return m.dictionary === n.dictionary
            default: return false
            }
        }
        return Self.sameMatrix(a.ctm, b.ctm) && Self.sameColor(a.fillColor, b.fillColor) && Self.sameColor(a.strokeColor, b.strokeColor)
            && a.fillSpace === b.fillSpace && a.strokeSpace === b.strokeSpace && same(a.fillPattern, b.fillPattern) && same(a.strokePattern, b.strokePattern)
            && Self.sameColor(a.fillPatternColor, b.fillPatternColor) && Self.sameColor(a.strokePatternColor, b.strokePatternColor)
            && Self.sameMatrix(a.patternBase, b.patternBase) && a.font === b.font && a.fontSize == b.fontSize && a.charSpacing == b.charSpacing
            && a.wordSpacing == b.wordSpacing && a.horizontalScale == b.horizontalScale && a.leading == b.leading && a.rise == b.rise && a.render == b.render
    }

    /// A colour's grey as poppler's colour spaces give it (`getGray`).
    func grey(_ space: ColorSpace, _ values: [Double]) -> Double {
        func v(_ index: Int) -> Double { index < values.count ? values[index] : 0 }
        switch space.kind {
        case "Gray": return v(0)
        case "RGB": return 0.3 * v(0) + 0.59 * v(1) + 0.11 * v(2)
        case "CMYK": return 1 - v(3) - 0.3 * v(0) - 0.59 * v(1) - 0.11 * v(2)
        default:
            let color = toRgb(space, values, warn: false)
            return 0.3 * color.r + 0.59 * color.g + 0.11 * color.b
        }
    }
}
