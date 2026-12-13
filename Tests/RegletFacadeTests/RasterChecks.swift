import Foundation
import XCTest
@testable import RegletCore
@testable import RegletImaging
@testable import RegletPdf
import RegletFonts

/// PDF pages as PNG (ADR-0053 phase 7a), port of the .NET `RasterChecks`: fills, rules, strokes, dashes, clipping,
/// forms, annotations, colours and opacity on hand-made pages; limits and damaged files. `REGLET_PDFTOPPM=<pdftoppm>`
/// compares a page with poppler; `RASTER_CORPUS=<directory>` compares every page of each `.pdf` there with the
/// `<file>.raster-<page>.png` Reglet .NET drew at 50 dpi.
final class RasterChecks: XCTestCase {
    /// A page 100 × 100 units drawn at 72 dpi: one pixel a unit, y counted from the top.
    struct Picture {
        let image: PdfPageImage
        let samples: [UInt8]

        init(_ image: PdfPageImage) throws {
            self.image = image
            samples = try PdfPngDecoder.decode(image.png).samples
        }

        subscript(x: Int, y: Int) -> (Int, Int, Int) {
            let at = (y * image.width + x) * 3
            return (Int(samples[at]), Int(samples[at + 1]), Int(samples[at + 2]))
        }

        func has(_ x: Int, _ y: Int, _ r: Int, _ g: Int, _ b: Int, _ tolerance: Int = 2) -> Bool {
            let (pr, pg, pb) = self[x, y]
            return abs(pr - r) <= tolerance && abs(pg - g) <= tolerance && abs(pb - b) <= tolerance
        }
    }

    func draw(_ content: String, _ pageExtra: String = "", _ extra: [String] = [], resolution: Double = 72) throws -> Picture {
        try Picture(PdfRasterizer.renderPage(page(content, pageExtra, extra), pageNumber: 1, options: PdfRasterOptions(resolution: resolution)))
    }

    /// One page 100 × 100 with the content as object 4; further objects from 5 on.
    func page(_ content: String, _ pageExtra: String = "", _ extra: [String] = []) -> [UInt8] {
        pdf([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Contents 4 0 R \(pageExtra) >>",
            stream(content),
        ] + extra)
    }

    func stream(_ content: String, _ dictionary: String = "") -> String {
        "<< /Length \(content.unicodeScalars.count) \(dictionary) >>\nstream\n\(content)\nendstream"
    }

    func pdf(_ objects: [String]) -> [UInt8] {
        var text = "%PDF-1.7\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(text.unicodeScalars.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }

        let xref = text.unicodeScalars.count
        text += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { text += String(format: "%010d", offset) + " 00000 n \n" }
        text += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }
    }

    func testFillsAndRules() throws {
        // PDF y counts up: the square 10..60 is the pixels 10..59 across and 40..89 down.
        let square = try draw("1 0 0 rg 10 10 50 50 re f")
        XCTAssertTrue(square.has(30, 60, 255, 0, 0) && square.has(5, 60, 255, 255, 255) && square.has(30, 30, 255, 255, 255), "a filled square")
        XCTAssertTrue(square.image.width == 100 && square.image.height == 100, "one pixel a unit at 72 dpi")

        // Half a pixel covered is half the colour; a filled rectangle's edges are rounded to the pixels instead (poppler's
        // stroke adjustment on the page: 10.5 to 11, 90.7 to 91).
        let half = try draw("0 g 10.5 10 m 60 10 l 60 60 l 10.5 60 l 10.5 30 l h f")
        XCTAssertTrue(half.has(10, 60, 128, 128, 128, 3) && half.has(11, 60, 0, 0, 0), "anti-aliased edge \(half[10, 60])")
        let snapped = try draw("0 g 10.5 10 50 50 re f 70.3 10 20.4 50.6 re f")
        XCTAssertTrue(snapped.has(10, 60, 255, 255, 255) && snapped.has(11, 60, 0, 0, 0) && snapped.has(69, 60, 255, 255, 255) && snapped.has(70, 60, 0, 0, 0)
            && snapped.has(90, 60, 0, 0, 0) && snapped.has(91, 60, 255, 255, 255) && snapped.has(80, 38, 255, 255, 255) && snapped.has(80, 39, 0, 0, 0), "a filled rectangle on whole pixels")

        // Two squares turning the same way: non-zero fills the inner one, even-odd leaves it out.
        let rings = "10 10 80 80 re 30 30 40 40 re"
        XCTAssertTrue(try draw("0 0 1 rg \(rings) f").has(50, 50, 0, 0, 255), "non-zero")
        let evenOdd = try draw("0 0 1 rg \(rings) f*")
        XCTAssertTrue(evenOdd.has(50, 50, 255, 255, 255) && evenOdd.has(20, 50, 0, 0, 255), "even-odd")

        // Curves: a circle of radius 40 by four Béziers.
        let circle = try draw("0 g 90 50 m 90 72.09 72.09 90 50 90 c 27.91 90 10 72.09 10 50 c 10 27.91 27.91 10 50 10 c 72.09 10 90 27.91 90 50 c f")
        XCTAssertTrue(circle.has(50, 50, 0, 0, 0) && circle.has(15, 15, 255, 255, 255) && circle.has(12, 50, 0, 0, 0), "a circle")

        // Colours: CMYK black and cyan (the press inks poppler shows), grey, an indexed space, constant opacity.
        XCTAssertTrue(try draw("0 0 0 1 k 0 0 100 100 re f").has(50, 50, 35, 31, 32, 1), "CMYK black")
        XCTAssertTrue(try draw("1 0 0 0 k 0 0 100 100 re f").has(50, 50, 0, 173, 239, 1), "CMYK cyan")
        XCTAssertTrue(try draw("0.5 g 0 0 100 100 re f").has(50, 50, 128, 128, 128, 1), "grey")
        XCTAssertTrue(
            try draw("/I cs 1 scn 0 0 100 100 re f", "/Resources << /ColorSpace << /I [/Indexed /DeviceRGB 1 <FF000000FF00>] >> >>").has(50, 50, 0, 255, 0),
            "indexed")
        XCTAssertTrue(
            try draw("/A gs 1 0 0 rg 0 0 100 100 re f", "/Resources << /ExtGState << /A << /ca 0.5 >> >> >>").has(50, 50, 255, 128, 128, 1),
            "opacity")
    }

    func testStrokesCapsJoinsAndDashes() throws {
        // A line 4 wide along y = 50: rows 48 and 49 above, 50 and 51 below.
        let line = try draw("0 0 1 RG 4 w 20 50 m 80 50 l S")
        XCTAssertTrue(line.has(50, 49, 0, 0, 255) && line.has(50, 51, 0, 0, 255) && line.has(50, 46, 255, 255, 255) && line.has(50, 53, 255, 255, 255), "line width")
        XCTAssertTrue(line.has(18, 50, 255, 255, 255), "a butt cap ends at the point")
        XCTAssertTrue(try draw("0 0 1 RG 4 w 1 J 20 50 m 80 50 l S").has(19, 50, 0, 0, 255), "a round cap")
        XCTAssertTrue(try draw("0 0 1 RG 4 w 2 J 20 50 m 80 50 l S").has(18, 49, 0, 0, 255), "a square cap")

        // Joins at a right angle: the miter fills the outer corner, the bevel cuts it.
        let miter = try draw("0 G 10 w 0 j 20 20 m 20 80 l 80 80 l S")
        let bevel = try draw("0 G 10 w 2 j 20 20 m 20 80 l 80 80 l S")
        let round = try draw("0 G 10 w 1 j 20 20 m 20 80 l 80 80 l S")
        XCTAssertTrue(
            miter.has(16, 16, 0, 0, 0) && bevel.has(16, 16, 255, 255, 255) && round.has(15, 15, 255, 255, 255) && round.has(18, 18, 0, 0, 0),
            "joins \(miter[16, 16]) \(bevel[16, 16]) \(round[15, 15]) \(round[18, 18])")

        // A miter beyond the limit is beveled.
        XCTAssertTrue(try draw("0 G 10 w 1.2 M 20 20 m 20 80 l 80 80 l S").has(16, 16, 255, 255, 255), "miter limit")

        // Dashes 10 on, 10 off from x = 0.
        let dashed = try draw("0 G 2 w [10 10] 0 d 0 50 m 100 50 l S")
        XCTAssertTrue(dashed.has(5, 50, 0, 0, 0) && dashed.has(15, 50, 255, 255, 255) && dashed.has(25, 50, 0, 0, 0), "dashes")
        let shifted = try draw("0 G 2 w [10 10] 5 d 0 50 m 100 50 l S")
        XCTAssertTrue(shifted.has(2, 50, 0, 0, 0) && shifted.has(8, 50, 255, 255, 255), "a dash phase")

        // A stroke in a stretched space is stretched too: 2 units wide, scaled 5 times across y.
        let stretched = try draw("0 G 1 0 0 5 0 0 cm 2 w 10 10 m 90 10 l S")
        XCTAssertTrue(
            stretched.has(50, 46, 0, 0, 0) && stretched.has(50, 53, 0, 0, 0) && stretched.has(50, 43, 255, 255, 255) && stretched.has(50, 57, 255, 255, 255),
            "a stretched stroke")

        // A width of 0 is one pixel.
        let hairline = try draw("0 G 0 w 0 50.5 m 100 50.5 l S")
        XCTAssertTrue(hairline.has(50, 49, 0, 0, 0, 3), "a hairline \(hairline[50, 49])")
    }

    func testClipsAndForms() throws {
        let clipped = try draw("0 0 50 100 re W n 1 0 0 rg 0 0 100 100 re f")
        XCTAssertTrue(clipped.has(25, 50, 255, 0, 0) && clipped.has(75, 50, 255, 255, 255), "a rectangle clip")

        let triangle = try draw("0 0 m 100 0 l 0 100 l h W n 1 0 0 rg 0 0 100 100 re f")
        XCTAssertTrue(triangle.has(10, 80, 255, 0, 0) && triangle.has(80, 10, 255, 255, 255), "a triangle clip")

        // Q ends the clip.
        XCTAssertTrue(try draw("q 0 0 50 100 re W n Q 1 0 0 rg 0 0 100 100 re f").has(75, 50, 255, 0, 0), "Q restores the clip")

        // A form: its matrix scales, its box clips.
        let form = try draw(
            "/F Do",
            "/Resources << /XObject << /F 5 0 R >> >>",
            [stream("0 1 0 rg 0 0 100 100 re f", "/Type /XObject /Subtype /Form /BBox [0 0 50 50] /Matrix [0.5 0 0 0.5 0 0]")])
        XCTAssertTrue(form.has(10, 90, 0, 255, 0) && form.has(20, 70, 255, 255, 255) && form.has(50, 50, 255, 255, 255), "a form with matrix and box")

        // A form that draws itself stops at the depth limit.
        _ = try draw("/F Do", "/Resources << /XObject << /F 5 0 R >> >>", [stream("/F Do", "/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Resources << /XObject << /F 5 0 R >> >>")])

        // An annotation's appearance is fitted into its rectangle; a hidden one is not drawn.
        let annotation = try draw(
            "",
            "/Annots [5 0 R 7 0 R]",
            [
                "<< /Type /Annot /Subtype /Widget /Rect [50 50 90 90] /AP << /N 6 0 R >> >>",
                stream("0 0 1 rg 0 0 20 20 re f", "/Type /XObject /Subtype /Form /BBox [0 0 20 20]"),
                "<< /Type /Annot /Subtype /Square /F 2 /Rect [0 0 40 40] /AP << /N 6 0 R >> >>",
            ])
        XCTAssertTrue(annotation.has(70, 30, 0, 0, 255) && annotation.has(20, 80, 255, 255, 255), "annotation appearances")
    }

    func testPagesAndOptions() throws {
        // Rotated 90° clockwise: a page 200 wide and 100 high becomes 100 × 200; its lower left corner moves to the top left.
        let rotated = try Picture(PdfRasterizer.renderPage(pdf([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 /Rotate 90 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /Contents 4 0 R >>",
            stream("1 0 0 rg 0 0 20 20 re f"),
        ]), pageNumber: 1, options: PdfRasterOptions(resolution: 72)))
        XCTAssertTrue(rotated.image.width == 100 && rotated.image.height == 200 && rotated.has(5, 5, 255, 0, 0) && rotated.has(95, 195, 255, 255, 255), "a rotated page")

        // The crop box is the page; the resolution scales.
        let cropped = try draw("1 0 0 rg 50 50 50 50 re f", "/CropBox [50 50 100 100]")
        XCTAssertTrue(cropped.image.width == 50 && cropped.has(25, 25, 255, 0, 0), "the crop box")
        XCTAssertEqual(try draw("0 g 0 0 10 10 re f", resolution: 144).image.width, 200, "the resolution")

        let twoPages = pdf([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Contents 4 0 R >>",
            stream("0 g 0 0 100 100 re f"),
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] /Contents 4 0 R >>",
        ])
        XCTAssertEqual(try PdfRasterizer.countPages(twoPages), 2, "page count")
        let pages = try PdfRasterizer.renderPages(twoPages)
        XCTAssertTrue(pages.count == 2 && pages[0].width == 134 && pages[1].width == 67, "all pages at 96 dpi")
        XCTAssertTrue(throwsInvalidArgument { _ = try PdfRasterizer.renderPage(twoPages, pageNumber: 3) }, "a page beyond the last")
        XCTAssertTrue(throwsInvalidArgument { _ = try PdfRasterizer.renderPage(twoPages, pageNumber: 1, options: PdfRasterOptions(resolution: 0)) }, "a resolution of 0")
    }

    func testReportsWhatIsNotDrawn() throws {
        let image = try PdfRasterizer.renderPage(
            page(
                "BT /F 12 Tf (Hi) Tj ET /Im Do /P cs /X scn 0 0 10 10 re f /S sh BI /W 1 /H 1 /CS /G /BPC 8 ID \u{0}EI EMC",
                "/Resources << /XObject << /Im 5 0 R >> >>",
                [stream("\u{0}", "/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /JPXDecode")]),
            pageNumber: 1)
        let messages = image.warnings.map(\.message).joined(separator: " | ")
        XCTAssertTrue(
            messages.contains("text in a font missing from the resources is left out") && messages.contains("an image that cannot be decoded is left out") && messages.contains("a pattern that cannot be read is left out")
                && messages.contains("a shading that cannot be read is left out"),
            messages)
    }

    func testRejectsDamagedAndHostileFiles() throws {
        XCTAssertTrue(throwsValidation { _ = try PdfRasterizer.renderPage(Array("not a pdf".utf8), pageNumber: 1) }, "not a PDF")

        // A page too large for the pixel limit.
        XCTAssertThrowsError(try PdfRasterizer.renderPage(page("", "/MediaBox [0 0 14400 14400]"), pageNumber: 1, options: PdfRasterOptions(resolution: 2400))) { error in
            guard case RegletError.image = error else { return XCTFail("too many pixels: \(error)") }
        }

        // A stroke stretched 100 times across is no hairline; a zero-area shape of straight sides clips everything;
        // coordinates beyond reason are left out; a crop box beyond the media box is cut to it.
        XCTAssertTrue(try draw("100 0 0 0.01 0 0 cm 1 w 0.25 0 m 0.25 5000 l S").has(25, 80, 0, 0, 0), "a stretched line is wide")
        XCTAssertTrue(try draw("0 0 m 10 0 l 0 0 l 0 10 l h W n 0 g 0 0 100 100 re f").has(5, 95, 255, 255, 255), "a degenerate clip clips everything")
        XCTAssertTrue(
            try draw("0 g -100000000000000000000 -100000000000000000000 m 100000000000000000000 100000000000000000000 l 0 100000000000000000000 l f 1 0 0 rg 0 0 10 10 re f").has(5, 95, 255, 0, 0),
            "huge coordinates")
        XCTAssertEqual(try draw("", "/CropBox [50 50 300 300]").image.width, 50, "the crop box within the media box")

        // Damaged copies of a page: an image or a validation error, never a trap.
        let alphabet = Array(" 0123456789.-qQmlcrefSnW[]/<>()dgGkKjJwM".utf8)
        var random = SplitMix(seed: 71)
        let original = page("q 1 0 0 rg 0.5 0 0 0.5 10 10 cm 0 0 m 100 0 l 50 80 l h f Q 0 0 1 RG 3 w 1 J [4 2] 0 d 10 90 m 90 10 l S 0 0 50 50 re W n 0 g 0 0 100 100 re f*")
        for _ in 0..<1500 {
            var bytes = original
            for _ in 0...random.next(6) { bytes[random.next(bytes.count)] = alphabet[random.next(alphabet.count)] }
            do {
                _ = try PdfRasterizer.renderPage(bytes, pageNumber: 1)
            } catch RegletError.validation {
            }
        }
    }

    /// Hostile pages end in time. The work limit is lowered in the Debug build, which is many times slower.
    func testHostilePagesEndInTime() throws {
        let saved = PdfPagePainter.maxWork
        #if DEBUG
        PdfPagePainter.maxWork = 10_000_000
        #endif
        defer { PdfPagePainter.maxWork = saved }

        let hostile = [
            String(repeating: "0 0 100 100 re f ", count: 200_000),
            String(repeating: "q ", count: 100_000) + "0 0 1 1 re f",
            "0 0 m " + (0..<1_100_000).map { "\($0 % 100) \($0 % 97) l " }.joined() + "f",
            String(repeating: "q 0 0 m 100 0 l 0 100 l W n 0 0 100 100 re f Q ", count: 3000),
        ]
        for content in hostile { try timed(page(content), String(content.prefix(20))) }

        // Audit cases: forms that draw themselves a hundred times each, 1,024 nested shaped clips without Q, a dashed
        // stroke of 500,000 subpaths, a page of a million annotations.
        try timed(
            page("/F Do", "/Resources << /XObject << /F 5 0 R >> >>", [stream(String(repeating: "/F Do ", count: 100), "/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Resources << /XObject << /F 5 0 R >> >>")]),
            "forms drawing themselves")
        try timed(page(String(repeating: "q 0 0 m 100 0 l 0 100 l W n ", count: 1024) + "0 g 0 0 100 100 re f", "/MediaBox [0 0 2000 2000]"), "nested clips")
        try timed(page("[1 1] 0 d " + String(repeating: "0 0 m 1000 0 l ", count: 500_000) + "S"), "a dashed stroke of many subpaths")
        try timed(
            page("", "/Annots [" + String(repeating: "5 0 R ", count: 1_000_000) + "]", [
                "<< /Type /Annot /Subtype /Square /Rect [0 0 100 100] /AP << /N 6 0 R >> >>",
                stream("0 g 0 0 100 100 re f", "/Type /XObject /Subtype /Form /BBox [0 0 100 100]"),
            ]),
            "a million annotations")
    }

    /// The same page from poppler at 72 dpi: nearly every pixel within a small difference.
    func testMatchesPoppler() throws {
        guard let pdftoppm = ProcessInfo.processInfo.environment["REGLET_PDFTOPPM"], !pdftoppm.isEmpty else {
            throw XCTSkip("REGLET_PDFTOPPM not set.")
        }

        let content = [
            "1 0 0 rg 50 50 m 90 50 90 90 50 90 c 10 90 10 50 50 50 c f",
            "0 0 1 RG 3 w 1 j 1 J 10 10 m 40 30 l 70 10 l S",
            "0 0.5 0 rg 60 20 30 30 re 65 25 20 20 re f*",
            "0 G 0.5 w [3 2] 0 d 5 95 m 95 95 l S",
            "q 0 0 50 50 re W n 0 0 0.5 rg 20 20 50 50 re f Q",
            "q 0.7 0.7 -0.7 0.7 50 50 cm 0 0 0 RG 2 w 0 j -10 -10 20 20 re S Q",
        ].joined(separator: "\n")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("reglet-raster-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("page.pdf")
        try Data(page(content)).write(to: input)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: pdftoppm)
        process.arguments = ["-r", "72", "-singlefile", "-png", input.path, directory.appendingPathComponent("poppler").path]
        try process.run()
        process.waitUntilExit()

        let poppler = try PdfPngDecoder.decode([UInt8](try Data(contentsOf: directory.appendingPathComponent("poppler.png"))))
        let ours = try draw(content)
        XCTAssertTrue(poppler.width == ours.image.width && poppler.height == ours.image.height, "the same size as poppler")
        let samples = poppler.colorSpace == "DeviceGray" ? poppler.samples.flatMap { [$0, $0, $0] } : poppler.samples
        var total = 0
        var far = 0
        for index in samples.indices {
            let difference = abs(Int(samples[index]) - Int(ours.samples[index]))
            total += difference
            if difference > 64 { far += 1 }
        }

        let mean = Double(total) / Double(samples.count)
        print("Raster: against poppler, mean difference \(String(format: "%.2f", mean)), \(far) samples off by more than 64.")
        XCTAssertTrue(mean < 2 && far < samples.count / 200, "close to poppler (mean \(mean), \(far) far)")
    }

    /// Every page of the corpus as .NET drew it: the same size and warnings, each sample within 1.
    func testMatchesDotNetOnCorpus() throws {
        guard let corpus = ProcessInfo.processInfo.environment["RASTER_CORPUS"], !corpus.isEmpty else {
            throw XCTSkip("RASTER_CORPUS not set.")
        }

        let directory = URL(fileURLWithPath: corpus)
        var (pages, same, close) = (0, 0, 0)
        for name in try FileManager.default.contentsOfDirectory(atPath: corpus).sorted() where name.hasSuffix(".pdf") {
            let images = try PdfRasterizer.renderPages([UInt8](try Data(contentsOf: directory.appendingPathComponent(name))), options: PdfRasterOptions(resolution: 50))
            for (index, image) in images.enumerated() {
                let reference = directory.appendingPathComponent("\(name).raster-\(index + 1).png")
                let expected = try PdfPngDecoder.decode([UInt8](try Data(contentsOf: reference)))
                let ours = try PdfPngDecoder.decode(image.png)
                pages += 1
                guard expected.width == ours.width && expected.height == ours.height else {
                    XCTFail("\(name) page \(index + 1): \(ours.width) × \(ours.height), .NET \(expected.width) × \(expected.height)")
                    continue
                }

                let warnings = directory.appendingPathComponent("\(name).raster-\(index + 1).txt")
                if let text = try? String(contentsOf: warnings, encoding: .utf8) {
                    XCTAssertEqual(image.warnings.map(\.message).joined(separator: "\n"), text, "\(name) page \(index + 1): warnings")
                }

                let largest = zip(expected.samples, ours.samples).map { abs(Int($0) - Int($1)) }.max() ?? 0
                if largest == 0 { same += 1 } else if largest <= 1 { close += 1 }
                XCTAssertLessThanOrEqual(largest, 1, "\(name) page \(index + 1)")
            }
        }

        print("Raster corpus: \(pages) pages, \(same) the same, \(close) within 1.")
    }

    /// The time drawing a page takes, and its warnings.
    private func cost(_ pdf: [UInt8]) throws -> (seconds: Double, warnings: String) {
        let start = Date()
        let image = try PdfRasterizer.renderPage(pdf, pageNumber: 1, options: PdfRasterOptions(resolution: 72, fontCollection: .empty))
        return (Date().timeIntervalSince(start), image.warnings.map(\.message).joined(separator: " | "))
    }

    /// Audit of 2026-12-09 (in .NET): font tables sized by values from the file.
    func testBoundsFontTables() throws {
        // CID widths from a negative first CID; a ToUnicode range of 65,536 codes with a long target.
        let widths = try cost(page("BT /F1 12 Tf 10 10 Td <0041> Tj ET", "/Resources << /Font << /F1 5 0 R >> >>",
            ["<< /Type /Font /Subtype /Type0 /BaseFont /X /Encoding /Identity-H /DescendantFonts [ << /Type /Font /Subtype /CIDFontType2 /BaseFont /X /W [ -20000000 0 500 -5 [600 700 800 900 1000 1100] ] >> ] >>"]))
        XCTAssertLessThan(widths.seconds, 2, "CID widths from a negative CID")
        let start = Date()
        let map = try PdfToUnicodeMap.parse("2 beginbfrange\n<0041> <0043> <00660061>\n<0100> <FFFF> <\(String(repeating: "0041", count: 2000))>\nendbfrange")
        XCTAssertLessThan(Date().timeIntervalSince(start), 2, "a ToUnicode range with a long target")
        XCTAssertEqual(map.get(0x42), "fb", "a range of ligatures still maps")
    }

    /// Audit of 2026-12-09 (in .NET): memory and loops sized by values from the file, outside the work limit.
    func testBoundsMemoryByTheWorkLimit() throws {
        let saved = PdfPagePainter.maxWork
        PdfPagePainter.maxWork = 200_000_000
        defer { PdfPagePainter.maxWork = saved }
        let workLimit = "more than the work limit allows"
        // One subpath of many round joins: the outline stops at its budget while it is made, not after all of it.
        var budget = 100_000
        let zigzag: [RasterPoint] = (0...30_000).map { (Double($0), Double($0 % 2)) }
        let outline = Stroker.outline([(zigzag, false)], width: 100_000, cap: 0, join: 1, miterLimit: 10, dashes: [], phase: 0, tolerance: 0.25, budget: &budget)
        XCTAssertLessThan(outline.reduce(0) { $0 + $1.count }, 200_000, "round joins are made only up to the budget")
        let curves = try cost(page("0 0 m " + (1...100_000).map { "0 90000 90000 0 \($0 % 7) 0 c " }.joined() + "f"))
        XCTAssertTrue(curves.warnings.contains("four million points"), "curves: \(curves.warnings)")
        XCTAssertLessThan(curves.seconds, 60, "curves")
        let lattice = try cost(page("/S1 sh", "/Resources << /Shading << /S1 5 0 R >> >>",
            [stream(String(repeating: "\0", count: 1_000_000), "/ShadingType 5 /ColorSpace /DeviceGray /BitsPerCoordinate 1 /BitsPerComponent 1 /VerticesPerRow 1000000 /Decode [0 1 0 1 0 1]")]))
        XCTAssertTrue(lattice.warnings.contains("a shading that cannot be read"), "a lattice row: \(lattice.warnings)")
        let functions = Array(0..<12)
        let sampled = try cost(page(functions.map { "/S\($0) sh " }.joined(),
            "/Resources << /Shading << " + functions.map { "/S\($0) \(5 + 2 * $0) 0 R " }.joined() + ">> >>",
            functions.flatMap { index in [
                "<< /ShadingType 2 /ColorSpace /DeviceGray /Coords [0 0 100 0] /Function \(6 + 2 * index) 0 R >>",
                stream("", "/FunctionType 0 /Domain [0 1] /Range [0 1] /Size [4000000] /BitsPerSample 1"),
            ] }))
        XCTAssertTrue(sampled.warnings.contains(workLimit), "sampled functions are paid for: \(sampled.warnings)")
        let zoomed = try cost(page("0 0 1 1 re W n 1500000 0 0 1500000 -750000 -750000 cm " + String(repeating: "/I Do ", count: 2000), "/Resources << /XObject << /I 5 0 R >> >>",
            [stream("\u{80}", "/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /Interpolate true")]))
        XCTAssertTrue(zoomed.warnings.contains(workLimit), "an interpolated image far off the page is paid for: \(zoomed.warnings)")
    }

    /// Audit of 2026-12-09 (in .NET): damage in the content keeps what the page drew before it.
    func testKeepsDamagedPages() throws {
        let stray = try draw("0 g 0 0 10 10 re f ] 20 20 10 10 re f")
        XCTAssertTrue(stray.has(5, 95, 0, 0, 0) && stray.has(25, 75, 0, 0, 0) && stray.image.warnings.contains { $0.message.contains("damaged content is skipped") }, "a stray ] is skipped")
        let cut = try draw("0 g 0 0 10 10 re f BT [ (abc) 12")
        XCTAssertTrue(cut.has(5, 95, 0, 0, 0) && cut.image.warnings.contains { $0.message.contains("cannot be read") }, "operands cut short keep what was drawn")
        let reversed = try draw("0 g 0 0 10 10 re f /S1 sh", "/Resources << /Shading << /S1 5 0 R >> >>",
            ["<< /ShadingType 2 /ColorSpace /DeviceGray /Coords [0 0 100 0] /Function << /FunctionType 2 /Domain [0 1] /Range [1 0] /N 1 >> >>"])
        XCTAssertTrue(reversed.has(5, 95, 0, 0, 0) && reversed.image.warnings.contains { $0.message.contains("a shading that cannot be read") }, "a reversed range leaves the shading out")
    }

    func timed(_ pdf: [UInt8], _ what: String) throws {
        let start = Date()
        let image = try PdfRasterizer.renderPage(pdf, pageNumber: 1)
        let elapsed = Date().timeIntervalSince(start)
        print("Raster: \(what): \(Int(elapsed * 1000)) ms (\(image.warnings.map(\.message).joined(separator: " | ")))")
        // Generous for slow CI runners (a Raspberry Pi takes four times a desktop): without the work limit such a page runs
        // for minutes to hours.
        XCTAssertLessThan(elapsed, 60, "a hostile page in \(elapsed) s (\(what)).")
    }

    private func throwsInvalidArgument(_ action: () throws -> Void) -> Bool {
        do { try action() } catch RegletError.invalidArgument { return true } catch { return false }
        return false
    }

    private func throwsValidation(_ action: () throws -> Void) -> Bool {
        do { try action() } catch RegletError.validation { return true } catch { return false }
        return false
    }

    /// A small seeded generator, so that the damaged copies are the same on every run.
    struct SplitMix {
        var state: UInt64

        init(seed: UInt64) { state = seed }

        mutating func next(_ bound: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int((z ^ (z >> 31)) % UInt64(bound))
        }
    }
}
