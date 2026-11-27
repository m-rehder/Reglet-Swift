import XCTest
@testable import RegletCore

final class PortableDocumentBuilderTests: XCTestCase {
    func testFullFluentDocument() throws {
        let document = try PortableDocumentBuilder()
            .metadata(title: "Doc", author: "Me", language: "de-DE")
            .page(size: .letter, margins: try PageMargins(Length(inches: 0.5)))
            .heading("Title", level: 1)
            .paragraph("First paragraph.")
            .paragraph { p in
                p.text("Plain ").bold("bold").italic(" italic").underline(" underlined")
                    .alignment(.center)
            }
            .bulletList("a", "b", "c")
            .numberedList("one", "two")
            .table { t in
                t.header("h1", "h2").row("v1", "v2")
            }
            .pageBreak()
            .build()

        XCTAssertEqual(document.metadata.title, "Doc")
        XCTAssertEqual(document.sections.count, 1)
        let blocks = document.sections[0].blocks
        // heading, para, para, list, list, table, pagebreak
        XCTAssertEqual(blocks.count, 7)
        XCTAssertTrue(blocks[0] is Heading)
        XCTAssertTrue(blocks[1] is Paragraph)
        XCTAssertTrue(blocks[3] is ListBlock)
        XCTAssertTrue(blocks[4] is ListBlock)
        XCTAssertTrue(blocks[5] is TableBlock)
        XCTAssertTrue(blocks[6] is PageBreak)
    }

    func testPageMarginsLandscape() throws {
        let document = try PortableDocumentBuilder()
            .page(size: .a4, orientation: .landscape)
            .build()
        let section = document.sections[0]
        XCTAssertEqual(section.orientation, .landscape)
        XCTAssertEqual(section.contentWidth, 841.8897637795275 - 144, accuracy: 1e-6)
    }

    func testHeadingLevelValidation() {
        XCTAssertThrowsError(try PortableDocumentBuilder().heading("x", level: 0))
        XCTAssertThrowsError(try PortableDocumentBuilder().heading("x", level: 7))
    }

    func testPageWithNoContentAreaThrows() throws {
        let smallPage = try PageSize(width: Length(points: 100), height: Length(points: 100))
        XCTAssertThrowsError(try PortableDocumentBuilder().page(size: smallPage))
    }

    func testParagraphBuilderValidation() {
        XCTAssertThrowsError(
            try PortableDocumentBuilder().paragraph { p in
                try p.spaceAfter(Length(points: -1))
            }
        )
    }

    func testTableBuilder() throws {
        let document = try PortableDocumentBuilder()
            .table { t in
                t.header("A", "B")
                t.row("1", "2")
                t.columnWidths([try Length(points: 100)])
            }
            .build()
        let table = document.sections[0].blocks[0] as? TableBlock
        XCTAssertEqual(table?.rows.count, 2)
        XCTAssertTrue(table?.rows[0].isHeader ?? false)
        XCTAssertEqual(table?.columnWidths?.count, 1)
    }

    func testLists() throws {
        let document = try PortableDocumentBuilder()
            .bulletList("x")
            .numberedList("y", "z")
            .build()
        let first = document.sections[0].blocks[0] as? ListBlock
        XCTAssertEqual(document.numbering.first { $0.name == first?.numberingName }?.levels[0].kind, .bullet)
        let second = document.sections[0].blocks[1] as? ListBlock
        XCTAssertEqual(document.numbering.first { $0.name == second?.numberingName }?.levels[0].kind, .number)
        XCTAssertEqual(second?.items.count, 2)
    }
}

final class ParagraphSpacingTests: XCTestCase {
    func testNormalParagraphGetsDefaultSpacing() {
        let spacing = ParagraphSpacing()
        let paragraph = Paragraph(TextRun(text: "a"))
        XCTAssertEqual(spacing.spaceAfter(paragraph), 6)
        XCTAssertFalse(spacing.isCompact(paragraph))
    }

    func testExplicitSpaceAfterWins() throws {
        let spacing = ParagraphSpacing()
        let paragraph = Paragraph(
            TextRun(text: "a"), style: try ParagraphStyle(spaceAfter: Length(points: 12))
        )
        XCTAssertEqual(spacing.spaceAfter(paragraph), 12)
    }

    func testListParagraphsAreCompact() {
        let spacing = ParagraphSpacing()
        let first = Paragraph(TextRun(text: "a"))
        let last = Paragraph(TextRun(text: "b"))
        let list = try! ListBlock(numberingName: "Numbers", items: [ListItem(first), ListItem(last)]
        )
        withExtendedLifetime(spacing.enterList(list)) {
            XCTAssertEqual(spacing.spaceAfter(first), 0)
            XCTAssertEqual(spacing.spaceAfter(last), 6) // last paragraph of the list
        }
        // after leaving the list: both normal again
        XCTAssertEqual(spacing.spaceAfter(first), 6)
        XCTAssertEqual(spacing.spaceAfter(last), 6)
    }

    func testNestedLists() {
        let spacing = ParagraphSpacing()
        let outerFirst = Paragraph(TextRun(text: "a"))
        let nestedLast = Paragraph(TextRun(text: "n"))
        let outerLast = Paragraph(TextRun(text: "b"))
        let nested = try! ListBlock(numberingName: "Bullets", items: [ListItem(nestedLast)])
        let outer = try! ListBlock(numberingName: "Numbers", items: [ListItem(outerFirst), ListItem(nested), ListItem(outerLast)]
        )
        withExtendedLifetime(spacing.enterList(outer)) {
            XCTAssertEqual(spacing.spaceAfter(outerFirst), 0)
            XCTAssertEqual(spacing.spaceAfter(nestedLast), 0)
            XCTAssertEqual(spacing.spaceAfter(outerLast), 6)
        }
    }

    func testCompactScope() {
        let spacing = ParagraphSpacing()
        let paragraph = Paragraph(TextRun(text: "a"))
        withExtendedLifetime(spacing.enterCompact()) {
            XCTAssertEqual(spacing.spaceAfter(paragraph), 0)
        }
        XCTAssertEqual(spacing.spaceAfter(paragraph), 6)
    }

    func testListEndingWithTableHasNoLastParagraph() {
        let spacing = ParagraphSpacing()
        let paragraph = Paragraph(TextRun(text: "a"))
        let list = try! ListBlock(numberingName: "Numbers", items: [
                ListItem(paragraph),
                ListItem(try! TableBlock(rows: [])),
            ]
        )
        withExtendedLifetime(spacing.enterList(list)) {
            // The list ends with a table: no paragraph may receive the default spacing.
            XCTAssertEqual(spacing.spaceAfter(paragraph), 0)
        }
    }
}
