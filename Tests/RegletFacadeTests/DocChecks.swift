import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDoc

/// DOC read (ADR-0053 phase 9): the RTF phase's sample saved as Word 97–2003 by LibreOffice (fixtures/doc, made with
/// `soffice --convert-to doc` from the sample DOCX), refused files, damaged copies and the facade. Port of .NET `DocChecks`.
final class DocChecks: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/doc")

    private static func fixture() throws -> [UInt8] {
        [UInt8](try Data(contentsOf: fixtures.appendingPathComponent("sample-libreoffice.doc")))
    }

    func testReadsTheSample() throws {
        let read = try DocDocumentReader.read(try Self.fixture())
        try RtfChecks.checkSample(read.document, "sample-libreoffice.doc")
        XCTAssertTrue(read.warnings.isEmpty, read.warnings.map(\.message).joined(separator: "; "))
        let sections = read.document.sections
        XCTAssertTrue(sections.count == 2 && sections[1].header == nil && sections[0].header?.blocks.count == 1, "headers")
        // LibreOffice writes the picture inline and the break as "page break before", so only the count is shared.
        XCTAssertEqual(sections[0].blocks.count, try RtfChecks.sample().sections[0].blocks.count, "blocks")
    }

    /// The WordDocument stream starts on a sector of its own; its FIB begins with wIdent 0xA5EC.
    private static func fib(_ bytes: [UInt8]) throws -> Int {
        var offset = 512
        while offset + 12 < bytes.count {
            if bytes[offset] == 0xEC, bytes[offset + 1] == 0xA5 { return offset }
            offset += 512
        }
        throw XCTSkip("no FIB")
    }

    private func refused(_ bytes: [UInt8], _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try DocDocumentReader.read(bytes), expected, file: file, line: line) { error in
            guard case let RegletError.validation(message) = error else {
                return XCTFail("\(expected): \(error)", file: file, line: line)
            }
            XCTAssertTrue(message.contains(expected), "refusal: \(message)", file: file, line: line)
        }
    }

    func testRefusesWhatItCannotRead() throws {
        let source = try Self.fixture()
        let fib = try Self.fib(source)
        var encrypted = source
        encrypted[fib + 11] |= 0x01
        refused(encrypted, "encrypted")
        var word95 = source
        (word95[fib + 2], word95[fib + 3]) = (0x65, 0x00)
        refused(word95, "Word 6")
        refused(Array("{\\rtf1 not a doc}".utf8), "compound file")
        var version4 = source
        version4[30] = 12
        refused(version4, "version 4")
    }

    func testSurvivesDamagedFiles() throws {
        let source = try Self.fixture()
        var generator = SeededRandom(seed: 9)
        var readable = 0
        for seed in 0..<1500 {
            var bytes = source
            for _ in 0..<Int.random(in: 1..<8, using: &generator) {
                let at = Int.random(in: 512..<bytes.count, using: &generator)
                switch Int.random(in: 0..<3, using: &generator) {
                case 0: bytes[at] = UInt8(Int.random(in: 0..<256, using: &generator))
                case 1: bytes[at] ^= UInt8(1 << Int.random(in: 0..<8, using: &generator))
                default:
                    for index in at..<min(at + Int.random(in: 1..<64, using: &generator), bytes.count) { bytes[index] = 0xFF }
                }
            }
            if Int.random(in: 0..<10, using: &generator) == 0 { bytes = Array(bytes[..<Int.random(in: 512..<bytes.count, using: &generator)]) }
            let start = Date()
            do {
                _ = try DocDocumentReader.read(bytes)
                readable += 1
            } catch RegletError.validation {
            } catch {
                XCTFail("damaged file, seed \(seed): \(error)")
            }
            XCTAssertLessThan(Date().timeIntervalSince(start), 60, "damaged file, seed \(seed)")
        }
        // Most damage lands in the text, the properties and the pictures, so most copies must still be read.
        XCTAssertGreaterThan(readable, 500, "damaged copies read")
    }

    /// A note's text range that starts at CP 0 holds the main text and its own reference: without a guard the note would
    /// be written inside itself until the stack runs out.
    func testSurvivesANoteThatHoldsItsReference() throws {
        let source = try Self.fixture()
        let word = try XCTUnwrap(try CompoundFile.read(source, "WordDocument"))
        var table = try XCTUnwrap(try CompoundFile.read(source, "1Table"))
        func u16(_ at: Int) -> Int { Int(word[at]) | Int(word[at + 1]) << 8 }
        func i32(_ at: Int) -> Int { Int(Int32(bitPattern: UInt32(word[at]) | UInt32(word[at + 1]) << 8 | UInt32(word[at + 2]) << 16 | UInt32(word[at + 3]) << 24)) }
        let counts = 34 + u16(32) * 2
        let ccpText = i32(counts + 2 + 3 * 4)
        let pairs = counts + 2 + u16(counts) * 4 + 2
        let noteTexts = i32(pairs + 3 * 8)
        for index in 0..<4 { table[noteTexts + index] = UInt8(truncatingIfNeeded: -ccpText >> (index * 8)) }
        var streams: [(name: String, data: [UInt8])] = [("WordDocument", word), ("1Table", table)]
        for name in ["Data", "\u{0005}SummaryInformation"] {
            if let stream = try CompoundFile.read(source, name) { streams.append((name, stream)) }
        }
        let read = try DocDocumentReader.read(try CompoundFile.write(streams))
        XCTAssertFalse(read.document.sections.isEmpty, "a note holding its reference")
    }

    /// A minimal DOC built for a check: compressed text pieces, character and paragraph properties on one FKP page each,
    /// FIB table entries and a Data stream. Port of the .NET `TestDoc`.
    private struct TestDoc {
        var pieces: [(text: String, prm: Int)] = []
        var prcs: [[UInt8]] = []
        var chpx: [(cp: Int, grpprl: [UInt8])] = []
        var papx: [(mark: Int, grpprl: [UInt8])] = []
        var tables: [Int: [UInt8]] = [:]
        var data: [UInt8]?
        var footnotes = 0

        func build() throws -> [UInt8] {
            let text = pieces.flatMap { $0.text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) } }
            var word = [UInt8](repeating: 0, count: 1024 + text.count + 512 + 1024)
            word.replaceSubrange(1024..<(1024 + text.count), with: text)
            put16(&word, 0, 0xA5EC)
            put16(&word, 2, 0xC1)
            put16(&word, 10, 0x0200)
            put16(&word, 32, 14)
            put16(&word, 62, 22)
            put32(&word, 76, text.count - footnotes)
            put32(&word, 80, footnotes)
            put16(&word, 152, 93)
            let pages = (1024 + text.count + 511) / 512
            var table: [UInt8] = []
            for prc in prcs {
                table.append(1)
                table += le16(prc.count) + prc
            }
            table.append(2)
            table += le32(4 * (pieces.count + 1) + 8 * pieces.count)
            var cp = 0
            for piece in pieces {
                table += le32(cp)
                cp += piece.text.unicodeScalars.count
            }
            table += le32(cp)
            cp = 0
            for piece in pieces {
                table += [0, 0] + le32(((1024 + cp) * 2) | 0x4000_0000) + le16(piece.prm)
                cp += piece.text.unicodeScalars.count
            }
            put32(&word, 154 + 33 * 8, 0)
            put32(&word, 158 + 33 * 8, table.count)
            var tables = self.tables
            if !chpx.isEmpty {
                var page = [UInt8](repeating: 0, count: 512)
                var at = even(4 * (chpx.count + 1) + chpx.count)
                for (index, run) in chpx.enumerated() {
                    put32(&page, index * 4, 1024 + run.cp)
                    page[4 * (chpx.count + 1) + index] = UInt8(at / 2)
                    page[at] = UInt8(run.grpprl.count)
                    page.replaceSubrange((at + 1)..<(at + 1 + run.grpprl.count), with: run.grpprl)
                    at = even(at + 1 + run.grpprl.count)
                }
                put32(&page, chpx.count * 4, 1024 + text.count)
                page[511] = UInt8(chpx.count)
                word.replaceSubrange((pages * 512)..<(pages * 512 + 512), with: page)
                tables[12] = le32(1024 + chpx[0].cp) + le32(1024 + text.count) + le32(pages)
            }
            if !papx.isEmpty {
                // Every paragraph needs its entry: a run reaches from the previous mark to its own.
                var page = [UInt8](repeating: 0, count: 512)
                var at = even(4 * (papx.count + 1) + 13 * papx.count)
                put32(&page, 0, 1024)
                for (index, run) in papx.enumerated() {
                    put32(&page, (index + 1) * 4, 1024 + run.mark + 1)
                    page[4 * (papx.count + 1) + 13 * index] = UInt8(at / 2)
                    page[at + 1] = UInt8((2 + run.grpprl.count + 1) / 2)
                    page.replaceSubrange((at + 4)..<(at + 4 + run.grpprl.count), with: run.grpprl)
                    at = even(at + 4 + run.grpprl.count)
                }
                page[511] = UInt8(papx.count)
                word.replaceSubrange(((pages + 1) * 512)..<((pages + 1) * 512 + 512), with: page)
                tables[13] = le32(1024) + le32(1024 + text.count) + le32(pages + 1)
            }
            for (entry, bytes) in tables.sorted(by: { $0.key < $1.key }) {
                put32(&word, 154 + entry * 8, table.count)
                put32(&word, 158 + entry * 8, bytes.count)
                table += bytes
            }
            var streams: [(name: String, data: [UInt8])] = [("WordDocument", word), ("1Table", table)]
            if let data { streams.append(("Data", data)) }
            return try CompoundFile.write(streams)
        }

        private func even(_ value: Int) -> Int { (value + 1) & ~1 }
    }

    private static func le16(_ value: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)] }

    private static func le32(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }

    private static func put16(_ data: inout [UInt8], _ at: Int, _ value: Int) { data.replaceSubrange(at..<(at + 2), with: le16(value)) }

    private static func put32(_ data: inout [UInt8], _ at: Int, _ value: Int) { data.replaceSubrange(at..<(at + 4), with: le32(value)) }

    @discardableResult
    private func readWithin(_ bytes: [UInt8], _ seconds: Double, _ what: String) -> ReadResult? {
        let start = Date()
        let read = try? DocDocumentReader.read(bytes)
        XCTAssertLessThan(Date().timeIntervalSince(start), seconds, what)
        return read
    }

    /// A PICF (68 bytes) and a compressed EMF BLIP that claims `size` bytes once inflated.
    private static func picture(_ size: Int) -> [UInt8] {
        // A zlib stream of 100 zero bytes in one stored block; Adler-32 of them is 100 << 16 | 1.
        let zeros = [UInt8](repeating: 0, count: 100)
        let header: [UInt8] = [0x78, 0x01, 0x01, 100, 0, 0x9B, 0xFF]
        let checksum: [UInt8] = [0, 100, 0, 1]
        var compressed = header
        compressed += zeros
        compressed += checksum
        var blip = [UInt8](repeating: 0, count: 8 + 16 + 34)
        put16(&blip, 0, 0x3D4 << 4)
        put16(&blip, 2, 0xF01A)
        put32(&blip, 4, blip.count + compressed.count - 8)
        put32(&blip, 24, size)
        put32(&blip, 24 + 28, compressed.count)
        blip += compressed
        var picf = [UInt8](repeating: 0, count: 68)
        put32(&picf, 0, 68 + blip.count)
        put16(&picf, 4, 68)
        put16(&picf, 6, 0x64)
        return picf + blip
    }

    /// A picture shown a thousand times is decoded once: it claims 200 MB and would otherwise be inflated each time.
    func testDecodesAPictureOnce() throws {
        var doc = TestDoc(data: Self.picture(200 << 20))
        doc.prcs.append([0x55, 0x08, 1, 0x03, 0x6A, 0, 0, 0, 0])
        doc.pieces.append((String(repeating: "\u{01}", count: 1000) + "\r", 1))
        XCTAssertNotNil(readWithin(try doc.build(), 10, "a picture shown 1000 times"))
    }

    func testBoundsPictureBytes() throws {
        let picture = Self.picture(200 << 20)
        var doc = TestDoc(data: picture + picture)
        doc.prcs.append([0x55, 0x08, 1, 0x03, 0x6A, 0, 0, 0, 0])
        doc.prcs.append([0x55, 0x08, 1, 0x03, 0x6A] + Self.le32(picture.count))
        doc.pieces.append(("\u{01}", 1))
        doc.pieces.append(("\u{01}\r", 3))
        refused(try doc.build(), "decoded-size limit")
    }

    func testScansTableRowsOnce() throws {
        var doc = TestDoc()
        for _ in 0..<100_000 {
            doc.pieces.append(("a\r", 0x130))
            doc.pieces.append(("b\r", 0))
        }
        readWithin(try doc.build(), 60, "table paragraphs without a row end")
    }

    func testFindsSectionEndsQuickly() throws {
        var doc = TestDoc()
        doc.pieces.append((String(repeating: "\u{0C}", count: 2_000_000) + "\r", 0))
        let sections = 200_000
        var plc = Self.le32(0)
        for index in 0..<sections { plc += Self.le32(index == sections - 1 ? 2_000_001 : (index + 1) * 10) }
        for _ in 0..<sections { plc += [0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0, 0, 0] }
        doc.tables[6] = plc
        readWithin(try doc.build(), 60, "two million page breaks and 200,000 sections")
    }

    /// The row end of a row: in a table, a row end, and its cell edges 500 twips apart (sprmTDefTable).
    private static func rowEnd(_ cells: Int, _ more: [UInt8] = []) -> [UInt8] {
        var definition: [UInt8] = [UInt8(cells)]
        for edge in 0...cells { definition += le16(edge * 500) }
        definition += [UInt8](repeating: 0, count: 20 * cells)
        return [0x16, 0x24, 1, 0x17, 0x24, 1, 0x08, 0xD6] + le16(definition.count + 1) + definition + more
    }

    /// A row end whose properties did not fit its page: the PAPX holds only sprmPHugePapx and the grpprl is in Data.
    func testReadsRowPropertiesFromTheDataStream() throws {
        let row = Self.rowEnd(12)
        var doc = TestDoc(data: Self.le16(row.count) + row)
        var text = ""
        for _ in 0..<12 {
            doc.papx.append((text.unicodeScalars.count + 1, [0x16, 0x24, 1]))
            text += "x\u{07}"
        }
        doc.papx.append((text.unicodeScalars.count, [0x46, 0x66, 0, 0, 0, 0]))
        text += "\u{07}"
        doc.papx.append((text.unicodeScalars.count + 5, []))
        text += "after\r"
        doc.pieces.append((text, 0))
        let table = try XCTUnwrap(try DocDocumentReader.read(try doc.build()).document.sections[0].blocks.compactMap { $0 as? TableBlock }.first)
        // The edges are 500 twips apart: 25 points a column. Without the row's definition the reader guesses the widths.
        let widths = table.columnWidths?.map(\.points) ?? []
        XCTAssertTrue(table.rows[0].cells.count == 12 && widths.count == 12 && widths.allSatisfy { abs($0 - 25) < 0.1 }, "cell edges: \(widths)")
    }

    /// A piece that turns bold off (Prm0 sprmCFBold, operand 0) over bold run properties.
    func testKeepsAPiecePropertyOfZero() throws {
        var doc = TestDoc()
        doc.pieces.append(("plain\r", 0x55 << 1))
        doc.chpx.append((0, [0x35, 0x08, 1]))
        let paragraph = try XCTUnwrap(try DocDocumentReader.read(try doc.build()).document.sections[0].blocks[0] as? Paragraph)
        XCTAssertTrue(paragraph.inlines.compactMap { $0 as? TextRun }.allSatisfy { $0.bold != true }, "a piece property of 0 turns bold off")
    }

    /// A font table (SttbfFfn) of the given names.
    private static func fonts(_ names: [String]) -> [UInt8] {
        var table = le16(names.count) + [0, 0]
        for name in names {
            let ffn = [UInt8](repeating: 0, count: 39) + (name + "\u{0}").utf16.flatMap { le16(Int($0)) }
            table.append(UInt8(ffn.count))
            table += ffn
        }
        return table
    }

    func testShowsASymbolInItsFont() throws {
        var doc = TestDoc()
        doc.tables[15] = Self.fonts(["Times New Roman", "Wingdings"])
        doc.pieces.append(("a(\r", 0))
        doc.chpx.append((0, []))
        doc.chpx.append((1, [0x55, 0x08, 1, 0x09, 0x6A, 1, 0, 0x4A, 0xF0]))
        doc.chpx.append((2, []))
        let paragraph = try XCTUnwrap(try DocDocumentReader.read(try doc.build()).document.sections[0].blocks[0] as? Paragraph)
        let runs = paragraph.inlines.compactMap { $0 as? TextRun }
        XCTAssertTrue(runs.contains { $0.fontFamily == "Wingdings" && $0.text == "\u{F04A}" }, "the symbol in its font: \(runs.map { "\($0.fontFamily ?? ""):\($0.text)" })")
    }

    /// Table borders (sprmTTableBorders80): top, left, bottom, right 12 eighths, inside 4.
    func testGivesTheLastRowTheBottomBorder() throws {
        func brc(_ eighths: Int) -> [UInt8] { [UInt8(eighths), 1, 0, 0] }
        var borders: [UInt8] = [0x05, 0xD6, 24]
        for eighths in [12, 12, 12, 12, 4, 4] { borders += brc(eighths) }
        var doc = TestDoc()
        var text = ""
        for _ in 0..<2 {
            doc.papx.append((text.unicodeScalars.count + 1, [0x16, 0x24, 1]))
            text += "x\u{07}"
            doc.papx.append((text.unicodeScalars.count, Self.rowEnd(1, borders)))
            text += "\u{07}"
        }
        doc.papx.append((text.unicodeScalars.count + 5, []))
        text += "after\r"
        doc.pieces.append((text, 0))
        let table = try XCTUnwrap(try DocDocumentReader.read(try doc.build()).document.sections[0].blocks.compactMap { $0 as? TableBlock }.first)
        let first = table.rows[0].cells[0].borders?.bottom?.width.points ?? 0
        let last = table.rows[1].cells[0].borders?.bottom?.width.points ?? 0
        XCTAssertTrue(first < 1 && last > 1, "the bottom borders: inside \(first), last row \(last)")
    }

    /// A note with a field that never ends: the field ends with the note, and the main text after it stays text.
    func testClosesAFieldWithItsNote() throws {
        var doc = TestDoc(footnotes: 6)
        doc.pieces.append(("A\u{02} after\r", 0))
        doc.pieces.append(("\u{02} \u{13}X\r\r", 0))
        doc.tables[2] = Self.le32(1) + Self.le32(10) + [1, 0]
        doc.tables[3] = Self.le32(0) + Self.le32(5) + Self.le32(6)
        let blocks = try DocDocumentReader.read(try doc.build()).document.sections[0].blocks
        let text = blocks.compactMap { $0 as? Paragraph }.flatMap(\.inlines).compactMap { ($0 as? TextRun)?.text }.joined()
        XCTAssertTrue(text.contains("after"), "the text after a note with an open field: \(text)")
    }

    /// A compound file whose first "WordDocument" entry is not among the root's children (as in an embedded object).
    func testReadsOnlyTheRootsStreams() throws {
        var file = try CompoundFile.write([("WordDocument", [1, 2, 3]), ("Real", [4, 5, 6])])
        let directoryStart = Int(file[48]) | Int(file[49]) << 8 | Int(file[50]) << 16 | Int(file[51]) << 24
        let directory = (directoryStart + 1) * 512
        Self.put32(&file, directory + 76, 2)
        let name = "WordDocument\u{0}".utf16.flatMap { Self.le16(Int($0)) }
        file.replaceSubrange((directory + 2 * 128)..<(directory + 2 * 128 + name.count), with: name)
        Self.put16(&file, directory + 2 * 128 + 64, name.count)
        XCTAssertEqual(try CompoundFile.read(file, "WordDocument"), [4, 5, 6], "the stream among the root's children")
    }

    func testWorksThroughTheFacade() throws {
        let path = Self.fixtures.appendingPathComponent("sample-libreoffice.doc").path
        XCTAssertEqual(try DocumentReader.formatFromPath(path), .doc)
        try RtfChecks.checkSample(try DocumentReader.read(path).document, "facade")
        var output: [UInt8] = []
        XCTAssertThrowsError(try DocumentWriter.write(try RtfChecks.sample(), to: &output, format: .doc)) { error in
            guard case RegletError.unsupported = error else { return XCTFail("\(error)") }
        }
    }
}
