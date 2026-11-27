enum XlsxConstants {
    static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let drawing = "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing"
    static let drawingMain = "http://schemas.openxmlformats.org/drawingml/2006/main"
    static let officeDocumentType = relationships + "/officeDocument"
    static let worksheetType = relationships + "/worksheet"
    static let stylesType = relationships + "/styles"
    static let sharedStringsType = relationships + "/sharedStrings"
    static let drawingType = relationships + "/drawing"
    static let imageType = relationships + "/image"
    static let themeType = relationships + "/theme"
    static let workbookContentType = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"
    static let worksheetContentType = "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"
    static let stylesContentType = "application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"
    static let sharedStringsContentType = "application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"
    static let drawingContentType = "application/vnd.openxmlformats-officedocument.drawing+xml"
    static let defaultFontName = "Calibri"
    static let defaultFontSize = 11.0
    static let emuPerPixel: Int64 = 9525

    /// The widest digit of the default font (Calibri 11) in pixels at 96 dpi, Excel's unit of column width.
    static let maxDigitWidth = 7.0

    /// The stored column width for a width as Excel shows it (ECMA-376 part 1, 18.3.1.13): the characters plus 5 pixels
    /// of cell padding, in digit widths, truncated to 1/256.
    static func storedWidth(_ displayed: Double) -> Double {
        displayed <= 0 ? 0 : min(255, (((displayed * maxDigitWidth) + 5) / maxDigitWidth * 256).rounded(.towardZero) / 256)
    }

    /// The width Excel shows for a stored width: whole pixels less the padding, in characters to 1/100.
    static func displayedWidth(_ stored: Double) -> Double {
        let pixels = (((256 * stored) + (128.0 / maxDigitWidth).rounded(.towardZero)) / 256 * maxDigitWidth).rounded(.towardZero)
        return max(0, (((pixels - 5) / maxDigitWidth * 100) + 0.5).rounded(.towardZero) / 100)
    }

    /// Excel's built-in number formats by id.
    static let builtInFormats: [Int: String] = [
        1: "0", 2: "0.00", 3: "#,##0", 4: "#,##0.00", 9: "0%", 10: "0.00%", 11: "0.00E+00",
        12: "# ?/?", 13: "# ??/??", 14: "m/d/yyyy", 15: "d-mmm-yy", 16: "d-mmm", 17: "mmm-yy",
        18: "h:mm AM/PM", 19: "h:mm:ss AM/PM", 20: "h:mm", 21: "h:mm:ss", 22: "m/d/yyyy h:mm",
        37: "#,##0 ;(#,##0)", 38: "#,##0 ;[Red](#,##0)", 39: "#,##0.00;(#,##0.00)", 40: "#,##0.00;[Red](#,##0.00)",
        45: "mm:ss", 46: "[h]:mm:ss", 47: "mmss.0", 48: "##0.0E+0", 49: "@",
    ]

    /// A number as .NET's round-trip "R" writes it: integers without a decimal point, exponents as `E`.
    static func number(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        var text = String(value).uppercased()
        if text.hasSuffix(".0") { text.removeLast(2) }
        return text.replacingOccurrences(of: ".0E", with: "E")
    }

    /// The Excel serial number of a date (days since 1899-12-30, UTC).
    static func serial(_ date: Date) -> Double { date.timeIntervalSince1970 / 86_400 + 25_569 }
}

import Foundation
