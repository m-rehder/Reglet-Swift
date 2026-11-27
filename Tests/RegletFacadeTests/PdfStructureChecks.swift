import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletPdf

/// PDF structure recovery (ADR-0033), port of the .NET `PdfStructureChecks`.
final class PdfStructureChecks: XCTestCase {
    private func long(_ word: String) -> String { Array(repeating: word, count: 60).joined(separator: " ") }
    private func p(_ text: String) -> Paragraph { Paragraph(TextRun(text: text)) }
    private func cell(_ text: String) throws -> TableCell { try TableCell(blocks: [p(text)]) }
    private func levels(_ kind: ListKind) throws -> [NumberingLevel] {
        try (0..<NumberingDefinition.maxLevels).map { _ in try NumberingLevel(kind: kind) }
    }

    private func source() throws -> PortableDocument {
        let numbering = [
            try NumberingDefinition(name: "bul", levels: levels(.bullet)),
            try NumberingDefinition(name: "num", levels: levels(.number)),
        ]
        let blocks: [Block] = [
            Heading(.level1, inlines: [TextRun(text: "Haupttitel")]),
            p(long("Alpha")),
            p(long("Beta")),
            Heading(.level2, inlines: [TextRun(text: "Unterkapitel")]),
            try ListBlock(numberingName: "bul", items: [ListItem(blocks: [p("erster Punkt")]), ListItem(blocks: [p("zweiter Punkt")])]),
            try ListBlock(numberingName: "num", items: [ListItem(blocks: [p("eins")]), ListItem(blocks: [p("zwei")]), ListItem(blocks: [p("drei")])]),
            try TableBlock(rows: [
                try TableRow(cells: [cell("Name"), cell("Wert"), cell("Einheit")]),
                try TableRow(cells: [cell("Länge"), cell("12"), cell("cm")]),
                try TableRow(cells: [cell("Breite"), cell("7"), cell("cm")]),
            ]),
            p("Schluss."),
        ]
        return try PortableDocument(DocumentMetadata(), sections: [Section(blocks: blocks)], numbering: numbering)
    }

    private func writePdf(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        try DocumentWriter.write(document, to: &output, format: .pdf)
        return output
    }

    func testRecoversStructure() throws {
        let read = try PdfDocumentReader.read(try writePdf(source()), options: PdfReadOptions(recoverStructure: true))
        let blocks = read.document.sections.flatMap(\.blocks)
        let headings = blocks.compactMap { $0 as? Heading }
        XCTAssertEqual(headings.count, 2)
        XCTAssertEqual(headings.first?.level, .level1)
        XCTAssertEqual(headings.last?.level, .level2)
        let longParagraphs = blocks.compactMap { $0 as? Paragraph }.filter { $0.inlines.reduce(0) { $0 + (($1 as? TextRun)?.text.utf16.count ?? 0) } > 100 }
        XCTAssertEqual(longParagraphs.count, 2)
        let lists = blocks.compactMap { $0 as? ListBlock }
        XCTAssertEqual(lists.count, 2)
        XCTAssertEqual(lists.reduce(0) { $0 + $1.items.count }, 5)
        let table = try XCTUnwrap(blocks.compactMap { $0 as? TableBlock }.first)
        XCTAssertEqual(table.rows.count, 3)
        XCTAssertEqual(table.rows[0].cells.count, 3)
        XCTAssertTrue(blocks.last is Paragraph)

        var docx: [UInt8] = []
        try DocumentWriter.write(read.document, to: &docx, format: .docx)
        XCTAssertGreaterThan(docx.count, 500)
    }

    func testDropsRepeatedFooters() throws {
        var blocks: [Block] = []
        for page in 0..<4 {
            blocks.append(p("Seite \(page): " + long("Gamma")))
            if page < 3 { blocks.append(PageBreak()) }
        }
        let document = try PortableDocument(
            DocumentMetadata(), sections: [Section(blocks: blocks, footer: HeaderFooter(p("Vertraulich")))])
        let read = try PdfDocumentReader.read(try writePdf(document), options: PdfReadOptions(recoverStructure: true))
        let text = read.document.sections.flatMap(\.blocks).compactMap { $0 as? Paragraph }
            .flatMap(\.inlines).compactMap { $0 as? TextRun }.map(\.text).joined()
        XCTAssertFalse(text.contains("Vertraulich"))
        XCTAssertTrue(text.contains("Gamma"))
        XCTAssertTrue(read.warnings.contains { $0.message.contains("header and footer") })
    }

    func testRecoversImages() throws {
        let png = [UInt8](Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!)
        let document = try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [
            p("Vor dem Bild"),
            try ImageBlock(png, mediaType: .png, width: Length(points: 100), height: Length(points: 60)),
            p("Nach dem Bild"),
        ])])
        let read = try PdfDocumentReader.read(try writePdf(document), options: PdfReadOptions(recoverStructure: true))
        let blocks = read.document.sections.flatMap(\.blocks)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertTrue(blocks[0] is Paragraph)
        let image = try XCTUnwrap(blocks[1] as? ImageBlock)
        XCTAssertEqual(image.mediaType, .png)
        XCTAssertTrue(blocks[2] is Paragraph)
        XCTAssertEqual(try XCTUnwrap(image.width).points, 100, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(image.height).points, 60, accuracy: 1)
        let meta = try ImageMetadataReader.read(data: image.data, mediaType: .png)
        XCTAssertEqual(meta.pixelWidth, 1)
        XCTAssertEqual(meta.pixelHeight, 1)
    }

    func testJoinsBlocksAcrossPages() throws {
        var blocks: [Block] = []
        for i in 0..<30 {
            blocks.append(Heading(.level2, inlines: [TextRun(text: "Abschnitt \(i)")]))
            blocks.append(p((0..<(140 + i)).map { "wort\($0 % 13)" }.joined(separator: " ") + "."))
        }
        blocks.append(try TableBlock(rows: try (0..<70).map { r in
            try TableRow(cells: [cell("Zeile \(r)"), cell("x"), cell("\(r)")])
        }))
        let read = try PdfDocumentReader.read(
            try writePdf(PortableDocument(DocumentMetadata(), sections: [Section(blocks: blocks)])),
            options: PdfReadOptions(recoverStructure: true))
        let recovered = read.document.sections.flatMap(\.blocks)
        XCTAssertEqual(read.document.sections.count, 1)
        XCTAssertEqual(recovered.compactMap { $0 as? Heading }.count, 30)
        XCTAssertEqual(recovered.compactMap { $0 as? Paragraph }.count, 30)
        XCTAssertEqual(recovered.compactMap { $0 as? TableBlock }.count, 1)
        XCTAssertEqual(recovered.compactMap { $0 as? TableBlock }.first?.rows.count, 70)

        // Two columns of prose, written as a borderless table.
        let proseRows = try (0..<10).map { i in
            try TableRow(cells: [cell("Zeile links \(i) mit etwas Fließtext"), cell("Zeile rechts \(i) mit etwas Fließtext")])
        }
        let columns = try PdfDocumentReader.read(
            try writePdf(PortableDocument(DocumentMetadata(), sections: [Section(blocks: [
                try TableBlock(rows: proseRows, border: ParagraphBorder(style: .none)),
            ])])),
            options: PdfReadOptions(recoverStructure: true))
        XCTAssertFalse(columns.document.sections.flatMap(\.blocks).contains { $0 is TableBlock })
        let columnText = columns.document.sections.flatMap(\.blocks).compactMap { $0 as? Paragraph }
            .flatMap { $0.inlines.compactMap { ($0 as? TextRun)?.text } }.joined()
        let lastLinks = columnText.range(of: "links", options: .backwards)!.lowerBound
        XCTAssertTrue(lastLinks < columnText.range(of: "rechts")!.lowerBound, "left column before right column")
        XCTAssertTrue(columns.warnings.contains { $0.message.contains("multi-column") })

        let png = [UInt8](Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!)
        let scan = try PdfDocumentReader.read(
            try writePdf(PortableDocument(DocumentMetadata(), sections: [Section(blocks: [
                try ImageBlock(png, mediaType: .png, width: Length(points: 200), height: Length(points: 200)),
            ])])),
            options: PdfReadOptions(recoverStructure: true))
        XCTAssertTrue(scan.warnings.contains { $0.message.contains("OCR") })
    }

    func testReadsRealColumns() throws {
        let paragraphs: [Block] = try (0..<12).map { i in
            let text = (0..<(70 + i * 3)).map { "spalte\(i)x\($0 % 9)" }.joined(separator: " ") + "."
            return Paragraph(inlines: [TextRun(text: text)], style: try ParagraphStyle(spaceAfter: Length(points: 8)))
        }
        let read = try PdfDocumentReader.read(
            try writePdf(PortableDocument(DocumentMetadata(), sections: [Section(blocks: paragraphs, textColumns: 2)])),
            options: PdfReadOptions(recoverStructure: true))
        XCTAssertTrue(read.warnings.contains { $0.message.contains("multi-column") })
        for paragraph in read.document.sections.flatMap(\.blocks).compactMap({ $0 as? Paragraph }) {
            let text = paragraph.inlines.compactMap { ($0 as? TextRun)?.text }.joined()
            let ids = Set(text.split(separator: " ").map { String($0.prefix(while: { $0 != "x" })) })
            XCTAssertEqual(ids.count, 1, "a recovered paragraph mixes \(ids.count) source paragraphs")
        }
    }

    private func handMadePdf(_ objects: [String]) -> [UInt8] {
        var output: [UInt8] = Array("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (i, object) in objects.enumerated() {
            offsets.append(output.count)
            output.append(contentsOf: Array("\(i + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = output.count
        var tail = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { tail += String(format: "%010d 00000 n \n", offset) }
        tail += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        output.append(contentsOf: Array(tail.utf8))
        return output
    }

    private func stream(_ dictionary: String, _ data: String) -> String {
        "<< \(dictionary) /Length \(data.utf8.count) >>\nstream\n\(data)\nendstream"
    }

    private func recoverBlocks(_ content: String) throws -> (blocks: [Block], warnings: [ReadWarning]) {
        let pdf = handMadePdf([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
            stream("", content),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        ])
        let read = try PdfDocumentReader.read(pdf, options: PdfReadOptions(recoverStructure: true))
        return (read.document.sections.flatMap(\.blocks), read.warnings)
    }

    private func allText(_ blocks: [Block]) -> String {
        blocks.compactMap { $0 as? Paragraph }
            .map { $0.inlines.compactMap { ($0 as? TextRun)?.text }.joined() }.joined(separator: " ")
    }

    func testLeavesOutRotatedText() throws {
        let (blocks, warnings) = try recoverBlocks("BT /F1 12 Tf 72 780 Td (Haupttext) Tj ET BT /F1 8 Tf 0 1 -1 0 20 400 Tm (Stempel) Tj ET")
        let text = allText(blocks)
        XCTAssertTrue(text.contains("Haupttext") && !text.contains("Stempel"), text)
        XCTAssertTrue(warnings.contains { $0.message.contains("rotated") })
    }

    func testReadsGlyphNamesFromDifferences() throws {
        let pdf = handMadePdf([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
            stream("", "BT /F1 12 Tf 72 780 Td (\\013rst \\014 \\015 o\\016ce) Tj ET"),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /BaseEncoding /WinAnsiEncoding /Differences [11 /fi /nu /alpha /ffi] >> >>",
        ])
        let read = try PdfDocumentReader.read(pdf, options: PdfReadOptions(recoverStructure: true))
        let text = allText(read.document.sections.flatMap(\.blocks))
        XCTAssertTrue(text.contains("first \u{03BD} \u{03B1} office"), text)
    }

    func testKeepsSubscriptsInTheLine() throws {
        let (blocks, _) = try recoverBlocks("BT /F1 10 Tf 72 700 Td (m) Tj ET BT /F1 6 Tf 79 697 Td (2) Tj ET BT /F1 10 Tf 90 700 Td (und mehr) Tj ET")
        XCTAssertTrue(allText(blocks).contains("m2 und mehr"), allText(blocks))
    }

    func testReadsColumnsAroundAWideLine() throws {
        var content = ""
        for line in 0..<24 {
            let y = 780 - line * 14
            let n = String(format: "%02d", line)
            if line >= 10 && line < 14 {
                content += "BT /F1 10 Tf 72 \(y) Td (breit\(n) aaa bbb ccc ddd eee fff ggg hhh iii jjj kkk lll mmm nnn ooo ppp qqq rrr sss ttt uuu vvv www xxx) Tj ET "
                continue
            }
            content += "BT /F1 10 Tf 72 \(y) Td (links\(n) aaa bbb ccc ddd eee fff ggg hhh iii jjj kkk) Tj ET "
            content += "BT /F1 10 Tf 306 \(y) Td (rechts\(n) aaa bbb ccc ddd eee fff ggg hhh iii jjj kk) Tj ET "
        }
        let (blocks, _) = try recoverBlocks(content)
        let text = allText(blocks)
        func at(_ key: String) -> Int? { text.range(of: key).map { text.distance(from: text.startIndex, to: $0.lowerBound) } }
        guard let l9 = at("links09"), let r0 = at("rechts00"), let r9 = at("rechts09"), let b10 = at("breit10"),
              let b13 = at("breit13"), let l14 = at("links14"), let l23 = at("links23"), let r14 = at("rechts14") else {
            return XCTFail(String(text.prefix(300)))
        }
        XCTAssertTrue(l9 < r0 && r9 < b10 && b13 < l14 && l23 < r14, String(text.prefix(300)))
    }

    private func recoverWithFormulas(_ content: String, formulas: Bool = true) throws -> [Block] {
        let pdf = handMadePdf([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
            stream("", content),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        ])
        let read = try PdfDocumentReader.read(pdf, options: PdfReadOptions(recoverStructure: true, recoverFormulas: formulas))
        return read.document.sections.flatMap(\.blocks)
    }

    private func walk(_ node: MathNode) -> [MathNode] {
        let children: [MathNode?]
        switch node {
        case let row as MathRow: children = row.items
        case let fraction as MathFraction: children = [fraction.numerator, fraction.denominator]
        case let script as MathScript: children = [script.base, script.superscript, script.subscriptNode]
        case let radical as MathRadical: children = [radical.radicand, radical.degree]
        default: children = []
        }
        return [node] + children.compactMap { $0 }.flatMap { walk($0) }
    }

    func testRecoversFractionAndScript() throws {
        var content = ""
        for line in 0..<4 {
            content += "BT /F1 10 Tf 72 \(780 - line * 14) Td (Dies ist ein langer Absatz mit vielen Worten damit die Zeile breit genug wird und Fliesstext bleibt.) Tj ET "
        }
        content += "BT /F1 10 Tf 200 600 Td (x =) Tj ET 228 602 34 0.5 re f BT /F1 10 Tf 238 610 Td (a+b) Tj ET BT /F1 10 Tf 242 592 Td (2c) Tj ET "
        content += "BT /F1 10 Tf 250 520 Td (y = x) Tj ET BT /F1 6 Tf 277 524 Td (2) Tj ET "
        let equations = try recoverWithFormulas(content).compactMap { $0 as? Equation }
        XCTAssertEqual(equations.count, 2)
        XCTAssertTrue(walk(equations[0].root).contains { $0 is MathFraction })
        XCTAssertTrue(walk(equations[1].root).contains { ($0 as? MathScript).flatMap { ($0.superscript as? MathText)?.text } == "2" })
        let plain = try recoverWithFormulas(content, formulas: false)
        XCTAssertFalse(plain.contains { $0 is Equation }, "formulas are opt-in")
    }

    // A PDF that the library's writer made (EQUATION_OUT) for x = (-b ± sqrt(b^2 - 4ac)) / 2a and a sum, an integral and a cube root (operators drawn as lines).
    private static let ownFormulaPdf = "JVBERi0xLjcKJeLjz9MKOSAwIG9iago8PC9UeXBlIC9Gb250IC9TdWJ0eXBlIC9UeXBlMSAvQmFzZUZvbnQgL0hlbHZldGljYSAvRW5jb2RpbmcgL1dpbkFuc2lFbmNvZGluZyA+PgplbmRvYmoKMTEgMCBvYmoKPDwvVHlwZSAvRm9udCAvU3VidHlwZSAvVHlwZTEgL0Jhc2VGb250IC9IZWx2ZXRpY2EtT2JsaXF1ZSAvRW5jb2RpbmcgL1dpbkFuc2lFbmNvZGluZyA+PgplbmRvYmoKMTUgMCBvYmoKPDwgL0xlbmd0aCA3MTYgL0ZpbHRlciAvRmxhdGVEZWNvZGUgPj4Kc3RyZWFtCniclVbJbhRBDL33V9QRhPRSZZc3CTgQFnEAsYw45RKWsCiAGIGAv0dVPUt3mEmD5ubxs5/tZ1efPEu3b588OX18P+W7d9O9+6fDvdWQU/ut3w8nD0sqJa0uBqNkEgiWtHo73Hj1df3h3fpmWn0aHqyGB09Oh5OHX9eff1ye7+KVg/FoE4+koFRJxgVZxqC/tvEOUyBx+BXInS3k2x5BaqgayZghnEyhWlKGSFq/Gy6G5zNnK+ASyWpGpIqQlKG69TxC3gK5gdhRvRN5vcDdDcwyRZyRlqvsXzwaOs+fA4VApSSrhKqUPg8UBs7NUmClpsuBwhHNhwXG6XLgXGDNRTI00uXwcl7s9P9SU80wi1lnDtfLmUA90XK9BhshDlZLVhmk47DowLC4CKL6v/V/200mhjbQnk89zGdXAQVM6xRxvoBggc9SvFkYcQTUa7JGjucFH2urwKf+59cuFG0WaiYWsyYWLXDjZLnCsjSx7CyK7E0rUhBzg6EWTxoByjJx0SBwk9M2yAED9zyjwK4Wt1EASYV5yxgoeVTAl2MN2WG6MNUFdbPhHxeERsJgjxnmziImUElnmN0uHll5FbBY0tAd5NdSNZbhHUPQvFDO9rIIuMzT/HXj+uCd+pnw6Otl2VCqtcm7t/1pXSe2NjS3jRQCmfro2zHy6FoQ6gZFdFAGdSm4QioljQKPjSGLJ/UA+4gRkFG3lH59yCtUG/cCUj6ojv0IPBBROocS103gL4i6QTe9yQtTC4M0kpN2Xlw/Ac65reMUcXZjaY9ruxFTyPelJAbhOeTs5kKWUsA+x7xdghgk1/9iRgTTecduHX+mmBsp7VeEo+mPmZG5WRymTUzMFdp9tleD2VC56U3Bsr0j01dh5yDwLMlQ2ruw+E6xIXqmPfnfx+oVyIgZK7BcQDFieHaH959IvPSJpNr0NgZ5ev7mw5VvpD85HfIRCmVuZHN0cmVhbQplbmRvYmoKOCAwIG9iago8PC9UeXBlIC9QYWdlIC9QYXJlbnQgMiAwIFIgL1Jlc291cmNlcyA0IDAgUiAvTWVkaWFCb3ggWzAgMCA1OTUuMjc1NTkgODQxLjg4OTc2IF0vU3RydWN0UGFyZW50cyAwIC9Db250ZW50cyAxNSAwIFIgPj4KZW5kb2JqCjcgMCBvYmoKPDwvVHlwZSAvU3RydWN0RWxlbSAvUyAvRG9jdW1lbnQgL1AgNiAwIFIgL0sgWzEwIDAgUiAxMiAwIFIgMTMgMCBSIDE0IDAgUiBdPj4KZW5kb2JqCjEwIDAgb2JqCjw8L1R5cGUgL1N0cnVjdEVsZW0gL1MgL1AgL1AgNyAwIFIgL1BnIDggMCBSIC9LIDw8L1R5cGUgL01DUiAvUGcgOCAwIFIgL01DSUQgMCA+Pj4+CmVuZG9iagoxMiAwIG9iago8PC9UeXBlIC9TdHJ1Y3RFbGVtIC9TIC9Gb3JtdWxhIC9QIDcgMCBSIC9QZyA4IDAgUiAvQWx0IChNaXR0ZXJuYWNodHNmb3JtZWwpIC9LIDw8L1R5cGUgL01DUiAvUGcgOCAwIFIgL01DSUQgMSA+Pj4+CmVuZG9iagoxMyAwIG9iago8PC9UeXBlIC9TdHJ1Y3RFbGVtIC9TIC9Gb3JtdWxhIC9QIDcgMCBSIC9QZyA4IDAgUiAvSyA8PC9UeXBlIC9NQ1IgL1BnIDggMCBSIC9NQ0lEIDIgPj4+PgplbmRvYmoKMTQgMCBvYmoKPDwvVHlwZSAvU3RydWN0RWxlbSAvUyAvUCAvUCA3IDAgUiAvUGcgOCAwIFIgL0sgPDwvVHlwZSAvTUNSIC9QZyA4IDAgUiAvTUNJRCAzID4+Pj4KZW5kb2JqCjE2IDAgb2JqCjw8L051bXMgWzAgWzEwIDAgUiAxMiAwIFIgMTMgMCBSIDE0IDAgUiBdXT4+CmVuZG9iago2IDAgb2JqCjw8L1R5cGUgL1N0cnVjdFRyZWVSb290IC9LIFs3IDAgUiBdL1BhcmVudFRyZWUgMTYgMCBSIC9QYXJlbnRUcmVlTmV4dEtleSAxID4+CmVuZG9iagoyIDAgb2JqCjw8L1R5cGUgL1BhZ2VzIC9LaWRzIFs4IDAgUiBdL0NvdW50IDEgPj4KZW5kb2JqCjEgMCBvYmoKPDwvVHlwZSAvQ2F0YWxvZyAvUGFnZXMgMiAwIFIgL1N0cnVjdFRyZWVSb290IDYgMCBSIC9NYXJrSW5mbyA8PC9NYXJrZWQgdHJ1ZSA+Pi9WaWV3ZXJQcmVmZXJlbmNlcyA8PC9EaXNwbGF5RG9jVGl0bGUgdHJ1ZSA+Pi9NZXRhZGF0YSA1IDAgUiA+PgplbmRvYmoKMyAwIG9iago8PC9Qcm9kdWNlciAoUG9ydGFibGVEb2NzKSA+PgplbmRvYmoKNSAwIG9iago8PCAvTGVuZ3RoIDM3NyAvVHlwZSAvTWV0YWRhdGEgL1N1YnR5cGUgL1hNTCA+PgpzdHJlYW0KPD94cGFja2V0IGJlZ2luPSLvu78iIGlkPSJXNU0wTXBDZWhpSHpyZVN6TlRjemtjOWQiPz4KPHg6eG1wbWV0YSB4bWxuczp4PSJhZG9iZTpuczptZXRhLyI+CjxyZGY6UkRGIHhtbG5zOnJkZj0iaHR0cDovL3d3dy53My5vcmcvMTk5OS8wMi8yMi1yZGYtc3ludGF4LW5zIyI+CjxyZGY6RGVzY3JpcHRpb24gcmRmOmFib3V0PSIiIHhtbG5zOnBkZj0iaHR0cDovL25zLmFkb2JlLmNvbS9wZGYvMS4zLyIgeG1sbnM6ZGM9Imh0dHA6Ly9wdXJsLm9yZy9kYy9lbGVtZW50cy8xLjEvIj4KPHBkZjpQcm9kdWNlcj5Qb3J0YWJsZURvY3M8L3BkZjpQcm9kdWNlcj4KPC9yZGY6RGVzY3JpcHRpb24+CjwvcmRmOlJERj4KPC94OnhtcG1ldGE+Cjw/eHBhY2tldCBlbmQ9InciPz4KZW5kc3RyZWFtCmVuZG9iago0IDAgb2JqCjw8L0ZvbnQgPDwvRjEgOSAwIFIgL0YyIDExIDAgUiA+Pj4+CmVuZG9iagp4cmVmCjAgMTcKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAxODc5IDAwMDAwIG4gCjAwMDAwMDE4MjMgMDAwMDAgbiAKMDAwMDAwMjAzNyAwMDAwMCBuIAowMDAwMDAyNTQwIDAwMDAwIG4gCjAwMDAwMDIwODIgMDAwMDAgbiAKMDAwMDAwMTczMCAwMDAwMCBuIAowMDAwMDAxMTM4IDAwMDAwIG4gCjAwMDAwMDEwMDUgMDAwMDAgbiAKMDAwMDAwMDAxNSAwMDAwMCBuIAowMDAwMDAxMjMxIDAwMDAwIG4gCjAwMDAwMDAxMTEgMDAwMDAgbiAKMDAwMDAwMTMzMSAwMDAwMCBuIAowMDAwMDAxNDYzIDAwMDAwIG4gCjAwMDAwMDE1NjkgMDAwMDAgbiAKMDAwMDAwMDIxNiAwMDAwMCBuIAowMDAwMDAxNjY5IDAwMDAwIG4gCnRyYWlsZXIKPDwvU2l6ZSAxNyAvUm9vdCAxIDAgUiAvSW5mbyAzIDAgUiA+PgpzdGFydHhyZWYKMjU5MQolJUVPRgo="

    func testRecoversFormulaFromOwnPdf() throws {
        let bytes = [UInt8](Data(base64Encoded: Self.ownFormulaPdf)!)
        let read = try PdfDocumentReader.read(bytes, options: PdfReadOptions(recoverStructure: true, recoverFormulas: true))
        let equations = read.document.sections.flatMap(\.blocks).compactMap { $0 as? Equation }
        XCTAssertEqual(equations.count, 2)
        let second = walk(equations[1].root)
        XCTAssertEqual(second.compactMap { ($0 as? MathNary)?.op }, ["∑", "∫"])
        XCTAssertTrue(second.contains { (($0 as? MathRadical)?.degree as? MathText)?.text == "3" })
        let fraction = walk(equations[0].root).compactMap { $0 as? MathFraction }.first
        XCTAssertNotNil(fraction)
        XCTAssertTrue(walk(fraction!.numerator).contains { $0 is MathRadical })
        XCTAssertTrue(walk(fraction!.numerator).contains { ($0 as? MathScript).flatMap { ($0.superscript as? MathText)?.text } == "2" })
        XCTAssertEqual(walk(fraction!.denominator).compactMap { ($0 as? MathText)?.text }.joined(), "2a")
    }

    func testRecoversOperatorsDrawnAsPaths() throws {
        func t(_ text: String) throws -> MathNode { try MathText(text) }
        let prose = "Dies ist ein langer Absatz mit vielen Worten damit die Zeile breit genug wird und Fliesstext bleibt."
        var blocks: [Block] = [Paragraph(inlines: [TextRun(text: prose)])]
        for op in "∑∏∫∬∮⋃⋂" {
            blocks.append(Equation(try MathRow([t("y"), t("="), MathNary(op, body: t("x"), lower: t("0"), upper: t("9"))])))
            blocks.append(Paragraph(inlines: [TextRun(text: prose)]))
        }
        blocks.append(Equation(try MathRow([t("z"), t("="), MathRadical(t("w"), degree: t("3"))])))
        let pdf = try writePdf(try PortableDocument(DocumentMetadata(), sections: [Section(blocks: blocks)]))
        let read = try PdfDocumentReader.read(pdf, options: PdfReadOptions(recoverStructure: true, recoverFormulas: true))
        let nodes = read.document.sections.flatMap(\.blocks).compactMap { $0 as? Equation }.flatMap { walk($0.root) }
        let naries = nodes.compactMap { $0 as? MathNary }
        XCTAssertEqual(String(naries.map(\.op)), "∑∏∫∬∮⋃⋂")
        XCTAssertTrue(naries.allSatisfy { $0.lower != nil && $0.upper != nil })
        XCTAssertTrue(nodes.contains { (($0 as? MathRadical)?.degree as? MathText)?.text == "3" })
    }

    func testReadsUnicodeMathItalics() throws {
        // Word writes variables as mathematical italic letters (U+1D465 for x) and function names as plain letters.
        let cmap = "/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CMapName /T def 1 begincodespacerange <00> <FF> endcodespacerange 3 beginbfchar <41> <D835DC65> <42> <0073> <43> <0069> endbfchar endcmap CMapName currentdict /CMap defineresource pop end end"
        var content = ""
        for line in 0..<4 {
            content += "BT /F2 10 Tf 72 \(780 - line * 14) Td (Dies ist ein langer Absatz mit vielen Worten damit die Zeile breit genug wird und Fliesstext bleibt.) Tj ET "
        }
        content += "BT /F1 10 Tf 250 600 Td (A) Tj ET BT /F2 10 Tf 258 600 Td (=) Tj ET BT /F1 10 Tf 268 600 Td (BCn) Tj ET BT /F1 10 Tf 288 600 Td (A) Tj ET"
        let pdf = handMadePdf([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /Font << /F1 5 0 R /F2 7 0 R >> >> >>",
            stream("", content),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /ToUnicode 6 0 R >>",
            stream("", cmap),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        ])
        let read = try PdfDocumentReader.read(pdf, options: PdfReadOptions(recoverStructure: true, recoverFormulas: true))
        let equations = read.document.sections.flatMap(\.blocks).compactMap { $0 as? Equation }
        XCTAssertEqual(equations.count, 1)
        let texts = walk(equations[0].root).compactMap { $0 as? MathText }
        XCTAssertTrue(texts.contains { $0.text == "x" && $0.style == .italic })
        XCTAssertTrue(texts.contains { $0.text.contains("sin") && $0.style == .normal })
        XCTAssertFalse(texts.contains { $0.text.unicodeScalars.contains { $0.value >= 0x1D400 } })
    }

    func testLeavesChartLabelsAlone() throws {
        // The same "y = x²" that is recovered on its own stays text inside a chart (axis with ticks, curve).
        var content = ""
        for line in 0..<4 {
            content += "BT /F1 10 Tf 72 \(780 - line * 14) Td (Dies ist ein langer Absatz mit vielen Worten damit die Zeile breit genug wird und Fliesstext bleibt.) Tj ET "
        }
        content += "200 470 m 200 580 l S 200 470 m 400 470 l S 196 500 m 204 500 l S 196 520 m 204 520 l S 196 540 m 204 540 l S 196 560 m 204 560 l S "
        content += "210 480 m 260 560 l 330 500 l 390 570 l S "
        content += "BT /F1 10 Tf 212 545 Td (y = x) Tj ET BT /F1 6 Tf 239 549 Td (2) Tj ET "
        XCTAssertFalse(try recoverWithFormulas(content).contains { $0 is Equation })
    }

    func testLeavesProseRulesAlone() throws {
        var content = ""
        for line in 0..<4 {
            content += "BT /F1 10 Tf 72 \(780 - line * 14) Td (Dies ist ein langer Absatz mit vielen Worten damit die Zeile breit genug wird und Fliesstext bleibt.) Tj ET "
        }
        content += "72 776.5 200 0.5 re f 72 738 300 0.5 re f 10 10 m 5 c 7 y S" // also a broken curve: no crash
        XCTAssertFalse(try recoverWithFormulas(content).contains { $0 is Equation })
    }

    func testReadsNarrowGutter() throws {
        var content = ""
        for line in 0..<20 {
            let y = 780 - line * 14
            let n = String(format: "%02d", line)
            content += "BT /F1 10 Tf 72 \(y) Td (links\(n) aaa bbb ccc ddd eee fff ggg hhh iii jjj kkk) Tj ET "
            content += "BT /F1 10 Tf 306 \(y) Td (rechts\(n) aaa bbb ccc ddd eee fff ggg hhh iii jjj kk) Tj ET "
        }
        let (blocks, _) = try recoverBlocks(content)
        XCTAssertFalse(blocks.contains { $0 is TableBlock })
        let text = allText(blocks)
        let last = text.range(of: "links19")?.lowerBound
        let first = text.range(of: "rechts00")?.lowerBound
        XCTAssertTrue(last != nil && first != nil && last! < first!, String(text.prefix(200)))
    }

    func testRecoversImageInForm() throws {
        let pdf = handMadePdf([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /Font << /F1 7 0 R >> /XObject << /Fm1 5 0 R >> >> >>",
            stream("", "BT /F1 12 Tf 72 780 Td (Text oben) Tj ET q 1 0 0 1 100 500 cm /Fm1 Do Q"),
            stream("/Type /XObject /Subtype /Form /BBox [0 0 100 50] /Resources << /XObject << /Im1 6 0 R >> >>", "q 100 0 0 50 0 0 cm /Im1 Do Q"),
            stream("/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8", "ABC"),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        ])
        let read = try PdfDocumentReader.read(pdf, options: PdfReadOptions(recoverStructure: true))
        let blocks = read.document.sections.flatMap(\.blocks)
        XCTAssertEqual(blocks.count, 2, "\(blocks.map { String(describing: type(of: $0)) })")
        XCTAssertTrue(blocks[0] is Paragraph)
        XCTAssertEqual((blocks[1] as? ImageBlock)?.mediaType, .png)
    }

    func testKeepsListWhenNextStartsFurtherLeft() throws {
        let document = try PortableDocument(
            DocumentMetadata(),
            sections: [Section(blocks: [
                try ListBlock(numberingName: "bul", items: [ListItem(blocks: [p("tief a")]), ListItem(blocks: [p("tief b")])], nestingLevel: 2),
                try ListBlock(numberingName: "bul", items: [ListItem(blocks: [p("flach c")])]),
            ])],
            numbering: [try NumberingDefinition(name: "bul", levels: levels(.bullet))])
        let read = try PdfDocumentReader.read(try writePdf(document), options: PdfReadOptions(recoverStructure: true))
        func flatten(_ list: ListBlock) -> String {
            list.items.flatMap(\.blocks).map { block -> String in
                if let q = block as? Paragraph { return q.inlines.compactMap { ($0 as? TextRun)?.text }.joined() }
                if let inner = block as? ListBlock { return flatten(inner) }
                return ""
            }.joined()
        }
        let text = read.document.sections.flatMap(\.blocks).compactMap { $0 as? ListBlock }.map(flatten).joined()
        XCTAssertTrue(text.contains("tief a") && text.contains("tief b") && text.contains("flach c"), text)
    }

    func testLeavesDefaultReaderAlone() throws {
        let read = try PdfDocumentReader.read(try writePdf(source()))
        XCTAssertFalse(read.document.sections.flatMap(\.blocks).contains { $0 is Heading || $0 is ListBlock || $0 is TableBlock })
    }
}
