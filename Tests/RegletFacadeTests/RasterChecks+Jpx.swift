import Foundation
import XCTest
@testable import RegletCore
@testable import RegletImaging
@testable import RegletPdf

/// JPEG 2000 images on PDF pages (ADR-0053 phase 7d), port of the JPEG 2000 parts of the .NET `RasterChecks.Images`:
/// the decoder against OpenJPEG on the fixtures made with opj_compress, damaged and hostile JPEG 2000 data.
extension RasterChecks {
    private static let jpxFixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/jpx")

    /// A JPEG 2000 fixture.
    func jpx(_ name: String) throws -> [UInt8] { [UInt8](try Data(contentsOf: Self.jpxFixtures.appendingPathComponent(name))) }

    /// The decoder against OpenJPEG 2.5.4 (opj_decompress, which poppler decodes with): every sample the same.
    func testJpxMatchesOpenJpeg() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.jpxFixtures.path)
            .filter { $0.hasSuffix(".j2k") || $0.hasSuffix(".jp2") }.sorted()
        XCTAssertGreaterThanOrEqual(names.count, 44, "the JPEG 2000 fixtures are there")
        var failures: [String] = []
        for name in names {
            let decoded = JpxDecoder.decode(try jpx(name), palette: true, maxSamples: 50_000_000, maxWork: 1_000_000_000)
            let expected = try jpx(String(name.dropLast(4)) + ".raw")
            guard let image = decoded.image else {
                failures.append("\(name): not decoded")
                continue
            }
            let actual = Self.jpxRaw(image)
            let differ = zip(actual, expected).filter { $0 != $1 }.count
            if differ > 0 || actual.count != expected.count {
                failures.append("\(name): \(differ) bytes differ, \(actual.count) against \(expected.count) bytes")
            }
        }
        XCTAssertTrue(failures.isEmpty, "JPEG 2000 against OpenJPEG: " + failures.joined(separator: "; "))
    }

    /// A decoded image as opj_decompress writes it raw: each component in turn, one or two bytes a sample (signed ones cut
    /// to their precision), little-endian.
    private static func jpxRaw(_ image: JpxImage) -> [UInt8] {
        var bytes: [UInt8] = []
        for component in image.components {
            for sample in component.data {
                let value = Int(sample) & ((1 << component.precision) - 1)
                bytes.append(UInt8(truncatingIfNeeded: value))
                if component.precision > 8 { bytes.append(UInt8(truncatingIfNeeded: value >> 8)) }
            }
        }
        return bytes
    }

    func testDamagedAndHostileJpx() throws {
        // Damaged copies of the fixtures: an image or none, never a crash.
        var random = SplitMix(seed: 41)
        #if DEBUG
        let copies = 20
        #else
        let copies = 150
        #endif
        for name in ["rgb-97-layers.jp2", "big-rpcl.j2k", "big-tiles.j2k", "rgb-all-modes.j2k", "rgb-sop-eph.j2k", "rgb-roi.j2k", "big-poc.j2k",
                     "palette.jp2", "subsampled.j2k", "big-tiny-precincts.j2k"] {
            let original = try jpx(name)
            for copy in 0..<copies {
                var bytes = original
                for _ in 0..<(1 + random.next(5)) { bytes[random.next(bytes.count)] = UInt8(random.next(256)) }
                if copy % 3 == 0 { bytes = Array(bytes.prefix(1 + random.next(bytes.count - 1))) }
                let image = JpxDecoder.decode(bytes, palette: true, maxSamples: 50_000_000, maxWork: 200_000_000).image
                XCTAssertTrue(image == nil || image!.components.allSatisfy { $0.data.count == $0.width * $0.height }, "damaged JPEG 2000 data gives whole components or none")
            }
        }

        // JPEG 2000 that costs too much: an image of 2^32 × 2^32; 49 million precincts of one sample; 65,535 layers; 4,096
        // tiles of 10,000 components each (fewer in the Debug build, which is many times slower).
        let saved = PdfPagePainter.maxWork
        #if DEBUG
        PdfPagePainter.maxWork = 100_000_000
        #endif
        defer { PdfPagePainter.maxWork = saved }
        func page(_ codestream: [UInt8], _ width: Int, _ height: Int) -> [UInt8] {
            self.page("q 100 0 0 100 0 0 cm /Im Do Q", "/Resources << /XObject << /Im 5 0 R >> >>",
                      [binary(codestream, "/Type /XObject /Subtype /Image /Width \(width) /Height \(height) /ColorSpace /DeviceGray /Filter /JPXDecode")])
        }
        try timed(page(Self.j2k(-1, -1, 1, 1, 0, 1, [], 0), 1, 1), "a JPEG 2000 image of 2^32 × 2^32")
        try timed(page(Self.j2k(7000, 7000, 1, 7000, 0, 1, [0], 1), 7000, 7000), "a JPEG 2000 image of 49 million precincts")
        try timed(page(Self.j2k(64, 64, 1, 64, 2, 65535, [], 1, [UInt8](repeating: 0, count: 2000)), 64, 64), "a JPEG 2000 image of 65,535 layers")
        try timed(page(Self.j2k(64, 64, 10_000, 1, 1, 1, [], 4096), 64, 64), "a JPEG 2000 image of 4,096 tiles of 10,000 components")

        // Audit cases: 31 progression changes of no components over a precinct grid of a million positions; 4,096 tiles
        // of 200 components, each tile-part with COC, QCC and RGN; a component of no samples (dx 255 over 1 pixel).
        var changes: [UInt8] = [0xFF, 0x5F, 0, UInt8(2 + 7 * 31)]
        for _ in 0..<31 { changes += [0, 1, 0, 1, 1, 1, 2] }
        try timed(page(Self.j2k(2000, 2000, 2, 2000, 0, 1, [1], 1, main: changes), 2000, 2000), "a JPEG 2000 image of 31 progression changes of no components")
        let overrides: [UInt8] = [0xFF, 0x53, 0, 9, 1, 0, 0, 2, 2, 0, 1, 0xFF, 0x5D, 0, 5, 1, 0x40, 9 << 3, 0xFF, 0x5E, 0, 5, 1, 0, 3]
        try timed(page(Self.j2k(64, 64, 200, 1, 0, 1, [], 4096, part: overrides), 64, 64), "a JPEG 2000 image of 4,096 tile-parts with COC, QCC and RGN")
        let noSamples = try draw("q 50 0 0 50 0 0 cm /Im Do Q", "/Resources << /XObject << /Im 5 0 R >> >>",
                                 [binary(Self.j2k(2, 1, 3, 1, 0, 1, [], 1, x0: 1, dx: 255), "/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /Filter /JPXDecode")])
        XCTAssertTrue(noSamples.image.warnings.contains { $0.message.contains("an image that cannot be decoded is left out") }, "a JPEG 2000 component of no samples")
    }

    /// The audit of 2026-12-09 (in .NET): a palette whose 255 channels all map to the large second component (the first
    /// is one sample) is refused by the sample limit; 8,191 channel definitions that each swap are paid for; the wavelet
    /// is paid for by the samples each level transforms, not by the whole image at every level.
    func testJpxAuditCases() throws {
        func be(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * (3 - $0))) } }
        func box(_ type: String, _ content: [UInt8]) -> [UInt8] { be(content.count + 8) + Array(type.utf8) + content }
        func jp2(_ header: [UInt8], _ codestream: [UInt8]) -> [UInt8] { [0, 0, 0, 12, 0x6A, 0x50, 0x20, 0x20, 0x0D, 0x0A, 0x87, 0x0A] + box("jp2h", header) + box("jp2c", codestream) }
        func header(_ width: Int, _ height: Int, _ components: [(dx: UInt8, dy: UInt8)]) -> [UInt8] {
            var bytes: [UInt8] = [0xFF, 0x4F, 0xFF, 0x51, 0, UInt8(38 + 3 * components.count), 0, 0]
            for value in [width, height, 0, 0, width, height, 0, 0] { bytes += be(value) }
            bytes += [0, UInt8(components.count)]
            for component in components { bytes += [7, component.dx, component.dy] }
            return bytes + [0xFF, 0x52, 0, 12, 0, 0, 0, 1, 0, 0, 4, 4, 0, 1, 0xFF, 0x5C, 0, 4, 0, 8 << 3, 0xFF, 0x90, 0, 0]
        }
        let mapped = jp2(box("pclr", [0, 1, 255] + [UInt8](repeating: 7, count: 255) + [UInt8](repeating: 0, count: 255))
                         + box("cmap", (0..<255).flatMap { [0, 1, 1, UInt8($0)] as [UInt8] }), header(255, 255, [(255, 255), (1, 1)]))
        let palette = JpxDecoder.decode(mapped, palette: true, maxSamples: 100_000, maxWork: 1_000_000_000)
        XCTAssertTrue(palette.image == nil && palette.exceeded, "a JPEG 2000 palette of 255 channels on the large component")
        let swaps = jp2(box("cdef", [0x1F, 0xFF] + (0..<8191).flatMap { [0, 0, 0, 0, 0, UInt8(2 + $0 % 2)] as [UInt8] }), header(1, 1, [(1, 1), (1, 1), (1, 1)]))
        let swapped = JpxDecoder.decode(swaps, palette: true, maxSamples: 100_000, maxWork: 1_000_000_000).work
        XCTAssertGreaterThan(swapped, 30_000_000, "8,191 JPEG 2000 channel definitions that swap")
        let levels = JpxDecoder.decode(try jpx("big-seven-levels.j2k"), palette: true, maxSamples: 50_000_000, maxWork: 1_000_000_000)
        let area = try XCTUnwrap(levels.image).components.reduce(0) { $0 + Int64($1.width) * Int64($1.height) }
        XCTAssertLessThan(levels.work, 16 * area, "seven JPEG 2000 levels of \(area) samples")
    }

    /// A JPEG 2000 codestream: SIZ (8-bit components), COD (5/3, 4 × 4 code-blocks, given precinct sizes), QCD, then the
    /// tiles' tile-parts (the first with the body, the others empty) and EOC.
    static func j2k(_ width: Int, _ height: Int, _ components: Int, _ tile: Int, _ levels: Int, _ layers: Int, _ precincts: [UInt8], _ tiles: Int,
                    _ body: [UInt8] = [], main: [UInt8] = [], part: [UInt8] = [], x0: Int = 0, dx: UInt8 = 1) -> [UInt8] {
        func be(_ value: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * (bytes - 1 - $0))) } }
        var bytes: [UInt8] = [0xFF, 0x4F, 0xFF, 0x51]
        bytes += be(38 + 3 * components, 2)
        bytes += [0, 0]
        for value in [width, height, x0, 0, tile, tile, 0, 0] { bytes += be(value, 4) }
        bytes += be(components, 2)
        for component in 0..<components { bytes += [7, component == 0 ? 1 : dx, 1] }
        bytes += [0xFF, 0x52]
        bytes += be(12 + precincts.count, 2)
        bytes += [precincts.isEmpty ? 0 : 1, 0]
        bytes += be(layers, 2)
        bytes += [0, UInt8(levels), 2, 2, 0, 1]
        bytes += precincts
        bytes += [0xFF, 0x5C]
        bytes += be(4 + 3 * levels, 2)
        bytes += [0x40]
        bytes += [UInt8](repeating: 9 << 3, count: 1 + 3 * levels)
        bytes += main
        for index in 0..<tiles {
            let data = index == 0 ? body : []
            bytes += [0xFF, 0x90, 0, 10]
            bytes += be(index, 2)
            bytes += be(14 + part.count + data.count, 4)
            bytes += [0, 1]
            bytes += part
            bytes += [0xFF, 0x93]
            bytes += data
        }
        bytes += [0xFF, 0xD9]
        return bytes
    }
}
