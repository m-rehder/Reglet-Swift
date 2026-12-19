import Foundation
import XCTest
@testable import RegletCore
@testable import RegletDocx
@testable import RegletFonts
@testable import RegletOdt
@testable import RegletPdf

/// Port of the .NET `EastAsianFontChecks`: the run's and the document's East Asian font (DOCX `w:eastAsia`, ODT
/// `style:font-name-asian`) and the fallback fonts of the font collection, which the PDF takes for the characters the
/// named font does not have.
final class EastAsianFontChecks: XCTestCase {
    private let japanese = "日本"

    private func code(_ character: Character) -> Int { Int(character.unicodeScalars.first!.value) }

    private func latin() throws -> FontFace {
        try FontFace.load(PdfHalloFont.build(name: "LatinSans", [(code("H"), 3), (code("a"), 4), (code("e"), 4), (code("l"), 5), (code("o"), 6)]))
    }

    private func kanji() throws -> FontFace {
        try FontFace.load(PdfHalloFont.build(name: "KanjiSans", [(code("日"), 1), (code("本"), 2), (code("o"), 6),
                                                                 (0x3000, 3), (0x2009, 3)]))
    }

    /// The font resources the first page's text shows use.
    private func fonts(_ document: PortableDocument, _ collection: FontCollection) throws -> Set<String> {
        var options = PdfWriteOptions.default
        options.fontCollection = collection
        options.unsupportedContent = .fail
        var pdf: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &pdf, options: options)
        let content = PdfStreams.decompressEach(pdf).first { $0.contains(" Tf") } ?? ""
        let regex = try NSRegularExpression(pattern: #"/(F\d+) [\d.]+ Tf"#)
        return Set(regex.matches(in: content, range: NSRange(content.startIndex..., in: content))
            .map { String(content[Range($0.range(at: 1), in: content)!]) })
    }

    private func document(_ run: TextRun, _ defaults: DocumentDefaults? = nil) throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [Paragraph(run)])],
                             defaults: try defaults ?? DocumentDefaults(fontFamily: "LatinSans", fontSize: Length(points: 11)))
    }

    func testPdfTakesTheEastAsianFont() throws {
        let collection = try FontCollection.empty.add(try latin()).add(try kanji())
        XCTAssertEqual(try fonts(try document(try TextRun(text: "Hello" + japanese, eastAsianFontFamily: "KanjiSans")), collection).count, 2,
                       "the run's East Asian font draws the Japanese characters")
        let defaults = try DocumentDefaults(fontFamily: "LatinSans", fontSize: Length(points: 11), eastAsianFontFamily: "KanjiSans")
        XCTAssertEqual(try fonts(try document(TextRun(text: "Hello" + japanese), defaults), collection).count, 2, "the document's as well")
        XCTAssertEqual(try fonts(try document(try TextRun(text: "Hello", eastAsianFontFamily: "KanjiSans")), collection).count, 1,
                       "Latin text keeps its font")
        XCTAssertThrowsError(try fonts(try document(TextRun(text: "Hello" + japanese)), collection),
                             "without an East Asian or fallback font the glyphs are missing")
    }

    func testPdfTakesAFallbackFont() throws {
        let collection = try FontCollection.empty.add(try latin()).addFallback(try kanji())
        XCTAssertEqual(collection.fallbackFamilies.count, 1)
        XCTAssertEqual(try fonts(try document(TextRun(text: "Hello" + japanese)), collection).count, 2,
                       "the fallback font draws what the run's font lacks")
    }

    /// Word draws the ideographic space U+3000 with the East Asian font; a space the run's font lacks goes through the
    /// fallback fonts like any other character.
    func testSpacesTakeAFontThatHasThem() throws {
        let collection = try FontCollection.empty.add(try latin()).add(try kanji())
        XCTAssertEqual(try fonts(try document(try TextRun(text: "Hello\u{3000}" + japanese, bold: true, eastAsianFontFamily: "KanjiSans")),
                                 collection).count, 2, "U+3000 takes the East Asian font, not .notdef")
        XCTAssertEqual(try fonts(try document(TextRun(text: "Hel\u{2009}lo")), try FontCollection.empty.add(try latin()).addFallback(try kanji())).count,
                       2, "U+2009 the run's font lacks takes the fallback font")
        XCTAssertThrowsError(try fonts(try document(TextRun(text: "Hel\u{2009}lo")), try FontCollection.empty.add(try latin())))
    }

    private func roundTrip(_ format: String) throws -> PortableDocument {
        let source = try document(
            try TextRun(text: "Hello" + japanese, eastAsianFontFamily: "MS Gothic"),
            try DocumentDefaults(fontFamily: "Arial", fontSize: Length(points: 11), eastAsianFontFamily: "Microsoft JhengHei"))
        var bytes: [UInt8] = []
        if format == "DOCX" {
            _ = try DocxDocumentWriter.write(source, to: &bytes)
            XCTAssertTrue(String(decoding: try XCTUnwrap(try ZipReader(bytes).read("word/document.xml")), as: UTF8.self)
                .contains("w:eastAsia=\"MS Gothic\""), "DOCX: the run's w:rFonts names the East Asian font")
            return try DocxDocumentReader.read(bytes).document
        }
        _ = try OdtDocumentWriter.write(source, to: &bytes)
        return try OdtDocumentReader.read(bytes).document
    }

    func testDocxAndOdtKeepTheEastAsianFont() throws {
        for format in ["DOCX", "ODT"] {
            let read = try roundTrip(format)
            let run = try XCTUnwrap((read.sections[0].blocks[0] as? Paragraph)?.inlines[0] as? TextRun)
            XCTAssertEqual(run.eastAsianFontFamily, "MS Gothic", "\(format): the run's East Asian font is read back")
            XCTAssertEqual(read.defaults.eastAsianFontFamily, "Microsoft JhengHei", "\(format): the document's as well")
        }
    }

    /// A TrueType collection of the fonts: its header, then each font with its table offsets from the start of the file.
    private func collection(_ fonts: [[UInt8]]) -> [UInt8] {
        func put(_ bytes: inout [UInt8], _ at: Int, _ value: UInt32) {
            for byte in 0..<4 { bytes[at + byte] = UInt8((value >> UInt32(24 - byte * 8)) & 0xFF) }
        }
        func get(_ bytes: [UInt8], _ at: Int) -> UInt32 { bytes[at..<(at + 4)].reduce(0) { $0 << 8 | UInt32($1) } }
        var output = [UInt8](repeating: 0, count: 12 + 4 * fonts.count)
        var offsets: [UInt32] = []
        for source in fonts {
            let start = UInt32(output.count)
            offsets.append(start)
            var font = source
            let tables = Int(font[4]) << 8 | Int(font[5])
            for table in 0..<tables { put(&font, 12 + table * 16 + 8, get(font, 12 + table * 16 + 8) + start) }
            output += font
            while output.count % 4 != 0 { output.append(0) }
        }
        output.replaceSubrange(0..<4, with: Array("ttcf".utf8))
        put(&output, 4, 0x0001_0000)
        put(&output, 8, UInt32(fonts.count))
        for (index, offset) in offsets.enumerated() { put(&output, 12 + 4 * index, offset) }
        return output
    }

    func testCollectionFontsLoadByFamily() throws {
        let letters = [(code("H"), UInt16(3)), (code("e"), 4), (code("l"), 5), (code("o"), 6)]
        let ttc = collection([
            PdfHalloFont.build(name: "LatinSans", letters), PdfHalloFont.build(name: "LatinSans UI", letters),
            PdfHalloFont.build(name: "KanjiSans", [(code("日"), 1), (code("本"), 2)]),
        ])
        XCTAssertEqual(try FontFace.loadCollection(ttc).map(\.familyName), ["LatinSans", "LatinSans UI", "KanjiSans"])
        XCTAssertEqual(try FontFace.load(ttc).familyName, "LatinSans", "load takes the first font of a collection")
        let picked = try FontFace.load(ttc, familyName: "latinsans ui")
        XCTAssertEqual(picked.familyName, "LatinSans UI", "the family name picks the font, case-insensitively")
        XCTAssertTrue(try picked.rawData.count < ttc.count / 2 && Array(try picked.rawData[0..<4]) == [0, 1, 0, 0],
                      "only the chosen font is kept, as a file of its own")
        XCTAssertEqual(try FontFace.load(picked.rawData).familyName, "LatinSans UI")
        XCTAssertThrowsError(try FontFace.load(ttc, familyName: "Missing")) { error in
            XCTAssertTrue("\(error)".contains("KanjiSans"), "the message names the families of the collection")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("reglet-ttc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(ttc).write(to: directory.appendingPathComponent("fonts.ttc"))
        let fonts = try FontCollection.fromDirectory(directory.path)
        XCTAssertTrue(fonts.contains("LatinSans UI") && fonts.contains("KanjiSans"), "a directory's collection adds every font of it")
        XCTAssertEqual(try self.fonts(try document(try TextRun(text: "Hello" + japanese, eastAsianFontFamily: "KanjiSans")), fonts).count, 2,
                       "the PDF draws with fonts from a collection")
        // An installed font of a collection is read as that one font; when its file is gone, writing is an error.
        let installed = FontFace.scan(directory.appendingPathComponent("fonts.ttc").path)
        XCTAssertEqual(try XCTUnwrap(installed.first { $0.familyName == "LatinSans UI" }).rawData, try picked.rawData)
        let gone = try FontCollection.empty.addDefault(try XCTUnwrap(installed.first { $0.familyName == "LatinSans" }))
        try FileManager.default.removeItem(at: directory.appendingPathComponent("fonts.ttc"))
        XCTAssertThrowsError(try self.fonts(try document(TextRun(text: "Hello")), gone)) { error in
            XCTAssertTrue("\(error)".contains("fonts.ttc"), "the missing file is named: \(error)")
        }
    }

    func testHostileCollectionsAreRejected() throws {
        func put32(_ bytes: inout [UInt8], _ at: Int, _ value: UInt32) {
            for byte in 0..<4 { bytes[at + byte] = UInt8((value >> UInt32(24 - byte * 8)) & 0xFF) }
        }
        let latin = PdfHalloFont.build(name: "LatinSans", [(code("H"), 3), (code("e"), 4), (code("l"), 5), (code("o"), 6)])
        // A font whose 4 000 table records all point at one 1 MB region would take 4 GB as a copy of its own.
        let tables = 4000
        var big = [UInt8](repeating: 0, count: 16 + 12 + tables * 16 + (1 << 20))
        big.replaceSubrange(0..<4, with: Array("ttcf".utf8))
        put32(&big, 4, 0x0001_0000); put32(&big, 8, 1); put32(&big, 12, 16); put32(&big, 16, 0x0001_0000)
        big[20] = UInt8(tables >> 8); big[21] = UInt8(tables & 0xFF)
        for table in 0..<tables {
            let record = 16 + 12 + table * 16
            put32(&big, record, 0x4141_4141 + UInt32(table))
            put32(&big, record + 8, UInt32(16 + 12 + tables * 16))
            put32(&big, record + 12, 1 << 20)
        }
        XCTAssertThrowsError(try FontFace.load(big), "tables larger than the file are rejected, not copied")
        XCTAssertThrowsError(try FontFace.loadCollection(big))
        var many = collection([latin])
        put32(&many, 8, 100_000)
        XCTAssertThrowsError(try FontFace.loadCollection(many), "a header with more fonts than a collection holds is rejected")
        // Only the chosen font is read: a broken font later in the collection does not stop the first or a named one.
        var broken = collection([latin, latin])
        put32(&broken, 16, UInt32(broken.count - 12))
        XCTAssertEqual(try FontFace.load(broken).familyName, "LatinSans")
        XCTAssertEqual(try FontFace.load(broken, familyName: "LatinSans").familyName, "LatinSans", "loading one font copies out only that one")
    }

    /// Word: a line set in an East Asian font (a CJK code page in OS/2) is 1.3 times the font's Windows ascent and
    /// descent high (1.3 × 1200/1000 × 10 pt = 15.6 pt); without the code page the font keeps its hhea line.
    func testEastAsianLinesAreAsHighAsInWord() throws {
        func pitch(_ codePages: UInt32) throws -> Double {
            let face = try FontFace.load(PdfHalloFont.build(name: "AsiaSans", [(code("日"), 1), (code("本"), 2)], codePages: codePages))
            let style = try ParagraphStyle(spaceBefore: .zero, spaceAfter: .zero)
            let blocks: [Block] = try (0..<2).map { _ in Paragraph(inlines: [try TextRun(text: japanese, eastAsianFontFamily: "AsiaSans")], style: style) }
            let source = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: blocks)],
                                              defaults: try DocumentDefaults(fontFamily: "LatinSans", fontSize: Length(points: 10)))
            var options = PdfWriteOptions.default
            options.fontCollection = try FontCollection.empty.add(try latin()).add(face)
            var pdf: [UInt8] = []
            _ = try PdfDocumentWriter.write(source, to: &pdf, options: options)
            let content = PdfStreams.decompressEach(pdf).first { $0.contains(" Tf") } ?? ""
            let ys = try NSRegularExpression(pattern: #"(-?[\d.]+) (-?[\d.]+) Td"#)
                .matches(in: content, range: NSRange(content.startIndex..., in: content))
                .map { Double(content[Range($0.range(at: 2), in: content)!])! }
            return ys[0] - ys[1]
        }
        XCTAssertEqual(try pitch(1 << 18), 15.6, accuracy: 0.01, "an East Asian font's line is 1.3 times its Windows height")
        XCTAssertEqual(try pitch(1), 10, accuracy: 0.01, "without a CJK code page the font keeps its hhea line")
    }

    private func contentOf(_ source: PortableDocument, _ collection: FontCollection) throws -> String {
        var options = PdfWriteOptions.default
        options.fontCollection = collection
        var pdf: [UInt8] = []
        _ = try PdfDocumentWriter.write(source, to: &pdf, options: options)
        return PdfStreams.decompressEach(pdf).first { $0.contains(" Tf") } ?? ""
    }

    private func numbers(_ content: String, _ pattern: String, _ group: Int) throws -> [Double] {
        try NSRegularExpression(pattern: pattern).matches(in: content, range: NSRange(content.startIndex..., in: content))
            .map { Double(content[Range($0.range(at: group), in: content)!])! }
    }

    /// Word: each line takes its height from the fonts of its own text; Latin lines in a cell keep the Latin height
    /// beside a cell of Japanese text in a taller East Asian font (1.0 em against 1.56 em).
    func testLatinLinesBesideEastAsianCellsKeepTheirHeight() throws {
        let face = try FontFace.load(PdfHalloFont.build(name: "AsiaSans", [(code("日"), 1), (code("本"), 2)], codePages: 1 << 18))
        let plain = try ParagraphStyle(spaceBefore: .zero, spaceAfter: .zero)
        let row = try TableRow(cells: [
            try TableCell(blocks: [Paragraph(inlines: [TextRun(text: "Hello\nHello")], style: plain)]),
            try TableCell(blocks: [Paragraph(inlines: [try TextRun(text: japanese, eastAsianFontFamily: "AsiaSans")], style: plain)]),
        ])
        let source = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [try TableBlock(rows: [row])])],
            defaults: try DocumentDefaults(fontFamily: "LatinSans", fontSize: Length(points: 10), eastAsianFontFamily: "AsiaSans"))
        let ys = try numbers(try contentOf(source, try FontCollection.empty.add(try latin()).add(face)), #"(-?[\d.]+) (-?[\d.]+) Td\s*\[?<0003"#, 2)
        XCTAssertEqual(ys.count, 2)
        XCTAssertEqual(ys[0] - ys[1], 10, accuracy: 0.01, "the Latin lines are 10 pt apart, not 15.6")
    }

    /// Word (autoSpaceDE/autoSpaceDN on unless switched off): a quarter of the size between East Asian text and Latin
    /// letters or digits. "日本" is 11 pt wide here (11 pt text), so "Hello" starts 13.75 pt after it, or 11 without.
    func testEastAsianTextIsSpacedFromLatinAndDigits() throws {
        func start(_ style: ParagraphStyle, _ latinText: String) throws -> Double {
            let collection = try FontCollection.empty
                .add(try FontFace.load(PdfHalloFont.build(name: "LatinSans", [(code("H"), 3), (code("e"), 4), (code("l"), 5), (code("o"), 6), (code("1"), 3)])))
                .add(try kanji())
            let source = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
                Paragraph(inlines: [try TextRun(text: japanese + latinText, eastAsianFontFamily: "KanjiSans")], style: style)])],
                defaults: try DocumentDefaults(fontFamily: "LatinSans", fontSize: Length(points: 11)))
            let xs = try numbers(try contentOf(source, collection), #"(-?[\d.]+) (-?[\d.]+) Td"#, 1)
            return xs[1] - xs[0]
        }
        XCTAssertEqual(try start(.default, "Hello"), 13.75, accuracy: 0.01, "a quarter of the size between Japanese and Latin text")
        XCTAssertEqual(try start(try ParagraphStyle(eastAsianLatinSpacing: false), "Hello"), 11, accuracy: 0.01, "off with autoSpaceDE = 0")
        XCTAssertEqual(try start(.default, "1"), 13.75, accuracy: 0.01, "also before a digit")
        XCTAssertEqual(try start(try ParagraphStyle(eastAsianDigitSpacing: false), "1"), 11, accuracy: 0.01, "off with autoSpaceDN = 0")

        let off = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Paragraph(inlines: [TextRun(text: "x")], style: try ParagraphStyle(eastAsianLatinSpacing: false, eastAsianDigitSpacing: false))])])
        var docx: [UInt8] = []
        _ = try DocxDocumentWriter.write(off, to: &docx)
        var odt: [UInt8] = []
        _ = try OdtDocumentWriter.write(off, to: &odt)
        for (format, read) in [("DOCX", try DocxDocumentReader.read(docx).document), ("ODT", try OdtDocumentReader.read(odt).document)] {
            let style = try XCTUnwrap(read.sections[0].blocks[0] as? Paragraph).style
            XCTAssertEqual(style.eastAsianLatinSpacing, false, "\(format): the switched-off spacing is read back")
            XCTAssertEqual(style.eastAsianDigitSpacing, false)
        }
    }
}
