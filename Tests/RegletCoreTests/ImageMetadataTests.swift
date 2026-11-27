import XCTest
@testable import RegletCore

/// Hand-crafted test images for header parsing.
enum TestImages {
    /// Minimal 1×1 PNG with a pHYs chunk declaring 96 DPI (3780 px/m).
    static func png(width: Int = 1, height: Int = 1, withPHYs: Bool = true,
                   dpi: Double = 96) -> [UInt8] {
        var data: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var ihdr: [UInt8] = []
        ihdr.append(contentsOf: [0, 0, 0, 13])
        ihdr.append(contentsOf: [0x49, 0x48, 0x44, 0x52]) // IHDR
        ihdr.append(contentsOf: be32(width))
        ihdr.append(contentsOf: be32(height))
        ihdr.append(contentsOf: [8, 2, 0, 0, 0]) // bit depth, RGB, compression, filter, interlace
        ihdr.append(contentsOf: [0, 0, 0, 0]) // CRC (not verified by the parser)
        data.append(contentsOf: ihdr)

        if withPHYs {
            let ppm = Int(dpi * 39.37007874015748)
            var phys: [UInt8] = []
            phys.append(contentsOf: [0, 0, 0, 9])
            phys.append(contentsOf: [0x70, 0x48, 0x59, 0x73]) // pHYs
            phys.append(contentsOf: be32(ppm))
            phys.append(contentsOf: be32(ppm))
            phys.append(1) // meters
            phys.append(contentsOf: [0, 0, 0, 0]) // CRC
            data.append(contentsOf: phys)
        }

        // tEXt chunk between IHDR and IDAT to exercise chunk walking
        var text: [UInt8] = []
        text.append(contentsOf: be32(5))
        text.append(contentsOf: [0x74, 0x45, 0x58, 0x74]) // tEXt
        text.append(contentsOf: [0x61, 0, 0x62, 0x63]) // "a\0bc"
        text.append(contentsOf: [0, 0, 0, 0]) // CRC
        data.append(contentsOf: text)

        data.append(contentsOf: [0, 0, 0, 0, 0x49, 0x44, 0x41, 0x54]) // IDAT
        data.append(contentsOf: [0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])
        return data
    }

    /// Minimal JPEG: SOI, APP0 JFIF (DPI), SOF0 (dimensions), EOI.
    static func jpeg(width: Int = 100, height: Int = 200,
                     withJFIF: Bool = true, dpi: Double = 96) -> [UInt8] {
        var data: [UInt8] = [0xFF, 0xD8] // SOI
        if withJFIF {
            var app0: [UInt8] = [0xFF, 0xE0]
            app0.append(contentsOf: be16(16)) // length
            app0.append(contentsOf: [0x4A, 0x46, 0x49, 0x46, 0x00]) // "JFIF\0"
            app0.append(contentsOf: [0x01, 0x01]) // version
            app0.append(1) // units: dots per inch
            app0.append(contentsOf: be16(Int(dpi)))
            app0.append(contentsOf: be16(Int(dpi)))
            app0.append(contentsOf: [0, 0]) // thumbnail
            data.append(contentsOf: app0)
        }
        var sof: [UInt8] = [0xFF, 0xC0]
        sof.append(contentsOf: be16(11)) // length
        sof.append(8) // precision
        sof.append(contentsOf: be16(height))
        sof.append(contentsOf: be16(width))
        sof.append(3) // components
        sof.append(contentsOf: [0x01, 0x11, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01])
        data.append(contentsOf: sof)
        data.append(contentsOf: [0xFF, 0xD9]) // EOI
        return data
    }

    private static func be16(_ value: Int) -> [UInt8] {
        [UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }

    private static func be32(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF),
        ]
    }
}

final class ImageMetadataReaderTests: XCTestCase {
    func testPngDimensionsAndDpi() throws {
        let metadata = try ImageMetadataReader.read(data: TestImages.png(width: 64, height: 32),
                                                   mediaType: .png)
        XCTAssertEqual(metadata.pixelWidth, 64)
        XCTAssertEqual(metadata.pixelHeight, 32)
        XCTAssertEqual(metadata.dpiX, 96, accuracy: 0.5)
        XCTAssertEqual(metadata.dpiY, 96, accuracy: 0.5)
    }

    func testPngWithoutPHYs() throws {
        let metadata = try ImageMetadataReader.read(
            data: TestImages.png(withPHYs: false), mediaType: .png
        )
        XCTAssertEqual(metadata.pixelWidth, 1)
        XCTAssertEqual(metadata.dpiX, 0)
    }

    func testPngCustomDpi() throws {
        let metadata = try ImageMetadataReader.read(
            data: TestImages.png(dpi: 300), mediaType: .png
        )
        XCTAssertEqual(metadata.dpiX, 300, accuracy: 1)
    }

    func testInvalidPngThrows() {
        XCTAssertThrowsError(try ImageMetadataReader.read(data: [1, 2, 3], mediaType: .png))
        // Valid signature but wrong first chunk
        var data = TestImages.png()
        data[12] = 0x58
        XCTAssertThrowsError(try ImageMetadataReader.read(data: data, mediaType: .png))
    }

    func testJpegDimensionsAndDpi() throws {
        let metadata = try ImageMetadataReader.read(
            data: TestImages.jpeg(width: 100, height: 200), mediaType: .jpeg
        )
        XCTAssertEqual(metadata.pixelWidth, 100)
        XCTAssertEqual(metadata.pixelHeight, 200)
        XCTAssertEqual(metadata.components, 3)
        XCTAssertEqual(metadata.dpiX, 96, accuracy: 0.5)
    }

    func testJpegWithoutJFIF() throws {
        let metadata = try ImageMetadataReader.read(
            data: TestImages.jpeg(withJFIF: false), mediaType: .jpeg
        )
        XCTAssertEqual(metadata.pixelWidth, 100)
        XCTAssertEqual(metadata.dpiX, 0)
    }

    func testInvalidJpegThrows() {
        XCTAssertThrowsError(try ImageMetadataReader.read(data: [0x89, 0x50], mediaType: .jpeg))
        XCTAssertThrowsError(try ImageMetadataReader.read(data: [0xFF, 0xD8], mediaType: .jpeg))
    }

    func testSvgThrows() {
        XCTAssertThrowsError(
            try ImageMetadataReader.read(data: [0x3C], mediaType: .svg)
        )
    }
}
