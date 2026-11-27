import Foundation
import XCTest
@testable import RegletCore
import Reglet
@testable import RegletDocx
import RegletOdt
import RegletXml

/// Port of the .NET `RoundTripCorpus`/`CorpusChecks` (AF03/AF04): the round-trip
/// CI gate. Runs every corpus case and fails on an unexpected package loss (not
/// covered by the manifest allowlist) and on a stale allowlist entry. The case
/// bytes are generated deterministically in code; the manifest carries only the
/// expected classification.
final class CorpusChecks: XCTestCase {
    private let office = "urn:oasis:names:tc:opendocument:xmlns:office:1.0"
    private let text = "urn:oasis:names:tc:opendocument:xmlns:text:1.0"
    private let dc = "http://purl.org/dc/elements/1.1/"

    private static let unknownPart = "custom/extra.xml"
    private static let generatorIds: Set<String> = [
        "docx-generated", "odt-generated", "docx-unknown-part", "odt-unknown-part",
        "docx-unmodelled-body", "docx-edit-unmodelled", "docx-edit-unmodelled-styled",
        "odt-edit-unmodelled", "odt-edit-unmodelled-heading", "odt-edit-unmodelled-formatted",
        "odt-edit-unmodelled-list", "odt-edit-unmodelled-table",
        "odt-edit-unmodelled-formatted-table", "odt-edit-unmodelled-table-level-formatted",
        "odt-edit-unmodelled-broken-table", "pdf-generated",
    ]

    func testCorpusCasesMatchTheManifest() throws {
        let cases = try loadManifest()
        XCTAssertFalse(cases.isEmpty)

        for item in cases {
            switch item.check {
            case .parts: try checkParts(item)
            case .text: try checkText(item)
            case .verbatim: try checkVerbatim(item)
            case .preserveBlock: try checkPreserveBlock(item)
            }
        }
    }

    // MARK: - Checks

    private func checkParts(_ item: CorpusCase) throws {
        let rewritten = try CorpusPackages.write(
            try CorpusPackages.read(item.original, item.format), item.format)
        try validatePackage(item, rewritten)

        let losses = Set(CorpusDiff.losses(CorpusDiff.compare(item.original, rewritten)).map { $0.name })
        let unexpected = losses.subtracting(item.allowedLosses).sorted()
        XCTAssertTrue(unexpected.isEmpty, "\(item.id): unexpected package loss: \(unexpected)")

        let stale = item.allowedLosses.subtracting(losses).sorted()
        XCTAssertTrue(stale.isEmpty, "\(item.id): allowlist lists parts that are no longer lost: \(stale)")
    }

    private func checkText(_ item: CorpusCase) throws {
        let before = try DocumentReader.readPdfPages(item.original)
        let rewritten = try CorpusPackages.write(
            try CorpusPackages.read(item.original, item.format), item.format)
        let after = try DocumentReader.readPdfPages(rewritten)
        XCTAssertEqual(before, after, "\(item.id): extracted text changed")
    }

    private func checkVerbatim(_ item: CorpusCase) throws {
        let rewritten = try CorpusPackages.write(
            try CorpusPackages.read(item.original, item.format), item.format)
        try validatePackage(item, rewritten)
        XCTAssertEqual(rewritten, item.original, "\(item.id): an unchanged document was not written back byte-identically")
    }

    private func checkPreserveBlock(_ item: CorpusCase) throws {
        let document = try CorpusPackages.read(item.original, item.format)
        let modified = try CorpusPackages.withReplacedLastBlock(document)
        let rewritten = try CorpusPackages.write(modified, item.format)
        try validatePackage(item, rewritten)

        let (part, marker) = item.format == .docx
            ? ("word/document.xml", "commentRangeStart")
            : ("content.xml", "office:annotation")
        let xml = String(decoding: try CorpusPackages.readPart(rewritten, part), as: UTF8.self)
        XCTAssertTrue(xml.contains(marker), "\(item.id): the unmodelled block content was lost (\(marker))")
    }

    private func validatePackage(_ item: CorpusCase, _ package: [UInt8]) throws {
        // Only DOCX is validated here: the injected ODT test part is not listed
        // in an ODF manifest, which the ODT validator (correctly) rejects.
        guard item.format == .docx else { return }
        let errors = CorpusDocxValidator.validate(package)
        XCTAssertTrue(errors.isEmpty, "\(item.id): invalid DOCX package: \(errors.joined(separator: "; "))")
    }

    // MARK: - Generators

    private func generate(_ id: String) throws -> [UInt8] {
        switch id {
        case "docx-generated": return try CorpusPackages.write(try CorpusPackages.sampleDocument(), .docx)
        case "odt-generated": return try CorpusPackages.write(try CorpusPackages.sampleDocument(), .odt)
        case "docx-unknown-part":
            return try CorpusPackages.addPart(
                try CorpusPackages.write(try CorpusPackages.sampleDocument(), .docx),
                Self.unknownPart, Array("<extra/>".utf8))
        case "odt-unknown-part":
            return try CorpusPackages.addPart(
                try CorpusPackages.write(try CorpusPackages.sampleDocument(), .odt),
                Self.unknownPart, Array("<extra/>".utf8))
        case "docx-unmodelled-body":
            return try injectDocxCommentRange(
                try CorpusPackages.write(try CorpusPackages.sampleDocument(), .docx))
        case "docx-edit-unmodelled":
            return try injectDocxCommentRange(try writePlainParagraphs(.docx))
        case "docx-edit-unmodelled-styled":
            return try injectDocxCommentRange(try writeHeadingAndParagraphs(.docx))
        case "odt-edit-unmodelled":
            return try injectOdtAnnotation(try writePlainParagraphs(.odt))
        case "odt-edit-unmodelled-heading":
            return try injectOdtAnnotation(try writeHeadingAndParagraphs(.odt), "h")
        case "odt-edit-unmodelled-formatted":
            return try injectOdtAnnotation(try writeFormattedAndParagraphs())
        case "odt-edit-unmodelled-list":
            return try injectOdtAnnotation(try writeListAndParagraphs())
        case "odt-edit-unmodelled-table":
            return try injectOdtAnnotation(try writeTableAndParagraphs())
        case "odt-edit-unmodelled-formatted-table":
            return try injectOdtAnnotation(try writeFormattedTableAndParagraphs())
        case "odt-edit-unmodelled-table-level-formatted":
            return try injectOdtAnnotation(try writeTableLevelFormattedAndParagraphs())
        case "odt-edit-unmodelled-broken-table":
            return try injectOdtAnnotation(try writeBrokenTableAndParagraphs())
        case "pdf-generated":
            return try CorpusPackages.write(
                try PortableDocumentBuilder().paragraph("RoundTripCorpusText").build(), .pdf)
        default:
            throw RegletError.invalidArgument("No generator for corpus case '\(id)'.")
        }
    }

    private func writePlainParagraphs(_ format: DocumentFormat) throws -> [UInt8] {
        try CorpusPackages.write(
            try PortableDocumentBuilder().paragraph("first").paragraph("second").paragraph("third").build(),
            format)
    }

    private func writeHeadingAndParagraphs(_ format: DocumentFormat) throws -> [UInt8] {
        try CorpusPackages.write(
            try PortableDocument(
                DocumentMetadata(language: "en-US"),
                sections: [try Section(blocks: [
                    Heading(.level1, inlines: [TextRun(text: "title")]),
                    Paragraph(TextRun(text: "body")),
                    Paragraph(TextRun(text: "tail")),
                ])]),
            format)
    }

    private func writeFormattedAndParagraphs() throws -> [UInt8] {
        try CorpusPackages.write(
            try PortableDocument(
                DocumentMetadata(language: "en-US"),
                sections: [try Section(blocks: [
                    Paragraph(
                        inlines: [try TextRun(text: "bold", bold: true)],
                        style: try ParagraphStyle(alignment: .justify)),
                    Paragraph(TextRun(text: "second")),
                    Paragraph(TextRun(text: "third")),
                ])]),
            .odt)
    }

    private func writeListAndParagraphs() throws -> [UInt8] {
        try CorpusPackages.write(
            try PortableDocument(
                DocumentMetadata(language: "en-US"),
                sections: [try Section(blocks: [
                    TestLists.bullet([
                        ListItem(Paragraph(TextRun(text: "a"))),
                        ListItem(Paragraph(TextRun(text: "b"))),
                    ]),
                    Paragraph(TextRun(text: "second")),
                    Paragraph(TextRun(text: "third")),
                ])], numbering: TestLists.all),
            .odt)
    }

    private func writeTableAndParagraphs() throws -> [UInt8] {
        try CorpusPackages.write(try tableDocument(border: nil, formattedCell: false), .odt)
    }

    private func writeFormattedTableAndParagraphs() throws -> [UInt8] {
        try CorpusPackages.write(try tableDocument(border: nil, formattedCell: true), .odt)
    }

    private func writeTableLevelFormattedAndParagraphs() throws -> [UInt8] {
        try CorpusPackages.write(try tableDocument(border: ParagraphBorder(), formattedCell: false), .odt)
    }

    private func writeBrokenTableAndParagraphs() throws -> [UInt8] {
        try CorpusPackages.write(
            try PortableDocument(
                DocumentMetadata(language: "en-US"),
                sections: [try Section(blocks: [
                    PageBreak(),
                    try TableBlock(rows: [
                        try TableRow(cells: [TableCell("A"), TableCell("B")]),
                        try TableRow(cells: [TableCell("1"), TableCell("2")]),
                    ], border: ParagraphBorder()),
                    Paragraph(TextRun(text: "second")),
                    Paragraph(TextRun(text: "third")),
                ])]),
            .odt)
    }

    private func tableDocument(border: ParagraphBorder?, formattedCell: Bool) throws -> PortableDocument {
        let firstRow: TableRow
        if formattedCell {
            firstRow = try TableRow(cells: [
                try TableCell(
                    blocks: [Paragraph(TextRun(text: "A"))], background: try Color(hex: "#FF0000")),
                TableCell("B"),
            ])
        } else {
            firstRow = try TableRow(cells: [TableCell("A"), TableCell("B")])
        }
        return try PortableDocument(
            DocumentMetadata(language: "en-US"),
            sections: [try Section(blocks: [
                try TableBlock(rows: [
                    firstRow,
                    try TableRow(cells: [TableCell("1"), TableCell("2")]),
                ], border: border),
                Paragraph(TextRun(text: "second")),
                Paragraph(TextRun(text: "third")),
            ])])
    }

    // MARK: - Unmodelled-content injectors

    private func injectDocxCommentRange(_ package: [UInt8]) throws -> [UInt8] {
        let root = try TemplatePackage.loadXml(try CorpusPackages.readPart(package, "word/document.xml"))
        let w = DocxConstants.wordprocessingML
        let body = root.firstElement(w, "body")!
        let paragraph = body.elements(w, "p").first!
        let start = XmlElement(name: XmlName(namespace: w, localName: "commentRangeStart", prefix: "w"))
        start.setAttribute(XmlName(namespace: w, localName: "id", prefix: "w"), "1")
        paragraph.insertChild(start, at: 0)
        let end = XmlElement(name: XmlName(namespace: w, localName: "commentRangeEnd", prefix: "w"))
        end.setAttribute(XmlName(namespace: w, localName: "id", prefix: "w"), "1")
        paragraph.appendChild(end)
        return try CorpusPackages.replacePart(
            package, "word/document.xml", try TemplatePackage.saveXml(root))
    }

    private func injectOdtAnnotation(_ package: [UInt8], _ localName: String = "p") throws -> [UInt8] {
        let root = try TemplatePackage.loadXml(try CorpusPackages.readPart(package, "content.xml"))
        guard let body = root.firstElement(office, "body")?.firstElement(office, "text") else {
            return package
        }
        let container = body.elements(text, "section").first ?? body
        let target = container.descendants().first {
            $0.name == XmlName(namespace: text, localName: localName)
        }
        guard let target else { return package }
        let annotation = XmlElement(name: XmlName(namespace: office, localName: "annotation", prefix: "office"))
        annotation.appendChild(XmlElement(name: XmlName(namespace: dc, localName: "creator", prefix: "dc")))
        annotation.appendChild(XmlElement(name: XmlName(namespace: dc, localName: "date", prefix: "dc")))
        annotation.appendChild(XmlElement(name: XmlName(namespace: text, localName: "p", prefix: "text")))
        target.appendChild(annotation)
        return try CorpusPackages.replacePart(
            package, "content.xml", try TemplatePackage.saveXml(root))
    }

    // MARK: - Manifest

    private struct CorpusCase {
        let id: String
        let format: DocumentFormat
        let original: [UInt8]
        let allowedLosses: Set<String>
        let check: CorpusCheck
    }

    private enum CorpusCheck { case parts, text, verbatim, preserveBlock }

    private func loadManifest() throws -> [CorpusCase] {
        let manifestText: String
        if let url = Bundle.module.url(
            forResource: "corpus", withExtension: "txt", subdirectory: "fixtures/roundtrip") {
            manifestText = try String(contentsOf: url, encoding: .utf8)
        } else {
            // Fallback to the source tree (plain `swift test` without a resource bundle).
            let path = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .appendingPathComponent("fixtures/roundtrip/corpus.txt")
            manifestText = try String(contentsOf: path, encoding: .utf8)
        }

        var cases: [CorpusCase] = []
        var seen = Set<String>()
        for raw in manifestText.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let fields = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            XCTAssertEqual(fields.count, 4, "invalid corpus manifest line: \(line)")
            guard fields.count == 4 else { continue }
            let id = fields[0]
            XCTAssertTrue(seen.insert(id).inserted, "duplicate corpus case id '\(id)'")
            let allowed = fields[2] == "-"
                ? Set<String>()
                : Set(fields[2].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
            cases.append(CorpusCase(
                id: id, format: try parseFormat(fields[1]),
                original: try generate(id), allowedLosses: allowed, check: try parseCheck(fields[3])))
        }

        // Generator/manifest sync (AF03): every generator has a manifest entry.
        let manifestIds = Set(cases.map { $0.id })
        let missing = Self.generatorIds.subtracting(manifestIds).sorted()
        XCTAssertTrue(missing.isEmpty, "corpus cases without a manifest entry: \(missing)")
        let unknown = manifestIds.subtracting(Self.generatorIds).sorted()
        XCTAssertTrue(unknown.isEmpty, "manifest cases without a generator: \(unknown)")
        return cases
    }

    private func parseFormat(_ value: String) throws -> DocumentFormat {
        switch value {
        case "docx": return .docx
        case "odt": return .odt
        case "pdf": return .pdf
        default: throw RegletError.invalidArgument("Unknown corpus format '\(value)'.")
        }
    }

    private func parseCheck(_ value: String) throws -> CorpusCheck {
        switch value {
        case "parts": return .parts
        case "text": return .text
        case "verbatim": return .verbatim
        case "preserve-block": return .preserveBlock
        default: throw RegletError.invalidArgument("Unknown corpus check '\(value)'.")
        }
    }
}
