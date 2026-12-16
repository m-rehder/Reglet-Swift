import XCTest
import Foundation
@testable import Reglet
@testable import RegletCore
@testable import RegletCrypto
@testable import RegletDocx
@testable import RegletValidation
@testable import RegletXml

/// Flat OPC (ADR-0053 phase 2), port of the .NET `FlatOpcChecks`: a DOCX package as one XML file, read, written and
/// converted part by part.
final class FlatOpcChecks: XCTestCase {
    private static let pkg = "http://schemas.microsoft.com/office/2006/xmlPackage"
    private static let png = [UInt8](Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!)
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("RegletPdfTests/Fixtures")

    private func sample() throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(title: "Flat"), Section(blocks: [
            Heading(.level1, TextRun(text: "Title")),
            Paragraph(inlines: [TextRun(text: "  two  spaces  "), try TextRun(text: "bold", bold: true),
                                try Hyperlink(target: "https://example.com", inlines: [TextRun(text: "link")])]),
            try ImageBlock(Self.png, mediaType: .png, altText: "dot"),
        ]))
    }

    private func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> [UInt8] {
        var output: [UInt8] = []
        try DocumentWriter.write(document, to: &output, format: format)
        return output
    }

    private func parts(_ package: [UInt8]) throws -> [String: [UInt8]] {
        let zip = try ZipReader(package)
        var result: [String: [UInt8]] = [:]
        for entry in zip.allEntries { result[entry.name] = try zip.read(entry) }
        return result
    }

    private func repack(_ parts: [String: [UInt8]], _ changed: String, _ change: (String) -> String) throws -> [UInt8] {
        let zip = ZipWriter()
        for (name, data) in parts.sorted(by: { $0.key < $1.key }) {
            try zip.add(name, name == changed ? Array(change(String(decoding: data, as: UTF8.self)).utf8) : data)
        }
        return zip.finalize()
    }

    private func shape(_ document: PortableDocument) -> String {
        document.sections[0].blocks.map { block -> String in
            switch block {
            case let paragraph as Paragraph: return "P: " + paragraph.inlines.map(text).joined()
            case let heading as Heading: return "H\(heading.level.rawValue): " + heading.inlines.map(text).joined()
            default: return String(describing: type(of: block))
            }
        }.joined(separator: "\n")
    }

    private func text(_ inline: Inline) -> String {
        if let run = inline as? TextRun { return run.text }
        if let link = inline as? Hyperlink { return link.inlines.map(text).joined() }
        return ""
    }

    /// Flat OPC to DOCX stamps its zip entries with a fixed time, as the package writers do: the same file always gives
    /// the same bytes (with the time of day, a conversion either side of a two-second step differed).
    func testConvertsToTheSameBytes() throws {
        let docx = try DocxFlatOpc.toDocx(try write(try sample(), .flatOpc))
        // The DOS date of every central directory entry (offset 14 of the header): 1980 is year 0.
        var years: [Int] = []
        var index = 0
        while index + 16 <= docx.count {
            if docx[index] == 0x50, docx[index + 1] == 0x4B, docx[index + 2] == 0x01, docx[index + 3] == 0x02 {
                years.append(1980 + Int(UInt16(docx[index + 14]) | UInt16(docx[index + 15]) << 8) >> 9)
                index += 46
            } else {
                index += 1
            }
        }
        XCTAssertTrue(!years.isEmpty && years.allSatisfy { $0 == 1980 }, "Every entry has the fixed time: \(years)")
        XCTAssertEqual(years.count, try ZipReader(docx).allEntries.count, "every entry seen")
    }

    func testConvertsPartByPart() throws {
        let docx = try write(try sample(), .docx)
        let flat = try DocxFlatOpc.fromDocx(docx)
        let text = String(decoding: flat, as: UTF8.self)
        XCTAssertTrue(text.contains("<?mso-application progid=\"Word.Document\"?><pkg:package"))
        let root = try XmlPullParser.parse(flat)
        let partElements = root.elements(Self.pkg, "part")
        XCTAssertTrue(partElements.contains { $0.attribute(Self.pkg, "name") == "/word/document.xml" && $0.firstElement(Self.pkg, "xmlData") != nil })
        XCTAssertTrue(partElements.contains { ($0.attribute(Self.pkg, "contentType") ?? "").hasPrefix("image/") && $0.firstElement(Self.pkg, "binaryData") != nil })
        XCTAssertFalse(partElements.contains { $0.attribute(Self.pkg, "name") == "/[Content_Types].xml" })

        let back = try DocxFlatOpc.toDocx(flat)
        let original = try parts(docx), restored = try parts(back)
        XCTAssertEqual(Set(original.keys), Set(restored.keys))
        for (name, data) in original where name != "[Content_Types].xml" {
            if name.hasSuffix(".png") {
                XCTAssertEqual(data, restored[name], name)
            } else {
                // The part's root element comes back as it was written.
                let a = try XmlPullParser.parse(data), b = try XmlPullParser.parse(restored[name]!)
                XCTAssertEqual(Array(data[a.sourceOffset..<a.sourceEnd]), Array(restored[name]![b.sourceOffset..<b.sourceEnd]), name)
            }
        }
        let report = try DocumentValidator.validate(back)
        XCTAssertTrue(report.isValid, report.issues.map(\.message).joined(separator: "; "))
    }

    func testWritesAndReadsThroughTheFacade() throws {
        XCTAssertEqual(try DocumentWriter.formatFromPath("letter.xml"), .flatOpc)
        let flat = try write(try sample(), .flatOpc)
        let read = try DocumentReader.read(flat, format: .flatOpc)
        let viaDocx = try DocumentReader.read(try write(try sample(), .docx), format: .docx)
        XCTAssertTrue(read.warnings.isEmpty)
        XCTAssertEqual(shape(read.document), shape(viaDocx.document))
        XCTAssertEqual(read.document.metadata.title, "Flat")

        // An unchanged Flat OPC file is written back the same, and as DOCX it is the package it describes.
        let again = try write(read.document, .flatOpc)
        XCTAssertEqual(again, try write(try DocumentReader.read(again, format: .flatOpc).document, .flatOpc))
        XCTAssertEqual(try write(read.document, .docx), try DocxFlatOpc.toDocx(flat))
        for format: DocumentFormat in [.odt, .pdf, .html, .markdown] {
            XCTAssertFalse(try write(read.document, format).isEmpty, "\(format)")
        }
    }

    func testKeepsWhitespaceAndImages() throws {
        let read = try DocumentReader.read(try write(try sample(), .flatOpc), format: .flatOpc).document
        let paragraph = try XCTUnwrap(read.sections[0].blocks.compactMap { $0 as? Paragraph }.first)
        XCTAssertEqual((paragraph.inlines.first as? TextRun)?.text, "  two  spaces  ")
        let image = read.sections[0].blocks.compactMap { $0 as? ImageBlock }.first
            ?? read.sections[0].blocks.compactMap { $0 as? Paragraph }.flatMap(\.inlines).compactMap { ($0 as? InlineImage)?.image }.first
        XCTAssertEqual(image?.data, Self.png)
    }

    func testRejectsWhatItCannotWrite() throws {
        var output: [UInt8] = []
        XCTAssertThrowsError(try DocxDocumentWriter.write(
            try sample(), to: &output, options: DocxWriteOptions(encryption: DocxEncryptionOptions(password: "secret"), flatOpc: true)))
        let signature = try DocxSignatureOptions(certificate: certificate(), privateKey: key())
        XCTAssertThrowsError(try DocxDocumentWriter.write(
            try sample(), to: &output, options: DocxWriteOptions(signature: signature, flatOpc: true)))
    }

    func testRejectsMalformedPackages() throws {
        let part = "<pkg:part pkg:name=\"/word/document.xml\" pkg:contentType=\"application/xml\"><pkg:xmlData><x/></pkg:xmlData></pkg:part>"
        let open = "<pkg:package xmlns:pkg=\"\(Self.pkg)\">"
        let bad = [
            "<root/>",
            open + part + part + "</pkg:package>",
            open + "<pkg:part pkg:name=\"/../evil\" pkg:contentType=\"a/b\"><pkg:binaryData>AA==</pkg:binaryData></pkg:part></pkg:package>",
            // A drive, as the package path rules refuse it in a ZIP.
            open + "<pkg:part pkg:name=\"/C:/Users/Public/x.txt\" pkg:contentType=\"text/plain\"><pkg:binaryData>QUJD</pkg:binaryData></pkg:part></pkg:package>",
            open + "<pkg:part pkg:name=\"/a\" pkg:contentType=\"a/b\"/></pkg:package>",
            open + "<pkg:part pkg:name=\"/a\" pkg:contentType=\"a/b\"><pkg:binaryData>not base64!</pkg:binaryData></pkg:part></pkg:package>",
            "<!DOCTYPE x [<!ENTITY e \"e\">]>" + open + "</pkg:package>",
            open,
            open + "<pkg:part pkg:name=\"/a.xml\" pkg:contentType=\"application/xml\"><pkg:xmlData><a/><b/></pkg:xmlData></pkg:part></pkg:package>",
        ]
        for xml in bad {
            XCTAssertThrowsError(try DocumentReader.read(Array(xml.utf8), format: .flatOpc), xml) { error in
                XCTAssertTrue(error is RegletError, xml)
            }
        }

        // Damaged copies of a real file fail cleanly.
        let flat = try write(try sample(), .flatOpc)
        var random = SeededRandom(seed: 61)
        for _ in 0..<200 {
            var bytes = flat
            for _ in 0..<(1 + Int(random.next() % 8)) {
                bytes[Int(random.next() % UInt64(bytes.count))] = UInt8(truncatingIfNeeded: random.next())
            }
            do { _ = try DocumentReader.read(bytes, format: .flatOpc) } catch is RegletError {} catch {
                XCTFail("Not a RegletError: \(error)")
            }
        }
    }

    /// What the phase audit found.
    func testKeepsAuditCases() throws {
        // Namespaces declared only on pkg:package (as XSLT writes them) keep their prefixes in the part.
        let declaredAbove = """
            <pkg:package xmlns:pkg="\(Self.pkg)" xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
            xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml" xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006">\
            <pkg:part pkg:name="/_rels/.rels" pkg:contentType="application/vnd.openxmlformats-package.relationships+xml"><pkg:xmlData>\
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" \
            Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>\
            </Relationships></pkg:xmlData></pkg:part>\
            <pkg:part pkg:name="/word/document.xml" pkg:contentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml">\
            <pkg:xmlData><w:document mc:Ignorable="w14"><w:body><w:p w14:paraId="1"><w:r><w:t>Hi</w:t></w:r></w:p></w:body></w:document>\
            </pkg:xmlData></pkg:part></pkg:package>
            """
        let part = String(decoding: try parts(try DocxFlatOpc.toDocx(Array(declaredAbove.utf8)))["word/document.xml"]!, as: UTF8.self)
        XCTAssertTrue(part.contains("<w:document xmlns:w=") && part.contains("xmlns:w14=") && part.contains("xmlns:mc=")
            && part.contains("mc:Ignorable=\"w14\"") && !part.contains("xmlns:pkg"), part)
        let hi = try DocumentReader.read(Array(declaredAbove.utf8), format: .flatOpc).document.sections[0].blocks.first as? Paragraph
        XCTAssertEqual((hi?.inlines.first as? TextRun)?.text, "Hi")

        // A lone carriage return in text (a character reference in the part) survives the trip.
        let withCr = try repack(try parts(try write(try sample(), .docx)), "word/document.xml") { $0.replacingOccurrences(of: "two", with: "t&#xD;o") }
        let crPart = try XmlPullParser.parse(try parts(try DocxFlatOpc.toDocx(try DocxFlatOpc.fromDocx(withCr)))["word/document.xml"]!)
        XCTAssertTrue(crPart.descendants().contains { $0.name.localName == "t" && $0.text.contains("t\ro") })

        // UTF-16 with a byte order mark is recognised.
        let flat = String(decoding: try DocxFlatOpc.fromDocx(try write(try sample(), .docx)), as: UTF8.self)
        var utf16: [UInt8] = [0xFF, 0xFE]
        for unit in flat.replacingOccurrences(of: "encoding=\"utf-8\"", with: "encoding=\"utf-16\"").utf16 {
            utf16.append(UInt8(unit & 0xFF))
            utf16.append(UInt8(unit >> 8))
        }
        XCTAssertEqual(try DocumentReader.read(utf16, format: .flatOpc).document.sections[0].blocks.count, 3)

        // A signed package loses its signature in Flat OPC (it covers bytes Flat OPC does not keep), not its content.
        var signedPackage: [UInt8] = []
        _ = try DocxDocumentWriter.write(
            try sample(), to: &signedPackage, options: DocxWriteOptions(signature: try DocxSignatureOptions(certificate: certificate(), privateKey: key())))
        let restored = try DocxFlatOpc.toDocx(try DocxFlatOpc.fromDocx(signedPackage))
        XCTAssertTrue(try DocxSignatureReader.read(restored).isEmpty)
        XCTAssertFalse(try parts(restored).keys.contains { $0.hasPrefix("_xmlsignatures") })
        XCTAssertTrue(try DocumentValidator.validate(restored).isValid)

        // Duplicate content type entries are taken as the reader takes them.
        let duplicate = try repack(try parts(try write(try sample(), .docx)), "[Content_Types].xml") {
            $0.replacingOccurrences(of: "<Default Extension=\"png\"", with: "<Default Extension=\"PNG\" ContentType=\"image/png\"/><Default Extension=\"png\"")
        }
        XCTAssertTrue(String(decoding: try parts(duplicate)["[Content_Types].xml"]!, as: UTF8.self).contains("\"PNG\""))
        XCTAssertFalse(try DocxFlatOpc.fromDocx(duplicate).isEmpty)
    }

    /// Findings of the audit of the Swift port (b1b05ca).
    func testKeepsSwiftAuditCases() throws {
        let head = "<pkg:package xmlns:pkg=\"\(Self.pkg)\"><pkg:part pkg:name=\"/a.xml\" pkg:contentType=\"application/xml\"><pkg:xmlData xmlns:x=\"urn:x\">"
        let tail = "</pkg:xmlData></pkg:part></pkg:package>"

        // Invalid UTF-8 in a name was a trap (the insertion point came from the decoded name); now a validation error.
        let trap = Array(head.utf8) + [0x3C, 0xFF, 0xFF, 0x2F, 0x3E] + Array(tail.utf8)
        XCTAssertThrowsError(try DocxFlatOpc.toDocx(trap)) { XCTAssertTrue($0 is RegletError, "\($0)") }

        // A non-ASCII root name gets the ancestor's declarations right after its name.
        let named = try DocxFlatOpc.toDocx(Array((head + "<x:Größe a=\"1\"/>" + tail).utf8))
        let part = String(decoding: try parts(named)["a.xml"] ?? [], as: UTF8.self)
        XCTAssertTrue(part.contains("<x:Größe xmlns:x=\"urn:x\" a=\"1\"/>"), part)

        // The pkg prefix used inside a part is declared in it.
        let pkgInside = try DocxFlatOpc.toDocx(Array((head + "<pkg:r/>" + tail).utf8))
        let pkgPart = String(decoding: try parts(pkgInside)["a.xml"] ?? [], as: UTF8.self)
        XCTAssertNoThrow(try XmlPullParser.parse(Array(pkgPart.utf8)), pkgPart)
        XCTAssertTrue(pkgPart.contains("xmlns:pkg="), pkgPart)

        // A Flat OPC file in an 8-bit encoding other than UTF-8 is refused.
        // Built step by step: Swift 6.0 cannot type-check one long sum of arrays in reasonable time.
        var latin1File: [UInt8] = Array("<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?>".utf8)
        latin1File += Array(head.utf8)
        latin1File += Array("<r>".utf8)
        latin1File.append(0xE4)
        latin1File += Array("</r>".utf8)
        latin1File += Array(tail.utf8)
        XCTAssertThrowsError(try DocxFlatOpc.toDocx(latin1File)) { XCTAssertTrue($0 is RegletError, "\($0)") }

        // Parts in Latin-1 or with invalid UTF-8 stay bytes (Base64) in Flat OPC, so the file stays well-formed.
        var package = try parts(try write(try sample(), .docx))
        package["latin1.xml"] = Array("<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><r>".utf8) + [0xE4] + Array("</r>".utf8)
        package["bad.xml"] = Array("<r>".utf8) + [0xC3] + Array("</r>".utf8)
        let zip = ZipWriter()
        for (name, data) in package.sorted(by: { $0.key < $1.key }) {
            try zip.add(name, name == "[Content_Types].xml"
                ? Array(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "</Types>", with: "<Override PartName=\"/latin1.xml\" ContentType=\"application/xml\"/><Override PartName=\"/bad.xml\" ContentType=\"application/xml\"/></Types>").utf8)
                : data)
        }
        let flat = try DocxFlatOpc.fromDocx(zip.finalize())
        XCTAssertNoThrow(try XmlPullParser.parse(flat))
        let back = try parts(try DocxFlatOpc.toDocx(flat))
        XCTAssertEqual(back["latin1.xml"], package["latin1.xml"])
        XCTAssertEqual(back["bad.xml"], package["bad.xml"])

        // A part name with a control character is refused (it cannot be written as XML).
        let weird = ZipWriter()
        for (name, data) in try parts(try write(try sample(), .docx)) { try weird.add(name, data) }
        try weird.add("x\u{1}.bin", [1, 2, 3])
        XCTAssertThrowsError(try DocxFlatOpc.fromDocx(weird.finalize())) { XCTAssertTrue($0 is RegletError, "\($0)") }
    }

    private func certificate() throws -> X509Certificate {
        try X509Certificate(der: [UInt8](Data(contentsOf: Self.fixtures.appendingPathComponent("keys/signer.cer"))))
    }

    private func key() throws -> RsaPrivateKey {
        try RsaPrivateKey(pem: String(contentsOf: Self.fixtures.appendingPathComponent("keys/signer-pkcs8.pem"), encoding: .utf8))
    }
}
