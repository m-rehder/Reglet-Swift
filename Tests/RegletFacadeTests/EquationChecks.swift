import XCTest
@testable import Reglet
@testable import RegletCore
@testable import RegletDocx
@testable import RegletOdt
@testable import RegletPdf

/// Equations (ADR-0031), port of the .NET `EquationChecks`.
final class EquationChecks: XCTestCase {
    private func t(_ text: String, _ style: MathTextStyle? = nil) throws -> MathNode { try MathText(text, style: style) }
    private func row(_ items: MathNode...) throws -> MathNode { try MathRow(items) }

    private func quadratic() throws -> Equation {
        Equation(
            try row(
                t("x"), t("="),
                MathFraction(
                    row(t("−"), t("b"), t("±"), MathRadical(row(MathScript(t("b"), superscript: t("2")), t("−"), t("4"), t("a"), t("c")))),
                    row(t("2"), t("a")))),
            altText: "Mitternachtsformel")
    }

    private func sum() throws -> Equation {
        Equation(try row(
            MathNary("∑", body: MathScript(t("x"), subscript: t("i")), lower: MathRow([t("i"), t("="), t("1")]), upper: t("n")),
            t("="),
            MathNary("∫", body: row(t("f"), MathDelimiter(open: "(", close: ")", [t("t")]), t("d"), t("t")), lower: t("0"), upper: t("1")),
            t("+"), MathRadical(t("y"), degree: t("3"))))
    }

    private func document() throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [
            Paragraph(TextRun(text: "Vorher")), try quadratic(), try sum(), Paragraph(TextRun(text: "Nachher")),
        ])])
    }

    private func write(_ document: PortableDocument, _ format: DocumentFormat) throws -> (bytes: [UInt8], warnings: [String]) {
        var output: [UInt8] = []
        let result = try DocumentWriter.write(document, to: &output, format: format)
        return (output, result.warnings.map(\.message))
    }

    private func part(_ bytes: [UInt8], _ name: String) throws -> String {
        guard let data = try ZipReader(bytes).read(name) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private func shape(_ node: MathNode) -> String {
        switch node {
        case let n as MathText: return "t[\(n.text)|\(n.style)]"
        case let n as MathRow: return "r(" + n.items.map(shape).joined(separator: ",") + ")"
        case let n as MathFraction: return "f(\(shape(n.numerator)),\(shape(n.denominator)))"
        case let n as MathScript:
            return "s(\(shape(n.base)),\(n.subscriptNode.map(shape) ?? "-"),\(n.superscript.map(shape) ?? "-"))"
        case let n as MathRadical: return "q(\(shape(n.radicand)),\(n.degree.map(shape) ?? "-"))"
        case let n as MathNary: return "n\(n.op)(\(n.lower.map(shape) ?? "-"),\(n.upper.map(shape) ?? "-"),\(shape(n.body)))"
        case let n as MathDelimiter:
            return "d\(n.open.map(String.init) ?? "")\(n.close.map(String.init) ?? "")(" + n.items.map(shape).joined(separator: ",") + ")"
        default: return "?"
        }
    }

    private func equations(_ read: ReadResult) -> [Equation] {
        read.document.sections[0].blocks.compactMap { $0 as? Equation }
    }

    func testRejectsInvalidNodes() throws {
        XCTAssertThrowsError(try MathText(""))
        XCTAssertThrowsError(try MathRow([]))
        XCTAssertThrowsError(try MathScript(t("x")))
        XCTAssertThrowsError(try MathNary("x", body: t("y")))
        XCTAssertThrowsError(try MathDelimiter(open: "x", close: ")", [t("y")]))
        XCTAssertEqual(try MathText("x").style, .italic)
        XCTAssertEqual(try MathText("2").style, .normal)
        var deep = try t("x")
        XCTAssertThrowsError(try { for _ in 0..<100 { deep = try MathScript(deep, superscript: t("2")) } }())
    }

    func testDocxRoundTrip() throws {
        let (bytes, _) = try write(document(), .docx)
        let xml = try part(bytes, "word/document.xml")
        XCTAssertTrue(xml.contains("<m:oMathPara") && xml.contains("<m:f>") && xml.contains("<m:rad>") && xml.contains("<m:nary>"))
        let read = try DocumentReader.read(bytes, format: .docx)
        let found = equations(read)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(shape(found[0].root), shape(try quadratic().root))
        XCTAssertEqual(shape(found[1].root), shape(try sum().root))
        XCTAssertEqual(read.document.sections[0].blocks.count, 4)
    }

    func testOdtRoundTrip() throws {
        let (bytes, _) = try write(document(), .odt)
        let content = try part(bytes, "Object 1/content.xml")
        XCTAssertTrue(content.contains("<math:mfrac>") && content.contains("<math:msqrt>"))
        XCTAssertTrue(try part(bytes, "META-INF/manifest.xml").contains("application/vnd.oasis.opendocument.formula"))
        let read = try DocumentReader.read(bytes, format: .odt)
        let found = equations(read)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(shape(found[0].root), shape(try quadratic().root))
        XCTAssertEqual(shape(found[1].root), shape(try sum().root))
        XCTAssertEqual(found[0].altText, "Mitternachtsformel")

        // The alignment goes into the paragraph style of the equation and comes back.
        let aligned = try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [
            Equation(try t("a"), alignment: .left), Equation(try t("b")), Equation(try t("c"), alignment: .right),
        ])])
        let alignedBytes = try write(aligned, .odt).bytes
        XCTAssertTrue(try part(alignedBytes, "content.xml").contains("<text:p text:style-name=\"MathRight\">"))
        let back = equations(try DocumentReader.read(alignedBytes, format: .odt))
        XCTAssertEqual(back.map(\.alignment), [.left, nil, .right])
    }

    func testDrawsInTableCells() throws {
        // A formula and a diagram in table cells are drawn (they were left out with a warning).
        let table = try TableBlock(rows: [TableRow(cells: [
            TableCell(blocks: [try quadratic()]), TableCell(blocks: [try DiagramChecks.sample()]),
        ])])
        let (pdf, warnings) = try write(try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [table])]), .pdf)
        XCTAssertFalse(warnings.contains { $0.contains("not rendered") }, warnings.joined(separator: " | "))
        let read = try PdfDocumentReader.read(pdf)
        let text = read.document.sections.flatMap { (section: Section) in section.blocks }.compactMap { $0 as? Paragraph }
            .flatMap { (paragraph: Paragraph) in paragraph.inlines }.compactMap { ($0 as? TextRun)?.text }.joined()
        XCTAssertTrue(text.contains("Verarbeiten"), text)
        XCTAssertTrue(String(decoding: pdf, as: UTF8.self).contains("/S /Formula"))

        // DOCX: the formula in the cell comes back as a formula, without an extra paragraph or warning.
        let (docx, _) = try write(try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [table])]), .docx)
        let back = try DocxDocumentReader.read(docx)
        let cellBlocks = (back.document.sections[0].blocks[0] as! TableBlock).rows[0].cells[0].blocks
        XCTAssertEqual(cellBlocks.count, 1)
        XCTAssertTrue(cellBlocks.first is Equation)
        XCTAssertFalse(back.warnings.contains { $0.message.lowercased().contains("equation") })

        // ODT: the diagram in the cell is shrunk with its text, and node text is centred vertically.
        let odt = try write(try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [table])]), .odt).bytes
        let odtContent = try part(odt, "content.xml")
        let sizeRegex = try NSRegularExpression(pattern: "fo:font-size=\"([0-9.]+)pt\"")
        let fontSizes = sizeRegex.matches(in: odtContent, range: NSRange(odtContent.startIndex..., in: odtContent)).map {
            Double((odtContent as NSString).substring(with: $0.range(at: 1)))!
        }
        XCTAssertTrue(!fontSizes.isEmpty && fontSizes.max()! < 11, "\(fontSizes)")
        XCTAssertTrue(odtContent.contains("draw:textarea-vertical-align=\"middle\""))

        // The diagram is shrunk to the cell with its text: the node text is smaller than the 11 pt it has at full size.
        let xml = String(decoding: try XCTUnwrap(try ZipReader(docx).read("word/document.xml")), as: UTF8.self)
        let group = String(xml[xml.range(of: "<wpg:wgp")!.lowerBound...])
        let regex = try NSRegularExpression(pattern: "<w:sz w:val=\"(\\d+)\"")
        let sizes = regex.matches(in: group, range: NSRange(group.startIndex..., in: group)).map {
            Int((group as NSString).substring(with: $0.range(at: 1)))!
        }
        XCTAssertTrue(!sizes.isEmpty && sizes.max()! < 22, "\(sizes)")
        XCTAssertTrue(group.contains("lIns=\"") && !group.contains("lIns=\"91440\""), "text margins scaled with the diagram")
    }

    func testPdfAndBands() throws {
        let (pdf, _) = try write(document(), .pdf)
        XCTAssertEqual(String(decoding: pdf.prefix(4), as: UTF8.self), "%PDF")
        let header = HeaderFooter(blocks: [try quadratic()])
        let withHeader = try PortableDocument(
            DocumentMetadata(), sections: [try Section(blocks: [Paragraph(TextRun(text: "x"))], header: header)])
        let docx = try write(withHeader, .docx).warnings
        let odt = try write(withHeader, .odt).warnings
        XCTAssertTrue(docx.contains { $0.contains("equation in a header") })
        XCTAssertTrue(odt.contains { $0.contains("equation in the header") })
    }
}
