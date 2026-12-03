import Foundation
import Reglet
import RegletCore
import RegletOds
import RegletXlsx

/// Examples of Reglet's own gallery (.NET: `examples/Gallery`) that the two upstream suites do not have: a positioned
/// area and an OpenDocument spreadsheet.
enum RegletSamples {
    static func all() throws -> [Example] {
        var spreadsheet = Example(suite: "reglet", name: "open-document-spreadsheet", document: nil)
        spreadsheet.run = openDocumentSpreadsheet
        return [Example(suite: "reglet", name: "positioned-area", document: try formHead()), spreadsheet]
    }

    private static let petrol = Color(r: 0x2B, g: 0xA3, b: 0x9A)

    /// A form head on a fixed grid: the address in the envelope window and boxes placed by hand, with flowing text below.
    private static func formHead() throws -> PortableDocument {
        func mm(_ value: Double) throws -> Length { try Length(millimeters: value) }
        let tight = try ParagraphStyle(spaceAfter: .zero)

        func line(_ text: String, bold: Bool? = nil, size: Double? = nil) throws -> Paragraph {
            Paragraph(try TextRun(text: text, bold: bold, fontSize: try size.map { try Length(points: $0) }), style: tight)
        }

        // A text box at its place in the area: left and top from the area's top left corner, then its size.
        func box(_ left: Double, _ top: Double, _ width: Double, _ height: Double, _ text: Paragraph...) throws -> DrawingShape {
            try DrawingShape(.textBox, width: mm(width), height: mm(height), content: text, offsetX: mm(left), offsetY: mm(top))
        }

        // The area takes exactly 55 mm of the page; nothing in it moves when a text is longer (it is clipped instead).
        let head = try PositionedArea(width: mm(165), height: mm(55), items: [
            // The window of a DIN long envelope: return line and address, 85 mm wide.
            box(0, 0, 85, 4, line("Harbour Design · Am Hafen 7 · 28217 Bremen", size: 7)),
            box(0, 6, 85, 28, line("Northline Publishing Ltd"), line("Attn. Ms Clara Holm"), line("14 Mill Lane"), line("Cambridge CB2 1RX")),

            // Labels and values on a grid at the right, as a pre-printed form has them.
            box(105, 0, 28, 5, line("Order number", size: 8)),
            box(133, 0, 32, 5, line("O-2026-0417", bold: true)),
            box(105, 6, 28, 5, line("Date", size: 8)),
            box(133, 6, 32, 5, line("2 December 2026")),
            box(105, 12, 28, 5, line("Customer", size: 8)),
            box(133, 12, 32, 5, line("10482")),

            // A frame for a stamp and a rule that closes the head.
            DrawingShape(.rectangle, width: mm(60), height: mm(18), outline: petrol, outlineWidth: Length(points: 0.75),
                         offsetX: mm(105), offsetY: mm(22)),
            box(107, 23, 56, 5, line("Received", size: 8)),
            DrawingShape(.line, width: mm(165), height: .zero, outline: petrol, offsetX: .zero, offsetY: mm(50)),
        ], altText: "Form head with the address and the order data")

        return try PortableDocument(DocumentMetadata(title: "Positioned area"), sections: [
            try Section(blocks: [
                head,
                Heading(.level1, TextRun(text: "Order confirmation")),
                Paragraph(TextRun(text: "The head above is one block of fixed height whose boxes are placed by hand. The text below it "
                    + "flows as usual, so a form can mix a fixed grid with tables and paragraphs that grow with the data.")),
                Paragraph(TextRun(text: FillerText.mediumText)),
            ]),
        ])
    }

    /// A quotation with formulas, number formats and a border.
    private static func quotation() throws -> Workbook {
        let workbook = Workbook()
        let sheet = try workbook.addWorksheet("Quotation")
        try sheet.cell("A1").setValue(.text("Quotation Q-2026-117"))
        try sheet.cell("A1").style = CellStyle(font: CellFont(size: 16, bold: true, color: petrol))
        try sheet.merge("A1:E1")

        for (column, header) in ["Item", "Description", "Quantity", "Unit price", "Total"].enumerated() {
            try sheet.cell(row: 3, column: column + 1).setValue(.text(header))
        }

        try sheet.setStyle("A3:E3") { style in
            style.font = CellFont(bold: true, color: Color(r: 255, g: 255, b: 255))
            style.fill = petrol
            style.horizontalAlignment = .center
        }

        let lines: [(item: String, description: String, quantity: Double, price: Double)] = [
            ("A-100", "Monitor arm, double", 4, 89.90),
            ("A-210", "Docking station with three displays and power delivery", 4, 219.00),
            ("C-007", "Installation (hours)", 6, 75.00),
        ]
        for (index, line) in lines.enumerated() {
            let row = 4 + index
            try sheet.cell(row: row, column: 1).setValue(.text(line.item))
            try sheet.cell(row: row, column: 2).setValue(.text(line.description))
            try sheet.cell(row: row, column: 3).setValue(.number(line.quantity))
            try sheet.cell(row: row, column: 4).setValue(.number(line.price))
            try sheet.cell(row: row, column: 5).formula = "PRODUCT(C\(row),D\(row))"
        }

        let last = 3 + lines.count
        try sheet.cell(row: last + 1, column: 4).setValue(.text("Net"))
        try sheet.cell(row: last + 1, column: 5).formula = "SUM(E4:E\(last))"
        try sheet.cell(row: last + 2, column: 4).setValue(.text("VAT 19 %"))
        try sheet.cell(row: last + 2, column: 5).formula = "E\(last + 1)*0.19"
        try sheet.cell(row: last + 3, column: 4).setValue(.text("Total (EUR)"))
        try sheet.cell(row: last + 3, column: 5).formula = "E\(last + 1)+E\(last + 2)"
        try sheet.setStyle("D4:E\(last + 3)") { style in style.numberFormat = "#,##0.00" }
        try sheet.setOutsideBorder("A3:E\(last)", CellBorderLine(.thin))
        sheet.columnWidths[1] = 10
        sheet.columnWidths[2] = 40
        sheet.columnWidths[4] = 12
        sheet.columnWidths[5] = 14
        return workbook
    }

    /// The quotation as an OpenDocument spreadsheet for LibreOffice Calc, and an Excel workbook converted to one.
    private static func openDocumentSpreadsheet(_ output: String) throws -> [String] {
        // One workbook model for both formats; the ODS writer translates the formulas to OpenFormula.
        let path = (output as NSString).appendingPathComponent("reglet-open-document-spreadsheet.ods")
        try OdsWorkbookWriter.write(try quotation(), toFile: path)

        // An existing Excel file becomes an OpenDocument spreadsheet by reading it and writing it again.
        var excel: [UInt8] = []
        try XlsxWorkbookWriter.write(try quotation(), to: &excel)
        let converted = (output as NSString).appendingPathComponent("reglet-open-document-spreadsheet-converted.ods")
        try OdsWorkbookWriter.write(try XlsxWorkbookReader.read(excel), toFile: converted)

        // What was written reads back.
        for file in [path, converted] {
            _ = try OdsWorkbookReader.read([UInt8](try Data(contentsOf: URL(fileURLWithPath: file))))
        }

        return [path, converted]
    }
}
