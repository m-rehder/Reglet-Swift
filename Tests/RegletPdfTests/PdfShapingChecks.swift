import Foundation
import XCTest
@testable import RegletCore
@testable import RegletFonts
@testable import RegletPdf

/// Port of the .NET `ShapingChecks` compatibility suite (phase P): OpenType layout
/// (P01) and text shaping. The fonts are synthetic; the layout tables are assembled
/// in the test so that no real font files are needed.
final class PdfShapingChecks: XCTestCase {
    // MARK: - P01: layout tables

    func testParsesAndAppliesLigatureSubstitution() throws {
        // latn/liga: glyphs 3 + 4 become ligature 5.
        let gsub = makeLayoutTable(
            script: "latn", feature: "liga", lookupType: 4,
            lookupData: ligatureSubtable(first: 3, second: 4, ligature: 5))
        let layout = try XCTUnwrap(try OpenTypeLayout.tryCreate(try loadTTF(gsub: gsub)))

        XCTAssertTrue(layout.hasGsub, "GSUB erkannt.")
        let lookups = layout.featureLookups(
            gpos: false, OpenTypeLayout.tag("latn"), OpenTypeLayout.tag("liga"))
        XCTAssertEqual(lookups, [0], "Ligatur-Lookup gefunden.")

        let glyphs: [UInt16] = [3, 4, 4]
        let applied = layout.tryLigature(glyphs, 0, 0)
        XCTAssertEqual(applied?.ligature, 5)
        XCTAssertEqual(applied?.components, 2, "Ligatur ersetzt 3+4 durch 5.")
        XCTAssertNil(layout.tryLigature(glyphs, 1, 0), "No ligature at position 1.")
    }

    func testParsesAndAppliesKerningPairs() throws {
        let gpos = makeLayoutTable(
            script: "latn", feature: "kern", lookupType: 2,
            lookupData: pairPosSubtable(first: 3, second: 4, xAdvance: -80, xPlacement: 5))
        let layout = try XCTUnwrap(try OpenTypeLayout.tryCreate(try loadTTF(gpos: gpos)))

        XCTAssertTrue(layout.hasGpos, "GPOS erkannt.")
        let lookups = layout.featureLookups(
            gpos: true, OpenTypeLayout.tag("latn"), OpenTypeLayout.tag("kern"))
        XCTAssertEqual(lookups, [0], "Kerning-Lookup gefunden.")

        let value = try XCTUnwrap(layout.tryKern(0, 3, 4), "Kerning angewandt.")
        XCTAssertEqual(value.xAdvance, -80, accuracy: 1e-9, "XAdvance = -80.")
        XCTAssertEqual(value.xPlacement, 5, accuracy: 1e-9, "XPlacement = 5.")
        XCTAssertNil(layout.tryKern(0, 4, 3), "No kerning for the reversed pair.")
    }

    func testReadsGlyphClassesFromGdef() throws {
        let layout = try XCTUnwrap(try OpenTypeLayout.tryCreate(try loadTTF(gdef: gdef((3, 1), (4, 3)))))
        XCTAssertTrue(layout.hasGlyphClasses, "GDEF erkannt.")
        XCTAssertEqual(layout.glyphClass(3), 1, "Glyph 3 is a base.")
        XCTAssertEqual(layout.glyphClass(4), 3, "Glyph 4 is a mark.")
        XCTAssertEqual(layout.glyphClass(5), 0, "Glyph 5 without a class.")
    }

    func testRejectsMalformedLayoutTable() throws {
        // Header points to a ScriptList beyond the table.
        var broken = [UInt8](repeating: 0, count: 10)
        broken[0] = 0x00; broken[1] = 0x01; broken[2] = 0x00; broken[3] = 0x00
        broken[4] = 0xFF; broken[5] = 0xFF
        let font = try loadTTF(gsub: broken)

        XCTAssertThrowsError(try OpenTypeLayout.tryCreate(font)) { error in
            guard case RegletError.font = error else {
                return XCTFail("expected font error, got \(error)")
            }
        }
    }

    func testReportsMissingLayoutTables() throws {
        XCTAssertNil(try OpenTypeLayout.tryCreate(try loadTTF()), "Without layout tables no layout.")
    }

    // MARK: - P02/P03: shaping

    func testShapesLatinLigatureAndKerning() throws {
        let font = try loadTTF(
            gsub: makeLayoutTable(script: "latn", feature: "liga", lookupType: 4,
                                  lookupData: ligatureSubtable(first: 3, second: 4, ligature: 5)),
            gpos: makeLayoutTable(script: "latn", feature: "kern", lookupType: 2,
                                  lookupData: pairPosSubtable(first: 3, second: 3, xAdvance: -80, xPlacement: 0)),
            cmap: cmap12Mapped((Int(UInt8(ascii: "f")), 3), (Int(UInt8(ascii: "i")), 4), (Int(UInt8(ascii: "A")), 3)))
        let layout = try XCTUnwrap(OpenTypeLayout.tryCreate(font))
        let kernLookups = layout.featureLookups(
            gpos: true, OpenTypeLayout.scriptLatin, OpenTypeLayout.featureKern)
        XCTAssertEqual(kernLookups.count, 1)
        let direct = try XCTUnwrap(layout.tryKern(0, 3, 3))
        XCTAssertEqual(direct.xAdvance, -80, accuracy: 1e-9, "Direktes Kerning -80.")
        let shaper = TextShaper(font, layout)

        let ligature = try XCTUnwrap(shaper.shape("fi"), "No shaping.")
        XCTAssertEqual(ligature.count, 1)
        XCTAssertEqual(ligature[0].glyphId, 5, "fi becomes ligature 5.")

        // Clusters index the source code points (a ligature keeps its first
        // component), so the ToUnicode map gets the full text of every glyph.
        let clustered = try XCTUnwrap(shaper.shape("Afi"), "No shaping.")
        XCTAssertEqual(clustered.map(\.cluster), [0, 1], "Clusters are source code point indices.")
        let embedded = PdfEmbeddedFont(
            face: try FontFace.load(loadFontBytes()), font: font, layout: layout, shaper: shaper,
            fontFileObject: 0, descriptorObject: 0, cidFontObject: 0, type0Object: 0,
            toUnicodeObject: 0, resourceName: "")
        embedded.recordShaped("Afi", clustered)
        XCTAssertEqual(embedded.texts[5], "fi", "A ligature glyph maps to all its characters.")
        XCTAssertEqual(embedded.texts[3], "A")

        let kerned = try XCTUnwrap(shaper.shape("AA"), "No shaping.")
        XCTAssertEqual(kerned.count, 2, "AA remains two glyphs.")
        XCTAssertEqual(kerned[0].kern, -80, accuracy: 1e-9, "Kerning -80 after the first A.")
    }

    func testAppliesArabicContextForms() throws {
        // BEH (dual) at the word end gets the final form (feature 'fina').
        let font = try loadTTF(
            gsub: makeLayoutTable(script: "arab", feature: "fina", lookupType: 1,
                                  lookupData: singleSubtable(from: 3, to: 7)),
            cmap: cmap12Mapped((0x0628, 3)))
        let shaper = TextShaper(font, try XCTUnwrap(OpenTypeLayout.tryCreate(font)))

        let glyphs = try XCTUnwrap(shaper.shape("\u{0628}\u{0628}"), "No shaping.")
        XCTAssertEqual(glyphs.count, 2, "Two glyphs.")
        // Visual order (RTL): the final form stands on the left, the initial form on the right.
        XCTAssertEqual(glyphs[0].glyphId, 7, "Finalform zuerst in visueller Reihenfolge.")
        XCTAssertEqual(glyphs[1].glyphId, 3, "Initial form after.")

        // Direct form analysis: initial, final, initial.
        let forms = ArabicJoining.resolveForms([0x0628, 0x0627, 0x0628])
        XCTAssertEqual(forms[0], .initial, "BEH initial.")
        XCTAssertEqual(forms[1], .final, "ALEF final.")
        XCTAssertEqual(forms[2], .isolated, "BEH after ALEF isolated.")
        XCTAssertEqual(ArabicJoining.resolveForms([0x0628])[0], .isolated, "Single BEH isolated.")
    }

    /// N6: kerning and standard ligatures can be switched off, for the writer and per run below its threshold.
    func testKerningAndLigaturesCanBeSwitchedOff() throws {
        let bytes = loadFontBytes(
            gsub: makeLayoutTable(script: "latn", feature: "liga", lookupType: 4,
                                  lookupData: ligatureSubtable(first: 3, second: 4, ligature: 5)),
            gpos: makeLayoutTable(script: "latn", feature: "kern", lookupType: 2,
                                  lookupData: pairPosSubtable(first: 3, second: 3, xAdvance: -80, xPlacement: 0)),
            cmap: cmap12Mapped((Int(UInt8(ascii: "f")), 3), (Int(UInt8(ascii: "i")), 4), (Int(UInt8(ascii: "A")), 3)))
        let font = try TrueTypeFont.load(bytes)
        let layout = try XCTUnwrap(OpenTypeLayout.tryCreate(font))
        XCTAssertTrue(TextShaper(font, layout, kerning: false).shape("AA")?.allSatisfy { $0.kern == 0 } ?? true, "no kerning when it is off")
        XCTAssertEqual(TextShaper(font, layout, ligatures: false).shape("fi")?.count ?? 2, 2, "no ligature when it is off")
        XCTAssertNil(TextShaper(font, layout, kerning: false, ligatures: false).shape("fiAA"), "with both off a Latin text takes the fast path")

        func options(kerning: Bool = true, ligatures: Bool = true) -> PdfWriteOptions {
            var options = PdfWriteOptions(fonts: ["Test": bytes])
            options.kerning = kerning
            options.ligatures = ligatures
            return options
        }
        func measure(_ text: String, _ options: PdfWriteOptions) throws -> Double {
            try PdfCanvas(options: options).measureText(text, font: PdfCanvasFont("Test"), size: 10)
        }
        XCTAssertEqual(try measure("AA", options()), 11.2, accuracy: 1e-6)
        XCTAssertEqual(try measure("AA", options(kerning: false)), 12, accuracy: 1e-6, "kerning = false sets the pair at its advances")
        XCTAssertEqual(try measure("fi", options()), 7, accuracy: 1e-6)
        XCTAssertEqual(try measure("fi", options(ligatures: false)), 9, accuracy: 1e-6, "ligatures = false keeps f and i apart")

        // A run below its kerning threshold: a right-aligned "AA" ends at the margin either way, so unkerned it starts 0.8 pt earlier.
        func start(_ threshold: Length?) throws -> Double {
            let run = try TextRun(text: "AA", kerning: threshold, fontFamily: "Test", fontSize: Length(points: 10))
            let paragraph = Paragraph(inlines: [run], style: try ParagraphStyle(alignment: .right))
            var pdf: [UInt8] = []
            _ = try PdfDocumentWriter.write(
                try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [paragraph])]), to: &pdf, options: options())
            let content = PdfStreams.decompressEach(pdf).first { $0.contains(" Td") } ?? ""
            let move = try XCTUnwrap(content.range(of: #"-?[\d.]+ -?[\d.]+ Td"#, options: .regularExpression))
            return try XCTUnwrap(Double(content[move].split(separator: " ")[0]))
        }
        XCTAssertEqual(try start(nil) - start(try Length(points: 12)), 0.8, accuracy: 0.01, "below its threshold the run is not kerned")
        XCTAssertEqual(try start(try Length(points: 8)), try start(nil), accuracy: 0.01, "from its threshold on it is")
    }

    func testMeasuresShapedTextWithLigature() throws {
        let font = try loadTTF(
            gsub: makeLayoutTable(script: "latn", feature: "liga", lookupType: 4,
                                  lookupData: ligatureSubtable(first: 3, second: 4, ligature: 5)),
            cmap: cmap12Mapped((Int(UInt8(ascii: "f")), 3), (Int(UInt8(ascii: "i")), 4)))
        let shaper = TextShaper(font, try XCTUnwrap(OpenTypeLayout.tryCreate(font)))

        // hmtx: f=600, i=300, Ligatur=700 -> mit Ligatur 700, ohne 900.
        let handle = PdfFontHandle(
            resourceName: { "F1" }, metrics: PdfEmbeddedFontMetrics(font), isEmbedded: true,
            encode: { _ in [] }, canEncode: { _ in true }, shaper: shaper)

        XCTAssertEqual(handle.measure("fi", 1000), 700, accuracy: 1e-9, "Ligaturbreite 700.")
        XCTAssertEqual(handle.measure("if", 1000), 900, accuracy: 1e-9, "Without ligature 600+300.")
    }

    func testWritesShapedGlyphsAsTextArray() throws {
        let content = PdfContentWriter()
        content.beginText()
        content.setFont("F1", 12)
        content.moveText(72, 700)
        content.showShapedGlyphs([
            ShapedGlyph(glyphId: 5, advance: 700, kern: 0, offsetX: 0, offsetY: 0, cluster: 0),
            ShapedGlyph(glyphId: 9, advance: 600, kern: -80, offsetX: 0, offsetY: 0, cluster: 1),
        ])
        content.endText()

        let text = String(decoding: content.data, as: UTF8.self)
        XCTAssertTrue(text.contains("[ <0005> <0009> 80 ] TJ\n"), "TJ array with kerning 80.")
    }

    // MARK: - P04: bidi

    /// RTL reordering reaches the content stream: Hebrew alef/bet/gimel are laid
    /// out right-to-left (phase 16). A shaper only exists when the font carries
    /// layout tables (as in .NET); the Latin feature triggers it and the odd base
    /// level reorders the Hebrew run. The glyph sequence avoids the ligature pair,
    /// so only the reordering is observed.
    func testReordersHebrewRunInContentStream() throws {
        let font = try loadTTF(
            gsub: makeLayoutTable(script: "latn", feature: "liga", lookupType: 4,
                                  lookupData: ligatureSubtable(first: 3, second: 4, ligature: 5)),
            cmap: cmap12Mapped(
                (0x05D0, 3), (0x05D1, 5), (0x05D2, 4), (Int(UInt8(ascii: "A")), 3)))
        let layout = try XCTUnwrap(try OpenTypeLayout.tryCreate(font))

        let shaper = TextShaper(font, layout)
        let glyphs = try XCTUnwrap(
            shaper.shape([0x05D0, 0x05D1, 0x05D2], 1), "RTL paragraph must be reordered.")
        // Visual order right-to-left: gimel (4), bet (5), alef (3).
        XCTAssertEqual(glyphs.map(\.glyphId), [4, 5, 3], "Hebrew run is reversed.")
        // Clusters keep their source index so ToUnicode stays correct.
        XCTAssertEqual(glyphs.map(\.cluster), [2, 1, 0], "Clusters follow the source code points.")
    }

    func testMirrorsParenthesisInRightToLeftRun() throws {
        let data = loadFontBytes(cmap: cmap12Mapped((0x05D0, 3), (0x05D1, 4), (0x28, 5), (0x29, 2)))
        let font = try TrueTypeFont.load(data)
        let shaper = TextShaper(font, nil)
        let glyphs = try XCTUnwrap(shaper.shape([0x05D0, 0x28, 0x05D1], 1))
        XCTAssertEqual(glyphs.map(\.glyphId), [4, 2, 3])

        let embedded = PdfEmbeddedFont(
            face: try FontFace.load(data), font: font, layout: nil, shaper: shaper,
            fontFileObject: 1, descriptorObject: 2, cidFontObject: 3,
            type0Object: 4, toUnicodeObject: 5, resourceName: "F1")
        embedded.recordShaped("\u{05D0}(\u{05D1}", glyphs)
        XCTAssertEqual(embedded.texts[2], ")", "The mirrored glyph copies as the bracket it draws.")
    }

    func testBidiResolvesCommonCases() {
        XCTAssertEqual(BidiAlgorithm.paragraphLevel([0x05D0]), 1, "Hebrew is RTL.")
        XCTAssertEqual(BidiAlgorithm.paragraphLevel([0x0628]), 1, "Arabic is RTL.")
        XCTAssertEqual(BidiAlgorithm.paragraphLevel([0x0041]), 0, "Latin is LTR.")

        // LTR paragraph with a Hebrew word: levels 0 around the word, 1 in the word.
        let codePoints = [0x0041, 0x0020, 0x05D0, 0x05D1, 0x0020, 0x0042]
        let result = BidiAlgorithm.resolve(codePoints, paragraphLevel: 0)
        XCTAssertEqual(result.levels[0], 0)
        XCTAssertEqual(result.levels[5], 0, "Latin characters at level 0.")
        XCTAssertEqual(result.levels[2], 1)
        XCTAssertEqual(result.levels[3], 1, "Hebrew word at level 1.")

        let visual = BidiAlgorithm.reorderVisual(result.levels)
        XCTAssertEqual(visual[2], 3)
        XCTAssertEqual(visual[3], 2, "Hebrew run is reversed.")
    }

    /// P04: check against an excerpt from BidiCharacterTest.txt (UAX #9). With the
    /// environment variable REGLET_BIDI_TEST the complete UCD file can be checked.
    func testBidiCharacterConformance() throws {
        let path = ProcessInfo.processInfo.environment["REGLET_BIDI_TEST"]
            ?? PdfReferenceParityTests.reference + "/tests/Reglet.CompatibilityTests/fixtures/bidi/BidiCharacterTest.txt"
        guard FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("BidiCharacterTest.txt is missing")
        }

        let content = try String(contentsOfFile: path, encoding: .utf8)
        var total = 0
        var failures = 0
        for raw in content.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            let fields = line.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
            let codePoints = fields[0].split(whereSeparator: { $0 == " " })
                .compactMap { Int($0, radix: 16) }
            let direction = Int(fields[1].trimmingCharacters(in: .whitespaces)) ?? 0
            let paragraphLevel = Int(fields[2].trimmingCharacters(in: .whitespaces)) ?? 0
            let levelTokens = fields[3].split(whereSeparator: { $0 == " " }).map(String.init)
            let expectedLevels = levelTokens.map { token -> Int? in
                token == "x" || token == "X" ? nil : Int(token)
            }
            let expectedOrder = fields[4].split(whereSeparator: { $0 == " " }).compactMap { Int($0) }

            total += 1
            if direction == 2, BidiAlgorithm.paragraphLevel(codePoints) != paragraphLevel {
                failures += 1
                continue
            }

            let resolved = BidiAlgorithm.resolve(codePoints, paragraphLevel: paragraphLevel)
            let visual = BidiAlgorithm.reorderVisual(resolved.levels)
                .filter { expectedLevels[$0] != nil }
            var levelsOk = true
            for index in 0..<codePoints.count {
                if let expected = expectedLevels[index], Int(resolved.levels[index]) != expected {
                    levelsOk = false
                    break
                }
            }

            if !levelsOk || visual != expectedOrder {
                failures += 1
            }
        }

        XCTAssertEqual(failures, 0, "Bidi conformance: \(failures) of \(total) cases incorrect.")
    }

    func testRemovedBidiControlsDoNotSplitVisualRun() {
        let result = BidiAlgorithm.resolve([0x0041, 0x200F, 0x005B, 0x05D0, 0x005D, 0x200D, 0x20D6], paragraphLevel: 0)
        XCTAssertEqual(BidiAlgorithm.reorderVisual(result.levels).filter { !result.removed[$0] }, [0, 6, 4, 3, 2, 1])
    }

    // MARK: - Font fixtures

    private func loadTTF(
        gsub: [UInt8]? = nil, gpos: [UInt8]? = nil, gdef: [UInt8]? = nil, cmap: [UInt8]? = nil
    ) throws -> TrueTypeFont {
        try TrueTypeFont.load(PdfShapingFixture.font(gsub: gsub, gpos: gpos, gdef: gdef, cmap: cmap))
    }

    private func loadFontBytes(
        gsub: [UInt8]? = nil, gpos: [UInt8]? = nil, gdef: [UInt8]? = nil, cmap: [UInt8]? = nil
    ) -> [UInt8] {
        PdfShapingFixture.font(gsub: gsub, gpos: gpos, gdef: gdef, cmap: cmap)
    }

    // MARK: - Table builders (delegating to the shared fixture)

    private func makeLayoutTable(script: String, feature: String, lookupType: Int, lookupData: [UInt8]) -> [UInt8] {
        PdfShapingFixture.layoutTable(script: script, feature: feature, lookupType: lookupType, lookupData: lookupData)
    }

    private func ligatureSubtable(first: Int, second: Int, ligature: Int) -> [UInt8] {
        PdfShapingFixture.ligatureSubtable(first: first, second: second, ligature: ligature)
    }

    private func singleSubtable(from: Int, to: Int) -> [UInt8] {
        PdfShapingFixture.singleSubtable(from: from, to: to)
    }

    private func cmap12Mapped(_ mappings: (code: Int, glyph: Int)...) -> [UInt8] {
        PdfShapingFixture.cmap12Mapped(mappings)
    }

    private func pairPosSubtable(first: Int, second: Int, xAdvance: Int16, xPlacement: Int16) -> [UInt8] {
        PdfShapingFixture.pairPosSubtable(first: first, second: second, xAdvance: xAdvance, xPlacement: xPlacement)
    }

    private func gdef(_ classes: (glyph: Int, class: Int)...) -> [UInt8] {
        PdfShapingFixture.gdef(classes)
    }
}
