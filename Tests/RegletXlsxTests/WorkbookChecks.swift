import Foundation
import XCTest
@testable import RegletCore
@testable import RegletXlsx

/// ADR-0043: workbooks (port of the .NET `WorkbookChecks`). Sheet names, the XLSX writer (cells, formulas,
/// styles, geometry, images, page setup), the reader's round trip, determinism and Excel's number formats
/// as text.
final class WorkbookChecks: XCTestCase {
    private let png = Array(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP4z8DwHwQZGBgAJPIF+08CpZgAAAAASUVORK5CYII=")!)
    private let us = Locale(identifier: "en_US")
    private let de = Locale(identifier: "de_DE")

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private func entry(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(package).read(name), name), as: UTF8.self)
    }

    func testChecksSheetNames() throws {
        let workbook = Workbook()
        for name in ["", String(repeating: "x", count: 32), "a[b", "a]b", "a:b", "a*b", "a?b", "a/b", "a\\b", "'quoted", "quoted'"] {
            XCTAssertFalse(Workbook.isValidSheetName(name), "'\(name)' is rejected")
            XCTAssertThrowsError(try workbook.addWorksheet(name), "addWorksheet rejects '\(name)'")
        }
        XCTAssertTrue(Workbook.isValidSheetName(String(repeating: "x", count: 31)) && Workbook.isValidSheetName("Room 1.02 (East)"))
        try workbook.addWorksheet("Costs")
        XCTAssertThrowsError(try workbook.addWorksheet("COSTS"), "a name used ignoring case is rejected")
        XCTAssertEqual(workbook["costs"]?.name, "Costs", "the subscript ignores case")
    }

    private func sample() throws -> Workbook {
        let workbook = Workbook()
        let sheet = try workbook.addWorksheet("Calc 'A' 1")
        try sheet.cell("A1").setValue(.text("Item"))
        try sheet.cell("B1").setValue(.text(" padded "))
        try sheet.cell(row: 2, column: 1).setValue(.number(2))
        try sheet.cell(row: 2, column: 2).setValue(.number(12.5))
        try sheet.cell("C2").formula = "=PRODUCT(A2,B2)"
        try sheet.cell("C3").formula = "SUM(C2:C2)"
        try sheet.cell("A4").setValue(.date(date(2026, 11, 24)))
        try sheet.cell("B4").setValue(.boolean(true))
        try sheet.cell("A5").setValue(.richText(try RichText([RichTextRun("Terms: ", font: CellFont(bold: true)), RichTextRun("apply")])))
        try sheet.cell("A6").setValue(.number(19))
        try sheet.cell("A6").style = CellStyle(numberFormat: #"#,##0.00\ [$%-1]_);"#)
        try sheet.cell("B6").setValue(.text("text"))
        try sheet.cell("B6").style = CellStyle(numberFormat: "@")
        try sheet.setStyle("A1:B1") { style in
            style.font = CellFont(name: "Arial", size: 12, bold: true, color: try! Color(hex: "FF0000"))
            style.fill = try! Color(hex: "D9D9D9")
            style.horizontalAlignment = .center
            style.verticalAlignment = .top
            style.wrapText = true
            style.indent = 2
        }
        try sheet.setOutsideBorder("A1:B2", CellBorderLine(.thick, color: try Color(hex: "0000FF")))
        try sheet.cell("C3").style.border = CellBorders(top: CellBorderLine(.medium))
        try sheet.merge("A8:C8")
        sheet.columnWidths[1] = 40
        sheet.rowHeights[8] = 40
        sheet.rowHeights[20] = 12
        sheet.images.append(try WorksheetImage(png, at: try CellAddress(row: 10, column: 2), widthPixels: 80, heightPixels: 40, alternativeText: "Logo"))
        sheet.pageSetup = SheetPageSetup(
            orientation: .landscape, paperSize: .letter, fitToPagesWide: 1, fitToPagesTall: 0,
            margins: try PageMargins(top: Length(inches: 0.5), right: Length(inches: 0.5), bottom: Length(inches: 0.5), left: Length(inches: 0.5)), printArea: try CellRange("C10:A1"), repeatRows: 1...2)
        try workbook.addWorksheet("Second").cell("A1").setValue(.text("x"))
        return workbook
    }

    func testWritesAndReadsWorkbook() throws {
        var bytes: [UInt8] = []
        let result = try XlsxWorkbookWriter.write(try sample(), to: &bytes)
        XCTAssertEqual(result.warnings, [], "a clean workbook writes without warnings")
        let book = try entry(bytes, "xl/workbook.xml")
        XCTAssertTrue(book.contains(#"fullCalcOnLoad="1""#), "Excel is told to calculate on load")
        XCTAssertTrue(book.contains(#"<definedName name="_xlnm.Print_Area" localSheetId="0">'Calc ''A'' 1'!$A$1:$C$10</definedName>"#))
        XCTAssertTrue(book.contains("'Calc ''A'' 1'!$1:$2"), "the repeated rows are a defined name")
        XCTAssertLessThan(try XCTUnwrap(book.range(of: "definedNames")).lowerBound, try XCTUnwrap(book.range(of: "calcPr")).lowerBound)
        let sheet = try entry(bytes, "xl/worksheets/sheet1.xml")
        XCTAssertTrue(sheet.contains(#"<c r="C2"><f>PRODUCT(A2,B2)</f></c>"#), "a formula without '=' and without a cached value")
        XCTAssertTrue(sheet.contains(#"<pageSetUpPr fitToPage="1" />"#))
        XCTAssertTrue(sheet.contains(#"<pageSetup paperSize="1" fitToWidth="1" fitToHeight="0" orientation="landscape" />"#))
        XCTAssertTrue(sheet.contains(#"<pageMargins left="0.5" right="0.5" top="0.5" bottom="0.5""#), "margins in inches")
        XCTAssertTrue(sheet.contains(#"<col min="1" max="1" width="40.7109375" customWidth="1" />"#),
                      "a shown width of 40 is stored with Excel's 5 px padding (ECMA-376 18.3.1.13)")
        XCTAssertTrue(sheet.contains(#"<row r="20" ht="12" customHeight="1" />"#), "an empty row keeps its height")
        XCTAssertTrue(sheet.contains(#"<mergeCell ref="A8:C8" />"#))
        XCTAssertLessThan(try XCTUnwrap(sheet.range(of: "mergeCells")).lowerBound, try XCTUnwrap(sheet.range(of: "pageMargins")).lowerBound)
        XCTAssertLessThan(try XCTUnwrap(sheet.range(of: "pageSetup ")).lowerBound, try XCTUnwrap(sheet.range(of: "<drawing")).lowerBound)
        let drawing = try entry(bytes, "xl/drawings/drawing1.xml")
        XCTAssertTrue(drawing.contains("<xdr:col>1</xdr:col>") && drawing.contains("<xdr:row>9</xdr:row>"))
        XCTAssertTrue(drawing.contains("cx=\"\(80 * 9525)\" cy=\"\(40 * 9525)\"") && drawing.contains(#"descr="Logo""#))
        XCTAssertTrue(try ZipReader(bytes).contains("xl/media/image1.png"))
        let styles = try entry(bytes, "xl/styles.xml")
        XCTAssertTrue(styles.contains(##"formatCode="#,##0.00\ [$%-1]_);""##) && styles.contains(#"formatCode="@""#), "custom codes")
        XCTAssertTrue(styles.contains(#"<b /><sz val="12" /><color rgb="FFFF0000" /><name val="Arial" />"#), "font in schema order")
        XCTAssertTrue(styles.contains(#"<patternFill patternType="solid"><fgColor rgb="FFD9D9D9" />"#))
        XCTAssertTrue(styles.contains(#"<alignment horizontal="center" vertical="top" wrapText="1" indent="2" />"#))
        XCTAssertTrue(try entry(bytes, "xl/sharedStrings.xml").contains(#"<t xml:space="preserve"> padded </t>"#))

        let read = try XlsxWorkbookReader.read(bytes)
        XCTAssertEqual(read.worksheets.map(\.name), ["Calc 'A' 1", "Second"])
        let first = read.worksheets[0]
        XCTAssertEqual(try first.cell("A1").value, .text("Item"))
        XCTAssertEqual(try first.cell("B1").value, .text(" padded "))
        XCTAssertEqual(try first.cell("A2").value, .number(2))
        XCTAssertEqual(try first.cell("B2").value, .number(12.5))
        XCTAssertEqual(try first.cell("C2").formula, "PRODUCT(A2,B2)")
        XCTAssertNil(try first.cell("C2").value)
        XCTAssertEqual(try first.cell("A4").value, .date(date(2026, 11, 24)), "a date is read back as a date")
        XCTAssertEqual(try first.cell("A4").style.numberFormat, "m/d/yyyy", "a date gets the short date format")
        XCTAssertEqual(try first.cell("B4").value, .boolean(true))
        XCTAssertEqual(try first.cell("A5").value, .richText(try RichText([RichTextRun("Terms: ", font: CellFont(bold: true)), RichTextRun("apply")])))
        let header = try first.cell("A1").style
        XCTAssertEqual(header.font, CellFont(name: "Arial", size: 12, bold: true, color: try Color(hex: "FF0000")))
        XCTAssertEqual(header.fill, try Color(hex: "D9D9D9"))
        XCTAssertEqual([header.horizontalAlignment == .center, header.verticalAlignment == .top, header.wrapText, header.indent == 2], [true, true, true, true])
        XCTAssertEqual(header.border.top, CellBorderLine(.thick, color: try Color(hex: "0000FF")))
        XCTAssertNotNil(header.border.left)
        XCTAssertNil(header.border.right, "the outside border reaches the edge cells only")
        let b2 = try first.cell("B2").style.border
        XCTAssertTrue(b2.right != nil && b2.bottom != nil && b2.top == nil)
        XCTAssertEqual(try first.cell("C3").style.border.top?.style, .medium)
        XCTAssertEqual(first.mergedRanges.map(\.description), ["A8:C8"])
        XCTAssertEqual(first.columnWidths[1], 40)
        XCTAssertEqual(first.rowHeights[8], 40)
        let setup = first.pageSetup
        XCTAssertEqual(setup.orientation, .landscape)
        XCTAssertEqual(setup.paperSize, .letter)
        XCTAssertEqual(setup.fitToPagesWide, 1)
        XCTAssertEqual(setup.fitToPagesTall, 0)
        XCTAssertEqual(setup.printArea?.description, "A1:C10")
        XCTAssertEqual(setup.repeatRows, 1...2)
        XCTAssertEqual(setup.margins.left.points, 36, accuracy: 0.01)
        XCTAssertEqual(try first.cell("A6").formattedText(locale: us), "19.00 % ")
        XCTAssertEqual(try first.cell("A4").formattedText(locale: us), "11/24/2026")
        XCTAssertEqual(try first.cell("B2").formattedText(locale: us), "12.5")
        XCTAssertEqual(try first.cell("B6").formattedText(locale: us), "text")
        XCTAssertEqual(try first.cell("A5").formattedText(locale: us), "Terms: apply")
    }

    func testWritesDeterministically() throws {
        var first: [UInt8] = [], second: [UInt8] = []
        try XlsxWorkbookWriter.write(try sample(), to: &first)
        try XlsxWorkbookWriter.write(try sample(), to: &second)
        XCTAssertEqual(first, second, "two writes of the same workbook are byte-identical")
        let workbook = Workbook()
        let sheet = try workbook.addWorksheet("M")
        try sheet.merge("A1:B1")
        try sheet.cell("B1").setValue(.text("hidden"))
        var output: [UInt8] = []
        XCTAssertTrue(try XlsxWorkbookWriter.write(workbook, to: &output).warnings.contains { $0.message.contains("B1") })
        XCTAssertThrowsError(try XlsxWorkbookWriter.write(Workbook(), to: &output), "a workbook without a sheet is rejected")
        XCTAssertThrowsError(try sheet.merge("B1:C1"), "overlapping merges are rejected")
    }

    func testFormatsNumbers() throws {
        let cases: [(CellValue, String?, String, Locale)] = [
            (.number(1234.5), "#,##0.00", "1,234.50", us),
            (.number(1234.5), "#,##0.00", "1.234,50", de),
            (.number(1234.5), "0.00", "1234.50", us),
            (.number(1234.5), "0", "1235", us),
            (.number(2.5), "0", "3", us),
            (.number(1234.5), "$#,##0.00", "$1,234.50", us),
            (.number(-5), "$#,##0.00", "-$5.00", us),
            (.number(-5), "0.00;(0.00)", "(5.00)", us),
            (.number(0), #"0;-0;"zero""#, "zero", us),
            (.text("abc"), #"0;-0;0;"<"@">""#, "<abc>", us),
            (.number(0.125), "0%", "13%", us),
            (.number(1_234_567), "#,##0,", "1,235", us),
            (.number(1.5), "0.0#", "1.5", us),
            (.number(1.25), "0.0#", "1.25", us),
            (.number(0.3), nil, "0.3", us),
            (.number(0.1 + 0.2), "General", "0.3", us),
            (.number(12_345_678_901_234), nil, "1.23457E+13", us),
            (.number(19), #"#,##0.00\ [$%-1]_);"#, "19.00 % ", us),
            (.number(-19), #"#,##0.00\ [$%-1]_);"#, "", us),
            (.number(5), "@", "5", us),
            (.date(date(2026, 3, 7, 14, 5, 9)), "m/d/yyyy", "3/7/2026", us),
            (.date(date(2026, 3, 7, 14, 5, 9)), "d-mmm-yy", "7-Mar-26", us),
            (.date(date(2026, 3, 7, 14, 5, 9)), "h:mm AM/PM", "2:05 PM", us),
            (.date(date(2026, 3, 7, 14, 5, 9)), "mm:ss", "05:09", us),
            (.date(date(2026, 3, 7, 14, 5, 9)), "dddd, mmmm d", "Saturday, March 7", us),
            (.date(date(2026, 3, 7)), "dd.mm.yyyy", "07.03.2026", de),
            (.boolean(true), nil, "TRUE", us),
            (.number(150), #"[>=100]"high";[<0]"neg";"low""#, "high", us),
            (.number(-5), #"[>=100]"high";[<0]"neg";"low""#, "neg", us),
            (.number(5), #"[>=100]"high";[<0]"neg";"low""#, "low", us),
            (.number(-5), "[Red][<=0]0.00;0.00", "5.00", us),
            (.number(1234.5), #"[>1000]#,##0,"K";0"#, "1K", us),
            (.number(999), #"[>1000]#,##0,"K";0"#, "999", us),
            (.number(5), "[>100]0", "########", us),
            (.number(12345.678), "0.00E+00", "1.23E+04", us),
            (.number(0.000123), "0.00E+00", "1.23E-04", us),
            (.number(0), "0.00E+00", "0.00E+00", us),
            (.number(-12345), "0.0E+0", "-1.2E+4", us),
            (.number(99999), "0.0E+0", "1.0E+5", us),
            (.number(12345), "##0.0E+0", "12.3E+3", us),
            (.number(12345), "0.0e-0", "1,2e4", de),
            (.number(1.5), "# ?/?", "1 1/2", us),
            (.number(0.75), "# ?/?", " 3/4", us),
            (.number(3.14159), "# ??/??", "3 14/99", us),
            (.number(2.5), "?/?", "5/2", us),
            (.number(1.3), "# ?/8", "1 2/8", us),
            (.number(5), "# ?/?", "5    ", us),
            (.number(-1.5), "# ?/?", "-1 1/2", us),
            (.number(1.0625), "[h]:mm", "25:30", us),
            (.number(1.0625), "[mm]:ss", "1530:00", us),
            (.number(1.0625), "[ss]", "91800", us),
            (.number(0.5 + 0.25 / 86400), "hh:mm:ss.00", "12:00:00.25", us),
            (.number(0.5 + 0.25 / 86400), "hh:mm:ss.0", "12:00:00,3", de),
            (.number(0.5 + 0.6 / 86400), "hh:mm:ss", "12:00:01", us),
            (.number(123_456_789), "000-00-0000", "123-45-6789", us),
            (.number(12), "000-00-0000", "000-00-0012", us),
            (.number(4_155_551_234), "(000) 000-0000", "(415) 555-1234", us),
            (.number(9_876_543_210), "00-0000", "987654-3210", us),
            (.number(12.345), "0.0 0", "12.3 5", us),
        ]
        for (value, code, expected, locale) in cases {
            let cell = try Workbook().addWorksheet("F").cell("A1")
            try cell.setValue(value)
            cell.style = CellStyle(numberFormat: code)
            XCTAssertEqual(cell.formattedText(locale: locale), expected, "\(value) with '\(code ?? "nil")' (\(locale.identifier))")
        }
    }

    func testRejectsBrokenInput() throws {
        XCTAssertThrowsError(try XlsxWorkbookReader.read([1, 2, 3]), "a non-ZIP input is reported as invalid")
        XCTAssertThrowsError(try Workbook().addWorksheet("S").cell("A0"), "row 0 is not a cell")
        XCTAssertThrowsError(try Workbook().addWorksheet("S").cell("A1").setValue(.number(.nan)), "NaN is rejected")
        XCTAssertThrowsError(try Workbook().addWorksheet("S").cell("A1").setValue(.text(String(repeating: "x", count: 32_768))))
        XCTAssertThrowsError(try WorksheetImage(png, at: try CellAddress("A1"), widthPixels: Int.max), "a size past Int32 is rejected")
        // Hostile formats do not trap: many second fractions, many percent signs.
        let hostile = try Workbook().addWorksheet("H").cell("A1")
        try hostile.setValue(.number(0.5))
        hostile.style = CellStyle(numberFormat: "ss." + String(repeating: "0", count: 400))
        XCTAssertEqual(hostile.formattedText(locale: us).count, 403)
        hostile.style = CellStyle(numberFormat: "0" + String(repeating: "%", count: 400))
        _ = hostile.formattedText(locale: us)
        hostile.style = CellStyle(numberFormat: "# ?/?" + String(repeating: "%", count: 400))
        _ = hostile.formattedText(locale: us)
        hostile.style = CellStyle(numberFormat: "0.0E+0" + String(repeating: "%", count: 400))
        _ = hostile.formattedText(locale: us)
        // A huge row number before a row without one is rejected, not an overflow.
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let zip = ZipWriter()
        _ = try zip.add("xl/workbook.xml", Array(#"<workbook xmlns="\#(main)" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="S" r:id="rId1"/></sheets></workbook>"#.utf8))
        _ = try zip.add("xl/_rels/workbook.xml.rels", Array(#"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>"#.utf8))
        _ = try zip.add("xl/worksheets/sheet1.xml", Array(#"<worksheet xmlns="\#(main)"><sheetData><row r="9223372036854775807"/><row><c><v>1</v></c></row></sheetData></worksheet>"#.utf8))
        XCTAssertThrowsError(try XlsxWorkbookReader.read(zip.finalize()))

        let workbook = Workbook()
        try workbook.addWorksheet("S").cell("A1").style.indent = 251
        var output: [UInt8] = []
        XCTAssertThrowsError(try XlsxWorkbookWriter.write(workbook, to: &output), "the writer checks the indent")
    }

    /// A package as Excel saves it: theme and indexed colours with tint, a shared formula and a two-cell picture.
    func testReadsExcelFeatures() throws {
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let pkg = "http://schemas.openxmlformats.org/package/2006/relationships"
        let a = "http://schemas.openxmlformats.org/drawingml/2006/main"
        let xdr = "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing"
        let parts: [(String, String)] = [
            ("xl/workbook.xml", "<workbook xmlns=\"\(main)\" xmlns:r=\"\(rel)\"><sheets><sheet name=\"S\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"),
            ("xl/_rels/workbook.xml.rels", "<Relationships xmlns=\"\(pkg)\">"
                + "<Relationship Id=\"rId1\" Type=\"\(rel)/worksheet\" Target=\"worksheets/sheet1.xml\"/>"
                + "<Relationship Id=\"rId2\" Type=\"\(rel)/styles\" Target=\"styles.xml\"/>"
                + "<Relationship Id=\"rId3\" Type=\"\(rel)/theme\" Target=\"theme/theme1.xml\"/></Relationships>"),
            ("xl/theme/theme1.xml", "<a:theme xmlns:a=\"\(a)\"><a:themeElements><a:clrScheme name=\"Office\">"
                + "<a:dk1><a:sysClr val=\"windowText\" lastClr=\"000000\"/></a:dk1><a:lt1><a:sysClr val=\"window\" lastClr=\"FFFFFF\"/></a:lt1>"
                + "<a:dk2><a:srgbClr val=\"44546A\"/></a:dk2><a:lt2><a:srgbClr val=\"E7E6E6\"/></a:lt2><a:accent1><a:srgbClr val=\"4472C4\"/></a:accent1>"
                + "</a:clrScheme></a:themeElements></a:theme>"),
            ("xl/styles.xml", "<styleSheet xmlns=\"\(main)\">"
                + "<fonts count=\"2\"><font><sz val=\"11\"/><name val=\"Calibri\"/></font><font><b/><sz val=\"11\"/><color theme=\"4\"/><name val=\"Calibri\"/></font></fonts>"
                + "<fills count=\"3\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill>"
                + "<fill><patternFill patternType=\"solid\"><fgColor theme=\"0\" tint=\"-0.249977111117893\"/></patternFill></fill></fills>"
                + "<borders count=\"2\"><border/><border><bottom style=\"thin\"><color indexed=\"10\"/></bottom></border></borders>"
                + "<cellXfs count=\"2\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/><xf numFmtId=\"0\" fontId=\"1\" fillId=\"2\" borderId=\"1\"/></cellXfs></styleSheet>"),
            ("xl/worksheets/sheet1.xml", "<worksheet xmlns=\"\(main)\" xmlns:r=\"\(rel)\"><sheetData>"
                + "<row r=\"1\"><c r=\"A1\" s=\"1\"><v>1</v></c><c r=\"B1\"><v>2</v></c><c r=\"C1\"><f t=\"shared\" ref=\"C1:C3\" si=\"0\">A1*B1+$A$1+SUM(A1:B1)&amp;\"A1\"</f><v>5</v></c></row>"
                + "<row r=\"2\"><c r=\"C2\"><f t=\"shared\" si=\"0\"/><v>7</v></c></row>"
                + "<row r=\"3\"><c r=\"C3\"><f t=\"shared\" si=\"0\"/></c><c r=\"D3\"><f t=\"shared\" si=\"0\"/></c></row>"
                + "</sheetData><drawing r:id=\"rId1\"/></worksheet>"),
            ("xl/worksheets/_rels/sheet1.xml.rels", "<Relationships xmlns=\"\(pkg)\"><Relationship Id=\"rId1\" Type=\"\(rel)/drawing\" Target=\"../drawings/drawing1.xml\"/></Relationships>"),
            ("xl/drawings/drawing1.xml", "<xdr:wsDr xmlns:xdr=\"\(xdr)\" xmlns:a=\"\(a)\" xmlns:r=\"\(rel)\"><xdr:twoCellAnchor>"
                + "<xdr:from><xdr:col>3</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>4</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>"
                + "<xdr:to><xdr:col>5</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>8</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:to>"
                + "<xdr:pic><xdr:nvPicPr><xdr:cNvPr id=\"2\" name=\"Picture 1\" descr=\"Chart\"/><xdr:cNvPicPr/></xdr:nvPicPr>"
                + "<xdr:blipFill><a:blip r:embed=\"rId1\"/></xdr:blipFill><xdr:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"952500\" cy=\"476250\"/></a:xfrm></xdr:spPr></xdr:pic>"
                + "<xdr:clientData/></xdr:twoCellAnchor></xdr:wsDr>"),
            ("xl/drawings/_rels/drawing1.xml.rels", "<Relationships xmlns=\"\(pkg)\"><Relationship Id=\"rId1\" Type=\"\(rel)/image\" Target=\"../media/image1.png\"/></Relationships>"),
        ]
        let zip = ZipWriter()
        for (name, xml) in parts { _ = try zip.add(name, Array(xml.utf8)) }
        _ = try zip.add("xl/media/image1.png", png)
        let sheet = try XlsxWorkbookReader.read(zip.finalize()).worksheets[0]
        let style = try sheet.cell("A1").style
        XCTAssertEqual(style.font.color, try Color(hex: "4472C4"), "a theme font colour (accent 1) is resolved")
        XCTAssertTrue(style.font.bold)
        XCTAssertEqual(style.fill, try Color(hex: "BFBFBF"), "Background 1 darker 25 % is BFBFBF")
        XCTAssertEqual(style.border.bottom?.color, try Color(hex: "FF0000"), "an indexed colour (10 = red) is resolved")
        XCTAssertEqual(try sheet.cell("C1").formula, #"A1*B1+$A$1+SUM(A1:B1)&"A1""#)
        XCTAssertEqual(try sheet.cell("C2").formula, #"A2*B2+$A$1+SUM(A2:B2)&"A1""#)
        XCTAssertEqual(try sheet.cell("C2").value, .number(7), "the cached value is kept")
        XCTAssertEqual(try sheet.cell("D3").formula, #"B3*C3+$A$1+SUM(B3:C3)&"A1""#, "a dependent cell to the right moves the columns too")
        let picture = try XCTUnwrap(sheet.images.first)
        XCTAssertEqual(sheet.images.count, 1)
        XCTAssertEqual([picture.cell.row, picture.cell.column, picture.widthPixels, picture.heightPixels], [5, 4, 100, 50])
        XCTAssertEqual(picture.alternativeText, "Chart")
        XCTAssertEqual(picture.data, png)

        let written = Workbook()
        try written.addWorksheet("I").images.append(try WorksheetImage(png, at: try CellAddress(row: 3, column: 2), widthPixels: 40))
        var bytes: [UInt8] = []
        try XlsxWorkbookWriter.write(written, to: &bytes)
        let reread = try XCTUnwrap(try XlsxWorkbookReader.read(bytes).worksheets[0].images.first)
        XCTAssertEqual([reread.cell.row, reread.cell.column, reread.widthPixels, reread.heightPixels], [3, 2, 40, 1], "a one-cell picture survives")

        XCTAssertEqual(XlsxFormula.shift("'My Sheet'!A1+Sheet2!B$2+A1048576", rows: 1, columns: 0), "'My Sheet'!A2+Sheet2!B$2+#REF!")
        XCTAssertEqual(XlsxFormula.shift("SUM(A:A)+SUM($B:C)+SUM(1:3)+SUM($2:$2)+SUM(Sheet2!D:D)+LOG10(A1)", rows: 1, columns: 1),
                       "SUM(B:B)+SUM($B:D)+SUM(2:4)+SUM($2:$2)+SUM(Sheet2!E:E)+LOG10(B2)")
        XCTAssertEqual(XlsxFormula.shift("SUM(XFD:XFD)", rows: 0, columns: 1), "SUM(#REF!)")
        // Audit 6, nit: structured references with nested brackets and ' escapes are left alone.
        XCTAssertEqual(XlsxFormula.shift("SUM(Table1[[#This Row],[Q']A1]])+A1", rows: 1, columns: 0), "SUM(Table1[[#This Row],[Q']A1]])+A2")
        // Audit 6, F5: a name with a non-ASCII letter is one name, not a name and a reference.
        XCTAssertEqual(XlsxFormula.shift("Umsätze2024*A1+GrößeA1", rows: 1, columns: 0), "Umsätze2024*A2+GrößeA1")
        XCTAssertEqual(XlsxFormula.toFile("ÄXOR(1,0)"), "ÄXOR(1,0)")
        let future = XlsxFormula.toFile("CONCAT(\"IFS(\",'T.DIST(x'!A1)&concat(A1)+SUM(FILTER(A1:A3,A1:A3>0))+_xlfn.XLOOKUP(1,A:A,B:B)+MY.IFS(1)+SUM(A1)")
        XCTAssertEqual(future, "_xlfn.CONCAT(\"IFS(\",'T.DIST(x'!A1)&_xlfn.concat(A1)+SUM(_xlfn._xlws.FILTER(A1:A3,A1:A3>0))+_xlfn.XLOOKUP(1,A:A,B:B)+MY.IFS(1)+SUM(A1)",
                       "newer functions get _xlfn. once (FILTER also _xlws.), strings, sheet names and other names stay")
        XCTAssertEqual(XlsxFormula.fromFile(future), "CONCAT(\"IFS(\",'T.DIST(x'!A1)&concat(A1)+SUM(FILTER(A1:A3,A1:A3>0))+XLOOKUP(1,A:A,B:B)+MY.IFS(1)+SUM(A1)")
    }

    /// Audit 2026-11-24 (§37): names and texts beyond Excel's limits are kept on reading; many merges stay fast.
    func testReadsForeignWorkbooksTolerantly() throws {
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let pkg = "http://schemas.openxmlformats.org/package/2006/relationships"
        let longName = String(repeating: "n", count: 40)
        let longText = String(repeating: "t", count: 40_000)
        let merges = (1...20_000).map { "<mergeCell ref=\"A\($0):B\($0)\"/>" }.joined()
        let zip = ZipWriter()
        _ = try zip.add("xl/workbook.xml", Array("<workbook xmlns=\"\(main)\" xmlns:r=\"\(rel)\"><sheets><sheet name=\"\(longName)\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>".utf8))
        _ = try zip.add("xl/_rels/workbook.xml.rels", Array("<Relationships xmlns=\"\(pkg)\"><Relationship Id=\"rId1\" Type=\"\(rel)/worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>".utf8))
        _ = try zip.add("xl/worksheets/sheet1.xml", Array("<worksheet xmlns=\"\(main)\"><sheetData><row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is><t>\(longText)</t></is></c></row></sheetData><mergeCells>\(merges)</mergeCells></worksheet>".utf8))
        let started = Date()
        let workbook = try XlsxWorkbookReader.read(zip.finalize())
        XCTAssertLessThan(Date().timeIntervalSince(started), 30, "20,000 merges read in bounded time")
        let sheet = try XCTUnwrap(workbook.worksheets.first)
        XCTAssertEqual(sheet.name, longName)
        XCTAssertEqual(try sheet.cell("A1").value, .text(longText), "a text beyond Excel's limit is kept")
        XCTAssertEqual(sheet.mergedRanges.count, 10_000, "merges stop at 10,000")
        var output: [UInt8] = []
        XCTAssertThrowsError(try XlsxWorkbookWriter.write(workbook, to: &output), "writing a name Excel refuses is an error")

        // Whole-row and whole-column merges (LibreOffice saves a merge of the whole sheet as 1:1048576) and hidden rows.
        func sheetOf(_ sheetData: String, _ mergeCells: String) throws -> Worksheet {
            let zip = ZipWriter()
            _ = try zip.add("xl/workbook.xml", Array("<workbook xmlns=\"\(main)\" xmlns:r=\"\(rel)\"><sheets><sheet name=\"S\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>".utf8))
            _ = try zip.add("xl/_rels/workbook.xml.rels", Array("<Relationships xmlns=\"\(pkg)\"><Relationship Id=\"rId1\" Type=\"\(rel)/worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>".utf8))
            _ = try zip.add("xl/worksheets/sheet1.xml", Array("<worksheet xmlns=\"\(main)\"><sheetData>\(sheetData)</sheetData><mergeCells>\(mergeCells)</mergeCells></worksheet>".utf8))
            return try XCTUnwrap(try XlsxWorkbookReader.read(zip.finalize()).worksheets.first)
        }
        let lines = try sheetOf(
            #"<row r="1"><c r="A1"><v>1</v></c></row><row r="7" hidden="true" ht="13.8"/><row r="8" hidden="1" customHeight="1" ht="20"/>"#,
            #"<mergeCell ref="1:2"/><mergeCell ref="$5:$5"/><mergeCell ref="1:1048576"/>"#)
        XCTAssertEqual(lines.mergedRanges.map(\.description), ["A1:XFD2", "A5:XFD5"])
        XCTAssertEqual(lines.rowHeights[7], 0)
        XCTAssertEqual(lines.rowHeights[8], 0)
        XCTAssertEqual(try sheetOf("", #"<mergeCell ref="$D:$E"/><mergeCell ref="G:G"/>"#).mergedRanges.map(\.description), ["D1:E1048576", "G1:G1048576"])
        XCTAssertEqual(try sheetOf("", #"<mergeCell ref="1:1048576"/>"#).mergedRanges.map(\.description), ["A1:XFD1048576"])

        // A height of 0 is written as a hidden row, which LibreOffice and Excel hide.
        let hidden = Workbook()
        let hiddenSheet = try hidden.addWorksheet("S")
        try hiddenSheet.cell("A1").setValue(.number(1))
        hiddenSheet.rowHeights[2] = 0
        var hiddenBytes: [UInt8] = []
        try XlsxWorkbookWriter.write(hidden, to: &hiddenBytes)
        let sheetXml = String(decoding: try XCTUnwrap(try ZipReader(hiddenBytes).read("xl/worksheets/sheet1.xml")), as: UTF8.self)
        XCTAssertTrue(sheetXml.contains(#"<row r="2" ht="0" customHeight="1" hidden="1""#), sheetXml)
        XCTAssertEqual(try XlsxWorkbookReader.read(hiddenBytes).worksheets.first?.rowHeights[2], 0)

        let renamed = Workbook()
        let target = try renamed.addWorksheet("S")
        try target.cell("A1").setReadValue(.text(longText))
        XCTAssertTrue(try XlsxWorkbookWriter.write(renamed, to: &output).warnings.contains { $0.message.contains("S!A1") }, "an over-long text is reported")
    }

    func testApproximatesFractionsByContinuedFractions() {
        // The continued fraction finds the same fraction as trying every denominator.
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let value = Double.random(in: 0..<1, using: &generator)
            for limit: Int64 in [9, 99, 999] {
                let (numerator, denominator) = CellFormatter.approximate(value, limit: limit)
                var best = Double.greatestFiniteMagnitude
                for candidate in 1...limit { best = min(best, abs(value - (value * Double(candidate)).rounded() / Double(candidate))) }
                XCTAssertLessThanOrEqual(denominator, limit)
                XCTAssertEqual(abs(value - Double(numerator) / Double(denominator)), best, accuracy: 1e-12, "\(value) up to \(limit)")
            }
        }
        // An improper fraction near 1e15 does not overflow the numerator.
        _ = CellFormatter.approximate(999_999_999_999_999.37, limit: 9999)
        let cell = try! Workbook().addWorksheet("F").cell("A1")
        try! cell.setValue(.number(999_999_999_999_999))
        cell.style = CellStyle(numberFormat: "????/????")
        _ = cell.formattedText(locale: us)
    }

    /// ADR-0046: widths as Excel shows them, and an indented General cell aligned left.
    func testWidthsAndIndentsAsExcelShowsThem() throws {
        let widths: [(Double, Double, Double)] = [(8.43, 9.140625, 8.43), (40.0, 40.7109375, 40.0), (10.5, 11.2109375, 10.43), (0.0, 0.0, 0.0), (1.0, 1.7109375, 1.0)]
        for (shown, stored, back) in widths {
            XCTAssertEqual(XlsxConstants.storedWidth(shown), stored, "a shown width of \(shown) is stored as \(stored)")
            XCTAssertEqual(XlsxConstants.displayedWidth(stored), back, "a stored width of \(stored) shows as \(back)")
        }
        let workbook = Workbook()
        let sheet = try workbook.addWorksheet("S")
        try sheet.cell("A1").setValue(.text("indented"))
        try sheet.cell("A1").style = CellStyle(indent: 2)
        try sheet.cell("A2").setValue(.text("right"))
        try sheet.cell("A2").style = CellStyle(horizontalAlignment: .right, indent: 1)
        var bytes: [UInt8] = []
        try XlsxWorkbookWriter.write(workbook, to: &bytes)
        let styles = try entry(bytes, "xl/styles.xml")
        XCTAssertTrue(styles.contains(#"<alignment horizontal="left" indent="2" />"#)
            && styles.contains(#"<alignment horizontal="right" indent="1" />"#),
            "an indented General cell is aligned left, as Excel needs it; a right aligned one stays right")
    }

    /// ADR-0046: the formulas a test needs, calculated; anything else is a clear error.
    func testEvaluatesFormulas() throws {
        let workbook = Workbook()
        let sheet = try workbook.addWorksheet("Calc")
        let other = try workbook.addWorksheet("Other sheet")
        try other.cell("A1").setValue(.number(10))
        try sheet.cell("B2").setValue(.number(4))
        try sheet.cell("C2").setValue(.number(89.9))
        try sheet.cell("D2").formula = "PRODUCT(B2,C2)"
        try sheet.cell("B3").setValue(.number(2))
        try sheet.cell("C3").setValue(.text("5"))
        try sheet.cell("D3").formula = "B3*C3"
        try sheet.cell("D4").setValue(.text("a note"))
        try sheet.cell("D5").formula = "SUM(D2:D4)"
        try sheet.cell("D6").formula = "=D5*(1-10%)+'Other sheet'!$A$1"
        try sheet.cell("D7").formula = "SUM(D2, D3, Calc!D4, 1.5e1) - PRODUCT(B2:B3)"
        try sheet.cell("A1").setValue(.date(date(2026, 11, 24)))
        try sheet.cell("A2").formula = "A1+7"

        let d2 = 4 * 89.9, d5 = 4 * 89.9 + 10
        let expectations: [(String, Double)] = [("D2", d2), ("D3", 10), ("D5", d5), ("D6", d5 * 0.9 + 10), ("D7", d5 + 15 - 8),
                                                ("C2", 89.9), ("Z99", 0), ("A2", CellFormatter.serial(date(2026, 12, 1)))]
        for (reference, expected) in expectations {
            XCTAssertEqual(try sheet.cell(reference).evaluate(), expected, accuracy: 1e-9, reference)
        }

        func calc(_ formula: String) throws -> Double {
            let cell = try sheet.cell("H1")
            cell.formula = formula
            return try cell.evaluate()
        }
        let results: [(String, Double)] = [("2+3*4", 14), ("(2+3)*4", 20), ("-2^2", 4), ("2^3^2", 64), ("10/4", 2.5), ("+5", 5), ("50%", 0.5),
                                           ("SUM()", 0), ("PRODUCT(Z1:Z9)", 0), ("sum(B2:B3)", 6), ("SUM(D4)", 0)]
        for (formula, expected) in results {
            XCTAssertEqual(try calc(formula), expected, accuracy: 1e-9, "=\(formula)")
        }

        try sheet.cell("E1").formula = "E2+1"
        try sheet.cell("E2").formula = "E1+1"
        let refusals: [(String, String)] = [
            ("1/0", "#DIV/0!"), ("D4*2", "#VALUE!"), ("AVERAGE(B2:B3)", "AVERAGE is not supported"), ("A:A", "not a cell reference"),
            ("B2:B3", "outside SUM"), ("E1", "circular"), ("\"x\"", "text in a formula"), ("(1+2", "not closed"), ("1+", "ends too early"),
            ("Nope!A1", "no sheet 'Nope'"), ("1 2", "unexpected"),
            (String(repeating: "(", count: 300) + "1" + String(repeating: ")", count: 300), "nested deeper"),
        ]
        for (formula, expected) in refusals {
            XCTAssertThrowsError(try calc(formula), "=\(formula) is refused") { error in
                guard case .formula(let message) = error as? RegletError else { return XCTFail("=\(formula): \(error)") }
                XCTAssertTrue(message.contains(expected), "=\(formula) is refused with '\(expected)': \(message)")
            }
        }

        // A chain of formula cells deeper than the limit stops with a message instead of exhausting the stack.
        let chain = try workbook.addWorksheet("Chain")
        try chain.cell(row: 1, column: 1).setValue(.number(1))
        for row in 2...600 { try chain.cell(row: row, column: 1).formula = "A\(row - 1)+1" }
        XCTAssertThrowsError(try chain.cell(row: 600, column: 1).evaluate(), "a 600-cell chain stops at the depth limit")
        XCTAssertEqual(try chain.cell(row: 400, column: 1).evaluate(), 400, "a 400-cell chain is calculated")

        // Cells that share their inputs are calculated once each: 60 doubling rows would be 2^60 steps otherwise.
        let diamond = try workbook.addWorksheet("Diamond")
        try diamond.cell(row: 1, column: 1).setValue(.number(1))
        for row in 2...60 { try diamond.cell(row: row, column: 1).formula = "A\(row - 1)+A\(row - 1)" }
        let start = Date()
        XCTAssertEqual(try diamond.cell(row: 60, column: 1).evaluate(), Foundation.pow(2, 59))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1, "shared inputs are calculated once")

        // A workbook read back calculates the same.
        var bytes: [UInt8] = []
        try XlsxWorkbookWriter.write(workbook, to: &bytes)
        let read = try XlsxWorkbookReader.read(bytes)
        // The sheets hold their workbook weakly: it has to live while the cross-sheet reference is calculated.
        try withExtendedLifetime(read) {
            XCTAssertEqual(try XCTUnwrap(read["Calc"]).cell("D6").evaluate(), (4 * 89.9 + 10) * 0.9 + 10, accuracy: 1e-9)
        }
    }
}
