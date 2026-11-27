import Foundation
import XCTest
@testable import RegletCore
@testable import RegletOdt
import RegletXml

/// Port of the ODT parts of the .NET `PreservationChecks` (AF11–AF13): the
/// preserving round trip — byte-identical open+save, metadata-only adoption,
/// verbatim re-emission of unchanged blocks and source styles/settings/parts
/// surviving a changed-body rewrite.
final class OdtPreservationChecks: XCTestCase {
    private let office = OdtNamespaces.office
    private let text = OdtNamespaces.text
    private let style = OdtNamespaces.style

    // MARK: - AF02: package diff

    func testClassifiesIdenticalPackageAsUnchanged() throws {
        let package = try OdtTestPackages.writeOdt(try OdtTestPackages.sampleDocument())
        let differences = OdtPreservationDiff.compare(package, package)
        XCTAssertFalse(differences.isEmpty)
        XCTAssertTrue(differences.allSatisfy { $0.status == .unchanged })
    }

    func testDetectsAddedAndRemovedParts() throws {
        let package = try OdtTestPackages.writeOdt(try OdtTestPackages.sampleDocument())
        let extended = try OdtTestPackages.addPart(package, "custom/extra.xml", "<extra/>")

        let losses = OdtPreservationDiff.losses(OdtPreservationDiff.compare(extended, package))
        XCTAssertEqual(losses.count, 1)
        XCTAssertEqual(losses[0].name, "custom/extra.xml")

        let added = OdtPreservationDiff.compare(package, extended)
            .first { $0.name == "custom/extra.xml" }
        XCTAssertEqual(added?.status, .added)
    }

    // MARK: - AF11: unknown parts and open+save

    func testPreservesUnknownOdtParts() throws {
        let package = try OdtTestPackages.addPart(
            try OdtTestPackages.writeOdt(try OdtTestPackages.sampleDocument()),
            "custom/extra.xml", "<extra/>")

        // The fixture itself must be a valid ODT (manifest lists the part).
        XCTAssertTrue(OdtPackageValidator.validate(package).isEmpty,
                      "the ODT fixture with an unknown part is valid")

        let rewritten = try OdtTestPackages.writeOdt(try OdtTestPackages.readOdt(package))
        XCTAssertEqual(package, rewritten, "an unmodified ODT is written back byte-identically (AF11)")
    }

    func testPreservesUnknownOdtPartsOnChange() throws {
        let package = try OdtTestPackages.addPart(
            try OdtTestPackages.writeOdt(try OdtTestPackages.sampleDocument()),
            "custom/extra.xml", "<extra/>")

        let document = try OdtTestPackages.readOdt(package)
        let rewritten = try OdtTestPackages.writeOdt(try OdtTestPackages.withAddedBlock(document))

        let part = OdtPreservationDiff.compare(package, rewritten)
            .first { $0.name == "custom/extra.xml" }
        XCTAssertEqual(part?.status, .unchanged, "AF11: the unknown ODT part survives a body change")
        XCTAssertTrue(OdtPackageValidator.validate(rewritten).isEmpty,
                      "AF11: the rewritten ODT package is valid")
    }

    // MARK: - AF12: body unchanged / per-block

    func testPreservesOdtBodyWhenOnlyMetadataChanges() throws {
        let package = try OdtTestPackages.writeOdt(try OdtTestPackages.sampleDocument())
        let document = try OdtTestPackages.readOdt(package)

        let modified = document.with(metadata: DocumentMetadata(title: "Renamed", language: "en-US"))
        let rewritten = try OdtTestPackages.writeOdt(modified)

        XCTAssertTrue(OdtPackageValidator.validate(rewritten).isEmpty, "AF12: the rewritten ODT package is valid")
        XCTAssertEqual(
            try OdtTestPackages.readPart(package, "content.xml"),
            try OdtTestPackages.readPart(rewritten, "content.xml"),
            "AF12: content.xml is byte-identical for an untouched body")

        let meta = String(decoding: try OdtTestPackages.readPart(rewritten, "meta.xml"), as: UTF8.self)
        XCTAssertTrue(meta.contains("Renamed"), "AF12: the metadata is updated in the adopted package")
    }

    func testPreservesUnmodelledOdtBlockWhenAnotherBlockChanges() throws {
        let document = try PortableDocumentBuilder()
            .paragraph("first").paragraph("second").paragraph("third").build()
        let package = try OdtTestPackages.injectOdtAnnotation(try OdtTestPackages.writeOdt(document))

        let modified = try OdtTestPackages.withReplacedBlock(try OdtTestPackages.readOdt(package), 1, "changed")
        let rewritten = try OdtTestPackages.writeOdt(modified)
        XCTAssertTrue(OdtPackageValidator.validate(rewritten).isEmpty, "AF12: the rewritten ODT package is valid")

        let content = String(decoding: try OdtTestPackages.readPart(rewritten, "content.xml"), as: UTF8.self)
        XCTAssertTrue(content.contains("office:annotation"), "AF12: the unmodelled ODT block is kept")
        XCTAssertTrue(content.contains("changed"), "AF12: the changed block is regenerated")
    }

    // MARK: - AF13: styles/settings + styled blocks

    func testPreservesSourceOdtStyles() throws {
        let document = try PortableDocumentBuilder().paragraph("first").paragraph("second").build()
        var package = try OdtTestPackages.writeOdt(document)

        let styles = try TemplatePackage.loadXml(try OdtTestPackages.readPart(package, "styles.xml"))
        let officeStyles = styles.firstElement(office, "styles")!
        let custom = XmlElement(name: XmlName(namespace: style, localName: "style", prefix: "style"))
        custom.setAttribute(XmlName(namespace: style, localName: "name", prefix: "style"), "CustomNamed")
        custom.setAttribute(XmlName(namespace: style, localName: "family", prefix: "style"), "paragraph")
        officeStyles.appendChild(custom)
        package = try OdtTestPackages.replacePart(
            package, "styles.xml", try TemplatePackage.saveXml(styles))

        let read = try OdtTestPackages.readOdt(package)
        let modified = try OdtTestPackages.withReplacedBlock(read, 1, "changed")
        let rewritten = try OdtTestPackages.writeOdt(modified)
        XCTAssertTrue(OdtPackageValidator.validate(rewritten).isEmpty, "AF13: the rewritten ODT package is valid")

        let rewrittenStyles = String(decoding: try OdtTestPackages.readPart(rewritten, "styles.xml"), as: UTF8.self)
        XCTAssertTrue(rewrittenStyles.contains("CustomNamed"), "AF13: the source styles survive a changed-body rewrite")
    }

    func testPreservesSourceOdtSettings() throws {
        var package = try OdtTestPackages.writeOdt(try OdtTestPackages.sampleDocument())
        let settings = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
            + "<office:document-settings xmlns:office=\"\(office)\" "
            + "xmlns:config=\"urn:oasis:names:tc:opendocument:xmlns:config:1.0\" office:version=\"1.3\">"
            + "<office:settings><config:config-item-set config:name=\"custom\">"
            + "<config:config-item config:name=\"Marker\" config:type=\"string\">CUSTOM_SETTING</config:config-item>"
            + "</config:config-item-set></office:settings></office:document-settings>"
        package = try OdtTestPackages.replacePart(package, "settings.xml", Array(settings.utf8))

        let document = try OdtTestPackages.readOdt(package)
        let rewritten = try OdtTestPackages.writeOdt(try OdtTestPackages.withAddedBlock(document))
        XCTAssertTrue(OdtPackageValidator.validate(rewritten).isEmpty, "AF13: the rewritten ODT package is valid")

        let rewrittenSettings = String(decoding: try OdtTestPackages.readPart(rewritten, "settings.xml"), as: UTF8.self)
        XCTAssertTrue(rewrittenSettings.contains("CUSTOM_SETTING"), "AF13: the source settings survive a changed-body rewrite")
    }

    func testPreservesUnmodelledOdtHeadingWhenAnotherBlockChanges() throws {
        let document = try PortableDocument(
            DocumentMetadata(language: "en-US"),
            sections: [try Section(blocks: [
                Heading(.level1, inlines: [TextRun(text: "title")]),
                Paragraph(TextRun(text: "body")),
            ])])
        let package = try OdtTestPackages.injectOdtAnnotation(try OdtTestPackages.writeOdt(document), "h")

        let modified = try OdtTestPackages.withReplacedBlock(try OdtTestPackages.readOdt(package), 1, "changed")
        let rewritten = try OdtTestPackages.writeOdt(modified)
        XCTAssertTrue(OdtPackageValidator.validate(rewritten).isEmpty, "AF13: the rewritten ODT package is valid")

        let content = String(decoding: try OdtTestPackages.readPart(rewritten, "content.xml"), as: UTF8.self)
        XCTAssertTrue(content.contains("office:annotation"), "AF13: the heading block is kept")
        XCTAssertTrue(content.contains("changed"), "AF13: the changed block is regenerated")
    }

    func testPreservesUnmodelledFormattedOdtParagraph() throws {
        let formatted = Paragraph(
            inlines: [try TextRun(text: "bold", bold: true)],
            style: try ParagraphStyle(alignment: .justify))
        let document = try PortableDocument(
            DocumentMetadata(language: "en-US"),
            sections: [try Section(blocks: [
                formatted, Paragraph(TextRun(text: "second")), Paragraph(TextRun(text: "third")),
            ])])
        let package = try OdtTestPackages.injectOdtAnnotation(try OdtTestPackages.writeOdt(document))

        let modified = try OdtTestPackages.withReplacedBlock(try OdtTestPackages.readOdt(package), 2, "changed")
        let rewritten = try OdtTestPackages.writeOdt(modified)
        XCTAssertTrue(OdtPackageValidator.validate(rewritten).isEmpty, "AF13: the rewritten ODT package is valid")

        let content = String(decoding: try OdtTestPackages.readPart(rewritten, "content.xml"), as: UTF8.self)
        XCTAssertTrue(content.contains("office:annotation"), "AF13: the formatted block is kept")
        XCTAssertTrue(content.contains("changed"), "AF13: the changed block is regenerated")
    }

    func testPreservesUnmodelledOdtListBlock() throws {
        let document = try PortableDocument(
            DocumentMetadata(language: "en-US"),
            sections: [try Section(blocks: [
                TestLists.bullet([
                    ListItem(Paragraph(TextRun(text: "a"))),
                    ListItem(Paragraph(TextRun(text: "b"))),
                ]),
                Paragraph(TextRun(text: "second")),
                Paragraph(TextRun(text: "third")),
            ])], numbering: TestLists.all)
        let package = try OdtTestPackages.injectOdtAnnotation(try OdtTestPackages.writeOdt(document))

        let modified = try OdtTestPackages.withReplacedBlock(try OdtTestPackages.readOdt(package), 2, "changed")
        let rewritten = try OdtTestPackages.writeOdt(modified)
        XCTAssertTrue(OdtPackageValidator.validate(rewritten).isEmpty, "AF13: the rewritten ODT package is valid")

        let content = String(decoding: try OdtTestPackages.readPart(rewritten, "content.xml"), as: UTF8.self)
        XCTAssertTrue(content.contains("office:annotation"), "AF13: the list block is kept")
        XCTAssertTrue(content.contains("changed"), "AF13: the changed block is regenerated")
    }

    func testPreservesUnmodelledOdtTableBlock() throws {
        let document = try PortableDocument(
            DocumentMetadata(language: "en-US"),
            sections: [try Section(blocks: [
                try TableBlock(rows: [
                    try TableRow(cells: [TableCell("A"), TableCell("B")]),
                    try TableRow(cells: [TableCell("1"), TableCell("2")]),
                ]),
                Paragraph(TextRun(text: "second")),
                Paragraph(TextRun(text: "third")),
            ])])
        let package = try OdtTestPackages.injectOdtAnnotation(try OdtTestPackages.writeOdt(document))

        let modified = try OdtTestPackages.withReplacedBlock(try OdtTestPackages.readOdt(package), 2, "changed")
        let rewritten = try OdtTestPackages.writeOdt(modified)
        XCTAssertTrue(OdtPackageValidator.validate(rewritten).isEmpty, "AF13: the rewritten ODT package is valid")

        let content = String(decoding: try OdtTestPackages.readPart(rewritten, "content.xml"), as: UTF8.self)
        XCTAssertTrue(content.contains("office:annotation"), "AF13: the table block is kept")
        XCTAssertTrue(content.contains("changed"), "AF13: the changed block is regenerated")
    }

    func testPreservesUnmodelledFormattedOdtTableCell() throws {
        let document = try PortableDocument(
            DocumentMetadata(language: "en-US"),
            sections: [try Section(blocks: [
                try TableBlock(rows: [
                    try TableRow(cells: [
                        try TableCell(blocks: [Paragraph(TextRun(text: "A"))], background: try Color(hex: "#FF0000")),
                        TableCell("B"),
                    ]),
                    try TableRow(cells: [TableCell("1"), TableCell("2")]),
                ]),
                Paragraph(TextRun(text: "second")),
                Paragraph(TextRun(text: "third")),
            ])])
        let package = try OdtTestPackages.injectOdtAnnotation(try OdtTestPackages.writeOdt(document))

        let modified = try OdtTestPackages.withReplacedBlock(try OdtTestPackages.readOdt(package), 2, "changed")
        let rewritten = try OdtTestPackages.writeOdt(modified)
        XCTAssertTrue(OdtPackageValidator.validate(rewritten).isEmpty, "AF13: the rewritten ODT package is valid")

        let content = String(decoding: try OdtTestPackages.readPart(rewritten, "content.xml"), as: UTF8.self)
        XCTAssertTrue(content.contains("office:annotation"), "AF13: the formatted-cell table is kept")
        XCTAssertTrue(content.contains("changed"), "AF13: the changed block is regenerated")
    }

    func testPreservesUnmodelledTableLevelFormattedOdtTable() throws {
        let table = try TableBlock(rows: [
            try TableRow(cells: [TableCell("A"), TableCell("B")]),
            try TableRow(cells: [TableCell("1"), TableCell("2")]),
        ], border: ParagraphBorder())
        let document = try PortableDocument(
            DocumentMetadata(language: "en-US"),
            sections: [try Section(blocks: [
                table,
                Paragraph(TextRun(text: "second")),
                Paragraph(TextRun(text: "third")),
            ])])
        let package = try OdtTestPackages.injectOdtAnnotation(try OdtTestPackages.writeOdt(document))

        let modified = try OdtTestPackages.withReplacedBlock(try OdtTestPackages.readOdt(package), 2, "changed")
        let rewritten = try OdtTestPackages.writeOdt(modified)
        XCTAssertTrue(OdtPackageValidator.validate(rewritten).isEmpty, "AF13: the rewritten ODT package is valid")

        let content = String(decoding: try OdtTestPackages.readPart(rewritten, "content.xml"), as: UTF8.self)
        XCTAssertTrue(content.contains("office:annotation"), "AF13: the table-level formatted table is kept")
        XCTAssertTrue(content.contains("changed"), "AF13: the changed block is regenerated")
    }

    func testPreservesUnmodelledBrokenOdtTable() throws {
        let table = try TableBlock(rows: [
            try TableRow(cells: [TableCell("A"), TableCell("B")]),
            try TableRow(cells: [TableCell("1"), TableCell("2")]),
        ], border: ParagraphBorder())
        let document = try PortableDocument(
            DocumentMetadata(language: "en-US"),
            sections: [try Section(blocks: [
                PageBreak(),
                table,
                Paragraph(TextRun(text: "second")),
                Paragraph(TextRun(text: "third")),
            ])])
        let package = try OdtTestPackages.injectOdtAnnotation(try OdtTestPackages.writeOdt(document))

        let read = try OdtTestPackages.readOdt(package)
        let modified = try OdtTestPackages.withReplacedBlock(read, read.sections[0].blocks.count - 1, "changed")
        let rewritten = try OdtTestPackages.writeOdt(modified)
        XCTAssertTrue(OdtPackageValidator.validate(rewritten).isEmpty, "AF13: the rewritten ODT package is valid")

        let content = String(decoding: try OdtTestPackages.readPart(rewritten, "content.xml"), as: UTF8.self)
        XCTAssertTrue(content.contains("office:annotation"), "AF13: the broken table is kept")
        XCTAssertTrue(content.contains("changed"), "AF13: the changed block is regenerated")
    }
}
