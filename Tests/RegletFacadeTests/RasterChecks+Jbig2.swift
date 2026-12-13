import Foundation
import XCTest
@testable import RegletCore
@testable import RegletImaging
@testable import RegletPdf

/// JBIG2 images on PDF pages (ADR-0053 phase 7d), port of the JBIG2 parts of the .NET `RasterChecks.Images`: the
/// SerenityOS test files (BSD-2-Clause, `fixtures/jbig2`) against the image they encode, an image with global segments
/// on a page, damaged and hostile JBIG2 data.
extension RasterChecks {
    private static let jbig2Fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/jbig2")

    /// A JBIG2 fixture: the embedded stream and its global segments, if it has any.
    func jbig2(_ name: String) throws -> (data: [UInt8], globals: [UInt8]?) {
        let globals = Self.jbig2Fixtures.appendingPathComponent(name + ".globals.jb2")
        return ([UInt8](try Data(contentsOf: Self.jbig2Fixtures.appendingPathComponent(name + ".jb2"))),
                FileManager.default.fileExists(atPath: globals.path) ? [UInt8](try Data(contentsOf: globals)) : nil)
    }

    private func jbig2Reference(_ name: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: Self.jbig2Fixtures.appendingPathComponent(name)))
    }

    /// Every one of the `bitmap-*` files encodes the same 399 × 400 image another way; T.88's annex H example decodes as
    /// poppler decodes it. Every pixel the same.
    func testJbig2MatchesReference() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.jbig2Fixtures.path)
            .filter { $0.hasSuffix(".jb2") && !$0.hasSuffix(".globals.jb2") }.map { String($0.dropLast(4)) }.sorted()
        XCTAssertGreaterThanOrEqual(names.count, 110, "the JBIG2 fixtures are there")
        for name in names {
            let (data, globals) = try jbig2(name)
            let (width, height, reference) = name == "annex-h" ? (64, 56, "annex-h.raw") : (399, 400, "bitmap.raw")
            guard let bits = Jbig2Decoder.decode(data, globals: globals, width: width, height: height, maxPixels: 50_000_000, maxWork: 1_000_000_000).bits else {
                XCTFail("JBIG2 \(name): no image")
                continue
            }
            let expected = try jbig2Reference(reference)
            let rowBytes = (width + 7) / 8
            var differ = 0
            for y in 0..<height {
                for x in 0..<width {
                    let at = y * rowBytes + x / 8
                    differ += (bits[at] ^ expected[at]) & UInt8(0x80 >> (x % 8)) != 0 ? 1 : 0
                }
            }
            XCTAssertTrue(bits.count == expected.count && differ == 0, "JBIG2 \(name): \(differ) pixels differ from the reference")
        }
    }

    /// A JBIG2 image with global segments as a stencil mask: the black pixels are painted.
    func testJbig2ImageOnPage() throws {
        let (symbols, globals) = try jbig2("bitmap-symbol-global")
        let bitmap = try jbig2Reference("bitmap.raw")
        let page = try Picture(PdfRasterizer.renderPage(pdf([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 399 400] /Contents 4 0 R /Resources << /XObject << /Im 5 0 R >> >> >>",
            stream("q 1 0 0 rg 398.5 0 0 399.5 0 0.5 cm /Im Do Q"),
            binary(symbols, "/Type /XObject /Subtype /Image /Width 399 /Height 400 /ImageMask true /Filter /JBIG2Decode /DecodeParms << /JBIG2Globals 6 0 R >>"),
            binary(globals!),
        ]), pageNumber: 1, options: PdfRasterOptions(resolution: 72)))
        var differ = 0
        for y in 0..<400 {
            for x in 0..<399 {
                let black = bitmap[y * 50 + x / 8] & UInt8(0x80 >> (x % 8)) == 0
                differ += page.has(x, y, 255, black ? 0 : 255, black ? 0 : 255, 0) ? 0 : 1
            }
        }
        XCTAssertTrue(page.image.warnings.isEmpty && differ == 0, "a JBIG2 image with globals at its size: \(differ) pixels differ")
    }

    private func be(_ value: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)] }

    /// A JBIG2 segment of page 1: header (referring to at most one segment) and data.
    private func jbig2Segment(_ number: Int, _ type: Int, _ data: [UInt8], referred: Int = 0) -> [UInt8] {
        joined(be(number), [UInt8(type), referred > 0 ? 0x20 : 0], referred > 0 ? [UInt8(referred)] : [], [1], be(data.count), data)
    }

    /// Byte arrays one after the other (a chain of + takes Swift 6.0 on Linux too long to type-check).
    private func joined(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }

    private func jbig2Noise(_ length: Int) -> [UInt8] {
        var random = SplitMix(seed: UInt64(length))
        return (0..<length).map { _ in UInt8(random.next(256)) }
    }

    func testDamagedAndHostileJbig2() throws {
        // Damaged copies of the fixtures: an image of the asked size, or none when a limit is exceeded; never a crash.
        var random = SplitMix(seed: 73)
        #if DEBUG
        let (copies, work): (Int, Int64) = (30, 20_000_000)
        #else
        let (copies, work): (Int, Int64) = (150, 200_000_000)
        #endif
        for name in ["bitmap", "bitmap-mmr", "bitmap-refine-tpgron", "bitmap-symbol-symhuffrefine-textrefine", "bitmap-symbol-texthuffrefinecustomposdims",
                     "bitmap-symbol-context-reuse-refagg", "bitmap-halftone-10bpp-mmr", "bitmap-halftone-skip-grid", "bitmap-symbol-texthuff-runcodes32-34",
                     "bitmap-stripe-initially-unknown-height"] {
            let (original, globals) = try jbig2(name)
            for copy in 0..<copies {
                var bytes = original
                for _ in 0..<(1 + random.next(5)) { bytes[random.next(bytes.count)] = UInt8(random.next(256)) }
                if copy % 3 == 0 { bytes = Array(bytes.prefix(1 + random.next(bytes.count - 1))) }
                let output = Jbig2Decoder.decode(bytes, globals: globals, width: 399, height: 400, maxPixels: 50_000_000, maxWork: work).bits
                XCTAssertTrue(output == nil || output!.count == 50 * 400, "damaged JBIG2 data gives the image's size or exceeds a limit")
            }
        }

        // Page information of 2^31 × 2^31 pixels.
        let huge = try drawJbig2("q 50 0 0 50 0 0 cm /Im Do Q", jbig2Segment(1, 48, joined(be(0x7FFFFFFF), be(0x7FFFFFFF), [UInt8](repeating: 0, count: 11))), "/Width 1 /Height 1")
        XCTAssertTrue(huge.image.warnings.map(\.message).joined().contains("an image that cannot be decoded is left out"), "a huge JBIG2 page")

        // JBIG2 that costs too much: generic regions of 7,000 × 7,000 random pixels 30 times, a halftone of a million
        // cells of the largest pattern; ten such images on one page share its work limit; a region of no width and
        // 2^31 rows with typical prediction; a region of 2^32 × 2^32 pixels; a halftone grid of 2^32 × 2^31 cells; a dictionary of 2^32 symbols.
        // The work limit is lowered in the Debug build, which is many times slower; still above the 49 million pixels
        // of the images, so that the decoder runs.
        let saved = PdfPagePainter.maxWork
        #if DEBUG
        PdfPagePainter.maxWork = 100_000_000
        #endif
        defer { PdfPagePainter.maxWork = saved }
        let resources = "/Resources << /XObject << /Im 5 0 R >> >>"
        let dictionary = "/Type /XObject /Subtype /Image /Width 7000 /Height 7000 /ColorSpace /DeviceGray /BitsPerComponent 1 /Filter /JBIG2Decode"
        let pageInformation = jbig2Segment(1, 48, joined(be(7000), be(7000), [UInt8](repeating: 0, count: 11)))
        let at: [UInt8] = [3, 255, 253, 255, 2, 254, 254, 254]
        let region = jbig2Segment(2, 38, joined(be(7000), be(7000), be(0), be(0), [0, 0], at, jbig2Noise(5000)))
        let costly = binary(joined(pageInformation, (0..<30).flatMap { _ in region }), dictionary)
        try timed(page("q 100 0 0 100 0 0 cm /Im Do Q", resources, [costly]), "JBIG2 regions of 49 million pixels 30 times")
        let patterns = jbig2Segment(2, 16, joined([0, 255, 255], be(1), jbig2Noise(3000)))
        let halftone = jbig2Segment(3, 22, joined(be(7000), be(7000), be(0), be(0), [0, 0], be(1000), be(1000), be(0), be(0), [1, 0, 0, 0], jbig2Noise(3000)), referred: 2)
        try timed(page("q 100 0 0 100 0 0 cm /Im Do Q", resources, [binary(joined(pageInformation, patterns, halftone), dictionary)]), "a JBIG2 halftone of a million cells")
        try timed(page((0..<10).map { "q 100 0 0 100 0 0 cm /Im\($0) Do Q " }.joined(), "/Resources << /XObject << " + (0..<10).map { "/Im\($0) \(5 + $0) 0 R " }.joined() + ">> >>",
                       Array(repeating: costly, count: 10)), "ten costly JBIG2 images")
        func hostile(_ segments: [UInt8]...) -> [UInt8] {
            page("q 100 0 0 100 0 0 cm /Im Do Q", resources, [binary(joined(pageInformation, segments.flatMap { $0 }), dictionary)])
        }
        try timed(hostile(jbig2Segment(2, 38, joined(be(0), be(Int(Int32.max)), be(0), be(0), [0, 8], at, jbig2Noise(100)))), "a JBIG2 region of no width and 2^31 rows")
        try timed(hostile(jbig2Segment(2, 38, joined(be(-1), be(-1), be(0), be(0), [0, 0], at, jbig2Noise(100)))), "a JBIG2 region of 2^32 × 2^32 pixels")
        try timed(hostile(patterns, jbig2Segment(3, 22, joined(be(7000), be(7000), be(0), be(0), [0, 0], be(-1), be(Int(Int32.min) + 1), be(0), be(0), [1, 0, 0, 0], jbig2Noise(100)), referred: 2)),
                  "a JBIG2 halftone grid of 2^32 × 2^31 cells")
        // Refused at once; an image of 1,000 × 1,000 pixels, as drawing 49 million blank ones takes some 8 s in the Debug build.
        try timed(page("q 100 0 0 100 0 0 cm /Im Do Q", resources, [binary(joined(jbig2Segment(1, 48, joined(be(1000), be(1000), [UInt8](repeating: 0, count: 11))),
                jbig2Segment(2, 0, joined([0, 0], at, be(1), be(-1), jbig2Noise(100)))), dictionary.replacingOccurrences(of: "7000", with: "1000"))]),
                  "a JBIG2 dictionary of 2^32 symbols")
    }

    /// The audit of 2026-12-09 (in .NET): a text region naming one dictionary of 64 symbols many times pays for the
    /// references before the list is built, and more than four million are refused; a pattern dictionary of 500,000
    /// patterns of one pixel pays for each bitmap, not only for its pixel.
    func testJbig2PaysForReferencesAndBitmaps() throws {
        func bits(_ text: String) -> [UInt8] {
            let padded = text.padding(toLength: (text.count + 7) / 8 * 8, withPad: "0", startingAt: 0)
            return stride(from: 0, to: padded.count, by: 8).map { UInt8(String(Array(padded)[$0..<$0 + 8]), radix: 2)! }
        }
        let dictionary = jbig2Segment(0, 0, joined([0, 1], be(64), be(64), bits("010" + String(repeating: "0", count: 63) + "11111100000"), [UInt8](repeating: 0, count: 8), bits("0000010" + "00110000")))
        func naming(_ times: Int) -> [UInt8] {
            joined(dictionary, be(1), [6], be(Int(Int32(bitPattern: 0xE000_0000)) | times), [UInt8](repeating: 0, count: (times + 8) / 8), [UInt8](repeating: 0, count: times), [1], be(27),
                   be(1), be(1), be(0), be(0), [0, 0, 0], be(0), [0, 0, 0, 0])
        }
        let named = Jbig2Decoder.decode(naming(1_000), globals: nil, width: 8, height: 8, maxPixels: 50_000_000, maxWork: 1_000_000_000).work
        let refused = Jbig2Decoder.decode(naming(100_000), globals: nil, width: 8, height: 8, maxPixels: 50_000_000, maxWork: 1_000_000_000).work
        XCTAssertTrue(named >= 8 * 64_000 && refused < 1_000_000, "JBIG2 symbols named again and again: \(named) and \(refused) units")
        XCTAssertNil(Jbig2Decoder.decode(jbig2Segment(0, 16, joined([0, 1, 1], be(499_999))), globals: nil, width: 8, height: 8, maxPixels: 50_000_000, maxWork: 100_000_000).bits,
                     "500,000 JBIG2 patterns of one pixel exceed a work limit of 100 million")
    }

    private func drawJbig2(_ content: String, _ data: [UInt8], _ size: String) throws -> Picture {
        try draw(content, "/Resources << /XObject << /Im 5 0 R >> >>",
                 [binary(data, "/Type /XObject /Subtype /Image \(size) /ColorSpace /DeviceGray /BitsPerComponent 1 /Filter /JBIG2Decode")])
    }
}
