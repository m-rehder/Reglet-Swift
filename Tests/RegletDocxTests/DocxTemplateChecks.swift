import Foundation
import XCTest
@testable import RegletCore
@testable import RegletDocx
import RegletXml

/// Port of the DOCX parts of the .NET `DocxTemplateChecks` (S02): inline and
/// block placeholders, body placeholder, style/header preservation, lists and
/// images in bound content, row repetition, nested conditions and the error
/// contracts.
final class DocxTemplateChecks: XCTestCase {
    private let w = DocxConstants.wordprocessingML
    private let r = DocxConstants.relationships
    private let a = DocxConstants.drawingMainNamespace

    // MARK: - Inline

    func testBindsInlinePlaceholder() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder().paragraph { $0.text("Date: ").bold("{{Date}}") }.build())
        let (_, package) = try write(
            emptyDocument(), template,
            try DocumentTemplate.fromBytes(template).bindText("Date", "1. October 2026"))
        try requireValid(package, "inline")

        let document = try readDocument(package)
        XCTAssertFalse(containsText(document, "{{Date}}"))
        let run = findRun(document, "1. October 2026")
        XCTAssertNotNil(run?.firstElement(w, "rPr")?.firstElement(w, "b"), "the inserted run inherits bold")
    }

    func testBindsMultipleInlineRuns() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder().paragraph { $0.text("Date: ").text("{{Date}}") }.build())
        let (_, package) = try write(
            emptyDocument(), template,
            try DocumentTemplate.fromBytes(template).bind(
                "Date", inlines: [TextRun(text: "1. "), try TextRun(text: "October", bold: true)]))
        try requireValid(package, "multiple")

        let document = try readDocument(package)
        XCTAssertFalse(containsText(document, "{{Date}}"))
        XCTAssertTrue(containsText(document, "1."))
        XCTAssertNotNil(findRun(document, "October")?.firstElement(w, "rPr")?.firstElement(w, "b"))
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
        try requireValid(package, "block style")

        let document = try readDocument(package)
        XCTAssertFalse(containsText(document, "{{Title}}"))
        let paragraph = document.descendants().first {
            $0.name == XmlName(namespace: w, localName: "p") && $0.allText.contains("New title")
        }
        let paragraphElement = try XCTUnwrap(paragraph)
        XCTAssertEqual(
            paragraphElement.firstElement(w, "pPr")?.firstElement(w, "pStyle")?.attribute(w, "val"),
            "Heading1", "the inserted paragraph inherits the heading style")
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
            let body = try readText(package, "word/document.xml")
            XCTAssertTrue(body.contains("<w:rPr><w:rStyle w:val=\"Strong\" /><w:b /></w:rPr><w:t>STARK"), body)

            let styles = try readText(package, "word/styles.xml")
            let strong = styles.components(separatedBy: "w:styleId=\"Strong\"")
            XCTAssertEqual(strong.count, 2, "the character style is defined exactly once")
            let definition = strong[1].components(separatedBy: "</w:style>")[0]
            XCTAssertTrue(definition.contains(defineStrong ? "<w:i />" : "<w:b />"),
                          "a style the template defines stays the template's: \(definition)")
            try requireValid(package, "character style")
        }
    }

    func testKeepsTableStylesInTemplate() throws {
        let template = try createTemplate(PortableDocumentBuilder().paragraph("{{Table}}").build())
        let style = try TableStyle(name: "Raster", headerRow: TableStyleArea(bold: true))
        let table = try TableBlock(rows: [TableRow(cells: [TableCell("Kopf")], isHeader: true)], style: style)
        for bind in [false, true] {
            let document = bind ? try emptyDocument() : try PortableDocument(DocumentMetadata(), Section(blocks: [table]))
            var options = try DocumentTemplate.fromBytes(template)
            if bind { options = try options.bind("Table", blocks: [table]) }
            let (_, package) = try write(document, template, options)
            let styles = try readText(package, "word/styles.xml")
            XCTAssertTrue(styles.contains("w:styleId=\"Raster\""))
            XCTAssertTrue(styles.contains("<w:tblStylePr w:type=\"firstRow\"><w:rPr><w:b />"))
            try requireValid(package, "table style")
        }
    }

    func testBindsBodyPlaceholder() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder()
                .paragraph("header text").paragraph("{{Content}}").paragraph("Footer text").build())
        let document = try PortableDocumentBuilder().paragraph("First").paragraph("Second").build()

        let (_, package) = try write(
            document, template,
            try DocumentTemplate.fromBytes(template).body("Content"))
        try requireValid(package, "body")

        let body = try readText(package, "word/document.xml")
        XCTAssertFalse(body.contains("{{Content}}"))
        XCTAssertTrue(body.contains("First") && body.contains("Second"))
        XCTAssertLessThan(try index(of: "header text", in: body), try index(of: "First", in: body))
        XCTAssertLessThan(try index(of: "First", in: body), try index(of: "Footer text", in: body))
    }

    func testAppendsWithoutBodyPlaceholder() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder().paragraph("Template").build())
        let (_, package) = try write(
            try PortableDocumentBuilder().paragraph("Appended").build(), template,
            try DocumentTemplate.fromBytes(template))
        try requireValid(package, "append")

        let body = try readText(package, "word/document.xml")
        XCTAssertTrue(body.contains("Template") && body.contains("Appended"))
        XCTAssertLessThan(try index(of: "Template", in: body), try index(of: "Appended", in: body))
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

        let reader = try ZipReader(package)
        XCTAssertTrue(reader.contains("word/header1.xml"), "the template's header is preserved")
        XCTAssertTrue(try readText(package, "word/header1.xml").contains("Letterhead"))
        XCTAssertTrue(try readText(package, "word/styles.xml").contains("Heading1"))
    }


    // MARK: - Sections, bands, hyperlinks (S02/S03)

    private func twoSectionDocument(_ first: String, _ second: String) throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), sections: [
            try Section(blocks: [Paragraph(TextRun(text: first))]),
            try Section(blocks: [Paragraph(TextRun(text: second))]),
        ])
    }

    func testBindsBodyPlaceholderPerSection() throws {
        let template = try createTemplate(try twoSectionDocument("{{Content}}", "{{Content}}"))
        let (result, package) = try write(
            try twoSectionDocument("FirstSection", "SecondSection"), template,
            try DocumentTemplate.fromBytes(template).body("Content"))
        let xml = try readDocument(package)
        let body = try XCTUnwrap(xml.firstElement(w, "body"))
        let children = body.elements
        let breakIndex = try XCTUnwrap(children.firstIndex {
            $0.name == XmlName(namespace: w, localName: "p") && $0.firstElement(w, "pPr")?.firstElement(w, "sectPr") != nil
        })
        func text(_ elements: ArraySlice<XmlElement>) -> String {
            elements.flatMap { $0.descendants().filter { $0.name == XmlName(namespace: w, localName: "t") } }
                .map(\.allText).joined()
        }
        let first = text(children[...breakIndex])
        let second = text(children[(breakIndex + 1)...])
        XCTAssertTrue(first.contains("FirstSection") && !first.contains("SecondSection"))
        XCTAssertTrue(second.contains("SecondSection") && !second.contains("FirstSection"))
        XCTAssertFalse(result.warnings.contains { $0.message.contains("merged into one area") })
        try requireValid(package, "per section")
    }

    func testMergesBodyWhenSectionsDoNotMatch() throws {
        let template = try createTemplate(try twoSectionDocument("{{Content}}", "Static second section"))
        let (result, package) = try write(
            try twoSectionDocument("FirstSection", "SecondSection"), template,
            try DocumentTemplate.fromBytes(template).body("Content"))
        let body = try readText(package, "word/document.xml")
        XCTAssertTrue(body.contains("FirstSection") && body.contains("SecondSection"))
        XCTAssertTrue(result.warnings.contains { $0.message.contains("merged into one area") })
        try requireValid(package, "merged")
    }

    func testBindsHeadersAndFooters() throws {
        let section = try Section(
            blocks: [Paragraph(TextRun(text: "Body"))],
            header: HeaderFooter(blocks: [Paragraph(inlines: [TextRun(text: "{{Na"), TextRun(text: "me}}")])]),
            footer: HeaderFooter(blocks: [Paragraph(TextRun(text: "{{Image}}"))]))
        let source = try createTemplate(try PortableDocument(DocumentMetadata(), sections: [section]))
        let template = try DocumentTemplate.fromBytes(source).bindText("Name", "Ada")
            .bind("Image", try ImageBlock(Self.png(24, 12), mediaType: .png))
        let (result, package) = try write(try emptyDocument(), source, template)
        XCTAssertTrue(try readText(package, "word/header1.xml").contains("Ada"))
        XCTAssertTrue(try readText(package, "word/footer1.xml").contains("drawing"))
        XCTAssertTrue(try readText(package, "word/_rels/footer1.xml.rels").contains("media/image"))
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
        let reader = try ZipReader(package)
        var bands = ""
        for entry in reader.allEntries where entry.name.hasPrefix("word/header") || entry.name.hasPrefix("word/footer") {
            bands += try readText(package, entry.name)
        }
        for text in ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta"] {
            XCTAssertTrue(bands.contains(text), text)
        }
        XCTAssertFalse(bands.contains("{{"))
        try requireValid(package, "first/even")
    }

    func testBindsTableAndRepeatedRegionInBands() throws {
        let header = HeaderFooter(blocks: [
            try TableBlock(rows: [TableRow(cells: [TableCell("{{Cell}}")])]),
            Paragraph(TextRun(text: "{{Repeat:Rows}}")),
            Paragraph(TextRun(text: "{{Name}}")),
            Paragraph(TextRun(text: "{{EndRepeat}}")),
        ])
        let section = try Section(blocks: [Paragraph(TextRun(text: "Body"))], header: header)
        let source = try createTemplate(try PortableDocument(DocumentMetadata(), sections: [section]))
        let template = try DocumentTemplate.fromBytes(source).bindText("Cell", "CellValue")
            .repeatRegion("Rows", [["Name": "Alice"], ["Name": "Bob"]])
        let (result, package) = try write(try emptyDocument(), source, template)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let bands = try readText(package, "word/header1.xml")
        XCTAssertTrue(bands.contains("CellValue"))
        XCTAssertTrue(bands.contains("Alice") && bands.contains("Bob"))
        XCTAssertFalse(bands.contains("{{"))
        try requireValid(package, "band region")
    }

    func testBindsHyperlinksInBodyAndBands() throws {
        let section = try Section(
            blocks: [Paragraph(inlines: [TextRun(text: "{{BodyLink}} "), TextRun(text: "{{Internal}}")])],
            header: HeaderFooter(blocks: [Paragraph(TextRun(text: "{{HeaderLink}}"))]))
        let source = try createTemplate(try PortableDocument(DocumentMetadata(), sections: [section]))
        let template = try DocumentTemplate.fromBytes(source)
            .bind("BodyLink", try Hyperlink(target: "https://body.example/", text: "body"))
            .bind("Internal", try Hyperlink(target: "#Target", text: "jump"))
            .bind("HeaderLink", try Hyperlink(target: "https://header.example/", text: "header"))
        let (result, package) = try write(try emptyDocument(), source, template)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let body = try readText(package, "word/document.xml")
        let bodyRels = try readText(package, "word/_rels/document.xml.rels")
        XCTAssertTrue(body.contains("w:hyperlink") && bodyRels.contains("https://body.example/"))
        XCTAssertTrue(body.contains("w:anchor=\"Target\""))
        XCTAssertFalse(bodyRels.contains("#Target"))
        XCTAssertTrue(try readText(package, "word/header1.xml").contains("w:hyperlink"))
        XCTAssertTrue(try readText(package, "word/_rels/header1.xml.rels").contains("https://header.example/"))
        try requireValid(package, "hyperlinks")
    }


    // MARK: - Native regions, merge fields, clones

    private func rows(_ values: [[String: String]]) -> [[String: String?]] { values.map { $0.mapValues { Optional($0) } } }

    func testBindsNativeWordRegions() throws {
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Paragraph(TextRun(text: "Title")),
            Paragraph(try Field(instruction: " MERGEFIELD TableStart:Rows \\* MERGEFORMAT ", result: "")),
            Paragraph(TextRun(text: "{{Name}}")),
            Paragraph(try Field(instruction: " MERGEFIELD TableEnd:Rows ", result: "")),
            Paragraph(TextRun(text: "Footer")),
        ])])
        let source = try createTemplate(document)
        let template = try DocumentTemplate.fromBytes(source)
            .repeatRegion("Rows", rows([["Name": "Alice"], ["Name": "Bob"]]))
        let (result, package) = try write(try emptyDocument(), source, template)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let text = try readDocument(package).descendants()
            .filter { $0.name == XmlName(namespace: w, localName: "t") }.map(\.allText).joined()
        XCTAssertTrue(text.contains("Title") && text.contains("Footer"))
        XCTAssertTrue(text.contains("Alice") && text.contains("Bob"))
        XCTAssertFalse(text.contains("TableStart") || text.contains("TableEnd") || text.contains("{{"))
        try requireValid(package, "native region")
    }

    func testBindsNativeWordRegionInTable() throws {
        let table = try TableBlock(rows: [
            TableRow(cells: [TableCell("Name"), TableCell("Qty")], isHeader: true),
            TableRow(cells: [
                TableCell(blocks: [Paragraph(try Field(instruction: " MERGEFIELD TableStart:Rows ", result: ""))]),
                TableCell("{{Name}}"), TableCell("{{Qty}}"),
                TableCell(blocks: [Paragraph(try Field(instruction: " MERGEFIELD TableEnd:Rows ", result: ""))]),
            ]),
        ])
        let source = try createTemplate(try PortableDocument(DocumentMetadata(), sections: [
            try Section(blocks: [table, Paragraph(TextRun(text: "After"))])]))
        let template = try DocumentTemplate.fromBytes(source)
            .repeatRegion("Rows", rows([["Name": "Alice", "Qty": "3"], ["Name": "Bob", "Qty": "5"]]))
        let (result, package) = try write(try emptyDocument(), source, template)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let document = try readDocument(package)
        XCTAssertEqual(document.descendants().filter { $0.name == XmlName(namespace: w, localName: "tr") }.count, 3)
        XCTAssertFalse(try readText(package, "word/document.xml").contains("{{"))
        XCTAssertFalse(try readText(package, "word/document.xml").contains("TableStart"))
        try requireValid(package, "native table region")
    }

    func testBindsWordMergeField() throws {
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Paragraph(inlines: [TextRun(text: "Hello "), try Field(instruction: " MERGEFIELD Name \\* UPPER ", result: "«Name»")]),
        ])])
        let source = try createTemplate(document)
        let template = try DocumentTemplate.fromBytes(source).bindText("Name", "ada {{literal}}")
        let (_, package) = try write(try emptyDocument(), source, template)
        let text = try readDocument(package).descendants()
            .filter { $0.name == XmlName(namespace: w, localName: "t") }.map(\.allText).joined()
        XCTAssertTrue(text.contains("Hello ADA {{LITERAL}}"), text)
        try requireValid(package, "merge field")
    }

    func testClonesBookmarkRangeAcrossParagraphs() throws {
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Paragraph(TextRun(text: "{{Repeat:Rows}}")),
            Paragraph(inlines: [try Bookmark(name: "Range"), TextRun(text: "first")]),
            Paragraph(inlines: [TextRun(text: "second"), try BookmarkEnd(name: "Range")]),
            Paragraph(TextRun(text: "{{EndRepeat}}")),
        ])])
        let source = try createTemplate(document)
        let template = try DocumentTemplate.fromBytes(source)
            .repeatRegion("Rows", rows([["Name": "one"], ["Name": "two"]]))
        let (result, package) = try write(try emptyDocument(), source, template)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let body = try readDocument(package)
        let starts = body.descendants().filter { $0.name == XmlName(namespace: w, localName: "bookmarkStart") }
        let ends = body.descendants().filter { $0.name == XmlName(namespace: w, localName: "bookmarkEnd") }
        XCTAssertEqual(starts.count, 2)
        XCTAssertEqual(ends.count, 2)
        XCTAssertEqual(Set(starts.compactMap { $0.attribute(w, "name") }).count, 2)
        try requireValid(package, "bookmark clone")
    }


    func testStrictModeFailsOnUnboundPlaceholder() throws {
        let template = try createTemplate(try PortableDocumentBuilder().paragraph("{{Missing}}").build())
        var options = DocxWriteOptions()
        options.template = try DocumentTemplate.fromBytes(template)
        options.unsupportedContent = .fail
        var output: [UInt8] = []
        XCTAssertThrowsError(try DocxDocumentWriter.write(try emptyDocument(), to: &output, options: options))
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

        let body = try readText(package, "word/document.xml")
        XCTAssertTrue(body.contains("w:numPr"), "the list uses numbering")
        XCTAssertTrue(body.contains("w:numId w:val=\"1\""), "the list uses the first numId (1)")
        let numbering = try readText(package, "word/numbering.xml")
        XCTAssertTrue(numbering.contains("w:abstractNumId=\"0\""), "a new bullet definition is appended")
        XCTAssertTrue(numbering.contains("w:numId=\"1\""), "the new numId is defined")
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
        XCTAssertTrue(reader.contains("word/media/image1.png"), "the image is added as a media part")
        XCTAssertTrue(try readText(package, "word/_rels/document.xml.rels").contains("media/image1.png"))

        let document = try readDocument(package)
        XCTAssertFalse(document.descendants(w, "drawing").isEmpty)
        XCTAssertTrue(document.descendants(a, "blip").contains { $0.attribute(r, "embed") != nil })
    }

    // MARK: - Row repetition / conditions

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
        XCTAssertEqual(document.descendants(w, "tr").count, 3, "header + two rows")
        XCTAssertTrue(containsText(document, "Apple") && containsText(document, "Pear"))
        XCTAssertFalse(containsText(document, "{{"))
    }

    func testNestsConditions() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder().paragraph(
                "A{{If:Outer}}B{{If:Inner}}C{{EndIf}}D{{EndIf}}E").build())
        let (_, package) = try write(
            emptyDocument(), template,
            try DocumentTemplate.fromBytes(template).condition("Outer", true).condition("Inner", false))
        try requireValid(package, "conditions")

        let document = try readDocument(package)
        let text = document.descendants(w, "t").map { $0.text }.joined()
        XCTAssertTrue(text.contains("ABDE"), "the outer branch is kept, the inner dropped")
        XCTAssertFalse(text.contains("{{"))
    }

    // MARK: - Warnings / errors

    func testReportsUnboundPlaceholder() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder().paragraph("{{Missing}}").build())
        let (result, package) = try write(
            emptyDocument(), template, try DocumentTemplate.fromBytes(template))
        XCTAssertTrue(result.warnings.contains { $0.message.contains("Missing") })
        XCTAssertTrue(try readText(package, "word/document.xml").contains("{{Missing}}"))
    }

    func testReportsMissingBodyPlaceholder() throws {
        let template = try createTemplate(
            try PortableDocumentBuilder().paragraph("No placeholder").build())
        let (result, package) = try write(
            try PortableDocumentBuilder().paragraph("Content text").build(), template,
            try DocumentTemplate.fromBytes(template).body("Content"))
        XCTAssertTrue(result.warnings.contains { $0.message.contains("Content") })
        XCTAssertTrue(try readText(package, "word/document.xml").contains("Content text"))
    }

    func testRejectsTemplateWithoutDocumentPart() throws {
        let writer = ZipWriter()
        try writer.add("foo.txt", [0x01])
        let template = try DocumentTemplate.fromBytes(writer.finalize())
        XCTAssertThrowsError(try write(emptyDocument(), [0x50, 0x4B, 0x03, 0x04], template)) { error in
            guard case RegletError.validation = error else { return XCTFail("\(error)") }
        }
    }

    func testRejectsInvalidTemplateBytes() throws {
        let template = try DocumentTemplate.fromBytes([1, 2, 3, 4])
        XCTAssertThrowsError(try write(emptyDocument(), [], template)) { error in
            guard case RegletError.validation = error else { return XCTFail("\(error)") }
        }
    }

    // MARK: - Helpers

    private func write(
        _ document: PortableDocument,
        _ templateBytes: [UInt8],
        _ template: DocumentTemplate
    ) throws -> (WriteResult, [UInt8]) {
        var options = DocxWriteOptions()
        options.template = template
        var output: [UInt8] = []
        let result = try DocxDocumentWriter.write(document, to: &output, options: options)
        return (result, output)
    }

    private func createTemplate(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &output)
        return output
    }

    private func emptyDocument() throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [])], numbering: TestLists.all)
    }

    private func readDocument(_ package: [UInt8]) throws -> XmlElement {
        try XmlPullParser.parse(try readBinary(package, "word/document.xml"))
    }

    private func containsText(_ document: XmlElement, _ text: String) -> Bool {
        document.descendants().contains {
            $0.name == XmlName(namespace: w, localName: "t") && $0.text.contains(text)
        }
    }

    private func findRun(_ document: XmlElement, _ text: String) -> XmlElement? {
        document.descendants().first {
            $0.name == XmlName(namespace: w, localName: "r")
                && $0.elements(w, "t").contains { $0.text.contains(text) }
        }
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
        let errors = DocxPackageValidator.validate(package)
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
