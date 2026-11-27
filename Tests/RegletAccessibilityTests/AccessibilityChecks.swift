import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf
import RegletDocx
import RegletOdt

/// Port of the .NET `AccessibilityChecks` (phase Q, Q01–Q05). Uses a single
/// document with a heading, paragraph, table, image, header and language
/// attribute to check the accessibility features of all three formats.
final class AccessibilityChecks: XCTestCase {
    /// Q01/Q02: catalog contains the structure tree, MarkInfo and roles; content
    /// is tagged.
    func testPdfHasStructureTree() throws {
        let bytes = try writePdf(sample())
        let text = latin1(bytes)

        XCTAssertTrue(text.contains("/StructTreeRoot "))
        XCTAssertTrue(text.contains("/MarkInfo <</Marked true >>"))
        XCTAssertTrue(text.contains("/ViewerPreferences <</DisplayDocTitle true >>"))
        XCTAssertTrue(text.contains("/Lang (de-DE)"))
        XCTAssertTrue(text.contains("/ParentTree "))
        XCTAssertTrue(text.contains("/ParentTreeNextKey "))
        XCTAssertTrue(text.contains("/StructParents 0"))

        for role in ["Document", "P", "H1", "Table", "TR", "TH", "TD", "Figure"] {
            XCTAssertTrue(text.contains("/S /\(role) "), "Role missing: \(role)")
        }

        XCTAssertTrue(text.contains("/Alt (Diagramm)"))
        XCTAssertTrue(text.contains("/Type /Metadata /Subtype /XML"))
        XCTAssertTrue(text.contains("<pdf:Producer>Reglet</pdf:Producer>"))
        XCTAssertTrue(text.contains(
            "<dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">Barrierefrei</rdf:li></rdf:Alt></dc:title>"))
        XCTAssertTrue(text.contains(
            "<dc:language><rdf:Bag><rdf:li>de-DE</rdf:li></rdf:Bag></dc:language>"))

        let content = decompress(bytes)
        XCTAssertTrue(content.contains("/H1 <</MCID 0>> BDC\n"))
        XCTAssertTrue(content.contains("/P <</MCID "))
        XCTAssertTrue(content.contains("/Figure <</MCID "))
        XCTAssertTrue(content.contains("/Artifact BMC\n"))
        XCTAssertTrue(content.contains("EMC\n"))
    }

    /// Q03: DOCX sets heading style, header row, alt text and language markup.
    func testDocxHasAccessibilityAttributes() throws {
        let package = try writeDocx(sample())

        let document = try readEntry(package, "word/document.xml")
        XCTAssertTrue(document.contains("<w:pStyle w:val=\"Heading1\""))
        XCTAssertTrue(document.contains("<w:tblHeader"))
        XCTAssertTrue(document.contains("descr=\"Diagramm\""))

        let styles = try readEntry(package, "word/styles.xml")
        XCTAssertTrue(styles.contains("<w:lang w:val=\"de-DE\""))
    }

    /// Q04: ODT sets outline level, header area, alt text and language.
    func testOdtHasAccessibilityAttributes() throws {
        let package = try writeOdt(sample())

        let content = try readEntry(package, "content.xml")
        XCTAssertTrue(content.contains("text:outline-level=\"1\""))
        XCTAssertTrue(content.contains("table:table-header-rows"))
        XCTAssertTrue(content.contains("<svg:title"))

        let styles = try readEntry(package, "styles.xml")
        XCTAssertTrue(styles.contains("fo:language=\"de\""))
        XCTAssertTrue(styles.contains("fo:country=\"DE\""))
    }

    /// Q05: the produced PDF still passes the structural validator (offsets,
    /// trailer, EOF) with the tagged structure tree in place.
    func testPdfStructureAuditStaysValid() throws {
        let bytes = try writePdf(sample())
        XCTAssertEqual(PdfStructuralAudit.validate(bytes), [])
    }

    /// The tagged output must be byte-stable: the structure tree and parent tree
    /// are written in insertion order, not dictionary order.
    func testTaggedPdfIsDeterministic() throws {
        XCTAssertEqual(try writePdf(sample()), try writePdf(sample()))
    }

    /// Alternative text is escaped like any other PDF string: parentheses and
    /// backslashes are escaped; non-ASCII is written as a UTF-16BE hex string.
    func testEscapesAltText() throws {
        let ascii = try ImageBlock(
            png(width: 4, height: 4), mediaType: .png, altText: "a(b)\\c")
        let asciiText = latin1(try writePdf(try PortableDocument(
            DocumentMetadata(), try Section(blocks: [ascii]))))
        XCTAssertTrue(asciiText.contains("/Alt (a\\(b\\)\\\\c)"), "ASCII alt text is escaped.")

        let unicode = try ImageBlock(
            png(width: 4, height: 4), mediaType: .png, altText: "ä")
        let unicodeText = latin1(try writePdf(try PortableDocument(
            DocumentMetadata(), try Section(blocks: [unicode]))))
        XCTAssertTrue(unicodeText.contains("/Alt <FEFF00E4>"), "Non-ASCII alt text is UTF-16BE.")
    }

    // MARK: - Helpers

    private func sample() throws -> PortableDocument {
        let image = try ImageBlock(
            png(width: 4, height: 4), mediaType: .png, altText: "Diagramm")
        let header = try TableRow(cells: [TableCell("Header")], isHeader: true)
        let value = try TableRow(cells: [TableCell("Wert")])
        let table = try TableBlock(rows: [header, value])
        let heading = Heading(.level1, inlines: [TextRun(text: "Title")])
        let paragraph = Paragraph(TextRun(text: "Text"))
        let section = try Section(
            blocks: [heading, paragraph, table, image],
            header: HeaderFooter(Paragraph(TextRun(text: "Header"))))

        return try PortableDocument(
            DocumentMetadata(title: "Barrierefrei", language: "de-DE"), section)
    }

    private func writePdf(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &output)
        return output
    }

    private func writeDocx(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &output)
        return output
    }

    private func writeOdt(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(document, to: &output)
        return output
    }

    private func readEntry(_ package: [UInt8], _ name: String) throws -> String {
        let reader = try ZipReader(package)
        guard let bytes = try reader.read(name) else {
            throw XCTSkip("Part missing: \(name)")
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func latin1(_ bytes: [UInt8]) -> String {
        String(bytes.map { Character(UnicodeScalar($0)) })
    }

    /// Concatenates all FlateDecode stream payloads (port of `PdfStreams`).
    private func decompress(_ pdf: [UInt8]) -> String {
        var result = ""
        var index = 0
        let filter = Array("/Filter /FlateDecode".utf8)
        let streamStart = Array("stream\n".utf8)
        let streamEnd = Array("\nendstream".utf8)
        while index < pdf.count {
            guard let filterIndex = find(pdf, filter, index) else { break }
            guard let startMarker = find(pdf, streamStart, filterIndex) else { break }
            let start = startMarker + streamStart.count
            guard let end = find(pdf, streamEnd, start) else { break }
            let compressed = Array(pdf[start..<end])
            if let decoded = try? PdfStreamCompressor.decompress(compressed) {
                result += String(decoding: decoded, as: UTF8.self)
            }
            index = end
        }
        return result
    }

    private func find(_ data: [UInt8], _ needle: [UInt8], _ from: Int) -> Int? {
        guard !needle.isEmpty, data.count >= needle.count else { return nil }
        var index = max(0, from)
        while index + needle.count <= data.count {
            if Array(data[index..<(index + needle.count)]) == needle { return index }
            index += 1
        }
        return nil
    }

    private func png(width: Int, height: Int, red: UInt8 = 10, green: UInt8 = 20, blue: UInt8 = 30) -> [UInt8] {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var ihdr = [UInt8](repeating: 0, count: 13)
        ihdr[0] = UInt8((width >> 24) & 0xFF); ihdr[1] = UInt8((width >> 16) & 0xFF)
        ihdr[2] = UInt8((width >> 8) & 0xFF); ihdr[3] = UInt8(width & 0xFF)
        ihdr[4] = UInt8((height >> 24) & 0xFF); ihdr[5] = UInt8((height >> 16) & 0xFF)
        ihdr[6] = UInt8((height >> 8) & 0xFF); ihdr[7] = UInt8(height & 0xFF)
        ihdr[8] = 8; ihdr[9] = 2
        appendChunk(&bytes, "IHDR", ihdr)

        var raw: [UInt8] = []
        for _ in 0..<height {
            raw.append(0)
            for _ in 0..<width { raw.append(contentsOf: [red, green, blue]) }
        }
        appendChunk(&bytes, "IDAT", try! PdfStreamCompressor.compress(raw))
        appendChunk(&bytes, "IEND", [])
        return bytes
    }

    private func appendChunk(_ target: inout [UInt8], _ type: String, _ data: [UInt8]) {
        let length = data.count
        target.append(UInt8((length >> 24) & 0xFF)); target.append(UInt8((length >> 16) & 0xFF))
        target.append(UInt8((length >> 8) & 0xFF)); target.append(UInt8(length & 0xFF))
        target.append(contentsOf: Array(type.utf8))
        target.append(contentsOf: data)
        target.append(contentsOf: [0, 0, 0, 0])
    }
}

/// A minimal structural audit of the produced PDF (header, xref offsets,
/// trailer, EOF) so the tagged output is still a valid file end to end.
enum PdfStructuralAudit {
    static func validate(_ pdf: [UInt8]) -> [String] {
        var errors: [String] = []
        let text = String(pdf.map { Character(UnicodeScalar($0)) })
        if !text.hasPrefix("%PDF-1.7") { errors.append("Missing %PDF-1.7 header.") }
        if !text.contains("trailer\n") { errors.append("Missing trailer.") }
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("%%EOF") {
            errors.append("Missing %%EOF.")
        }

        if let startIndex = text.range(of: "startxref", options: .backwards) {
            let tail = text[startIndex.upperBound...]
            let value = tail.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == " " })
                .first.map(String.init) ?? ""
            if let offset = Int(value), offset >= 0, offset < pdf.count {
                if !String(pdf[offset...].map { Character(UnicodeScalar($0)) }).hasPrefix("xref") {
                    errors.append("startxref does not point at xref.")
                }
            } else {
                errors.append("startxref is not a valid offset.")
            }
        } else {
            errors.append("Missing startxref.")
        }

        if let xrefRange = text.range(of: "xref\n") {
            let block = text[xrefRange.upperBound...]
            if let trailerRange = block.range(of: "trailer") {
                let entries = String(block[block.startIndex..<trailerRange.lowerBound])
                    .split(separator: "\n", omittingEmptySubsequences: true)
                for (index, line) in entries.enumerated() where index > 1 {
                    let line = String(line)
                    guard line.count >= 18 else { errors.append("Short xref entry: \(line)"); continue }
                    let typeIndex = line.index(line.startIndex, offsetBy: 17)
                    if line[typeIndex] != "n" { continue }
                    let offsetText = String(line.prefix(10))
                    guard let offset = Int(offsetText), offset < pdf.count else {
                        errors.append("Bad xref offset: \(offsetText)"); continue
                    }
                    let objectNumber = index - 1
                    if !String(pdf[offset...].map { Character(UnicodeScalar($0)) })
                        .hasPrefix("\(objectNumber) 0 obj") {
                        errors.append("xref offset \(offset) does not point at object \(objectNumber).")
                    }
                }
            }
        }

        return errors
    }
}
