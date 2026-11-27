import Foundation
import Reglet
import RegletCore
import RegletPdf

/// Reglet rebuilds of the examples from the PDFsharp.Samples repository
/// (MigraDoc and accessibility examples). The low-level PDFsharp examples
/// (Canvas, XForms, encryption, signatures) are not transferable.
enum PdfSharpSamples {
    static func all() throws -> [Example] {
        var examples: [Example] = []
        examples.append(Example(suite: "pdfsharp", name: "hello-world", document: try helloWorld()))
        examples.append(Example(suite: "pdfsharp", name: "paragraph-layout", document: try paragraphLayout()))
        examples.append(Example(suite: "pdfsharp", name: "tables", document: try tables()))
        examples.append(Example(suite: "pdfsharp", name: "hello-migradoc", document: try helloMigraDoc()))
        examples.append(Example(suite: "pdfsharp", name: "accessibility", document: try accessibility()))

        var pageFurniture = Example(suite: "pdfsharp", name: "page-furniture", document: try pageFurnitureDocument())
        pageFurniture.optionsFor = { extensionName in
            guard extensionName == "pdf" else { return nil }
            var options = PdfWriteOptions()
            options.pageTemplate = PageTemplate(
                watermark: try! Watermark("ENTWURF"),
                pageFrame: try! PageFrame())
            return .pdf(options)
        }
        examples.append(pageFurniture)
        return examples
    }

    /// MigraDoc HelloWorld: bold, colored text and page-centered page number.
    private static func helloWorld() throws -> PortableDocument {
        let blocks: [Block] = [
            Paragraph(inlines: [
                try TextRun(text: "Hello, World!", bold: true, color: try Color(hex: "00008B"))
            ])
        ]
        let section = try Section(blocks: blocks, footer: pageNumberFooter())
        return try PortableDocument(DocumentMetadata(title: "Hello, World!"), section)
    }

    /// MigraDoc Paragraphs: alignment, indents and formatted text.
    private static func paragraphLayout() throws -> PortableDocument {
        try PortableDocumentBuilder()
            .metadata(title: "Paragraph Layout Overview", author: "Reglet")
            .heading("Paragraph Layout Overview", level: 1)
            .heading("Alignment", level: 2)
            .heading("Left Aligned", level: 3)
            .paragraph(FillerText.text)
            .heading("Right Aligned", level: 3)
            .paragraph { p in _ = p.text(FillerText.text).alignment(.right) }
            .heading("Centered", level: 3)
            .paragraph { p in _ = p.text(FillerText.text).alignment(.center) }
            .heading("Justified", level: 3)
            .paragraph { p in _ = p.text(FillerText.mediumText).alignment(.justify) }
            .heading("Indent", level: 2)
            .heading("Left Indent", level: 3)
            .paragraph { p in
                _ = p.text(FillerText.text).leftIndent(try Length(centimeters: 2))
            }
            .heading("Right Indent", level: 3)
            .paragraph { p in
                _ = p.text(FillerText.text).rightIndent(try Length(inches: 1))
            }
            .heading("First Line Indent", level: 3)
            .paragraph { p in
                _ = p.text(FillerText.text).style(
                    ParagraphStyle.default.with(firstLineIndent: try Length(millimeters: 12)))
            }
            .heading("First Line Negative Indent", level: 3)
            .paragraph { p in
                _ = p.text(FillerText.text).style(
                    ParagraphStyle.default
                        .with(leftIndent: try Length(centimeters: 1.5))
                        .with(firstLineIndent: try Length(centimeters: -1.5)))
            }
            .heading("Formatted Text", level: 2)
            .paragraph { p in
                _ = try p
                    .text("Text can be formatted ")
                    .bold("bold")
                    .text(", ")
                    .italic("italic")
                    .text(", or ")
                    .span("bold & italic", bold: true, italic: true)
                    .text(".")
            }
            .paragraph { p in
                _ = try p
                    .text("You can set the ")
                    .span("size", fontSize: try Length(points: 15))
                    .text(", the ")
                    .span("color", color: try Color(hex: "B22222"))
                    .text(", the ")
                    .span("font", fontFamily: "Times New Roman")
                    .text(".")
            }
            .build()
    }

    /// MigraDoc Tables: simple table and cell alignment.
    private static func tables() throws -> PortableDocument {
        let simple = try TableBlock(
            rows: [
                try TableRow(cells: [TableCell("Itemus"), TableCell("Descriptum")], isHeader: true),
                try TableRow(cells: [TableCell("1"), TableCell(FillerText.shortText)]),
                try TableRow(cells: [TableCell("2"), TableCell(FillerText.text)]),
            ],
            columnWidths: [try Length(centimeters: 2), try Length(centimeters: 5)])

        let alignment = try TableBlock(rows: [
            try TableRow(cells: [
                TableCell("Left"),
                try TableCell(blocks: [Paragraph(TextRun(text: "Center"))], alignment: .center),
                try TableCell(blocks: [Paragraph(TextRun(text: "Right"))], alignment: .right),
            ], isHeader: true),
            try TableRow(cells: [
                TableCell("Text"),
                try TableCell(blocks: [Paragraph(TextRun(text: "Text"))], alignment: .center),
                try TableCell(blocks: [Paragraph(TextRun(text: "Text"))], alignment: .right),
            ]),
        ])

        let blocks: [Block] = [
            Heading(.level1, TextRun(text: "Table Overview")),
            Heading(.level2, TextRun(text: "Simple Tables")),
            simple,
            Heading(.level2, TextRun(text: "Cell Alignment")),
            alignment,
        ]
        return try PortableDocument(DocumentMetadata(title: "Table Overview"), try Section(blocks: blocks))
    }

    /// MigraDoc HelloMigraDoc: cover page and content section with header/footer.
    private static func helloMigraDoc() throws -> PortableDocument {
        let metadata = DocumentMetadata(
            title: "Hello, Reglet",
            author: "Reglet",
            subject: "Demonstrates a selection of the possibilities.")

        let cover = try PortableDocumentBuilder()
            .metadata(
                title: metadata.title,
                author: metadata.author,
                subject: metadata.subject)
            .paragraph { p in
                _ = try p
                    .span("Reglet", bold: true, color: try Color(hex: "8B0000"),
                          fontSize: try Length(points: 16))
                    .spaceBefore(try Length(points: 120))
                    .spaceAfter(try Length(points: 40))
            }
            .paragraph("A sample document that demonstrates the capabilities of Reglet.")
            .pageBreak()
            .build()

        let content = try paragraphLayout()
        let sections = [
            cover.sections[0],
            try Section(
                blocks: content.sections[0].blocks,
                footer: pageNumberFooter()),
        ]
        return try PortableDocument(metadata, sections: sections, defaults: content.defaults)
    }

    /// PDFsharp UAFeatures: tagged structure, alternative text, language, lists, table.
    private static func accessibility() throws -> PortableDocument {
        try PortableDocumentBuilder()
            .metadata(title: "Barrierefreiheit", author: "Reglet", language: "de-DE")
            .heading("Barrierefreiheit", level: 1)
            .paragraph("Produced PDFs are tagged: headings, lists, tables and images get a structure.")
            .heading("Listen", level: 2)
            .bulletList("First element", "Second element")
            .numberedList("Step one", "Step two")
            .heading("Table", level: 2)
            .table { t in t.header("Column A", "Column B").row("1", "2") }
            .heading("Image with alternative text", level: 2)
            .paragraph("The following image carries alternative text:")
            .image(ExampleAssets.solidPng(32, 16, 20, 80, 160), mediaType: .png,
                   altText: "32 by 16 pixel sample image")
            .pageBreak()
            .heading("Second page", level: 2)
            .paragraph("Language markup (de-DE) and reading order follow the structure.")
            .build()
    }

    /// Header/footer, watermark and page frame (PDF).
    private static func pageFurnitureDocument() throws -> PortableDocument {
        let header = HeaderFooter(Paragraph(TextRun(text: "Reglet – Examples")))
        let footer = HeaderFooter(
            Paragraph(inlines: [TextRun(text: "Page "), PageNumberField()],
                      style: ParagraphStyle.default.with(alignment: .center)))
        let section = try Section(
            blocks: [
                Heading(.level1, TextRun(text: "Page design")),
                Paragraph(TextRun(text: "Header and footer, watermark and page frame.")),
                PageBreak(),
                Paragraph(TextRun(text: "Second page.")),
            ],
            header: header,
            footer: footer)
        return try PortableDocument(DocumentMetadata(title: "Page design"), section)
    }

    private static func pageNumberFooter() -> HeaderFooter {
        HeaderFooter(
            Paragraph(
                PageNumberField(),
                style: ParagraphStyle.default.with(alignment: .center)))
    }
}
