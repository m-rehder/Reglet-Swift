import XCTest
@testable import Reglet
@testable import RegletCore

/// One media budget per DOCX/ODT read (port of the .NET `MediaReferencesShareOneBudget`, 6cec67d and 1068379):
/// every reference becomes its own copy, so one large part referenced many times is read only until the budget
/// is spent; the rest is left out with a warning.
final class MediaBudgetChecks: XCTestCase {
    private let references = 24
    private let large = 16 * 1024 * 1024

    func testImageReferencesShareOneBudget() throws {
        let small = png(extra: 0)
        let blocks: [Block] = try (0..<references).map { _ in try ImageBlock(small, mediaType: .png) }
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks)])
        let big = png(extra: large)
        for (format, media) in [(DocumentFormat.docx, "word/media/"), (.odt, "Pictures/")] {
            let package = try replace(try write(document, format), { $0.hasPrefix(media) }, big)
            let result = try DocumentReader.read(package, format: format)
            let images = result.document.sections[0].blocks.filter { $0 is ImageBlock }.count
            XCTAssertTrue(images > 0 && images < references, "\(format): \(images) of \(references) read")
            XCTAssertFalse(result.warnings.isEmpty, "\(format): the media left out are reported")
        }
    }

    func testEmbeddedObjectDataSharesTheBudget() throws {
        var ole = [UInt8](repeating: 0, count: large)
        ole.replaceSubrange(0..<8, with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        let blocks: [Block] = try (0..<references).map { _ in
            try EmbeddedObject(Array(ole.prefix(16)), kind: .oleStorage, width: try Length(points: 10), height: try Length(points: 10), progId: "Package", preview: nil)
        }
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks)])
        let data: [(DocumentFormat, (String) -> Bool)] = [
            (.docx, { $0.hasPrefix("word/embeddings/oleObject") }),
            (.odt, { $0.hasPrefix("Object ") && !$0.contains("/") }),
        ]
        for (format, isData) in data {
            let package = try replace(try write(document, format), isData, ole)
            let objects = try DocumentReader.read(package, format: format).document.sections[0].blocks.filter { $0 is EmbeddedObject }.count
            XCTAssertTrue(objects > 0 && objects < references, "\(format): \(objects) of \(references) read")
        }
    }

    /// A valid 1×1 PNG with an extra chunk of `extra` zero bytes.
    private func png(extra: Int) -> [UInt8] {
        func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
            let length = UInt32(data.count)
            return [UInt8(length >> 24), UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)]
                + Array(type.utf8) + data + [0, 0, 0, 0] // the CRC is not checked
        }
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        bytes += chunk("IHDR", [0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0])
        if extra > 0 { bytes += chunk("zzZz", [UInt8](repeating: 0, count: extra)) }
        // zlib stream of one scanline: filter byte 0 and three zero samples.
        bytes += chunk("IDAT", [0x78, 0x01, 0x63, 0x60, 0x60, 0x60, 0x00, 0x00, 0x00, 0x04, 0x00, 0x01])
        bytes += chunk("IEND", [])
        return bytes
    }

    private func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocumentWriter.write(document, to: &output, format: format)
        return output
    }

    private func replace(_ package: [UInt8], _ match: (String) -> Bool, _ content: [UInt8]) throws -> [UInt8] {
        let source = try ZipReader(package)
        let target = ZipWriter()
        var replaced = 0
        for entry in source.allEntries {
            if match(entry.name) {
                replaced += 1
                _ = try target.add(entry.name, content, store: true) // deflating 24 × 16 MiB is slow in a debug build
            } else {
                _ = try target.add(entry.name, try source.read(entry), store: entry.name == "mimetype")
            }
        }
        XCTAssertGreaterThan(replaced, 0, "test setup: the package has the entry to replace")
        return target.finalize()
    }
}
