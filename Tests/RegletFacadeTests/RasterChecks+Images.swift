import Foundation
import XCTest
@testable import RegletCore
@testable import RegletImaging
import RegletPdf
@testable import RegletPdf

/// Images on PDF pages as PNG (ADR-0053 phases 7c and 7d), port of the .NET `RasterChecks.Images`: the JPEG and CCITT decoders
/// against libjpeg-turbo and libtiff, image XObjects and inline images placed, scaled and masked as poppler does,
/// damaged and hostile images; with `REGLET_PDFTOPPM`, pages of images compared with poppler.
extension RasterChecks {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures")

    private func fixture(_ folder: String, _ name: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: Self.fixtures.appendingPathComponent(folder).appendingPathComponent(name)))
    }

    private func faxCases() throws -> [[String]] {
        let text = String(decoding: try fixture("ccitt", "cases.txt"), as: UTF8.self)
        return text.split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.isEmpty }.map { $0.split(separator: " ").map(String.init) }
    }

    /// An image XObject as object 5 of a page drawing it.
    private func drawImage(_ content: String, _ samples: [UInt8], _ dictionary: String, _ more: [String] = []) throws -> Picture {
        try draw(content, "/Resources << /XObject << /Im 5 0 R >> /ExtGState << /G << /ca 0.5 >> >> >>",
                 [binary(samples, "/Type /XObject /Subtype /Image " + dictionary)] + more)
    }

    private static let fourColours: [UInt8] = [255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255]
    private static let gradient: [UInt8] = (0..<16).flatMap { (index: Int) -> [UInt8] in
        let red = UInt8(index % 4 * 60)
        let green = UInt8(index / 4 * 60)
        return [red, green, 0]
    }
    private static let checker: [UInt8] = (0..<64).map { ($0 % 8 + $0 / 8) % 2 == 0 ? 0 : 255 }

    private func throwsImage(_ action: () throws -> Void) -> Bool {
        do { try action() } catch RegletError.image { return true } catch { return false }
        return false
    }

    /// Each fixture decoded as libjpeg-turbo 3.2 decodes it: every sample the same.
    func testJpegMatchesLibjpeg() throws {
        let folder = Self.fixtures.appendingPathComponent("jpeg")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".jpg") }.sorted()
        XCTAssertGreaterThanOrEqual(files.count, 15, "the JPEG fixtures are there")
        for file in files {
            let image = try JpegDecoder.decode(try fixture("jpeg", file), colorTransform: nil, maxSamples: 100_000_000)
            let expected = try fixture("jpeg", String(file.dropLast(4)) + ".raw")
            XCTAssertEqual(image.samples.count, expected.count, "\(file): samples")
            let differ = zip(image.samples, expected).filter { $0 != $1 }.count
            XCTAssertEqual(differ, 0, "\(file): \(differ) samples differ from libjpeg")
        }
    }

    /// Group 4, Group 3 with EOLs, Modified Huffman byte-aligned, Group 3 two-dimensional, as libtiff encoded one page.
    func testCcittMatchesLibtiff() throws {
        let reference = try fixture("ccitt", "reference.raw")
        let (columns, rows) = (203, 77)
        for parts in try faxCases() {
            let bits = CcittDecoder.decode(try fixture("ccitt", parts[0] + ".bin"), k: Int(parts[1])!, columns: columns, rows: rows,
                                           endOfLine: parts[2] == "true", byteAlign: parts[3] == "true", blackIs1: true)
            var differ = 0
            for y in 0..<rows {
                for x in 0..<columns {
                    let bit = Int(bits[y * ((columns + 7) / 8) + x / 8] >> (7 - x % 8)) & 1
                    differ += bit == Int(reference[y * columns + x]) ? 0 : 1
                }
            }
            XCTAssertEqual(differ, 0, "CCITT \(parts[0]): pixels differ from libtiff")
        }
    }

    /// The pixel rules poppler's Splash follows (measured with pdftoppm).
    func testPlacesAndScalesImages() throws {
        let rgb2 = "/Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8"
        let placed = try drawImage("q 40 0 0 40 10.3 10.6 cm /Im Do Q", Self.fourColours, rgb2)
        XCTAssertTrue(placed.has(10, 49, 255, 0, 0, 0) && placed.has(29, 60, 255, 0, 0, 0) && placed.has(30, 60, 0, 255, 0, 0) && placed.has(50, 60, 0, 255, 0, 0), "an image's columns")
        XCTAssertTrue(placed.has(9, 60, 255, 255, 255, 0) && placed.has(51, 60, 255, 255, 255, 0) && placed.has(20, 48, 255, 255, 255, 0), "hard edges at the floor")
        XCTAssertTrue(placed.has(20, 68, 255, 0, 0, 0) && placed.has(20, 69, 0, 0, 255, 0) && placed.has(20, 89, 0, 0, 255, 0) && placed.has(20, 90, 255, 255, 255, 0), "an image's rows")

        let rgb4 = "/Width 4 /Height 4 /ColorSpace /DeviceRGB /BitsPerComponent 8"
        let grown = try drawImage("q 12 0 0 12 10 10 cm /Im Do Q", Self.gradient, rgb4)
        XCTAssertTrue(grown[11, 84].0 == 18 && grown[14, 84].0 == 73 && grown[19, 84].0 == 166 && grown[22, 84].0 == 180 && grown[23, 84].0 == 255, "bilinear growth")
        let repeated = try drawImage("q 60 0 0 60 30 30 cm /Im Do Q", Self.gradient, rgb4)
        XCTAssertTrue(repeated[44, 50].0 == 0 && repeated[45, 50].0 == 60 && repeated[52, 50].0 == 60, "repeated samples")
        let shrunk = try drawImage("q 4 0 0 4 10 10 cm /Im Do Q", Self.checker, "/Width 8 /Height 8 /ColorSpace /DeviceGray /BitsPerComponent 8")
        XCTAssertTrue(shrunk[10, 86].0 == 0 && shrunk[11, 86].0 == 127 && shrunk[12, 86].0 == 255 && shrunk[10, 87].0 == 127, "box averages")

        let turned = try drawImage("q 28.28 28.28 -28.28 28.28 50 10 cm /Im Do Q", Self.fourColours, rgb2)
        XCTAssertTrue(turned.has(50, 40, 0, 255, 0, 0) && turned.has(50, 80, 0, 0, 255, 0) && turned.has(30, 60, 255, 0, 0, 0) && turned.has(25, 70, 255, 255, 255, 0), "a turned image")
        let flipped = try drawImage("q 40 0 0 -40 10 90 cm /Im Do Q", Self.fourColours, rgb2)
        XCTAssertTrue(flipped.has(20, 15, 0, 0, 255, 0) && flipped.has(20, 45, 255, 0, 0, 0), "an image upside down")
        let mirrored = try drawImage("q -40 0 0 40 50 10 cm /Im Do Q", Self.fourColours, rgb2)
        XCTAssertTrue(mirrored.has(20, 60, 0, 255, 0, 0) && mirrored.has(40, 60, 255, 0, 0, 0), "a mirrored image")

        let clipped = try drawImage("q 10.5 10.5 50 50.2 re W n 100 0 0 100 0 0 cm /Im Do Q", [0], "/Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8")
        XCTAssertTrue(clipped.has(10, 60, 165, 165, 165, 0) && clipped.has(11, 60, 0, 0, 0, 0) && clipped.has(30, 39, 0, 0, 0, 0) && clipped.has(30, 38, 255, 255, 255, 0), "a clipped image")
    }

    func testImageColoursAndMasks() throws {
        XCTAssertTrue(try drawImage("q 50 0 0 50 0 0 cm /Im Do Q", [64], "/Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /Decode [1 0]").has(25, 75, 191, 191, 191, 1), "a Decode array")
        let indexed = try drawImage("q 80 0 0 10 10 10 cm /Im Do Q", [0x1F], "/Width 2 /Height 1 /ColorSpace [/Indexed /DeviceRGB 15 <FF000000FF00" + String(repeating: "0", count: 78) + "0000FF>] /BitsPerComponent 4")
        XCTAssertTrue(indexed.has(20, 85, 0, 255, 0, 0) && indexed.has(70, 85, 0, 0, 255, 0), "an indexed image of 4 bits")
        let bits = try drawImage("q 80 0 0 10 10 10 cm /Im Do Q", [0x55], "/Width 8 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 1")
        XCTAssertTrue(bits.has(15, 85, 0, 0, 0, 0) && bits.has(25, 85, 255, 255, 255, 0), "an image of 1 bit")
        XCTAssertTrue(try drawImage("q 50 0 0 50 0 0 cm /Im Do Q", [0x80, 0xFF, 0x00, 0x01, 0xFF, 0xFF], "/Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 16").has(25, 75, 128, 0, 255, 0), "an image of 16 bits")
        XCTAssertTrue(try drawImage("q 50 0 0 50 0 0 cm /Im Do Q", [255, 0, 0, 0], "/Width 1 /Height 1 /ColorSpace /DeviceCMYK /BitsPerComponent 8").has(25, 75, 0, 172, 239, 1), "a CMYK image")

        let stencil = try drawImage("1 0 0 rg q 80 0 0 10 10 10 cm /Im Do Q", [0x0F], "/Width 8 /Height 1 /ImageMask true")
        XCTAssertTrue(stencil.has(15, 85, 255, 0, 0, 0) && stencil.has(75, 85, 255, 255, 255, 0), "a stencil mask")
        let inverted = try drawImage("0 0 1 rg q 80 0 0 10 10 10 cm /Im Do Q", [0x0F], "/Width 8 /Height 1 /ImageMask true /Decode [1 0]")
        XCTAssertTrue(inverted.has(15, 85, 255, 255, 255, 0) && inverted.has(75, 85, 0, 0, 255, 0), "a stencil mask with Decode [1 0]")

        let soft = try drawImage("q 50 0 0 50 0 0 cm /Im Do Q", [255, 0, 0], "/Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask 6 0 R",
                                 [binary([128], "/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8")])
        XCTAssertTrue(soft.has(25, 75, 255, 127, 127, 0), "a soft mask")

        let keyed = try drawImage("q 80 0 0 10 10 10 cm /Im Do Q", [255, 0, 0, 0, 0, 255], "/Width 2 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Mask [0 10 0 10 240 255]")
        XCTAssertTrue(keyed.has(20, 85, 255, 0, 0, 0) && keyed.has(70, 85, 255, 255, 255, 0), "a colour key mask")
        let masked = try drawImage("q 80 0 0 10 10 10 cm /Im Do Q", [255, 0, 0, 0, 0, 255], "/Width 2 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Mask 6 0 R",
                                   [binary([0x40], "/Type /XObject /Subtype /Image /Width 2 /Height 1 /ImageMask true")])
        XCTAssertTrue(masked.has(20, 85, 255, 0, 0, 0) && masked.has(70, 85, 255, 255, 255, 0), "an explicit mask")
        XCTAssertTrue(try drawImage("/G gs q 50 0 0 50 0 0 cm /Im Do Q", [0], "/Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8").has(25, 75, 127, 127, 127, 1), "fill opacity")

        let inline = try draw("q 40 0 0 40 10 50 cm BI /W 2 /H 1 /CS /RGB /BPC 8 ID \u{FF}\u{0}\u{0}\u{0}\u{0}\u{FF} EI Q q 40 0 0 40 10 0 cm BI /W 1 /H 1 /CS /G /BPC 8 /F /AHx ID 80> EI Q")
        XCTAssertTrue(inline.has(20, 30, 255, 0, 0, 0) && inline.has(40, 30, 0, 0, 255, 0) && inline.has(20, 80, 128, 128, 128, 0), "inline images")
        let named = try draw("q 40 0 0 40 10 10 cm BI /W 1 /H 1 /CS /P /BPC 8 ID \u{1} EI Q", "/Resources << /ColorSpace << /P [/Indexed /DeviceRGB 1 <FFFFFF00FF00>] >> >>")
        XCTAssertTrue(named.has(20, 70, 0, 255, 0, 0), "an inline image in a named colour space")
    }

    /// A JPEG and a fax image at one pixel a sample: the page shows exactly what the decoders give.
    func testDecodedImagesOnPages() throws {
        let expected = try fixture("jpeg", "rgb-420-progressive.raw")
        let page = try drawImage("q 60.5 0 0 44.5 0 0.5 cm /Im Do Q", try fixture("jpeg", "rgb-420-progressive.jpg"),
                                 "/Width 61 /Height 45 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode")
        var differ = 0
        for y in 0..<45 {
            for x in 0..<61 {
                let at = (y * 61 + x) * 3
                differ += page.has(x, 55 + y, Int(expected[at]), Int(expected[at + 1]), Int(expected[at + 2]), 0) ? 0 : 1
            }
        }
        XCTAssertEqual(differ, 0, "a JPEG at its size: pixels differ from libjpeg")

        let reference = try fixture("ccitt", "reference.raw")
        let faxPage = try Picture(PdfRasterizer.renderPage(pdf([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 203 77] /Contents 4 0 R /Resources << /XObject << /Im 5 0 R >> >> >>",
            stream("q 202.5 0 0 76.5 0 0.5 cm /Im Do Q"),
            binary(try fixture("ccitt", "g4.bin"), "/Type /XObject /Subtype /Image /Width 203 /Height 77 /ImageMask true /Filter /CCITTFaxDecode /DecodeParms << /K -1 /Columns 203 /Rows 77 >>"),
        ]), pageNumber: 1, options: PdfRasterOptions(resolution: 72)))
        differ = 0
        for y in 0..<77 {
            for x in 0..<203 {
                let shade = reference[y * 203 + x] == 1 ? 0 : 255
                differ += faxPage.has(x, y, shade, shade, shade, 0) ? 0 : 1
            }
        }
        XCTAssertEqual(differ, 0, "a Group 4 image at its size: pixels differ from libtiff")
    }

    func testReportsImagesNotDrawn() throws {
        func warnings(_ dictionary: String, _ data: [UInt8]) throws -> String {
            try drawImage("q 50 0 0 50 0 0 cm /Im Do Q", data, dictionary).image.warnings.map(\.message).joined(separator: " | ")
        }

        XCTAssertTrue(try warnings("/Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /JPXDecode", [0, 0, 0]).contains("an image that cannot be decoded is left out"), "damaged JPEG 2000")
        XCTAssertTrue(try warnings("/Width 10000 /Height 10000 /ColorSpace /DeviceGray /BitsPerComponent 1", [0]).contains("images of more than 50 million pixels are left out"), "a huge image")
        XCTAssertTrue(try warnings("/Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode", [0xFF, 0xD8, 0xFF, 0xD9]).contains("an image that cannot be decoded is left out"), "a JPEG without a frame")
        XCTAssertTrue(try warnings("/Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 3", [0]).contains("an image that cannot be decoded is left out"), "3 bits a sample")
    }

    func testDamagedAndHostileImages() throws {
        // Damaged copies of the JPEGs and fax data: an image or an image error, never a crash.
        var random = SplitMix(seed: 73)
        for name in ["rgb-420.jpg", "rgb-420-progressive.jpg", "cmyk-progressive.jpg", "rgb-mixed.jpg", "rgb-420-restart.jpg"] {
            let original = try fixture("jpeg", name)
            for copy in 0..<300 {
                var bytes = original
                for _ in 0..<(1 + random.next(7)) { bytes[random.next(bytes.count)] = UInt8(random.next(256)) }
                if copy % 3 == 0 { bytes = Array(bytes[..<(2 + random.next(bytes.count - 2))]) }
                do { _ = try JpegDecoder.decode(bytes, colorTransform: nil, maxSamples: 100_000_000) } catch RegletError.image {}
            }
        }

        for parts in try faxCases() {
            let original = try fixture("ccitt", parts[0] + ".bin")
            for _ in 0..<200 {
                var bytes = original
                for _ in 0..<(1 + random.next(7)) { bytes[random.next(bytes.count)] = UInt8(random.next(256)) }
                let output = CcittDecoder.decode(bytes, k: Int(parts[1])!, columns: 203, rows: 77, endOfLine: parts[2] == "true", byteAlign: parts[3] == "true", blackIs1: false)
                XCTAssertEqual(output.count, 26 * 77, "damaged fax data still gives the image's size")
            }
        }

        // A JPEG claiming 65,535 × 65,535 is refused before anything is allocated.
        var huge = try fixture("jpeg", "gray.jpg")
        let frame = indexOf(huge, [0xFF, 0xC0])
        for offset in 5...8 { huge[frame + offset] = 0xFF }
        XCTAssertTrue(throwsImage { _ = try JpegDecoder.decode(huge, colorTransform: nil, maxSamples: 128_000_000) }, "a JPEG of 65,535 × 65,535")

        // A progressive JPEG whose last scan repeats 50,000 times: refused by the scan budget, quickly.
        let progressive = try fixture("jpeg", "gray-progressive.jpg")
        let lastScan = lastIndexOf(progressive, [0xFF, 0xDA])
        let scan = progressive[lastScan..<(progressive.count - 2)]
        var bomb = Array(progressive.dropLast(2))
        bomb.reserveCapacity(bomb.count + scan.count * 50_000 + 2)
        for _ in 0..<50_000 { bomb.append(contentsOf: scan) }
        bomb.append(contentsOf: [0xFF, 0xD9])
        let start = Date()
        XCTAssertTrue(throwsImage { _ = try JpegDecoder.decode(bomb, colorTransform: nil, maxSamples: 128_000_000) }, "50,000 scans refused")
        // The budget stops it after about a million blocks; a debug build on Linux needs some 10 s for them.
        XCTAssertLessThan(Date().timeIntervalSince(start), 30, "50,000 scans refused quickly")

        // Hostile pages end in time. The work limit is lowered in the Debug build, which is many times slower.
        let saved = PdfPagePainter.maxWork
        #if DEBUG
        PdfPagePainter.maxWork = 10_000_000
        #endif
        defer { PdfPagePainter.maxWork = saved }
        let resources = "/Resources << /XObject << /Im 5 0 R >> >>"
        let gray = binary([UInt8](repeating: 0, count: 1000 * 1000), "/Type /XObject /Subtype /Image /Width 1000 /Height 1000 /ColorSpace /DeviceGray /BitsPerComponent 8")
        try timed(page(String(repeating: "q 1 0 0 1 10 10 cm /Im Do Q ", count: 200_000), resources, [gray]), "an image drawn 200,000 times")
        try timed(page(String(repeating: "q 100 0 0 100 0 0 cm /Im Do Q ", count: 2000), resources, [gray]), "a million pixels shrunk 2,000 times")
        try timed(page("q 7071067 7071067 -7071067 7071067 50 -100000 cm /Im Do Q", resources, [gray]), "an image turned and enlarged ten million times")
        try timed(page("BI /W 100 /H 100 /CS /G /BPC 8 /F /AHx ID 00", ""), "an inline image without EI")
        try timed(page("q 50 0 0 50 0 0 cm /Im Do Q", resources,
                       [binary([0], "/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /SMask 5 0 R")]), "a soft mask that is its own image")

        // Audit cases of .NET: sides whose product overflows, a billion-fold zoom, a fax of 40,000 vertical codes a row,
        // JPEG scans of no components, a fax narrower and wider than its image.
        try timed(page("q 50 0 0 50 0 0 cm /Im Do Q", resources,
                       [binary([0], "/Type /XObject /Subtype /Image /Width 4294967296 /Height 4294967296 /ColorSpace /DeviceGray /BitsPerComponent 8")]), "an image of 2^32 × 2^32")
        try timed(page(String(repeating: "q 1000000000 0 0 1000000000 -999999990 -999999990 cm /Im Do Q ", count: 10_000), resources,
                       [binary(Self.fourColours, "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Interpolate true")]), "an image zoomed a billion times")
        var vertical = [UInt8](repeating: 0, count: 40_000 * 3 / 8 * 40)
        var bit = 0
        while bit < vertical.count * 8 {
            // VL1 is 010.
            vertical[(bit + 1) / 8] |= UInt8(0x80 >> ((bit + 1) % 8))
            bit += 3
        }
        try timed(page("q 100 0 0 100 0 0 cm /Im Do Q", resources,
                       [binary(vertical, "/Type /XObject /Subtype /Image /Width 10000 /Height 40 /ImageMask true /Filter /CCITTFaxDecode /DecodeParms << /K -1 /Columns 10000 >>")]), "a fax of 40,000 vertical codes a row")
        var empty = Array(try fixture("jpeg", "gray.jpg").dropLast(2))
        for _ in 0..<130_000 { empty.append(contentsOf: [0xFF, 0xDA, 0x00, 0x06, 0x00, 0x00, 0x3F, 0x00] as [UInt8]) }
        empty.append(contentsOf: [0xFF, 0xD9] as [UInt8])
        XCTAssertTrue(throwsImage { _ = try JpegDecoder.decode(empty, colorTransform: nil, maxSamples: 128_000_000) }, "scans without components")
        // A marker in the last bytes of a JPEG, its length cut off: the image before it stays.
        let cutJpeg = Array(try fixture("jpeg", "gray.jpg").dropLast(2))
        let whole = try JpegDecoder.decode(cutJpeg, colorTransform: nil, maxSamples: 128_000_000).samples
        for tail: [UInt8] in [[0xFF, 0xE1], [0xFF, 0xE1, 0x40]] {
            XCTAssertEqual(try JpegDecoder.decode(cutJpeg + tail, colorTransform: nil, maxSamples: 128_000_000).samples, whole, "a JPEG ending inside a marker's length")
        }
        let g4 = try fixture("ccitt", "g4.bin")
        for width in [150, 260] {
            let faxImage = try draw("q 100 0 0 100 0 0 cm /Im Do Q", resources,
                                    [binary(g4, "/Type /XObject /Subtype /Image /Width \(width) /Height 100 /ColorSpace /DeviceGray /BitsPerComponent 1 /Filter /CCITTFaxDecode /DecodeParms << /K -1 /Columns 203 /BlackIs1 true >>")])
            XCTAssertTrue(faxImage.image.warnings.isEmpty && faxImage.has(50, 95, 0, 0, 0, 0), "a fax of 203 columns in an image \(width) wide, rows beyond the data black with BlackIs1")
        }

        // Damaged pages with images: an image or a validation error.
        let jpegPage = page("q 61 0 0 45 0 0 cm /Im Do Q BI /W 4 /H 4 /CS /RGB /BPC 8 ID 0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF EI", resources,
                            [binary(try fixture("jpeg", "rgb-420.jpg"), "/Type /XObject /Subtype /Image /Width 61 /Height 45 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode")])
        for _ in 0..<300 {
            var bytes = jpegPage
            for _ in 0..<(1 + random.next(5)) { bytes[random.next(bytes.count)] = UInt8(random.next(256)) }
            do { _ = try PdfRasterizer.renderPage(bytes, pageNumber: 1) } catch RegletError.validation {}
        }
    }

    private func indexOf(_ data: [UInt8], _ pattern: [UInt8]) -> Int {
        var index = 0
        while index + pattern.count <= data.count {
            if Array(data[index..<index + pattern.count]) == pattern { return index }
            index += 1
        }
        return -1
    }

    private func lastIndexOf(_ data: [UInt8], _ pattern: [UInt8]) -> Int {
        var index = data.count - pattern.count
        while index >= 0 {
            if Array(data[index..<index + pattern.count]) == pattern { return index }
            index -= 1
        }
        return -1
    }

    /// With REGLET_PDFTOPPM set: pages of every kind of image drawn as poppler draws them, nearly to the sample.
    func testImagesMatchPoppler() throws {
        guard let pdftoppm = ProcessInfo.processInfo.environment["REGLET_PDFTOPPM"], !pdftoppm.isEmpty else {
            throw XCTSkip("REGLET_PDFTOPPM not set.")
        }

        var random = SplitMix(seed: 9)
        func noise(_ length: Int) -> [UInt8] { (0..<length).map { _ in UInt8(random.next(256)) } }
        let ramp: [UInt8] = (0..<400).map { UInt8($0 % 20 * 13) }
        let keyedPixels: [UInt8] = (0..<64).flatMap { (index: Int) -> [UInt8] in index % 3 == 0 ? [0, 0, 255] : [200, 50, 0] }
        let pages: [(String, String, [String])] = [
            ("placement", "q 40 0 0 40 10.3 10.6 cm /Im0 Do Q q 12 0 0 12 60 10 cm /Im1 Do Q q 28.28 28.28 -28.28 28.28 150 60 cm /Im0 Do Q q 4 0 0 4 10 160 cm /Im2 Do Q q 30 0 0 -36 110 190 cm /Im1 Do Q",
             [binary(Self.fourColours, "/Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8"), binary(Self.gradient, "/Width 4 /Height 4 /ColorSpace /DeviceRGB /BitsPerComponent 8"),
              binary(Self.checker, "/Width 8 /Height 8 /ColorSpace /DeviceGray /BitsPerComponent 8")]),
            ("jpeg", "q 40 0 0 30 5 160 cm /Im0 Do Q q 122 0 0 90 50 100 cm /Im1 Do Q q 61 0 0 45 5 40 cm /Im2 Do Q q 100 0 0 80 90 5 cm /Im3 Do Q",
             [binary(try fixture("jpeg", "rgb-420.jpg"), "/Width 61 /Height 45 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode"),
              binary(try fixture("jpeg", "rgb-420-progressive.jpg"), "/Width 61 /Height 45 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode"),
              binary(try fixture("jpeg", "cmyk.jpg"), "/Width 61 /Height 45 /ColorSpace /DeviceCMYK /BitsPerComponent 8 /Filter /DCTDecode /Decode [1 0 1 0 1 0 1 0]"),
              binary(try fixture("jpeg", "gray.jpg"), "/Width 61 /Height 45 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode")]),
            ("masks", "0.8 0.1 0.1 rg 0 0 200 200 re f 0 0 1 rg q 90 0 0 90 5 105 cm /Im0 Do Q q 20 0 0 20 100 170 cm /Im0 Do Q q 0 0.5 0 rg 60 0 0 60 130 100 cm /Im0 Do Q q 80 0 0 80 10 10 cm /Im1 Do Q q 50 0 0 50 100 10 cm /Im2 Do Q",
             [binary(noise(120), "/Width 30 /Height 30 /ImageMask true /BitsPerComponent 1 /Decode [1 0]"),
              binary(noise(1200), "/Width 20 /Height 20 /ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask 8 0 R"),
              binary(keyedPixels, "/Width 8 /Height 8 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Mask [0 10 0 10 240 255]"),
              binary(ramp, "/Width 20 /Height 20 /ColorSpace /DeviceGray /BitsPerComponent 8")]),
            ("fax", "q 150 0 0 57 5 130 cm /Im0 Do Q 0 0.5 0 rg q 120 0 0 45 10 60 cm /Im1 Do Q q 1 0 0 rg 300 0 0 100 0 -60 cm /Im1 Do Q",
             [binary(try fixture("ccitt", "g4.bin"), "/Width 203 /Height 77 /ColorSpace /DeviceGray /BitsPerComponent 1 /Filter /CCITTFaxDecode /DecodeParms << /K -1 /Columns 203 /Rows 77 /BlackIs1 true >>"),
              binary(try fixture("ccitt", "g3-2d-fill.bin"), "/Width 203 /Height 77 /ImageMask true /Filter /CCITTFaxDecode /DecodeParms << /K 1 /Columns 203 /EndOfLine true /EncodedByteAlign true >>")]),
            ("jbig2", "q 120 0 0 120 5 75 cm /Im0 Do Q 0 0 0.6 rg q 70 0 0 70 125 120 cm /Im1 Do Q q 1 0 0 rg 200 0 0 70 0 0 cm /Im2 Do Q",
             [binary(try jbig2("bitmap-halftone-grid").data, "/Width 399 /Height 400 /ColorSpace /DeviceGray /BitsPerComponent 1 /Filter /JBIG2Decode"),
              binary(try jbig2("bitmap-symbol-texthuffrefine").data, "/Width 399 /Height 400 /ImageMask true /Filter /JBIG2Decode"),
              binary(try jbig2("bitmap-mmr").data, "/Width 399 /Height 400 /ImageMask true /Decode [1 0] /Filter /JBIG2Decode")]),
            ("jpx", (0..<8).map { "q 45 0 0 60 \(3 + $0 % 4 * 49) \(120 - $0 / 4 * 100) cm /Im\($0) Do Q " }.joined(),
             [binary(try jpx("rgb-97-layers.jp2"), "/Width 61 /Height 47 /Filter /JPXDecode"),
              binary(try jpx("gray16-53.j2k"), "/Width 40 /Height 30 /ColorSpace /DeviceGray /Filter /JPXDecode"),
              binary(try jpx("signed12.j2k"), "/Width 32 /Height 24 /Filter /JPXDecode"),
              binary(try jpx("palette.jp2"), "/Width 37 /Height 29 /Filter /JPXDecode"),
              binary(try jpx("palette.jp2"), "/Width 37 /Height 29 /ColorSpace [/Indexed /DeviceRGB 15 <"
                  + (0..<16).map { String(format: "%02X%02X%02X", $0 * 16, 255 - $0 * 16, $0 * 40 % 256) }.joined() + ">] /Filter /JPXDecode"),
              binary(try jpx("rgba.jp2"), "/Width 50 /Height 40 /Filter /JPXDecode"),
              binary(try jpx("cmyk.j2k"), "/Width 40 /Height 30 /Filter /JPXDecode"),
              binary(try jpx("big-tiles-97.jp2"), "/Width 129 /Height 97 /ColorSpace /DeviceRGB /Decode [1 0 1 0 1 0] /Filter /JPXDecode")]),
            // CIE-based colours (as .NET CieColoursMatchPoppler): Lab fills of two white points and a narrow range, CalRGB and
            // CalGray fills, a Lab stroke and axial shading, Lab, CalRGB, CalGray and indexed-over-Lab images.
            ("cie", Self.cieContent,
             [binary(Self.cieRamp, "/Width 16 /Height 16 /ColorSpace \(Self.lab3) /BitsPerComponent 8"),
              binary(Self.cieRamp, "/Width 16 /Height 16 /ColorSpace \(Self.calRgb) /BitsPerComponent 8"),
              binary(Self.cieGray, "/Width 16 /Height 16 /ColorSpace \(Self.calGray) /BitsPerComponent 8"),
              binary(Self.cieGray.map { $0 % 8 }, "/Width 16 /Height 16 /ColorSpace [/Indexed \(Self.lab1) 7 <\(Self.cieLookup)>] /BitsPerComponent 8")]),
        ]

        for (name, content, images) in pages {
            let names = images.indices.map { "/Im\($0) \(5 + $0) 0 R" }.joined(separator: " ")
            let objects = [
                "<< /Type /Catalog /Pages 2 0 R >>",
                "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Contents 4 0 R /Resources << /XObject << \(names) >> \(name == "cie" ? Self.cieResources : "") >> >>",
                stream(content),
            ] + images.map { $0.replacingOccurrences(of: "<< /Length", with: "<< /Type /XObject /Subtype /Image /Length") }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("reglet-images-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let input = directory.appendingPathComponent(name + ".pdf")
            let bytes = pdf(objects)
            try Data(bytes).write(to: input)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: pdftoppm)
            process.arguments = ["-r", "72", "-singlefile", "-png", input.path, directory.appendingPathComponent("poppler").path]
            try process.run()
            process.waitUntilExit()

            let poppler = try PdfPngDecoder.decode([UInt8](try Data(contentsOf: directory.appendingPathComponent("poppler.png"))))
            let ours = try Picture(PdfRasterizer.renderPage(bytes, pageNumber: 1, options: PdfRasterOptions(resolution: 72)))
            let samples = poppler.colorSpace == "DeviceGray" ? poppler.samples.flatMap { [$0, $0, $0] } : poppler.samples
            XCTAssertEqual(samples.count, ours.samples.count, "\(name): the same size as poppler")
            var total = 0
            for index in samples.indices where index < ours.samples.count { total += abs(Int(samples[index]) - Int(ours.samples[index])) }
            let mean = Double(total) / Double(max(samples.count, 1))
            print("Raster: \(name) images against poppler, mean difference \(String(format: "%.3f", mean)).")
            XCTAssertLessThan(mean, 0.02, "\(name) images as poppler draws them")
        }
    }

    static let lab1 = "[/Lab << /WhitePoint [0.9505 1 1.089] >>]"
    static let lab2 = "[/Lab << /WhitePoint [0.9642 1 0.8249] /BlackPoint [0 0 0] >>]"
    static let lab3 = "[/Lab << /WhitePoint [0.9505 1 1.089] /Range [-50 50 -40 60] >>]"
    static let calRgb = "[/CalRGB << /WhitePoint [0.9505 1 1.089] /Gamma [2.2 1.8 2.4] /Matrix [0.4124 0.2126 0.0193 0.3576 0.7152 0.1192 0.1805 0.0722 0.9505] >>]"
    static let calGray = "[/CalGray << /WhitePoint [0.9642 1 0.8249] /Gamma 1.8 >>]"
    static let cieRamp: [UInt8] = (0..<256).flatMap { (index: Int) -> [UInt8] in [UInt8(index % 16 * 17), UInt8(index / 16 * 17), UInt8(index * 7 % 256)] }
    static let cieGray: [UInt8] = stride(from: 0, to: cieRamp.count, by: 3).map { cieRamp[$0] }
    static let cieLookup: String = (0..<8).map { (index: Int) -> String in String(format: "%02X%02X%02X", index * 32, 255 - index * 30, index * 20 + 40) }.joined()
    static let cieResources = "/ColorSpace << /L1 \(lab1) /L2 \(lab2) /L3 \(lab3) /C1 \(calRgb) /G1 \(calGray) >> "
        + "/Shading << /Sh << /ShadingType 2 /ColorSpace \(lab2) /Coords [100 0 195 0] /Function << /FunctionType 2 /Domain [0 1] /C0 [20 -50 -50] /C1 [90 60 60] /N 1 >> >> >>"
    static var cieContent: String {
        let labs: [(Double, Double, Double)] = [(50, 0, 0), (75, 40, -30), (30, -60, 50), (90, 10, 80), (20, 70, -90), (60, -100, -100), (100, 0, 0), (5, 20, 20)]
        var content = ""
        for (index, (l, a, b)) in labs.enumerated() {
            let (x, y) = (5 + index % 4 * 24, 175 - index / 4 * 24)
            let lab = "\(Int(l)) \(Int(a)) \(Int(b)) sc"
            content += "/L1 cs \(lab) \(x) \(y) 20 20 re f /L2 cs \(lab) \(x + 100) \(y) 20 20 re f /L3 cs \(lab) \(x) \(y - 50) 20 20 re f\n"
        }
        content += "/C1 cs 0.2 0.5 0.8 sc 105 125 20 20 re f 0.9 0.1 0.3 sc 129 125 20 20 re f /G1 cs 0.2 sc 153 125 20 20 re f 0.8 sc 177 125 20 20 re f\n"
        content += "/L1 CS 60 -40 70 SC 4 w 105 110 m 195 110 l S q 100 60 95 40 re W n /Sh sh Q\n"
        return content + "q 45 0 0 45 5 5 cm /Im0 Do Q q 45 0 0 45 52 5 cm /Im1 Do Q q 45 0 0 45 100 5 cm /Im2 Do Q q 45 0 0 45 148 5 cm /Im3 Do Q"
    }
}
