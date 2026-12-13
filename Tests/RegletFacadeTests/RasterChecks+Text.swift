import Foundation
import XCTest
@testable import RegletCore
@testable import RegletFonts
@testable import RegletImaging
@testable import RegletPdf

/// Text on PDF pages as PNG (ADR-0053 phase 7b), port of the .NET `RasterChecks.Text`: hand-made TrueType, CFF, Type 1
/// and Type 3 fonts with glyphs whose pixels are known, installed fonts standing in for ones not embedded, the text
/// state and rendering modes, vertical text, damaged and hostile fonts; with `REGLET_PDFTOPPM`, the fonts compared with
/// poppler.
///
/// Glyphs of the test fonts, in units of 1/1000 em: A a square (100,0)-(600,700); B a square (100,0)-(300,200) drawn by
/// a subroutine; C an accented character: A with B moved by (300, 800). At 50 points from (10, 20) on a page of
/// 100 × 100 at 72 dpi, A covers x 15 to 40 and, counted from the top, y 45 to 80.
extension RasterChecks {
    private static let showA = "BT /F 50 Tf 10 20 Td (A) Tj ET"

    func testTrueTypeGlyphs() throws {
        let simple = try drawText(Self.showA, trueTypeFontObjects())
        XCTAssertTrue(simple.has(27, 62, 0, 0, 0) && simple.has(12, 62, 255, 255, 255) && simple.has(27, 40, 255, 255, 255) && simple.has(42, 62, 255, 255, 255), "a TrueType square")
        XCTAssertEqual(simple.image.warnings.count, 0, simple.image.warnings.map(\.message).joined(separator: " | "))

        // O: a contour of off-curve points only (a circle of radius 17.5 around 77.5, 62.5 when drawn after A).
        let round = try drawText("BT /F 50 Tf 10 20 Td (AO) Tj ET", trueTypeFontObjects())
        XCTAssertTrue(round.has(77, 62, 0, 0, 0) && round.has(62, 46, 255, 255, 255) && round.has(93, 79, 255, 255, 255), "an all-off-curve contour")

        // C: a composite of two half-size squares, the second moved 600 units: x 12.5 to 25 and 42.5 to 55.
        let composite = try drawText("BT /F 50 Tf 10 20 Td (C) Tj ET", trueTypeFontObjects())
        XCTAssertTrue(composite.has(18, 75, 0, 0, 0) && composite.has(48, 75, 0, 0, 0) && composite.has(34, 75, 255, 255, 255) && composite.has(18, 58, 255, 255, 255), "a composite glyph")

        // The same font as a CIDFontType2 with Identity-H: two-byte codes are glyph ids.
        let cid = try drawText("BT /F 50 Tf 10 20 Td <00010002> Tj ET", cidFontObjects(vertical: false))
        XCTAssertTrue(cid.has(27, 62, 0, 0, 0) && cid.has(77, 62, 0, 0, 0), "CID glyphs")
    }

    func testCffAndType1Glyphs() throws {
        let cases = [("CFF", programFontObjects("FontFile3", cffFont(), "/Subtype /Type1C")), ("Type 1", programFontObjects("FontFile", type1Font(), "/Length1 \(Self.type1Clear.utf8.count)"))]
        for (name, objects) in cases {
            let a = try drawText(Self.showA, objects)
            XCTAssertTrue(a.has(27, 62, 0, 0, 0) && a.has(12, 62, 255, 255, 255) && a.has(42, 62, 255, 255, 255) && a.image.warnings.isEmpty, "\(name): a square (\(a.image.warnings.map(\.message)))")
            let b = try drawText("BT /F 50 Tf 10 20 Td (B) Tj ET", objects)
            XCTAssertTrue(b.has(20, 75, 0, 0, 0) && b.has(27, 75, 255, 255, 255) && b.has(20, 68, 255, 255, 255), "\(name): a glyph from a subroutine")
            let c = try drawText("BT /F 50 Tf 10 20 Td (C) Tj ET", objects)
            XCTAssertTrue(c.has(27, 62, 0, 0, 0) && c.has(35, 35, 0, 0, 0) && c.has(27, 35, 255, 255, 255), "\(name): an accented character")
        }
    }

    func testType3Glyphs() throws {
        let objects = [
            "<< /Type /Font /Subtype /Type3 /FontBBox [0 0 1000 1000] /FontMatrix [0.001 0 0 0.001 0 0] /CharProcs << /a 6 0 R >> /Encoding << /Type /Encoding /Differences [97 /a] >> /FirstChar 97 /LastChar 97 /Widths [1000] >>",
            stream("1000 0 0 0 500 700 d1 100 0 400 700 re f"),
        ]
        let image = try drawText("BT /F 50 Tf 10 20 Td 1 0 0 rg (aa) Tj ET", objects)
        XCTAssertTrue(image.has(20, 62, 255, 0, 0) && image.has(70, 62, 255, 0, 0) && image.has(37, 62, 255, 255, 255), "Type 3 glyphs in the fill colour")
    }

    func testStandInFonts() throws {
        // Not embedded: an installed font of the family stands in, stretched to the PDF's widths (500 for an advance of 1000).
        let font = "<< /Type /Font /Subtype /TrueType /BaseFont /RasterSans /FirstChar 65 /LastChar 65 /Widths [500] /Encoding /WinAnsiEncoding >>"
        let fonts = try FontCollection.empty.add("Raster Sans", try FontFace.load(testTrueType()))
        let standIn = try drawText(Self.showA, [font], fonts)
        XCTAssertTrue(standIn.has(20, 62, 0, 0, 0) && standIn.has(25, 62, 255, 255, 255) && standIn.image.warnings.isEmpty, "a stand-in stretched to the PDF's width")

        let none = try drawText(Self.showA, [font], .empty)
        XCTAssertTrue(none.has(20, 62, 255, 255, 255)
            && none.image.warnings.contains { $0.message == "PDF raster: text in a font that is not embedded is left out; no installed font stands in." }, "no stand-in")

        // Helvetica by its class: any sans family the collection holds.
        let helvetica = try drawText(Self.showA, ["<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>"], try FontCollection.empty.add("Arimo", try FontFace.load(testTrueType())))
        XCTAssertTrue(helvetica.has(20, 62, 0, 0, 0), "Helvetica drawn with a sans family")
    }

    func testTextStateAndModes() throws {
        let objects = trueTypeFontObjects()

        // TJ moves by thousandths of the size; Tc and Tw add space; Tz scales across; Ts raises; T* takes the leading.
        XCTAssertTrue(try drawText("BT /F 50 Tf 10 20 Td [(A) 1000 (A)] TJ ET", objects).has(27, 62, 0, 0, 0), "TJ: the first glyph")
        XCTAssertTrue(try drawText("BT /F 25 Tf 10 20 Td [(A) -1000 (A)] TJ ET", objects).has(68, 75, 0, 0, 0), "TJ: a negative adjustment moves right")
        XCTAssertTrue(try drawText("BT /F 25 Tf 10 20 Td 25 Tc (AA) Tj ET", objects).has(68, 75, 0, 0, 0), "character spacing")
        let scaled = try drawText("BT /F 25 Tf 10 20 Td 50 Tz (A) Tj ET", objects)
        XCTAssertTrue(scaled.has(15, 75, 0, 0, 0) && scaled.has(20, 75, 255, 255, 255), "horizontal scaling")
        let raised = try drawText("BT /F 25 Tf 10 20 Td 30 Ts (A) Tj ET", objects)
        XCTAssertTrue(raised.has(17, 45, 0, 0, 0) && raised.has(17, 75, 255, 255, 255), "text rise")
        XCTAssertTrue(try drawText("BT /F 25 Tf 30 TL 10 60 Td (A) Tj T* (A) Tj ET", objects).has(17, 65, 0, 0, 0), "leading")

        // Rendering modes: stroked outline only, invisible, and clipping what follows.
        let stroked = try drawText("BT /F 50 Tf 10 20 Td 1 Tr 2 w (A) Tj ET", objects)
        XCTAssertTrue(stroked.has(15, 62, 0, 0, 0) && stroked.has(27, 62, 255, 255, 255), "a stroked glyph")
        XCTAssertTrue(try drawText("BT /F 50 Tf 10 20 Td 3 Tr (A) Tj ET", objects).has(27, 62, 255, 255, 255), "invisible text")
        let clipped = try drawText("BT /F 50 Tf 10 20 Td 7 Tr (A) Tj ET 1 0 0 rg 0 0 100 100 re f", objects)
        XCTAssertTrue(clipped.has(27, 62, 255, 0, 0) && clipped.has(50, 50, 255, 255, 255), "text as a clip")
        XCTAssertTrue(try drawText("BT /F 50 Tf 7 Tr ET 1 0 0 rg 0 0 100 100 re f", objects).has(50, 50, 255, 0, 0), "no clip without text shown")
    }

    func testVerticalText() throws {
        // Identity-V: each glyph hangs from its vertical origin (half the width across, 880 up) and the next goes down.
        let image = try drawText("BT /F 20 Tf 50 80 Td <00010001> Tj ET", cidFontObjects(vertical: true))
        XCTAssertTrue(image.has(45, 31, 0, 0, 0) && image.has(45, 51, 0, 0, 0) && image.has(45, 40, 255, 255, 255) && image.has(45, 22, 255, 255, 255), "vertical text")
    }

    func testDamagedAndHostileFonts() throws {
        let saved = PdfPagePainter.maxWork
        #if DEBUG
        PdfPagePainter.maxWork = 10_000_000
        #endif
        defer { PdfPagePainter.maxWork = saved }

        let damaged = try drawText(Self.showA, programFontObjects("FontFile2", Array("true".utf8) + [0, 9, 0, 0], ""), .empty)
        XCTAssertTrue(damaged.image.warnings.contains { $0.message == "PDF raster: text in an embedded font that cannot be read is left out; no installed font stands in." }, "a damaged program")
        XCTAssertTrue(try drawText("BT /G 50 Tf (A) Tj ET", trueTypeFontObjects()).image.warnings.contains { $0.message.contains("missing from the resources") }, "an unknown font")

        // Glyphs that call themselves: a composite of itself, a CFF and a Type 1 subroutine that call themselves.
        XCTAssertTrue(try drawText("BT /F 50 Tf 10 20 Td (S) Tj ET", trueTypeFontObjects(selfComposite: true)).has(27, 62, 255, 255, 255), "a composite of itself")
        XCTAssertTrue(try drawText("BT /F 50 Tf 10 20 Td (D) Tj ET", programFontObjects("FontFile3", cffFont(), "/Subtype /Type1C")).has(27, 62, 255, 255, 255), "a CFF subroutine calling itself")
        XCTAssertTrue(try drawText("BT /F 50 Tf 10 20 Td (D) Tj ET", programFontObjects("FontFile", type1Font(), "/Length1 \(Self.type1Clear.utf8.count)")).has(27, 62, 255, 255, 255), "a Type 1 subroutine calling itself")
        let fontResources = "/Resources << /Font << /F 5 0 R >> >>"
        try timed(page("BT /F 1 Tf (" + String(repeating: "T", count: 10_000) + ") Tj ET", fontResources, trueTypeFontObjects()), "composites of 65,025 components")

        // Audit cases: invisible and clipping text of a glyph of 60,000 points shown 32,000 times; a four-byte code
        // beyond any CID; a glyph name of a lone surrogate.
        try timed(page("BT /F 1 Tf 7 Tr " + String(repeating: "(PPPPPPPPPPPPPPPP) Tj ", count: 2000) + "ET", fontResources, trueTypeFontObjects()), "a costly glyph as a clip")
        let cmap = stream("/CIDInit /ProcSet findresource begin 12 dict begin begincmap 1 begincodespacerange <00000000> <FFFFFFFF> endcodespacerange endcmap CMapName currentdict /CMap defineresource pop end end", "/Type /CMap /CMapName /Wide")
        var wide = cidFontObjects(vertical: false)
        wide[0] = wide[0].replacingOccurrences(of: "/Encoding /Identity-H", with: "/Encoding 9 0 R")
        wide[3] = wide[3].replacingOccurrences(of: "/CIDToGIDMap /Identity", with: "/CIDToGIDMap 10 0 R")
        XCTAssertTrue(try drawText("BT /F 50 Tf 10 20 Td <FFFFFFFF7FFFFFFF> Tj ET", wide + [cmap, binary([0, 0, 0, 1])]).has(27, 62, 255, 255, 255), "codes beyond any CID")
        var surrogate = trueTypeFontObjects()
        surrogate[0] = surrogate[0].replacingOccurrences(of: "/Encoding /WinAnsiEncoding", with: "/Encoding << /Differences [65 /uniD800] >>")
        _ = try drawText(Self.showA, surrogate)
        _ = try drawText(Self.showA, ["<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /Differences [65 /uniD800] >> >>"], try FontCollection.empty.add("Arimo", try FontFace.load(testTrueType())))

        // Hostile pages end in time: 300,000 glyphs in one TJ, a Type 3 glyph showing itself, costly CFF glyphs, many fonts.
        try timed(page("BT /F 1 Tf [" + String(repeating: "(AOC) -100 ", count: 100_000) + "] TJ ET", fontResources, trueTypeFontObjects()), "300,000 glyphs")
        try timed(page("BT /F 50 Tf (a) Tj ET", fontResources, [
            "<< /Type /Font /Subtype /Type3 /FontBBox [0 0 1000 1000] /FontMatrix [0.001 0 0 0.001 0 0] /CharProcs << /a 6 0 R >> /Encoding << /Differences [97 /a] >> /Resources << /Font << /F 5 0 R >> >> /FirstChar 97 /LastChar 97 /Widths [1000] >>",
            stream("1000 0 d0 BT /F 1000 Tf (aa) Tj ET 0 0 10 10 re f"),
        ]), "a Type 3 glyph showing itself")

        // A CFF font of 65,535 costly glyphs (each subroutine calls the next four times, until the operator limit of a glyph).
        var bomb: [[UInt8]] = []
        for level in 0..<10 {
            let next: Int = level - 106
            let call: [UInt8] = charString(next, op(10))
            bomb.append(level == 9 ? op(11) : call + call + call + call + op(11))
        }
        let heavy = cff([[UInt8]](repeating: charString(0, 0, op(21), -107, op(10), op(14)), count: 65_535), bomb, [])
        let codes = (1...65_534).map { String(format: "%04X", $0) }.joined()
        try timed(page("BT /F 1 Tf <" + codes + "> Tj ET", fontResources, [
            "<< /Type /Font /Subtype /Type0 /BaseFont /Heavy /Encoding /Identity-H /DescendantFonts [8 0 R] >>",
            "<< /Type /FontDescriptor /FontName /Heavy /Flags 4 /FontBBox [0 0 1000 1000] /ItalicAngle 0 /Ascent 800 /Descent -200 /CapHeight 700 /StemV 80 /FontFile3 7 0 R >>",
            binary(heavy, "/Subtype /CIDFontType0C"),
            "<< /Type /Font /Subtype /CIDFontType0 /BaseFont /Heavy /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor 6 0 R >>",
        ]), "65,535 costly glyphs")

        let manyFonts = (0..<20_000).map { "/F\($0) 5 0 R " }.joined()
        try timed(page((0..<20_000).map { "BT /F\($0) 9 Tf (A) Tj ET " }.joined(), "/Resources << /Font << \(manyFonts) >> >>", trueTypeFontObjects()), "20,000 font names")

        // Damaged copies of the fonts: an image or a validation error, never a crash.
        var random = SplitMix(seed: 72)
        let programs: [(String, [UInt8], String)] = [("FontFile2", testTrueType(), ""), ("FontFile3", cffFont(), "/Subtype /Type1C"), ("FontFile", type1Font(), "/Length1 \(Self.type1Clear.utf8.count)")]
        for (key, program, extra) in programs {
            for _ in 0..<500 {
                var bytes = program
                for _ in 0..<(1 + random.next(8)) { bytes[random.next(bytes.count)] = UInt8(random.next(256)) }
                do {
                    _ = try PdfRasterizer.renderPage(
                        page("BT /F 50 Tf 10 20 Td (ABCDOS) Tj ET", fontResources, programFontObjects(key, bytes, extra)), pageNumber: 1,
                        options: PdfRasterOptions(resolution: 72, fontCollection: .empty))
                } catch RegletError.validation {
                }
            }
        }
    }

    /// The test fonts drawn by poppler at 72 dpi: nearly every pixel within a small difference.
    func testTextMatchesPoppler() throws {
        guard let pdftoppm = ProcessInfo.processInfo.environment["REGLET_PDFTOPPM"], !pdftoppm.isEmpty else {
            throw XCTSkip("REGLET_PDFTOPPM not set.")
        }

        let cases = [
            ("TrueType", trueTypeFontObjects()),
            ("CFF", programFontObjects("FontFile3", cffFont(), "/Subtype /Type1C")),
            ("Type 1", programFontObjects("FontFile", type1Font(), "/Length1 \(Self.type1Clear.utf8.count)")),
        ]
        for (name, objects) in cases {
            let content = "BT /F 30 Tf 5 60 Td (ABC) Tj 0 -40 Td 1 0 0 rg /F 20 Tf 2 Tr 0 0 1 RG (AOC) Tj ET"
            let pdf = page(content, "/Resources << /Font << /F 5 0 R >> >>", objects)
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("reglet-raster-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let input = directory.appendingPathComponent("page.pdf")
            try Data(pdf).write(to: input)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: pdftoppm)
            process.arguments = ["-r", "72", "-singlefile", "-png", input.path, directory.appendingPathComponent("poppler").path]
            try process.run()
            process.waitUntilExit()

            let poppler = try PdfPngDecoder.decode([UInt8](try Data(contentsOf: directory.appendingPathComponent("poppler.png"))))
            let ours = try Picture(PdfRasterizer.renderPage(pdf, pageNumber: 1, options: PdfRasterOptions(resolution: 72, fontCollection: .empty)))
            let samples = poppler.colorSpace == "DeviceGray" ? poppler.samples.flatMap { [$0, $0, $0] } : poppler.samples
            var total = 0
            for index in samples.indices { total += abs(Int(samples[index]) - Int(ours.samples[index])) }
            let mean = Double(total) / Double(samples.count)
            print("Raster: \(name) text against poppler, mean difference \(String(format: "%.2f", mean)).")
            XCTAssertLessThan(mean, 3, "\(name) text close to poppler")
        }
    }

    // MARK: - Fonts made for the checks

    private func drawText(_ content: String, _ objects: [String], _ fonts: FontCollection = .empty) throws -> Picture {
        try Picture(PdfRasterizer.renderPage(
            page(content, "/Resources << /Font << /F 5 0 R >> >>", objects), pageNumber: 1,
            options: PdfRasterOptions(resolution: 72, fontCollection: fonts)))
    }

    /// Binary data as a stream object (each byte one character of the page's Latin-1 text).
    func binary(_ bytes: [UInt8], _ dictionary: String = "") -> String {
        var text = "<< /Length \(bytes.count) \(dictionary) >>\nstream\n"
        text.unicodeScalars.append(contentsOf: bytes.map { Unicode.Scalar($0) })
        return text + "\nendstream"
    }

    private func trueTypeFontObjects(selfComposite: Bool = false) -> [String] {
        [
            "<< /Type /Font /Subtype /TrueType /BaseFont /RasterSans /FirstChar 65 /LastChar 84 /Widths [" + String(repeating: "1000 ", count: 20) + "] /Encoding /WinAnsiEncoding /FontDescriptor 6 0 R >>",
            "<< /Type /FontDescriptor /FontName /RasterSans /Flags 32 /FontBBox [0 0 1000 1000] /ItalicAngle 0 /Ascent 800 /Descent -200 /CapHeight 700 /StemV 80 /FontFile2 7 0 R >>",
            binary(testTrueType(selfComposite: selfComposite)),
        ]
    }

    private func cidFontObjects(vertical: Bool) -> [String] {
        [
            "<< /Type /Font /Subtype /Type0 /BaseFont /RasterSans /Encoding /Identity-\(vertical ? "V" : "H") /DescendantFonts [8 0 R] >>",
            "<< /Type /FontDescriptor /FontName /RasterSans /Flags 4 /FontBBox [0 0 1000 1000] /ItalicAngle 0 /Ascent 800 /Descent -200 /CapHeight 700 /StemV 80 /FontFile2 7 0 R >>",
            binary(testTrueType()),
            "<< /Type /Font /Subtype /CIDFontType2 /BaseFont /RasterSans /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor 6 0 R /DW 1000 /CIDToGIDMap /Identity >>",
        ]
    }

    private func programFontObjects(_ key: String, _ program: [UInt8], _ streamDictionary: String) -> [String] {
        [
            "<< /Type /Font /Subtype /Type1 /BaseFont /RasterTest /FirstChar 65 /LastChar 83 /Widths [" + String(repeating: "1000 ", count: 19) + "] /FontDescriptor 6 0 R >>",
            "<< /Type /FontDescriptor /FontName /RasterTest /Flags 32 /FontBBox [0 0 1000 1000] /ItalicAngle 0 /Ascent 800 /Descent -200 /CapHeight 700 /StemV 80 /\(key) 7 0 R >>",
            binary(program, streamDictionary),
        ]
    }

    private func u16(_ values: Int...) -> [UInt8] { values.flatMap { [UInt8(truncatingIfNeeded: $0 >> 8), UInt8(truncatingIfNeeded: $0)] } }

    private func u32(_ value: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }

    /// An sfnt of the given tables (no checksums; the reader does not check them).
    private func sfnt(_ tables: [(String, [UInt8])]) -> [UInt8] {
        var font = u32(0x0001_0000) + u16(tables.count, 0, 0, 0)
        var offset = 12 + tables.count * 16
        for (tag, data) in tables {
            font += Array(tag.utf8) + u32(0) + u32(offset) + u32(data.count)
            offset += data.count
        }
        for (_, data) in tables { font += data }
        return font
    }

    /// A TrueType font: A a square; O a contour of off-curve points only; C a composite of two scaled copies of A;
    /// S (with `selfComposite`) a composite of itself; T 255 components of a glyph of 255 empty components; P 60,000 points.
    func testTrueType(selfComposite: Bool = false) -> [UInt8] {
        func components(_ glyph: Int) -> [UInt8] {
            u16(0xFFFF, 0, 0, 0, 0) + (0..<255).flatMap { index in u16(1 | 2 | (index < 254 ? 0x20 : 0), glyph) + u16(0, 0) }
        }
        let glyphs: [[UInt8]] = [
            [],
            simpleGlyph([(100, 0, true), (600, 0, true), (600, 700, true), (100, 700, true)]),
            simpleGlyph([(350, 0, false), (700, 350, false), (350, 700, false), (0, 350, false)]),
            u16(0xFFFF, 0, 0, 900, 350) + u16(1 | 2 | 8 | 0x20, 1) + u16(0, 0) + u16(8192) + u16(1 | 2 | 8, 1) + u16(600, 0) + u16(8192),
            u16(0xFFFF, 0, 0, 900, 350) + u16(1 | 2, selfComposite ? 4 : 1) + u16(0, 0),
            components(6),
            components(0),
            simpleGlyph((0..<60_000).map { index in (index % 1000, index % 1000 < 500 ? 0 : 700, true) }),
        ]

        var glyf: [UInt8] = []
        var loca: [UInt8] = []
        for glyph in glyphs {
            loca += u32(glyf.count)
            glyf += glyph
            while glyf.count % 4 != 0 { glyf.append(0) }
        }
        loca += u32(glyf.count)

        var head = [UInt8](repeating: 0, count: 54)
        head[18] = 0x03
        head[19] = 0xE8 // 1000 units an em
        head[51] = 1 // long loca offsets
        var hhea = [UInt8](repeating: 0, count: 36)
        hhea[4] = 0x03
        hhea[5] = 0x20 // ascender 800
        hhea[6] = 0xFF
        hhea[7] = 0x38 // descender -200
        hhea[34] = UInt8(glyphs.count >> 8)
        hhea[35] = UInt8(glyphs.count & 0xFF)
        let hmtx = (0..<glyphs.count).flatMap { _ in u16(1000, 0) }
        let maxp = u16(0, 0, glyphs.count)
        let nameText = Array("RasterSans".utf16).flatMap { u16(Int($0)) }
        let name = u16(0, 1, 18, 3, 1, 0x409, 6, nameText.count, 0) + nameText
        let mappings: [(Int, Int)] = [(65, 1), (67, 3), (79, 2), (80, 7), (83, 4), (84, 5)]
        var cmap = u16(0, 1, 3, 10) + u32(12) + u16(12, 0) + u32(16 + mappings.count * 12) + u32(0) + u32(mappings.count)
        for (code, glyph) in mappings { cmap += u32(code) + u32(code) + u32(glyph) }
        return sfnt([("cmap", cmap), ("glyf", glyf), ("head", head), ("hhea", hhea), ("hmtx", hmtx), ("loca", loca), ("maxp", maxp), ("name", name)])
    }

    /// One contour with 16-bit coordinates.
    private func simpleGlyph(_ points: [(Int, Int, Bool)]) -> [UInt8] {
        var bytes = u16(1, 0, 0, 1000, 1000) + u16(points.count - 1, 0) + points.map { $0.2 ? 1 : 0 }
        var previous = 0
        for point in points {
            bytes += u16(point.0 - previous)
            previous = point.0
        }
        previous = 0
        for point in points {
            bytes += u16(point.1 - previous)
            previous = point.1
        }
        return bytes
    }

    /// A charstring number in the Type 1 and Type 2 encodings (between -1131 and 1131).
    private func number(_ value: Int) -> [UInt8] {
        switch value {
        case -107...107: return [UInt8(value + 139)]
        case 108...1131: return [UInt8((value - 108) / 256 + 247), UInt8((value - 108) % 256)]
        default: return [UInt8((-value - 108) / 256 + 251), UInt8((-value - 108) % 256)]
        }
    }

    private func op(_ value: Int) -> [UInt8] { [UInt8(value)] }

    private func charString(_ parts: Any...) -> [UInt8] {
        parts.flatMap { part -> [UInt8] in
            if let value = part as? Int { return number(value) }
            return part as? [UInt8] ?? []
        }
    }

    /// A CFF font: .notdef, A, B (a local subroutine), C (endchar with seac arguments) and D (a subroutine calling
    /// itself); name-keyed with a charset of format 0 and the standard encoding.
    private func cffFont() -> [UInt8] {
        let charStrings = [
            charString(op(14)),
            charString(100, 0, op(21), 500, 0, op(5), 0, 700, op(5), -500, 0, op(5), op(14)),
            charString(100, 0, op(21), -107, op(10), op(14)),
            charString(300, 800, 65, 66, op(14)),
            charString(-106, op(10), op(14)),
        ]
        let subrs = [
            charString(200, 0, op(5), 0, 200, op(5), -200, 0, op(5), op(11)),
            charString(-106, op(10), op(11)),
        ]
        return cff(charStrings, subrs, [0, 0, 34, 0, 35, 0, 36, 0, 37])
    }

    /// A CFF font of the given charstrings, local subroutines and charset (empty for the ISOAdobe set).
    private func cff(_ charStrings: [[UInt8]], _ subrs: [[UInt8]], _ charset: [UInt8]) -> [UInt8] {
        func index(_ items: [[UInt8]]) -> [UInt8] {
            if items.isEmpty { return u16(0) }
            var bytes = u16(items.count) + [4]
            var offset = 1
            bytes += u32(offset)
            for item in items {
                offset += item.count
                bytes += u32(offset)
            }
            for item in items { bytes += item }
            return bytes
        }
        func int(_ value: Int) -> [UInt8] { [29] + u32(value) }

        let header: [UInt8] = [1, 0, 4, 1]
        let name = index([Array("RasterTest".utf8)])
        let empty = index([])
        let charStringsIndex = index(charStrings)
        let localSubrs = index(subrs)

        // The top DICT has a fixed size (five-byte numbers), so the offsets can be computed before it is written.
        let topSize = 5 + 1 + 5 + 1 + 5 + 5 + 1
        let topIndexSize = 2 + 1 + 8 + topSize
        let before = header.count + name.count + topIndexSize + empty.count + empty.count
        let charsetAt = charset.isEmpty ? 0 : before
        let charStringsAt = before + charset.count
        let privateAt = charStringsAt + charStringsIndex.count
        let privateDict: [UInt8] = int(6) + [19]
        var top: [UInt8] = int(charsetAt) + [15]
        top += int(charStringsAt) + [17]
        top += int(privateDict.count) + int(privateAt) + [18]
        var font: [UInt8] = header + name + index([top])
        font += empty + empty + charset
        font += charStringsIndex + privateDict + localSubrs
        return font
    }

    private static let type1Clear = "%!FontType1-1.0: RasterTest 001.000\n/FontName /RasterTest def\n/FontMatrix [0.001 0 0 0.001 0 0] readonly def\n/Encoding StandardEncoding def\ncurrentfile eexec\n"

    /// A Type 1 font with the same glyphs as `cffFont`: eexec-encrypted, charstrings encrypted with lenIV 4.
    private func type1Font() -> [UInt8] {
        func encrypt(_ plain: [UInt8], _ key: Int) -> [UInt8] {
            var r = key
            return ([0, 0, 0, 0] + plain).map { byte in
                let cipher = UInt8(truncatingIfNeeded: Int(byte) ^ (r >> 8))
                r = ((Int(cipher) + r) &* 52845 &+ 22719) & 0xFFFF
                return cipher
            }
        }
        func escape(_ value: Int) -> [UInt8] { [12, UInt8(value)] }

        let glyphs: [(String, [UInt8])] = [
            (".notdef", charString(0, 1000, op(13), op(14))),
            ("A", charString(100, 1000, op(13), 0, 0, op(21), 500, 0, op(5), 0, 700, op(5), -500, 0, op(5), op(9), op(14))),
            ("B", charString(100, 1000, op(13), 0, 0, op(21), 0, op(10), op(14))),
            ("C", charString(0, 1000, op(13), 0, 300, 800, 65, 66, escape(6))),
            ("D", charString(0, 1000, op(13), 1, op(10), op(14))),
        ]
        let subrs = [
            charString(200, 0, op(5), 0, 200, op(5), -200, 0, op(5), op(9), op(11)),
            charString(1, op(10), op(11)),
        ]

        var plain: [UInt8] = []
        func text(_ value: String) { plain += Array(value.utf8) }
        text("dup /Private 8 dict dup begin\n/RD{string currentfile exch readstring pop}executeonly def\n/ND{noaccess def}executeonly def\n/NP{noaccess put}executeonly def\n/lenIV 4 def\n")
        text("/Subrs \(subrs.count) array\n")
        for (index, subr) in subrs.enumerated() {
            let encrypted = encrypt(subr, 4330)
            text("dup \(index) \(encrypted.count) RD ")
            plain += encrypted
            text(" NP\n")
        }
        text("ND\n2 index /CharStrings \(glyphs.count) dict dup begin\n")
        for (name, code) in glyphs {
            let encrypted = encrypt(code, 4330)
            text("/\(name) \(encrypted.count) RD ")
            plain += encrypted
            text(" ND\n")
        }
        text("end\nend\nreadonly put\nnoaccess put\ndup /FontName get exch definefont pop\nmark currentfile closefile\n")
        return Array(Self.type1Clear.utf8) + encrypt(plain, 55665)
    }
}
