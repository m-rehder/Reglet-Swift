import XCTest
import Foundation
@testable import Reglet
@testable import RegletCore

/// BMP, GIF and TIFF read as PNG (ADR-0053 phase 3), port of the .NET `ImageConversionChecks`: every fixture of
/// tools/generate-image-fixtures.py (in Reglet .NET) decodes to the pixels Pillow and libtiff see; the readers convert
/// such pictures; damaged and hostile files fail cleanly.
final class ImageConversionChecks: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/images")

    private func fixture(_ name: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: Self.fixtures.appendingPathComponent(name)))
    }

    private func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> [UInt8] {
        var output: [UInt8] = []
        try DocumentWriter.write(document, to: &output, format: format)
        return output
    }

    private func images(_ blocks: [Block]) -> [ImageBlock] {
        blocks.compactMap { $0 as? ImageBlock }
            + blocks.compactMap { $0 as? Paragraph }.flatMap { $0.inlines.compactMap { ($0 as? InlineImage)?.image } }
    }

    func testDecodesLikeTheReferenceDecoders() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.fixtures.path).filter { $0.hasSuffix(".rgba") }.sorted()
        XCTAssertGreaterThanOrEqual(names.count, 33)
        for file in names {
            let name = String(file.dropLast(5))
            let image = try FileManager.default.contentsOfDirectory(atPath: Self.fixtures.path)
                .first { ($0 as NSString).deletingPathExtension == name && !$0.hasSuffix(".rgba") }
            let expected = try fixture(file)
            let raster = try ImageConversion.decode(try fixture(try XCTUnwrap(image)))
            XCTAssertEqual(raster.pixels.count, expected.count, "\(name): \(raster.width) × \(raster.height)")
            guard raster.pixels.count == expected.count else { continue }
            // 16-bit samples and CMYK are rounded differently by Pillow: one step of difference is allowed there.
            let tolerance = name.contains("16") || name.contains("cmyk") ? 2 : 0
            for i in 0..<expected.count {
                let pixel = i - i % 4
                // Pillow leaves colour under full transparency as stored; only visible pixels are compared.
                if i % 4 != 3, expected[pixel + 3] == 0, raster.pixels[pixel + 3] == 0 { continue }
                if abs(Int(raster.pixels[i]) - Int(expected[i])) > tolerance {
                    XCTFail("\(name): pixel \(i / 4) channel \(i % 4) is \(raster.pixels[i]), Pillow/libtiff read \(expected[i]).")
                    break
                }
            }
            XCTAssertTrue(raster.hasAlpha || stride(from: 3, to: expected.count, by: 4).allSatisfy { expected[$0] == 255 }, "\(name): transparency")
            XCTAssertEqual(raster.moreFrames, name.contains("animated"), "\(name): further frames")
        }
    }

    func testEncodesPng() throws {
        let png = try ImageConversion.toPng(try fixture("tiff-rgba-lzw.tif"))
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertTrue(ImageConversion.canConvert(try fixture("gif-plain.gif")))
        XCTAssertFalse(ImageConversion.canConvert(png))
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: [try ImageBlock(png, mediaType: .png)]))
        for format in [DocumentFormat.docx, .odt, .pdf, .html] {
            XCTAssertFalse(try write(document, format).isEmpty, "\(format)")
        }
    }

    func testReadersConvertPictures() throws {
        let gif = try fixture("gif-transparent.gif"), bmp = try fixture("bmp-24bit.bmp")
        let html = "<p><img src=\"data:image/gif;base64,\(Data(gif).base64EncodedString())\" alt=\"g\"></p><p><img src=\"data:image/bmp;base64,\(Data(bmp).base64EncodedString())\"></p>"
        let fromHtml = try DocumentReader.read(Array(html.utf8), format: .html)
        XCTAssertEqual(images(fromHtml.document.sections[0].blocks).filter { $0.mediaType == .png }.count, 2)
        XCTAssertEqual(fromHtml.warnings.map(\.message), [])
        let markdown = "![g](data:image/gif;base64,\(Data(gif).base64EncodedString()))\n"
        XCTAssertEqual(images(try DocumentReader.read(Array(markdown.utf8), format: .markdown).document.sections[0].blocks).first?.mediaType, .png)

        let animated = try fixture("gif-animated.gif")
        let warned = try DocumentReader.read(Array("<img src=\"data:image/gif;base64,\(Data(animated).base64EncodedString())\">".utf8), format: .html).warnings
        XCTAssertTrue(warned.contains { $0.message.contains("first frame") })

        // DOCX reads GIF, BMP and TIFF parts; ODT a GIF picture.
        let plain = try fixture("gif-plain.gif")
        let source = try PortableDocument(DocumentMetadata(), Section(blocks: [try ImageBlock(try ImageConversion.toPng(plain), mediaType: .png)]))
        for (file, ext, type) in [("gif-transparent.gif", "gif", "image/gif"), ("bmp-24bit.bmp", "bmp", "image/bmp"), ("tiff-rgb-lzw.tif", "tiff", "image/tiff")] {
            let bytes = try fixture(file)
            let docx = try replace(try write(source, .docx), "word/media/", bytes, ext, type)
            let picture = images(try DocumentReader.read(docx, format: .docx).document.sections[0].blocks)
            XCTAssertEqual(picture.count, 1)
            XCTAssertEqual(picture.first?.mediaType, .png)
            XCTAssertEqual(picture.first?.data, try ImageConversion.toPng(bytes), "DOCX \(ext)")
        }
        let odt = try replace(try write(source, .odt), "Pictures/", plain, "gif", "image/gif")
        XCTAssertEqual(images(try DocumentReader.read(odt, format: .odt).document.sections[0].blocks).first?.data, try ImageConversion.toPng(plain))
    }

    /// The package with its PNG picture under `folder` replaced by other bytes, renamed and typed.
    private func replace(_ package: [UInt8], _ folder: String, _ bytes: [UInt8], _ ext: String, _ contentType: String) throws -> [UInt8] {
        let zip = try ZipReader(package)
        let writer = ZipWriter()
        for entry in zip.allEntries {
            var name = entry.name
            var data = try zip.read(entry)
            if name.hasPrefix(folder) && name.hasSuffix(".png") {
                name = String(name.dropLast(3)) + ext
                data = bytes
            } else if name.hasSuffix(".xml") || name.hasSuffix(".rels") {
                var text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: ".png\"", with: ".\(ext)\"")
                if name.hasSuffix("manifest.xml") { text = text.replacingOccurrences(of: "image/png", with: contentType) }
                if name == "[Content_Types].xml" {
                    text = text.replacingOccurrences(of: "<Default Extension=\"xml\"", with: "<Default Extension=\"\(ext)\" ContentType=\"\(contentType)\"/><Default Extension=\"xml\"")
                }
                data = Array(text.utf8)
            }
            try writer.add(name, data)
        }
        return writer.finalize()
    }

    func testRejectsDamagedAndHostileFiles() throws {
        // IMAGE_FUZZ=<n> runs more mutations per fixture (and another seed) when hunting traps locally.
        let rounds = Int(ProcessInfo.processInfo.environment["IMAGE_FUZZ"] ?? "") ?? 25
        var random = SeededRandom(seed: rounds == 25 ? 71 : UInt64(rounds))
        for file in try FileManager.default.contentsOfDirectory(atPath: Self.fixtures.path) where !file.hasSuffix(".rgba") {
            let original = try fixture(file)
            for _ in 0..<rounds {
                var bytes = original
                for _ in 0..<(1 + Int.random(in: 0..<6, using: &random)) {
                    bytes[4 + Int.random(in: 0..<(bytes.count - 4), using: &random)] = UInt8.random(in: 0...255, using: &random)
                }
                if Int.random(in: 0..<4, using: &random) == 0 { bytes = Array(bytes.prefix(Int.random(in: 8..<bytes.count, using: &random))) }
                // The decoders are where a trap could hide; encoding the (possibly huge) result is slow in Debug.
                do { _ = try ImageConversion.decode(bytes) } catch let error as RegletError {
                    guard case .image = error else { return XCTFail("\(file): \(error)") }
                }
            }
        }

        // Sizes beyond the pixel limit are refused before anything is allocated.
        var bmp = [UInt8](repeating: 0, count: 54)
        bmp[0] = 0x42; bmp[1] = 0x4D; bmp[10] = 54; bmp[14] = 40
        put32(&bmp, 18, 60_000); put32(&bmp, 22, 60_000); bmp[26] = 1; bmp[28] = 24
        let gif: [UInt8] = Array("GIF89a".utf8) + [0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0x2C, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0, 2, 0]
        let tiff = tiffWith([(256, 4, [70_000]), (257, 4, [70_000]), (273, 4, [8])], [])
        for bytes in [bmp, gif, tiff] { XCTAssertTrue(refused(bytes, within: 1)) }
        XCTAssertTrue(refused(Array("not an image".utf8), within: 1))
    }

    private func put32(_ bytes: inout [UInt8], _ at: Int, _ value: UInt32) {
        for k in 0..<4 { bytes[at + k] = UInt8((value >> (8 * UInt32(k))) & 0xFF) }
    }

    /// Placeholder for the data's offset in `tiffWith`.
    private let dataAt = UInt32.max

    /// A little-endian TIFF with the given entries (tag, type, values) and data after the directory.
    private func tiffWith(_ entries: [(UInt16, UInt16, [UInt32])], _ data: [UInt8]) -> [UInt8] {
        let list = entries.sorted { $0.0 < $1.0 }
        let dataOffset = 8 + 2 + list.count * 12 + 4
        var arrays: [UInt8] = []
        var out: [UInt8] = [0x49, 0x49, 0x2A, 0, 8, 0, 0, 0, UInt8(list.count & 0xFF), UInt8(list.count >> 8)]
        let arraysStart = dataOffset + data.count
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * UInt32($0))) & 0xFF) } }
        for (tag, type, given) in list {
            let values = given.map { $0 == dataAt ? UInt32(dataOffset) : $0 }
            let bytes: [UInt8] = values.flatMap { value -> [UInt8] in
                type == 1 ? [UInt8(value & 0xFF)] : type == 3 ? le16(Int(value)) : le32(value)
            }
            out += le16(Int(tag)) + le16(Int(type)) + le32(UInt32(values.count))
            if bytes.count <= 4 {
                out += bytes + [UInt8](repeating: 0, count: 4 - bytes.count)
            } else {
                out += le32(UInt32(arraysStart + arrays.count))
                arrays += bytes
            }
        }
        return out + [0, 0, 0, 0] + data + arrays
    }

    private func refused(_ bytes: [UInt8], within seconds: Double) -> Bool {
        let start = Date()
        do {
            _ = try ImageConversion.toPng(bytes)
            return false
        } catch {
            guard case RegletError.image = error else { return false }
            return Date().timeIntervalSince(start) < seconds
        }
    }

    /// What the phase audit (in .NET) found.
    func testKeepsAuditCases() throws {
        let oneByOne: [(UInt16, UInt16, [UInt32])] = [(256, 3, [1]), (257, 3, [1]), (258, 3, [8]), (262, 3, [1]), (277, 3, [1])]

        // A zlib stream that asks for a preset dictionary is an image error.
        let deflate = tiffWith(oneByOne + [(259, 3, [8]), (273, 4, [dataAt]), (279, 4, [6])], [0x78, 0xBB, 0, 0, 0, 1])
        XCTAssertTrue(refused(deflate, within: 1))
        let html = "<img src=\"data:image/tiff;base64,\(Data(deflate).base64EncodedString())\">"
        XCTAssertTrue(try DocumentReader.read(Array(html.utf8), format: .html).warnings.contains { $0.message.contains("cannot be read") })

        // Thousands of tags it does not use, with large arrays, are not read.
        let unused = (0..<4000).map { (UInt16(40000 + $0), UInt16(1), [UInt32](repeating: 0, count: 5_000)) }
        let manyTags = tiffWith(oneByOne + [(273, 4, [dataAt]), (279, 4, [1])] + unused, [0])
        let start = Date()
        _ = try? ImageConversion.toPng(manyTags)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)

        // Tiles far larger than the image are refused; a tile reaching a little past it is decoded.
        XCTAssertTrue(refused(tiffWith(oneByOne + [(322, 3, [10_000]), (323, 3, [10_000]), (324, 4, [dataAt]), (325, 4, [1])], [0]), within: 1))
        var tile = [UInt8](repeating: 0, count: 256)
        tile[0] = 200
        let small = try ImageConversion.decode(tiffWith(oneByOne + [(322, 3, [16]), (323, 3, [16]), (324, 4, [dataAt]), (325, 4, [256])], tile))
        XCTAssertEqual(small.width, 1)
        XCTAssertEqual(small.pixels[0], 200)

        // Strips without byte counts run to the end of the file.
        XCTAssertEqual(try ImageConversion.decode(tiffWith(oneByOne + [(273, 4, [dataAt])], [123])).pixels[0], 123)

        // A GIF frame far larger than its screen costs only the rows on the screen.
        let gif: [UInt8] = Array("GIF89a".utf8) + [1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255, 0x2C, 0, 0, 0, 0, 0x10, 0x27, 0x10, 0x27, 0, 2, 2, 0x4C, 0x01, 0, 0x3B]
        let gifStart = Date()
        let raster = try ImageConversion.decode(gif)
        XCTAssertEqual(raster.width, 1)
        XCTAssertLessThan(Date().timeIntervalSince(gifStart), 1)

        // A JPEG under a GIF type is taken as the JPEG it is, and every writer takes it.
        let jpeg = [UInt8](Data(base64Encoded: "/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUGCQgKCgkICQkKDA8MCgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/yQALCAABAAEBAREA/8wABgAQEAX/2gAIAQEAAD8A0s8g/9k=")!)
        let mislabelled = try DocumentReader.read(Array("<img src=\"data:image/gif;base64,\(Data(jpeg).base64EncodedString())\">".utf8), format: .html).document
        XCTAssertEqual(images(mislabelled.sections[0].blocks).first?.mediaType, .jpeg)
        XCTAssertFalse(try write(mislabelled, .pdf).isEmpty)
        let junk = try DocumentReader.read(Array("<img src=\"data:image/gif;base64,\(Data("not a picture".utf8).base64EncodedString())\">".utf8), format: .html)
        XCTAssertTrue(images(junk.document.sections[0].blocks).isEmpty)
        XCTAssertEqual(junk.warnings.count, 1, junk.warnings.map(\.message).joined(separator: "; "))
    }

    /// A zlib stream (header, raw DEFLATE, no checksum needed by the decoder) of the given bytes.
    private func zlib(_ data: [UInt8]) throws -> [UInt8] { [0x78, 0x9C] + (try DeflateCompressor.compress(data)) + [0, 0, 0, 0] }

    private func timed(_ seconds: Double, _ name: String, _ body: () throws -> Void) {
        let start = Date()
        do { try body() } catch {}
        let elapsed = Date().timeIntervalSince(start)
        print("  \(name): \(Int(elapsed * 1000)) ms")
        XCTAssertLessThan(elapsed, seconds, name)
    }

    /// What the audit of the Swift port found (in both ports, and two Deflate cases in Swift only).
    func testKeepsSecondAuditCases() throws {
        // Strips that all start at one offset and run to the end of the file (no byte counts): no copy per strip.
        let oneColumn: [(UInt16, UInt16, [UInt32])] = [(256, 3, [1]), (257, 4, [500_000]), (258, 3, [8]), (262, 3, [1]), (277, 3, [1]), (278, 3, [1])]
        let offsets = [UInt32](repeating: dataAt, count: 500_000)
        let zeros = try zlib([UInt8](repeating: 0, count: 1_000_000))
        timed(60, "shared strips, uncompressed") { _ = try ImageConversion.decode(tiffWith(oneColumn + [(273, 4, offsets)], [UInt8](repeating: 0, count: 2_000_000))) }
        // Each Deflate strip is a stream of its own with its tables (a fixed cost per strip): linear, checked on fewer strips.
        let fewer: [(UInt16, UInt16, [UInt32])] = [(256, 3, [1]), (257, 4, [50_000]), (258, 3, [8]), (262, 3, [1]), (277, 3, [1]), (278, 3, [1])]
        timed(60, "shared strips, Deflate") {
            _ = try ImageConversion.decode(tiffWith(fewer + [(259, 3, [8]), (273, 4, [UInt32](repeating: dataAt, count: 50_000))], zeros + [UInt8](repeating: 0, count: 2_000_000)))
        }
        timed(60, "shared strips, fill order 2") { _ = try ImageConversion.decode(tiffWith(oneColumn + [(266, 3, [2]), (273, 4, offsets)], [UInt8](repeating: 0, count: 2_000_000))) }

        // Deflate tiles below a one-row image inflate only that row, not the whole tile.
        let tile = try zlib([UInt8](repeating: 0, count: 4000 * 8 * 2 * 64))
        let wide: [(UInt16, UInt16, [UInt32])] = [(256, 4, [800_000]), (257, 3, [1]), (258, 3, [16, 16, 16, 16, 16, 16, 16, 16]), (259, 3, [8]), (262, 3, [2]), (277, 3, [8]), (338, 3, [0, 0, 0, 0, 0]),
                                                  (322, 3, [4000]), (323, 3, [64]), (324, 4, [UInt32](repeating: dataAt, count: 200)), (325, 4, [UInt32](repeating: UInt32(tile.count), count: 200))]
        timed(60, "Deflate tiles below the image") { _ = try ImageConversion.decode(tiffWith(wide, tile)) }

        // A Deflate strip with more rows than the image (as libtiff and Pillow read it).
        let padded = try ImageConversion.decode(tiffWith([(256, 3, [1]), (257, 3, [1]), (258, 3, [8]), (259, 3, [8]), (262, 3, [1]), (277, 3, [1]), (278, 3, [8]), (273, 4, [dataAt]), (279, 4, [UInt32(try zlib([200] + [UInt8](repeating: 7, count: 7)).count)])],
                                                         try zlib([200] + [UInt8](repeating: 7, count: 7))))
        XCTAssertEqual(padded.pixels[0], 200)

        // A frame far off a zero screen is refused, not wrapped to a 1 × 1 picture.
        let offScreen: [UInt8] = Array("GIF89a".utf8) + [0, 0, 0, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255, 0x2C, 0xFF, 0xFF, 0xFF, 0xFF, 2, 0, 2, 0, 0, 2, 2, 0x4C, 0x01, 0, 0x3B]
        XCTAssertTrue(refused(offScreen, within: 1))

        // An SVG's raster fallback named .gif is converted, not typed PNG over GIF bytes.
        let gif = try fixture("gif-plain.gif")
        let svg = Array("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"><rect width=\"10\" height=\"10\"/></svg>".utf8)
        let withFallback = try PortableDocument(DocumentMetadata(), Section(blocks: [
            try ImageBlock(svg, mediaType: .svg, rasterFallback: try ImageBlock(try ImageConversion.toPng(gif), mediaType: .png)),
        ]))
        let read = try DocumentReader.read(try replace(try write(withFallback, .docx), "word/media/", gif, "gif", "image/gif"), format: .docx).document
        let picture = try XCTUnwrap(images(read.sections[0].blocks).first)
        XCTAssertEqual(picture.rasterFallback?.mediaType, .png)
        XCTAssertEqual(picture.rasterFallback?.data, try ImageConversion.toPng(gif))
    }

    /// What the audit of the whole repository (in .NET) found.
    func testKeepsThirdAuditCases() throws {
        // The pictures of one document share a pixel budget: a GIF of 29 bytes can claim a screen of 100 million pixels.
        let gif = try fixture("gif-plain.gif")
        var warnings: [String] = []
        let media = ReaderGuard.MediaBudget()
        let size = try ImageConversion.decode(gif)
        try media.chargePixels(ReaderGuard.maxConvertedPixelsPerDocument - size.width * size.height)
        XCTAssertEqual(ImageConversion.forReading(gif, declared: .png, format: "HTML", name: "x", media: media, warn: { warnings.append($0) })?.type, .png)
        XCTAssertTrue(warnings.isEmpty, "a GIF within the budget is converted")
        XCTAssertNil(ImageConversion.forReading(gif, declared: .png, format: "HTML", name: "x", media: media, warn: { warnings.append($0) }))
        XCTAssertTrue(warnings.count == 1 && warnings[0].contains("converted images of the document"), "a GIF beyond the budget is left out: \(warnings)")

        // A BMP header alone does not cost the image it claims: it is refused before anything is charged or allocated.
        var bmp = [UInt8](repeating: 0, count: 54)
        bmp[0] = 0x42; bmp[1] = 0x4D
        put32(&bmp, 10, 54); put32(&bmp, 14, 40); put32(&bmp, 18, 10_000); put32(&bmp, 22, 10_000)
        bmp[26] = 1; bmp[28] = 24
        let bmpBudget = ReaderGuard.MediaBudget()
        XCTAssertThrowsError(try ImageConversion.decode(bmp, media: bmpBudget))
        XCTAssertNoThrow(try bmpBudget.chargePixels(ReaderGuard.maxConvertedPixelsPerDocument), "a BMP of a header only charges no pixels")

        // Packed strips that overlap (no byte counts, every offset in a run of no-op bytes) are refused, not read whole each.
        let packed: [(UInt16, UInt16, [UInt32])] = [(256, 3, [1]), (257, 4, [20_000]), (258, 3, [8]), (259, 3, [32773]), (262, 3, [1]), (277, 3, [1]), (278, 3, [1])]
        XCTAssertTrue(refused(tiffWith(packed + [(273, 3, [UInt32](repeating: 0x8080, count: 20_000))], [UInt8](repeating: 0x80, count: 40_000)), within: 2),
                      "overlapping packed strips are refused")

        // Packed strips one after another without byte counts are still read: each ends where the next begins.
        let first = 8 + 2 + 8 * 12 + 4
        let strips = (0..<2_000).flatMap { row -> [UInt8] in [1, UInt8(row & 0xFF), UInt8(row >> 8)] }
        let sequential = try ImageConversion.decode(tiffWith([(256, 3, [2]), (257, 4, [2_000]), (258, 3, [8]), (259, 3, [32773]), (262, 3, [1]), (277, 3, [1]), (278, 3, [1]),
                                                              (273, 4, (0..<2_000).map { UInt32(first + 3 * $0) })], strips))
        XCTAssertTrue(sequential.height == 2_000 && sequential.pixels[4 * (2 * 1_999)] == UInt8(1_999 % 256) && sequential.pixels[4 * (2 * 1_999 + 1)] == UInt8(1_999 >> 8),
                      "packed strips without byte counts are read")

        // Twenty tags of bytes over the whole file are not read as twenty arrays of it.
        var tags = [UInt8](repeating: 0, count: 4_000_000)
        tags[0] = 0x49; tags[1] = 0x49; tags[2] = 0x2A; tags[4] = 8
        let used: [UInt16] = [256, 257, 258, 259, 262, 266, 273, 274, 277, 278, 279, 284, 317, 320, 322, 323, 324, 325, 338, 339]
        tags[8] = UInt8(used.count)
        for (index, tag) in used.enumerated() {
            tags[10 + index * 12] = UInt8(tag & 0xFF); tags[11 + index * 12] = UInt8(tag >> 8)
            tags[12 + index * 12] = 1
            put32(&tags, 14 + index * 12, UInt32(tags.count))
        }
        XCTAssertTrue(refused(tags, within: 1), "tags of bytes over the whole file are not read whole")
    }
}
