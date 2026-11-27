import Foundation
import Reglet
import RegletCore
import RegletDocx
import RegletOdt
import RegletPdf

/// Reglet rebuilds of the examples from GemBox.Document.Examples (C#).
/// Not transferable functionality (encryption, signatures, forms, charts,
/// shapes, barcodes, comments, footnotes, change tracking, mail merge,
/// conversion) is documented in the .NET repository.
enum GemBoxSamples {
    static func all() throws -> [Example] {
        var examples: [Example] = []
        examples.append(Example(suite: "gembox", name: "getting-started", document: try gettingStarted()))
        examples.append(Example(suite: "gembox", name: "writing", document: try writing()))
        examples.append(Example(suite: "gembox", name: "character-formatting", document: try characterFormatting()))
        examples.append(Example(suite: "gembox", name: "paragraph-formatting", document: try paragraphFormatting()))
        examples.append(Example(suite: "gembox", name: "lists", document: try lists()))
        examples.append(Example(suite: "gembox", name: "tables", document: try tables()))
        examples.append(Example(suite: "gembox", name: "document-properties", document: try documentProperties()))
        examples.append(Example(suite: "gembox", name: "headers-footers", document: try headersFooters()))
        examples.append(Example(suite: "gembox", name: "pictures", document: try pictures()))
        examples.append(Example(suite: "gembox", name: "page-setup", document: try pageSetup()))
        examples.append(Example(suite: "gembox", name: "unit-conversion", document: try unitConversion()))
        examples.append(Example(suite: "gembox", name: "right-to-left", document: try rightToLeft()))
        examples.append(Example(suite: "gembox", name: "reading", document: try reading()))
        examples.append(Example(suite: "gembox", name: "combining", document: try combining()))
        examples.append(Example(suite: "gembox", name: "find-and-replace", document: try findAndReplace()))

        let invoice = try createInvoiceTemplate()
        var templates = Example(suite: "gembox", name: "templates", document: invoice.document)
        templates.formats = ["docx", "odt"]
        templates.optionsFor = { extensionName in
            switch extensionName {
            case "docx":
                var options = DocxWriteOptions()
                options.template = invoice.docx
                return .docx(options)
            case "odt":
                var options = OdtWriteOptions()
                options.template = invoice.odt
                return .odt(options)
            default:
                return nil
            }
        }
        examples.append(templates)

        var watermarks = Example(suite: "gembox", name: "watermarks", document: try watermarkDocument())
        watermarks.formats = ["pdf"]
        watermarks.optionsFor = { _ in
            var options = PdfWriteOptions()
            options.pageTemplate = PageTemplate(watermark: try! Watermark("CONFIDENTIAL"))
            return .pdf(options)
        }
        examples.append(watermarks)
        return examples
    }

    private static func gettingStarted() throws -> PortableDocument {
        try PortableDocumentBuilder().paragraph("Hello World!").build()
    }

    private static func writing() throws -> PortableDocument {
        try PortableDocumentBuilder()
            .metadata(title: "Writing")
            .paragraph("This is our first paragraph with symbols added on a new line.\nNext line.")
            .paragraph("This is our second paragraph.")
            .build()
    }

    private static func characterFormatting() throws -> PortableDocument {
        try PortableDocumentBuilder()
            .metadata(title: "Character Formatting")
            .defaults(try DocumentDefaults(
                fontFamily: "Arial", fontSize: try Length(points: 16)))
            .heading("Character Formatting", level: 1)
            .paragraph { p in
                _ = p.bold("Bold text").text("\n").italic("Italic text").text("\n").underline("Underlined text")
            }
            .paragraph { p in
                _ = try p
                    .span("Blue text", color: try Color(hex: "0000FF")).text("\n")
                    .span("Font size 24", fontSize: try Length(points: 24)).text("\n")
                    .span("Consolas font", fontFamily: "Consolas")
            }
            .build()
    }

    private static func paragraphFormatting() throws -> PortableDocument {
        try PortableDocumentBuilder()
            .metadata(title: "Paragraph Formatting")
            .paragraph { p in _ = p.text("This paragraph has centered text.").alignment(.center) }
            .paragraph { p in
                _ = p.text("Left indentation is 10 points, right is 20 points.")
                    .leftIndent(try Length(points: 10)).rightIndent(try Length(points: 20))
            }
            .paragraph { p in
                _ = p.text("First line indentation is 40 points.").style(
                    ParagraphStyle.default.with(firstLineIndent: try Length(points: 40)))
            }
            .paragraph { p in
                _ = p.text("Hanging indentation: left 30, first line -30.").style(
                    ParagraphStyle.default
                        .with(leftIndent: try Length(points: 30))
                        .with(firstLineIndent: try Length(points: -30)))
            }
            .paragraph { p in
                _ = try p.text("Space after and before are 10 points.")
                    .spaceBefore(try Length(points: 10)).spaceAfter(try Length(points: 10))
            }
            .build()
    }

    private static func lists() throws -> PortableDocument {
        // List formatting (kind, format, start, number colour and weight) lives in a named
        // numbering definition; lists reference it, so several lists continue each other.
        let bullets = try NumberingDefinition(name: "bullets", levels: [try NumberingLevel(kind: .bullet)])
        let numbering = try NumberingDefinition(name: "numbers", levels: [try NumberingLevel(kind: .number)])

        let nested = try ListBlock(numberingName: "bullets", items: [
            ListItem(Paragraph(TextRun(text: "Sub item 1. a."))),
        ])

        let numbers = try ListBlock(numberingName: "numbers", items: [
            ListItem(Paragraph(TextRun(text: "First item."))),
            ListItem(blocks: [Paragraph(TextRun(text: "Second item.")), nested]),
            ListItem(Paragraph(TextRun(text: "Third item."))),
        ])

        let blocks: [Block] = [
            Heading(.level1, TextRun(text: "Lists")),
            try ListBlock(numberingName: "bullets", items: [
                ListItem(Paragraph(TextRun(text: "Bullet one."))),
                ListItem(Paragraph(TextRun(text: "Bullet two."))),
            ]),
            numbers,
        ]
        return try PortableDocument(
            DocumentMetadata(title: "Lists"), sections: [try Section(blocks: blocks)],
            numbering: [bullets, numbering])
    }

    private static func tables() throws -> PortableDocument {
        var rows: [TableRow] = [
            try TableRow(cells: ["A", "B", "C", "D", "E"].map { TableCell($0) }, isHeader: true)
        ]
        for row in 1...4 {
            rows.append(try TableRow(cells: (1...5).map { TableCell("Cell (\(row),\($0))") }))
        }
        let table = try TableBlock(
            rows: rows,
            columnWidths: Array(repeating: try Length(centimeters: 3), count: 5))

        let blocks: [Block] = [
            Heading(.level1, TextRun(text: "Create Table")),
            table,
        ]
        return try PortableDocument(DocumentMetadata(title: "Create Table"), try Section(blocks: blocks))
    }

    private static func documentProperties() throws -> PortableDocument {
        try PortableDocumentBuilder()
            .metadata(
                title: "My Title",
                author: "ACME Corp",
                subject: "Demonstrates document properties.",
                keywords: ["example", "gembox"],
                language: "de-DE",
                created: ISO8601DateFormatter().date(from: "2026-09-25T00:00:00Z"))
            .heading("Document Properties", level: 1)
            .paragraph("Title, author, subject, keywords, language and creation date.")
            .build()
    }

    private static func headersFooters() throws -> PortableDocument {
        let section = try Section(
            blocks: [
                Paragraph(TextRun(text: "First page.")),
                PageBreak(),
                Paragraph(TextRun(text: "Second page.")),
            ],
            header: HeaderFooter(Paragraph(TextRun(text: "Default Header"))),
            footer: HeaderFooter(
                Paragraph(inlines: [TextRun(text: "Page "), PageNumberField()],
                          style: ParagraphStyle.default.with(alignment: .center))))
        return try PortableDocument(DocumentMetadata(title: "Headers and Footers"), section)
    }

    private static func pictures() throws -> PortableDocument {
        try PortableDocumentBuilder()
            .metadata(title: "Pictures")
            .paragraph("Inline picture:")
            .image(ExampleAssets.solidPng(61, 53, 20, 80, 160), mediaType: .png, altText: "Zahnrad")
            .build()
    }

    private static func pageSetup() throws -> PortableDocument {
        let first = try Section(
            blocks: [Paragraph(TextRun(text: "First section's page (A4, landscape)."))],
            pageSize: .a4,
            orientation: .landscape,
            margins: try PageMargins(
                top: try Length(points: 10), right: try Length(points: 10),
                bottom: try Length(points: 10), left: try Length(points: 10)))

        let second = try Section(
            blocks: [Paragraph(TextRun(text: "Second section's page (Letter, portrait)."))],
            pageSize: .letter,
            margins: .normal)

        return try PortableDocument(DocumentMetadata(title: "Page Setup"), sections: [first, second])
    }

    private static func unitConversion() throws -> PortableDocument {
        let width = try Length(millimeters: 210)
        let height = try Length(millimeters: 297)
        let widthLine = "A4 width: \(format(width.to(.millimeters), 2)) mm = "
            + "\(format(width.to(.centimeters), 2)) cm = "
            + "\(format(width.to(.inches), 3)) in = "
            + "\(format(width.to(.points), 2)) pt"
        let heightLine = "A4 height: \(format(height.to(.millimeters), 2)) mm = "
            + "\(format(height.to(.inches), 3)) in = "
            + "\(format(height.to(.points), 2)) pt"

        return try PortableDocumentBuilder()
            .metadata(title: "Unit Conversion")
            .heading("Units", level: 1)
            .paragraph(widthLine)
            .paragraph(heightLine)
            .build()
    }

    /// Formats a number with up to `decimals` places, trimming trailing zeros
    /// (like the .NET `"0.##"`/`"0.###"` format).
    private static func format(_ value: Double, _ decimals: Int) -> String {
        var text = String(format: "%.\(decimals)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    private static func rightToLeft() throws -> PortableDocument {
        try PortableDocumentBuilder()
            .metadata(title: "Right-to-left text", language: "ar")
            .heading("RTL", level: 1)
            .paragraph("أخذ عن موالية الإمتعاض")
            .paragraph("של תיבת תרומה מלא")
            .table { t in t.header("المبلغ", "الوصف").row("200", "של תיבת תרומה מלא") }
            .build()
    }

    private static func reading() throws -> PortableDocument {
        let bytes = try writeDocx(
            try PortableDocumentBuilder()
                .heading("Reading", level: 1)
                .paragraph("First paragraph. Second sentence.")
                .bulletList("one", "two")
                .build())

        let result = try DocumentReader.read(bytes, format: .docx)
        print("  read: \(result.document.sections.count) section(s), "
            + "\(result.document.sections[0].blocks.count) block(s), "
            + "\(result.warnings.count) warning(s)")
        return result.document
    }

    private static func combining() throws -> PortableDocument {
        let first = try readDocx(try PortableDocumentBuilder()
            .heading("First document", level: 1).paragraph("Content one.").build())
        let second = try readDocx(try PortableDocumentBuilder()
            .heading("Second document", level: 1).paragraph("Content two.").build())

        let blocks = first.sections.flatMap(\.blocks) + second.sections.flatMap(\.blocks)
        return try PortableDocument(
            DocumentMetadata(title: "Merged Files"), try Section(blocks: blocks))
    }

    private static func findAndReplace() throws -> PortableDocument {
        let source = try PortableDocumentBuilder()
            .metadata(title: "Find and Replace")
            .paragraph("Hello %FirstName% %LastName%, from %City%.")
            .paragraph("Your order is ready.")
            .build()

        let replacements = [
            "%FirstName%": "John",
            "%LastName%": "Doe",
            "%City%": "Springfield",
        ]

        let blocks = source.sections[0].blocks.map { replace($0, replacements) }
        return try PortableDocument(source.metadata, try Section(blocks: blocks))
    }

    private static func replace(_ block: Block, _ replacements: [String: String]) -> Block {
        guard let paragraph = block as? Paragraph else { return block }
        let inlines = paragraph.inlines.map { inline -> Inline in
            guard let run = inline as? TextRun else { return inline }
            var text = run.text
            for (key, value) in replacements {
                text = text.replacingOccurrences(of: key, with: value)
            }
            return (try? TextRun(
                text: text, bold: run.bold, italic: run.italic, underline: run.underline,
                fontFamily: run.fontFamily, fontSize: run.fontSize, color: run.color)) ?? run
        }
        return Paragraph(inlines: inlines, style: paragraph.style)
    }

    private static func createInvoiceTemplate()
        throws -> (document: PortableDocument, docx: DocumentTemplate, odt: DocumentTemplate) {
        let placeholderDocument = try PortableDocumentBuilder()
            .paragraph("Rechnung Nr. {{Nummer}}")
            .paragraph("Kunde: {{Kunde}}")
            .paragraph("{{Positionen}}")
            .build()

        let positions = try TableBlock(rows: [
            try TableRow(cells: [TableCell("Date"), TableCell("Betrag")], isHeader: true),
            try TableRow(cells: [TableCell("25.09.2026"), TableCell("210,00")]),
            try TableRow(cells: [TableCell("25.09.2026"), TableCell("35,00")]),
            try TableRow(cells: [TableCell("Summe"), TableCell("245,00")]),
        ])

        func bind(_ bytes: [UInt8]) throws -> DocumentTemplate {
            try DocumentTemplate.fromBytes(bytes)
                .bindText("Nummer", "10203")
                .bindText("Kunde", "ACME Corp")
                .bind("Positionen", positions)
        }

        let document = try PortableDocument(
            DocumentMetadata(title: "Rechnung 10203"),
            try Section(blocks: []))
        return (document, try bind(try writeDocx(placeholderDocument)), try bind(try writeOdt(placeholderDocument)))
    }

    private static func watermarkDocument() throws -> PortableDocument {
        try PortableDocumentBuilder()
            .metadata(title: "Watermarks")
            .heading("Watermarks", level: 1)
            .paragraph("The watermark is placed behind the content on every PDF page.")
            .build()
    }

    private static func readDocx(_ document: PortableDocument) throws -> PortableDocument {
        try DocumentReader.read(try writeDocx(document), format: .docx).document
    }
}
