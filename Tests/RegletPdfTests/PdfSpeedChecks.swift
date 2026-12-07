import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf

/// The shortcuts that make the PDF writer faster give what the slow paths give (as .NET f78e452).
final class PdfSpeedChecks: XCTestCase {
    /// A seeded generator, so every run checks the same values.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testBidiShortcutMatchesTheFullAlgorithm() {
        // Every class the shortcut accepts: letters, European digits and separators, marks, BN, tab, B, spaces, neutrals.
        let pool: [Int] = [0x61, 0x5A, 0xE9, 0x4E2D, 0x30, 0x37, 0x2B, 0x2D, 0x24, 0x25, 0x2C, 0x2E, 0x3A, 0x301, 0xAD,
                           0x200B, 0x200C, 0x09, 0x2029, 0x20, 0xA0, 0x28, 0x29, 0x5B, 0x21, 0x22, 0x2013]
        var random = Seeded(state: 97)
        for _ in 0..<20_000 {
            let text = (0..<Int.random(in: 1...23, using: &random)).map { _ in pool[Int.random(in: 0..<pool.count, using: &random)] }
            let fast = BidiAlgorithm.resolve(text, paragraphLevel: 0)
            let full = BidiAlgorithm.resolveFull(text, paragraphLevel: 0)
            XCTAssertTrue(fast.levels == full.levels && fast.removed == full.removed, "\(text.map { String($0, radix: 16) })")
        }
        XCTAssertEqual(BidiAlgorithm.resolve([0x41, 0x661], paragraphLevel: 0).levels[1], 2, "an Arabic digit takes the full algorithm")
    }

    func testNumbersMatchTheDecimalPath() {
        var random = Seeded(state: 41)
        var values: [Double] = [0.0005, -0.0005, 0.0015, 1.0005, 2.675, 999.9995, -999.9995, 0.12349999999999999, 1e-9, 841.89, 595.276, 123456789.123, 1e20]
        for _ in 0..<200_000 {
            let thousandths = Double(Int.random(in: -2_000_000..<2_000_000, using: &random))
            switch Int.random(in: 0..<4, using: &random) {
            case 0: values.append((Double.random(in: 0..<1, using: &random) - 0.5) * 2000)
            case 1: values.append(thousandths / 1000)
            case 2: values.append((thousandths + 0.5) / 1000)
            default: values.append(thousandths / 1000 + (Double.random(in: 0..<1, using: &random) - 0.5) * 1e-9)
            }
        }
        for decimals in [3, 5] {
            for value in values {
                XCTAssertEqual(PdfFormat.number(value, decimals: decimals), PdfFormat.decimalNumber(value, decimals: decimals), "\(value) with \(decimals)")
            }
        }
    }

    /// The byte scan for drawn images finds what the regular expression it replaced found.
    func testFindsDrawnImagesAsTheExpressionDid() {
        let pattern = try! NSRegularExpression(pattern: #"/((?:Im|Fm)\d+)\s+Do\b"#)
        func expected(_ content: [UInt8]) -> Set<String> {
            let text = String(String.UnicodeScalarView(content.map { Unicode.Scalar($0) }))
            return Set(pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { String(text[Range($0.range(at: 1), in: text)!]) })
        }
        let pieces = ["/Im1 Do\n", "/Fm23  Do ", "/Im4Do", "/Im5 Dox", "/Im Do", "/Img1 Do", "/Im7\tDo", "/Fm8\nDo", "q 1 0 0 1 0 0 cm ",
                      "/Im9 Do", "/Im10 Do\u{00E9}", "BT /F1 12 Tf (Do) Tj ET ", "/Fm11 \u{00A0}Do_", "/IM12 Do ", "/Im13 D", "//Im14 Do "]
        var random = Seeded(state: 5)
        for _ in 0..<5_000 {
            var content: [UInt8] = []
            for _ in 0..<Int.random(in: 0...12, using: &random) {
                if Int.random(in: 0..<5, using: &random) == 0 {
                    content.append(UInt8.random(in: 0...255, using: &random))
                } else {
                    content += Array(pieces[Int.random(in: 0..<pieces.count, using: &random)].unicodeScalars.map { UInt8($0.value) })
                }
            }
            XCTAssertEqual(PdfResourceManager.drawnXObjects(content), expected(content), "\(content)")
        }
    }

    /// A document with a page count is laid out twice; the progress counts its pages, and paged HTML the painted ones.
    func testReportsPages() throws {
        let footer = HeaderFooter(Paragraph(inlines: [TextRun(text: "Page "), PageNumberField(), TextRun(text: " of "), PageCountField()]))
        let rows = try (1...400).map { try TableRow(cells: [TableCell("Row \($0)"), TableCell("Text of row \($0) that is long enough to wrap")]) }
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: [try TableBlock(rows: rows)], footer: footer))
        var reports: [WriteProgress] = []
        var options = PdfWriteOptions()
        options.progress = { reports.append($0) }
        var html: [UInt8] = []
        try PdfDocumentWriter.writeHtml(document, to: &html, options: options)
        let pages = reports.filter { $0.step == "page" }
        let painted = reports.filter { $0.step == "html page" }
        XCTAssertGreaterThan(pages.count, 10)
        XCTAssertEqual(pages.last?.completed, pages.last?.total, "the second pass counts against the first")
        XCTAssertEqual(painted.count, pages.last?.total)
        XCTAssertEqual(painted.last?.completed, painted.last?.total)
    }
}
