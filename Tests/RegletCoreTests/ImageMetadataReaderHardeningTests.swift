import XCTest
@testable import RegletCore

/// Regression tests for the image metadata reader hardened against crafted
/// input (truncated segments, out-of-range dimensions).
final class ImageMetadataReaderHardeningTests: XCTestCase {
    func testTruncatedJpegApp0DoesNotCrash() throws {
        // FF D8 FF E0 00 0C "JFIF" ... but only 13 bytes total.
        let data: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x0C, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01]
        XCTAssertThrowsError(try ImageMetadataReader.read(data: data, mediaType: .jpeg))
    }

    func testTruncatedJpegSofnDoesNotCrash() throws {
        // FF D8 FF C0 00 07 <7 bytes of payload> — SOFn needs 6 payload bytes,
        // which fits; ensure the boundary does not index out of range.
        let data: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x07, 0x08, 0x00, 0x01, 0x00, 0x01, 0x01]
        XCTAssertThrowsError(try ImageMetadataReader.read(data: data, mediaType: .jpeg))
    }

    func testJpegSofnBoundaryJustFits() throws {
        // A well-formed SOF0 with segment length 8 (6 payload bytes).
        let data: [UInt8] = [
            0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x08,
            0x08, // precision
            0x00, 0x10, // height 16
            0x00, 0x20, // width 32
            0x01, // components
        ]
        let metadata = try ImageMetadataReader.read(data: data, mediaType: .jpeg)
        XCTAssertEqual(metadata.pixelWidth, 32)
        XCTAssertEqual(metadata.pixelHeight, 16)
    }

    func testPngHighBitDimensionsRejected() throws {
        // Width 0xFFFFFFFF read signed is negative and must be rejected without
        // overflow.
        var data: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        data += [0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52] // IHDR, length 13
        data += [0xFF, 0xFF, 0xFF, 0xFF] // width
        data += [0xFF, 0xFF, 0xFF, 0xFF] // height
        data += [8, 2, 0, 0, 0]
        data += [0, 0, 0, 0] // CRC
        XCTAssertThrowsError(try ImageMetadataReader.read(data: data, mediaType: .png))
    }

    func testImageGuardRejectsHugePixelCount() throws {
        // 65535 x 65535 = 4_294_836_225 pixels, above the default limit.
        var data: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        data += [0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]
        data += [0, 0, 0xFF, 0xFF] // width 65535
        data += [0, 0, 0xFF, 0xFF] // height 65535
        data += [8, 2, 0, 0, 0]
        data += [0, 0, 0, 0]

        let image = try ImageBlock(
            data, mediaType: .png, width: try Length(points: 1), height: try Length(points: 1))
        XCTAssertThrowsError(try ImageGuard.check(image, limits: ResourceLimits(maxImagePixels: 1000)))
        // Just below the limit (with a generous limit) is accepted.
        XCTAssertNoThrow(try ImageGuard.check(image, limits: ResourceLimits(maxImagePixels: 5_000_000_000)))
    }
}
