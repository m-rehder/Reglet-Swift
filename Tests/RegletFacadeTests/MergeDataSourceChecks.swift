import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx

/// Data sources of a mail merge (port of the .NET `MergeDataSourceChecks`, AJ03): CSV, XML, JSON and Excel.
final class MergeDataSourceChecks: XCTestCase {
    private let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    private func package(_ entries: [(String, String)]) throws -> [UInt8] {
        let writer = ZipWriter()
        for (name, content) in entries { try writer.add(name, Array(content.utf8)) }
        return writer.finalize()
    }

    private var workbook: [(String, String)] {
        [("xl/workbook.xml", #"<workbook xmlns:r="\#(relationships)"><sheets><sheet name="Sheet1" r:id="rId1"/></sheets></workbook>"#),
         ("xl/_rels/workbook.xml.rels", #"<Relationships><Relationship Id="rId1" Type="\#(relationships)/worksheet" Target="worksheets/sheet1.xml"/></Relationships>"#)]
    }

    private func expectInvalid(_ message: String, _ body: () throws -> Any) {
        XCTAssertThrowsError(try body(), message) { error in
            guard case .validation = error as? RegletError else { return XCTFail("\(message): \(error)") }
        }
    }

    func testReadsCsv() throws {
        let rows = try MergeDataSource.fromCsv("Name,City\nAda,London\nGrace,New York\n")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0]["Name"], "Ada")
        XCTAssertEqual(rows[1]["City"], "New York")
        XCTAssertNil(rows[0]["Missing"] as Any?, "an unknown name is not in the row")

        let quoted = try MergeDataSource.fromCsv("Name,Note\r\n\"Ada, Countess\",\"line 1\nline 2\"\r\n")
        XCTAssertEqual(quoted.count, 1, "a quoted field with a line break is one row")
        XCTAssertEqual(quoted[0]["Name"], "Ada, Countess")
        XCTAssertEqual(quoted[0]["Note"], "line 1\nline 2")

        let escaped = try MergeDataSource.fromCsv("A,B\n\"a\"\",b\",\"x\"\"\"\n")
        XCTAssertEqual(escaped[0]["A"], "a\",b", "an escaped quote does not end the quoted field")
        XCTAssertEqual(escaped[0]["B"], "x\"", "an escaped quote before the closing quote is one quote")

        let short = try MergeDataSource.fromCsv("A;B\n1\n", separator: ";")
        XCTAssertEqual(short[0]["A"], "1")
        XCTAssertEqual(short[0]["B"], .some(nil), "a missing field is nil, but the name is there")
        expectInvalid("a row with more fields than the header") { try MergeDataSource.fromCsv("A,B\n1,2,3\n") }
    }

    func testReadsXml() throws {
        let rows = try MergeDataSource.fromXml(
            #"<customers><customer id="1"><name>Ada</name><city>London</city></customer>"#
            + #"<customer id="2"><name>Grace</name><city>New York</city></customer></customers>"#)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0]["name"], "Ada", "a child element is a field")
        XCTAssertEqual(rows[1]["id"], "2", "an attribute is a field")
        let nested = try MergeDataSource.fromXml("<r><group><item a=\"x\"/></group><item a=\"y\"/></r>", rowElement: "item")
        XCTAssertEqual(nested.map { $0["a"] }, ["x", "y"], "a row name finds the elements at any depth")
        let named = try MergeDataSource.fromXml(#"<data xmlns="urn:x"><group><row><Name>Ann</Name></row></group></data>"#, rowElement: "row")
        XCTAssertTrue(named.count == 1 && named[0]["Name"] == "Ann", "a named row element in a default namespace is found")
        expectInvalid("a DTD is refused") { try MergeDataSource.fromXml("<!DOCTYPE r [<!ENTITY e \"x\">]><r><row>&e;</row></r>") }
    }

    func testReadsJson() throws {
        let rows = try MergeDataSource.fromJson(#"[{"Name":"Ada","Age":36,"Active":true,"Note":null,"Tags":["a","b"]}]"#)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0]["Name"], "Ada")
        XCTAssertEqual(rows[0]["Age"], "36", "a number is written as text")
        XCTAssertEqual(rows[0]["Active"], "true", "a boolean is written as text")
        XCTAssertEqual(rows[0]["Note"], .some(nil), "a null value stays nil")
        XCTAssertEqual(rows[0]["Tags"], #"["a","b"]"#, "a nested array is kept as text")
        XCTAssertEqual(try MergeDataSource.fromJson(" [{\"a\":-1.5e3}]\n")[0]["a"], "-1.5e3", "a valid number is kept as written")
        XCTAssertEqual(try MergeDataSource.fromJson(#"[{"a":"ä\n😀"}]"#)[0]["a"], "ä\n😀", "escapes and surrogate pairs")
        XCTAssertEqual(try MergeDataSource.fromJson("[]").count, 0)
        for invalid in ["[{}] x", "[{\"a\":-Infinity}]", "[{\"a\":007}]", "[{\"a\":1.}]", "[{\"a\":\"\\u 41 \"}]", "[{\"a\":1}\u{00A0}]",
                        "[{\"a\": tru}]", "[1,2]", "{}", "[{\"a\":\"open"] {
            expectInvalid("'\(invalid)' is refused") { try MergeDataSource.fromJson(invalid) }
        }
    }

    func testReadsExcel() throws {
        let bytes = try package(workbook + [
            ("xl/sharedStrings.xml", "<sst><si><t>Name</t></si><si><t>City</t></si><si><t>Ada</t></si><si><t>London</t></si></sst>"),
            ("xl/worksheets/sheet1.xml", "<worksheet><sheetData>"
                + #"<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>"#
                + #"<row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2" t="s"><v>3</v></c></row>"#
                + "</sheetData></worksheet>"),
        ])
        let rows = try MergeDataSource.fromExcel(bytes)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0]["Name"], "Ada", "the shared string is read")
        XCTAssertEqual(rows[0]["City"], "London", "the second column is read")

        // A huge column reference would otherwise allocate hundreds of millions of empty cells.
        let huge = try package(workbook + [("xl/worksheets/sheet1.xml",
            #"<worksheet><sheetData><row><c r="ZZZZZZ1" t="inlineStr"><is><t>x</t></is></c></row></sheetData></worksheet>"#)])
        expectInvalid("a reference outside the sheet") { try MergeDataSource.fromExcel(huge) }
        expectInvalid("no xlsx package") { try MergeDataSource.fromExcel([1, 2, 3]) }
    }

    func testReadsFirstExcelSheetInWorkbookOrder() throws {
        let bytes = try package([
            ("xl/workbook.xml", #"<workbook xmlns:r="\#(relationships)"><sheets><sheet name="First" r:id="rId2"/><sheet name="Second" r:id="rId1"/></sheets></workbook>"#),
            ("xl/_rels/workbook.xml.rels", #"<Relationships><Relationship Id="rId2" Type="\#(relationships)/worksheet" Target="worksheets/sheet2.xml"/></Relationships>"#),
            ("xl/worksheets/sheet1.xml", #"<worksheet><row><c t="inlineStr"><is><t>Wrong</t></is></c></row></worksheet>"#),
            ("xl/worksheets/sheet2.xml", #"<worksheet><row><c t="inlineStr"><is><t>Name</t></is></c></row><row><c t="inlineStr"><is><t>Ada</t></is></c></row></worksheet>"#),
        ])
        let rows = try MergeDataSource.fromExcel(bytes)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["Name"], "Ada", "workbook order selects the first sheet")
    }

    func testReadsExcelNamedRange() throws {
        let bytes = try package([
            ("xl/workbook.xml", #"<workbook xmlns:r="\#(relationships)"><sheets>"#
                + #"<sheet name="Other" r:id="rId1"/><sheet name="Sales '26" r:id="rId2"/></sheets><definedNames>"#
                + #"<definedName name="Customers">'Sales ''26'!$B$3:$D$5</definedName>"#
                + #"<definedName name="Bad">[external.xlsx]Sheet1!$A$1:$A$2</definedName></definedNames></workbook>"#),
            ("xl/_rels/workbook.xml.rels", "<Relationships>"
                + #"<Relationship Id="rId2" Type="\#(relationships)/worksheet" Target="worksheets/sales.xml"/></Relationships>"#),
            ("xl/worksheets/sales.xml", "<worksheet><sheetData>"
                + #"<row r="2"><c r="B2" t="inlineStr"><is><t>outside</t></is></c></row>"#
                + #"<row r="3"><c r="B3" t="inlineStr"><is><t>Name</t></is></c><c r="D3" t="inlineStr"><is><t>City</t></is></c></row>"#
                + #"<row r="4"><c r="B4" t="inlineStr"><is><t>Ada</t></is></c><c r="D4" t="inlineStr"><is><t>London</t></is></c></row>"#
                + #"<row r="5"><c r="B5" t="inlineStr"><is><t>Grace</t></is></c></row>"#
                + #"<row r="6"><c r="B6" t="inlineStr"><is><t>outside</t></is></c></row>"#
                + "</sheetData></worksheet>"),
        ])
        let rows = try MergeDataSource.fromExcel(bytes, namedRange: "customers")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0]["Name"], "Ada")
        XCTAssertEqual(rows[0]["City"], "London")
        XCTAssertEqual(rows[1]["Name"], "Grace")
        XCTAssertEqual(rows[1]["City"], .some(nil), "a sparse cell is nil")

        // The rows fill a repeated region of a template.
        let source = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Paragraph(TextRun(text: "{{Repeat:Customers}}")), Paragraph(TextRun(text: "{{Name}} - {{City}}")), Paragraph(TextRun(text: "{{EndRepeat}}")),
        ])])
        var templateBytes: [UInt8] = []
        _ = try DocxDocumentWriter.write(source, to: &templateBytes)
        var options = DocxWriteOptions()
        options.template = try DocumentTemplate.fromBytes(templateBytes).repeatRegion("Customers", rows)
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [])]), to: &output, options: options)
        let text = try DocxDocumentReader.read(output).document.sections.flatMap(\.blocks).compactMap { $0 as? Paragraph }
            .flatMap(\.inlines).compactMap { ($0 as? TextRun)?.text }.joined(separator: " ")
        XCTAssertTrue(text.contains("Ada") && text.contains("London") && text.contains("Grace"), "named range rows fill the repeated region: \(text)")

        expectInvalid("a missing name") { try MergeDataSource.fromExcel(bytes, namedRange: "missing") }
        expectInvalid("an external range") { try MergeDataSource.fromExcel(bytes, namedRange: "Bad") }
        XCTAssertThrowsError(try MergeDataSource.fromExcel(bytes, namedRange: " "), "a blank name")
    }

    func testWideExcelRowsStayCheap() throws {
        // Each row was padded up to its highest column: one cell in XFD made every row 16,384 cells wide.
        var sheet = #"<worksheet><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>Name</t></is></c></row>"#
        for row in 2...30_000 {
            sheet += #"<row r="\#(row)"><c r="A\#(row)" t="inlineStr"><is><t>x</t></is></c><c r="XFD\#(row)"/></row>"#
        }
        let bytes = try package([
            ("xl/workbook.xml", #"<workbook xmlns:r="\#(relationships)"><sheets><sheet name="Sheet1" r:id="rId1"/></sheets>"#
                + #"<definedNames><definedName name="All">Sheet1!$A$1:$XFD$30000</definedName></definedNames></workbook>"#),
            workbook[1],
            ("xl/worksheets/sheet1.xml", sheet + "</sheetData></worksheet>"),
        ])
        let start = Date()
        let rows = try MergeDataSource.fromExcel(bytes)
        let named = try MergeDataSource.fromExcel(bytes, namedRange: "All")
        XCTAssertEqual(rows.count, 29_999)
        XCTAssertEqual(named.count, 29_999)
        XCTAssertEqual(rows[0]["Name"], "x")
        XCTAssertEqual(named.last?["Name"], "x")
        // The .NET bound is 2 s; a debug build of the Swift XML parser needs more for 60,000 rows.
        XCTAssertLessThan(Date().timeIntervalSince(start), 20, "wide rows cost the fields, not the sheet width")
    }

    func testReadsFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("merge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let csv = directory.appendingPathComponent("data.csv")
        try Data([0xEF, 0xBB, 0xBF] + Array("Name\nAda\n".utf8)).write(to: csv)
        XCTAssertEqual(try MergeDataSource.fromCsvFile(csv.path)[0]["Name"], "Ada", "a UTF-8 byte order mark is not part of the first name")
        let json = directory.appendingPathComponent("data.json")
        try "[{\"Name\":\"Grace\"}]".data(using: .utf16)!.write(to: json)
        XCTAssertEqual(try MergeDataSource.fromJsonFile(json.path)[0]["Name"], "Grace", "UTF-16 with a byte order mark")
        XCTAssertThrowsError(try MergeDataSource.fromCsvFile(directory.appendingPathComponent("missing.csv").path))
    }
}
