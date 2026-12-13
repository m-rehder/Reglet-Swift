import XCTest
@testable import RegletCore
@testable import RegletOds
import RegletValidation

/// ADR-0047 step 1, port of the .NET `OdsChecks`: workbooks as ODS. The XML parts are byte-identical with .NET (checked
/// by comparing the sample's content.xml and styles.xml with the reference).
final class OdsChecks: XCTestCase {
    static func sample() throws -> Workbook {
        let workbook = Workbook()
        let sheet = try workbook.addWorksheet("Costs 2026")
        try sheet.cell("A1").setValue(.text("Item"))
        try sheet.cell("B1").setValue(.text("  two  spaces\tand a tab"))
        try sheet.cell("C1").setValue(.text("line 1\nline 2"))
        try sheet.cell("A2").setValue(.number(12.5))
        try sheet.cell("B2").setValue(.date(Date(timeIntervalSince1970: 1_795_996_800)))
        try sheet.cell("C2").setValue(.date(Date(timeIntervalSince1970: 1_795_996_800 + 14 * 3600 + 5 * 60)))
        try sheet.cell("D2").setValue(.boolean(true))
        try sheet.cell("E2").setValue(.richText(try RichText([
            RichTextRun("bold "),
            RichTextRun("red", font: CellFont(name: "Liberation Serif", bold: true, color: try Color(hex: "C00000"))),
        ])))
        try sheet.cell("A1").style = CellStyle(
            font: CellFont(size: 14, bold: true), fill: try Color(hex: "DDEEFF"),
            border: .all(CellBorderLine(.medium, color: try Color(hex: "336699"))),
            horizontalAlignment: .center, verticalAlignment: .top, wrapText: true)
        try sheet.cell("A3").style = CellStyle(indent: 2)
        try sheet.cell("A3").setValue(.text("indented"))
        try sheet.cell("F6").setValue(.text("far"))
        try sheet.merge("A5:C5")
        try sheet.cell("A5").setValue(.text("merged"))
        sheet.columnWidths[1] = 20
        sheet.columnWidths[2] = 20
        sheet.rowHeights[1] = 30
        try workbook.addWorksheet("Second").cell("A1").setValue(.number(1))
        return workbook
    }

    private func part(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(package).read(name)), as: UTF8.self)
    }

    func testWritesValidPackage() throws {
        var bytes: [UInt8] = []
        let result = try OdsWorkbookWriter.write(try Self.sample(), to: &bytes)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        XCTAssertEqual(Array(bytes[30..<38]), Array("mimetype".utf8), "mimetype first")
        let report = try DocumentValidator.validate(bytes)
        XCTAssertEqual(report.format, "ODS")
        XCTAssertTrue(report.isValid, "\(report.issues)")
    }

    func testWritesCellsStylesAndGeometry() throws {
        var bytes: [UInt8] = []
        try OdsWorkbookWriter.write(try Self.sample(), to: &bytes)
        let content = try part(bytes, "content.xml")
        for expected in [
            "<text:p><text:s text:c=\"2\" />two <text:s />spaces<text:tab />and a tab</text:p>",
            "<text:p>line 1</text:p><text:p>line 2</text:p>",
            "office:value-type=\"float\" office:value=\"12.5\"",
            "office:date-value=\"2026-11-30\"", "office:date-value=\"2026-11-30T14:05:00\"",
            "office:boolean-value=\"true\"",
            "fo:background-color=\"#ddeeff\" fo:border-top=\"1.75pt solid #336699\"",
            "fo:text-align=\"start\" fo:margin-left=\"31.5pt\"",
            "style:column-width=\"114.946pt\"", "style:row-height=\"30pt\"",
            "table:number-columns-spanned=\"3\"", "<table:covered-table-cell table:number-columns-repeated=\"2\" />",
            "<style:font-face style:name=\"Liberation Serif\" svg:font-family=\"'Liberation Serif'\" />",
        ] {
            XCTAssertTrue(content.contains(expected), "missing \(expected)")
        }
    }

    func testReportsLaterSteps() throws {
        let workbook = Workbook()
        let sheet = try workbook.addWorksheet("Later")
        try sheet.cell("A1").setValue(.number(2))
        try sheet.cell("A2").formula = "Total*2"
        try sheet.cell("A3").style = CellStyle(numberFormat: "##0.0E+0")
        try sheet.cell("A3").setValue(.number(12345))
        var bytes: [UInt8] = []
        let warnings = try OdsWorkbookWriter.write(workbook, to: &bytes).warnings.map(\.message)
        XCTAssertEqual(warnings.count, 2, "\(warnings)")
        XCTAssertTrue(warnings.contains { $0.contains("'Later'!A2 uses the name 'Total'") }, "\(warnings)")
        var options = OdsWriteOptions()
        options.options.unsupportedContent = .fail
        XCTAssertThrowsError(try OdsWorkbookWriter.write(workbook, to: &bytes, options: options))
        XCTAssertThrowsError(try OdsWorkbookWriter.write(Workbook(), to: &bytes))
    }

    func testTranslatesFormulas() {
        let cases: [(String, String)] = [
            ("A1*2", "of:=[.A1]*2"),
            ("SUM($A$1:B$2,7)", "of:=SUM([.$A$1:.B$2];7)"),
            ("'My sheet'!A1+Data!B2:C3", "of:=['My sheet'.A1]+['Data'.B2:.C3]"),
            ("'It''s'!A1", "of:=['It''s'.A1]"),
            ("SUM(A:C)+SUM(2:3)", "of:=SUM([.A:.C])+SUM([.2:.3])"),
            ("IF(A1>=1,\"a,b\"\"c\",FALSE)", "of:=IF([.A1]>=1;\"a,b\"\"c\";FALSE())"),
            ("LOG10(100)+(1+2)*3", "of:=LOG10(100)+(1+2)*3"),
            ("_xlfn.CONCAT(\"a\",T.DIST(1,5,TRUE))", "of:=COM.MICROSOFT.CONCAT(\"a\";COM.MICROSOFT.T.DIST(1;5;TRUE()))"),
            ("IFERROR(1/0,#N/A)&\"x\"", "of:=IFERROR(1/0;#N/A)&\"x\""),
            ("-A1%^2<>1.5E+3", "of:=-[.A1]%^2<>1.5E+3"),
            ("FORMULATEXT(A1)&SKEW.P(1,2)", "of:=FORMULA([.A1])&SKEWP(1;2)"),
            ("F.DIST(1,2,3,TRUE)+FDIST(1,2,3)+NORMSDIST(1)", "of:=FDIST(1;2;3;TRUE())+LEGACY.FDIST(1;2;3)+LEGACY.NORMSDIST(1)"),
            ("CEILING(1.5,1)+HSTACK(1)", "of:=COM.MICROSOFT.CEILING(1.5;1)+COM.MICROSOFT.HSTACK(1)"),
        ]
        for (excel, open) in cases {
            XCTAssertEqual(OdsFormula.toOpenFormula(excel).formula, open, excel)
            XCTAssertEqual(OdsFormula.toExcel(open).formula, excel.replacingOccurrences(of: "_xlfn.", with: ""), open)
        }
        let refused: [(String, String)] = [
            ("Total*2", "the name 'Total'"), ("SUM((A1,B1))", "union"), ("{1,2}", "array"), ("Table1[Col]", "name"),
            ("[Book.xlsx]Sheet!A1", "structured"), ("SUM(A1", "unbalanced"), ("\"open", "unterminated"),
            ("", "empty"), (" ", "empty"), ("IF(A1;1;2)", "semicolon"), ("SUM(A1#)", "spill"), ("XFE1+1", "the name 'XFE1'"), ("A1048577", "the name"),
        ]
        for (excel, problem) in refused {
            let result = OdsFormula.toOpenFormula(excel)
            XCTAssertNil(result.formula, excel)
            XCTAssertTrue(result.problem?.contains(problem) ?? false, "\(excel): \(result.problem ?? "")")
        }
        XCTAssertNil(OdsFormula.toExcel("of:=[$'Other'.A1:.B2]+['x'.A1:'y'.B2]").formula)
        XCTAssertEqual(OdsFormula.toExcel("of:=['A1'.A1]").formula, "'A1'!A1")
        XCTAssertEqual(OdsFormula.toExcel("of:=_xlfn.regextest(\"a\";\"b\")").formula, "REGEXTEST(\"a\",\"b\")",
                       "a function LibreOffice keeps with Excel's prefix reads without it")
        XCTAssertEqual(OdsFormula.toExcel("of:=[$'Other'.A1:.B2]").formula, "Other!A1:B2")
        // Audit 6, F6 and F7.
        XCTAssertEqual(OdsFormula.toExcel("of:=CEILING(2.3)+FLOOR(-2.5;2)+COM.MICROSOFT.CEILING(1;1)").formula, "CEILING.MATH(2.3)+FLOOR.MATH(-2.5,2)+CEILING(1,1)")
        XCTAssertNil(OdsFormula.toExcel("of:=['file:///x.ods'#$Sheet1.A1]").formula)
        XCTAssertNil(OdsFormula.toExcel("of:=[$#REF!.A1]").formula)
        XCTAssertEqual(OdsFormula.toExcel("of:=['a#b'.A1]").formula, "'a#b'!A1")
        XCTAssertNil(OdsFormula.toExcel("of:=[.XFE1]").formula)
        XCTAssertEqual(OdsFormula.toExcel("of:=['R1C1'.A1]+['TRUE'.B2]+['RC'.C3]").formula, "'R1C1'!A1+'TRUE'!B2+'RC'!C3")
        XCTAssertNil(OdsFormula.toExcel("of:=[.A1:$Sheet1.B2]").formula)
        XCTAssertEqual(OdsFormula.toExcel("of:=[$Sheet1.A1:.B2]").formula, "Sheet1!A1:B2")
    }

    func testTranslatesNumberFormats() throws {
        let codes = ["0", "0.00", "#,##0", "#,##0.00", "#,##0.00;[Red]-#,##0.00", "#,##0.00;(#,##0.00);\"-\"", "0%", "0.0%", "0.00E+00", "# ?/?", "?/?", "# ?/8", "000-00-0000", "#,##0,", "[$€-407] #,##0.00", "#,##0.00 [$€-407]", "[>=100]\"big \"0;[<0]\"neg \"0;\"small \"0", "d.m.yyyy", "dd.mm.yyyy hh:mm", "dddd, d. mmmm yyyy", "mmm yy", "h:mm AM/PM", "[h]:mm:ss", "mm:ss.0", "@", "\"Nr. \"@", "General", "0.0#", "#.00", "0.00\" kg\"", "yyyy-mm-dd",
                     "0 ?/16", "# ?/100", "[$-409]#,##0.00", "0 %", "0.00%\" off\"", "(###) ###-####", "[<=9999999]###-####;(###) ###-####", "[Red][h]:mm"]
        let german = Locale(identifier: "de_DE")
        for code in codes {
            let result = OdsNumberFormat.toDataStyles(code, "N9")
            let styles = try XCTUnwrap(result.styles, code)
            XCTAssertNil(result.problem, code)
            let back = try XCTUnwrap(OdsNumberFormat.toExcel(styles.last!) { name in styles.first { $0.attribute("style:name") == name } }, code)
            for value in [1234.567, -1234.567, 0, 0.125, 45000.75, 1.5, 123456789] {
                let input: CellValue = code.contains("@") ? .text("text") : .number(value)
                XCTAssertEqual(CellFormatter.format(input, back, german), CellFormatter.format(input, code, german), "\(code) → \(back) on \(value)")
            }
        }
        // Audit 6: the code read back is the original (or the same code in other words).
        for (code, expected) in [("0 ?/16", "0 ?/16"), ("# ?/100", "# ?/100"), ("[$-409]#,##0.00", "#,##0.00"), ("0 %", "0 %"), ("0.00%\" off\"", "0.00%\" off\""),
                                 ("(###) ###-####", "(#) ###-####"), ("##-##", "#-##"), ("[Red][h]:mm", "[Red][h]:mm")] {
            let styles = try XCTUnwrap(OdsNumberFormat.toDataStyles(code, "N9").styles, code)
            XCTAssertEqual(OdsNumberFormat.toExcel(styles.last!) { name in styles.first { $0.attribute("style:name") == name } }, expected, code)
        }
        XCTAssertEqual(OdsNumberFormat.toDataStyles("[$-409]#,##0.00", "N9").styles?.last?.name, "number:number-style", "a locale tag alone is no currency")
        // Audit 6, nits: tags and slashes in quotes are text; what ODF cannot show is reported.
        XCTAssertFalse(OdsNumberFormat.toDataStyles("\"[Red]\"0", "N9").styles?.last?.children.contains { $0.name == "style:text-properties" } ?? true)
        XCTAssertEqual(OdsNumberFormat.toDataStyles("\"[$X-407]\"0.00", "N9").styles?.last?.name, "number:number-style")
        for code in ["0\\/0", "#\"/\"#"] {
            let styles = try XCTUnwrap(OdsNumberFormat.toDataStyles(code, "N9").styles, code)
            let back = try XCTUnwrap(OdsNumberFormat.toExcel(styles.last!) { name in styles.first { $0.attribute("style:name") == name } })
            for value in [1234.567, -1234.567, 0, 0.125, 45000.75, 1.5, 123456789] {
                XCTAssertEqual(CellFormatter.format(.number(value), back, german), CellFormatter.format(.number(value), code, german), "\(code) → \(back)")
            }
        }
        XCTAssertEqual(CellFormatter.format(.number(1234), "0\\/0", german), "123/4")
        for (code, problem) in [("00.00.00", "second decimal point"), ("0.", "decimal point without decimals"), ("0/0", "padded with zeros"), ("# 0/00", "padded with zeros")] {
            XCTAssertTrue(OdsNumberFormat.toDataStyles(code, "N9").problem?.contains(problem) ?? false, code)
        }
        XCTAssertEqual(CellFormatter.format(.number(1234.567), "# ?/100", Locale(identifier: "de_DE")), "1234 57/100")
        for (code, problem) in [("##0.0E+0", "engineering"), ("[Color12]0", "indexed colour"), ("0;-0;0;@", "text section")] {
            XCTAssertTrue(OdsNumberFormat.toDataStyles(code, "N9").problem?.contains(problem) ?? false, code)
        }
    }

    func testWritesImagesAndPageSetup() throws {
        let png: [UInt8] = Array(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP4z8DwHwQZGBgAJPIF+08CpZgAAAAASUVORK5CYII=")!)
        let workbook = Workbook()
        let sheet = try workbook.addWorksheet("My Sheet")
        for row in 1...5 { try sheet.cell(row: row, column: 1).setValue(.number(Double(row))) }
        sheet.images.append(try WorksheetImage(png, at: CellAddress(row: 2, column: 3), widthPixels: 80, heightPixels: 40, alternativeText: "Logo"))
        sheet.images.append(try WorksheetImage(png, at: CellAddress(row: 7, column: 1)))
        sheet.pageSetup = SheetPageSetup(
            orientation: .landscape, paperSize: .letter, fitToPagesWide: 1, fitToPagesTall: 0,
            margins: try PageMargins(top: try Length(centimeters: 1), right: try Length(centimeters: 2), bottom: try Length(centimeters: 3), left: try Length(centimeters: 4)),
            printArea: try CellRange("A1:D20"), repeatRows: 2...3)
        try workbook.addWorksheet("Plain").cell("A1").setValue(.text("x"))
        var bytes: [UInt8] = []
        let result = try OdsWorkbookWriter.write(workbook, to: &bytes)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        XCTAssertTrue(try DocumentValidator.validate(bytes).isValid)
        let content = try part(bytes, "content.xml")
        for expected in [
            "table:print-ranges=\"'My Sheet'.A1:'My Sheet'.D20\"", "<table:table-header-rows>",
            "svg:width=\"60pt\"", "<svg:desc>Logo</svg:desc>", "draw:name=\"Image 2\"",
        ] {
            XCTAssertTrue(content.contains(expected), "missing \(expected)")
        }
        let styles = try part(bytes, "styles.xml")
        for expected in [
            "fo:page-width=\"792pt\"", "style:print-orientation=\"landscape\"", "style:scale-to-X=\"1\"",
            "fo:margin-left=\"113.386pt\"", "fo:page-width=\"595.276pt\"", "<style:header style:display=\"false\" />",
        ] {
            XCTAssertTrue(styles.contains(expected), "missing \(expected)")
        }
        XCTAssertNotNil(try ZipReader(bytes).read("Pictures/image1.png"))
        XCTAssertFalse(content.contains("Pictures/image2.png"), "equal image data share one picture")
    }

    /// Audit 6, W1–W3: geometry is checked as for XLSX, one image may be placed twice, large merges stay small.
    func testWritesEdgeCases() throws {
        func write(_ workbook: Workbook) throws -> [UInt8] {
            var bytes: [UInt8] = []
            try OdsWorkbookWriter.write(workbook, to: &bytes)
            return bytes
        }
        // Audit 6, nit: a font name with an apostrophe stays one CSS string.
        let apostrophe = Workbook()
        let apostropheSheet = try apostrophe.addWorksheet("S")
        try apostropheSheet.cell("A1").setValue(.text("x"))
        try apostropheSheet.cell("A1").style = CellStyle(font: CellFont(name: "Jane's Hand"))
        let apostropheBytes = try write(apostrophe)
        XCTAssertTrue(try DocumentValidator.validate(apostropheBytes).isValid)
        XCTAssertTrue(try part(apostropheBytes, "content.xml").contains("svg:font-family=\"&quot;Jane's Hand&quot;\""))
        XCTAssertEqual(try OdsWorkbookReader.read(apostropheBytes)["S"]?.cell("A1").style.font.name, "Jane's Hand")

        let changes: [(String, (Worksheet) -> Void)] = [
            ("width -3", { $0.columnWidths[1] = -3 }), ("width NaN", { $0.columnWidths[1] = .nan }), ("width 256", { $0.columnWidths[1] = 256 }),
            ("column 0", { $0.columnWidths[0] = 10 }), ("column 16385", { $0.columnWidths[16385] = 10 }), ("height -5", { $0.rowHeights[1] = -5 }),
            ("height NaN", { $0.rowHeights[1] = .nan }), ("height 410", { $0.rowHeights[1] = 410 }), ("row 0", { $0.rowHeights[0] = 10 }),
            ("row 1048577", { $0.rowHeights[1_048_577] = 10 }),
        ]
        for (what, change) in changes {
            let workbook = Workbook()
            change(try workbook.addWorksheet("S"))
            XCTAssertThrowsError(try write(workbook), what)
        }

        let hidden = Workbook()
        let hiddenSheet = try hidden.addWorksheet("S")
        try hiddenSheet.cell("A1").setValue(.number(1))
        try hiddenSheet.cell("A3").setValue(.number(3))
        hiddenSheet.rowHeights[2] = 0
        hiddenSheet.columnWidths[2] = 0
        let hiddenBytes = try write(hidden)
        XCTAssertTrue(try DocumentValidator.validate(hiddenBytes).isValid)
        XCTAssertEqual(try OdsWorkbookReader.read(hiddenBytes)["S"]?.rowHeights[2], 0)

        let png: [UInt8] = Array(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP4z8DwHwQZGBgAJPIF+08CpZgAAAAASUVORK5CYII=")!)
        let logo = try WorksheetImage(png, at: CellAddress(row: 2, column: 2))
        let shared = Workbook()
        try shared.addWorksheet("A").images.append(logo)
        let second = try shared.addWorksheet("B")
        second.images.append(logo)
        second.images.append(logo)
        let sharedBytes = try write(shared)
        XCTAssertTrue(try DocumentValidator.validate(sharedBytes).isValid)
        XCTAssertEqual(try ZipReader(sharedBytes).allEntries.filter { $0.name.hasPrefix("Pictures/") }.count, 1)
        let content = try part(sharedBytes, "content.xml")
        XCTAssertTrue(content.contains("draw:name=\"Image 3\""), "three frames with their own names")
        XCTAssertEqual(try OdsWorkbookReader.read(sharedBytes)["B"]?.images.count, 2)

        for area in ["A1:XFD2000", "A1:XFD1048576", "B2:C3"] {
            let merged = Workbook()
            let sheet = try merged.addWorksheet("M")
            try sheet.cell("A1").setValue(.text("top"))
            try sheet.cell("D5").setValue(.number(5))
            try sheet.merge(area)
            let start = Date()
            let bytes = try write(merged)
            XCTAssertLessThan(Date().timeIntervalSince(start), 5, area)
            XCTAssertLessThan(bytes.count, 20_000, area)
            XCTAssertTrue(try DocumentValidator.validate(bytes).isValid, area)
            let back = try XCTUnwrap(try OdsWorkbookReader.read(bytes)["M"])
            XCTAssertEqual(back.mergedRanges.map(\.description), [area])
            XCTAssertEqual(try back.cell("A1").value, .text("top"))
        }
    }

    /// The sample with formulas, a sheet of number formats and a sheet with images and the page setup.
    private func everything() throws -> Workbook {
        let workbook = try Self.sample()
        for (reference, formula) in [("B1", "A1*2"), ("C1", "SUM(A1:B1)"), ("D1", "'Costs 2026'!A2+1"), ("E1", "IF(A1>0,\"pos\",\"neg\")"), ("F1", "CONCAT(\"a\",\"b\")")] {
            try workbook["Second"]!.cell(reference).formula = formula
        }
        let codes = ["0", "0.00", "#,##0", "#,##0.00", "#,##0.00;[Red]-#,##0.00", "#,##0.00;(#,##0.00);\"-\"", "0%", "0.0%", "0.00E+00", "# ?/?", "?/?", "# ?/8", "000-00-0000", "#,##0,", "[$€-407] #,##0.00", "#,##0.00 [$€-407]", "[>=100]\"big \"0;[<0]\"neg \"0;\"small \"0", "d.m.yyyy", "dd.mm.yyyy hh:mm", "dddd, d. mmmm yyyy", "mmm yy", "h:mm AM/PM", "[h]:mm:ss", "mm:ss.0", "@", "\"Nr. \"@", "General", "0.0#", "#.00", "0.00\" kg\"", "yyyy-mm-dd"]
        let formats = try workbook.addWorksheet("Formats")
        for (row, code) in codes.enumerated() {
            for (column, number) in [1234.567, -1234.567, 45000.75].enumerated() {
                let cell = try formats.cell(row: row + 1, column: column + 1)
                try cell.setValue(code.contains("@") ? .text("text") : .number(number))
                cell.style = CellStyle(numberFormat: code)
            }
        }
        let png: [UInt8] = Array(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP4z8DwHwQZGBgAJPIF+08CpZgAAAAASUVORK5CYII=")!)
        let page = try workbook.addWorksheet("My Sheet")
        for row in 1...5 { try page.cell(row: row, column: 1).setValue(.number(Double(row))) }
        page.images.append(try WorksheetImage(png, at: CellAddress(row: 2, column: 3), widthPixels: 80, heightPixels: 40, alternativeText: "Logo"))
        page.pageSetup = SheetPageSetup(
            orientation: .landscape, paperSize: .letter, fitToPagesWide: 1, fitToPagesTall: 0,
            margins: try PageMargins(top: try Length(centimeters: 1), right: try Length(centimeters: 2), bottom: try Length(centimeters: 3), left: try Length(centimeters: 4)),
            printArea: try CellRange("A1:D20"), repeatRows: 2...3)
        return workbook
    }

    func testReadsWhatItWrites() throws {
        let workbook = try everything()
        var bytes: [UInt8] = []
        try OdsWorkbookWriter.write(workbook, to: &bytes)
        let read = try OdsWorkbookReader.read(bytes)
        let german = Locale(identifier: "de_DE")
        XCTAssertEqual(read.worksheets.map(\.name), workbook.worksheets.map(\.name))
        for sheet in workbook.worksheets {
            let other = try XCTUnwrap(read[sheet.name])
            for cell in sheet.cells {
                let back = other.cell(cell.address)
                let place = "\(sheet.name)!\(cell.reference)"
                XCTAssertEqual(back.formula, cell.formula?.replacingOccurrences(of: "_xlfn.", with: ""), place)
                if cell.formula == nil {
                    XCTAssertEqual(back.value, cell.value, place)
                    XCTAssertEqual(CellFormatter.format(back.value, back.style.numberFormat, german), CellFormatter.format(cell.value, cell.style.numberFormat, german), place)
                }
                var style = cell.style
                style.numberFormat = nil
                if style.indent > 0 && style.horizontalAlignment == .general { style.horizontalAlignment = .left }
                var backStyle = back.style
                backStyle.numberFormat = nil
                XCTAssertEqual(backStyle, style, place)
            }
            XCTAssertEqual(other.mergedRanges, sheet.mergedRanges)
            for (column, width) in sheet.columnWidths { XCTAssertEqual(other.columnWidths[column] ?? 0, width, accuracy: 0.02) }
            XCTAssertEqual(other.rowHeights, sheet.rowHeights)
            XCTAssertEqual(other.images.map(\.alternativeText), sheet.images.map(\.alternativeText))
            XCTAssertEqual(other.images.map(\.data), sheet.images.map(\.data))
            XCTAssertEqual(other.pageSetup.printArea, sheet.pageSetup.printArea)
            XCTAssertEqual(other.pageSetup.repeatRows, sheet.pageSetup.repeatRows)
            XCTAssertEqual(other.pageSetup.orientation, sheet.pageSetup.orientation)
            XCTAssertEqual(other.pageSetup.paperSize, sheet.pageSetup.paperSize)
        }
    }

    func testReadsTolerantly() throws {
        let content = """
            <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0">
            <office:automatic-styles><style:style style:name="ce1" style:family="table-cell"><style:table-cell-properties fo:background-color="#ff0000"/></style:style></office:automatic-styles>
            <office:body><office:spreadsheet><table:table table:name="T"><table:table-column table:number-columns-repeated="16384"/>
            <table:table-row><table:table-cell office:value-type="float" office:value="1"/><table:table-cell table:number-columns-repeated="16383"/></table:table-row>
            <table:table-row table:number-rows-repeated="3"><table:table-cell office:value-type="string"><text:p>  a <text:span>b</text:span>  c<text:s text:c="2"/>d</text:p><text:p>x</text:p></table:table-cell><table:table-cell table:style-name="ce1" table:number-columns-repeated="16383"/></table:table-row>
            <table:table-row table:number-rows-repeated="1048572"><table:table-cell table:number-columns-repeated="16384"/></table:table-row>
            </table:table></office:spreadsheet></office:body></office:document-content>
            """
        let writer = ZipWriter()
        _ = try writer.add("mimetype", Array("application/vnd.oasis.opendocument.spreadsheet".utf8), store: true)
        _ = try writer.add("content.xml", Array(content.utf8))
        let sheet = try XCTUnwrap(try OdsWorkbookReader.read(writer.finalize())["T"])
        XCTAssertEqual(sheet.cells.filter { $0.value != nil }.count, 4)
        XCTAssertEqual(try sheet.cell("A2").value, .text("a b c  d\nx"))
        XCTAssertEqual(try sheet.cell("A4").value, .text("a b c  d\nx"))
        XCTAssertFalse(sheet.cells.contains { $0.address.column > 1 })
        XCTAssertThrowsError(try OdsWorkbookReader.read([1, 2, 3]))
    }

    /// An ODS package with one table "T" of these rows (and columns) and these automatic styles.
    private static func sheet(_ rows: String, styles: String = "") throws -> [UInt8] {
        let content = """
            <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:number="urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0">
            <office:automatic-styles>\(styles)</office:automatic-styles>
            <office:body><office:spreadsheet><table:table table:name="T">\(rows)</table:table></office:spreadsheet></office:body></office:document-content>
            """
        let writer = ZipWriter()
        _ = try writer.add("mimetype", Array("application/vnd.oasis.opendocument.spreadsheet".utf8), store: true)
        _ = try writer.add("content.xml", Array(content.utf8))
        return try writer.finalize()
    }

    /// Small hostile files (audit 6, R1–R4) are refused or read within bounds, quickly and with little memory.
    func testResistsHostileFiles() throws {
        func timed<T>(_ what: String, _ body: () throws -> T) rethrows -> T {
            let start = Date()
            // Generous for a debug build on a slow CI runner (11 s on a Raspberry Pi); unbounded repeats run for minutes.
            defer { XCTAssertLessThan(Date().timeIntervalSince(start), 60, what) }
            return try body()
        }
        // A formatted column A, as LibreOffice writes it, is not expanded and not refused.
        let column = try timed("formatted column") { try XCTUnwrap(try OdsWorkbookReader.read(Self.sheet("""
            <table:table-row><table:table-cell office:value-type="float" office:value="1"/></table:table-row>
            <table:table-row table:number-rows-repeated="1048575"><table:table-cell table:style-name="ce1"/><table:table-cell table:number-columns-repeated="16383"/></table:table-row>
            """, styles: ##"<style:style style:name="ce1" style:family="table-cell"><style:table-cell-properties fo:background-color="#ff0000"/></style:style>"##))["T"]) }
        XCTAssertEqual(column.cells.count, 1)
        // R1: a content row repeated to the sheet's end with a value repeated to the last column.
        try timed("repeated rows and cells") {
            XCTAssertThrowsError(try OdsWorkbookReader.read(Self.sheet(#"<table:table-row table:number-rows-repeated="1048576"><table:table-cell office:value-type="float" office:value="1" table:number-columns-repeated="16384"/></table:table-row>"#)))
        }
        // R1: counts that would overflow do not wrap around to row 1.
        let wrapped = try XCTUnwrap(try OdsWorkbookReader.read(Self.sheet("""
            <table:table-column table:number-columns-repeated="2147483647"/><table:table-column table:number-columns-repeated="2147483647"/>
            <table:table-row><table:table-cell office:value-type="string"><text:p>first</text:p></table:table-cell></table:table-row>
            <table:table-row table:number-rows-repeated="2147483647"><table:table-cell/></table:table-row>
            <table:table-row table:number-rows-repeated="2147483647"><table:table-cell/></table:table-row>
            <table:table-row><table:table-cell office:value-type="string"><text:p>OVERWRITTEN</text:p></table:table-cell></table:table-row>
            """))["T"])
        XCTAssertEqual(try wrapped.cell("A1").value, .text("first"))
        XCTAssertEqual(wrapped.cells.count, 1)
        // R2: a billion digits in a number style.
        let digits = try timed("a billion digits") { try XCTUnwrap(try OdsWorkbookReader.read(Self.sheet(
            #"<table:table-row><table:table-cell table:style-name="ce1" office:value-type="float" office:value="1"/></table:table-row>"#,
            styles: #"<number:number-style style:name="N1"><number:number number:min-integer-digits="1000000000" number:decimal-places="1000000000" number:grouping="true"/></number:number-style><style:style style:name="ce1" style:family="table-cell" style:data-style-name="N1"/>"#))["T"]) }
        XCTAssertLessThan(try digits.cell("A1").style.numberFormat?.count ?? 0, 200)
        // R3: 400 × 10 million spaces in one cell.
        try timed("4 billion spaces") {
            XCTAssertThrowsError(try OdsWorkbookReader.read(Self.sheet(#"<table:table-row><table:table-cell office:value-type="string"><text:p>"# + String(repeating: #"<text:s text:c="10000000"/>"#, count: 400) + "</text:p></table:table-cell></table:table-row>")))
        }
        // Audit 6, nits: NaN and infinities drop the value, not the file; lengths that overflow are no lengths.
        let odd = try XCTUnwrap(try OdsWorkbookReader.read(Self.sheet("""
            <table:table-column table:style-name="co1"/>
            <table:table-row><table:table-cell office:value-type="float" office:value="NaN"/><table:table-cell office:value-type="float" office:value="1e999"/><table:table-cell office:value-type="float" office:value="2"/></table:table-row>
            """, styles: #"<style:style style:name="co1" style:family="table-column"><style:table-column-properties style:column-width="1e308cm"/></style:style>"#))["T"])
        XCTAssertNil(try odd.cell("A1").value)
        XCTAssertNil(try odd.cell("B1").value)
        XCTAssertEqual(try odd.cell("C1").value, .number(2))
        XCTAssertLessThanOrEqual(odd.columnWidths[1] ?? 0, 255)

        // R4: 200 000 _xlfn. prefixes.
        let prefixes = try timed("200 000 prefixes") { try XCTUnwrap(try OdsWorkbookReader.read(Self.sheet(#"<table:table-row><table:table-cell table:formula="of:="# + String(repeating: "_xlfn.", count: 200_000) + #"SUM(1)" office:value-type="float" office:value="1"/></table:table-row>"#))["T"]) }
        XCTAssertEqual(try prefixes.cell("A1").formula, "SUM(1)")
    }

    func testWritesDeterministically() throws {
        var first: [UInt8] = []
        var second: [UInt8] = []
        try OdsWorkbookWriter.write(try Self.sample(), to: &first)
        try OdsWorkbookWriter.write(try Self.sample(), to: &second)
        XCTAssertEqual(first, second)
    }
}
