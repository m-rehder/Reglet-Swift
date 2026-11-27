import Foundation
import XCTest
@testable import RegletCore

final class DeflateRoundTripTests: XCTestCase {
    private func roundTrip(_ data: [UInt8]) throws {
        let compressed = try DeflateCompressor.compress(data)
        let restored = try DeflateInflater.inflate(compressed)
        XCTAssertEqual(restored, data)
    }

    func testEmpty() throws { try roundTrip([]) }
    func testSingleByte() throws { try roundTrip([0x42]) }
    func testShortLiteral() throws {
        try roundTrip(Array("Hello, DEFLATE!".utf8))
    }

    func testRepetitive() throws {
        // Forces matches and dynamic Huffman coding.
        let data = [UInt8](repeating: 0x61, count: 5000)
        try roundTrip(data)
    }

    func testPattern() throws {
        let pattern = Array("abcabcabcabc".utf8)
        var data: [UInt8] = []
        for _ in 0..<2000 { data.append(contentsOf: pattern) }
        try roundTrip(data)
    }

    func testPseudoRandom() throws {
        var state: UInt32 = 0x1234_5678
        var data = [UInt8]()
        for _ in 0..<10000 {
            state = state &* 1_103_515_245 &+ 12_345
            data.append(UInt8((state >> 16) & 0xFF))
        }
        try roundTrip(data)
    }

    func testLargeBlob() throws {
        var data = [UInt8]()
        data.reserveCapacity(200_000)
        for i in 0..<200_000 { data.append(UInt8(i % 251)) }
        try roundTrip(data)
    }

    func testAllByteValues() throws {
        try roundTrip(Array(0...255).map { UInt8($0) })
    }

    func testDynamicHuffmanBoundary() throws {
        // Many distinct symbols with skewed frequencies.
        var data = [UInt8]()
        for _ in 0..<300 { data.append(contentsOf: Array(0...200).map { UInt8($0) }) }
        try roundTrip(data)
    }
}

final class InflaterValidationTests: XCTestCase {
    func testTruncatedStreamThrows() {
        XCTAssertThrowsError(try DeflateInflater.inflate([]))
    }

    func testInvalidBlockTypeThrows() {
        // BFINAL=1, BTYPE=3 (reserved).
        XCTAssertThrowsError(try DeflateInflater.inflate([0b0000_0111]))
    }

    func testStoredBlockRoundTrip() throws {
        // Manually built stored block: BFINAL=1, BTYPE=00, padded, LEN=3, NLEN, data.
        var bytes: [UInt8] = [0x01, 0x03, 0x00, 0xFC, 0xFF, 0x41, 0x42, 0x43]
        XCTAssertEqual(try DeflateInflater.inflate(bytes), Array("ABC".utf8))
        // Corrupt NLEN.
        bytes[3] = 0x00
        XCTAssertThrowsError(try DeflateInflater.inflate(bytes))
    }

    func testLimitEnforced() throws {
        let data = [UInt8](repeating: 0x41, count: 1000)
        let compressed = try DeflateCompressor.compress(data)
        XCTAssertThrowsError(try DeflateInflater.inflate(compressed, limit: 10))
    }

    func testLimitEnforcedForLiteralBlocks() throws {
        // High-entropy data produces a fixed/dynamic block of literals; the
        // limit must be enforced there too, not only for stored blocks.
        var state: UInt32 = 0xDEAD_BEEF
        var data = [UInt8]()
        for _ in 0..<2000 {
            state = state &* 1_664_525 &+ 1_013_904_223
            data.append(UInt8((state >> 24) & 0xFF))
        }
        let compressed = try DeflateCompressor.compress(data)
        XCTAssertThrowsError(try DeflateInflater.inflate(compressed, limit: 10))
    }
}

final class ZipRoundTripTests: XCTestCase {
    func testStoreAndDeflate() throws {
        let writer = ZipWriter()
        try writer.add("mimetype", Array("application/vnd.oasis.opendocument.text".utf8), store: true)
        try writer.add("content.xml", Array(repeating: 0x61, count: 4000))
        let package = writer.finalize()

        let reader = try ZipReader(package)
        XCTAssertTrue(reader.contains("mimetype"))
        XCTAssertTrue(reader.contains("content.xml"))
        XCTAssertEqual(
            try reader.read("mimetype"),
            Array("application/vnd.oasis.opendocument.text".utf8))
        XCTAssertEqual(try reader.read("content.xml"), [UInt8](repeating: 0x61, count: 4000))
        XCTAssertNil(try reader.read("missing.xml"))
    }

    func testDuplicateNameRejected() throws {
        let writer = ZipWriter()
        XCTAssertTrue(try writer.add("a.xml", [1]))
        XCTAssertFalse(try writer.add("a.xml", [2]))
        let reader = try ZipReader(writer.finalize())
        XCTAssertEqual(reader.allEntries.count, 1)
    }

    func testDeterministicOutput() throws {
        let first = makePackage()
        let second = makePackage()
        XCTAssertEqual(first, second)
    }

    private func makePackage() -> [UInt8] {
        let writer = ZipWriter()
        try! writer.add("a.xml", Array("hello".utf8))
        try! writer.add("b.bin", Array(0...255).map { UInt8($0) })
        return writer.finalize()
    }

    func testEmptyEntry() throws {
        let writer = ZipWriter()
        try writer.add("empty", [])
        let reader = try ZipReader(writer.finalize())
        XCTAssertEqual(try reader.read("empty"), [])
    }

    func testUnsafeNameRejected() throws {
        let writer = ZipWriter()
        XCTAssertThrowsError(try writer.add("../evil.xml", [1]))
        XCTAssertThrowsError(try writer.add("/abs.xml", [1]))
    }

    func testAddAfterFinalizeThrows() throws {
        let writer = ZipWriter()
        try writer.add("a", [1])
        _ = writer.finalize()
        XCTAssertThrowsError(try writer.add("b", [2]))
    }

    func testEntryCountLimitIsAnErrorNotATrap() throws {
        let writer = ZipWriter()
        for index in 0..<0xFFFF {
            try writer.add("e\(index)", [], store: true)
        }
        XCTAssertThrowsError(try writer.add("one-too-many", [], store: true))
        let reader = try ZipReader(writer.finalize())
        XCTAssertEqual(reader.allEntries.count, 0xFFFF)
    }

    func testInflateStopsAtTheDeclaredSize() throws {
        let writer = ZipWriter()
        try writer.add("a", [UInt8](repeating: 0x41, count: 100_000))
        var package = writer.finalize()
        // Central directory: the uncompressed size sits 24 bytes into the only entry.
        let eocd = package.count - 22
        let central = Int(package[eocd + 16]) | Int(package[eocd + 17]) << 8
            | Int(package[eocd + 18]) << 16 | Int(package[eocd + 19]) << 24
        package.replaceSubrange((central + 24)..<(central + 28), with: [10, 0, 0, 0])
        let reader = try ZipReader(package)
        XCTAssertThrowsError(try reader.read("a")) { error in
            XCTAssertTrue("\(error)".contains("limit"), "\(error)")
        }
    }
}
