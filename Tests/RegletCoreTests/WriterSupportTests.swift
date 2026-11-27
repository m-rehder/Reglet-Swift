import XCTest
@testable import RegletCore

final class TableLayoutTests: XCTestCase {
    func testScalesATooWideFullSetOfColumnWidthsDown() throws {
        // A table read from DOCX or ODT exceeds the text width by rounding (.NET d3dd9ea).
        let table = try TableBlock(rows: [TableRow(cells: [TableCell("a"), TableCell("b")])],
                                   columnWidths: [Length(points: 300), Length(points: 100)])
        XCTAssertEqual(try TableLayout.resolveColumnWidths(table, columnCount: 2, availablePoints: 200), [150, 50])
        let partial = try TableBlock(rows: [TableRow(cells: [TableCell("a"), TableCell("b")])], columnWidths: [Length(points: 300)])
        XCTAssertThrowsError(try TableLayout.resolveColumnWidths(partial, columnCount: 2, availablePoints: 200),
                             "A partial set without room for the other columns is still rejected.")
    }

    func testExplicitWidthsUnchanged() throws {
        let table = try TableBlock(rows: [], columnWidths: [Length(points: 100), Length(points: 50)])
        let widths = try TableLayout.resolveColumnWidths(table, columnCount: 2, availablePoints: 500)
        XCTAssertEqual(widths, [100, 50])
    }

    func testRemainingColumnsShareEqually() throws {
        let table = try TableBlock(rows: [], columnWidths: [Length(points: 200)])
        let widths = try TableLayout.resolveColumnWidths(table, columnCount: 3, availablePoints: 500)
        XCTAssertEqual(widths, [200, 150, 150])
    }

    func testNoWidths() throws {
        let table = try TableBlock(rows: [])
        let widths = try TableLayout.resolveColumnWidths(table, columnCount: 4, availablePoints: 400)
        XCTAssertEqual(widths, [100, 100, 100, 100])
    }

    func testMoreWidthsThanColumnsThrows() throws {
        let table = try TableBlock(rows: [], columnWidths: [
            Length(points: 10), Length(points: 10), Length(points: 10),
        ])
        XCTAssertThrowsError(
            try TableLayout.resolveColumnWidths(table, columnCount: 2, availablePoints: 100)
        )
    }

    func testNoRoomThrows() throws {
        let table = try TableBlock(
            rows: [], columnWidths: [Length(points: 300), Length(points: 300)]
        )
        XCTAssertThrowsError(
            try TableLayout.resolveColumnWidths(table, columnCount: 3, availablePoints: 500)
        )
        // exactly full with remaining columns: no room left
        let full = try TableBlock(
            rows: [], columnWidths: [Length(points: 500)]
        )
        XCTAssertThrowsError(
            try TableLayout.resolveColumnWidths(full, columnCount: 2, availablePoints: 500)
        )
    }

    func testInvalidAvailableWidthThrows() throws {
        let table = try TableBlock(rows: [])
        XCTAssertThrowsError(
            try TableLayout.resolveColumnWidths(table, columnCount: 2, availablePoints: 0)
        )
        XCTAssertThrowsError(
            try TableLayout.resolveColumnWidths(table, columnCount: 2, availablePoints: .nan)
        )
    }

    func testCellParagraphStyleOverride() throws {
        let style = try ParagraphStyle(alignment: .center)
        let leftCell = try TableCell(blocks: [], alignment: .left)
        let rightCell = try TableCell(blocks: [], alignment: .right)
        XCTAssertEqual(TableLayout.cellParagraphStyle(style, cell: leftCell), style)
        XCTAssertEqual(TableLayout.cellParagraphStyle(style, cell: rightCell).alignment, .right)
    }
}

final class DocumentLimitsTests: XCTestCase {
    private func document(withBlocks blocks: [Block]) -> PortableDocument {
        try! PortableDocument(
            DocumentMetadata(),
            sections: [try! Section(blocks: blocks)]
        )
    }

    func testBlockLimit() {
        let blocks = (0..<20).map { _ in Paragraph(TextRun(text: "x")) }
        let document = document(withBlocks: blocks)
        XCTAssertNoThrow(
            try DocumentLimits.enforce(document, limits: ResourceLimits(maxBlocks: 20))
        )
        XCTAssertThrowsError(
            try DocumentLimits.enforce(document, limits: ResourceLimits(maxBlocks: 19))
        )
    }

    func testCellLimit() {
        let table = try! TableBlock(rows: [
            try! TableRow(cells: [
                try! TableCell(blocks: []), try! TableCell(blocks: []),
                try! TableCell(blocks: []),
            ]),
        ])
        let document = document(withBlocks: [table])
        XCTAssertNoThrow(
            try DocumentLimits.enforce(document, limits: ResourceLimits(maxTableCells: 3))
        )
        XCTAssertThrowsError(
            try DocumentLimits.enforce(document, limits: ResourceLimits(maxTableCells: 2))
        )
    }

    func testTextLengthLimit() {
        let document = document(withBlocks: [Paragraph(TextRun(text: String(repeating: "a", count: 100)))]
        )
        XCTAssertNoThrow(
            try DocumentLimits.enforce(document, limits: ResourceLimits(maxTextLength: 100))
        )
        XCTAssertThrowsError(
            try DocumentLimits.enforce(document, limits: ResourceLimits(maxTextLength: 99))
        )
    }

    func testNestedHyperlinksAndFieldsRespectLimits() throws {
        let field = try Field(instruction: "QUOTE long")
        let inner = try Hyperlink(target: "#inner", inlines: [field])
        let outer = try Hyperlink(target: "#outer", inlines: [inner])
        let document = document(withBlocks: [Paragraph(outer)])
        XCTAssertNoThrow(try DocumentLimits.enforce(document, limits: ResourceLimits(maxTextLength: 10, maxNestingDepth: 2)))
        XCTAssertThrowsError(try DocumentLimits.enforce(document, limits: ResourceLimits(maxTextLength: 9, maxNestingDepth: 2)))
        XCTAssertThrowsError(try DocumentLimits.enforce(document, limits: ResourceLimits(maxTextLength: 10, maxNestingDepth: 1)))
    }

    func testNestedBlocksCounted() {
        let list = try! ListBlock(numberingName: "Bullets", items: [
                ListItem(Paragraph(TextRun(text: "a"))),
                ListItem(Paragraph(TextRun(text: "b"))),
            ]
        )
        let document = document(withBlocks: [list, Paragraph(TextRun(text: "c"))])
        // list itself + 2 item paragraphs + paragraph = 4
        XCTAssertThrowsError(
            try DocumentLimits.enforce(document, limits: ResourceLimits(maxBlocks: 3))
        )
    }
}

final class FontFamiliesTests: XCTestCase {
    func testGenericNames() {
        XCTAssertEqual(FontFamilies.resolve("sans-serif").name, "Arial")
        XCTAssertEqual(FontFamilies.resolve("serif").name, "Times New Roman")
        XCTAssertEqual(FontFamilies.resolve("monospace").name, "Courier New")
    }

    func testCaseInsensitive() {
        XCTAssertEqual(FontFamilies.resolve("SANS-SERIF").name, "Arial")
    }

    func testCustomNameUntouched() {
        XCTAssertEqual(FontFamilies.resolve("Arial").name, "Arial")
        XCTAssertNil(FontFamilies.resolve("Fira Code").generic)
    }
}

final class XmlTextTests: XCTestCase {
    func testAllowedCharactersPassThrough() throws {
        let text = "abc \u{09}\u{0A}\u{0D} def \u{0020}\u{00E9}"
        XCTAssertEqual(try XmlText.sanitize(text, behavior: .replace), text)
        XCTAssertEqual(try XmlText.sanitize(text, behavior: .fail), text)
    }

    func testReplaceMode() throws {
        let text = "a\u{01}b\u{FFFE}c"
        let sanitized = try XmlText.sanitize(text, behavior: .replace)
        XCTAssertEqual(sanitized.unicodeScalars.map { $0.value }, [97, 0xFFFD, 98, 0xFFFD, 99])
    }

    func testFailMode() {
        XCTAssertThrowsError(try XmlText.sanitize("a\u{01}b", behavior: .fail))
        // surrogate-pair scalars in allowed range pass
        XCTAssertNoThrow(try XmlText.sanitize("emoji \u{1F600}", behavior: .fail))
    }

    func testEscapeElement() {
        XCTAssertEqual(XmlText.escapeElement("a & b < c > d"), "a &amp; b &lt; c &gt; d")
        XCTAssertEqual(XmlText.escapeElement("plain"), "plain")
    }

    func testEscapeAttribute() {
        XCTAssertEqual(XmlText.escapeAttribute("a \"b\""), "a &quot;b&quot;")
        XCTAssertEqual(XmlText.quoted("x&y"), "\"x&amp;y\"")
    }

    func testEscapingKeepsMarkupBeforeACombiningMark() {
        // "&", "<" and "\"" each form one Character with the following mark.
        XCTAssertEqual(XmlText.escapeElement("a&\u{0301}b<\u{0301}"), "a&amp;\u{0301}b&lt;\u{0301}")
        XCTAssertEqual(XmlText.escapeAttribute("\"\u{FE0F}"), "&quot;\u{FE0F}")
    }
}

final class TypographyTests: XCTestCase {
    func testConstants() {
        XCTAssertEqual(Typography.lineHeightFactor, 1.2)
        XCTAssertEqual(Typography.paragraphSpaceAfter.points, 6)
        XCTAssertEqual(Typography.spaceBeforeReductionAtSectionStart.points, 6)
        XCTAssertEqual(Typography.tableCellPaddingHorizontal.points, 5.4)
        XCTAssertEqual(Typography.headerFooterDistance.points, 36)
    }

    func testHeadingSizes() {
        XCTAssertEqual(Typography.headingSize(.level1).points, 16)
        XCTAssertEqual(Typography.headingSize(.level2).points, 14)
        XCTAssertEqual(Typography.headingSize(.level6).points, 11)
    }
}

/// The memoized chain resolution matches the recursive definition.
final class StyleChainTests: XCTestCase {
    private func resolve(_ parents: [String: String?], stop: Set<String> = []) -> [String: String] {
        StyleChain.resolveAll(
            Array(parents.keys).sorted(),
            parent: { parents[$0] ?? nil },
            has: { parents[$0] != nil },
            stop: { stop.contains($0) ? "<\($0)>" : nil },
            base: ""
        ) { parent, key in parent + key }
    }

    func testResolvesChainsRootFirst() {
        let result = resolve(["A": "B", "B": "C", "C": nil, "D": "missing"])
        XCTAssertEqual(result["A"], "CBA")
        XCTAssertEqual(result["B"], "CB")
        XCTAssertEqual(result["D"], "D", "a missing parent ends the chain")
    }

    func testStopsAtANamedParent() {
        XCTAssertEqual(resolve(["A": "N", "N": nil], stop: ["N"])["A"], "<N>A")
    }

    func testCycleResolvesLikeTheRecursiveDefinition() {
        // resolve(A) walks A → B → (A visited) and stops: "BA"; from B the walk is B → A: "AB".
        let result = resolve(["A": "B", "B": "A"])
        XCTAssertEqual(result["A"], "BA")
        XCTAssertEqual(result["B"], "AB")
    }
}
