import Foundation
import RegletCore
import RegletPdf

/// Tiling patterns as poppler draws them (Gfx::doTilingPatternFill, SplashOutputDev::tilingPatternFill), port of the .NET
/// `PdfPagePainter.Tiling`. The tiles that cover the clip's box in pattern space are drawn into a layer over the shape's
/// pixels, which the shape's coverage then paints (poppler clips to the shape and draws the tiles). Where the step equals
/// the pattern's box and more than four tiles are needed, one tile is drawn into a bitmap of poppler's size, repeated into
/// an image and placed through Splash's image matrix (copied pixel for pixel where that is upright and unscaled);
/// otherwise each cell is drawn as a form clipped to its box.
extension PdfPagePainter {
    /// poppler's largest tile bitmap (0x800000 pixels) and side (16384).
    static let maxTileSurface: Int64 = 0x800000

    /// The largest image of repeated tiles, in pixels (four bytes each); larger ones are drawn cell by cell.
    static let maxTileImage: Int64 = 16_000_000

    /// A kept tile's key: its pattern, scale and bitmap size.
    struct TileKey: Hashable {
        let pattern: ObjectIdentifier
        let scaleX: Double, scaleY: Double
        let width: Int, height: Int
    }

    /// A tiling pattern over a device box, as poppler fills it.
    /// - Parameters:
    ///   - pattern: pattern space to device space; `inverse` the other way.
    ///   - area: the clip's box as poppler keeps it once the shape clips: the cells are those reaching into it.
    ///   - pixels: the device box the layer covers (a stroke's miters may reach beyond the area).
    ///   - cell: the state a cell drawn as a form starts in (poppler draws it in the filling state).
    func tileSource(_ stream: PdfStreamValue, _ pattern: Affine, _ inverse: Affine, _ color: Color?, _ area: Box, _ pixels: Box, _ cell: () -> GraphicsState) throws -> PixelSource? {
        let dictionary = stream.dictionary
        let paintType = try file.integer(dictionary["PaintType"]) ?? 1
        let box = try numbers(dictionary["BBox"], 4)
        let xStep = abs(try file.number(dictionary["XStep"]) ?? 0)
        let yStep = abs(try file.number(dictionary["YStep"]) ?? 0)
        guard let box, box.allSatisfy(\.isFinite), xStep.isFinite, yStep.isFinite, xStep >= 1e-6, yStep >= 1e-6, paintType != 2 || color != nil else {
            warn("PDF raster: a pattern that cannot be read is left out.")
            return nil
        }

        guard patternDepth < Self.maxPatternDepth else {
            warn("PDF raster: patterns nested more than three deep are left out.")
            return nil
        }

        // The layer: the box's pixels on the page, at least one (a line of no width has an area of none).
        let left = clampToInt(pixels.x0.rounded(.down), 0, width)
        let top = clampToInt(pixels.y0.rounded(.down), 0, height)
        let right = clampToInt(max(pixels.x1.rounded(.up), Double(left + 1)), 0, width)
        let bottom = clampToInt(max(pixels.y1.rounded(.up), Double(top + 1)), 0, height)
        guard right > left, bottom > top else { return nil }

        // The cells that reach into the area, in pattern space (Gfx: the clip box's corners, then the box's extent).
        var (xMin, yMin, xMax, yMax) = (Double.infinity, Double.infinity, -Double.infinity, -Double.infinity)
        for (x, y) in [(area.x0, area.y0), (area.x0, area.y1), (area.x1, area.y0), (area.x1, area.y1)] {
            let (u, v) = inverse.apply(x, y)
            (xMin, yMin, xMax, yMax) = (min(xMin, u), min(yMin, v), max(xMax, u), max(yMax, v))
        }

        func index(_ value: Double) -> Int { value.isNaN ? 0 : Int(min(max(value, -1e9), 1e9)) }
        let (xi0, xi1) = box[0] < box[2]
            ? (index(((xMin - box[2]) / xStep).rounded(.up)), index(((xMax - box[0]) / xStep).rounded(.down)) + 1)
            : (index(((xMin - box[0]) / xStep).rounded(.up)), index(((xMax - box[2]) / xStep).rounded(.down)) + 1)
        let (yi0, yi1) = box[1] < box[3]
            ? (index(((yMin - box[3]) / yStep).rounded(.up)), index(((yMax - box[1]) / yStep).rounded(.down)) + 1)
            : (index(((yMin - box[1]) / yStep).rounded(.up)), index(((yMax - box[3]) / yStep).rounded(.down)) + 1)
        guard xi1 > xi0, yi1 > yi0 else { return nil }

        // The layer counts against the page's memory for masks while it is made (patterns within patterns hold several).
        let (layerWidth, layerHeight) = (right - left, bottom - top)
        let bytes = Int64(layerWidth) * Int64(layerHeight) * 4
        guard root.maskBytes + bytes <= Self.maxMaskBytes else {
            warn("PDF raster: patterns beyond the memory limit for masks are left out.")
            return nil
        }

        root.maskBytes += bytes
        defer { root.maskBytes -= bytes }
        return try lay(stream, pattern, color, (xi0, yi0, xi1, yi1), box, xStep, yStep, (left, top, layerWidth, layerHeight), cell)
    }

    /// Draws the cells into a layer of the given pixels.
    private func lay(_ stream: PdfStreamValue, _ pattern: Affine, _ color: Color?, _ cells: (Int, Int, Int, Int), _ box: [Double], _ xStep: Double, _ yStep: Double,
                     _ pixels: (left: Int, top: Int, width: Int, height: Int), _ cell: () -> GraphicsState) throws -> Layer? {
        let dictionary = stream.dictionary
        let paintType = try file.integer(dictionary["PaintType"]) ?? 1
        let (xi0, yi0, xi1, yi1) = cells
        spend(Int64(pixels.width) * Int64(pixels.height))
        let layer = PdfPagePainter(parent: self, width: pixels.width, height: pixels.height)
        let shift = Affine(a: 1, b: 0, c: 0, d: 1, e: -Double(pixels.left), f: -Double(pixels.top))
        let content = try file.decodeStream(stream)
        let resources = try file.dictionary(dictionary["Resources"])
        let fixedColor = paintType == 2 ? color.map(Self.byteColor) : nil
        let patternMatrix = try matrix(dictionary["Matrix"]) ?? .identity
        if try !tileImage(dictionary, layer, shift, content, resources, pattern, patternMatrix, box, xStep, yStep, cells, fixedColor) {
            // Each cell as a form, clipped to its box, drawn as on the page (poppler draws them there).
            layer.strokeAdjust = strokeAdjust
            let cellBox: Box = (min(box[0], box[2]), min(box[1], box[3]), max(box[0], box[2]), max(box[1], box[3]))
            var yi = yi0
            while yi < yi1 && !stopped {
                var xi = xi0
                while xi < xi1 && !stopped {
                    spend(10_000 + Int64(content.count))
                    let at = Affine(a: 1, b: 0, c: 0, d: 1, e: Double(xi) * xStep, f: Double(yi) * yStep)
                    try layer.runTile(content, resources, shift.after(pattern.after(at)), cellBox, depth: currentDepth + 1, start: cell())
                    xi += 1
                }
                yi += 1
            }

            if let (r, g, b) = fixedColor {
                for pixel in 0..<layer.alpha.count {
                    (layer.pixels[pixel * 3], layer.pixels[pixel * 3 + 1], layer.pixels[pixel * 3 + 2]) = (UInt8(r), UInt8(g), UInt8(b))
                }
            }
        }

        guard !stopped else { return nil }
        let source = Layer(layer.pixels, layer.alpha, pixels.left, pixels.top, pixels.width, pixels.height)
        source.bytes = Int64(pixels.width) * Int64(pixels.height) * 4
        return source
    }

    /// The pattern's matrices multiplied out as poppler's Gfx and tilingPatternFill do: pattern to device through the
    /// current user space (PTM·BTM·CTM⁻¹, then the CTM), and its inverse from PTM·BTM. The rounding matters: a turned page
    /// leaves the pattern's upright matrix with entries a hair from zero, and Splash then places the tiles as a turned
    /// image. Each a·b + c·d is fused as clang contracts it (fma(a, b, c·d)), as the arm64 build of poppler the checks
    /// compare with computes it. Nil where poppler finds a matrix singular.
    static func popplerPattern(_ ptm: Affine, _ btm: Affine, _ ctm: Affine) -> (pattern: Affine, inverse: Affine)? {
        var det = sum(ctm.a, ctm.d, -ctm.b, ctm.c)
        guard abs(det) >= 0.000001 else { return nil }
        det = 1 / det
        let (i0, i1, i2, i3) = (ctm.d * det, -ctm.b * det, -ctm.c * det, ctm.a * det)
        let (i4, i5) = (sum(ctm.c, ctm.f, -ctm.d, ctm.e) * det, sum(ctm.b, ctm.e, -ctm.a, ctm.f) * det)
        let m1 = concat(ptm, btm)
        let (a, b, c, d, e, f) = (m1.a, m1.b, m1.c, m1.d, m1.e, m1.f)
        let m = concat(m1, Affine(a: i0, b: i1, c: i2, d: i3, e: i4, f: i5))
        let pattern = concat(m, ctm)
        let inverseDet = 1 / sum(a, d, -b, c)
        guard inverseDet.isFinite else { return nil }
        let inverse = Affine(a: d * inverseDet, b: -b * inverseDet, c: -c * inverseDet, d: a * inverseDet, e: sum(c, f, -d, e) * inverseDet, f: sum(b, e, -a, f) * inverseDet)
        return (pattern, inverse)
    }

    /// a·b + c·d as clang fuses it: fma(a, b, c·d).
    static func sum(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double { (c * d).addingProduct(a, b) }

    /// poppler's matrix product m·n (m first), fused as `sum`.
    static func concat(_ m: Affine, _ n: Affine) -> Affine {
        Affine(a: sum(m.a, n.a, m.b, n.c), b: sum(m.a, n.b, m.b, n.d), c: sum(m.c, n.a, m.d, n.c), d: sum(m.c, n.b, m.d, n.d),
               e: sum(m.e, n.a, m.f, n.c) + n.e, f: sum(m.e, n.b, m.f, n.d) + n.f)
    }

    /// poppler's tilingPatternFill: one tile drawn into a bitmap and repeated as an image; false where poppler draws the
    /// cells one by one instead (a step other than the box, four tiles or fewer, a tile beyond its size limit).
    private func tileImage(_ dictionary: PdfDictionary, _ layer: PdfPagePainter, _ shift: Affine, _ content: [UInt8], _ resources: PdfDictionary?, _ pattern: Affine,
                           _ patternMatrix: Affine, _ box: [Double], _ xStep: Double, _ yStep: Double, _ cells: (Int, Int, Int, Int), _ fixedColor: (Int, Int, Int)?) throws -> Bool {
        let (width, height) = (box[2] - box[0], box[3] - box[1])
        guard xStep == width, yStep == height else { return false }

        // The pattern's matrix to the device with the box's corner as its origin.
        let (a, b, c, d) = (pattern.a, pattern.b, pattern.c, pattern.d)
        let (e, f) = (Self.sum(box[0], a, box[1], c) + pattern.e, Self.sum(box[0], b, box[1], d) + pattern.f)
        guard a.isFinite, b.isFinite, c.isFinite, d.isFinite, e.isFinite, f.isFinite else { return false }
        let (x0, y0, x1, y1) = cells
        let matE = Self.sum(Double(x0) * xStep, a, Double(y0) * yStep, c) + e
        let matF = Self.sum(Double(x0) * xStep, b, Double(y0) * yStep, d) + f
        var (kx, ky) = abs(b) > abs(a) ? (-b, c - a * d / b) : (a, d - b * c / a)
        let resultWidthValue = abs(kx * width * Double(x1 - x0)).rounded(.up)
        let resultHeightValue = abs(ky * height * Double(y1 - y0)).rounded(.up)
        guard resultWidthValue <= Double(Int32.max), resultHeightValue <= Double(Int32.max) else { return false }
        var (resultWidth, resultHeight) = (Int(resultWidthValue), Int(resultHeightValue))

        // The tile's scale: the pattern matrix's larger entry along each axis at the output's resolution.
        let dpi = root.deviceScale
        var (m0, m3) = (max(abs(patternMatrix.a), abs(patternMatrix.c)) * dpi, max(abs(patternMatrix.b), abs(patternMatrix.d)) * dpi)
        (kx, ky) = (width * m0, height * m3)
        guard abs(kx) <= Double(Int32.max), abs(ky) <= Double(Int32.max) else { return false }
        var (surfaceWidth, surfaceHeight) = (Int(abs(kx).rounded(.up)), Int(abs(ky).rounded(.up)))
        guard surfaceWidth != 0, surfaceHeight != 0 else { return false }

        let sx = Double(resultWidth) / (Double(surfaceWidth) * Double(x1 - x0))
        let sy = Double(resultHeight) / (Double(surfaceHeight) * Double(y1 - y0))
        (m0, m3) = (m0 * sx, m3 * sy)
        (kx, ky) = (width * m0, height * m3)
        var repeatX: Int, repeatY: Int
        if abs(kx) < 1 && abs(ky) < 1 {
            // A tile of less than a pixel: drawn at two pixels and repeated once a cell.
            kx = min(kx, ky)
            ky = 2 / kx
            (m0, m3) = (m0 * ky, m3 * ky)
            (kx, ky) = (width * m0, height * m3)
            guard abs(kx) <= 16384, abs(ky) <= 16384 else { return false }
            (surfaceWidth, surfaceHeight) = (Int(abs(kx).rounded(.up)), Int(abs(ky).rounded(.up)))
            (repeatX, repeatY) = (x1 - x0, y1 - y0)
            while Int64(repeatX) * Int64(repeatY) > Self.maxTileSurface {
                repeatX = repeatX > 1 ? repeatX / 2 : repeatX
                repeatY = repeatY > 1 ? repeatY / 2 : repeatY
            }
        } else {
            guard Int64(surfaceWidth) * Int64(surfaceHeight) <= Self.maxTileSurface else { return false }
            while abs(kx) > 16384 || abs(ky) > 16384 {
                (m0, m3) = (m0 / 2, m3 / 2)
                (kx, ky) = (width * m0, height * m3)
            }
            guard abs(kx) <= 16384, abs(ky) <= 16384 else { return false }
            // The limit again: the size now follows the area filled (a form's matrix included), not the pattern's alone.
            (surfaceWidth, surfaceHeight) = (Int(abs(kx).rounded(.up)), Int(abs(ky).rounded(.up)))
            guard surfaceWidth != 0, surfaceHeight != 0, Int64(surfaceWidth) * Int64(surfaceHeight) <= Self.maxTileSurface else { return false }
            repeatX = resultWidth / surfaceWidth + (resultWidth % surfaceWidth != 0 ? 1 : 0)
            repeatY = resultHeight / surfaceHeight + (resultHeight % surfaceHeight != 0 ? 1 : 0)
            (repeatX, repeatY) = (max(repeatX, x1 - x0), max(repeatY, y1 - y0))
        }

        // The image of repeated tiles, through the pattern's matrix scaled to all of them.
        var (matA, matB, matC, matD) = (width * Double(repeatX) * a, width * Double(repeatX) * b, height * Double(repeatY) * c, height * Double(repeatY) * d)
        guard surfaceWidth != 0, surfaceHeight != 0, Int64(repeatX) * Int64(repeatY) > 4,
              Int64(surfaceWidth) * Int64(repeatX) <= Int64(Int32.max), Int64(surfaceHeight) * Int64(repeatY) <= Int64(Int32.max) else { return false }
        (resultWidth, resultHeight) = (surfaceWidth * repeatX, surfaceHeight * repeatY)
        (kx, ky) = abs(matB) > abs(matA) ? (-matB, matC - matA * matD / matB) : (matA, matD - matB * matC / matA)
        (kx, ky) = (Double(resultWidth) / (abs(kx) + 1), Double(resultHeight) / (abs(ky) + 1))
        (matA, matB, matC, matD) = (matA * kx, matB * kx, matC * ky, matD * ky)
        let fastBlit = matA > 0 && matB == 0 && matC == 0 && matD > 0
        if !fastBlit && Int64(resultWidth) * Int64(resultHeight) > Self.maxTileImage { return false }

        // The tile: pattern space scaled to the bitmap (its rows downwards, as Splash's), the box's corner at its origin;
        // not clipped to the box, as poppler draws it. Kept for the page by its pattern and scale.
        guard let tile = try self.tile(dictionary, content, resources, (m0, m3), box, (surfaceWidth, surfaceHeight)) else { return true }

        if fastBlit {
            // An image whose corner is beyond any page puts nothing on this one.
            guard abs(matE) < 1e9, abs(matF) < 1e9 else { return true }

            // Copied pixel for pixel, tile after tile, from the floor of the image's corner.
            let (originX, originY) = (Int(matE.rounded(.down)) + Int(shift.e), Int(matF.rounded(.down)) + Int(shift.f))
            spend(Int64(repeatX) * Int64(repeatY) + Int64(layer.width) * Int64(layer.height))
            for y in 0..<layer.height where y >= originY && (y - originY) / surfaceHeight < repeatY {
                let ty = (y - originY) % surfaceHeight
                for x in 0..<layer.width where x >= originX && (x - originX) / surfaceWidth < repeatX {
                    let from = ty * surfaceWidth + (x - originX) % surfaceWidth
                    let to = y * layer.width + x
                    layer.alpha[to] = tile.alpha[from]
                    if let (r, g, b) = fixedColor {
                        (layer.pixels[to * 3], layer.pixels[to * 3 + 1], layer.pixels[to * 3 + 2]) = (UInt8(r), UInt8(g), UInt8(b))
                    } else {
                        (layer.pixels[to * 3], layer.pixels[to * 3 + 1], layer.pixels[to * 3 + 2]) = (tile.pixels[from * 3], tile.pixels[from * 3 + 1], tile.pixels[from * 3 + 2])
                    }
                }
            }
            return true
        }

        let imageBytes = Int64(resultWidth) * Int64(resultHeight) * 4
        guard root.maskBytes + imageBytes <= Self.maxMaskBytes else { return false }
        root.maskBytes += imageBytes
        defer { root.maskBytes -= imageBytes }
        drawTiles(layer, shift, tile, (surfaceWidth, surfaceHeight), (resultWidth, resultHeight), (matA, matB, matC, matD, matE, matF), fixedColor)
        return true
    }

    /// A tile drawn (or kept from an earlier fill of the page): its pixels and alpha.
    private func tile(_ dictionary: PdfDictionary, _ content: [UInt8], _ resources: PdfDictionary?, _ scale: (Double, Double), _ box: [Double], _ size: (Int, Int)) throws -> (pixels: [UInt8], alpha: [UInt8])? {
        let key = TileKey(pattern: ObjectIdentifier(dictionary), scaleX: scale.0, scaleY: scale.1, width: size.0, height: size.1)
        if let kept = root.tiles[key], kept.key === dictionary { return (kept.pixels, kept.alpha) }

        spend(Int64(size.0) * Int64(size.1) + 10_000 + Int64(content.count))
        let tile = PdfPagePainter(parent: self, width: size.0, height: size.1)
        try tile.runTile(content, resources, Affine(a: scale.0, b: 0, c: 0, d: scale.1, e: -box[0] * scale.0, f: -box[1] * scale.1), nil, depth: currentDepth + 1)
        guard !stopped else { return nil }

        let bytes = Int64(size.0) * Int64(size.1) * 4
        if root.patternCacheBytes + bytes <= Self.maxPatternCacheBytes {
            root.patternCacheBytes += bytes
            root.tiles[key] = (dictionary, tile.pixels, tile.alpha)
        }
        return (tile.pixels, tile.alpha)
    }

    /// poppler's tilingBitmapSrc: each row the tile's row repeated across, placed through the image matrix. A coloured
    /// tile's last alpha column takes the one before it; an uncoloured tile is drawn grey (in its own state, black unless
    /// it sets a colour) and each channel is 255 − (255 − colour)(255 − grey)/255, its last row (past 50) the alpha of
    /// the one above.
    private func drawTiles(_ layer: PdfPagePainter, _ shift: Affine, _ tile: (pixels: [UInt8], alpha: [UInt8]), _ surface: (Int, Int), _ result: (Int, Int),
                           _ mat: (Double, Double, Double, Double, Double, Double), _ fixedColor: (Int, Int, Int)?) {
        let (surfaceWidth, surfaceHeight) = surface
        let (resultWidth, resultHeight) = result
        spend(2 * Int64(resultWidth) * Int64(resultHeight))
        var rgb = [UInt8](repeating: 0, count: resultWidth * resultHeight * 3)
        var alpha = [UInt8](repeating: 0, count: resultWidth * resultHeight)
        for y in 0..<resultHeight {
            let ty = y % surfaceHeight
            let alphaRow = fixedColor != nil && ty == surfaceHeight - 1 && ty > 50 ? ty - 1 : ty
            for x in 0..<resultWidth {
                let tx = x % surfaceWidth
                let alphaColumn = fixedColor == nil && tx == surfaceWidth - 1 && surfaceWidth > 1 ? tx - 1 : tx
                let to = y * resultWidth + x
                alpha[to] = tile.alpha[alphaRow * surfaceWidth + alphaColumn]
                let from = ty * surfaceWidth + tx
                var (red, green, blue) = (Int(tile.pixels[from * 3]), Int(tile.pixels[from * 3 + 1]), Int(tile.pixels[from * 3 + 2]))
                if let (r, g, b) = fixedColor {
                    let ink = 255 - Int(0.3 * Double(red) + 0.59 * Double(green) + 0.11 * Double(blue) + 0.5)
                    (red, green, blue) = (255 - Self.div255((255 - r) * ink), 255 - Self.div255((255 - g) * ink), 255 - Self.div255((255 - b) * ink))
                }
                (rgb[to * 3], rgb[to * 3 + 1], rgb[to * 3 + 2]) = (UInt8(red), UInt8(green), UInt8(blue))
            }
        }

        let image = ImageSource(resultWidth, resultHeight, rgb, alpha, smooth: true)
        layer.place(image, nil, interpolate: false, (mat.0, mat.1, mat.2, mat.3, mat.4 + shift.e, mat.5 + shift.f), tiling: true)
    }

    /// A tiling pattern's layer: its pixels over the shape's box, nothing elsewhere.
    final class Layer: PixelSource {
        let pixels: [UInt8], alpha: [UInt8]
        let left: Int, top: Int, width: Int, height: Int

        init(_ pixels: [UInt8], _ alpha: [UInt8], _ left: Int, _ top: Int, _ width: Int, _ height: Int) {
            (self.pixels, self.alpha, self.left, self.top, self.width, self.height) = (pixels, alpha, left, top, width, height)
        }

        override func get(_ x: Int, _ y: Int) -> (alpha: Int, r: Int, g: Int, b: Int) {
            let (lx, ly) = (x - left, y - top)
            guard lx >= 0, ly >= 0, lx < width, ly < height else { return (0, 0, 0, 0) }
            let at = ly * width + lx
            return (Int(alpha[at]), Int(pixels[at * 3]), Int(pixels[at * 3 + 1]), Int(pixels[at * 3 + 2]))
        }
    }
}
