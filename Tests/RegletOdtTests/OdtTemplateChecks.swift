import Foundation
import XCTest
@testable import RegletCore
@testable import RegletOdt
import RegletXml

/// Port of the ODT parts of the .NET `OdtTemplateChecks` (S03): inline and block
/// placeholders, body placeholder, style/header preservation, lists, images and
/// the renaming of colliding automatic styles.
final class OdtTemplateChecks: XCTestCase {
    private let office = OdtNamespaces.office
    private let text = OdtNamespaces.text
    private let table = OdtNamespaces.table
    private let draw = OdtNamespaces.draw
    private let xlink = OdtNamespaces.xlink

    // MARK: - Inline

    func testReportsRoundedTablesInTemplate() throws {
        let template = try createTemplate(PortableDocumentBuilder().paragraph("{{Table}}").build())
        let table = try TableBlock(rows: [TableRow(cells: [TableCell("x")])], cornerRadius: Length(points: 6))
        for bind in [false, true] {
            let document = bind ? try emptyDocument() : try PortableDocument(DocumentMetadata(), Section(blocks: [table]))
            var bindings = try DocumentTemplate.fromBytes(template)
            if bind { bindings = try bindings.bind("Table", blocks: [table]) }
            let (result, _) = try write(document, template, bindings)
            XCTAssertTrue(result.warnings.contains { $0.message.contains("rounded table corners") })
        }
    }

    func testBindsInlinePlaceholder() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder().paragraph { $0.text("Date: ").bold("{{Date}}") }.build())
        let (result, package) = try write(
            emptyDocument(), template,
            try DocumentTemplate.fromBytes(template).bindText("Date", "1. October 2026"))
        XCTAssertTrue(result.warnings.isEmpty)
        try requireValid(package, "inline")

        let document = try readDocument(package)
        XCTAssertFalse(containsText(document, "{{Date}}"))
        XCTAssertTrue(containsText(document, "October"))
        let span = document.descendants().first {
            $0.name == XmlName(namespace: text, localName: "span") && $0.allText.contains("October")
        }
        let spanElement = try XCTUnwrap(span, "the inserted text stands in the template's text span")
        XCTAssertNotNil(spanElement.attribute(text, "style-name"))
    }

    func testBindsPlaceholderSplitAcrossRuns() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder().paragraph { $0.text("Date: ").text("{{Da").bold("te}}") }.build())
        let (_, package) = try write(
            emptyDocument(), template,
            try DocumentTemplate.fromBytes(template).bindText("Date", "1. October"))
        try requireValid(package, "split")

        let document = try readDocument(package)
        XCTAssertFalse(containsText(document, "{{"))
        XCTAssertTrue(containsText(document, "October"))
    }

    // MARK: - Block

    func testBindsBlockPlaceholderWithStyle() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder().heading("{{Title}}", level: 1).build())
        let (_, package) = try write(
            emptyDocument(), template,
            try DocumentTemplate.fromBytes(template).bind(
                "Title", blocks: [Paragraph(TextRun(text: "New title"))]))
        try requireValid(package, "block")

        let document = try readDocument(package)
        XCTAssertFalse(containsText(document, "{{Title}}"))
        let paragraph = document.descendants().first {
            $0.name == XmlName(namespace: text, localName: "p") && $0.allText.contains("New")
        }
        let paragraphElement = try XCTUnwrap(paragraph)
        XCTAssertEqual(paragraphElement.attribute(text, "style-name"), "Heading1")
    }

    /// A run with a character style keeps its formatting in a template (ADR-0010).
    private func characterStyledContent() throws -> PortableDocument {
        try PortableDocument(
            DocumentMetadata(),
            sections: [try Section(blocks: [Paragraph(inlines: [
                try TextRun(text: "STARK", characterStyleName: "Strong")])])],
            characterStyles: [try CharacterStyle(name: "Strong", bold: true)])
    }

    private func templateWithStrong(_ defineStrong: Bool) throws -> [UInt8] {
        try createTemplate(try PortableDocument(
            DocumentMetadata(),
            sections: [try Section(blocks: [Paragraph(TextRun(text: "{{Content}}"))])],
            characterStyles: defineStrong ? [try CharacterStyle(name: "Strong", italic: true)] : []))
    }


    func testKeepsCharacterStylesInTemplate() throws {
        for defineStrong in [false, true] {
            let template = try templateWithStrong(defineStrong)
            let (_, package) = try write(
                try characterStyledContent(), template, try DocumentTemplate.fromBytes(template).body("Content"))
            let content = try readText(package, "content.xml")
            let span = try XCTUnwrap(
                content.range(of: #"<text:span text:style-name="([^"]+)">STARK"#, options: .regularExpression),
                "the character-styled run keeps its span")
            let name = String(content[span]).components(separatedBy: "\"")[1]
            let spanStyle = try XCTUnwrap(content.range(of: "style:name=\"\(name)\"").map {
                String(content[$0.lowerBound...].prefix(400)) })
            XCTAssertTrue(spanStyle.contains("style:parent-style-name=\"Strong\""), spanStyle)
            XCTAssertTrue(spanStyle.contains("fo:font-weight=\"bold\""), spanStyle)

            let styles = try readText(package, "styles.xml")
            let strong = styles.components(separatedBy: "style:name=\"Strong\"")
            XCTAssertEqual(strong.count, 2, "the character style is defined exactly once")
            XCTAssertTrue(strong[1].prefix(300).contains(defineStrong ? "italic" : "bold"),
                          "a style the template defines stays the template's")
            try requireValid(package, "character style")
        }
    }

    func testBindsBodyPlaceholder() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder()
                .paragraph("Headertext").paragraph("{{Content}}").paragraph("Footertext").build())
        let document = try PortableDocumentBuilder().paragraph("First").paragraph("Second").build()

        let (_, package) = try write(
            document, template, try DocumentTemplate.fromBytes(template).body("Content"))
        try requireValid(package, "body")

        let content = try readText(package, "content.xml")
        XCTAssertFalse(content.contains("{{Content}}"))
        XCTAssertTrue(content.contains("First") && content.contains("Second"))
        XCTAssertLessThan(try index(of: "Headertext", in: content), try index(of: "First", in: content))
        XCTAssertLessThan(try index(of: "First", in: content), try index(of: "Footertext", in: content))
    }

    func testAppendsWithoutBodyPlaceholder() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder().paragraph("Template").build())
        let (_, package) = try write(
            try PortableDocumentBuilder().paragraph("Appended").build(), template,
            try DocumentTemplate.fromBytes(template))
        try requireValid(package, "append")

        let content = try readText(package, "content.xml")
        XCTAssertTrue(content.contains("Template") && content.contains("Appended"))
        XCTAssertLessThan(try index(of: "Template", in: content), try index(of: "Appended", in: content))
    }

    func testPreservesTemplateParts() throws {
        let section = try Section(
            blocks: [Paragraph(TextRun(text: "{{Content}}"))],
            header: HeaderFooter(blocks: [Paragraph(TextRun(text: "Letterhead"))]))
        let template = try createTemplate(
            try PortableDocument(DocumentMetadata(), sections: [section]))

        let (_, package) = try write(
            try PortableDocumentBuilder().paragraph("Text").build(), template,
            try DocumentTemplate.fromBytes(template).body("Content"))
        try requireValid(package, "parts")

        XCTAssertTrue(try readText(package, "styles.xml").contains("Letterhead"))
        XCTAssertTrue(try readText(package, "content.xml").contains("Text"))
    }

    // MARK: - Lists / images

    func testBindsListInBlockContent() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder().paragraph("{{Liste}}").build())
        let list = TestLists.bullet([
            ListItem(Paragraph(TextRun(text: "one"))),
            ListItem(Paragraph(TextRun(text: "two"))),
        ])
        let (_, package) = try write(
            emptyDocument(), template,
            try DocumentTemplate.fromBytes(template).bind("Liste", blocks: [list]))
        try requireValid(package, "list")

        let content = try readText(package, "content.xml")
        XCTAssertTrue(content.contains("<text:list"))
        XCTAssertTrue(content.contains("text:list-style style:name=\"Bullets\""))
        XCTAssertTrue(content.contains("list-level-style-bullet"))
    }

    func testBindsImageInBlockContent() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder().paragraph("{{Image}}").build())
        let png = Self.png(24, 12)
        let image = try ImageBlock(png, mediaType: .png, altText: "Alt")
        let (_, package) = try write(
            emptyDocument(), template,
            try DocumentTemplate.fromBytes(template).bind("Image", blocks: [image]))
        try requireValid(package, "image")

        let reader = try ZipReader(package)
        XCTAssertTrue(reader.contains("Pictures/image1.png"))
        XCTAssertTrue(try readText(package, "META-INF/manifest.xml").contains("Pictures/image1.png"))

        let document = try readDocument(package)
        XCTAssertFalse(document.descendants(draw, "frame").isEmpty)
        XCTAssertTrue(document.descendants(draw, "image").contains { $0.attribute(xlink, "href") != nil })
    }

    // MARK: - Renaming / warnings

    func testRenamesCollidingStyles() throws {
        // The template already contains a list that uses the numbering definition "Bullets"; the
        // inserted list uses a definition of the same name, so one of the two list styles has to
        // be renamed (OF-B01: the list style carries the definition name).
        let list = TestLists.bullet([ListItem(Paragraph(TextRun(text: "neu")))])
        let withPlaceholder = try createTemplate(try PortableDocument(
            DocumentMetadata(),
            sections: [try Section(blocks: [
                TestLists.bullet([ListItem(Paragraph(TextRun(text: "present")))]),
                Paragraph(TextRun(text: "{{Liste}}")),
            ])],
            numbering: TestLists.all))
        let (_, package) = try write(
            emptyDocument(), withPlaceholder,
            try DocumentTemplate.fromBytes(withPlaceholder).bind("Liste", blocks: [list]))
        try requireValid(package, "rename")

        let content = try readText(package, "content.xml")
        XCTAssertTrue(content.contains("text:list-style style:name=\"Bullets\""), "the template list style is kept")
        XCTAssertTrue(content.contains("text:list-style style:name=\"Bullets_PD\""), "the colliding list style is renamed")
    }

    func testReportsUnboundPlaceholder() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder().paragraph("{{Missing}}").build())
        let (result, package) = try write(
            emptyDocument(), template, try DocumentTemplate.fromBytes(template))
        XCTAssertTrue(result.warnings.contains { $0.message.contains("Missing") })
        XCTAssertTrue(try readText(package, "content.xml").contains("{{Missing}}"))
    }

    func testReportsMissingBodyPlaceholder() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder().paragraph("No placeholder").build())
        let (result, package) = try write(
            try PortableDocumentBuilder().paragraph("Contenttext").build(), template,
            try DocumentTemplate.fromBytes(template).body("Content"))
        XCTAssertTrue(result.warnings.contains { $0.message.contains("Content") })
        XCTAssertTrue(try readText(package, "content.xml").contains("Contenttext"))
    }

    func testRejectsTemplateWithoutContentPart() throws {
        let writer = ZipWriter()
        try writer.add("foo.txt", [0x01])
        let template = try DocumentTemplate.fromBytes(writer.finalize())
        XCTAssertThrowsError(try write(emptyDocument(), [], template)) { error in
            guard case RegletError.validation = error else { return XCTFail("\(error)") }
        }
    }

    func testRejectsInvalidTemplateBytes() throws {
        let template = try DocumentTemplate.fromBytes([1, 2, 3, 4])
        XCTAssertThrowsError(try write(emptyDocument(), [], template)) { error in
            guard case RegletError.validation = error else { return XCTFail("\(error)") }
        }
    }

    func testRepeatsTableRows() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder()
                .table { $0.row("Name", "Qty").row("{{Rows}}{{Name}}", "{{Qty}}") }.build())
        let rows: [[String: String?]] = [
            ["Name": "Apple", "Qty": "3"],
            ["Name": "Pear", "Qty": "5"],
        ]
        let (result, package) = try write(
            emptyDocument(), template,
            try DocumentTemplate.fromBytes(template).repeatRows("Rows", rows))
        XCTAssertTrue(result.warnings.isEmpty)
        try requireValid(package, "repeat")

        let document = try readDocument(package)
        XCTAssertEqual(document.descendants(table, "table-row").count, 3, "header + two rows")
        XCTAssertTrue(containsText(document, "Apple") && containsText(document, "Pear"))
        XCTAssertFalse(containsText(document, "{{"))
    }


    // MARK: - Sections, bands, conditions, hyphenation

    private func twoSections(_ first: String, _ second: String) throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), sections: [
            try Section(blocks: [Paragraph(TextRun(text: first))]),
            try Section(blocks: [Paragraph(TextRun(text: second))]),
        ])
    }

    func testBindsBodyPlaceholderPerSection() throws {
        let template = try createTemplate(try twoSections("{{Content}}", "{{Content}}"))
        let (result, package) = try write(
            try twoSections("FirstSection", "SecondSection"), template,
            try DocumentTemplate.fromBytes(template).body("Content"))
        let body = try XCTUnwrap(readDocument(package).firstElement(office, "body")?.firstElement(office, "text"))
        let sections = body.elements(text, "section")
        XCTAssertEqual(sections.count, 2)
        XCTAssertTrue(sections[0].allText.contains("FirstSection") && !sections[0].allText.contains("SecondSection"))
        XCTAssertTrue(sections[1].allText.contains("SecondSection") && !sections[1].allText.contains("FirstSection"))
        XCTAssertFalse(result.warnings.contains { $0.message.contains("merged into one area") })
        try requireValid(package, "per section")
    }

    func testWritesAutoHyphenation() throws {
        let template = try createTemplate(try PortableDocumentBuilder().paragraph("Template").build())
        var options = OdtWriteOptions()
        options.template = try DocumentTemplate.fromBytes(template)
        options.autoHyphenation = true
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(try PortableDocumentBuilder().paragraph("Text").build(), to: &output, options: options)
        XCTAssertTrue(try readText(output, "styles.xml").contains("fo:hyphenate=\"true\""))
    }

    func testBindsHeadersAndFooters() throws {
        let section = try Section(
            blocks: [Paragraph(TextRun(text: "Body"))],
            header: HeaderFooter(blocks: [Paragraph(inlines: [TextRun(text: "{{Na"), TextRun(text: "me}}")])]),
            footer: HeaderFooter(blocks: [Paragraph(TextRun(text: "{{Image}}"))]))
        let source = try createTemplate(try PortableDocument(DocumentMetadata(), sections: [section]))
        let template = try DocumentTemplate.fromBytes(source).bind("Name", inlines: [try TextRun(text: "Ada", bold: true)])
            .bind("Image", try ImageBlock(Self.png(24, 12), mediaType: .png))
        let (result, package) = try write(try emptyDocument(), source, template)
        let styles = try readText(package, "styles.xml")
        XCTAssertTrue(styles.contains("Ada"))
        XCTAssertTrue(styles.contains("Pictures/image"))
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        try requireValid(package, "bands")
    }

    func testBindsFirstAndEvenBands() throws {
        func band(_ name: String) -> HeaderFooter { HeaderFooter(blocks: [Paragraph(TextRun(text: "{{\(name)}}"))]) }
        let section = try Section(
            blocks: [Paragraph(TextRun(text: "Body"))],
            header: band("Default"), footer: band("DefaultFooter"),
            firstHeader: band("First"), firstFooter: band("FirstFooter"),
            evenHeader: band("Even"), evenFooter: band("EvenFooter"))
        let source = try createTemplate(try PortableDocument(DocumentMetadata(), sections: [section]))
        var template = try DocumentTemplate.fromBytes(source)
        for (name, value) in [("Default", "Alpha"), ("First", "Beta"), ("Even", "Gamma"),
                              ("DefaultFooter", "Delta"), ("FirstFooter", "Epsilon"), ("EvenFooter", "Zeta")] {
            template = try template.bindText(name, value)
        }
        let (result, package) = try write(try emptyDocument(), source, template)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let styles = try readText(package, "styles.xml")
        for value in ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta"] { XCTAssertTrue(styles.contains(value), value) }
        XCTAssertFalse(styles.contains("{{"))
        try requireValid(package, "first/even")
    }

    func testBindsTableAndRepeatedRegionInBands() throws {
        let header = HeaderFooter(blocks: [
            try TableBlock(rows: [TableRow(cells: [TableCell("{{Cell}}")])]),
            Paragraph(TextRun(text: "{{Repeat:Rows}}")),
            Paragraph(TextRun(text: "{{Name}}")),
            Paragraph(TextRun(text: "{{EndRepeat}}")),
        ])
        let source = try createTemplate(try PortableDocument(
            DocumentMetadata(), sections: [try Section(blocks: [Paragraph(TextRun(text: "Body"))], header: header)]))
        let template = try DocumentTemplate.fromBytes(source).bindText("Cell", "CellValue")
            .repeatRegion("Rows", [["Name": "Alice"], ["Name": "Bob"]])
        let (result, package) = try write(try emptyDocument(), source, template)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let styles = try readText(package, "styles.xml")
        XCTAssertTrue(styles.contains("CellValue") && styles.contains("Alice") && styles.contains("Bob"))
        XCTAssertFalse(styles.contains("{{"))
        try requireValid(package, "band region")
    }

    func testBindsBlockConditions() throws {
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Paragraph(TextRun(text: "A")),
            Paragraph(TextRun(text: "{{If:Show}}")),
            Paragraph(TextRun(text: "B")),
            Paragraph(TextRun(text: "{{EndIf}}")),
            Paragraph(TextRun(text: "C")),
            try TableBlock(rows: [
                TableRow(cells: [TableCell("R1")]), TableRow(cells: [TableCell("{{If:Show}}")]),
                TableRow(cells: [TableCell("R2")]), TableRow(cells: [TableCell("{{EndIf}}")]),
                TableRow(cells: [TableCell("R3")]),
            ]),
            TestLists.bullet([
                ListItem(Paragraph(TextRun(text: "L1"))), ListItem(Paragraph(TextRun(text: "{{If:Show}}"))),
                ListItem(Paragraph(TextRun(text: "L2"))), ListItem(Paragraph(TextRun(text: "{{EndIf}}"))),
                ListItem(Paragraph(TextRun(text: "L3"))),
            ]),
        ])], numbering: TestLists.all)
        let template = try createTemplate(document)
        for (value, present, absent) in [
            (false, ["A", "C", "R1", "R3", "L1", "L3"], ["B", "R2", "L2"]),
            (true, ["A", "B", "C", "R1", "R2", "R3", "L1", "L2", "L3"], []),
        ] as [(Bool, [String], [String])] {
            let (_, package) = try write(try emptyDocument(), template, try DocumentTemplate.fromBytes(template).condition("Show", value))
            let all = try readDocument(package).allText
            for part in present { XCTAssertTrue(all.contains(part), "keeps \(part)") }
            for part in absent { XCTAssertFalse(all.contains(part), "removes \(part)") }
            XCTAssertFalse(all.contains("{{"))
            try requireValid(package, "condition \(value)")
        }
    }


    func testWritesAutoHyphenationWithoutTemplate() throws {
        var options = OdtWriteOptions()
        options.autoHyphenation = true
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(try PortableDocumentBuilder().paragraph("Text").build(), to: &output, options: options)
        XCTAssertTrue(try readText(output, "styles.xml").contains("fo:hyphenate=\"true\""))
        // A source package is not taken over verbatim: the option changes styles.xml.
        var again: [UInt8] = []
        let reread = try OdtDocumentReader.read(output).document
        _ = try OdtDocumentWriter.write(reread, to: &again, options: options)
        XCTAssertTrue(try readText(again, "styles.xml").contains("fo:hyphenate=\"true\""))
        try requireValid(again, "hyphenation")
    }

    // MARK: - Helpers

    private func write(
        _ document: PortableDocument, _ templateBytes: [UInt8], _ template: DocumentTemplate
    ) throws -> (WriteResult, [UInt8]) {
        var options = OdtWriteOptions()
        options.template = template
        var output: [UInt8] = []
        let result = try OdtDocumentWriter.write(document, to: &output, options: options)
        return (result, output)
    }

    private func createTemplate(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(document, to: &output)
        return output
    }

    private func emptyDocument() throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [])], numbering: TestLists.all)
    }

    private func readDocument(_ package: [UInt8]) throws -> XmlElement {
        try XmlPullParser.parse(try readBinary(package, "content.xml"))
    }

    private func containsText(_ document: XmlElement, _ text: String) -> Bool {
        document.allText.contains(text)
    }

    private func readText(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try readBinary(package, name), as: UTF8.self)
    }

    private func readBinary(_ package: [UInt8], _ name: String) throws -> [UInt8] {
        let reader = try ZipReader(package)
        guard let bytes = try reader.read(name) else {
            throw RegletError.validation("Part missing: \(name)")
        }
        return bytes
    }

    private func index(of needle: String, in haystack: String) throws -> String.Index {
        try XCTUnwrap(haystack.range(of: needle)?.lowerBound)
    }

    private func requireValid(_ package: [UInt8], _ context: String) throws {
        let errors = OdtPackageValidator.validate(package)
        XCTAssertTrue(errors.isEmpty, "\(context): \(errors.joined(separator: "; "))")
    }

    private static func png(_ width: Int, _ height: Int) -> [UInt8] {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var ihdr = [UInt8](repeating: 0, count: 13)
        ihdr[0] = UInt8((width >> 24) & 0xFF); ihdr[1] = UInt8((width >> 16) & 0xFF)
        ihdr[2] = UInt8((width >> 8) & 0xFF); ihdr[3] = UInt8(width & 0xFF)
        ihdr[4] = UInt8((height >> 24) & 0xFF); ihdr[5] = UInt8((height >> 16) & 0xFF)
        ihdr[6] = UInt8((height >> 8) & 0xFF); ihdr[7] = UInt8(height & 0xFF)
        ihdr[8] = 8; ihdr[9] = 2
        appendChunk(&bytes, "IHDR", ihdr)
        appendChunk(&bytes, "IEND", [])
        return bytes
    }

    private static func appendChunk(_ target: inout [UInt8], _ type: String, _ data: [UInt8]) {
        let length = data.count
        target.append(UInt8((length >> 24) & 0xFF)); target.append(UInt8((length >> 16) & 0xFF))
        target.append(UInt8((length >> 8) & 0xFF)); target.append(UInt8(length & 0xFF))
        target.append(contentsOf: Array(type.utf8))
        target.append(contentsOf: data)
        target.append(contentsOf: [0, 0, 0, 0])
    }
}
