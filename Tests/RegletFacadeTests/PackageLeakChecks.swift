import XCTest
@testable import Reglet
@testable import RegletCore

/// ADR-0036: a changed document carries no removed content, no foreign package and no macros or
/// signatures of its source along (port of the .NET `PackageLeakChecks`, 2c31a34).
final class PackageLeakChecks: XCTestCase {
    private let png = [UInt8](Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!)

    private func secret() throws -> PortableDocument {
        let blocks: [Block] = [
            Paragraph(inlines: [TextRun(text: "public"), Footnote(Paragraph(TextRun(text: "SECRET-NOTE")))]),
            Paragraph(inlines: [
                try Comment(id: 0, author: "Ann", paragraphs: ["SECRET-COMMENT"]), TextRun(text: "x"), try CommentEnd(id: 0),
            ]),
            Paragraph(TextRun(text: "SECRET-BODY")),
            try ImageBlock(png, mediaType: .png),
            try Chart(.column, [try ChartSeries("SECRET-SERIES", [1])], categories: ["c"]),
        ]
        let header = HeaderFooter(Paragraph(TextRun(text: "SECRET-HEADER")))
        return try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks, header: header)])
    }

    private func keepFirstWord(_ read: PortableDocument) throws -> PortableDocument {
        try read.with(sections: [try Section(blocks: [Paragraph(TextRun(text: "public"))])])
    }

    func testRemovedContentLeavesThePackage() throws {
        // Every part the writer did not generate was copied: a removed header, note, image or chart stayed in the file.
        for format in [DocumentFormat.docx, .odt] {
            let read = try DocumentReader.read(try write(try secret(), format), format: format).document
            let written = try write(try keepFirstWord(read), format)
            let names = try self.names(written)
            XCTAssertEqual(try leaks(written), [], "\(format): no removed text is left")
            XCTAssertFalse(names.contains { $0.contains("media/") || $0.hasPrefix("Pictures/") }, "\(format): \(names)")
            XCTAssertFalse(names.contains { $0.contains("chart") || $0.hasPrefix("Object ") }, "\(format): \(names)")
            XCTAssertNoThrow(try DocumentReader.read(written, format: format), "\(format): the package is readable")
        }
    }

    func testForeignSourceIsNotCopied() throws {
        // A DOCX written from a read ODT contained the whole ODT package (content.xml with the original text).
        let read = try DocumentReader.read(try write(try secret(), .odt), format: .odt).document
        let docx = try write(try keepFirstWord(read), .docx)
        let names = try self.names(docx)
        XCTAssertFalse(names.contains("content.xml") || names.contains("styles.xml") || names.contains("META-INF/manifest.xml"), "\(names)")
        XCTAssertEqual(try leaks(docx), [])
    }

    private func withMacrosAndSignature(_ odt: [UInt8]) throws -> [UInt8] {
        var package = try addPart(odt, "Basic/Standard/Module1.xml", "<module>Sub Main\nEnd Sub</module>")
        package = try addPart(package, "Scripts/python/run.py", "import os")
        return try addPart(
            package, "META-INF/documentsignatures.xml",
            "<document-signatures xmlns=\"urn:oasis:names:tc:opendocument:xmlns:digitalsignature:1.0\"/>")
    }

    private func signed() throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [Paragraph(TextRun(text: "signed"))])])
    }

    func testOdtMacrosAndSignatureAreDropped() throws {
        // A changed ODT kept Basic and Python macros and a signature that no longer covers it, without a warning.
        let source = try withMacrosAndSignature(try write(try signed(), .odt))
        let read = try DocumentReader.read(source, format: .odt).document
        let changed = try read.with(sections: [try Section(blocks: read.sections[0].blocks + [Paragraph(TextRun(text: "added"))])])
        let (written, warnings) = try writeWithWarnings(changed, .odt)
        let names = try self.names(written)
        XCTAssertFalse(names.contains { $0.hasPrefix("Basic/") || $0.hasPrefix("Scripts/") || $0.contains("signatures") }, "\(names)")
        XCTAssertTrue(warnings.contains { $0.contains("macros") } && warnings.contains { $0.contains("signature") }, "\(warnings)")
        XCTAssertNoThrow(try DocumentReader.read(written, format: .odt))

        // Open and save without a change keeps the package byte for byte (the signature still covers it).
        XCTAssertEqual(try write(read, .odt), source, "an unchanged document is written back unchanged")
    }

    func testMetadataEditDropsSignatures() throws {
        // Only the metadata changed: the original package was adopted with its signature, which no longer covers it.
        let odt = try withMacrosAndSignature(try write(try signed(), .odt))
        let read = try DocumentReader.read(odt, format: .odt).document
        var (written, warnings) = try writeWithWarnings(read.with(metadata: DocumentMetadata(title: "Changed")), .odt)
        let names = try self.names(written)
        XCTAssertFalse(names.contains { $0.hasPrefix("Basic/") || $0.hasPrefix("Scripts/") || $0.contains("signatures") }, "\(names)")
        XCTAssertEqual(warnings.filter { $0.contains("macros") || $0.contains("signature") }.count, 2, "\(warnings)")
        let manifest = String(decoding: try readPart(written, "META-INF/manifest.xml"), as: UTF8.self)
        XCTAssertFalse(manifest.contains("Basic/") || manifest.contains("signatures"), manifest)

        var docx = try write(try signed(), .docx)
        docx = try addPart(docx, "_xmlsignatures/sig1.xml", "<Signature xmlns=\"http://www.w3.org/2000/09/xmldsig#\"/>")
        docx = try addPart(docx, "_xmlsignatures/origin.sigs", "")
        let rels = String(decoding: try readPart(docx, "_rels/.rels"), as: UTF8.self).replacingOccurrences(
            of: "</Relationships>",
            with: "<Relationship Id=\"rIdSig\" Type=\"http://schemas.openxmlformats.org/package/2006/relationships/digital-signature/origin\" Target=\"_xmlsignatures/origin.sigs\"/></Relationships>")
        docx = try replacePart(docx, "_rels/.rels", Array(rels.utf8))
        let readDocx = try DocumentReader.read(docx, format: .docx).document
        (written, warnings) = try writeWithWarnings(readDocx.with(metadata: DocumentMetadata(title: "Changed")), .docx)
        XCTAssertFalse(try self.names(written).contains { $0.hasPrefix("_xmlsignatures/") })
        XCTAssertFalse(String(decoding: try readPart(written, "_rels/.rels"), as: UTF8.self).contains("digital-signature"))
        XCTAssertTrue(warnings.contains { $0.contains("signature") }, "\(warnings)")
    }

    // MARK: - Helpers

    private func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> [UInt8] {
        try writeWithWarnings(document, format).bytes
    }

    private func writeWithWarnings(_ document: PortableDocument, _ format: DocumentFormat) throws -> (bytes: [UInt8], warnings: [String]) {
        var output: [UInt8] = []
        let result = try DocumentWriter.write(document, to: &output, format: format)
        return (output, result.warnings.map(\.message))
    }

    private func names(_ package: [UInt8]) throws -> [String] { try ZipReader(package).allEntries.map(\.name) }

    private func leaks(_ package: [UInt8]) throws -> [String] {
        let zip = try ZipReader(package)
        return try zip.allEntries.filter { String(decoding: try zip.read($0), as: UTF8.self).contains("SECRET") }.map(\.name)
    }

    private func readPart(_ package: [UInt8], _ name: String) throws -> [UInt8] {
        let zip = try ZipReader(package)
        return try zip.read(try XCTUnwrap(zip.allEntries.first { $0.name == name }))
    }

    private func addPart(_ package: [UInt8], _ name: String, _ content: String) throws -> [UInt8] {
        try rewrite(package) { entries in entries.append((name, Array(content.utf8))) }
    }

    private func replacePart(_ package: [UInt8], _ name: String, _ content: [UInt8]) throws -> [UInt8] {
        try rewrite(package) { entries in
            if let index = entries.firstIndex(where: { $0.0 == name }) { entries[index].1 = content }
        }
    }

    private func rewrite(_ package: [UInt8], _ change: (inout [(String, [UInt8])]) -> Void) throws -> [UInt8] {
        let source = try ZipReader(package)
        var entries = try source.allEntries.map { ($0.name, try source.read($0)) }
        change(&entries)
        let target = ZipWriter()
        for (name, data) in entries { _ = try target.add(name, data, store: name == "mimetype") }
        return target.finalize()
    }
}
