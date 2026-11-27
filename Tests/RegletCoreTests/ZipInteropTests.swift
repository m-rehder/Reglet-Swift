import Foundation
import XCTest
@testable import RegletCore

/// Cross-validation against reference tools. These tests are skipped when the
/// tool is unavailable, so the suite also passes on a bare machine.
final class ZipInteropTests: XCTestCase {
    private func toolPath(_ name: String) -> String? {
        let candidates = ["/usr/bin/\(name)", "/usr/local/bin/\(name)", "/opt/homebrew/bin/\(name)"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func run(_ executable: String, _ arguments: [String], stdin: Data? = nil) -> (Int32, Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        let input = Pipe()
        process.standardInput = input
        do {
            try process.run()
        } catch {
            return (-1, Data())
        }
        if let stdin { input.fileHandleForWriting.write(stdin) }
        input.fileHandleForWriting.closeFile()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data)
    }

    func testPythonInflatesSwiftOutput() throws {
        guard let python = toolPath("python3") else {
            throw XCTSkip("python3 not available")
        }
        var cases: [[UInt8]] = [[], [0x42], Array("Hello, DEFLATE!".utf8),
                                [UInt8](repeating: 0x61, count: 5000),
                                Array(0...255).map { UInt8($0) }]
        let stream = cases.map { data in
            hex(data) + "\t" + hex(try! DeflateCompressor.compress(data))
        }.joined(separator: "\n")
        cases = []
        let script = """
        import zlib, sys
        n = 0
        for line in sys.stdin.read().splitlines():
            raw_hex, comp_hex = line.split("\\t")
            assert zlib.decompress(bytes.fromhex(comp_hex), -15) == bytes.fromhex(raw_hex)
            n += 1
        print(n)
        """
        let (status, output) = run(python, ["-c", script], stdin: Data(stream.utf8))
        XCTAssertEqual(status, 0, String(decoding: output, as: UTF8.self))
    }

    func testSwiftInflatesPythonOutput() throws {
        guard let python = toolPath("python3") else {
            throw XCTSkip("python3 not available")
        }
        let script = """
        import zlib, sys
        data = b"the quick brown fox " * 300 + bytes(range(256)) * 4
        sys.stdout.write(data.hex() + "\\t" + zlib.compress(data, 9)[2:-4].hex())
        """
        let (status, output) = run(python, ["-c", script])
        XCTAssertEqual(status, 0)
        let parts = String(decoding: output, as: UTF8.self).split(separator: "\t")
        XCTAssertEqual(parts.count, 2)
        let expected = data(fromHex: String(parts[0]))
        let compressed = data(fromHex: String(parts[1]))
        XCTAssertEqual(try DeflateInflater.inflate(compressed), expected)
    }

    func testUnzipValidatesSwiftPackage() throws {
        guard let unzip = toolPath("unzip") else {
            throw XCTSkip("unzip not available")
        }
        let writer = ZipWriter()
        try writer.add("mimetype", Array("application/vnd.oasis.opendocument.text".utf8), store: true)
        try writer.add("content.xml", Array("<doc>x</doc>".utf8))
        try writer.add("big.bin", [UInt8](repeating: 0x61, count: 100_000))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pd-\(UUID().uuidString).zip")
        try Data(writer.finalize()).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let (status, output) = run(unzip, ["-t", url.path])
        XCTAssertEqual(status, 0, String(decoding: output, as: UTF8.self))
    }

    func testPythonZipfileValidatesSwiftPackage() throws {
        guard let python = toolPath("python3") else {
            throw XCTSkip("python3 not available")
        }
        let writer = ZipWriter()
        try writer.add("mimetype", Array("application/vnd.oasis.opendocument.text".utf8), store: true)
        try writer.add("content.xml", Array(repeating: 0x61, count: 4000))
        let script = """
        import io, sys, zipfile
        z = zipfile.ZipFile(io.BytesIO(sys.stdin.buffer.read()))
        assert z.getinfo("mimetype").compress_type == zipfile.ZIP_STORED
        assert z.getinfo("content.xml").compress_type == zipfile.ZIP_DEFLATED
        assert z.read("mimetype") == b"application/vnd.oasis.opendocument.text"
        assert len(z.read("content.xml")) == 4000
        print("ok")
        """
        let (status, output) = run(python, ["-c", script], stdin: Data(writer.finalize()))
        XCTAssertEqual(status, 0, String(decoding: output, as: UTF8.self))
    }

    func testSwiftReadsPythonZip() throws {
        guard let python = toolPath("python3") else {
            throw XCTSkip("python3 not available")
        }
        let script = """
        import sys, zipfile, io
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
            z.writestr("mimetype", "application/vnd.oasis.opendocument.text")
            z.writestr("content.xml", "<x>" + "a" * 5000 + "</x>")
            z.writestr("stored.bin", b"raw", compress_type=zipfile.ZIP_STORED)
        sys.stdout.buffer.write(buf.getvalue())
        """
        let (status, output) = run(python, ["-c", script])
        XCTAssertEqual(status, 0)
        let reader = try ZipReader([UInt8](output))
        XCTAssertTrue(reader.contains("content.xml"))
        XCTAssertEqual(
            try reader.read("mimetype"), Array("application/vnd.oasis.opendocument.text".utf8))
        XCTAssertEqual((try reader.read("content.xml"))?.count, 5000 + 7)
        XCTAssertEqual(try reader.read("stored.bin"), Array("raw".utf8))
    }

    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func data(fromHex hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).map { index in
            let start = hex.index(hex.startIndex, offsetBy: index)
            let end = hex.index(start, offsetBy: 2)
            return UInt8(hex[start..<end], radix: 16)!
        }
    }
}
