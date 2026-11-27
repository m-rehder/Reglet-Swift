import XCTest
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf

/// Barcodes (ADR-0023; port of the .NET `BarcodeChecks`): symbol tables, check digits, module layout
/// and writing in the three formats.
final class BarcodeChecks: XCTestCase {
    private func pt(_ value: Double) throws -> Length { try Length(points: value) }

    // The dark modules of a barcode shape (one per module of the given width), without the quiet zone.
    private func bits(_ shape: DrawingShape, _ moduleWidth: Double, _ quiet: Int) throws -> String {
        let total = Int((shape.width.points / moduleWidth).rounded(.toNearestOrEven)) - 2 * quiet
        var bits = [Character](repeating: "0", count: total)
        let steps = try XCTUnwrap(shape.path)
        for i in stride(from: 0, to: steps.count, by: 5) {
            let from = Int((steps[i].x.points / moduleWidth).rounded(.toNearestOrEven)) - quiet
            let to = Int((steps[i + 1].x.points / moduleWidth).rounded(.toNearestOrEven)) - quiet
            for x in from..<to { bits[x] = "1" }
        }
        return String(bits)
    }

    func testCode128Table() {
        let table = Barcode.code128Patterns
        XCTAssertEqual(table.count, 107)
        for i in 0..<106 {
            XCTAssertTrue(table[i].count == 6 && table[i].utf8.reduce(0, { $0 + Int($1) - 48 }) == 11, "symbol \(i)")
        }
        XCTAssertEqual(table[106], "2331112")
        XCTAssertEqual(Set(table).count, 107)
    }

    func testCode128Values() throws {
        func check(_ text: String, _ expected: [Int]) throws {
            let values = try Barcode.code128Values(text)
            let body = Array(values.dropLast(2))
            XCTAssertEqual(body, expected, text)
            var sum = body[0]
            for (i, v) in body.dropFirst().enumerated() { sum += (i + 1) * v }
            XCTAssertEqual(values[values.count - 2], sum % 103)
            XCTAssertEqual(values.last, 106)
        }
        try check("ABC", [104, 33, 34, 35])
        try check("12345678", [105, 12, 34, 56, 78])
        try check("12345", [104, 17, 99, 23, 45])  // odd run: first digit in B, rest in C
        try check("ab12", [104, 65, 66, 17, 18])  // fewer than 4 digits stay in B
        try check("A\tb", [104, 33, 98, 73, 66])  // SHIFT for the control character
        try check("\tA", [103, 73, 33])
        try check("AB1234ab", [104, 33, 34, 99, 12, 34, 100, 65, 66])
    }

    func testEanCheckDigits() throws {
        XCTAssertEqual(try Barcode.eanCheckDigit("400638133393"), 1)
        XCTAssertEqual(try Barcode.eanCheckDigit("003600029145"), 2)
        XCTAssertEqual(try Barcode.eanCheckDigit("9638507"), 4)
    }

    func testEanLayout() throws {
        for (symbology, text, length) in [
            (BarcodeSymbology.ean13, "4006381333931", 13), (.ean13, "400638133393", 13),
            (.ean8, "96385074", 8), (.ean8, "9638507", 8),
        ] {
            let shape = try Barcode.create(symbology, text, moduleWidth: pt(1), height: pt(30), quietZoneModules: 9)
            let b = try bits(shape, 1, 9)
            let half = length / 2
            XCTAssertEqual(b.count, length == 13 ? 95 : 67)
            let chars = Array(b)
            XCTAssertTrue(b.hasPrefix("101") && b.hasSuffix("101"))
            XCTAssertEqual(String(chars[(3 + 7 * half)..<(3 + 7 * half + 5)]), "01010")
            let full = text.count == length ? text : text + String(try Barcode.eanCheckDigit(text))
            let parity = Array(length == 13 ? Barcode.eanParity[Int(full.utf8.first! - 48)] : "LLLL")
            let digits = Array(length == 13 ? String(full.dropFirst()) : full)
            for i in 0..<(length - (length == 13 ? 1 : 0)) {
                let at = i < half ? 3 + 7 * i : 3 + 7 * half + 5 + 7 * (i - half)
                let group = String(chars[at..<(at + 7)])
                let d = Int(String(digits[i]))!
                let expected = i >= half
                    ? String(Barcode.eanL[d].map { $0 == "0" ? Character("1") : Character("0") })
                    : (parity[i] == "L" ? Barcode.eanL[d] : Barcode.eanG[d])
                XCTAssertEqual(group, expected, "EAN-\(length) digit \(i)")
            }
            XCTAssertEqual(shape.altText, text)
            XCTAssertEqual(shape.kind, .freeform)
        }

        let code = try Barcode.create(.code128, "ABC", moduleWidth: pt(1), height: pt(10))
        XCTAssertEqual(code.width.points, Double(11 * 5 + 13 + 20), accuracy: 1e-9)
        XCTAssertEqual(code.height.points, 10, accuracy: 1e-9)
        XCTAssertEqual(code.fill, .black)
    }

    func testQrCapacities() throws {
        // Byte capacity (data codewords minus mode and count bits) of known versions, ISO/IEC 18004 table 7.
        for (version, expected) in [(1, [17, 14, 11, 7]), (10, [271, 213, 151, 119]), (40, [2953, 2331, 1663, 1273])] {
            for level in 0..<4 {
                let bits = QrEncoder.dataCodewords(version, QrErrorCorrection(rawValue: level)!) * 8 - 4 - (version < 10 ? 8 : 16)
                XCTAssertEqual(bits / 8, expected[level], "version \(version) level \(level)")
            }
        }

        for (length, level, size) in [
            (17, QrErrorCorrection.low, 21), (18, .low, 25), (14, .medium, 21), (15, .medium, 25),
            (2953, .low, 177), (1273, .high, 177),
        ] {
            XCTAssertEqual(try QrEncoder.encode(String(repeating: "x", count: length), level).count, size, "\(length) bytes at \(level)")
        }

        XCTAssertTrue(QrEncoder.alignmentPositions(1).isEmpty)
        for (version, expected) in [
            (2, "6,18"), (7, "6,22,38"), (14, "6,26,46,66"), (32, "6,34,60,86,112,138"), (40, "6,30,58,86,114,142,170"),
        ] {
            XCTAssertEqual(QrEncoder.alignmentPositions(version).map(String.init).joined(separator: ","), expected)
        }

        XCTAssertEqual(try QrEncoder.encode("0123456789", .low).count, 21)
        XCTAssertEqual(try QrEncoder.encode("HELLO WORLD", .quartile).count, 21)
        XCTAssertEqual(try QrEncoder.encode("héllo €", .low).count, 21)
    }

    func testQrLayout() throws {
        let grid = try QrEncoder.encode("Reglet", .medium)
        let size = grid.count
        for (cx, cy) in [(3, 3), (size - 4, 3), (3, size - 4)] {
            for dy in -3...3 {
                for dx in -3...3 {
                    XCTAssertEqual(grid[cy + dy][cx + dx], max(abs(dx), abs(dy)) != 2, "finder at \(cx),\(cy)")
                }
            }
        }
        for i in 8..<(size - 8) {
            XCTAssertTrue(grid[6][i] == (i % 2 == 0) && grid[i][6] == (i % 2 == 0), "timing pattern")
        }
        XCTAssertTrue(grid[size - 8][8])

        let shape = try Barcode.create(.qrCode, "Reglet", moduleWidth: pt(2))
        XCTAssertEqual(shape.width.points, Double(size + 8) * 2, accuracy: 1e-9)
        XCTAssertEqual(shape.height.points, shape.width.points, accuracy: 1e-9)
        XCTAssertEqual(shape.altText, "Reglet")
        XCTAssertEqual(try Barcode.create(.qrCode, "x", moduleWidth: pt(2), quietZoneModules: 0).width.points, 42)
    }

    func testRejectsInvalidContent() throws {
        XCTAssertThrowsError(try Barcode.create(.ean13, "12345"))
        XCTAssertThrowsError(try Barcode.create(.ean13, "400638133393A"))
        XCTAssertThrowsError(try Barcode.create(.ean13, "4006381333932"))
        XCTAssertThrowsError(try Barcode.create(.ean8, "123456"))
        XCTAssertThrowsError(try Barcode.create(.code128, ""))
        XCTAssertThrowsError(try Barcode.create(.code128, "ä"))
        XCTAssertThrowsError(try Barcode.create(.code128, "A", moduleWidth: .zero))
        XCTAssertThrowsError(try Barcode.create(.qrCode, ""))
        XCTAssertThrowsError(try Barcode.create(.qrCode, String(repeating: "x", count: 2954), errorCorrection: .low))
    }

    func testWritesAllFormats() throws {
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: [
            try Barcode.create(.code128, "Reglet-0023"),
            try Barcode.create(.ean13, "4006381333931"),
            try Barcode.create(.qrCode, "https://example.org/"),
            Paragraph(inlines: [TextRun(text: "after")]),
        ]))
        var docx: [UInt8] = []
        var odt: [UInt8] = []
        var pdf: [UInt8] = []
        XCTAssertTrue(try DocxDocumentWriter.write(document, to: &docx).warnings.isEmpty)
        XCTAssertTrue(try OdtDocumentWriter.write(document, to: &odt).warnings.isEmpty)
        XCTAssertTrue(try PdfDocumentWriter.write(document, to: &pdf).warnings.isEmpty)
        XCTAssertFalse(pdf.isEmpty)
        for read in [try DocxDocumentReader.read(docx), try OdtDocumentReader.read(odt)] {
            let shapes = read.document.sections[0].blocks.compactMap { $0 as? DrawingShape }
            XCTAssertEqual(shapes.count, 3)
            XCTAssertEqual(shapes.first?.altText, "Reglet-0023")
        }
    }
}
