import Foundation
import XCTest
@testable import RegletCore
@testable import RegletImaging
@testable import RegletPdf

/// Shadings and patterns on PDF pages as PNG (ADR-0053 phase 7c, second step), port of the .NET `RasterChecks.Shading`:
/// functions of all four types, the seven shading types by sh and as patterns, tiling patterns coloured and uncoloured,
/// spot colours through their tint transforms; hostile functions and meshes; with `REGLET_PDFTOPPM`, pages of each
/// compared with poppler.
extension RasterChecks {
    private static let redToBlue = "/Function << /FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [0 0 1] /N 1 >>"
    private static let shading = "/Resources << /Shading << /S 5 0 R >> >>"
    private static let meshDictionary = "/ColorSpace /DeviceRGB /BitsPerCoordinate 16 /BitsPerComponent 8 /BitsPerFlag 8 /Decode [0 100 0 100 0 1 0 1 0 1]"

    /// The function that is object 1 of a file of the given objects.
    private func function(_ objects: String...) throws -> PdfFunction? {
        PdfFunction.read(try PdfFile.load(pdf(objects)), .reference(1), spend: { _ in })
    }

    private func evaluate(_ function: PdfFunction, _ input: Double...) -> [Double] {
        var output = [Double](repeating: 0, count: function.outputs)
        function.evaluate(input, &output)
        return output
    }

    private func near(_ values: [Double], _ expected: Double...) -> Bool {
        values.count == expected.count && zip(values, expected).allSatisfy { abs($0 - $1) < 1e-6 }
    }

    func testFunctionsEvaluate() throws {
        // Type 2: C0 + x^N (C1 − C0), the input clipped to the domain.
        let exponential = try XCTUnwrap(try function("<< /FunctionType 2 /Domain [0 1] /C0 [0 1] /C1 [1 0] /N 2 >>"))
        XCTAssertTrue(near(evaluate(exponential, 0.5), 0.25, 0.75) && near(evaluate(exponential, 3), 1, 0), "an exponential function")

        // Type 0: 2 × 2 samples of 8 bits, bilinear between them.
        let sampled = try XCTUnwrap(try function(stream("\u{0}\u{FF}\u{FF}\u{0}", "/FunctionType 0 /Domain [0 1 0 1] /Range [0 1] /Size [2 2] /BitsPerSample 8")))
        XCTAssertTrue(near(evaluate(sampled, 0, 0), 0) && near(evaluate(sampled, 1, 0), 1) && near(evaluate(sampled, 0.5, 0.5), 0.5) && near(evaluate(sampled, 0.25, 0), 0.25), "a sampled function")

        // Type 3: two halves, the second mapped backwards.
        let stitched = try XCTUnwrap(try function("<< /FunctionType 3 /Domain [0 1] /Functions [2 0 R 2 0 R] /Bounds [0.5] /Encode [0 1 1 0] >>", "<< /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 1 >>"))
        XCTAssertTrue(near(evaluate(stitched, 0.25), 0.5) && near(evaluate(stitched, 0.75), 0.5) && near(evaluate(stitched, 0.5), 1), "a stitching function")

        // Type 4: arithmetic, comparisons, if/ifelse, stack operators.
        let program = try XCTUnwrap(try function(stream("{ dup 0.5 gt { 1 exch sub } { 2 mul } ifelse dup 0.1 add }", "/FunctionType 4 /Domain [0 1] /Range [0 2 0 2]")))
        XCTAssertTrue(near(evaluate(program, 0.25), 0.5, 0.6) && near(evaluate(program, 0.75), 0.25, 0.35), "a PostScript calculator function")
        let stack = try XCTUnwrap(try function(stream("{ pop 1 2 3 3 1 roll 4 5 exch 2 index 7 1 copy pop }", "/FunctionType 4 /Domain [0 1] /Range [0 9 0 9 0 9 0 9 0 9 0 9 0 9]")))
        XCTAssertTrue(near(evaluate(stack, 0), 3, 1, 2, 5, 4, 2, 7), "calculator stack operators")
        let maths = try XCTUnwrap(try function(stream("{ pop 2 sqrt 3 2 exp 7 2 idiv 7 2 mod 1 3 atan 90 sin -1.5 round 5 1 bitshift }", "/FunctionType 4 /Domain [0 1] /Range [0 100 0 100 0 100 0 100 0 400 0 1 -5 5 0 100]")))
        XCTAssertTrue(near(evaluate(maths, 0), 2.0.squareRoot(), 9, 3, 1, atan2(1, 3) * 180 / .pi, 1, -1, 10), "calculator operators")

        // Damaged functions are refused: no domain, an unknown operator, samples past the limit, stitching itself.
        XCTAssertNil(try function("<< /FunctionType 2 /C0 [0] /C1 [1] /N 1 >>"), "a function without a domain")
        XCTAssertNil(try function(stream("{ 1 2 frobnicate }", "/FunctionType 4 /Domain [0 1] /Range [0 1]")), "an unknown calculator operator")
        XCTAssertNil(try function(stream("", "/FunctionType 0 /Domain [0 1 0 1 0 1] /Range [0 1] /Size [1000 1000 1000] /BitsPerSample 8")), "a billion samples")
        XCTAssertNil(try function("<< /FunctionType 3 /Domain [0 1] /Functions [1 0 R] /Bounds [] /Encode [0 1] >>"), "a stitching function of itself")
    }

    /// An axial shading from red at x 20 to blue at x 80, a radial one, and the box and extension rules.
    func testShadingsPaint() throws {
        let axial = try draw("/S sh", Self.shading, ["<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [20 0 80 0] \(Self.redToBlue) >>"])
        XCTAssertTrue(axial.has(20, 50, 255, 0, 0, 1) && axial.has(50, 50, 128, 0, 127, 2) && axial.has(80, 50, 0, 0, 255, 1), "an axial shading")
        XCTAssertTrue(axial.has(10, 50, 255, 255, 255, 0) && axial.has(90, 50, 255, 255, 255, 0), "not extended")
        let extended = try draw("/S sh", Self.shading, ["<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [20 0 80 0] \(Self.redToBlue) /Extend [true true] /BBox [0 0 100 50] >>"])
        XCTAssertTrue(extended.has(5, 80, 255, 0, 0, 0) && extended.has(95, 80, 0, 0, 255, 0) && extended.has(50, 20, 255, 255, 255, 0), "extended, within its box")

        // A radial shading from a point to a circle of 40 around (50, 50): red at the centre, blue at the rim.
        let radial = try draw("/S sh", Self.shading, ["<< /ShadingType 3 /ColorSpace /DeviceRGB /Coords [50 50 0 50 50 40] \(Self.redToBlue) >>"])
        XCTAssertTrue(radial.has(50, 50, 255, 0, 0, 2) && radial.has(70, 50, 128, 0, 127, 3) && radial.has(50, 5, 255, 255, 255, 0), "a radial shading")

        // A function-based shading: grey rising across its domain, mapped onto 20 to 80.
        let functionBased = try draw("/S sh", Self.shading,
            ["<< /ShadingType 1 /ColorSpace /DeviceGray /Domain [0 1 0 1] /Matrix [60 0 0 60 20 20] /Function 6 0 R >>", stream("{ pop }", "/FunctionType 4 /Domain [0 1 0 1] /Range [0 1]")])
        XCTAssertTrue(functionBased.has(20, 50, 0, 0, 0, 1) && functionBased.has(50, 50, 128, 128, 128, 2) && functionBased.has(10, 50, 255, 255, 255, 0), "a function-based shading")

        // A triangle mesh; pixel corners weighted between the triangle's: (30, 30) is half red, a quarter green and blue.
        let mesh = try draw("/S sh", Self.shading, [binary(Self.mesh(4, [(0, 10, 10, [255, 0, 0]), (0, 90, 10, [0, 255, 0]), (0, 10, 90, [0, 0, 255])]), "/ShadingType 4 " + Self.meshDictionary)])
        XCTAssertTrue(mesh.has(30, 70, 128, 64, 64, 1) && mesh.has(80, 86, 19, 223, 13, 8) && mesh.has(12, 20, 26, 6, 223, 8) && mesh.has(80, 20, 255, 255, 255, 0), "a triangle mesh")

        // A Coons patch on the square 10 to 90 with straight edges: corner colours bilinear across it.
        let patch = try draw("/S sh", Self.shading, [binary(Self.patch(), "/ShadingType 6 " + Self.meshDictionary)])
        XCTAssertTrue(patch.has(11, 88, 255, 0, 0, 10) && patch.has(11, 11, 0, 255, 0, 10) && patch.has(88, 11, 0, 0, 255, 10) && patch.has(88, 88, 0, 0, 0, 10) && patch.has(50, 50, 64, 64, 64, 6), "a Coons patch")
    }

    /// A mesh's packed data: a flag, 16-bit coordinates and 8-bit components for each vertex.
    static func mesh(_ type: Int, _ vertices: [(flag: Int, x: Int, y: Int, color: [Int])]) -> [UInt8] {
        var bytes: [UInt8] = []
        for vertex in vertices {
            if type == 4 { bytes.append(UInt8(vertex.flag)) }
            let (dx, dy) = (vertex.x * 65535 / 100, vertex.y * 65535 / 100)
            let coordinates: [UInt8] = [UInt8(truncatingIfNeeded: dx >> 8), UInt8(truncatingIfNeeded: dx), UInt8(truncatingIfNeeded: dy >> 8), UInt8(truncatingIfNeeded: dy)]
            bytes.append(contentsOf: coordinates)
            bytes.append(contentsOf: vertex.color.map { UInt8(truncatingIfNeeded: $0) })
        }
        return bytes
    }

    /// A Coons patch over 10 to 90: red at (10, 10), green at (10, 90), blue at (90, 90), black at (90, 10).
    static func patch() -> [UInt8] {
        let points: [(Int, Int)] = [(10, 10), (10, 37), (10, 63), (10, 90), (37, 90), (63, 90), (90, 90), (90, 63), (90, 37), (90, 10), (63, 10), (37, 10)]
        var bytes: [UInt8] = [0]
        for (x, y) in points {
            let (dx, dy) = (x * 65535 / 100, y * 65535 / 100)
            let coordinates: [UInt8] = [UInt8(truncatingIfNeeded: dx >> 8), UInt8(truncatingIfNeeded: dx), UInt8(truncatingIfNeeded: dy >> 8), UInt8(truncatingIfNeeded: dy)]
            bytes.append(contentsOf: coordinates)
        }
        let colors: [UInt8] = [255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0]
        return bytes + colors
    }

    private static let tiling = "<< /Length 21 /PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 10 10] /XStep 10 /YStep 10 /Resources << >> >>\nstream\n1 0 0 rg 0 0 5 5 re f\nendstream"

    func testPatternsPaint() throws {
        // A coloured tiling pattern: a red square in the lower left quarter of each 10 × 10 cell.
        let patterns = "/Resources << /Pattern << /P 5 0 R >> >>"
        let tiled = try draw("/Pattern cs /P scn 0 0 100 100 re f", patterns, [Self.tiling])
        XCTAssertTrue(tiled.has(2, 97, 255, 0, 0, 0) && tiled.has(7, 97, 255, 255, 255, 0) && tiled.has(52, 47, 255, 0, 0, 0) && tiled.has(52, 42, 255, 255, 255, 0), "a coloured tiling pattern")

        // An uncoloured one in the colour given with it, filled and stroked.
        let uncoloured = stream("0 0 5 5 re f", "/PatternType 1 /PaintType 2 /TilingType 1 /BBox [0 0 10 10] /XStep 10 /YStep 10 /Resources << >>")
        let blue = try draw("/PC cs 0 0 1 /P scn 0 0 100 50 re f /PC CS 0 1 0 /P SCN 10 w 0 75 m 100 75 l S",
                            "/Resources << /Pattern << /P 5 0 R >> /ColorSpace << /PC [/Pattern /DeviceRGB] >> >>", [uncoloured])
        XCTAssertTrue(blue.has(2, 97, 0, 0, 255, 0) && blue.has(7, 97, 255, 255, 255, 0) && blue.has(2, 27, 0, 255, 0, 0) && blue.has(7, 27, 255, 255, 255, 0), "an uncoloured tiling pattern, filled and stroked")

        // A shading pattern: the axial shading in pattern space, here the page's, under a fill.
        let shaded = try draw("/Pattern cs /P scn 20 20 60 60 re f", patterns,
                              ["<< /PatternType 2 /Shading << /ShadingType 2 /ColorSpace /DeviceRGB /Coords [20 0 80 0] \(Self.redToBlue) >> >>"])
        XCTAssertTrue(shaded.has(21, 50, 251, 0, 4, 2) && shaded.has(79, 50, 4, 0, 251, 2) && shaded.has(50, 10, 255, 255, 255, 0), "a shading pattern")

        // A form's patterns map into its space: the same tiling moved with the form by 5 units.
        let inForm = try draw("/F Do", "/Resources << /XObject << /F 5 0 R >> >>",
                              [stream("/Pattern cs /P scn 0 0 100 100 re f", "/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Matrix [1 0 0 1 5 0] /Resources << /Pattern << /P 6 0 R >> >>"), Self.tiling])
        XCTAssertTrue(inForm.has(7, 97, 255, 0, 0, 0) && inForm.has(12, 97, 255, 255, 255, 0), "a pattern in a form's space")

        // A stencil mask painted with a pattern.
        let stencil = try draw("/Pattern cs /P scn q 100 0 0 100 0 0 cm /Im Do Q", "/Resources << /Pattern << /P 5 0 R >> /XObject << /Im 6 0 R >> >>",
                               [Self.tiling, binary([0x0F], "/Type /XObject /Subtype /Image /Width 8 /Height 1 /ImageMask true")])
        XCTAssertTrue(stencil.has(2, 97, 255, 0, 0, 0) && stencil.has(7, 97, 255, 255, 255, 0) && stencil.has(52, 97, 255, 255, 255, 0), "a stencil mask painted with a pattern")

        // A pattern space set anew paints nothing until a pattern is named; a shading pattern's background fills where
        // the shading does not reach; a mesh pattern drawn under a small clip and then a large one is whole the second time.
        XCTAssertTrue(try draw("/Pattern cs /P scn /Pattern cs 0 0 100 100 re f", patterns, [Self.tiling]).has(2, 97, 255, 255, 255, 0), "a pattern space set anew")
        let backed = try draw("/Pattern cs /P scn 0 0 100 100 re f", patterns,
                              ["<< /PatternType 2 /Shading << /ShadingType 2 /ColorSpace /DeviceRGB /Background [0 1 0] /Coords [20 0 80 0] \(Self.redToBlue) >> >>"])
        XCTAssertTrue(backed.has(10, 50, 0, 255, 0, 0) && backed.has(50, 50, 128, 0, 127, 2), "a shading pattern's background")
        let red = Self.mesh(4, [(0, 0, 0, [255, 0, 0]), (0, 100, 0, [255, 0, 0]), (0, 0, 100, [255, 0, 0]), (1, 100, 100, [255, 0, 0])])
        let clipped = try draw("/Pattern cs /P scn q 0 0 10 10 re W n 0 0 100 100 re f Q 0 0 100 100 re f", patterns,
                               ["<< /PatternType 2 /Shading 6 0 R >>", binary(red, "/ShadingType 4 " + Self.meshDictionary)])
        XCTAssertTrue(clipped.has(50, 50, 255, 0, 0, 0) && clipped.has(95, 5, 255, 0, 0, 0), "a mesh pattern under a small clip and then a large one")

        XCTAssertTrue(try draw("/Pattern cs /Missing scn 0 0 100 100 re f").image.warnings.contains { $0.message.contains("pattern that cannot be read") }, "a missing pattern")
    }

    func testSpotColours() throws {
        // A Separation whose tint transform gives RGB: full tint is red, half tint lighter.
        let spotSpace = "[/Separation /Red /DeviceRGB << /FunctionType 2 /Domain [0 1] /C0 [1 1 1] /C1 [1 0 0] /N 1 >>]"
        let spot = try draw("/S cs 1 scn 0 0 50 100 re f /S cs 0.5 scn 50 0 50 100 re f", "/Resources << /ColorSpace << /S \(spotSpace) >> >>")
        XCTAssertTrue(spot.has(25, 50, 255, 0, 0, 0) && spot.has(75, 50, 255, 128, 128, 1) && spot.image.warnings.isEmpty, "a spot colour through its tint transform")
        let none = try draw("/S cs 1 scn 0 0 100 100 re f", "/Resources << /ColorSpace << /S [/Separation /None /DeviceGray << /FunctionType 2 /Domain [0 1] /C0 [1] /C1 [0] /N 1 >>] >> >>")
        XCTAssertTrue(none.has(50, 50, 255, 255, 255, 0), "the None separation paints nothing")
        let deviceN = try draw("/S cs 1 0 scn 0 0 100 100 re f", "/Resources << /ColorSpace << /S [/DeviceN [/A /B] /DeviceGray 5 0 R] >> >>",
                               [stream("{ add 1 exch sub }", "/FunctionType 4 /Domain [0 1 0 1] /Range [0 1]")])
        XCTAssertTrue(deviceN.has(50, 50, 0, 0, 0, 0), "a DeviceN colour through a calculator function")
    }

    func testHostileShadings() throws {
        // The work limit is lowered in the Debug build, which is many times slower.
        let saved = PdfPagePainter.maxWork
        #if DEBUG
        PdfPagePainter.maxWork = 10_000_000
        #endif
        defer { PdfPagePainter.maxWork = saved }

        let steps = String(repeating: "1 add ", count: 4000)
        try timed(page("/S sh", Self.shading, ["<< /ShadingType 1 /ColorSpace /DeviceGray /Matrix [100 0 0 100 0 0] /Function 6 0 R >>", stream("{ pop \(steps) pop }", "/FunctionType 4 /Domain [0 1 0 1] /Range [0 1]")]), "a calculator function at every pixel")
        let triangles = Self.mesh(4, (0..<300_000).map { index in (index < 3 ? 0 : 1, index * 7 % 100, index * 13 % 100, [index % 256, 0, 0]) })
        try timed(page("/S sh", Self.shading, [binary(triangles, "/ShadingType 4 " + Self.meshDictionary)]), "300,000 triangles")
        try timed(page("/Pattern cs /P scn 0 0 100 100 re f", "/Resources << /Pattern << /P 5 0 R >> >>",
                       [stream("/Pattern cs /P scn 0 0 10 10 re f", "/PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 10 10] /XStep 10 /YStep 10 /Resources << /Pattern << /P 5 0 R >> >>")]), "a pattern painting with itself")
        try timed(page("/Pattern cs /P scn 0 0 100 100 re f", "/Resources << /Pattern << /P 5 0 R >> >>",
                       [stream("0 0 0.001 0.001 re f", "/PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 1000 1000] /XStep 0.001 /YStep 0.001 /Resources << >>")]), "a tiny tile with a huge box")
        let tilePage = "/Pattern cs /P scn 0 0 100 100 re f"
        let tileResources = "/Resources << /Pattern << /P 5 0 R >> >>"
        try timed(page(tilePage, tileResources, [stream("0 0 0.005 0.005 re f", "/PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 0.01 0.01] /XStep 0.01 /YStep 0.01 /Resources << >>")]),
                  "a tile repeated a hundred million times")
        try timed(page(tilePage, tileResources, [stream("0 0 0.2 0.2 re f", "/PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 0.4 0.4] /XStep 0.25 /YStep 0.25 /Resources << >>")]),
                  "160,000 cells drawn one by one")
        try timed(page(tilePage, tileResources, [stream("0 0 10 10 re f", "/PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 20 20] /XStep 20 /YStep 20 /Matrix [100000 0 0 100000 0 0] /Resources << >>")]),
                  "a tile a hundred thousand times enlarged")
        try timed(page(tilePage, tileResources, [stream("0 0 1 1 re f", "/PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 1 1] /XStep 1 /YStep 1 /Matrix [2 0 0 -2 -10000000000000000000.0 0] /Resources << >>")]),
                  "tiles laid out from 1e19 units away")
        try timed(page(String(repeating: "/S sh ", count: 100_000), Self.shading,
                       ["<< /ShadingType 3 /ColorSpace /DeviceRGB /Coords [50 50 0 50 50 40] \(Self.redToBlue) >>"]), "a shading drawn 100,000 times")

        // Audit cases of .NET: a tile box of 1e300, a stitching pyramid of 64 parts over 8 levels, a lattice row of two
        // billion vertices, a tile that paints nothing filled 100,000 times, a 5 MB calculator program for a shading moved
        // 1,000 times, rolls of 99 values at every pixel.
        try timed(page("/Pattern cs /P scn 0 0 100 100 re f", "/Resources << /Pattern << /P 5 0 R >> >>",
                       [stream("0 0 1 1 re f", "/PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 1" + String(repeating: "0", count: 300) + " 1] /XStep 1 /YStep 1 /Resources << >>")]), "a tile box of 1e300")
        var pyramid = ["<< /ShadingType 2 /ColorSpace /DeviceGray /Coords [0 0 100 0] /Function 6 0 R >>"]
        let bounds = (1...63).map { String(Double($0) / 64) }.joined(separator: " ")
        for level in stride(from: 8, through: 1, by: -1) {
            let part = "\(7 + 8 - level) 0 R"
            pyramid.append("<< /FunctionType 3 /Domain [0 1] /Functions [\(Array(repeating: part, count: 64).joined(separator: " "))] /Bounds [\(bounds)] /Encode [\(Array(repeating: "0 1", count: 64).joined(separator: " "))] >>")
        }
        pyramid.append("<< /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 1 >>")
        let pyramidPage = try draw("/S sh", Self.shading, pyramid)
        XCTAssertTrue(pyramidPage.image.warnings.isEmpty && pyramidPage.has(50, 50, 127, 127, 127, 2), "a stitching pyramid of 64 parts over 8 levels, read once each")
        try timed(page("/S sh", Self.shading, [binary([UInt8](repeating: 0, count: 64),
            "/ShadingType 5 /ColorSpace /DeviceRGB /BitsPerCoordinate 16 /BitsPerComponent 8 /VerticesPerRow 2000000000 /Decode [0 100 0 100 0 1 0 1 0 1]")]), "a lattice row of two billion vertices")
        try timed(page("/Pattern cs /P scn " + String(repeating: "0 0 10 10 re f ", count: 100_000), "/Resources << /Pattern << /P 5 0 R >> >>",
                       [stream("0 0 1 1 re f", "/PatternType 1 /PaintType 1 /TilingType 1 /BBox [1000 1000 1001 1001] /XStep 2000 /YStep 2000 /Resources << >>")]), "a tile that paints nothing, filled 100,000 times")
        try timed(page(String(repeating: "1 0 0 1 0.001 0 cm /S sh ", count: 1000), Self.shading,
                       ["<< /ShadingType 2 /ColorSpace /DeviceGray /Coords [0 0 100 0] /Function 6 0 R >>", stream("{ " + String(repeating: " ", count: 5_000_000) + "}", "/FunctionType 4 /Domain [0 1] /Range [0 1]")]), "a 5 MB calculator program for a shading moved 1,000 times")
        let rolls = "{ pop pop " + String(repeating: "0 ", count: 99) + String(repeating: "99 1 roll ", count: 3000) + String(repeating: "pop ", count: 98) + "}"
        try timed(page("/S sh", Self.shading, ["<< /ShadingType 1 /ColorSpace /DeviceGray /Matrix [100 0 0 100 0 0] /Function 6 0 R >>", stream(rolls, "/FunctionType 4 /Domain [0 1 0 1] /Range [0 1]")]), "rolls of 99 values at every pixel")

        // Damaged shadings: a warning, never an error.
        for damaged in [
            "<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0] /Function 1 >>",
            "<< /ShadingType 9 >>",
            "<< /ShadingType 3 /ColorSpace /Pattern /Coords [0 0 1 0 0 2] >>",
            "<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 100 0] /Function << /FunctionType 7 >> >>",
        ] {
            let warnings = try draw("/S sh", Self.shading, [damaged]).image.warnings
            XCTAssertTrue(warnings.contains { $0.message.contains("shading that cannot be read") }, "a damaged shading: \(damaged)")
        }

        for type in [4, 5, 6, 7] {
            let warnings = try draw("/S sh", Self.shading, [binary([1, 2, 3, 4, 5, 6, 7], "/ShadingType \(type) /VerticesPerRow 2 " + Self.meshDictionary)]).image.warnings
            XCTAssertTrue(warnings.isEmpty, "a mesh of type \(type) cut short draws what it has")
        }
    }

    /// With REGLET_PDFTOPPM set: each kind of shading and pattern close to what poppler draws (the pages of the .NET
    /// checks, kept in the shading corpus, are compared there sample for sample with .NET's).
    func testShadingsMatchPoppler() throws {
        guard let pdftoppm = ProcessInfo.processInfo.environment["REGLET_PDFTOPPM"], !pdftoppm.isEmpty else {
            throw XCTSkip("REGLET_PDFTOPPM not set.")
        }
        guard let corpus = ProcessInfo.processInfo.environment["REGLET_SHADING_CORPUS"], !corpus.isEmpty else {
            throw XCTSkip("REGLET_SHADING_CORPUS not set (the .NET checks' shading pages).")
        }

        // The tiling pages keep Splash's own edge smoothing (4 × 4 samples, a gamma of 1.5, no stroke adjustment).
        let tiles: Set = ["turned", "turned45", "scaled", "uncoloured", "turnedpage", "cells"]
        for name in ["axial", "radial", "function", "meshes", "patterns", "spots"] + tiles.sorted() {
            let input = URL(fileURLWithPath: corpus).appendingPathComponent(name + ".pdf")
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("reglet-shadings-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: pdftoppm)
            process.arguments = ["-r", "72", "-singlefile", "-png", input.path, directory.appendingPathComponent("poppler").path]
            try process.run()
            process.waitUntilExit()

            let poppler = try PdfPngDecoder.decode([UInt8](try Data(contentsOf: directory.appendingPathComponent("poppler.png"))))
            let ours = try Picture(PdfRasterizer.renderPage([UInt8](try Data(contentsOf: input)), pageNumber: 1, options: PdfRasterOptions(resolution: 72)))
            let samples = poppler.colorSpace == "DeviceGray" ? poppler.samples.flatMap { [$0, $0, $0] } : poppler.samples
            XCTAssertEqual(samples.count, ours.samples.count, "\(name): the same size as poppler")
            var total = 0
            for index in samples.indices where index < ours.samples.count { total += abs(Int(samples[index]) - Int(ours.samples[index])) }
            let mean = Double(total) / Double(max(samples.count, 1))
            print("Raster: \(name) shadings against poppler, mean difference \(String(format: "%.3f", mean)).")
            XCTAssertLessThan(mean, tiles.contains(name) ? 4 : 1.5, "\(name) close to poppler")
        }
    }
}
