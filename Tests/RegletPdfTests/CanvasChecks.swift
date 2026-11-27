import Foundation
import XCTest
@testable import RegletCore
@testable import RegletFonts
@testable import RegletPdf

/// PdfCanvas (ADR-0037; port of the .NET `CanvasChecks`): pages drawn at fixed coordinates, text
/// measurement, anchors, image info, inspection, creator.
final class CanvasChecks: XCTestCase {
    private let hallo = PdfCanvasFont("Hallo Sans")

    private func canvas() throws -> PdfCanvas {
        var options = PdfWriteOptions()
        options.fontCollection = try FontCollection.empty
            .add("Hallo Sans", FontFace.load(PdfHalloFont.build()))
            .add("Subset Sans", FontFace.load(PdfSyntheticFont.build(family: "Subset Sans", style: "Regular")))
        return try PdfCanvas(options: options)
    }

    private func write(_ canvas: PdfCanvas) throws -> [UInt8] {
        var output: [UInt8] = []
        try canvas.write(to: &output)
        return output
    }

    /// The `x y Td` moves of the first page.
    private func moves(_ pdf: [UInt8]) throws -> [(x: Double, y: Double)] {
        let content = PdfStreams.decompressEach(pdf).first { $0.contains(" Td") } ?? ""
        let pattern = try NSRegularExpression(pattern: #"(-?[\d.]+) (-?[\d.]+) Td"#)
        return pattern.matches(in: content, range: NSRange(content.startIndex..., in: content)).map { match in
            (Double(content[Range(match.range(at: 1), in: content)!])!, Double(content[Range(match.range(at: 2), in: content)!])!)
        }
    }

    func testDrawsExtractableTextWithEmbeddedFont() throws {
        let canvas = try canvas()
        let first = canvas.addPage(.a3, orientation: .landscape)
        try first.drawRectangle(x: 0, y: 0, width: 120, height: 20, fill: try Color(hex: "#DCDCDC"), stroke: .black, strokeWidth: 0.5)
        try first.drawLine(x1: 0, y1: 20, x2: 120, y2: 20, width: 0.5)
        try first.drawText("Hallo", font: hallo, size: 8, x: 2, y: 10, anchor: .centerLeft)
        try first.drawText("AB", font: PdfCanvasFont("Subset Sans", bold: true), size: 8, x: 2, y: 40)
        try canvas.addPage(.a4).drawText("Hallo", font: hallo, size: 8, x: 10, y: 10)
        let pdf = try write(canvas)

        let texts = try PdfDocumentReader.readPageTexts(pdf)
        XCTAssertEqual(texts.count, 2)
        XCTAssertTrue(texts[0].contains("Hallo"), texts[0])

        let inspection = try PdfInspection.read(pdf)
        XCTAssertEqual(inspection.pages.count, 2)
        XCTAssertEqual(inspection.pages[0].width, 1190.55, accuracy: 0.1, "A3 landscape is 420 x 297 mm")
        XCTAssertEqual(inspection.pages[0].height, 841.89, accuracy: 0.1)
        let fonts = inspection.pages[0].fonts
        XCTAssertEqual(fonts.count, 2, "only the drawn fonts are in the file: \(fonts)")
        XCTAssertTrue(fonts.allSatisfy(\.isEmbedded), "\(fonts)")
        let subsetName = try FontFace.load(PdfSyntheticFont.build(family: "Subset Sans", style: "Regular")).postScriptName
        XCTAssertTrue(fonts.contains { $0.isSubset && $0.baseName == subsetName }, "a subset font is reported without its prefix: \(fonts)")
    }

    func testAnchorsAndMeasurementPlaceTextExactly() throws {
        let canvas = try canvas()
        let page = canvas.addPage(.a4)
        // The synthetic font: 1000 units per em, ascender 800, descender 200.
        try page.drawText("Hallo", font: hallo, size: 10, x: 50, y: 100, anchor: .topLeft)
        try page.drawText("Hallo", font: hallo, size: 10, x: 50, y: 100, anchor: .centerLeft)
        try page.drawText("Hallo", font: hallo, size: 10, x: 50, y: 100, anchor: .baselineLeft)
        try page.drawText("Hallo", font: hallo, size: 10, x: 300, y: 100, anchor: .baselineRight)
        let width = canvas.measureText("Hallo", font: hallo, size: 10)
        XCTAssertGreaterThan(width, 0)
        XCTAssertEqual(width, page.measureText("Hallo", font: hallo, size: 10), accuracy: 1e-9)

        let moves = try moves(try write(canvas))
        XCTAssertEqual(moves.count, 4, "\(moves)")
        guard moves.count == 4 else { return }
        XCTAssertEqual(moves[0].y, page.height - 108, accuracy: 0.01, "TopLeft: the baseline lies one ascender below the point")
        XCTAssertEqual(moves[1].y, page.height - 103, accuracy: 0.01, "CenterLeft: (ascender - descender) / 2 below the point")
        XCTAssertEqual(moves[2].y, page.height - 100, accuracy: 0.01, "BaselineLeft: on the point")
        XCTAssertEqual(moves[3].x + width, 300, accuracy: 0.01, "right-aligned text ends at the point")
    }

    func testEmbedsTheSameImageOnce() throws {
        let canvas = try canvas()
        let png = TestPng.rgb(40, 20)
        let page = canvas.addPage(.a4)
        try page.drawImage(png, x: 10, y: 10, width: 100, height: 50)
        try page.drawImage(Array(png), x: 10, y: 100, width: 40, height: 20)
        try canvas.addPage(.a4).drawImage(png, x: 0, y: 0, width: 10, height: 10)
        let pdf = try write(canvas)
        XCTAssertEqual(String(decoding: pdf, as: Unicode.ASCII.self).components(separatedBy: "/Subtype /Image").count - 1, 1,
                       "equal bytes are embedded once")

        let inspection = try PdfInspection.read(pdf)
        XCTAssertEqual(inspection.pages.map(\.images.count), [1, 1])
        XCTAssertEqual(inspection.pages[0].images, [PdfInspectedImage(pixelWidth: 40, pixelHeight: 20)])
    }

    func testRestoresTheOrigin() throws {
        let canvas = try canvas()
        let page = canvas.addPage(.a4)
        try page.translate(dx: 20, dy: 30)
        page.saveState()
        try page.translate(dx: 100, dy: 100)
        try page.restoreState()
        try page.drawText("Hallo", font: hallo, size: 10, x: 0, y: 0)
        let move = try XCTUnwrap(try moves(try write(canvas)).first)
        XCTAssertEqual(move.x, 20, accuracy: 0.01)
        XCTAssertEqual(move.y, page.height - 30, accuracy: 0.01)
        XCTAssertThrowsError(try page.restoreState(), "restoreState without saveState is rejected")
        XCTAssertThrowsError(try write(try PdfCanvas()), "a canvas without pages is rejected")
    }

    func testRejectsInvalidValues() throws {
        let page = try canvas().addPage(.a4)
        XCTAssertThrowsError(try page.drawText("x", font: hallo, size: 0, x: 0, y: 0))
        XCTAssertThrowsError(try page.drawText("x", font: hallo, size: 10, x: .nan, y: 0))
        XCTAssertThrowsError(try page.drawLine(x1: 0, y1: 0, x2: .infinity, y2: 0))
        XCTAssertThrowsError(try page.drawRectangle(x: 0, y: 0, width: 1, height: 1, strokeWidth: -1))
        XCTAssertThrowsError(try page.drawImage([1, 2, 3], x: 0, y: 0, width: 1, height: 1))
        XCTAssertThrowsError(try page.translate(dx: .nan, dy: 0))
    }

    func testExposesFontMetrics() throws {
        let face = try FontFace.load(PdfHalloFont.build())
        XCTAssertEqual([face.unitsPerEm, face.ascent, face.descent, face.lineGap], [1000, 800, 200, 0])
    }

    func testReadsImageInfo() throws {
        let png = try ImageInfo.read(TestPng.rgb(7, 3))
        XCTAssertEqual(png.mediaType, .png)
        XCTAssertEqual(png.pixelWidth, 7)
        XCTAssertEqual(png.pixelHeight, 3)
        XCTAssertNil(png.dpiX)
        XCTAssertThrowsError(try ImageInfo.read([1, 2, 3]))
    }

    func testWritesCreator() throws {
        let canvas = try canvas()
        canvas.metadata = DocumentMetadata(title: "Sheet", creator: "Planning tool 26.11")
        canvas.addPage(.a4)
        let pdf = try write(canvas)
        let text = String(decoding: pdf, as: Unicode.ASCII.self)
        XCTAssertTrue(text.contains("/Creator (Planning tool 26.11)"))
        XCTAssertTrue(text.contains("<xmp:CreatorTool>Planning tool 26.11</xmp:CreatorTool>"))
        XCTAssertEqual(try PdfDocumentReader.read(pdf).document.metadata.creator, "Planning tool 26.11")
    }
}

/// A red RGB PNG of the given size.
enum TestPng {
    static func rgb(_ width: Int, _ height: Int) -> [UInt8] {
        func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
            let length = UInt32(data.count)
            var bytes = [UInt8(length >> 24), UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)]
            bytes += Array(type.utf8) + data
            return bytes + [0, 0, 0, 0]  // the CRC is not checked
        }
        var ihdr = [UInt8](repeating: 0, count: 13)
        ihdr[0...3] = [UInt8((width >> 24) & 0xFF), UInt8((width >> 16) & 0xFF), UInt8((width >> 8) & 0xFF), UInt8(width & 0xFF)]
        ihdr[4...7] = [UInt8((height >> 24) & 0xFF), UInt8((height >> 16) & 0xFF), UInt8((height >> 8) & 0xFF), UInt8(height & 0xFF)]
        ihdr[8] = 8
        ihdr[9] = 2
        var raw: [UInt8] = []
        for _ in 0..<height { raw.append(0); for _ in 0..<width { raw += [255, 0, 0] } }
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        return png + chunk("IHDR", ihdr) + chunk("IDAT", try! PdfStreamCompressor.compress(raw)) + chunk("IEND", [])
    }
}
