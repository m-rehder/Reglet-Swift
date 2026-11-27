import Foundation
import XCTest
@testable import RegletCore

final class FieldInlineTests: XCTestCase {
    func testFieldDefaults() {
        let pageNumber: Inline = PageNumberField()
        let pageCount: Inline = PageCountField()
        _ = pageNumber
        _ = pageCount
        XCTAssertNil(DateField().value)
    }

    func testDateFieldValue() {
        let date = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(DateField(value: date).value, date)
    }

    func testDocPropertyFieldValidation() throws {
        let field = try DocPropertyField(name: "Title")
        XCTAssertEqual(field.name, "Title")
        XCTAssertThrowsError(try DocPropertyField(name: "  "))
        XCTAssertThrowsError(try DocPropertyField(name: ""))
    }

    func testDocVariableFieldValidation() throws {
        XCTAssertEqual(try DocVariableField(name: "V1").name, "V1")
        XCTAssertThrowsError(try DocVariableField(name: " "))
    }

    func testPageRefFieldValidation() throws {
        XCTAssertEqual(try PageRefField(bookmarkName: "Target").bookmarkName, "Target")
        XCTAssertThrowsError(try PageRefField(bookmarkName: " "))
    }
}

final class HyperlinkTests: XCTestCase {
    func testPlainText() throws {
        let link = try Hyperlink(target: "https://example.org", text: "Example")
        XCTAssertEqual(link.target, "https://example.org")
        XCTAssertEqual(link.inlines.count, 1)
        XCTAssertEqual((link.inlines[0] as? TextRun)?.text, "Example")
    }

    func testInlines() throws {
        let link = try Hyperlink(
            target: "mailto:a@b.c", inlines: [TextRun(text: "mail "), TextRun(text: "me")])
        XCTAssertEqual(link.inlines.count, 2)
    }

    func testEmptyTargetThrows() {
        XCTAssertThrowsError(try Hyperlink(target: "", text: "x"))
        XCTAssertThrowsError(try Hyperlink(target: "   ", inlines: []))
    }

    /// Like .NET 7e7d2cd: no writer may emit a script link set through the API.
    func testScriptTargetThrows() throws {
        let scripts = ["javascript:alert(1)", "JaVaScRiPt:alert(1)", "java\tscript:alert(1)", " javascript:x",
                       "vbscript:x", "data:text/html,x", "javascript:\u{301}alert(1)"]
        for script in scripts {
            XCTAssertThrowsError(try Hyperlink(target: script, text: "x"), script)
        }
        for allowed in ["https://example.com", "tel:+49", "file:///C:/x", "#Anchor", "docs/data:x"] {
            XCTAssertNoThrow(try Hyperlink(target: allowed, text: "x"), allowed)
        }
    }
}

final class BookmarkTests: XCTestCase {
    func testValid() throws {
        XCTAssertEqual(try Bookmark(name: "Chapter1").name, "Chapter1")
    }

    func testEmptyThrows() {
        XCTAssertThrowsError(try Bookmark(name: ""))
        XCTAssertThrowsError(try Bookmark(name: " "))
    }
}

final class FootnoteTests: XCTestCase {
    func testSingleBlock() {
        let note = Footnote(Paragraph(TextRun(text: "note")))
        XCTAssertEqual(note.kind, .footnote)
        XCTAssertEqual(note.blocks.count, 1)
    }

    func testEndnote() {
        let note = Footnote(blocks: [Paragraph(TextRun(text: "end"))], kind: .endnote)
        XCTAssertEqual(note.kind, .endnote)
    }
}

final class BlockExtensionTests: XCTestCase {
    func testColumnBreakIsBlock() {
        let block: Block = ColumnBreak()
        _ = block
    }

    func testTableOfContentsDefaults() throws {
        let toc = try TableOfContents()
        XCTAssertNil(toc.title)
        XCTAssertEqual(toc.maxLevel, 3)
    }

    func testTableOfContentsLevelValidation() {
        XCTAssertThrowsError(try TableOfContents(maxLevel: 0))
        XCTAssertThrowsError(try TableOfContents(maxLevel: 7))
        XCTAssertNoThrow(try TableOfContents(maxLevel: 1))
        XCTAssertNoThrow(try TableOfContents(maxLevel: 6))
    }
}

final class WatermarkTests: XCTestCase {
    func testDefaults() throws {
        let watermark = try Watermark("DRAFT")
        XCTAssertEqual(watermark.text, "DRAFT")
        XCTAssertEqual(watermark.opacity, 0.1)
        XCTAssertEqual(watermark.rotation, 45)
        XCTAssertEqual(watermark.fontSize.points, 48)
    }

    func testValidation() {
        XCTAssertThrowsError(try Watermark(" "))
        XCTAssertThrowsError(try Watermark("x", opacity: 1.5))
        XCTAssertThrowsError(try Watermark("x", opacity: -0.1))
        XCTAssertThrowsError(try Watermark("x", rotation: 400))
        XCTAssertThrowsError(try Watermark("x", fontSize: try Length(points: 0)))
    }
}

final class PageFrameTests: XCTestCase {
    func testDefaults() throws {
        let frame = try PageFrame()
        XCTAssertEqual(frame.width.points, 1)
        XCTAssertEqual(frame.inset.points, 18)
        XCTAssertEqual(frame.color, .black)
    }

    func testValidation() {
        XCTAssertThrowsError(try PageFrame(width: try Length(points: 0)))
        XCTAssertThrowsError(try PageFrame(inset: try Length(points: -1)))
    }
}

final class PageTemplateTests: XCTestCase {
    func testEmpty() {
        let template = PageTemplate()
        XCTAssertNil(template.header)
        XCTAssertNil(template.footer)
        XCTAssertNil(template.watermark)
        XCTAssertNil(template.pageFrame)
    }

    func testWithElements() throws {
        let template = PageTemplate(
            header: HeaderFooter(Paragraph(TextRun(text: "H"))),
            watermark: try Watermark("W"))
        XCTAssertNotNil(template.header)
        XCTAssertEqual(template.watermark?.text, "W")
    }
}

final class TableStyleTests: XCTestCase {
    func testValidation() throws {
        let style = try TableStyle(name: "Grid", cellPadding: Length.zero)
        XCTAssertEqual(style.name, "Grid")
        XCTAssertThrowsError(try TableStyle(name: " "))
        XCTAssertThrowsError(try TableStyle(name: "x", cellPadding: try Length(points: -1)))
    }

    func testTableCarriesStyle() throws {
        let style = try TableStyle(name: "Zebra", bandBackground: .white)
        let table = try TableBlock(rows: [], style: style)
        XCTAssertEqual(table.style?.name, "Zebra")
    }

    func testBandedRows() throws {
        let header = try TableRow(cells: [TableCell("h")], isHeader: true)
        let data = try TableRow(cells: [TableCell("d")])
        let table = try TableBlock(rows: [header, data, data, data])
        XCTAssertFalse(TableConditionalStyle.isBanded(table, rowIndex: 0)) // header
        XCTAssertTrue(TableConditionalStyle.isBanded(table, rowIndex: 1)) // 0th data row
        XCTAssertFalse(TableConditionalStyle.isBanded(table, rowIndex: 2))
        XCTAssertTrue(TableConditionalStyle.isBanded(table, rowIndex: 3))
    }

    func testConditionalAreaPriorityAndCornerValidation() throws {
        let header = TableStyleArea(bold: true)
        let band = TableStyleArea(italic: true)
        let last = TableStyleArea(textColor: .black)
        let first = TableStyleArea(bold: false)
        let style = try TableStyle(name: "Areas", headerRow: header, bandRow: band,
                                   firstColumn: first, lastRow: last)
        let rows = try [TableRow(cells: [TableCell("H")], isHeader: true),
                        TableRow(cells: [TableCell("A")]), TableRow(cells: [TableCell("B")])]
        let table = try TableBlock(rows: rows, style: style)
        XCTAssertEqual(TableConditionalStyle.areaOf(table, style: style, row: rows[0], rowIndex: 0,
                                                    columnIndex: 0, columnCount: 1), header)
        XCTAssertEqual(TableConditionalStyle.areaOf(table, style: style, row: rows[1], rowIndex: 1,
                                                    columnIndex: 0, columnCount: 1), band)
        XCTAssertEqual(TableConditionalStyle.areaOf(table, style: style, row: rows[2], rowIndex: 2,
                                                    columnIndex: 0, columnCount: 1), last)
        XCTAssertThrowsError(try TableBlock(rows: rows, cornerRadius: Length(points: -1)))
    }
}

final class DocumentStatisticsTests: XCTestCase {
    func testCounts() throws {
        let document = try PortableDocumentBuilder()
            .heading("Title", level: 1)
            .paragraph("Hello world again")
            .bulletList("a", "b")
            .table { t in t.header("h").row("v") }
            .build()
        let stats = document.statistics()
        XCTAssertEqual(stats.sections, 1)
        XCTAssertEqual(stats.headings, 1)
        XCTAssertEqual(stats.paragraphs, 5) // normal + 2 list items + 2 table cells
        XCTAssertEqual(stats.lists, 1)
        XCTAssertEqual(stats.listItems, 2)
        XCTAssertEqual(stats.tables, 1)
        XCTAssertEqual(stats.tableRows, 2)
        XCTAssertEqual(stats.tableCells, 2)
        XCTAssertEqual(stats.words, 8) // "Title" + 3 + 2 + 2
        XCTAssertGreaterThan(stats.characters, 0)
    }

    func testEmptyDocument() throws {
        let document = try PortableDocumentBuilder().build()
        let stats = document.statistics()
        XCTAssertEqual(stats.sections, 1)
        XCTAssertEqual(stats.blocks, 0)
        XCTAssertEqual(stats.words, 0)
        XCTAssertEqual(stats.characters, 0)
    }
}

final class TemplateTests: XCTestCase {
    func testFromBytesValidation() throws {
        XCTAssertThrowsError(try DocumentTemplate.fromBytes([]))
        let template = try DocumentTemplate.fromBytes([1, 2, 3])
        XCTAssertEqual(template.data, [1, 2, 3])
        XCTAssertNil(template.bodyPlaceholder)
        XCTAssertTrue(template.placeholders.isEmpty)
    }

    func testMarkerAndValidation() throws {
        XCTAssertEqual(try DocumentTemplate.marker("Title"), "{{Title}}")
        XCTAssertThrowsError(try DocumentTemplate.marker(""))
        XCTAssertThrowsError(try DocumentTemplate.marker("a{b"))
    }

    func testBind() throws {
        let template = try DocumentTemplate.fromBytes([1])
            .bindText("Title", "Hello")
            .bind("Body", blocks: [Paragraph(TextRun(text: "x"))])
            .body("Body")
        XCTAssertEqual(template.bodyPlaceholder, "Body")
        XCTAssertEqual(template.placeholders.count, 2)
        XCTAssertEqual(template.placeholders["Title"]?.kind, .inline)
        XCTAssertEqual(template.placeholders["Body"]?.kind, .block)
    }

    func testConditionsAndRepeats() throws {
        let template = try DocumentTemplate.fromBytes([1])
            .condition("Show", true)
            .repeatRows("Rows", [["A": "1"], ["A": "2"]])
        XCTAssertEqual(template.conditions["Show"], true)
        XCTAssertEqual(template.repeats["Rows"]?.count, 2)
    }

    func testBindValuesSkipsNil() throws {
        let template = try DocumentTemplate.fromBytes([1])
            .bind(["A": "1", "B": nil])
        XCTAssertEqual(template.placeholders["A"]?.kind, .inline)
        XCTAssertNil(template.placeholders["B"])
    }
}

final class TemplatePlaceholderTests: XCTestCase {
    func testFind() {
        let matches = TemplatePlaceholders.find("Hello {{Name}} and {{Other}}!")
        XCTAssertEqual(matches.count, 2)
        XCTAssertEqual(matches[0].name, "Name")
        XCTAssertEqual(matches[1].name, "Other")
    }

    func testFindSkipsInvalid() {
        XCTAssertTrue(TemplatePlaceholders.find("a {{}} b").isEmpty)
        XCTAssertTrue(TemplatePlaceholders.find("a {{unclosed").isEmpty)
    }

    func testJoinSplitPlaceholders() {
        var values = ["Hello {{Na", "me}} world"]
        XCTAssertTrue(TemplatePlaceholders.joinSplitPlaceholders(&values))
        XCTAssertEqual(values[0], "Hello {{Name}}")
        XCTAssertEqual(values[1], " world")
    }

    func testJoinLeavesSingleNodeUntouched() {
        var values = ["x {{A}} y"]
        XCTAssertFalse(TemplatePlaceholders.joinSplitPlaceholders(&values))
        XCTAssertEqual(values, ["x {{A}} y"])
    }

    func testResolveConditions() {
        let kept = TemplatePlaceholders.resolve(
            "{{If Show}}A{{EndIf}}", conditions: ["Show": true])
        XCTAssertTrue(kept.deletions.allSatisfy { _ in true })
        XCTAssertEqual(kept.deletions.count, 2) // both markers only

        let removed = TemplatePlaceholders.resolve(
            "{{If Show}}A{{EndIf}}", conditions: ["Show": false])
        XCTAssertEqual(removed.deletions.count, 1) // whole region
    }

    func testResolveConditionalPlaceholder() {
        let result = TemplatePlaceholders.resolve(
            "{{If Show}}{{Title}}{{EndIf}}", conditions: ["Show": false])
        XCTAssertTrue(result.placeholders.isEmpty)
    }
}

final class PreservationHookTests: XCTestCase {
    func testIsPristine() throws {
        let document = try PortableDocumentBuilder().paragraph("x").build()
        XCTAssertFalse(SourcePreservation.isPristine(document))
        SourcePreservation.markPristine(document)
        XCTAssertTrue(SourcePreservation.isPristine(document))
        XCTAssertFalse(SourcePreservation.isPristine(nil))
    }
}

final class PackagePathTests: XCTestCase {
    func testValidPaths() throws {
        XCTAssertEqual(try PackagePath.validate("word/document.xml"), "word/document.xml")
        XCTAssertEqual(try PackagePath.validate("[Content_Types].xml"), "[Content_Types].xml")
        XCTAssertEqual(try PackagePath.validate("_rels/.rels"), "_rels/.rels")
    }

    func testRejectsUnsafePaths() {
        XCTAssertThrowsError(try PackagePath.validate("/etc/passwd"))
        XCTAssertThrowsError(try PackagePath.validate("../secret.xml"))
        XCTAssertThrowsError(try PackagePath.validate("word/../../x.xml"))
        XCTAssertThrowsError(try PackagePath.validate("C:/x"))
        XCTAssertThrowsError(try PackagePath.validate("a\\..\\..\\b"))
        XCTAssertThrowsError(try PackagePath.validate(""))
    }
}

final class ScanTests: XCTestCase {
    func testHeadingScan() throws {
        let document = try PortableDocumentBuilder()
            .heading("One", level: 1)
            .heading("Two", level: 2)
            .heading("Deep", level: 5)
            .build()
        let headings = HeadingScan.collect(document, maxLevel: 2)
        XCTAssertEqual(headings.count, 2)
        XCTAssertEqual(headings[0].text, "One")
        XCTAssertEqual(headings[1].level, 2)
    }

    func testNoteScan() throws {
        let document = try PortableDocumentBuilder()
            .paragraph { p in
                p.text("a ").inline(Footnote(Paragraph(TextRun(text: "n"))))
            }
            .build()
        XCTAssertEqual(NoteScan.collect(document).count, 1)
    }

    func testTableScanStyles() throws {
        let style = try TableStyle(name: "Grid")
        let document = try PortableDocumentBuilder()
            .table(try TableBlock(rows: [], style: style))
            .table(try TableBlock(rows: [], style: style))
            .build()
        XCTAssertEqual(TableScan.collectStyles(document).count, 1)
        XCTAssertEqual(TableScan.enumerate(document).count, 2)
    }

    func testTableOfContentsScan() throws {
        let without = try PortableDocumentBuilder().paragraph("x").build()
        XCTAssertFalse(TableOfContentsScan.contains(without))
        let toc = try TableOfContents()
        let with = try PortableDocumentBuilder().paragraph("x").build()
        let section = try Section(blocks: [toc])
        let document = try PortableDocument(DocumentMetadata(), section)
        XCTAssertTrue(TableOfContentsScan.contains(document))
        _ = with
    }
}
