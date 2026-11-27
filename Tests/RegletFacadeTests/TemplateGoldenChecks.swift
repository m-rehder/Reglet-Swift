import Foundation
import XCTest
@testable import RegletCore
import Reglet
@testable import RegletDocx
@testable import RegletOdt

/// Port of the .NET `TemplateGoldenChecks` (S05): records the bound output of the
/// DOCX and ODT templates. The .NET golden files capture LINQ-to-XML's redundant
/// per-element `xmlns:w` declarations; this Swift writer is namespace-aware and
/// emits each declaration once at the root, so the checks assert the same
/// *content* facts (the marker order and structure the golden encodes) rather
/// than the raw bytes.
final class TemplateGoldenChecks: XCTestCase {
    func testDocxTemplateGolden() throws {
        let template = try createTemplate(.docx, document: try templateDocument())
        let bound = try DocumentTemplate.fromBytes(template)
            .body("Content")
            .bind("Title", blocks: [Paragraph(TextRun(text: "Monatsbericht"))])
            .bindText("Date", "1. October 2026")
        let xml = try writeTemplate(bound, .docx, document: try contentDocument())

        try assertContainsInOrder(xml, [
            "Heading1", "Monatsbericht",
            "Date: ", "1. October 2026",
            "First paragraph", "Windows", "macOS",
        ])
        XCTAssertFalse(xml.contains("{{"), "no placeholder remains")
    }

    func testOdtTemplateGolden() throws {
        let template = try createTemplate(.odt, document: try templateDocument())
        let bound = try DocumentTemplate.fromBytes(template)
            .body("Content")
            .bind("Title", blocks: [Paragraph(TextRun(text: "Monatsbericht"))])
            .bindText("Date", "1. October 2026")
        let xml = try writeTemplate(bound, .odt, document: try contentDocument())

        // ODT encodes a trailing space as `<text:s />`, so "Date: " is split.
        try assertContainsInOrder(xml, [
            "Heading1", "Monatsbericht",
            "Date:", "1.",
            "First", "paragraph", "Windows", "macOS",
        ])
        XCTAssertTrue(xml.contains("October"), "the bound date is present")
        XCTAssertTrue(xml.contains("text:list-style style:name="), "the list style is present")
        XCTAssertFalse(xml.contains("{{"), "no placeholder remains")
    }

    // MARK: - Helpers

    private func templateDocument() throws -> PortableDocument {
        try PortableDocumentBuilder()
            .heading("{{Title}}", level: 1)
            .paragraph { $0.text("Date: ").bold("{{Date}}") }
            .paragraph("{{Content}}")
            .build()
    }

    private func contentDocument() throws -> PortableDocument {
        try PortableDocumentBuilder()
            .paragraph("First paragraph")
            .bulletList("Windows", "macOS")
            .build()
    }

    private func createTemplate(_ format: DocumentFormat, document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        switch format {
        case .docx: _ = try DocxDocumentWriter.write(document, to: &output)
        case .odt: _ = try OdtDocumentWriter.write(document, to: &output)
        default: throw RegletError.unsupported("no template format")
        }
        return output
    }

    private func writeTemplate(
        _ template: DocumentTemplate, _ format: DocumentFormat, document: PortableDocument
    ) throws -> String {
        var output: [UInt8] = []
        var docx = DocxWriteOptions()
        var odt = OdtWriteOptions()
        switch format {
        case .docx:
            docx.template = template
            _ = try DocxDocumentWriter.write(document, to: &output, options: docx)
        case .odt:
            odt.template = template
            _ = try OdtDocumentWriter.write(document, to: &output, options: odt)
        default:
            throw RegletError.unsupported("no template format")
        }
        let name = format == .docx ? "word/document.xml" : "content.xml"
        let reader = try ZipReader(output)
        guard let bytes = try reader.read(name) else {
            throw RegletError.validation("Part missing: \(name)")
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func assertContainsInOrder(_ text: String, _ needles: [String]) throws {
        var searchStart = text.startIndex
        for needle in needles {
            let range = try XCTUnwrap(
                text.range(of: needle, range: searchStart..<text.endIndex),
                "missing or out of order: \(needle)")
            searchStart = range.upperBound
        }
    }
}
