import Foundation
import XCTest
@testable import RegletCore
import RegletDocx
import RegletOdt
@testable import RegletPdf
@testable import RegletValidation
import RegletXlsx

/// ADR-0044: the document validator (port of the .NET `ValidationChecks`).
final class ValidationChecks: XCTestCase {
    static func sample() throws -> PortableDocument {
        let table = try TableBlock(rows: [
            try TableRow(cells: [TableCell("A"), TableCell("B")], isHeader: true),
            try TableRow(cells: [TableCell("1"), TableCell("2")]),
        ])
        return try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Heading(.level1, TextRun(text: "Report")), Paragraph(TextRun(text: "Body text.")), table,
        ])])
    }

    static func docx(_ document: PortableDocument? = nil) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(try document ?? sample(), to: &output)
        return output
    }

    static func odt(_ document: PortableDocument? = nil) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try OdtDocumentWriter.write(try document ?? sample(), to: &output)
        return output
    }

    static func pdf(_ options: PdfWriteOptions = .default) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(try sample(), to: &output, options: options)
        return output
    }

    static func xlsx() throws -> [UInt8] {
        let workbook = Workbook()
        let sheet = try workbook.addWorksheet("S")
        try sheet.cell("A1").setValue(.text("x"))
        try sheet.cell("A2").formula = "SUM(B1:B3)"
        try sheet.merge("C1:D1")
        sheet.pageSetup = SheetPageSetup(fitToPagesWide: 1, fitToPagesTall: 0, printArea: try CellRange("A1:D5"), repeatRows: 1...1)
        var output: [UInt8] = []
        try XlsxWorkbookWriter.write(workbook, to: &output)
        return output
    }

    static func validate(_ data: [UInt8]) throws -> ValidationReport { try DocumentValidator.validate(data) }

    /// The entries of a package in order.
    static func entries(_ package: [UInt8]) throws -> [(name: String, data: [UInt8])] {
        let zip = try ZipReader(package)
        return try zip.allEntries.map { ($0.name, try zip.read($0)) }
    }

    /// A package from entries; the mimetype entry is stored unless `compressMimetype`.
    static func zip(_ entries: [(name: String, data: [UInt8])], compressMimetype: Bool = false) throws -> [UInt8] {
        let writer = ZipWriter()
        for (name, data) in entries { _ = try writer.add(name, data, store: name == "mimetype") }
        var bytes = writer.finalize()
        // The writer stores data that deflate does not shrink; mark the first local header as deflated instead.
        if compressMimetype { bytes[8] = 8 }
        return bytes
    }

    /// The package with its XML parts changed by `change` (part name, text) and extra entries appended.
    static func rewrite(_ package: [UInt8], _ change: (String, String) -> String, _ extra: [(String, String)] = []) throws -> [UInt8] {
        let changed = try entries(package).map { entry -> (name: String, data: [UInt8]) in
            guard entry.name.hasSuffix(".xml") || entry.name.hasSuffix(".rels") else { return entry }
            return (entry.name, Array(change(entry.name, String(decoding: entry.data, as: UTF8.self)).utf8))
        }
        return try zip(changed + extra.map { ($0.0, Array($0.1.utf8)) })
    }

    private func describe(_ report: ValidationReport) -> String { report.issues.map(\.description).joined(separator: "; ") }

    func testAcceptsRegletOutput() throws {
        let docx = try Self.validate(try Self.docx())
        XCTAssertEqual(docx.format, "DOCX")
        XCTAssertEqual(docx.issues, [], describe(docx))
        let odt = try Self.validate(try Self.odt())
        XCTAssertEqual(odt.format, "ODT")
        XCTAssertEqual(odt.issues, [], describe(odt))
        let pdf = try Self.validate(try Self.pdf())
        XCTAssertEqual(pdf.format, "PDF")
        XCTAssertEqual(pdf.issues, [], describe(pdf))
        let xlsx = try Self.validate(try Self.xlsx())
        XCTAssertEqual(xlsx.format, "XLSX")
        XCTAssertEqual(xlsx.issues, [], describe(xlsx))
        let text = try Self.validate(Array("plain text".utf8))
        XCTAssertFalse(text.isValid)
        XCTAssertEqual(text.format, "unknown")
    }

    func testFindsOoxmlPackageFaults() throws {
        let docx = try Self.docx()
        let broken = try Self.validate(try Self.rewrite(docx) { name, text in name == "word/styles.xml" ? String(text.prefix(text.count / 2)) : text })
        XCTAssertTrue(broken.errors.contains { $0.part == "word/styles.xml" && $0.message.contains("well-formed") }, describe(broken))
        let target = try Self.validate(try Self.rewrite(docx) { name, text in
            name == "word/_rels/document.xml.rels" ? text.replacingOccurrences(of: "styles.xml", with: "missing.xml") : text
        })
        XCTAssertTrue(target.errors.contains { $0.message.contains("word/missing.xml") }, describe(target))
        let duplicate = try Self.validate(try Self.rewrite(docx) { name, text in
            name == "word/_rels/document.xml.rels" ? text.replacingOccurrences(of: #"Id="rId2""#, with: #"Id="rId1""#) : text
        })
        XCTAssertTrue(duplicate.errors.contains { $0.message.contains("occurs twice") }, describe(duplicate))
        let untyped = try Self.validate(try Self.rewrite(docx, { $1 }, [("word/extra.bin", "x")]))
        XCTAssertTrue(untyped.errors.contains { $0.part == "word/extra.bin" && $0.message.contains("content type") }, describe(untyped))
        let noMain = try Self.validate(try Self.rewrite(docx) { name, text in
            name == "_rels/.rels" ? text.replacingOccurrences(of: #"officeDocument""#, with: #"other""#) : text
        })
        XCTAssertTrue(noMain.errors.contains { $0.message.contains("main part") }, describe(noMain))
    }

    func testFindsOoxmlSchemaFaults() throws {
        let docx = try Self.docx()
        let schema = try Self.validate(try Self.rewrite(docx) { name, text in
            name == "word/document.xml" ? text.replacingOccurrences(of: "<w:body>", with: "<w:body><w:bogus/>") : text
        })
        XCTAssertTrue(schema.errors.contains { $0.part == "word/document.xml" && $0.line != nil && $0.message.contains("bogus") },
                      "an element the schema does not allow is an error with its line: \(describe(schema))")
        let value = try Self.validate(try Self.rewrite(docx) { name, text in
            name == "word/document.xml" ? text.replacingOccurrences(of: #"w:val="Heading1""#, with: #"w:val="Heading1" w:bad="1""#) : text
        })
        XCTAssertTrue(value.errors.contains { $0.message.contains("bad") }, "an undeclared attribute is an error: \(describe(value))")
        let cellType = try Self.validate(try Self.rewrite(try Self.xlsx()) { name, text in
            name == "xl/worksheets/sheet1.xml" ? text.replacingOccurrences(of: #"t="s""#, with: #"t="zz""#) : text
        })
        XCTAssertEqual(cellType.format, "XLSX")
        XCTAssertTrue(cellType.errors.contains { $0.part == "xl/worksheets/sheet1.xml" && $0.message.contains("'zz'") }, describe(cellType))
        // hexBinary lengths count octets: a solid fill's ARGB colour (ST_UnsignedIntHex, 4 octets) is valid.
        let workbook = Workbook()
        let sheet = try workbook.addWorksheet("S")
        try sheet.cell("A1").setValue(.text("x"))
        try sheet.cell("A1").style.fill = Color(hex: "D9D9D9")
        var filled: [UInt8] = []
        try XlsxWorkbookWriter.write(workbook, to: &filled)
        let fill = try Self.validate(filled)
        XCTAssertEqual(fill.issues, [], describe(fill))
        let tooLong = try Self.validate(try Self.rewrite(filled) { name, text in
            name == "xl/styles.xml" ? text.replacingOccurrences(of: #"rgb="FFD9D9D9""#, with: #"rgb="FFD9D9D9AA""#) : text
        })
        XCTAssertTrue(tooLong.errors.contains { $0.message.contains("FFD9D9D9AA") }, describe(tooLong))
        let order = try Self.validate(try Self.rewrite(docx) { name, text in
            // w:pPr must come first in a paragraph.
            name == "word/document.xml" ? text.replacingOccurrences(of: "<w:p>", with: "<w:p><w:r/><w:pPr/>") : text
        })
        XCTAssertTrue(order.errors.contains { $0.message.contains("pPr") }, "the sequence order is checked: \(describe(order))")
        let types = try Self.validate(try Self.rewrite(docx) { name, text in
            name == "[Content_Types].xml" ? text.replacingOccurrences(of: "<Default ", with: "<Default Bogus=\"1\" ") : text
        })
        XCTAssertTrue(types.errors.contains { $0.part == "[Content_Types].xml" && $0.message.contains("Bogus") }, describe(types))
    }

    func testAppliesMarkupCompatibility() throws {
        let docx = try Self.docx()
        // Reglet declares w14, wps and wpg ignorable at the root; the checks below change that list.
        func root(_ text: String, _ ignorable: String) -> String {
            text.replacingOccurrences(of: "<w:document ", with: #"<w:document xmlns:x="urn:example" "#)
                .replacingOccurrences(of: #"mc:Ignorable="w14 wps wpg""#, with: "mc:Ignorable=\"\(ignorable)\"")
        }
        let ignorable = try Self.validate(try Self.rewrite(docx) { name, text in
            name == "word/document.xml"
                ? root(text, "x w14 wps wpg").replacingOccurrences(of: "<w:body>", with: #"<w:body><x:unknown/><w:p w14:paraId="1"/>"#)
                : text
        })
        XCTAssertEqual(ignorable.issues, [], "ignorable and Office extension markup is accepted: \(describe(ignorable))")
        let alternate = try Self.validate(try Self.rewrite(docx) { name, text in
            name == "word/document.xml"
                ? root(text, "w14 wps wpg").replacingOccurrences(
                    of: "<w:body>",
                    with: #"<w:body><mc:AlternateContent><mc:Choice Requires="x"><x:new/></mc:Choice><mc:Fallback><w:p/></mc:Fallback></mc:AlternateContent>"#)
                : text
        })
        XCTAssertEqual(alternate.issues, [], "AlternateContent falls back when a choice needs an unknown namespace: \(describe(alternate))")
        let strict = try Self.validate(try Self.rewrite(docx) { name, text in
            name == "word/document.xml"
                ? root(text, "wps wpg").replacingOccurrences(of: "<w:body>", with: #"<w:body><x:unknown/><w:p w14:paraId="1"/>"#)
                : text
        })
        XCTAssertTrue(strict.issues.contains { $0.severity == .warning && $0.message.contains("2010/wordml") && $0.line != nil },
                      "an undeclared Office extension is a warning with its line: \(describe(strict))")
        XCTAssertTrue(strict.errors.contains { $0.message.contains("urn:example") }, "an unknown namespace that is not ignorable is an error")
    }

    func testFindsOdfFaults() throws {
        let entries = try Self.entries(try Self.odt())
        let reordered = try Self.validate(try Self.zip(Array(entries.dropFirst()) + [entries[0]]))
        XCTAssertTrue(reordered.errors.contains { $0.part == "mimetype" && $0.message.contains("first") }, describe(reordered))
        let compressed = try Self.validate(try Self.zip(entries, compressMimetype: true))
        XCTAssertTrue(compressed.errors.contains { $0.message.contains("uncompressed") }, describe(compressed))
        let extra = try Self.validate(try Self.zip(entries + [("Pictures/extra.png", [1, 2, 3])]))
        XCTAssertTrue(extra.errors.contains { $0.message.contains("not in the manifest") }, describe(extra))
        let missing = try Self.validate(try Self.zip(entries.filter { $0.name != "styles.xml" }))
        XCTAssertTrue(missing.errors.contains { $0.message.contains("'styles.xml', which is not in the package") }, describe(missing))
        let malformed = try Self.validate(try Self.zip(entries.map { $0.name == "content.xml" ? ($0.name, Array("<office:document-content".utf8)) : $0 }))
        XCTAssertTrue(malformed.errors.contains { $0.part == "content.xml" }, describe(malformed))
    }

    func testLoadsTheOdfSchemas() throws {
        // Loading compiles every pattern of the ODF 1.3 and 1.4 schemas (class subtraction included).
        let manifest = try XCTUnwrap(try Self.entries(try Self.odt()).first { $0.name == "META-INF/manifest.xml" })
        for version in ["1.3", "1.4"] {
            let changed = String(decoding: manifest.data, as: UTF8.self)
                .replacingOccurrences(of: #"manifest:version="1.3""#, with: "manifest:version=\"\(version)\"")
            let entries = try Self.entries(try Self.odt()).map { $0.name == manifest.name ? ($0.name, Array(changed.utf8)) : $0 }
            let report = try Self.validate(try Self.zip(entries))
            XCTAssertEqual(report.issues, [], "\(version): \(describe(report))")
        }
        let regex = try Datatype.pattern(#"[\i-[:]][\c-[:]]*"#)
        func matches(_ text: String) -> Bool { regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
        XCTAssertTrue(matches("ooow"))
        XCTAssertTrue(matches("_x.1"))
        XCTAssertFalse(matches("a:b"), "the colon is subtracted from the name characters")
        XCTAssertFalse(matches("1a"), "a digit is no name start")
        XCTAssertFalse(try Datatype.pattern("a$").firstMatch(in: "a", range: NSRange(location: 0, length: 1)) != nil, "$ is a literal")
    }

    /// Stage 2: the ODF RELAX NG schema, foreign markup removed first; Reglet's ODT passes it.
    func testValidatesOdfSchema() throws {
        let categories = ["a", "b", "c"]
        let border = try ParagraphBorder(style: .single, width: Length(points: 1), color: Color(hex: "0000FF"))
        let table = try TableBlock(rows: [try TableRow(cells: [TableCell("x")])], border: border, cellPadding: Length(points: 4))
        let rich = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Heading(.level1, TextRun(text: "Heading")),
            try Chart(.pie, [try ChartSeries("p", [1, 2, 3])], categories: categories),
            try Chart(.column, [try ChartSeries("c", [1, 2, 3])], categories: categories),
            table,
            Paragraph(inlines: [
                TextRun(text: "a "), try TrackedChange(id: 0, kind: .insertion, author: "Ann"), TextRun(text: "new"), try TrackedChangeEnd(id: 0),
            ]),
        ])])
        let odt = try Self.odt(rich)
        let report = try Self.validate(odt)
        XCTAssertEqual(report.format, "ODT")
        XCTAssertEqual(report.issues, [], "headings, charts, a bordered table and a tracked change are valid ODF: \(describe(report))")

        let element = try Self.validate(try Self.rewrite(odt) { name, text in
            name == "content.xml"
                ? text.replacingOccurrences(of: "<office:text>", with: #"<office:text><text:bogus xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"/>"#)
                : text
        })
        XCTAssertTrue(element.errors.contains { $0.part == "content.xml" && $0.line != nil && $0.message.contains("text:bogus") }, describe(element))
        let value = try Self.validate(try Self.rewrite(odt) { name, text in
            name == "styles.xml" ? text.replacingOccurrences(of: #"fo:margin-top="12pt""#, with: #"fo:margin-top="12xx""#) : text
        })
        XCTAssertTrue(value.errors.contains { $0.message.contains("'12xx'") && $0.message.contains("fo:margin-top") }, describe(value))
        let foreign = try Self.validate(try Self.rewrite(odt) { name, text in
            name == "content.xml"
                ? text.replacingOccurrences(
                    of: "<office:text>",
                    with: #"<office:text><x:extra xmlns:x="urn:example" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" x:a="1"><text:bogus/></x:extra>"#)
                : text
        })
        XCTAssertEqual(foreign.issues, [], "foreign markup is removed before validation (extended conformance): \(describe(foreign))")
    }

    func testFindsPdfFaults() throws {
        let pdf = try Self.pdf()
        var text = String(decoding: pdf.map { UInt16($0) }, as: UTF16.self)
        func latin1(_ text: String) -> [UInt8] { text.unicodeScalars.map { UInt8($0.value) } }
        // The first in-use entry of the cross-reference table, 3 bytes off.
        let marker = try XCTUnwrap(text.range(of: " 65535 f"))
        let entryStart = text.index(marker.lowerBound, offsetBy: " 65535 f \n".count)
        let entryEnd = text.index(entryStart, offsetBy: 10)
        let offset = try XCTUnwrap(Int(text[entryStart..<entryEnd]))
        var shiftedText = text
        shiftedText.replaceSubrange(entryStart..<entryEnd, with: String(format: "%010d", offset + 3))
        let shifted = try Self.validate(latin1(shiftedText))
        XCTAssertTrue(shifted.errors.contains { $0.part == "object 1" && $0.message.contains("does not point") }, describe(shifted))
        let truncated = try Self.validate(Array(pdf.dropLast(20)))
        XCTAssertTrue(truncated.errors.contains { $0.message.contains("%%EOF") }, describe(truncated))
        text = text.replacingOccurrences(of: "startxref", with: "startxrex")
        let noXref = try Self.validate(latin1(text))
        XCTAssertTrue(noXref.errors.contains { $0.message.contains("cross-reference") }, describe(noXref))
        let encrypted = try Self.pdf(PdfWriteOptions(encryption: PdfEncryptionOptions(userPassword: "user", ownerPassword: "owner")))
        XCTAssertTrue(try Self.validate(encrypted).isValid, "an encrypted PDF is checked without its password")
    }

    func testToleratesHostilePartNames() throws {
        // A name whose lowercase form is longer (İ) before the _rels folder, and a rels part outside one.
        let report = try Self.validate(try Self.rewrite(try Self.docx(), { $1 }, [
            ("İİİ/_rels/x.xml.rels", #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"/>"#),
            ("odd.rels", #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"/>"#),
        ]))
        XCTAssertTrue(report.issues.contains { $0.message.contains("'İİİ/x.xml', which is not in the package") }, describe(report))
        XCTAssertTrue(report.issues.contains { $0.part == "odd.rels" && $0.message.contains("outside a _rels folder") }, describe(report))
    }

    /// Stage 3: page tree, page boxes, content, fonts and stream lengths (edits keep every byte offset).
    func testFindsPdfStructureFaults() throws {
        let text = String(decoding: try Self.pdf().map { UInt16($0) }, as: UTF16.self)
        func edit(_ pattern: String, _ replace: (String) -> String) throws -> ValidationReport {
            let regex = try NSRegularExpression(pattern: pattern)
            let match = try XCTUnwrap(regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), "the sample PDF contains \(pattern)")
            let range = try XCTUnwrap(Range(match.range, in: text))
            let replaced = replace(String(text[range]))
            XCTAssertEqual(replaced.count, text[range].count, "the edit keeps the length")
            var edited = text
            edited.replaceSubrange(range, with: replaced)
            return try Self.validate(edited.unicodeScalars.map { UInt8($0.value) })
        }
        let count = try edit(#"/Type /Pages /Kids \[\d+ 0 R \]/Count 1 "#) { $0.replacingOccurrences(of: "/Count 1", with: "/Count 2") }
        XCTAssertTrue(count.errors.contains { $0.message.contains("/Count is 2") }, describe(count))
        let parent = try edit(#"/Parent \d+ 0 R"#) { "/Parent 9" + $0.dropFirst(9) }
        XCTAssertTrue(parent.errors.contains { $0.message.contains("/Parent") }, describe(parent))
        let box = try edit(#"/MediaBox \[0 0 [0-9.]+"#) { "/MediaBox [0 0 0" + String(repeating: " ", count: $0.count - 16) }
        XCTAssertTrue(box.errors.contains { $0.part == "page 1" && $0.message.contains("MediaBox") }, describe(box))
        let font = try edit(#"/Font <</F1 "#) { _ in "/Font <</G1 " }
        XCTAssertTrue(font.errors.contains { $0.message.contains("Tf selects the font /F1") }, describe(font))
        // Three bytes short ends inside the data (one more would only reach the line break before endstream, which is allowed).
        let length = try edit(#"/Length [1-9]\d\d+"#) { match in
            let value = Int(match.dropFirst(8))! - 3
            let digits = String(value)
            return "/Length " + String(repeating: "0", count: match.count - 8 - digits.count) + digits
        }
        XCTAssertTrue(length.errors.contains { $0.message.contains("endstream") }, describe(length))
        let subtype = try edit(#"/Subtype /(Type0|TrueType|Type1)"#) { "/Subtype /" + String(repeating: "X", count: $0.count - 10) }
        XCTAssertTrue(subtype.errors.contains { $0.message.contains("unknown /Subtype") }, describe(subtype))
    }

    /// A hand-made PDF with correct offsets, so content and annotation faults stand alone.
    private static func handMadePdf(_ content: String, _ annotation: String) -> [UInt8] {
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R /Annots [6 0 R] >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            annotation,
        ]
        var text = "%PDF-1.7\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(text.utf8.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = text.utf8.count
        text += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { text += String(format: "%010d", offset) + " 00000 n \n" }
        text += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Array(text.utf8)
    }

    func testFindsPdfContentFaults() throws {
        let good = try Self.validate(Self.handMadePdf("q BT /F1 12 Tf 10 10 Td (x) Tj ET Q", "<< /Type /Annot /Subtype /Link /Rect [0 0 10 10] >>"))
        XCTAssertEqual(good.issues, [], "the hand-made PDF is valid: \(describe(good))")
        let bad = try Self.validate(Self.handMadePdf("q BT /F2 12 Tf (x) Tj xyz Q Q", "<< /Type /Annot /Subtype /Link >>"))
        for expected in ["unknown operator 'xyz'", "font /F2", "not closed with ET", "q never saved", "no valid /Rect"] {
            XCTAssertTrue(bad.errors.contains { $0.part == "page 1" && $0.message.contains(expected) }, "\(expected): \(describe(bad))")
        }
    }

    /// Audit 2026-11-24 (§37): hostile input gives a report, never a crash, and costs bounded memory.
    func testWithstandsHostileInput() throws {
        // A page tree 2000 levels deep would exhaust the stack if it were walked to the bottom.
        var text = "%PDF-1.7\n"
        var offsets: [Int] = []
        func add(_ body: String) {
            offsets.append(text.utf8.count)
            text += "\(offsets.count) 0 obj\n\(body)\nendobj\n"
        }
        let depth = 2000
        add("<< /Type /Catalog /Pages 2 0 R >>")
        for level in 0..<depth {
            let number = 2 + level
            add("<< /Type /Pages /Kids [\(number + 1) 0 R] /Count 1\(level > 0 ? " /Parent \(number - 1) 0 R" : "") >>")
        }
        add("<< /Type /Page /Parent \(depth + 1) 0 R /MediaBox [0 0 10 10] /Resources << >> >>")
        let xref = text.utf8.count
        text += "xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { text += String(format: "%010d", offset) + " 00000 n \n" }
        text += "trailer\n<< /Size \(offsets.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        let deep = try Self.validate(Array(text.utf8))
        XCTAssertTrue(deep.errors.contains { $0.message.contains("nested deeper") }, describe(deep))

        // An ODF package with an entry twice is a finding, not an exception (renamed in the bytes, which the CRC does not cover).
        let entries = try Self.entries(try Self.odt())
        let styles = try XCTUnwrap(entries.first { $0.name == "styles.xml" })
        var doubled = try Self.zip(entries + [("stylez.xml", styles.data)])
        let from = Array("stylez.xml".utf8), to = Array("styles.xml".utf8)
        var index = 0
        while index + from.count <= doubled.count {
            if Array(doubled[index..<(index + from.count)]) == from { doubled.replaceSubrange(index..<(index + from.count), with: to) }
            index += 1
        }
        let twice = try Self.validate(doubled)
        XCTAssertTrue(twice.errors.contains { $0.message.contains("occurs twice") }, describe(twice))

        // Validations derive their patterns privately: the schema does not grow, and parallel checks agree.
        let odt = try Self.odt()
        _ = try Self.validate(odt)
        let before = OdfSchemaValidation.document13PatternCount
        var counts = [Int](repeating: -1, count: 8)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 8) { slot in
            let count = (try? Self.validate(odt).issues.count) ?? -2
            lock.lock()
            counts[slot] = count
            lock.unlock()
        }
        XCTAssertEqual(counts, [Int](repeating: 0, count: 8), "parallel ODF validations all pass")
        XCTAssertEqual(OdfSchemaValidation.document13PatternCount, before, "the schema's patterns do not grow across validations")
        let docx = try Self.docx()
        DispatchQueue.concurrentPerform(iterations: 4) { _ in XCTAssertEqual((try? Self.validate(docx).issues.count) ?? -2, 0) }
    }

    func testReportsWhatStopsACheck() throws {
        // A non-ZIP after the PK signature: a finding, not an exception.
        let report = try Self.validate(Array("PK\u{3}\u{4}garbage".utf8))
        XCTAssertFalse(report.isValid)
        var cancelled = false
        XCTAssertThrowsError(try DocumentValidator.validate(try Self.odt()) { defer { cancelled = true }; return cancelled }, "cancellation is thrown on")
    }

    func testStopsAtTheIssueLimit() throws {
        let extra = (0..<1_200).map { ("word/extra\($0).bin", "x") }
        let report = try Self.validate(try Self.rewrite(try Self.docx(), { $1 }, extra))
        XCTAssertEqual(report.issues.count, DocumentValidator.maxIssues)
        XCTAssertTrue(report.truncated)
        XCTAssertEqual(report.format, "DOCX")
    }
}
