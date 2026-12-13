import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf
@testable import RegletRtf
import RegletXml

/// EMF and WMF translated to SVG and drawn as vectors (ADR-0053 phase 6), port of the .NET `MetafileChecks`: the
/// LibreOffice pictures of fixtures/metafiles (made from shapes.svg with `soffice --convert-to emf|wmf`, LibreOffice
/// 26.8), hand-built records for each GDI feature, the readers of DOCX, ODT and RTF, the PDF writer, and damaged or
/// hostile files. `METAFILE_CORPUS=<directory>` compares the SVG of every `.emf`/`.wmf` there with the `<file>.svg`
/// Reglet .NET wrote next to it.
final class MetafileChecks: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/metafiles")

    private func fixture(_ name: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: Self.fixtures.appendingPathComponent(name)))
    }

    private func translate(_ metafile: [UInt8]) throws -> XmlElement {
        try XmlPullParser.parse(try ImageConversion.toSvg(metafile))
    }

    private func translate(_ metafile: [UInt8], _ warnings: inout [String]) throws -> XmlElement {
        try XmlPullParser.parse(try ImageConversion.toSvg(metafile, warnings: &warnings))
    }

    /// An element drawn (not in `<defs>`) and the element it is in.
    private struct Drawn {
        let element: XmlElement
        let parent: XmlElement

        func attribute(_ name: String) -> String? { element.attribute("", name) }
    }

    private func drawn(_ svg: XmlElement, _ name: String) -> [Drawn] {
        var result: [Drawn] = []
        func walk(_ element: XmlElement) {
            for child in element.elements where child.name.localName != "defs" {
                if child.name.localName == name { result.append(Drawn(element: child, parent: element)) }
                walk(child)
            }
        }
        walk(svg)
        return result
    }

    func testTranslatesLibreOfficePictures() throws {
        for name in ["shapes.emf", "shapes.wmf"] {
            let bytes = try fixture(name)
            XCTAssertTrue(ImageConversion.isMetafile(bytes) && !ImageConversion.canConvert(bytes), "\(name): recognised as a metafile.")
            var warnings: [String] = []
            let svg = try translate(bytes, &warnings)
            XCTAssertEqual(warnings, [], "\(name): everything is translated.")

            // The picture is 400 × 300 px of shapes.svg, as LibreOffice sized it (about 98 × 72 mm).
            let width = try XCTUnwrap(Double(try XCTUnwrap(svg.attribute("", "width")).replacingOccurrences(of: "pt", with: "")))
            XCTAssertLessThan(abs(width - 278.6), 3, "\(name): the width is \(width) pt.")
            let fills = Set(drawn(svg, "path").compactMap { $0.attribute("fill") })
            let strokes = Set(drawn(svg, "path").compactMap { $0.attribute("stroke") })
            for colour in ["#3366cc", "#ff9900", "#33aa33"] {
                XCTAssertTrue(fills.contains(colour), "\(name): the fill \(colour) is drawn.")
            }
            XCTAssertTrue(strokes.contains("#cc0000") || fills.contains("#cc0000"), "\(name): the red curve is drawn.")
            XCTAssertTrue(strokes.contains("#663399") || fills.contains("#663399"), "\(name): the polyline is drawn.")
            let text = drawn(svg, "text").map(\.element.allText).joined().replacingOccurrences(of: " ", with: "")
            XCTAssertTrue(text.contains("MetafileTextÄrger"), "\(name): the text is kept (\(text)).")
        }
    }

    // MARK: - EMF

    func testTranslatesEmfRecords() throws {
        // A rectangle with a solid red brush and the null pen; MM_TEXT, so logical units are the device pixels.
        var svg = try translate(Emf().add(39, 1, 0, 0x0000FF, 0).add(37, 1).add(37, 0x80000008).add(43, 10, 20, 110, 70).build())
        let rectangle = try XCTUnwrap(drawn(svg, "path").first)
        XCTAssertEqual(drawn(svg, "path").count, 1)
        XCTAssertTrue(rectangle.attribute("d") == "M10 20L110 20L110 70L10 70Z" && rectangle.attribute("fill") == "#ff0000"
            && rectangle.attribute("stroke") == nil, "EMF: a filled rectangle without an outline.")
        XCTAssertTrue(svg.attribute("", "viewBox") == "0 0 1000 1000" && svg.attribute("", "width")?.hasPrefix("283.46") == true,
                      "EMF: the frame of 100 mm is the picture's size.")

        // Anisotropic mapping: window 200 × 200 onto a viewport of 100 × -100 at (0, 500).
        svg = try translate(Emf().add(17, 8).add(9, 200, 200).add(11, 100, -100).add(12, 0, 500).add(27, 0, 0).add(54, 100, 100).build())
        XCTAssertEqual(drawn(svg, "path").map { $0.attribute("d") }, ["M0 500L50 450"], "EMF: the window maps onto the viewport.")

        // MM_LOMETRIC: tenths of a millimetre with y upwards (10 device pixels a millimetre).
        svg = try translate(Emf().add(17, 2).add(27, 100, -100).add(54, 200, -200).build())
        XCTAssertEqual(drawn(svg, "path").map { $0.attribute("d") }, ["M100 100L200 200"], "EMF: a fixed map mode turns y round.")

        // A world transformation turning a quarter: (x, y) becomes (-y, x), then moved by (500, 0).
        svg = try translate(Emf().addFloats(35, 0, 1, -1, 0, 500, 0).add(27, 0, 0).add(54, 100, 0).build())
        XCTAssertEqual(drawn(svg, "path").map { $0.attribute("d") }, ["M500 0L500 100"], "EMF: the world transformation applies.")

        // An arc counterclockwise from the right to the top is a quarter; clockwise three quarters.
        svg = try translate(Emf().add(45, 0, 0, 100, 100, 100, 50, 50, 0).add(57, 2).add(45, 0, 0, 100, 100, 100, 50, 50, 0).build())
        let arcs = drawn(svg, "path").compactMap { $0.attribute("d") }
        let firstControlY = arcs[0].split(separator: "C")[1].split(separator: " ").dropFirst().first.flatMap { Double($0) } ?? 99
        XCTAssertTrue(arcs[0].hasPrefix("M100 50C") && arcs[0].hasSuffix("50 0") && arcs[0].filter { $0 == "C" }.count == 1 && firstControlY < 50,
                      "EMF: a counterclockwise arc (\(arcs[0])).")
        XCTAssertTrue(arcs[1].filter { $0 == "C" }.count == 3 && arcs[1].hasSuffix("50 0"), "EMF: a clockwise arc (\(arcs[1])).")

        // A pie starts at the centre and is closed and filled; a round rectangle has four corners.
        svg = try translate(Emf().add(47, 0, 0, 100, 100, 100, 50, 50, 0).add(44, 0, 0, 100, 50, 20, 20).build())
        let pie = drawn(svg, "path")[0]
        XCTAssertTrue(pie.attribute("d")?.hasPrefix("M50 50L100 50C") == true && pie.attribute("d")?.hasSuffix("Z") == true
            && pie.attribute("fill") == "#ffffff", "EMF: a pie.")
        XCTAssertEqual(drawn(svg, "path")[1].attribute("d")?.filter { $0 == "C" }.count, 4, "EMF: a round rectangle.")

        // A hatched brush becomes a pattern; a geometric dashed pen with flat ends keeps its width and dashes.
        svg = try translate(Emf().add(39, 1, 2, 0x00FF00, 4).add(37, 1)
            .add(95, 2, 0, 0, 0, 0, 0x10000 | 0x200 | 1, 4, 0, 0x000000, 0, 0).add(37, 2).add(43, 0, 0, 50, 50).build())
        let hatched = try XCTUnwrap(drawn(svg, "path").first)
        XCTAssertTrue(hatched.attribute("fill")?.hasPrefix("url(#h") == true && svg.descendants("http://www.w3.org/2000/svg", "pattern").count == 1,
                      "EMF: a hatched brush.")
        XCTAssertTrue(hatched.attribute("stroke-width") == "4" && hatched.attribute("stroke-dasharray") == "12 4"
            && hatched.attribute("stroke-linecap") == "butt", "EMF: a geometric dashed pen.")

        // Clipping: a rectangle clips what follows until RestoreDC; an excluded one clips by the even-odd rule.
        svg = try translate(Emf().add(33).add(30, 0, 0, 50, 50).add(43, 0, 0, 100, 100).add(34, -1).add(43, 0, 0, 10, 10)
            .add(29, 0, 0, 5, 5).add(43, 0, 0, 20, 20).build())
        var shapes = drawn(svg, "path")
        XCTAssertTrue(shapes[0].parent.name.localName == "g" && shapes[0].parent.attribute("", "clip-path") != nil && shapes[1].parent === svg
            && shapes[2].parent.attribute("", "clip-path") != nil, "EMF: clipping follows SaveDC and RestoreDC.")
        XCTAssertEqual(svg.descendants("http://www.w3.org/2000/svg", "clipPath").last?.firstElement("http://www.w3.org/2000/svg", "path")?
            .attribute("", "clip-rule"), "evenodd", "EMF: an excluded rectangle.")

        // A path bracket stroked and filled; a path selected as the clipping region.
        svg = try translate(Emf().add(59).add(27, 0, 0).add(54, 100, 0).add(54, 100, 100).add(61).add(60).add(63, 0, 0, 0, 0)
            .add(59).add(43, 0, 0, 10, 10).add(60).add(67, 5).add(42, 0, 0, 20, 20).build())
        shapes = drawn(svg, "path")
        XCTAssertTrue(shapes[0].attribute("d") == "M0 0L100 0L100 100Z" && shapes[0].attribute("stroke") != nil && shapes[0].attribute("fill") == "#ffffff",
                      "EMF: StrokeAndFillPath.")
        XCTAssertNotNil(shapes[1].parent.attribute("", "clip-path"), "EMF: SelectClipPath.")

        // Text: a bold italic underlined font turned a quarter, centred on its baseline, stretched to its cell widths.
        var font = [UInt8](repeating: 0, count: 92)
        Self.put32(&font, 0, -20)
        Self.put32(&font, 8, 900)
        Self.put32(&font, 16, 700)
        font[20] = 1
        font[21] = 1
        font.replaceSubrange(28..<38, with: Self.utf16("Arial"))
        svg = try translate(Emf().raw(82, Self.int(3) + font).add(37, 3).add(22, 24 | 6).add(24, 0x00FF0000)
            .raw(84, Self.extTextOut(200, 300, "Hi", [10, 12])).build())
        let text = try XCTUnwrap(drawn(svg, "text").first)
        XCTAssertTrue(text.element.allText == "Hi" && text.attribute("textLength") == "22" && text.attribute("text-anchor") == "middle"
            && text.attribute("font-size") == "20" && text.attribute("font-weight") == "bold" && text.attribute("font-style") == "italic"
            && text.attribute("fill") == "#0000ff" && text.attribute("transform") == "matrix(0 -1 1 0 200 300)", "EMF: ExtTextOutW.")
        XCTAssertEqual(drawn(svg, "rect").count, 1, "EMF: the underline is drawn.")

        // Bitmaps: StretchDIBits of two pixels, the right one only; AlphaBlend keeps the alpha.
        let info = Self.bitmapInfo(2, 1, 24)
        let bits: [UInt8] = [0, 0, 255, 255, 0, 0, 0, 0]
        svg = try translate(Emf().raw(81, Self.stretchDiBits(0, 0, 1, 0, 1, 1, 0, 0, 20, 10, info, bits)).build())
        let image = try XCTUnwrap(drawn(svg, "image").first)
        let png = try Self.png(image)
        XCTAssertTrue(Self.be32(png, 16) == 1 && image.parent.attribute("", "transform") == "matrix(20 0 0 10 0 0)",
                      "EMF: StretchDIBits draws the source rectangle into the destination.")
        svg = try translate(Emf().raw(114, Self.alphaBlend(Self.bitmapInfo(1, 1, 32), [0, 0, 128, 128])).build())
        XCTAssertEqual(try Self.png(try XCTUnwrap(drawn(svg, "image").first))[25], 6, "EMF: AlphaBlend keeps the alpha.")

        // BitBlt without a bitmap fills with the brush (PATCOPY).
        svg = try translate(Emf().add(39, 1, 0, 0x123456, 0).add(37, 1).raw(76, Self.bitBltWithoutBitmap(5, 5, 10, 10, 0xF00021)).build())
        XCTAssertEqual(drawn(svg, "path").map { $0.attribute("fill") }, ["#563412"], "EMF: PatBlt through BitBlt.")

        // EMF+ only is refused; a dual picture is drawn from its GDI records.
        XCTAssertThrowsError(try ImageConversion.toSvg(Emf().raw(70, Self.emfPlusHeader(dual: false)).build()), "EMF: EMF+ only is not translated.") {
            guard case .image = $0 as? RegletError else { return XCTFail("\($0)") }
        }
        var warnings: [String] = []
        svg = try translate(Emf().raw(70, Self.emfPlusHeader(dual: true)).add(43, 0, 0, 10, 10).build(), &warnings)
        XCTAssertTrue(drawn(svg, "path").count == 1 && warnings.isEmpty, "EMF: a dual picture.")

        // What is not translated is reported once.
        warnings = []
        _ = try translate(Emf().add(118, 0, 0, 0, 0, 0, 0, 0).add(118, 0, 0, 0, 0, 0, 0, 0).add(24, 0x01000005).raw(84, Self.extTextOut(0, 0, "x", nil))
            .add(3, 0, 0, 0, 0, 1_000_000).build(), &warnings)
        XCTAssertTrue(warnings.filter { $0.contains("gradient") }.count == 1 && warnings.contains { $0.contains("palette that is not selected") }
            && warnings.contains { $0.contains("damaged") }, "EMF: reports (\(warnings.joined(separator: " | "))).")
    }

    // MARK: - byte builders

    private static func put32(_ bytes: inout [UInt8], _ at: Int, _ value: Int) {
        for byte in 0..<4 { bytes[at + byte] = UInt8(truncatingIfNeeded: value >> (8 * byte)) }
    }

    private static func int(_ value: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        put32(&bytes, 0, value)
        return bytes
    }

    private static func ints(_ values: Int...) -> [UInt8] { ints(values) }

    private static func ints(_ values: [Int]) -> [UInt8] { values.flatMap { int($0) } }

    private static func shorts(_ values: Int...) -> [UInt8] { shorts(values) }

    private static func shorts(_ values: [Int]) -> [UInt8] {
        values.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] }
    }

    private static func utf16(_ text: String) -> [UInt8] { text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] } }

    private static func be32(_ bytes: [UInt8], _ at: Int) -> Int {
        Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
    }

    private static func png(_ image: Drawn) throws -> [UInt8] {
        let href = try XCTUnwrap(image.attribute("href"))
        let png = [UInt8](try XCTUnwrap(Data(base64Encoded: String(href[href.index(after: try XCTUnwrap(href.firstIndex(of: ",")))...]))))
        XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47], "A PNG.")
        return png
    }

    private static func bitmapInfo(_ width: Int, _ height: Int, _ bitCount: Int) -> [UInt8] {
        ints(40, width, height, 1 | (bitCount << 16), 0, 0, 0, 0, 0, 0)
    }

    /// EMRTEXT after bounds, graphics mode and scales; the string and the widths follow.
    private static func extTextOut(_ x: Int, _ y: Int, _ text: String, _ dx: [Int]?) -> [UInt8] {
        let stringOffset = 76
        let characters = utf16(text)
        let padded = (characters.count + 3) & ~3
        let dxOffset = dx == nil ? 0 : stringOffset + padded
        return ints(0, 0, 0, 0, 1, 0, 0, x, y, text.utf16.count, stringOffset, 0, 0, 0, 0, 0, dxOffset)
            + characters + [UInt8](repeating: 0, count: padded - characters.count) + ints(dx ?? [])
    }

    private static func stretchDiBits(
        _ xDest: Int, _ yDest: Int, _ xSrc: Int, _ ySrc: Int, _ cxSrc: Int, _ cySrc: Int, _ usage: Int, _ rop: Int,
        _ cxDest: Int, _ cyDest: Int, _ info: [UInt8], _ bits: [UInt8]
    ) -> [UInt8] {
        let infoOffset = 80
        return ints(0, 0, 0, 0, xDest, yDest, xSrc, ySrc, cxSrc, cySrc, infoOffset, info.count, infoOffset + info.count, bits.count,
                    usage, rop == 0 ? 0xCC0020 : rop, cxDest, cyDest) + info + bits
    }

    private static func alphaBlend(_ info: [UInt8], _ bits: [UInt8]) -> [UInt8] {
        let infoOffset = 108
        var bytes: [UInt8] = ints(0, 0, 0, 0, 0, 0, 10, 10)
        bytes += [0, 0, 255, 1]
        bytes += ints(0, 0)
        bytes += [UInt8](repeating: 0, count: 24)
        bytes += ints(0, 0, infoOffset, info.count, infoOffset + info.count, bits.count, 1, 1)
        return bytes + info + bits
    }

    private static func bitBltWithoutBitmap(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ rop: Int) -> [UInt8] {
        ints(0, 0, 0, 0, x, y, width, height, rop, 0, 0) + [UInt8](repeating: 0, count: 24) + ints(0, 0, 0, 0, 0, 0)
    }

    private static func emfPlusHeader(dual: Bool) -> [UInt8] {
        var record = [UInt8](repeating: 0, count: 4 + 4 + 28)
        put32(&record, 0, 32)
        put32(&record, 4, 0x2B464D45)
        record[8] = 0x01
        record[9] = 0x40
        record[10] = dual ? 1 : 0
        put32(&record, 12, 28)
        return record
    }

    /// An EMF of 100 × 100 mm on a device of 1000 × 1000 pixels (10 pixels a millimetre).
    private final class Emf {
        private var records: [[UInt8]] = []

        @discardableResult
        func add(_ type: Int, _ values: Int...) -> Emf { raw(type, MetafileChecks.ints(values)) }

        func addFloats(_ type: Int, _ values: Float...) -> Emf {
            raw(type, values.flatMap { MetafileChecks.int(Int($0.bitPattern)) })
        }

        @discardableResult
        func raw(_ type: Int, _ payload: [UInt8]) -> Emf {
            var record = [UInt8](repeating: 0, count: 8 + ((payload.count + 3) & ~3))
            put32(&record, 0, type)
            put32(&record, 4, record.count)
            record.replaceSubrange(8..<(8 + payload.count), with: payload)
            records.append(record)
            return self
        }

        func build() -> [UInt8] {
            var header = [UInt8](repeating: 0, count: 88)
            put32(&header, 0, 1)
            put32(&header, 4, 88)
            header.replaceSubrange(8..<40, with: MetafileChecks.ints(0, 0, 999, 999, 0, 0, 10000, 10000))
            put32(&header, 40, 0x464D4520)
            put32(&header, 44, 0x10000)
            header.replaceSubrange(72..<88, with: MetafileChecks.ints(1000, 1000, 100, 100))
            var end = [UInt8](repeating: 0, count: 20)
            put32(&end, 0, 14)
            put32(&end, 4, 20)
            put32(&end, 12, 16)
            put32(&end, 16, 20)
            var all: [UInt8] = header + Array(records.joined()) + end
            put32(&all, 48, all.count)
            return all
        }
    }

    // MARK: - WMF

    func testTranslatesWmfRecords() throws {
        // Placeable bounds of 1000 × 500 units at 1000 a inch; the window of 2000 × 1000 is mapped onto them.
        var svg = try translate(Wmf(1000, 500, 1000).add(0x20B, 0, 0).add(0x20C, 1000, 2000).add(0x41B, 100, 200, 0, 0).build())
        XCTAssertTrue(svg.attribute("", "width") == "72pt" && svg.attribute("", "height") == "36pt", "WMF: the placeable size.")
        XCTAssertEqual(drawn(svg, "path").map { $0.attribute("d") }, ["M0 0L100 0L100 50L0 50Z"], "WMF: the window maps onto the bounds.")

        // Objects take the lowest free slot: a font created after deleting the pen in slot 0 is selected as slot 0.
        svg = try translate(Wmf(1000, 1000, 1000).add(0x2FA, 0, 1, 0, 0, 0).add(0x2FC, 0, 0, 0, 0).add(0x1F0, 0)
            .raw(0x2FB, Self.shorts(-100, 0, 0, 0, 400) + [0, 0, 0, 204, 0, 0, 0, 0] + Array("Arial\0".utf8)).add(0x12D, 0)
            .raw(0x521, Self.shorts(3) + [0xCF, 0xF0, 0xE8, 0] + Self.shorts(500, 100)).build())
        let text = try XCTUnwrap(drawn(svg, "text").first)
        XCTAssertTrue(text.element.allText == "При" && text.attribute("transform")?.hasSuffix(" 100 500)") == true,
                      "WMF: TextOut in a Cyrillic font from the reused slot (\(text.element.allText)).")

        // The Symbol font's letters are the Greek ones.
        svg = try translate(Wmf(1000, 1000, 1000).raw(0x2FB, Self.shorts(-100, 0, 0, 0, 400) + [0, 0, 0, 2, 0, 0, 0, 0] + Array("Symbol\0".utf8)).add(0x12D, 0)
            .raw(0x521, Self.shorts(3) + Array("abp".utf8) + [0] + Self.shorts(0, 0)).build())
        XCTAssertEqual(drawn(svg, "text").map(\.element.allText), ["αβπ"], "WMF: Symbol letters.")

        // StretchDIB of one pixel.
        svg = try translate(Wmf(1000, 1000, 1000).raw(0xF43, Self.int(0xCC0020) + Self.shorts(0, 1, 1, 0, 0, 50, 50, 10, 10) + Self.bitmapInfo(1, 1, 24) + [0, 0, 255, 0]).build())
        XCTAssertEqual(drawn(svg, "image").map { $0.parent.attribute("", "transform") }, ["matrix(50 0 0 50 10 10)"], "WMF: StretchDIB.")

        // A palette selected names the colours of PALETTEINDEX values; SRCAND makes white clear.
        svg = try translate(Wmf(1000, 1000, 1000).raw(0xF7, Self.shorts(0x300, 2) + [0, 0, 0, 0, 0x11, 0x22, 0x33, 0]).add(0x234, 0)
            .raw(0x2FC, Self.shorts(0) + Self.int(0x01000001) + Self.shorts(0)).add(0x12D, 1).add(0x41B, 10, 10, 0, 0)
            .raw(0xF43, Self.int(0x8800C6) + Self.shorts(0, 1, 2, 0, 0, 50, 50, 10, 10) + Self.bitmapInfo(2, 1, 24) + [255, 255, 255, 0, 0, 0, 0, 0]).build())
        XCTAssertEqual(drawn(svg, "path").map { $0.attribute("fill") }, ["#112233"], "WMF: a palette colour.")
        XCTAssertEqual(try Self.png(try XCTUnwrap(drawn(svg, "image").first))[25], 6, "WMF: SRCAND draws white clear.")

        // EMF: PolyDraw, SmallTextOut, a DIB pattern brush in its average colour.
        svg = try translate(Emf().raw(56, Self.ints(0, 0, 0, 0, 3, 0, 0, 10, 0, 10, 10) + [6, 2, 3, 0])
            .raw(108, Self.ints(5, 6, 2, 0x300, 1, 0, 0) + Array("OK".utf8) + [0, 0])
            .raw(94, Self.ints(4, 0, 32, 40, 72, 8) + Self.bitmapInfo(2, 1, 24) + [0, 0, 0, 255, 255, 255, 0, 0]).add(37, 4).add(43, 0, 0, 5, 5).build())
        XCTAssertTrue(drawn(svg, "path")[0].attribute("d") == "M0 0L10 0L10 10Z" && drawn(svg, "path")[0].attribute("fill") == "none", "EMF: PolyDraw.")
        XCTAssertEqual(drawn(svg, "text").map(\.element.allText), ["OK"], "EMF: SmallTextOut.")
        XCTAssertEqual(drawn(svg, "path")[1].attribute("fill"), "#7f7f7f", "EMF: a pattern brush in its average colour.")

        // Without placeable bounds the first window is the picture, in screen pixels; without a window, what is drawn.
        svg = try translate(Wmf().add(0x20B, 0, 0).add(0x20C, 48, 96).add(0x41B, 48, 96, 0, 0).build())
        XCTAssertTrue(svg.attribute("", "width") == "72pt" && svg.attribute("", "viewBox") == "0 0 96 48", "WMF: the window sizes a plain WMF.")
        svg = try translate(Wmf().add(0x41B, 30, 40, 10, 20).build())
        XCTAssertEqual(svg.attribute("", "viewBox"), "20 10 20 20", "WMF: what is drawn sizes a plain WMF without a window.")
        XCTAssertThrowsError(try ImageConversion.toSvg(Wmf().add(0x102, 1).build()), "WMF: a plain WMF that draws nothing has no size.") {
            guard case .image = $0 as? RegletError else { return XCTFail("\($0)") }
        }
    }

    /// A WMF, placeable with bounds (0, 0, width, height) when a size is given.
    private final class Wmf {
        private let width, height, unitsPerInch: Int
        private var records: [[UInt8]] = []

        init(_ width: Int = 0, _ height: Int = 0, _ unitsPerInch: Int = 0) {
            (self.width, self.height, self.unitsPerInch) = (width, height, unitsPerInch)
        }

        /// Parameters as the records store them (often in reverse order: y before x).
        @discardableResult
        func add(_ function: Int, _ values: Int...) -> Wmf { raw(function, MetafileChecks.shorts(values)) }

        @discardableResult
        func raw(_ function: Int, _ parameters: [UInt8]) -> Wmf {
            var record = [UInt8](repeating: 0, count: 6 + ((parameters.count + 1) & ~1))
            put32(&record, 0, record.count / 2)
            record[4] = UInt8(function & 0xFF)
            record[5] = UInt8(function >> 8 & 0xFF)
            record.replaceSubrange(6..<(6 + parameters.count), with: parameters)
            records.append(record)
            return self
        }

        func build() -> [UInt8] {
            var output: [UInt8] = []
            if width > 0 {
                var placeable = [UInt8](repeating: 0, count: 22)
                put32(&placeable, 0, 0x9AC6CDD7)
                placeable.replaceSubrange(10..<16, with: MetafileChecks.shorts(width, height, unitsPerInch))
                output += placeable
            }
            let body = Array(records.joined()) + [3, 0, 0, 0, 0, 0]
            var header = [UInt8](repeating: 0, count: 18)
            header.replaceSubrange(0..<6, with: MetafileChecks.shorts(1, 9, 0x300))
            put32(&header, 6, (18 + body.count) / 2)
            header[10] = 8
            return output + header + body
        }
    }

    // MARK: - readers and the PDF

    private static let png1x1: [UInt8] = try! ImageConversion.toPng([0x42, 0x4D, 58, 0, 0, 0, 0, 0, 0, 0, 54, 0, 0, 0] + bitmapInfo(1, 1, 24) + [0, 0, 255, 0])

    private func document(_ blocks: Block...) throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks)])
    }

    /// A package written by Reglet with the bytes and name of one part swapped, and the references to its name changed.
    private func swapPart(_ package: [UInt8], _ isPart: (String) -> Bool, _ newName: String, _ newBytes: [UInt8]) throws -> [UInt8] {
        let zip = try ZipReader(package)
        let oldName = try XCTUnwrap(zip.allEntries.first { isPart($0.name) }?.name)
        let writer = ZipWriter()
        for entry in zip.allEntries {
            var bytes = try XCTUnwrap(try zip.read(entry.name))
            if entry.name == oldName {
                bytes = newBytes
            } else if entry.name.hasSuffix(".xml") || entry.name.hasSuffix(".rels") {
                bytes = Array(String(decoding: bytes, as: UTF8.self)
                    .replacingOccurrences(of: oldName, with: newName)
                    .replacingOccurrences(of: (oldName as NSString).lastPathComponent, with: (newName as NSString).lastPathComponent).utf8)
            }
            try writer.add(entry.name == oldName ? newName : entry.name, bytes)
        }
        return writer.finalize()
    }

    private func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> (bytes: [UInt8], warnings: [String]) {
        var output: [UInt8] = []
        let result = try DocumentWriter.write(document, to: &output, format: format)
        return (output, result.warnings.map(\.message))
    }

    private func read(_ bytes: [UInt8], _ format: DocumentFormat) throws -> ReadResult { try DocumentReader.read(bytes, format: format) }

    func testReadersTranslateMetafiles() throws {
        let emf = try fixture("shapes.emf"), wmf = try fixture("shapes.wmf")

        // DOCX: a picture part named .emf; the preview of an embedded object as WMF.
        var docx = try write(try document(try ImageBlock(Self.png1x1, mediaType: .png, width: try Length(points: 100), height: try Length(points: 75))), .docx).bytes
        docx = try swapPart(docx, { $0.hasPrefix("word/media/") }, "word/media/picture.emf", emf)
        var read = try self.read(docx, .docx)
        let picture = try XCTUnwrap(read.document.sections[0].blocks.compactMap { $0 as? ImageBlock }.first)
        XCTAssertTrue(picture.mediaType == .svg && picture.width?.points == 100, "DOCX: an EMF picture is read as SVG at its size.")
        XCTAssertEqual(read.warnings.map(\.message), [], "DOCX: no warnings.")

        let ole = try EmbeddedObject(
            [1, 2, 3], kind: .oleStorage, width: try Length(points: 100), height: try Length(points: 75), progId: "Excel.Sheet.12",
            preview: try ImageBlock(Self.png1x1, mediaType: .png))
        docx = try swapPart(try write(try document(ole), .docx).bytes, { $0.hasPrefix("word/media/object") }, "word/media/image1.wmf", wmf)
        let embedded = try XCTUnwrap(try self.read(docx, .docx).document.sections[0].blocks.compactMap { $0 as? EmbeddedObject }.first)
        XCTAssertEqual(embedded.preview?.mediaType, .svg, "DOCX: a WMF preview of an embedded object is read as SVG.")
        XCTAssertTrue(try write(try document(embedded), .docx).warnings.contains { $0.contains("placeholder") }, "DOCX: an SVG preview is written as a placeholder.")
        let odtWithPreview = try write(try document(embedded), .odt).bytes
        let reread = try XCTUnwrap(try self.read(odtWithPreview, .odt).document.sections[0].blocks.compactMap { $0 as? EmbeddedObject }.first)
        XCTAssertEqual(reread.preview?.mediaType, .svg, "ODT: an SVG preview is written and read back.")

        // ODT: a picture part named .wmf.
        var odt = try write(try document(try ImageBlock(Self.png1x1, mediaType: .png, width: try Length(points: 100), height: try Length(points: 75))), .odt).bytes
        odt = try swapPart(odt, { $0.hasPrefix("Pictures/") }, "Pictures/picture.wmf", wmf)
        XCTAssertEqual(try self.read(odt, .odt).document.sections[0].blocks.compactMap { $0 as? ImageBlock }.first?.mediaType, .svg, "ODT: a WMF picture is read as SVG.")

        // RTF: \emfblip and a plain \wmetafile8, sized by \picwgoal and \pichgoal.
        let plainWmf = Wmf().add(0x20B, 0, 0).add(0x20C, 100, 200).add(0x41B, 50, 100, 0, 0).build()
        func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined() }
        let rtf = "{\\rtf1\\ansi{\\pict\\emfblip\\picwgoal2000\\pichgoal1500 " + hex(emf) + "}\\par{\\pict\\wmetafile8\\picwgoal1440\\pichgoal720 "
            + hex(plainWmf) + "}\\par}"
        read = try RtfDocumentReader.read(Array(rtf.utf8))
        let images = read.document.sections[0].blocks.compactMap { $0 as? Paragraph }.flatMap(\.inlines).compactMap { $0 as? InlineImage }
        XCTAssertTrue(images.count == 2 && images.allSatisfy { $0.image.mediaType == .svg } && images[0].image.width?.points == 100
            && images[1].image.height?.points == 36, "RTF: EMF and WMF pictures are read as SVG at their goal size.")
        XCTAssertEqual(read.warnings.map(\.message), [], "RTF: no warnings.")

        // A file that only claims to be a metafile is reported, not taken as SVG.
        docx = try write(try document(try ImageBlock(Self.png1x1, mediaType: .png)), .docx).bytes
        docx = try swapPart(docx, { $0.hasPrefix("word/media/") }, "word/media/broken.emf", Array("not a metafile".utf8))
        read = try self.read(docx, .docx)
        XCTAssertTrue(!read.document.sections[0].blocks.contains { $0 is ImageBlock } && !read.warnings.isEmpty, "DOCX: a part named .emf that is none is reported.")
    }

    func testPdfDrawsMetafilesAsVectors() throws {
        let svg = try ImageConversion.toSvg(try fixture("shapes.emf"))
        let document = try document(
            try ImageBlock(svg, mediaType: .svg),
            Paragraph(inlines: [try TextRun(text: "Inline "), try InlineImage(svg, mediaType: .svg, width: try Length(points: 60), height: try Length(points: 45)),
                                try TextRun(text: " picture.")]))
        let (pdf, warnings) = try write(document, .pdf)
        XCTAssertEqual(warnings, [], "PDF: no warnings.")
        let content = Self.decompress(pdf)
        XCTAssertTrue(!content.contains("/Subtype /Image") && !content.contains("/Subtype/Image") && !String(decoding: pdf, as: UTF8.self).contains("/Subtype /Image"),
                      "PDF: the pictures are vectors, not images.")
        XCTAssertGreaterThan(content.components(separatedBy: " c\n").count, 20, "PDF: the curves are drawn.")
    }

    /// The FlateDecode streams of a PDF, inflated and joined (as .NET's `PdfStreams.Decompress`).
    private static func decompress(_ pdf: [UInt8]) -> String {
        var result = ""
        let filter = Array("/Filter /FlateDecode".utf8), start = Array("stream\n".utf8), end = Array("\nendstream".utf8)
        func find(_ needle: [UInt8], _ from: Int) -> Int? {
            guard from < pdf.count else { return nil }
            var index = from
            while index + needle.count <= pdf.count {
                if pdf[index] == needle[0] && Array(pdf[index..<(index + needle.count)]) == needle { return index }
                index += 1
            }
            return nil
        }
        var index = 0
        while let at = find(filter, index), let open = find(start, at), let close = find(end, open + start.count) {
            if let decoded = try? PdfStreamCompressor.decompress(Array(pdf[(open + start.count)..<close])) {
                result += String(decoding: decoded, as: UTF8.self)
            }
            index = close
        }
        return result
    }

    // MARK: - damaged and hostile files

    func testRejectsDamagedAndHostileFiles() throws {
        // Damaged copies of the fixtures and of hand-built pictures: an SVG or an image error, nothing else (never a trap).
        var random = SeededRandom(seed: 53)
        var originals = try FileManager.default.contentsOfDirectory(atPath: Self.fixtures.path).filter { !$0.hasSuffix(".svg") }.sorted().map { try fixture($0) }
        originals.append(Emf().raw(81, Self.stretchDiBits(0, 0, 0, 0, 2, 1, 0, 0, 20, 10, Self.bitmapInfo(2, 1, 24), [0, 0, 255, 255, 0, 0, 0, 0]))
            .add(75, 48, 1, 32, 1, 1, 16, 0, 0, 5, 5, 0, 0, 5, 5).build())
        originals.append(Wmf(100, 100, 100).raw(0xF43, Self.int(0xCC0020) + Self.shorts(0, 1, 1, 0, 0, 50, 50, 10, 10) + Self.bitmapInfo(1, 1, 24) + [0, 0, 255, 0]).build())
        // METAFILE_FUZZ=<n> runs more mutations, also of the pictures in METAFILE_CORPUS, when hunting traps locally.
        let rounds = Int(ProcessInfo.processInfo.environment["METAFILE_FUZZ"] ?? "") ?? 300
        if rounds != 300, let directory = ProcessInfo.processInfo.environment["METAFILE_CORPUS"] {
            originals += try FileManager.default.contentsOfDirectory(atPath: directory).sorted()
                .filter { $0.lowercased().hasSuffix(".emf") || $0.lowercased().hasSuffix(".wmf") }
                .map { [UInt8](try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent($0))) }
        }
        for original in originals {
            for _ in 0..<rounds {
                var bytes = original
                for _ in 0..<(1 + Int.random(in: 0..<8, using: &random)) {
                    bytes[Int.random(in: Swift.min(bytes.count - 1, 40)..<bytes.count, using: &random)] = UInt8.random(in: 0...255, using: &random)
                }
                if Int.random(in: 0..<4, using: &random) == 0 {
                    bytes = Array(bytes[..<Int.random(in: Swift.min(bytes.count - 1, 60)..<bytes.count, using: &random)])
                }
                do {
                    _ = try XmlPullParser.parse(try ImageConversion.toSvg(bytes))
                } catch let error as RegletError {
                    guard case .image = error else { return XCTFail("\(error)") }
                }
            }
        }

        // Hostile: a bitmap beyond the pixel limit, deep SaveDC, many clips, a huge point count; refused or bounded at once.
        let saves = Emf()
        for _ in 0..<5000 { saves.add(33) }
        let clips = Emf()
        for index in 0..<2000 { clips.add(30, 0, 0, 1000 - index % 900, 1000) }
        let hostile = [
            Emf().raw(81, Self.stretchDiBits(0, 0, 0, 0, 60_000, 60_000, 0, 0, 10, 10, Self.bitmapInfo(60_000, 60_000, 24), [])).build(),
            saves.add(43, 0, 0, 1, 1).build(),
            clips.add(43, 0, 0, 1, 1).build(),
            Emf().add(3, 0, 0, 0, 0, Int(Int32.max)).add(8, 0, 0, 0, 0, Int(Int32.max), Int(Int32.max)).build(),
        ]
        for bytes in hostile {
            let start = Date()
            var warnings: [String] = []
            do {
                let svg = try ImageConversion.toSvg(bytes, warnings: &warnings)
                XCTAssertLessThan(svg.count, 1_000_000, "A hostile picture stays small.")
            } catch let error as RegletError {
                guard case .image = error else { return XCTFail("\(error)") }
            }
            XCTAssertTrue(Date().timeIntervalSince(start) < 2 && !warnings.isEmpty,
                          "A hostile picture is bounded and reported (\(warnings.joined(separator: " | "))).")
        }

        // Values that overflow or records too short are damage: reported, never another error.
        let damaged = [
            Emf().raw(108, Self.ints(5, 6, 0x40000000, 0x100, 1, 0, 0)).add(43, 0, 0, 1, 1).build(),
            Emf().raw(81, Self.stretchDiBits(0, 0, 0, 0, 2, Int(Int32.min), 0, 0, 20, 10, Self.bitmapInfo(2, 1, 24), [0, 0, 255, 255, 0, 0, 0, 0])).add(43, 0, 0, 1, 1).build(),
            Wmf(100, 100, 100).add(0x2FB, 10, 0, 0, 0, 400).add(0x41B, 10, 10, 0, 0).build(),
        ]
        for bytes in damaged {
            var warnings: [String] = []
            _ = try ImageConversion.toSvg(bytes, warnings: &warnings)
            XCTAssertTrue(warnings.contains { $0.contains("damaged") }, "Damaged values are reported (\(warnings.joined(separator: " | "))).")
        }

        // Long text placed a character at a time, and a full WMF object table filled again and again, stay linear.
        let characters = 30_000
        let longText = Self.shorts(0, 0, characters, 0) + [UInt8](repeating: UInt8(ascii: "a"), count: characters) + Self.shorts([Int](repeating: -1, count: characters))
        let wmf = Wmf(1000, 1000, 1000)
        for _ in 0..<3 { wmf.raw(0xA32, longText) }
        let full = Wmf(1000, 1000, 1000)
        for _ in 0..<(Int(UInt16.max) + 200_000) { full.add(0x2FC, 0, 0, 0, 0) }
        for bytes in [wmf.build(), full.build()] {
            let start = Date()
            do {
                _ = try ImageConversion.toSvg(bytes)
            } catch let error as RegletError {
                guard case .image = error else { return XCTFail("\(error)") }
            }
            XCTAssertLessThan(Date().timeIntervalSince(start), 3, "Long text and a full object table take linear time.")
        }

        // An open path counts against the image size limit too.
        let path = Emf().add(59)
        for index in 0..<200_000 { path.add(42, 0, 0, 100_000 + index, 100_000) }
        XCTAssertThrowsError(try ImageConversion.toSvg(path.build()), "An open path beyond the image size limit is refused.")

        // A picture whose translation outgrows the image size limit is refused.
        let many = Emf()
        for index in 0..<400_000 { many.add(42, 0, 0, 100_000 + index, 100_000) }
        XCTAssertThrowsError(try ImageConversion.toSvg(many.build()), "A translation beyond the image size limit is refused.")
    }

    // MARK: - parity with .NET

    /// `METAFILE_CORPUS=<directory>`: every `.emf`/`.wmf` there gives the SVG bytes Reglet .NET wrote as `<file>.svg`
    /// (or fails as .NET did, where it wrote none). A difference is written as `<file>.swift.svg`.
    func testKeepsAuditCases() throws {
        // A record of more than a million points is left out: the size limit is only checked after a record.
        var warnings: [String] = []
        let tooMany = try ImageConversion.toSvg(Emf().raw(87, [UInt8](repeating: 0, count: 16) + Self.int(1_000_001) + [UInt8](repeating: 0, count: 4 * 1_000_001)).add(43, 0, 0, 10, 10).build(), warnings: &warnings)
        XCTAssertTrue(tooMany.count < 10_000 && warnings.contains("damaged records are left out"), "a polyline of over a million points is left out: \(warnings)")

        // Records of unknown types give one warning, without the type the file names.
        warnings = []
        _ = try translate(Emf().raw(1000, []).raw(1001, []).add(43, 0, 0, 10, 10).build(), &warnings)
        XCTAssertEqual(warnings, ["EMF records of an unknown type are left out"])
    }

    func testMatchesDotNetOnCorpus() throws {
        guard let directory = ProcessInfo.processInfo.environment["METAFILE_CORPUS"], !directory.isEmpty else {
            throw XCTSkip("METAFILE_CORPUS is not set.")
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: directory)
            .filter { $0.lowercased().hasSuffix(".emf") || $0.lowercased().hasSuffix(".wmf") }.sorted()
        var same = 0, samePixels = 0, refused = 0
        var differ: [String] = []
        for file in files {
            let url = URL(fileURLWithPath: directory).appendingPathComponent(file)
            let expected = try? Data(contentsOf: url.appendingPathExtension("svg"))
            let actual: [UInt8]?
            var warnings: [String] = []
            do {
                actual = try ImageConversion.toSvg([UInt8](try Data(contentsOf: url)), warnings: &warnings)
            } catch {
                actual = nil
                warnings.append("\(error)")
            }
            // The same warnings as the .NET probe writes, also those of the PDF the SVG is drawn into.
            var pdfWarnings: [String] = []
            if let actual {
                var pdf: [UInt8] = []
                let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [try ImageBlock(actual, mediaType: .svg)])])
                var seen = Set<String>()
                pdfWarnings = try DocumentWriter.write(document, to: &pdf, format: .pdf).warnings.map(\.message).filter { seen.insert($0).inserted }
            }
            print("\(file): \(warnings.joined(separator: " | "))" + (actual == nil ? "" : " || PDF: \(pdfWarnings.joined(separator: " | "))"))
            if let actual, let expected, [UInt8](expected) == actual {
                same += 1
            } else if let actual, let expected, try Self.withPixels([UInt8](expected)) == Self.withPixels(actual) {
                samePixels += 1
            } else if actual == nil && expected == nil {
                refused += 1
            } else {
                differ.append(file)
                if let actual { try Data(actual).write(to: url.appendingPathExtension("swift.svg")) }
            }
        }
        print("Metafile parity: \(files.count) files, \(same) byte-identical, \(samePixels) identical but for the compression of their PNG, "
            + "\(refused) refused by both, \(differ.count) different: \(differ.joined(separator: ", "))")
        XCTAssertEqual(differ, [])
    }

    /// The SVG with each PNG's compressed data replaced by its header and inflated rows: Swift's Deflate compresses the
    /// same rows into other bytes than .NET's zlib.
    private static func withPixels(_ svg: [UInt8]) throws -> String {
        let text = String(decoding: svg, as: UTF8.self)
        let marker = "data:image/png;base64,"
        var result = "", rest = Substring(text)
        while let range = rest.range(of: marker), let end = rest[range.upperBound...].firstIndex(of: "\"") {
            result += rest[..<range.upperBound]
            let png = [UInt8](Data(base64Encoded: String(rest[range.upperBound..<end])) ?? Data())
            var header: [UInt8] = [], compressed: [UInt8] = []
            var at = 8
            while at + 8 <= png.count {
                let length = be32(png, at), type = String(decoding: png[(at + 4)..<(at + 8)], as: UTF8.self)
                guard at + 12 + length <= png.count else { break }
                if type == "IHDR" { header = Array(png[(at + 8)..<(at + 8 + length)]) }
                if type == "IDAT" { compressed += png[(at + 8)..<(at + 8 + length)] }
                at += 12 + length
            }
            result += Data(header + (try PdfStreamCompressor.decompress(compressed))).base64EncodedString()
            rest = rest[end...]
        }
        return result + rest
    }
}
