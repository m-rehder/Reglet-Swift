import Foundation
import XCTest
@testable import RegletCore
@testable import RegletOdt
import RegletXml

// Shared numbering definitions in ODT (ADR-0009, .NET `25ef096`, `d7606cf`, `1b142e6`).

final class OdtNumberingChecks: XCTestCase {
    private func write(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(document, to: &output)
        return output
    }

    private func content(_ package: [UInt8]) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(package).read("content.xml")), as: UTF8.self)
    }

    private func count(_ text: String, _ needle: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    func testListsOfOneDefinitionShareAStyleAndContinue() throws {
        let steps = try NumberingDefinition(name: "Steps", levels: [try NumberingLevel(kind: .number, start: 3)])
        let document = try PortableDocumentBuilder()
            .numbering(steps).list("Steps", "a").paragraph("between").list("Steps", "b")
            .build()
        let xml = try content(try write(document))

        XCTAssertEqual(count(xml, "<text:list-style "), 1, "one list style per definition")
        XCTAssertTrue(xml.contains("text:start-value=\"3\""))
        XCTAssertTrue(xml.contains("<text:list text:style-name=\"Steps\" xml:id=\"List1\">"))
        XCTAssertTrue(xml.contains("<text:list text:style-name=\"Steps\" xml:id=\"List2\" text:continue-list=\"List1\">"),
                      "the second list continues the first")
        XCTAssertEqual(count(xml, "<text:list-item text:start-value"), 1, "only the first list restarts")
    }

    func testWritesAllNineLevelsWithColorAndWeight() throws {
        let marked = try NumberingDefinition(name: "Marked", levels: [
            try NumberingLevel(kind: .number, format: .upperRoman,
                               numberColor: try Color(hex: "C00000"), numberBold: true),
            try NumberingLevel(kind: .bullet),
        ])
        let xml = try content(try write(try PortableDocumentBuilder().numbering(marked).list("Marked", "x").build()))

        XCTAssertEqual(count(xml, "<text:list-level-style-number "), 1)
        XCTAssertEqual(count(xml, "<text:list-level-style-bullet "), 8, "deeper levels repeat the last one")
        XCTAssertTrue(xml.contains("style:num-format=\"I\""))
        XCTAssertTrue(xml.contains("<style:text-properties fo:color=\"#C00000\" fo:font-weight=\"bold\""))
    }

    func testReadsTheListStyleAsOneSharedDefinition() throws {
        let marked = try NumberingDefinition(name: "Marked", levels: [
            try NumberingLevel(kind: .number, format: .lowerLetter, start: 2,
                               numberColor: try Color(hex: "0000FF"), numberBold: true),
        ])
        let document = try PortableDocumentBuilder()
            .numbering(marked).list("Marked", "a").paragraph("between").list("Marked", "b")
            .build()
        let read = try OdtDocumentReader.read(try write(document)).document

        let lists = read.sections[0].blocks.compactMap { $0 as? ListBlock }
        XCTAssertEqual(lists.count, 2)
        XCTAssertEqual(lists[0].numberingName, "Marked")
        XCTAssertEqual(lists[1].numberingName, "Marked")
        XCTAssertEqual(read.numbering.count, 1)
        XCTAssertEqual(read.numbering[0].levels[0], marked.levels[0])
    }

    func testNestedListsReadTheirParentStyle() throws {
        let nested = TestLists.number([ListItem(Paragraph(TextRun(text: "inner")))], nestingLevel: 2)
        let outer = TestLists.number([ListItem(blocks: [Paragraph(TextRun(text: "outer")), nested])])
        let document = try PortableDocument(
            DocumentMetadata(), sections: [try Section(outer)], numbering: TestLists.all)
        let read = try OdtDocumentReader.read(try write(document)).document

        let readOuter = try XCTUnwrap(read.sections[0].blocks.first as? ListBlock)
        let readInner = try XCTUnwrap(readOuter.items[0].blocks.last as? ListBlock)
        XCTAssertEqual(readInner.numberingName, readOuter.numberingName)
    }

    func testRejectsUnknownNumberingName() throws {
        let list = try ListBlock(numberingName: "Missing", items: [ListItem(Paragraph(TextRun(text: "x")))])
        XCTAssertThrowsError(try write(try PortableDocument(DocumentMetadata(), try Section(list))))
    }
}
