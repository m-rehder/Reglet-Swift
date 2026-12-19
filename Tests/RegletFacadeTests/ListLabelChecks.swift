import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx
@testable import RegletMarkdown
@testable import RegletOdt
@testable import RegletPdf
@testable import RegletRtf

/// List labels (port of the .NET `ListLabelChecks`): a level's marker text as a pattern (`NumberingLevel.label`:
/// "ARTICLE %1.", "Section %1.%2", "(%3)"), legal numbering and zero-padded numbers, read and written by DOCX, RTF and
/// ODT and drawn by the text writers.
final class ListLabelChecks: XCTestCase {
    private func legal() throws -> NumberingDefinition {
        try NumberingDefinition(name: "Legal", levels: [
            NumberingLevel(format: .upperRoman, label: "ARTICLE %1."),
            NumberingLevel(format: .decimalZero, label: "Section %1.%2", legalNumbering: true),
            NumberingLevel(format: .lowerLetter, label: "(%3)"),
        ])
    }

    private func bullets() throws -> NumberingDefinition {
        try NumberingDefinition(name: "Arrows", levels: [NumberingLevel(kind: .bullet, label: "\u{27A2}")])
    }

    private func item(_ text: String, _ nested: ListBlock...) -> ListItem {
        ListItem(blocks: [Paragraph(TextRun(text: text))] + nested)
    }

    private func sample() throws -> PortableDocument {
        let list = try ListBlock(numberingName: "Legal", items: [
            item("Definitions", try ListBlock(numberingName: "Legal", items: [
                item("Terms"),
                item("Rules", try ListBlock(numberingName: "Legal", items: [item("Alpha"), item("Beta")])),
            ])),
            item("Loans", try ListBlock(numberingName: "Legal", items: [item("Amount")])),
        ])
        let bullets = try ListBlock(numberingName: "Arrows", items: [item("Arrow")])
        return try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [list, bullets])], numbering: [legal(), self.bullets()])
    }

    private static let expected =
        ["ARTICLE I.", "Definitions", "Section 1.01", "Terms", "Section 1.02", "Rules", "(a)", "Alpha", "(b)", "Beta", "ARTICLE II.", "Loans", "Section 2.01", "Amount", "\u{27A2}", "Arrow"]

    func testDrawsLabels() throws {
        Self.requireInOrder(try text(sample()), Self.expected, "text")
        Self.requireInOrder(try ListIndentChecks.writeRtf(sample()), ["ARTICLE I.", "Section 1.01", "(b)", "Section 2.01"], "RTF list text")
    }

    func testKeepsLabelsInDocx() throws {
        var package: [UInt8] = []
        try DocxDocumentWriter.write(try sample(), to: &package)
        let numbering = try ListIndentChecks.entry(package, "word/numbering.xml")
        XCTAssertTrue(numbering.contains("w:val=\"ARTICLE %1.\"") && numbering.contains("w:val=\"Section %1.%2\""), "the patterns are lvlText")
        XCTAssertTrue(numbering.contains("<w:isLgl />") || numbering.contains("<w:isLgl/>"), "isLgl")
        XCTAssertTrue(numbering.contains("w:val=\"decimalZero\""), "decimalZero")
        let read = try DocxDocumentReader.read(package).document
        try sameLabels(read, "DOCX", keepsLegal: true, keepsZero: true)
        Self.requireInOrder(try text(read), Self.expected, "DOCX read back")
    }

    func testKeepsLabelsInRtf() throws {
        let read = try ListIndentChecks.readRtf(ListIndentChecks.writeRtf(sample()))
        try sameLabels(read, "RTF", keepsLegal: true, keepsZero: true)
        Self.requireInOrder(try text(read), Self.expected, "RTF read back")
    }

    func testKeepsLabelsInOdt() throws {
        var package: [UInt8] = []
        try OdtDocumentWriter.write(try sample(), to: &package)
        let content = try ListIndentChecks.entry(package, "content.xml")
        XCTAssertTrue(content.contains("style:num-prefix=\"Section \"") && content.contains("text:display-levels=\"2\""), "prefix and display levels")
        XCTAssertTrue(content.contains("style:num-prefix=\"(\"") && content.contains("style:num-suffix=\")\""), "(%3)")
        XCTAssertTrue(content.contains("text:bullet-char=\"\u{27A2}\""), "the bullet")

        // A bullet outside the Basic Multilingual Plane is two UTF-16 units; both are written, not half of it.
        let wide = try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [ListBlock(numberingName: "Wide", items: [item("Diamond")])])],
                                        numbering: [NumberingDefinition(name: "Wide", levels: [NumberingLevel(kind: .bullet, label: "\u{1F539}")])])
        var widePackage: [UInt8] = []
        try OdtDocumentWriter.write(wide, to: &widePackage)
        XCTAssertTrue(try ListIndentChecks.entry(widePackage, "content.xml").contains("text:bullet-char=\"\u{1F539}\""), "a bullet outside the BMP")
        let read = try OdtDocumentReader.read(package).document

        XCTAssertTrue(content.contains("style:num-format=\"01, 02, 03, ...\""), "zero-padded numbers")

        // ODF has no legal numbering; LibreOffice's loext:is-legal keeps it (.NET 1ddba4f). A pattern that prefix, display
        // levels and suffix keep gets no loext:num-list-format ("Section %1.%2").
        let sectionLevel = try XCTUnwrap(content.range(of: "<text:list-level-style-number text:level=\"2\"[^>]*>", options: .regularExpression)
            .map { String(content[$0]) })
        XCTAssertTrue(sectionLevel.contains("loext:is-legal=\"true\"") && !sectionLevel.contains("num-list-format"), sectionLevel)
        try sameLabels(read, "ODT", keepsLegal: true, keepsZero: true)
        Self.requireInOrder(try text(read), Self.expected, "ODT read back")

        // Other separators between the numbers, and a level that shows only its parent's number, need LibreOffice's
        // loext:num-list-format ("%1%/%2%"); they came back as "1.1" and "%2)".
        let slashes = try PortableDocument(
            DocumentMetadata(),
            sections: [Section(blocks: [ListBlock(numberingName: "Slash", items: [item("One", ListBlock(numberingName: "Slash", items: [item("Two")]))])])],
            numbering: [NumberingDefinition(name: "Slash", levels: [NumberingLevel(label: "%1/"), NumberingLevel(label: "%1/%2"), NumberingLevel(label: "%2)")])])
        var slashPackage: [UInt8] = []
        try OdtDocumentWriter.write(slashes, to: &slashPackage)
        XCTAssertTrue(try ListIndentChecks.entry(slashPackage, "content.xml").contains("loext:num-list-format=\"%1%/%2%\""), "the list format of %1/%2")
        let slashRead = try OdtDocumentReader.read(slashPackage).document
        let slashBack = try XCTUnwrap(slashRead.numbering.first { $0.name == "Slash" })
        XCTAssertTrue([nil, "%1/"].contains(slashBack.levels[0].label) && slashBack.levels[1].label == "%1/%2" && slashBack.levels[2].label == "%2)",
                      "\(slashBack.levels.prefix(3).map(\.label))")
        Self.requireInOrder(try text(slashRead), ["1/", "One", "1/1", "Two"], "ODT read back with slashes")
    }

    func testReadsWordRtfLabels() throws {
        let rtf = #"{\rtf1\ansi\deff0{\fonttbl{\f0 Times New Roman;}{\f1\fcharset2 Symbol;}{\f2\fcharset2 Wingdings;}}"#
            + #"{\*\listtable{\list\listtemplateid1"#
            + #"{\listlevel\levelnfc1\levelnfcn1\leveljc0\levelfollow0\levelstartat1{\leveltext\leveltemplateid10\'0aARTICLE \'00.;}{\levelnumbers\'09;}\fi-360\li720}"#
            + #"{\listlevel\levelnfc22\levelnfcn22\leveljc0\levelfollow0\levelstartat1\levellegal1{\leveltext\'0bSection \'00.\'01;}{\levelnumbers\'09\'0b;}\fi-360\li1440}"#
            + #"{\listlevel\levelnfc4\levelnfcn4\leveljc0\levelfollow0\levelstartat1{\leveltext\'03(\'02);}{\levelnumbers\'02;}\fi-360\li2160}"#
            + #"\listid1}"#
            + #"{\list\listtemplateid2{\listlevel\levelnfc23\levelnfcn23\leveljc0\levelfollow0\levelstartat1{\leveltext\'01\u-3929 ?;}{\levelnumbers;}\f2\fi-360\li720}"#
            + #"{\listlevel\levelnfc23\levelnfcn23\leveljc0\levelfollow0\levelstartat1{\leveltext\'01\u-3913 ?;}{\levelnumbers;}\f1\fi-360\li1440}\listid2}}"#
            + #"{\*\listoverridetable{\listoverride\listid1\listoverridecount0\ls1}{\listoverride\listid2\listoverridecount0\ls2}}"#
            + #"\pard\ls1\ilvl0 One\par\pard\ls1\ilvl1 Two\par\pard\ls1\ilvl2 Three\par\pard\ls2\ilvl0 Square\par\pard\ls2\ilvl1 Round\par}"#
        let document = try ListIndentChecks.readRtf(rtf)
        let legal = try XCTUnwrap(document.numbering.first { $0.levels[0].label != nil })
        XCTAssertTrue(legal.levels[0].label == "ARTICLE %1." && legal.levels[0].format == .upperRoman, "level 1: \(String(describing: legal.levels[0].label))")
        XCTAssertTrue(legal.levels[1].label == "Section %1.%2" && legal.levels[1].legalNumbering && legal.levels[1].format == .decimalZero,
                      "level 2: \(String(describing: legal.levels[1].label))")
        XCTAssertEqual(legal.levels[2].label, "(%3)", "level 3")
        let bullets = try XCTUnwrap(document.numbering.first { $0.levels[0].kind == .bullet })
        XCTAssertEqual(bullets.levels[0].label, "\u{25AA}", "the Wingdings square becomes U+25AA")
        XCTAssertEqual(bullets.levels[1].label, "\u{2022}", "the Symbol bullet becomes U+2022 (not level 2's default)")
        Self.requireInOrder(try text(document), ["ARTICLE I.", "One", "Section 1.01", "Two", "(a)", "Three", "\u{25AA}", "Square", "\u{2022}", "Round"], "Word RTF")
    }

    func testReadsWordDocxBullets() throws {
        // As Word writes a bullet: U+F0B7 in Symbol, the square U+F0A7 in Wingdings.
        let numbering = "<w:numbering xmlns:w='http://schemas.openxmlformats.org/wordprocessingml/2006/main'><w:abstractNum w:abstractNumId='0'>"
            + "<w:lvl w:ilvl='0'><w:start w:val='1'/><w:numFmt w:val='bullet'/><w:lvlText w:val='\u{F0B7}'/><w:rPr><w:rFonts w:ascii='Symbol' w:hAnsi='Symbol'/></w:rPr></w:lvl>"
            + "<w:lvl w:ilvl='1'><w:start w:val='1'/><w:numFmt w:val='bullet'/><w:lvlText w:val='\u{F0A7}'/><w:rPr><w:rFonts w:ascii='Wingdings' w:hAnsi='Wingdings'/></w:rPr></w:lvl>"
            + "<w:lvl w:ilvl='2'><w:start w:val='1'/><w:numFmt w:val='bullet'/><w:lvlText w:val='o'/><w:rPr><w:rFonts w:ascii='Courier New' w:hAnsi='Courier New'/></w:rPr></w:lvl>"
            + "</w:abstractNum><w:num w:numId='1'><w:abstractNumId w:val='0'/></w:num></w:numbering>"
        let body = "<w:p><w:pPr><w:numPr><w:ilvl w:val='0'/><w:numId w:val='1'/></w:numPr></w:pPr><w:r><w:t>Item</w:t></w:r></w:p>"
        let document = try DocxDocumentReader.read(try Self.docx(body, numbering)).document
        XCTAssertEqual(document.numbering.count, 1)
        let levels = document.numbering[0].levels
        XCTAssertNil(levels[0].label, "the Symbol bullet is the default bullet of level 1")
        XCTAssertEqual(levels[1].label, "\u{25AA}", "the Wingdings square")
        XCTAssertEqual(levels[2].label, "o", "a letter in an ordinary font stays")
    }

    func testCapsLongLevelTexts() throws {
        // Word and RTF allow 255 characters of level text; a longer one is cut there when read.
        let numbering = "<w:numbering xmlns:w='http://schemas.openxmlformats.org/wordprocessingml/2006/main'><w:abstractNum w:abstractNumId='0'>"
            + "<w:lvl w:ilvl='0'><w:start w:val='1'/><w:numFmt w:val='decimal'/><w:lvlText w:val='" + String(repeating: "x", count: 10000) + "%1.'/></w:lvl>"
            + "<w:lvl w:ilvl='1'><w:start w:val='1'/><w:numFmt w:val='bullet'/><w:lvlText w:val='" + String(repeating: "y", count: 10000) + "'/></w:lvl>"
            + "</w:abstractNum><w:num w:numId='1'><w:abstractNumId w:val='0'/></w:num></w:numbering>"
        let body = "<w:p><w:pPr><w:numPr><w:ilvl w:val='0'/><w:numId w:val='1'/></w:numPr></w:pPr><w:r><w:t>Item</w:t></w:r></w:p>"
        let document = try DocxDocumentReader.read(try Self.docx(body, numbering)).document
        XCTAssertEqual(document.numbering.count, 1)
        let levels = document.numbering[0].levels
        XCTAssertEqual(levels[0].label?.utf16.count, ListNumbers.maxLabelLength, "a long number pattern is capped")
        XCTAssertEqual(levels[1].label?.utf16.count, ListNumbers.maxLabelLength, "a long bullet is capped")
    }

    func testReadsDefaultsAsNull() throws {
        let definition = try NumberingDefinition(name: "Plain", levels: [NumberingLevel(), NumberingLevel(format: .lowerLetter)])
        let list = try ListBlock(numberingName: "Plain", items: [item("One", try ListBlock(numberingName: "Plain", items: [item("Two")]))])
        let document = try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [list])], numbering: [definition])
        func check(_ name: String, _ read: PortableDocument) throws {
            let levels = read.numbering.flatMap(\.levels)
            XCTAssertTrue(levels.allSatisfy { $0.label == nil && !$0.legalNumbering }, name + ": the default labels read as null")
            Self.requireInOrder(try text(read), ["1.", "One", "a.", "Two"], name + " default labels")
        }
        var docx: [UInt8] = []
        try DocxDocumentWriter.write(document, to: &docx)
        try check("DOCX", DocxDocumentReader.read(docx).document)
        try check("RTF", ListIndentChecks.readRtf(ListIndentChecks.writeRtf(document)))
        var odt: [UInt8] = []
        try OdtDocumentWriter.write(document, to: &odt)
        try check("ODT", OdtDocumentReader.read(odt).document)
    }

    func testWritesPdf() throws {
        var pdf: [UInt8] = []
        try PdfDocumentWriter.write(try sample(), to: &pdf)
        Self.requireInOrder(Self.pdfText(pdf), Self.expected.filter { $0 != "\u{27A2}" }, "PDF text")

        // The same lists in a table cell: the labels count the levels above ("Section 2.01" under ARTICLE II).
        let sample = try sample()
        let cell = try TableBlock(rows: [TableRow(cells: [TableCell(blocks: sample.sections[0].blocks)])])
        var inCell: [UInt8] = []
        try PdfDocumentWriter.write(try sample.with(sections: [Section(blocks: [cell])]), to: &inCell)
        Self.requireInOrder(Self.pdfText(inCell), Self.expected.filter { $0 != "\u{27A2}" }, "PDF text in a table cell")
    }

    // MARK: - Helpers

    /// The text shown with ( … ) Tj, escapes resolved ("\(a\)" is "(a)"), runs of spaces as one.
    static func pdfText(_ pdf: [UInt8]) -> String {
        let streams = inflatedStreams(pdf)
        let expression = try! NSRegularExpression(pattern: #"\(((?:\\.|[^\\)])*)\) Tj"#)
        let shown = expression.matches(in: streams, range: NSRange(streams.startIndex..., in: streams)).map { match -> String in
            let text = String(streams[Range(match.range(at: 1), in: streams)!])
            return text.replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
        }
        return shown.joined(separator: " ").replacingOccurrences(of: " +", with: " ", options: .regularExpression)
    }

    static func requireInOrder(_ text: String, _ parts: [String], _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        var position = text.startIndex
        for part in parts {
            guard let found = text.range(of: part, range: position..<text.endIndex) else {
                XCTFail("\(what): '\(part)' after position \(text.distance(from: text.startIndex, to: position)) in: \(text)", file: file, line: line)
                return
            }
            position = found.upperBound
        }
    }

    private func sameLabels(_ read: PortableDocument, _ format: String, keepsLegal: Bool, keepsZero: Bool) throws {
        let legal = try XCTUnwrap(read.numbering.first { $0.levels[0].label == "ARTICLE %1." },
                                  format + ": no definition with the ARTICLE label: " + read.numbering.map { $0.levels[0].label ?? "nil" }.joined(separator: " | "))
        XCTAssertEqual(legal.levels[0].format, .upperRoman, format + ": level 1 format")
        XCTAssertEqual(legal.levels[1].label, "Section %1.%2", format + ": level 2 label")
        XCTAssertEqual(legal.levels[1].legalNumbering, keepsLegal, format + ": legal numbering")
        XCTAssertEqual(legal.levels[1].format, keepsZero ? .decimalZero : .decimal, format + ": level 2 format")
        XCTAssertTrue(legal.levels[2].label == "(%3)" && legal.levels[2].format == .lowerLetter, format + ": level 3: \(String(describing: legal.levels[2].label))")
        XCTAssertTrue(read.numbering.contains { $0.levels[0].kind == .bullet && $0.levels[0].label == "\u{27A2}" }, format + ": the bullet")
    }

    private func text(_ document: PortableDocument) throws -> String {
        var output: [UInt8] = []
        try TextDocumentWriter.write(document, to: &output)
        return String(decoding: output, as: UTF8.self)
    }

    private static func docx(_ body: String, _ numbering: String) throws -> [UInt8] {
        try ListIndentChecks.package([
            ("[Content_Types].xml", "<Types xmlns='http://schemas.openxmlformats.org/package/2006/content-types'>"
                + "<Default Extension='rels' ContentType='application/vnd.openxmlformats-package.relationships+xml'/>"
                + "<Default Extension='xml' ContentType='application/xml'/>"
                + "<Override PartName='/word/document.xml' ContentType='application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml'/>"
                + "<Override PartName='/word/numbering.xml' ContentType='application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml'/></Types>"),
            ("_rels/.rels", "<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'>"
                + "<Relationship Id='rId1' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument' Target='word/document.xml'/></Relationships>"),
            ("word/_rels/document.xml.rels", "<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'>"
                + "<Relationship Id='rId1' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering' Target='numbering.xml'/></Relationships>"),
            ("word/document.xml", "<w:document xmlns:w='http://schemas.openxmlformats.org/wordprocessingml/2006/main'><w:body>" + body + "</w:body></w:document>"),
            ("word/numbering.xml", numbering),
        ])
    }
}
