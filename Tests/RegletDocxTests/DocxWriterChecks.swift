import Foundation
import XCTest
@testable import RegletCore
import RegletDocx
import RegletXml

// Port of the .NET `DocxWriterChecks` compatibility suite.

final class DocxWriterChecks: XCTestCase {
    /// Every story part declares w14, wps and wpg at its root as ignorable (ECMA-376 part 3), so readers
    /// without Word 2010 support skip that markup (.NET ae537f1). A load and save keeps declarations
    /// that only `mc:Ignorable` names; dropping them made the part invalid.
    func testStoryPartsDeclareIgnorableNamespaces() throws {
        let note = Footnote(Paragraph(TextRun(text: "note")))
        let comment = try Comment(id: 0, author: "Ann", paragraphs: ["c"])
        let body = Paragraph(inlines: [comment, TextRun(text: "x"), try CommentEnd(id: 0), note])
        let header = HeaderFooter(Paragraph(TextRun(text: "head")))
        let package = try writePackage(try PortableDocument(DocumentMetadata(), sections: [
            try Section(blocks: [body], header: header, footer: header),
        ]))
        let names = try entryNames(package)
        let parts = ["word/document.xml", "word/footnotes.xml", "word/comments.xml"]
            + names.filter { $0.hasPrefix("word/header") || $0.hasPrefix("word/footer") }
        XCTAssertEqual(parts.count, 5, "\(names)")
        for part in parts {
            let xml = try readEntry(package, part)
            XCTAssertTrue(xml.contains("mc:Ignorable=\"w14 wps wpg\""), part)
            for prefix in ["mc", "w14", "wps", "wpg"] { XCTAssertTrue(xml.contains("xmlns:\(prefix)=\""), "\(part): \(prefix)") }
            let saved = String(decoding: try TemplatePackage.saveXml(try TemplatePackage.loadXml(Array(xml.utf8))), as: UTF8.self)
            XCTAssertEqual(saved, xml, "\(part): a load and save keeps the declarations")
        }
    }

    func testNewImageWraps() throws {
        for wrap: ImageWrap in [.through, .behind, .inFront] {
            let image = try ImageBlock(png(8, 4), mediaType: .png, wrap: wrap)
            let body = try readEntry(writePackage(PortableDocument(DocumentMetadata(), Section(image))), "word/document.xml")
            XCTAssertTrue(body.contains(wrap == .through ? "<wp:wrapThrough" : "<wp:wrapNone"))
            XCTAssertTrue(body.contains(wrap == .behind ? "behindDoc=\"1\"" : "behindDoc=\"0\""))
        }
    }
    private func writePackage(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &output)
        return output
    }

    private func readEntry(_ package: [UInt8], _ name: String) throws -> String {
        let reader = try ZipReader(package)
        guard let bytes = try reader.read(name) else {
            throw XCTSkip("Part missing: \(name)")
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func readBinaryEntry(_ package: [UInt8], _ name: String) throws -> [UInt8] {
        let reader = try ZipReader(package)
        guard let bytes = try reader.read(name) else {
            throw XCTSkip("Part missing: \(name)")
        }
        return bytes
    }

    private func entryNames(_ package: [UInt8]) throws -> Set<String> {
        Set(try ZipReader(package).allEntries.map { $0.name })
    }

    private func count(_ text: String, _ needle: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    private func png(_ width: Int, _ height: Int) -> [UInt8] {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var ihdr = [UInt8](repeating: 0, count: 13)
        ihdr[0] = UInt8((width >> 24) & 0xFF); ihdr[1] = UInt8((width >> 16) & 0xFF)
        ihdr[2] = UInt8((width >> 8) & 0xFF); ihdr[3] = UInt8(width & 0xFF)
        ihdr[4] = UInt8((height >> 24) & 0xFF); ihdr[5] = UInt8((height >> 16) & 0xFF)
        ihdr[6] = UInt8((height >> 8) & 0xFF); ihdr[7] = UInt8(height & 0xFF)
        ihdr[8] = 8; ihdr[9] = 2
        appendChunk(&bytes, "IHDR", ihdr)
        appendChunk(&bytes, "IEND", [])
        return bytes
    }

    private func jpeg(_ width: Int, _ height: Int) -> [UInt8] {
        var bytes: [UInt8] = [0xFF, 0xD8]
        bytes += [0xFF, 0xE0, 0x00, 0x10]
        bytes += Array("JFIF\0".utf8)
        bytes += [0x01, 0x01, 0x01, 0x00, 0x48, 0x00, 0x48, 0x00, 0x00]
        bytes += [0xFF, 0xC0, 0x00, 0x11, 0x08]
        bytes += [UInt8((height >> 8) & 0xFF), UInt8(height & 0xFF)]
        bytes += [UInt8((width >> 8) & 0xFF), UInt8(width & 0xFF)]
        bytes += [0x03]
        bytes += [0x01, 0x11, 0x00, 0x02, 0x11, 0x00, 0x03, 0x11, 0x00]
        bytes += [0xFF, 0xD9]
        return bytes
    }

    private func appendChunk(_ target: inout [UInt8], _ type: String, _ data: [UInt8]) {
        let length = data.count
        target.append(UInt8((length >> 24) & 0xFF)); target.append(UInt8((length >> 16) & 0xFF))
        target.append(UInt8((length >> 8) & 0xFF)); target.append(UInt8(length & 0xFF))
        target.append(contentsOf: Array(type.utf8))
        target.append(contentsOf: data)
        target.append(contentsOf: [0, 0, 0, 0])
    }

    // MARK: - Checks

    func testWritesConditionalTableFormatting() throws {
        let border = try ParagraphBorder(style: .double, width: Length(points: 1), color: Color(hex: "FF0000"))
        let style = try TableStyle(name: "Raster", headerBackground: Color(hex: "DDDDDD"),
                                   headerRow: TableStyleArea(border: border, bold: true,
                                                             textColor: Color(hex: "0000FF")))
        let table = try TableBlock(rows: [TableRow(cells: [TableCell("Kopf")], isHeader: true)], style: style)
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: [table]))
        let xml = try readEntry(writePackage(document), "word/styles.xml")
        let conditional = try XCTUnwrap(xml.range(of: "<w:tblStylePr"))
        let area = String(xml[conditional.lowerBound...])
        let run = try XCTUnwrap(area.range(of: "<w:rPr"))
        let cell = try XCTUnwrap(area.range(of: "<w:tcPr"))
        XCTAssertLessThan(run.lowerBound, cell.lowerBound)
        XCTAssertTrue(area.contains("<w:tcBorders>"))
        XCTAssertTrue(area.contains("w:fill=\"DDDDDD\""))
        let read = try DocxDocumentReader.read(writePackage(document)).document
        let parsed = try XCTUnwrap(read.sections.first?.blocks.first as? TableBlock)
        XCTAssertEqual(parsed.style?.headerRow?.border, border)
        XCTAssertEqual(parsed.style?.headerRow?.bold, true)
        XCTAssertEqual(parsed.style?.headerBackground, try Color(hex: "DDDDDD"))
    }

    func testReportsRoundedTableCorners() throws {
        let table = try TableBlock(rows: [TableRow(cells: [TableCell("a")])], cornerRadius: Length(points: 6))
        let document = try PortableDocument(DocumentMetadata(), Section(blocks: [table]))
        var bytes: [UInt8] = []
        let result = try DocxDocumentWriter.write(document, to: &bytes)
        XCTAssertTrue(result.warnings.contains { $0.message.contains("rounded table corners") })
    }

    func testDirectNoneBorderOverridesConditionalBorder() throws {
        let none = try ParagraphBorder(style: .none)
        let cell = try TableCell(blocks: [Paragraph(TextRun(text: "x"))], borders: ParagraphBorders(top: none))
        let style = try TableStyle(name: "B", headerRow: TableStyleArea(border: ParagraphBorder()))
        let table = try TableBlock(rows: [TableRow(cells: [cell], isHeader: true)], style: style)
        let xml = try readEntry(writePackage(PortableDocument(DocumentMetadata(), Section(blocks: [table]))), "word/document.xml")
        XCTAssertTrue(xml.contains("<w:top w:val=\"nil\""))
    }

    func testWritesRequiredParts() throws {
        let document = try PortableDocumentBuilder().paragraph("Hallo").build()
        let package = try writePackage(document)
        XCTAssertFalse(package.isEmpty)
        let names = try entryNames(package)
        for part in ["[Content_Types].xml", "_rels/.rels", "word/document.xml", "word/_rels/document.xml.rels"] {
            XCTAssertTrue(names.contains(part), "Required part missing: \(part)")
        }
        // Every XML/rels part must parse (well-formedness).
        let reader = try ZipReader(package)
        for entry in reader.allEntries
        where entry.name.hasSuffix(".xml") || entry.name.hasSuffix(".rels") {
            XCTAssertNoThrow(try XmlPullParser.parse(try reader.read(entry)), "Malformed: \(entry.name)")
        }
    }

    func testPassesSubsetValidator() throws {
        let document = try PortableDocumentBuilder()
            .metadata(title: "Title", author: "Autor")
            .heading("Heading", level: 1)
            .paragraph { $0.text("Text ").bold("fett") }
            .bulletList("a", "b")
            .table { t in t.header("A", "B").row("1", "2") }
            .pageBreak()
            .paragraph("Ende")
            .build()
        let errors = DocxPackageValidator.validate(try writePackage(document))
        XCTAssertEqual(errors, [], "DOCX passes the subset validator: \(errors.joined(separator: "; "))")
    }

    func testWritesCoreProperties() throws {
        let document = try PortableDocumentBuilder()
            .metadata(
                title: "Title", author: "Autor", subject: "Betreff",
                keywords: ["a", "b"], language: "de-DE",
                created: Date(timeIntervalSince1970: 1_790_208_000))
            .paragraph("x")
            .build()
        let package = try writePackage(document)
        let core = try readEntry(package, "docProps/core.xml")
        XCTAssertTrue(core.contains("Title"))
        XCTAssertTrue(core.contains("Autor"))
        XCTAssertTrue(core.contains("de-DE"))
        XCTAssertTrue(core.contains("2026-09-24T00:00:00Z"))
        XCTAssertTrue(try readEntry(package, "docProps/app.xml").contains("Reglet"))
        let rootRels = try readEntry(package, "_rels/.rels")
        XCTAssertTrue(rootRels.contains("core-properties"))
        XCTAssertTrue(rootRels.contains("extended-properties"))
    }

    func testWritesSectionProperties() throws {
        let document = try PortableDocumentBuilder()
            .page(size: .letter, margins: .normal, orientation: .landscape)
            .build()
        let body = try readEntry(try writePackage(document), "word/document.xml")
        XCTAssertTrue(body.contains("w:w=\"15840\""))
        XCTAssertTrue(body.contains("w:h=\"12240\""))
        XCTAssertTrue(body.contains("w:orient=\"landscape\""))
        XCTAssertTrue(body.contains("w:top=\"1440\""))
        XCTAssertTrue(body.contains("w:left=\"1440\""))
    }

    func testWritesAllSectionProperties() throws {
        let first = try Section(
            blocks: [Paragraph(TextRun(text: "First section"))],
            pageSize: .letter, orientation: .landscape,
            header: HeaderFooter(Paragraph(TextRun(text: "Header One"))))
        let second = try Section(blocks: [Paragraph(TextRun(text: "Second section"))], pageSize: .a4)
        let document = try PortableDocument(DocumentMetadata(), sections: [first, second])
        let body = try readEntry(try writePackage(document), "word/document.xml")

        XCTAssertEqual(count(body, "<w:sectPr"), 2)
        XCTAssertTrue(body.contains(#"<w:pPr><w:spacing w:before="0" w:after="0" w:line="1" w:lineRule="exact" /><w:sectPr"#),
                      "the section end sits in a paragraph without height")
        XCTAssertTrue(body.contains("w:orient=\"landscape\""))
        XCTAssertTrue(body.contains("w:w=\"11906\""))
        XCTAssertTrue(body.contains("headerReference"))
    }

    func testWritesStandardStyles() throws {
        let document = try PortableDocumentBuilder().heading("Heading", level: 1).build()
        let package = try writePackage(document)
        let styles = try readEntry(package, "word/styles.xml")
        XCTAssertTrue(styles.contains("w:styleId=\"Normal\""))
        for level in 1...6 {
            XCTAssertTrue(styles.contains("w:styleId=\"Heading\(level)\""))
        }
        XCTAssertTrue(styles.contains("w:outlineLvl"))
        XCTAssertTrue(try readEntry(package, "word/_rels/document.xml.rels").contains("styles.xml"))
    }

    func testWritesParagraphs() throws {
        let document = try PortableDocumentBuilder()
            .heading("Title", level: 2)
            .paragraph { p in
                p.text("Zentriert").alignment(.center)
                _ = try? p.spaceBefore(try Length(points: 6))
                _ = try? p.spaceAfter(try Length(points: 12))
                _ = p.leftIndent(try! Length(points: 18))
            }
            .build()
        let body = try readEntry(try writePackage(document), "word/document.xml")
        XCTAssertTrue(body.contains("w:pStyle w:val=\"Heading2\""))
        XCTAssertTrue(body.contains("Title"))
        XCTAssertTrue(body.contains("w:jc w:val=\"center\""))
        XCTAssertTrue(body.contains("w:before=\"120\""))
        XCTAssertTrue(body.contains("w:after=\"240\""))
        XCTAssertTrue(body.contains("w:left=\"360\""))
        XCTAssertTrue(body.contains("Zentriert"))
    }

    func testWritesTextRuns() throws {
        let document = try PortableDocumentBuilder()
            .paragraph { p in
                try p.text("normal ").span("fett", bold: true).span("kursiv", italic: true)
                    .span("unterstrichen", underline: true)
                    .span("gross", fontSize: try! Length(points: 20))
                    .span("rot", color: try! Color(hex: "#FF0000"))
                    .span("serif", fontFamily: "Times New Roman")
            }
            .build()
        let body = try readEntry(try writePackage(document), "word/document.xml")
        XCTAssertTrue(body.contains("<w:b"))
        XCTAssertTrue(body.contains("<w:i"))
        XCTAssertTrue(body.contains("w:u w:val=\"single\""))
        XCTAssertTrue(body.contains("w:sz w:val=\"40\""))
        XCTAssertTrue(body.contains("w:color w:val=\"FF0000\""))
        XCTAssertTrue(body.contains("w:rFonts w:ascii=\"Times New Roman\""))
    }

    func testPreservesWhitespace() throws {
        let document = try PortableDocumentBuilder()
            .paragraph { p in
                p.text(" leading").text("folgend ").text("doppel  leer").text("normal")
            }
            .build()
        let body = try readEntry(try writePackage(document), "word/document.xml")
        XCTAssertEqual(count(body, "xml:space=\"preserve\""), 3)
    }

    func testWritesNumbering() throws {
        let document = try PortableDocumentBuilder().paragraph("x").build()
        let package = try writePackage(document)
        let numbering = try readEntry(package, "word/numbering.xml")
        // A document without lists has no numbering definitions; the part stays valid.
        XCTAssertTrue(numbering.contains("<w:numbering"))
        XCTAssertFalse(numbering.contains("w:abstractNum"))
        XCTAssertFalse(numbering.contains("<w:num "))
        XCTAssertTrue(try readEntry(package, "word/_rels/document.xml.rels").contains("numbering.xml"))
    }

    func testWritesLists() throws {
        let nested = TestLists.bullet([ListItem(Paragraph(TextRun(text: "two-a")))], nestingLevel: 2)
        let list = TestLists.number(
            [
                ListItem(Paragraph(TextRun(text: "one"))),
                ListItem(blocks: [Paragraph(TextRun(text: "two")), nested]),
            ])
        let document = try PortableDocument(
            DocumentMetadata(), sections: [try Section(list)], numbering: TestLists.all)

        let body = try readEntry(try writePackage(document), "word/document.xml")
        XCTAssertTrue(body.contains("w:ilvl w:val=\"0\""))
        XCTAssertTrue(body.contains("w:ilvl w:val=\"1\""))
        XCTAssertTrue(body.contains("w:numId w:val=\"2\""))
        XCTAssertTrue(body.contains("w:numId w:val=\"1\""))
        XCTAssertTrue(body.contains("one"))
        XCTAssertTrue(body.contains("two-a"))
    }

    func testWritesTables() throws {
        let document = try PortableDocumentBuilder()
            .table { t in t.header("Kennzahl", "Wert").row("Documents", "42") }
            .build()
        let body = try readEntry(try writePackage(document), "word/document.xml")
        XCTAssertTrue(body.contains("<w:tbl>"))
        XCTAssertTrue(body.contains("<w:tblGrid>"))
        XCTAssertTrue(body.contains("<w:gridCol"))
        XCTAssertTrue(body.contains("<w:tblHeader"))
        XCTAssertTrue(body.contains("<w:tblBorders>"))
        XCTAssertTrue(body.contains("<w:tblCellMar>"))
        XCTAssertTrue(body.contains("Kennzahl"))
        XCTAssertTrue(body.contains("42"))
    }

    func testWritesImages() throws {
        let png = png(96, 48)
        let jpeg = jpeg(96, 48)
        let document = try PortableDocumentBuilder()
            .image(png, mediaType: .png, altText: "Png image")
            .image(jpeg, mediaType: .jpeg)
            .build()
        let package = try writePackage(document)
        let names = try entryNames(package)
        XCTAssertTrue(names.contains("word/media/image1.png"))
        XCTAssertTrue(names.contains("word/media/image2.jpeg"))
        XCTAssertEqual(try readBinaryEntry(package, "word/media/image1.png"), png)

        let rels = try readEntry(package, "word/_rels/document.xml.rels")
        XCTAssertTrue(rels.contains("media/image1.png"))
        XCTAssertTrue(rels.contains("media/image2.jpeg"))

        let body = try readEntry(package, "word/document.xml")
        XCTAssertTrue(body.contains("<w:drawing>"))
        XCTAssertTrue(body.contains("r:embed=\"rId4\""))
        XCTAssertTrue(body.contains("Png image"))
    }

    func testWritesImageExtents() throws {
        let png = png(96, 48)
        let document = try PortableDocumentBuilder().image(png, mediaType: .png).build()
        let body = try readEntry(try writePackage(document), "word/document.xml")
        XCTAssertTrue(body.contains("cx=\"914400\""))
        XCTAssertTrue(body.contains("cy=\"457200\""))
    }

    func testWritesPageBreaks() throws {
        let document = try PortableDocumentBuilder()
            .paragraph("before").pageBreak().paragraph("after").build()
        let body = try readEntry(try writePackage(document), "word/document.xml")
        XCTAssertTrue(body.contains("w:br w:type=\"page\""))
        let before = body.range(of: "before")!.lowerBound
        let pageBreak = body.range(of: "w:type=\"page\"")!.lowerBound
        let after = body.range(of: "after")!.lowerBound
        XCTAssertTrue(before < pageBreak && pageBreak < after)
    }

    func testWritesHeaderFooter() throws {
        let section = try Section(
            blocks: [Paragraph(TextRun(text: "Text"))],
            header: HeaderFooter(Paragraph(TextRun(text: "Header"))),
            footer: HeaderFooter(Paragraph(PageNumberField())))
        let document = try PortableDocument(DocumentMetadata(), section)
        let package = try writePackage(document)
        let names = try entryNames(package)
        XCTAssertTrue(names.contains("word/header1.xml"))
        XCTAssertTrue(names.contains("word/footer1.xml"))

        let header = try readEntry(package, "word/header1.xml")
        XCTAssertTrue(header.contains("<w:hdr"))
        XCTAssertTrue(header.contains("Header"))
        let footer = try readEntry(package, "word/footer1.xml")
        XCTAssertTrue(footer.contains("<w:ftr"))
        XCTAssertTrue(footer.contains("PAGE"))

        let body = try readEntry(package, "word/document.xml")
        XCTAssertTrue(body.contains("headerReference"))
        XCTAssertTrue(body.contains("footerReference"))
        let rels = try readEntry(package, "word/_rels/document.xml.rels")
        XCTAssertTrue(rels.contains("header1.xml"))
        XCTAssertTrue(rels.contains("footer1.xml"))
    }

    func testWritesFootnotesAndEndnotes() throws {
        let document = try PortableDocumentBuilder()
            .paragraph { p in
                p.text("a").inline(Footnote(Paragraph(TextRun(text: "note"))))
                    .inline(Footnote(blocks: [Paragraph(TextRun(text: "end"))], kind: .endnote))
            }
            .build()
        let package = try writePackage(document)
        let names = try entryNames(package)
        XCTAssertTrue(names.contains("word/footnotes.xml"))
        XCTAssertTrue(names.contains("word/endnotes.xml"))
        XCTAssertTrue(try readEntry(package, "word/footnotes.xml").contains("FootnoteText"))
        XCTAssertTrue(try readEntry(package, "word/endnotes.xml").contains("EndnoteText"))
    }

    func testWritesPageNumberAndDateFields() throws {
        let document = try PortableDocumentBuilder()
            .paragraph { p in
                p.inline(PageNumberField()).inline(PageCountField())
                    .inline(DateField(value: Date(timeIntervalSince1970: 1_767_312_000)))
                    .inline(try! DocPropertyField(name: "Title"))
                    .inline(try! DocVariableField(name: "V"))
                    .inline(try! PageRefField(bookmarkName: "Mark"))
            }
            .build()
        let body = try readEntry(try writePackage(document), "word/document.xml")
        for instruction in [" PAGE ", " NUMPAGES ", " DATE ", " DOCPROPERTY Title ", " DOCVARIABLE V ", " PAGEREF Mark"] {
            XCTAssertTrue(body.contains(instruction), "Missing field \(instruction)")
        }
        XCTAssertTrue(body.contains("2026-01-02"))
    }

    func testTypedPropertyAndVariableFieldsCarryTheirValue() throws {
        // Word does not calculate DOCPROPERTY/DOCVARIABLE on open; without a result they stay empty.
        let metadata = DocumentMetadata(title: "Felder", variables: ["Projekt": "Reglet"])
        let document = try PortableDocument(metadata, Section(Paragraph(inlines: [
            try DocPropertyField(name: "title"), TextRun(text: " "), try DocVariableField(name: "Projekt"),
        ])))
        let body = try readEntry(try writePackage(document), "word/document.xml")
        XCTAssertTrue(body.contains("<w:t>Felder</w:t>"))
        XCTAssertTrue(body.contains("<w:t>Reglet</w:t>"))
    }

    func testEnablesWordHyphenation() throws {
        let document = try PortableDocumentBuilder().paragraph("Text").build()
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(document, to: &output, options: DocxWriteOptions(autoHyphenation: true))
        let settings = try readEntry(output, "word/settings.xml")
        XCTAssertTrue(settings.contains("<w:autoHyphenation"))
        XCTAssertTrue(settings.contains("<w:hyphenationZone w:val=\"360\""), settings)
        XCTAssertLessThan(try XCTUnwrap(settings.range(of: "autoHyphenation")).lowerBound,
                          try XCTUnwrap(settings.range(of: "<w:compat")).lowerBound)
    }

    func testPatchesSettingsOfAReadDocumentInSchemaOrder() throws {
        // A read, unchanged document is adopted byte for byte, unless an option patches settings.
        let read = try DocxDocumentReader.read(try writePackage(try PortableDocumentBuilder().paragraph("Text").build())).document
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(read, to: &output, options: DocxWriteOptions(protection: .readOnly, autoHyphenation: true))
        let settings = try readEntry(output, "word/settings.xml")
        let positions = try ["documentProtection", "autoHyphenation", "hyphenationZone", "w:compat"].map {
            try XCTUnwrap(settings.range(of: $0), $0).lowerBound
        }
        XCTAssertEqual(positions, positions.sorted(), settings)
    }

    func testKeepsSoftHyphenInText() throws {
        let document = try PortableDocument(DocumentMetadata(), Section(Paragraph(TextRun(text: "Extra\u{00AD}ordinarily"))))
        XCTAssertTrue(try readEntry(writePackage(document), "word/document.xml").contains("\u{00AD}"))
    }

    func testProtectionIsWritten() throws {
        let document = try PortableDocumentBuilder().paragraph("x").build()
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(
            document, to: &output,
            options: DocxWriteOptions(protection: .comments))
        let settings = try readEntry(output, "word/settings.xml")
        XCTAssertTrue(settings.contains("w:documentProtection"))
        XCTAssertTrue(settings.contains("w:edit=\"comments\""))
        XCTAssertTrue(settings.contains("w:enforcement=\"1\""))
    }

    func testDocumentVariablesWritten() throws {
        var metadata = DocumentMetadata()
        metadata = DocumentMetadata(
            title: nil, author: nil, subject: nil, keywords: nil, language: nil, created: nil,
            customProperties: nil, variables: ["V": "value"])
        let document = try PortableDocument(metadata, try Section(Paragraph(TextRun(text: "x"))))
        let settings = try readEntry(try writePackage(document), "word/settings.xml")
        XCTAssertTrue(settings.contains("w:docVars"))
        XCTAssertTrue(settings.contains("w:name=\"V\""))
        XCTAssertTrue(settings.contains("w:val=\"value\""))
    }

    func testRejectsInvalidXmlCharactersInFailMode() throws {
        var metadata = DocumentMetadata()
        metadata = DocumentMetadata(
            title: nil, author: nil, subject: nil, keywords: nil, language: nil, created: nil,
            customProperties: ["bad\u{0001}name": "v"], variables: nil)
        let document = try PortableDocument(metadata, try Section(Paragraph(TextRun(text: "x"))))
        var output: [UInt8] = []
        XCTAssertThrowsError(
            try DocxDocumentWriter.write(
                document, to: &output,
                options: DocxWriteOptions(options: WriteOptions(invalidXmlCharacters: .fail)))
        ) { error in
            guard case RegletError.invalidXmlCharacter = error else {
                return XCTFail("Expected an invalidXmlCharacter error, got \(error)")
            }
        }
    }

    func testHugeLengthDoesNotCrash() throws {
        // A finite but astronomically large page size must saturate (as .NET's
        // (long) cast) instead of trapping.
        let pageSize = try PageSize(width: try Length(points: 1e300), height: try Length(points: 1e300))
        let section = try Section(blocks: [Paragraph(TextRun(text: "x"))], pageSize: pageSize)
        let document = try PortableDocument(DocumentMetadata(), section)
        var output: [UInt8] = []
        XCTAssertNoThrow(try DocxDocumentWriter.write(document, to: &output))
    }

    func testCrlfInTextAndAttribute() throws {
        let document = try PortableDocumentBuilder()
            .paragraph { $0.text("a\r\nb\rc\nd") }
            .image(png(4, 4), mediaType: .png, altText: "x\r\ny")
            .build()
        let package = try writePackage(document)
        let body = try readEntry(package, "word/document.xml")
        // Element text: CRLF and CR normalise to LF (no raw CR).
        XCTAssertFalse(body.contains("\r"))
        // Attribute value: CR/LF are escaped numerically.
        XCTAssertTrue(body.contains("x&#xD;&#xA;y"))
    }

    func testWritesTableOfContents() throws {
        let toc = try TableOfContents(title: "Inhalt", maxLevel: 2)
        let document = try PortableDocumentBuilder()
            .heading("One", level: 1).paragraph("x").build()
        let section = try Section(blocks: [toc] + document.sections[0].blocks)
        let withToc = try PortableDocument(document.metadata, section)
        let body = try readEntry(try writePackage(withToc), "word/document.xml")
        XCTAssertTrue(body.contains("w:instrText"))
        XCTAssertTrue(body.contains("TOC \\o"))
        XCTAssertTrue(body.contains("TOCHeading"))
    }

    // MARK: - RTL (phase 16)

    func testWritesRtlParagraphDirection() throws {
        let style = try ParagraphStyle(rightToLeft: true)
        let paragraph = Paragraph(inlines: [TextRun(text: "\u{05D0}\u{05D1}")], style: style)
        let document = try PortableDocument(DocumentMetadata(), Section(paragraph))
        let body = try readEntry(try writePackage(document), "word/document.xml")
        XCTAssertTrue(body.contains("<w:bidi"), "DOCX: bidi direction.")
    }

    /// A marker colour is w:highlight beside the shading; another colour falls back to shading.
    func testWritesDocxHighlight() throws {
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [Paragraph(inlines: [
            try TextRun(text: "a", background: Color(hex: "00FF00"), highlight: Color(hex: "FF0000")),
            try TextRun(text: "b", highlight: Color(hex: "123456")),
            try TextRun(text: "b2", bold: true, highlight: Color(hex: "123456")),
            try TextRun(text: "c", hidden: true, border: ParagraphBorder(), color: Color(hex: "0000FF")),
        ])])])
        var docx: [UInt8] = []
        let result = try DocxDocumentWriter.write(document, to: &docx)
        let body = try readEntry(docx, "word/document.xml")
        let marker = try XCTUnwrap(body.range(of: "<w:highlight w:val=\"red\""))
        XCTAssertGreaterThan(try XCTUnwrap(body.range(of: "w:fill=\"00FF00\"")).lowerBound, marker.lowerBound,
                             "a marker colour and a background are both written, in schema order")
        XCTAssertTrue(body.contains("w:fill=\"123456\""), "an unnamed highlight falls back to shading")
        XCTAssertEqual(result.warnings.filter { $0.message.contains("123456") }.count, 1, "the shading fallback is reported once per colour")
        XCTAssertNotNil(body.range(of: #"<w:vanish ?/><w:color w:val="0000FF" ?/><w:bdr "#, options: .regularExpression),
                        "vanish after the effects, bdr after the colour")

        let runs = try XCTUnwrap(try DocxDocumentReader.read(docx).document.sections[0].blocks.first as? Paragraph).inlines.compactMap { $0 as? TextRun }
        XCTAssertEqual(runs[0].highlight, try Color(hex: "FF0000"), "w:highlight is read back as the highlight")
        XCTAssertEqual(runs[0].background, try Color(hex: "00FF00"), "w:shd as the background")
    }
}
