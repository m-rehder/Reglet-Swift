import Foundation
import XCTest
@testable import RegletCore
@testable import RegletDocx
import RegletXml

// Shared numbering definitions in DOCX (ADR-0009, .NET `cf73a42`, `103197b`).

final class DocxNumberingChecks: XCTestCase {
    private let w = DocxConstants.wordprocessingML

    private func write(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &output)
        return output
    }

    private func entry(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(package).read(name)), as: UTF8.self)
    }

    private func item(_ text: String) -> ListItem { ListItem(Paragraph(TextRun(text: text))) }

    private func package(body: String, numbering: String) -> [UInt8] {
        let writer = ZipWriter()
        try! writer.add("word/document.xml", Array(
            "<w:document xmlns:w='\(w)'><w:body>\(body)</w:body></w:document>".utf8))
        try! writer.add("word/numbering.xml", Array("<w:numbering xmlns:w='\(w)'>\(numbering)</w:numbering>".utf8))
        return writer.finalize()
    }

    private func listParagraph(_ text: String, numId: String, ilvl: Int = 0) -> String {
        "<w:p><w:pPr><w:numPr><w:ilvl w:val='\(ilvl)'/><w:numId w:val='\(numId)'/></w:numPr></w:pPr>"
            + "<w:r><w:t>\(text)</w:t></w:r></w:p>"
    }

    func testSharedDefinitionContinuesAcrossAParagraph() throws {
        let steps = try NumberingDefinition(name: "Steps", levels: [try NumberingLevel(kind: .number, start: 4)])
        let document = try PortableDocumentBuilder()
            .numbering(steps).list("Steps", "a").paragraph("between").list("Steps", "b")
            .numberedList("own")
            .build()
        let package = try write(document)

        let body = try entry(package, "word/document.xml")
        XCTAssertEqual(body.components(separatedBy: "<w:numId w:val=\"1\" />").count - 1, 2,
                       "both lists of the definition share numId 1")
        XCTAssertTrue(body.contains("<w:numId w:val=\"2\" />"), "a list of its own gets numId 2")
        let numbering = try entry(package, "word/numbering.xml")
        XCTAssertEqual(numbering.components(separatedBy: "<w:abstractNum ").count - 1, 2)
        XCTAssertTrue(numbering.contains("<w:start w:val=\"4\" />"))

        let read = try DocxDocumentReader.read(package).document
        let lists = read.sections[0].blocks.compactMap { $0 as? ListBlock }
        XCTAssertEqual(lists.count, 3)
        XCTAssertEqual(lists[0].numberingName, lists[1].numberingName, "the read lists share one definition")
        XCTAssertNotEqual(lists[0].numberingName, lists[2].numberingName)
        XCTAssertEqual(read.numbering.first { $0.name == lists[0].numberingName }?.levels[0].start, 4)
    }

    func testWritesAndReadsNumberColorAndWeight() throws {
        let red = try Color(hex: "C00000")
        let marked = try NumberingDefinition(
            name: "Marked", levels: [try NumberingLevel(kind: .bullet, numberColor: red, numberBold: true)])
        let document = try PortableDocumentBuilder().numbering(marked).list("Marked", "x").build()
        let package = try write(document)

        XCTAssertTrue(try entry(package, "word/numbering.xml")
            .contains("<w:rPr><w:b /><w:color w:val=\"C00000\" /></w:rPr>"))
        let level = try XCTUnwrap(try DocxDocumentReader.read(package).document.numbering.first?.levels[0])
        XCTAssertEqual(level.kind, .bullet)
        XCTAssertEqual(level.numberColor, red)
        XCTAssertTrue(level.numberBold)
    }

    func testRejectsUnknownNumberingName() throws {
        let list = try ListBlock(numberingName: "Missing", items: [item("x")])
        let document = try PortableDocument(DocumentMetadata(), try Section(list))
        XCTAssertThrowsError(try write(document)) { error in
            XCTAssertTrue("\(error)".contains("Missing"), "\(error)")
        }
    }

    func testListInHeaderUsesTheDefinition() throws {
        let header = HeaderFooter(blocks: [TestLists.bullet([item("h")])])
        let document = try PortableDocument(
            DocumentMetadata(), sections: [try Section(blocks: [Paragraph(TextRun(text: "body"))], header: header)],
            numbering: TestLists.all)
        let numbering = try entry(try write(document), "word/numbering.xml")
        XCTAssertTrue(numbering.contains("w:numFmt w:val=\"bullet\""))
    }

    func testContinuationParagraphLinesUpWithTheItemText() throws {
        let list = TestLists.number([
            ListItem(blocks: [Paragraph(TextRun(text: "first")), Paragraph(TextRun(text: "second"))]),
        ])
        let document = try PortableDocument(
            DocumentMetadata(), sections: [try Section(list)], numbering: TestLists.all)
        let body = try entry(try write(document), "word/document.xml")
        XCTAssertTrue(body.contains("<w:ind w:left=\"720\""), "the second paragraph is indented to the text")
    }

    func testReadsStartOverrideAsADefinitionOfItsOwn() throws {
        let numbering = "<w:abstractNum w:abstractNumId='0'><w:lvl w:ilvl='0'><w:start w:val='1'/>"
            + "<w:numFmt w:val='lowerRoman'/></w:lvl></w:abstractNum>"
            + "<w:num w:numId='1'><w:abstractNumId w:val='0'/></w:num>"
            + "<w:num w:numId='2'><w:abstractNumId w:val='0'/>"
            + "<w:lvlOverride w:ilvl='0'><w:startOverride w:val='5'/></w:lvlOverride></w:num>"
        let body = listParagraph("a", numId: "1") + listParagraph("b", numId: "2")
        let document = try DocxDocumentReader.read(package(body: body, numbering: numbering)).document

        XCTAssertEqual(document.numbering.map(\.name), ["Numbering1", "Numbering2"])
        XCTAssertEqual(document.numbering[0].levels[0].start, 1)
        XCTAssertEqual(document.numbering[1].levels[0].start, 5)
        XCTAssertEqual(document.numbering[1].levels[0].format, .lowerRoman)
        let lists = document.sections[0].blocks.compactMap { $0 as? ListBlock }
        XCTAssertEqual(lists.map(\.numberingName), ["Numbering1", "Numbering2"])
    }

    func testReadsDeeperLevelsAsANestedList() throws {
        let numbering = "<w:abstractNum w:abstractNumId='0'><w:lvl w:ilvl='0'><w:numFmt w:val='decimal'/></w:lvl>"
            + "<w:lvl w:ilvl='1'><w:numFmt w:val='lowerLetter'/></w:lvl></w:abstractNum>"
            + "<w:num w:numId='1'><w:abstractNumId w:val='0'/></w:num>"
        let body = listParagraph("one", numId: "1") + listParagraph("one-a", numId: "1", ilvl: 1)
            + listParagraph("two", numId: "1")
        let result = try DocxDocumentReader.read(package(body: body, numbering: numbering))

        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let blocks = result.document.sections[0].blocks
        XCTAssertEqual(blocks.count, 1)
        let outer = try XCTUnwrap(blocks[0] as? ListBlock)
        XCTAssertEqual(outer.items.count, 2)
        let nested = try XCTUnwrap(outer.items[0].blocks.last as? ListBlock)
        XCTAssertEqual(nested.nestingLevel, 2)
        XCTAssertEqual(nested.numberingName, outer.numberingName)
        XCTAssertEqual(result.document.numbering[0].levels[1].format, .lowerLetter)
    }

    func testDanglingNumIdIsReadAsTextAndReported() throws {
        let result = try DocxDocumentReader.read(package(body: listParagraph("x", numId: "4"), numbering: ""))
        XCTAssertTrue(result.document.sections[0].blocks.first is Paragraph)
        XCTAssertTrue(result.warnings.contains { $0.message.contains("numbering id '4'") })
    }
}
