import Foundation
import XCTest
@testable import RegletCore
@testable import RegletDocx
import RegletOdt
import RegletXml

/// Features ported from the .NET library on 2026-11-13: text effects, the character after a list
/// marker, editable ranges and editing at a bookmark.
final class DotNetParityChecks: XCTestCase {
    private func docx(_ document: PortableDocument, _ options: DocxWriteOptions = .default) throws -> (bytes: [UInt8], result: WriteResult) {
        var output: [UInt8] = []
        let result = try DocxDocumentWriter.write(document, to: &output, options: options)
        return (output, result)
    }

    private func odt(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        try OdtDocumentWriter.write(document, to: &output)
        return output
    }

    private func entry(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(package).read(name)), as: UTF8.self)
    }

    private func document(_ blocks: [Block], numbering: [NumberingDefinition] = []) throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks)], numbering: numbering)
    }

    private func text(_ document: PortableDocument) -> String {
        document.sections.flatMap { $0.blocks }.compactMap { $0 as? Paragraph }
            .flatMap { $0.inlines }.compactMap { $0 as? TextRun }.map(\.text).joined()
    }

    func testTextEffectsRoundTrip() throws {
        for effects: TextEffects in [.outline, [.shadow, .emboss], .engrave, []] {
            let doc = try document([Paragraph(try TextRun(text: "Fancy", effects: effects))])
            let fromDocx = try DocxDocumentReader.read(try docx(doc).bytes).document
            let fromOdt = try OdtDocumentReader.read(try odt(doc)).document
            for read in [fromDocx, fromOdt] {
                let run = try XCTUnwrap((read.sections[0].blocks[0] as? Paragraph)?.inlines[0] as? TextRun)
                XCTAssertEqual(run.effects, effects)
            }
        }
    }

    func testListSuffixRoundTrip() throws {
        for suffix in ListSuffix.allCases {
            let definition = try NumberingDefinition(name: "Suffix", levels: [try NumberingLevel(kind: .number, suffix: suffix)])
            let list = try ListBlock(numberingName: "Suffix", items: [ListItem(Paragraph(TextRun(text: "One")))])
            let doc = try document([list], numbering: [definition])
            let package = try docx(doc).bytes
            XCTAssertEqual(try entry(package, "word/numbering.xml").contains("w:suff"), suffix != .tab)
            for read in [try DocxDocumentReader.read(package).document, try OdtDocumentReader.read(try odt(doc)).document] {
                let listRead = try XCTUnwrap(read.sections[0].blocks[0] as? ListBlock)
                XCTAssertEqual(read.numbering.first { $0.name == listRead.numberingName }?.levels[0].suffix, suffix)
            }
        }
    }

    func testEditableRanges() throws {
        let doc = try document([Paragraph(inlines: [
            TextRun(text: "Locked "), try Bookmark(name: "Free"), TextRun(text: "open"), try BookmarkEnd(name: "Free"),
        ])])
        let out = try docx(doc, DocxWriteOptions(protection: .readOnly, editableRanges: ["Free", "Missing"]))
        let body = try entry(out.bytes, "word/document.xml")
        let start = try XCTUnwrap(body.range(of: "<w:permStart"))
        let end = try XCTUnwrap(body.range(of: "<w:permEnd"))
        let open = try XCTUnwrap(body.range(of: "open", range: start.upperBound..<body.endIndex))
        XCTAssertTrue(start.lowerBound < open.lowerBound && open.lowerBound < end.lowerBound)
        XCTAssertTrue(body.contains("w:edGrp=\"everyone\""))
        XCTAssertTrue(out.result.warnings.contains { $0.message.contains("'Missing'") })
    }

    func testReplaceContentAtABookmark() throws {
        let doc = try document([Paragraph(inlines: [
            TextRun(text: "A "), try Bookmark(name: "x"), TextRun(text: "old"), try BookmarkEnd(name: "x"), TextRun(text: " B"),
        ])])
        let result = try DocumentBookmarks.replaceContent(in: doc, bookmark: "x", with: [TextRun(text: "new")])
        XCTAssertEqual(text(result), "A new B")
        XCTAssertEqual(text(doc), "A old B")
        XCTAssertThrowsError(try DocumentBookmarks.replaceContent(in: doc, bookmark: "missing", with: []))

        let zero = try document([Paragraph(inlines: [TextRun(text: "A"), try Bookmark(name: "x"), TextRun(text: "B")])])
        XCTAssertEqual(text(try DocumentBookmarks.replaceContent(in: zero, bookmark: "x", with: [TextRun(text: "-")])), "A-B")

        let foreign = try document([
            Paragraph(inlines: [try Bookmark(name: "r"), TextRun(text: "a")]),
            Paragraph(inlines: [TextRun(text: "b"), try BookmarkEnd(name: "r")]),
        ])
        XCTAssertThrowsError(try DocumentBookmarks.replaceContent(in: foreign, bookmark: "r", with: []))
    }

    func testInsertBlocksAfterABookmark() throws {
        let doc = try document([
            Paragraph(inlines: [try Bookmark(name: "p"), TextRun(text: "first")]),
            Paragraph(TextRun(text: "last")),
        ])
        let result = try DocumentBookmarks.insertBlocks([Paragraph(TextRun(text: "between"))], after: "p", in: doc)
        XCTAssertEqual(text(result), "firstbetweenlast")
    }
}
