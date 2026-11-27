import XCTest
@testable import RegletCore

final class ListTests: XCTestCase {
    func testListBlockDefaults() throws {
        let list = try ListBlock(numberingName: "Bullets", items: [ListItem(Paragraph(TextRun(text: "a")))])
        XCTAssertEqual(list.numberingName, "Bullets")
        XCTAssertEqual(list.items.count, 1)
        XCTAssertEqual(list.nestingLevel, 1)
    }

    func testListBlockRejectsInvalidNumberingName() {
        for name in ["", "1st", "two words", "a:b"] {
            XCTAssertThrowsError(try ListBlock(numberingName: name, items: []), name)
        }
    }

    func testNestingLevelRange() throws {
        XCTAssertNoThrow(try ListBlock(numberingName: "n", items: [], nestingLevel: 1))
        XCTAssertNoThrow(try ListBlock(numberingName: "n", items: [], nestingLevel: 9))
        XCTAssertThrowsError(try ListBlock(numberingName: "n", items: [], nestingLevel: 0))
        XCTAssertThrowsError(try ListBlock(numberingName: "n", items: [], nestingLevel: 10))
    }

    func testNumberingLevelRejectsStartBelowOne() {
        XCTAssertThrowsError(try NumberingLevel(start: 0))
        XCTAssertThrowsError(try NumberingLevel(start: -1))
    }

    func testNumberingDefinitionRepeatsLastLevel() throws {
        let first = try NumberingLevel(kind: .number)
        let second = try NumberingLevel(kind: .bullet, numberBold: true)
        let definition = try NumberingDefinition(name: "Mixed", levels: [first, second])
        XCTAssertEqual(definition.levels.count, NumberingDefinition.maxLevels)
        XCTAssertEqual(definition.levels[0], first)
        XCTAssertEqual(Array(definition.levels[1...]), Array(repeating: second, count: 8))
    }

    func testNumberingDefinitionValidation() throws {
        XCTAssertThrowsError(try NumberingDefinition(name: "Empty", levels: []))
        XCTAssertThrowsError(try NumberingDefinition(name: "Ten", levels: Array(repeating: try NumberingLevel(), count: 10)))
        XCTAssertThrowsError(try NumberingDefinition(name: "9x", levels: [try NumberingLevel()]))
        XCTAssertNoThrow(try NumberingDefinition(name: "Liste_ä-1.x", levels: [try NumberingLevel()]))
    }

    func testDocumentRejectsDuplicateNumberingNames() throws {
        let definition = try NumberingDefinition(name: "Same", levels: [try NumberingLevel()])
        XCTAssertThrowsError(try PortableDocument(
            DocumentMetadata(), sections: [try Section(blocks: [])], numbering: [definition, definition]))
    }

    func testBuilderSharesOrRestartsNumbering() throws {
        let shared = try NumberingDefinition(name: "Steps", levels: [try NumberingLevel(kind: .number)])
        let document = try PortableDocumentBuilder()
            .bulletList("a").numberedList("b")
            .numbering(shared).list("Steps", "c").list("Steps", "d")
            .build()
        XCTAssertEqual(document.numbering.map(\.name), ["Numbering1", "Numbering2", "Steps"])
        let names = document.sections[0].blocks.compactMap { ($0 as? ListBlock)?.numberingName }
        XCTAssertEqual(names, ["Numbering1", "Numbering2", "Steps", "Steps"])
        XCTAssertEqual(document.numbering[0].levels[0].kind, .bullet)
    }

    func testListItemBlocks() {
        let item = ListItem(blocks: [
            Paragraph(TextRun(text: "a")),
            Paragraph(TextRun(text: "b")),
        ])
        XCTAssertEqual(item.blocks.count, 2)
    }
}

final class TableModelTests: XCTestCase {
    func testCellFromText() {
        let cell = TableCell("Hello")
        XCTAssertEqual(cell.blocks.count, 1)
        let paragraph = cell.blocks[0] as? Paragraph
        XCTAssertEqual(paragraph?.inlines.count, 1)
        XCTAssertEqual((paragraph?.inlines[0] as? TextRun)?.text, "Hello")
        XCTAssertEqual(cell.alignment, .left)
        XCTAssertEqual(cell.verticalAlignment, .top)
        XCTAssertEqual(cell.columnSpan, 1)
        XCTAssertEqual(cell.rowSpan, 1)
    }

    func testCellSpans() throws {
        XCTAssertNoThrow(try TableCell(blocks: [], columnSpan: 3, rowSpan: 2))
        XCTAssertThrowsError(try TableCell(blocks: [], columnSpan: 0))
        XCTAssertThrowsError(try TableCell(blocks: [], rowSpan: 0))
    }

    func testCellPadding() throws {
        XCTAssertNoThrow(try TableCell(blocks: [], padding: .zero))
        XCTAssertThrowsError(try TableCell(blocks: [], padding: try Length(points: -1)))
    }

    func testRowDefaults() throws {
        let row = try TableRow(cells: [TableCell("a"), TableCell("b")])
        XCTAssertEqual(row.cells.count, 2)
        XCTAssertFalse(row.isHeader)
        XCTAssertNil(row.height)
        XCTAssertEqual(row.heightRule, .auto)
    }

    func testRowHeight() throws {
        XCTAssertNoThrow(try TableRow(cells: [], height: try Length(points: 10)))
        XCTAssertThrowsError(try TableRow(cells: [], height: try Length(points: 0)))
    }

    func testTableColumnWidths() throws {
        XCTAssertNoThrow(try TableBlock(rows: [], columnWidths: [try Length(points: 100)]))
        XCTAssertThrowsError(
            try TableBlock(rows: [], columnWidths: [try Length(points: 0)])
        )
    }

    func testTableWidthPercent() throws {
        XCTAssertNoThrow(try TableBlock(rows: [], widthPercent: 50))
        XCTAssertThrowsError(try TableBlock(rows: [], widthPercent: 0))
        XCTAssertThrowsError(try TableBlock(rows: [], widthPercent: 600.5))
        XCTAssertNoThrow(try TableBlock(rows: [], widthPercent: 600))
        XCTAssertThrowsError(try TableBlock(rows: [], widthPercent: .nan))
    }
}

final class ImageBlockTests: XCTestCase {
    func testEmptyDataThrows() {
        XCTAssertThrowsError(try ImageBlock([], mediaType: .png))
    }

    func testDefensiveCopy() throws {
        var data: [UInt8] = [1, 2, 3]
        let image = try ImageBlock(data, mediaType: .png)
        data[0] = 99
        XCTAssertEqual(image.data[0], 1)
    }

    func testInvalidDimensionsThrow() {
        XCTAssertThrowsError(
            try ImageBlock([1], mediaType: .png, width: try Length(points: 0))
        )
        XCTAssertThrowsError(
            try ImageBlock([1], mediaType: .png, height: try Length(points: -2))
        )
    }

    func testCropValidation() {
        XCTAssertThrowsError(
            try ImageBlock(
                [1], mediaType: .png, crop: .init(left: 0.6, top: 0, right: 0, bottom: 0)
            )
        )
        XCTAssertThrowsError(
            try ImageBlock(
                [1], mediaType: .png, crop: .init(left: -0.1, top: 0, right: 0, bottom: 0)
            )
        )
        XCTAssertThrowsError(
            try ImageBlock(
                [1], mediaType: .png, crop: .init(left: 0.5, top: 0, right: 0.5, bottom: 0)
            )
        )
        XCTAssertNoThrow(
            try ImageBlock(
                [1], mediaType: .png, crop: .init(left: 0.2, top: 0, right: 0.2, bottom: 0.2)
            )
        )
    }

    func testCropNone() {
        XCTAssertTrue(ImageCrop.none.isEmpty)
        XCTAssertFalse(ImageCrop(left: 0.1, top: 0, right: 0, bottom: 0).isEmpty)
    }

    func testOffsets() {
        XCTAssertThrowsError(
            try ImageBlock([1], mediaType: .png, offsetX: try Length(points: .nan))
        )
        XCTAssertNoThrow(
            try ImageBlock([1], mediaType: .png, offsetX: try Length(points: 4))
        )
    }
}

final class PageModelTests: XCTestCase {
    func testA4() throws {
        // 210 mm = 595.27559... pt, 297 mm = 841.88976... pt
        XCTAssertEqual(PageSize.a4.width.points, 595.2755905511811, accuracy: 1e-6)
        XCTAssertEqual(PageSize.a4.height.points, 841.8897637795275, accuracy: 1e-6)
    }

    func testLetter() throws {
        XCTAssertEqual(PageSize.letter.width.points, 612, accuracy: 1e-9)
        XCTAssertEqual(PageSize.letter.height.points, 792, accuracy: 1e-9)
    }

    func testNonPositiveThrows() {
        XCTAssertThrowsError(
            try PageSize(width: try Length(points: 0), height: try Length(points: 100))
        )
    }

    func testMarginsNormal() throws {
        XCTAssertEqual(PageMargins.normal.top.points, 72)
        XCTAssertEqual(PageMargins.normal.left.points, 72)
    }

    func testNegativeMarginsThrow() {
        XCTAssertThrowsError(
            try PageMargins(
                top: .zero, right: .zero, bottom: .zero, left: Length(points: -1)
            )
        )
    }

    func testUniformMargins() throws {
        let margins = try PageMargins(Length(points: 10))
        XCTAssertEqual(margins.top.points, 10)
        XCTAssertEqual(margins.bottom.points, 10)
    }
}

final class SectionTests: XCTestCase {
    func testDefaults() throws {
        let section = try Section(Paragraph(TextRun(text: "a")))
        XCTAssertEqual(section.pageSize, .a4)
        XCTAssertEqual(section.orientation, .portrait)
        XCTAssertEqual(section.margins, .normal)
        XCTAssertNil(section.header)
        XCTAssertNil(section.pageNumberStart)
        XCTAssertNil(section.textColumns)
    }

    func testPageNumberStartValidation() {
        XCTAssertThrowsError(
            try Section(blocks: [], pageNumberStart: -1)
        )
        XCTAssertNoThrow(try Section(blocks: [], pageNumberStart: 0))
    }

    func testTextColumnsValidation() {
        XCTAssertThrowsError(try Section(blocks: [], textColumns: 0))
        XCTAssertThrowsError(try Section(blocks: [], textColumns: 13))
        XCTAssertNoThrow(try Section(blocks: [], textColumns: 12))
    }

    func testContentAreaPortrait() throws {
        let section = try Section(Paragraph(TextRun(text: "a")))
        XCTAssertEqual(section.contentWidth, 595.2755905511811 - 144, accuracy: 1e-6)
        XCTAssertEqual(section.contentHeight, 841.8897637795275 - 144, accuracy: 1e-6)
    }

    func testContentAreaLandscape() throws {
        let section = try Section(
            blocks: [Paragraph(TextRun(text: "a"))], orientation: .landscape
        )
        // landscape: width = height of portrait
        XCTAssertEqual(section.contentWidth, 841.8897637795275 - 144, accuracy: 1e-6)
        XCTAssertEqual(section.contentHeight, 595.2755905511811 - 144, accuracy: 1e-6)
    }
}

final class DocumentModelTests: XCTestCase {
    func testDefaults() {
        let defaults = DocumentDefaults.default
        XCTAssertEqual(defaults.fontFamily, "Calibri")
        XCTAssertEqual(defaults.fontSize.points, 11)
        XCTAssertEqual(defaults.textColor, .black)
    }

    func testDefaultsValidation() {
        XCTAssertThrowsError(
            try DocumentDefaults(fontFamily: "  ", fontSize: try Length(points: 11))
        )
        XCTAssertThrowsError(
            try DocumentDefaults(fontFamily: "Arial", fontSize: try Length(points: 0))
        )
    }

    func testDocumentRequiresSections() {
        XCTAssertThrowsError(try PortableDocument(DocumentMetadata(), sections: []))
    }

    func testDocument() throws {
        let document = try PortableDocument(
            DocumentMetadata(title: "T"),
            sections: [try Section(Paragraph(TextRun(text: "a")))]
        )
        XCTAssertEqual(document.metadata.title, "T")
        XCTAssertEqual(document.sections.count, 1)
        XCTAssertEqual(document.styles.count, 0)
    }
}
