import Foundation
import Reglet
import RegletCore
import RegletOds
import RegletPdf
import RegletCss

// Phase 30 cross-parity helper: writes the fixed parity document to DOCX, ODT and
// PDF so build/cross-parity.sh can compare the XML payloads byte-identically with
// the .NET reference. This is a build tool, not part of the shipped library.
//
// Usage: ParityWriter <output-directory>

func parityDocument() throws -> PortableDocument {
    try PortableDocumentBuilder()
        .metadata(title: "Parity", author: "Autor", language: "de-DE")
        .heading("Titel", level: 1)
        .paragraph("Ein Absatz mit Umlauten: äöü ß – Euro €.")
        .bulletList("eins", "zwei")
        .table { t in t.header("A", "B").row("1", "2") }
        .build()
}

/// Named paragraph and character styles, explicit offs and document defaults
/// (ADR-0010 to ADR-0018). Mirrors `StyledDocument` in tools/parity/DotNetReference.cs.
func styledDocument() throws -> PortableDocument {
    let red = try Color(hex: "C00000")
    let warn = try ParagraphStyle(
        styleName: "Warn", spaceAfter: try Length(points: 0), keepWithNext: true,
        tabStops: [try TabStop(position: try Length(points: 72)), try TabStop(position: try Length(points: 144))],
        bold: true, italic: true, underlineStyle: .single, textColor: red, fontSize: try Length(points: 13))
    let quote = try ParagraphStyle(
        styleName: "Quote", alignment: .center, leftIndent: try Length(points: 36),
        firstLineIndent: try Length(points: -18), linkedStyleName: "QuoteChar", italic: true)
    let emphasis = try CharacterStyle(name: "Emphasis2", bold: false, underlineStyle: .dotted)
    let quoteChar = try CharacterStyle(name: "QuoteChar", linkedStyleName: "Quote", italic: true)
    let defaults = try DocumentDefaults(
        fontFamily: "Calibri", fontSize: try Length(points: 11), textColor: try Color(hex: "202020"),
        paragraphStyle: try ParagraphStyle(alignment: .justify, spaceAfter: try Length(points: 4)))
    let blocks: [Block] = [
        Heading(.level1, inlines: [TextRun(text: "Stile")],
                style: try ParagraphStyle(styleName: "Heading1", spaceBefore: try Length(points: 0),
                                          spaceAfter: try Length(points: 0))),
        Paragraph(inlines: [
            TextRun(text: "geerbt "),
            try TextRun(text: "aus", bold: false, italic: false, underlineStyle: TextUnderlineStyle.none),
            try TextRun(text: " Zeichenstil", characterStyleName: "Emphasis2"),
        ], style: warn.with(alignment: .left)),
        Paragraph(inlines: [TextRun(text: "Zitat")], style: quote),
        Paragraph(inlines: [try TextRun(text: "direkt", bold: true, fontSize: try Length(points: 9))],
                  style: try ParagraphStyle(
                      spaceBefore: try Length(points: 0), borders: ParagraphBorders.none,
                      keepTogether: false, rightToLeft: false)),
    ]
    return try PortableDocument(
        DocumentMetadata(), sections: [try Section(blocks: blocks)], defaults: defaults,
        styles: [warn, quote], characterStyles: [emphasis, quoteChar])
}

/// Shared numbering definitions (ADR-0009): a list that continues after a paragraph, a nested
/// list on the next level, start value, number color and weight, a continuation paragraph and a
/// list in a table cell. Mirrors `ListDocument` in tools/parity/DotNetReference.cs.
func listDocument() throws -> PortableDocument {
    let steps = try NumberingDefinition(name: "Steps", levels: [
        try NumberingLevel(kind: .number, start: 3, numberColor: try Color(hex: "C00000"), numberBold: true),
        try NumberingLevel(kind: .number, format: .lowerLetter),
        try NumberingLevel(kind: .number, format: .upperRoman),
    ])
    let dots = try NumberingDefinition(name: "Dots", levels: [try NumberingLevel(kind: .bullet)])
    func item(_ text: String) -> ListItem { ListItem(Paragraph(TextRun(text: text))) }
    let nested = try ListBlock(numberingName: "Steps", items: [item("b1"), item("b2")], nestingLevel: 2)
    let blocks: [Block] = [
        try ListBlock(numberingName: "Steps", items: [
            item("a"), ListItem(blocks: [Paragraph(TextRun(text: "b")), nested]), item("c"),
        ]),
        Paragraph(TextRun(text: "dazwischen")),
        try ListBlock(numberingName: "Steps", items: [item("d")]),
        try ListBlock(numberingName: "Dots", items: [
            item("x"), ListItem(blocks: [Paragraph(TextRun(text: "y")), Paragraph(TextRun(text: "y2"))]),
        ]),
        try TableBlock(rows: [try TableRow(cells: [
            TableCell(blocks: [try ListBlock(numberingName: "Dots", items: [item("z")])]),
        ])]),
    ]
    return try PortableDocument(
        DocumentMetadata(), sections: [try Section(blocks: blocks)], numbering: [steps, dots])
}

func fieldDocument() throws -> PortableDocument {
    let first = Paragraph(inlines: [try Bookmark(name: "Range"), TextRun(text: "hello")])
    let second = Paragraph(inlines: [TextRun(text: "world"), try BookmarkEnd(name: "Range"),
                                     TextRun(text: " "), try Field(instruction: "REF Range"),
                                     TextRun(text: " "), try Field(instruction: "SEQ Figure")])
    return try PortableDocument(DocumentMetadata(), Section(blocks: [first, second]))
}

func shapeDocument() throws -> PortableDocument {
    func pt(_ value: Double) throws -> Length { try Length(points: value) }
    let box = try DrawingShape(
        .textBox, width: pt(200), height: pt(60), content: [Paragraph(inlines: [TextRun(text: "Box")])],
        fill: Color(hex: "EEEEEE"), outline: .black, wrap: .inFront, offsetX: pt(10), offsetY: pt(20), altText: "Kopf")
    let image = try ImageBlock(
        [UInt8](Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!), mediaType: .png, width: pt(30), height: pt(30),
        wrap: .inFront, offsetX: pt(300), offsetY: pt(5))
    let blocks: [Block] = [
        try DrawingShape(.rectangle, width: pt(100), height: pt(50), fill: Color(hex: "FF0000"), rotation: 15),
        try DrawingShape(.line, width: pt(100), height: pt(0), outline: .black, outlineWidth: pt(2), dash: .dash),
        try DrawingShape(.ellipse, width: pt(40), height: pt(40), outline: .black),
        try DrawingShape(.freeform, width: pt(50), height: pt(50), path: [
            ShapePathStep(.moveTo, x: pt(0), y: pt(0)),
            ShapePathStep(.lineTo, x: pt(50), y: pt(0)),
            ShapePathStep(.cubicTo, x: pt(50), y: pt(50), x1: pt(60), y1: pt(10), x2: pt(60), y2: pt(40)),
            ShapePathStep(.close, x: pt(0), y: pt(0)),
        ], fill: Color(hex: "00FF00")),
        try DrawingShape(.roundRectangle, width: pt(80), height: pt(30), fill: Color(hex: "0000FF"),
                         wrap: .square, offsetX: pt(100), offsetY: pt(60)),
        Paragraph(inlines: [TextRun(text: "Text")]),
    ]
    return try PortableDocument(DocumentMetadata(), Section(blocks: blocks, header: HeaderFooter(blocks: [box, image])))
}

func alignmentTabDocument() throws -> PortableDocument {
    let footer = Paragraph(inlines: [
        TextRun(text: "links"), try AlignmentTab(alignment: .center), TextRun(text: "Mitte"),
        try AlignmentTab(alignment: .right, leader: .dot), TextRun(text: "rechts"),
    ])
    let body = Paragraph(
        inlines: [TextRun(text: "Kapitel"), try AlignmentTab(alignment: .right, relativeTo: .indent), TextRun(text: "7")],
        style: try ParagraphStyle().with(leftIndent: Length(points: 36)).with(rightIndent: Length(points: 18)))
    return try PortableDocument(DocumentMetadata(), Section(blocks: [body], footer: HeaderFooter(footer)))
}

func sectionDocument() throws -> PortableDocument {
    let top = try ParagraphBorder(width: Length(points: 2), color: Color(hex: "FF0000"))
    let borders = PageBorders(top: top, bottom: try ParagraphBorder(style: .double),
                              offset: try Length(points: 12))
    let numbers = try LineNumbering(countBy: 2, start: 1, distance: Length(points: 15), restart: .continuous)
    return try PortableDocument(DocumentMetadata(), sections: [
        Section(blocks: [Paragraph(TextRun(text: "Erster"))], lineNumbering: numbers, pageBorders: borders),
        Section(blocks: [Paragraph(TextRun(text: "Zweiter"))], startType: .continuous),
        Section(blocks: [Paragraph(TextRun(text: "Dritter"))], startType: .oddPage),
    ])
}

func tableDocument() throws -> PortableDocument {
    let border = try ParagraphBorder(style: .double, width: Length(points: 1), color: Color(hex: "FF0000"))
    let style = try TableStyle(name: "Raster", headerBackground: Color(hex: "DDDDDD"),
                               headerRow: TableStyleArea(border: border, bold: true, textColor: Color(hex: "0000FF")),
                               bandRow: TableStyleArea(italic: true), lastRow: TableStyleArea(textColor: Color(hex: "00FF00")))
    let table = try TableBlock(rows: [TableRow(cells: [TableCell("Kopf")], isHeader: true),
                                      TableRow(cells: [TableCell("Zeile")]),
                                      TableRow(cells: [TableCell("Letzte")])], style: style,
                               cornerRadius: Length(points: 6))
    return try PortableDocument(DocumentMetadata(), Section(blocks: [table]))
}

func commentDocument() throws -> PortableDocument {
    let stamp = Date(timeIntervalSince1970: 1_794_994_200)
    let thread = try Comment(
        id: 0, author: "Ann", paragraphs: ["First & <more>", "Second\tline"], initials: "A", date: stamp,
        resolved: true, replies: [try Comment(id: 1, author: "Bob", text: "Agreed", date: stamp.addingTimeInterval(3600))])
    return try PortableDocument(DocumentMetadata(), Section(blocks: [
        Paragraph(inlines: [TextRun(text: "a "), thread, TextRun(text: "marked"), try CommentEnd(id: 0), TextRun(text: " b")]),
        Paragraph(inlines: [try Comment(id: 2, author: "Cy", text: "Spans", date: stamp), TextRun(text: "one")]),
        Paragraph(inlines: [TextRun(text: "two"), try CommentEnd(id: 2)]),
        Paragraph(inlines: [TextRun(text: "c"), try Comment(id: 3, author: "Di", text: "Point"), TextRun(text: "d")]),
    ]))
}

func oleDocument() throws -> PortableDocument {
    let png = EmbeddedObject.placeholderPreviewPng
    return try PortableDocument(DocumentMetadata(), Section(blocks: [
        Paragraph(TextRun(text: "Vorher")),
        try EmbeddedObject(
            [0xD0, 0xCF, 0x11, 0xE0, 1, 2, 3, 4], kind: .oleStorage, width: Length(points: 150), height: Length(points: 75),
            progId: "Package", preview: try ImageBlock(png, mediaType: .png)),
        try EmbeddedObject(
            Array("PK-FAKE".utf8), kind: .package, width: Length(points: 100), height: Length(points: 50),
            progId: "Excel.Sheet.12", fileExtension: "xlsx"),
        Paragraph(TextRun(text: "Nachher")),
    ]))
}

func flowDocument() throws -> PortableDocument {
    func node(_ id: String, _ kind: FlowNodeKind, _ text: String, _ x: Double, _ y: Double, _ w: Double = 120, _ h: Double = 44,
              fill: Color? = nil, textColor: Color? = nil) throws -> FlowNode {
        try FlowNode(id: id, kind: kind, text: text, x: Length(points: x), y: Length(points: y), width: Length(points: w), height: Length(points: h),
                     fill: fill, textColor: textColor)
    }
    let diagram = try Diagram(
        width: Length(points: 400), height: Length(points: 330),
        nodes: [
            node("start", .terminator, "Start", 140, 0),
            node("read", .inputOutput, "Eingabe lesen", 140, 66),
            node("check", .decision, "Gültig?", 140, 132, 120, 70),
            node("work", .process, "Verarbeiten", 140, 224, fill: Color(r: 255, g: 240, b: 200), textColor: Color(r: 0x80, g: 0, b: 0)),
            node("fail", .process, "Fehler melden", 290, 145, 110, 44),
            node("end", .terminator, "Ende", 140, 286),
        ],
        connectors: [
            FlowConnector(from: "start", fromSide: .bottom, to: "read", toSide: .top),
            FlowConnector(from: "read", fromSide: .bottom, to: "check", toSide: .top),
            FlowConnector(from: "check", fromSide: .bottom, to: "work", toSide: .top, label: "Ja"),
            FlowConnector(from: "check", fromSide: .right, to: "fail", toSide: .left, label: "Nein"),
            FlowConnector(from: "work", fromSide: .bottom, to: "end", toSide: .top, arrowStart: true),
            FlowConnector(from: "fail", fromSide: .bottom, to: "end", toSide: .right, dash: .dash),
            FlowConnector(from: "read", fromSide: .left, to: "end", toSide: .left, route: .straight, color: Color(r: 0, g: 0x70, b: 0xC0)),
        ],
        altText: "Ablauf der Eingabeprüfung")
    return try PortableDocument(DocumentMetadata(), Section(blocks: [
        Paragraph(TextRun(text: "Vorher")), diagram, Paragraph(TextRun(text: "Nachher")),
    ]))
}

func mathDocument() throws -> PortableDocument {
    func t(_ text: String, _ style: MathTextStyle? = nil) throws -> MathNode { try MathText(text, style: style) }
    func row(_ items: MathNode...) throws -> MathNode { try MathRow(items) }
    let quadratic = Equation(
        try row(
            t("x"), t("="),
            MathFraction(
                row(t("−"), t("b"), t("±"), MathRadical(row(MathScript(t("b"), superscript: t("2")), t("−"), t("4"), t("a"), t("c")))),
                row(t("2"), t("a")))),
        altText: "Mitternachtsformel")
    let sums = Equation(try row(
        MathNary("∑", body: MathScript(t("x"), subscript: t("i")), lower: row(t("i"), t("="), t("1")), upper: t("n")),
        t("="),
        MathNary("∫", body: row(t("f"), MathDelimiter(open: "(", close: ")", [t("t")]), t("d"), t("t")), lower: t("0"), upper: t("1")),
        t("+"), MathRadical(t("y"), degree: t("3"))), alignment: .left)
    let more = Equation(try row(
        MathNary("∏", body: MathScript(t("a"), superscript: t("k"), subscript: t("j")), lower: t("j"), upper: t("m")),
        t("≠"), MathDelimiter(open: "⟨", close: "⟩", [t("u"), t("v")]), MathNary("∬", body: t("g")), MathNary("⋃", body: t("A"), lower: t("n"))),
        alignment: .right)
    return try PortableDocument(DocumentMetadata(), Section(blocks: [
        Paragraph(TextRun(text: "Vorher")), quadratic, sums, more, Paragraph(TextRun(text: "Nachher")),
        try TableBlock(rows: [try TableRow(cells: [
            TableCell("Formel"),
            TableCell(blocks: [Equation(try row(t("a"), t("="), MathFraction(t("1"), t("2"))), alignment: .center)]),
        ])]),
    ]))
}

func longFlowDocument() throws -> PortableDocument {
    var blocks: [Block] = []
    for i in 0..<30 {
        blocks.append(Heading(.level2, TextRun(text: "Abschnitt \(i)")))
        blocks.append(Paragraph(TextRun(text: (0..<(140 + i)).map { "wort\($0 % 13)" }.joined(separator: " ") + ".")))
    }
    blocks.append(try TableBlock(rows: try (0..<70).map { r in
        try TableRow(cells: [TableCell("Zeile \(r)"), TableCell("x"), TableCell("\(r)")])
    }))
    let columns: [Block] = try (0..<12).map { i in
        let text = (0..<(70 + i * 3)).map { "spalte\(i)x\($0 % 9)" }.joined(separator: " ") + "."
        return Paragraph(inlines: [TextRun(text: text)], style: try ParagraphStyle(spaceAfter: Length(points: 8)))
    }
    return try PortableDocument(DocumentMetadata(), sections: [Section(blocks: blocks), Section(blocks: columns, textColumns: 2)])
}

func htmlDocument() throws -> PortableDocument {
    let png = [UInt8](Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!)
    func item(_ text: String) -> ListItem { ListItem(Paragraph(TextRun(text: text))) }
    let nested = try ListBlock(numberingName: "Nums", items: [item("b1"), item("b2")], nestingLevel: 2)
    let table = try TableBlock(rows: [
        try TableRow(cells: [TableCell("Kopf"), TableCell("Zwei")], isHeader: true),
        try TableRow(cells: [
            try TableCell(blocks: [Paragraph(TextRun(text: "breit"))], alignment: .right, columnSpan: 2, background: try Color(hex: "DDEEFF")),
        ]),
    ])
    return try PortableDocument(
        DocumentMetadata(title: "Übersicht <A&B>", language: "de"),
        sections: [try Section(blocks: [
            Heading(.level1, TextRun(text: "Größe & Maß")),
            Heading(.level3, TextRun(text: "Unter")),
            Paragraph(inlines: [
                TextRun(text: "Normal "),
                try TextRun(text: "fett", bold: true), TextRun(text: " "),
                try TextRun(text: "kursiv", italic: true, underline: true), TextRun(text: " "),
                try TextRun(text: "durch", strikethrough: .single),
                try TextRun(text: "hoch", baseline: .superscript), try TextRun(text: "tief", baseline: .subscript),
                try TextRun(text: "bunt", background: try Color(hex: "FFFF00"), fontFamily: "Times New Roman", fontSize: try Length(points: 13.125), color: try Color(hex: "1F4E79")),
                try TextRun(text: "groß", smallCaps: true), try TextRun(text: "KAPITÄLCHEN", allCaps: true, fontSize: try Length(points: 12.5)),
                TextRun(text: " é 😀 \"q\" 'a'\nZeile\tTab"),
            ]),
            Paragraph(inlines: [TextRun(text: "zentriert eingerückt")],
                      style: try ParagraphStyle(alignment: .center, leftIndent: try Length(points: 36))),
            Paragraph(inlines: [TextRun(text: "rechts")], style: try ParagraphStyle(alignment: .right)),
            Paragraph(inlines: [
                try Bookmark(name: "anker"), TextRun(text: "Link: "),
                try Hyperlink(target: "https://example.org/?a=1&b=2", text: "Ziel"),
                Footnote(Paragraph(TextRun(text: "Fußnote <1>"))), Footnote(Paragraph(TextRun(text: "zwei"))),
            ]),
            try ListBlock(numberingName: "Nums", items: [item("a"), ListItem(blocks: [Paragraph(TextRun(text: "b")), nested]), item("c")]),
            try ListBlock(numberingName: "Dots", items: [item("x"), item("y")]),
            table,
            try ImageBlock(png, mediaType: .png, altText: "Pünktchen", width: try Length(points: 30), height: try Length(points: 22.5)),
            PageBreak(),
            Paragraph(TextRun(text: "Ende")),
        ])],
        numbering: [
            try NumberingDefinition(name: "Nums", levels: [try NumberingLevel(kind: .number), try NumberingLevel(kind: .number)]),
            try NumberingDefinition(name: "Dots", levels: [try NumberingLevel(kind: .bullet)]),
        ])
}

func macroDocument() throws -> PortableDocument {
    try PortableDocument(
        DocumentMetadata(macroProject: try MacroProject(data: [0xD0, 0xCF, 0x11, 0xE0, 1, 2, 3, 4, 5, 6, 7, 8])),
        Section(blocks: [Paragraph(TextRun(text: "Makro"))]))
}

func revisionDocument() throws -> PortableDocument {
    let stamp = Date(timeIntervalSince1970: 1_794_994_200)
    return try PortableDocument(DocumentMetadata(), Section(blocks: [
        Paragraph(inlines: [
            TextRun(text: "a "), try TrackedChange(id: 0, kind: .insertion, author: "Ann", date: stamp), TextRun(text: "new"),
            try TrackedChangeEnd(id: 0), TextRun(text: " b "),
            try TrackedChange(id: 1, kind: .deletion, author: "Bob", date: stamp), TextRun(text: "old"), try TrackedChangeEnd(id: 1),
            TextRun(text: " c"),
        ]),
        Paragraph(inlines: [TextRun(text: "x "), try TrackedChange(id: 2, kind: .deletion, author: "Ann", date: stamp), TextRun(text: "gone")]),
        Paragraph(inlines: [TextRun(text: "too"), try TrackedChangeEnd(id: 2), TextRun(text: " y")]),
        Paragraph(inlines: [
            try TrackedChange(id: 3, kind: .insertion, author: "Cy"), TextRun(text: "p"),
            try Hyperlink(target: "https://example.com/a", inlines: [TextRun(text: "link")]), try TrackedChangeEnd(id: 3),
        ]),
    ]))
}

func chartDocument() throws -> PortableDocument {
    func s(_ name: String, _ values: [Double]) throws -> ChartSeries { try ChartSeries(name, values) }
    let categories = ["A", "B", "C"]
    return try PortableDocument(DocumentMetadata(), Section(blocks: [
        Chart(.column, [s("x", [1, 2, 3]), s("y", [3, 1, 2])], categories: categories, title: "Titel & <mehr>", valueAxisTitle: "Wert", minimum: 0, maximum: 10),
        Chart(.bar, [s("", [1, 2, 3])], categories: categories, legend: .right, stacked: true),
        Chart(.line, [s("l", [1, 2.5, 3])], categories: categories),
        Chart(.area, [s("a", [1, 2, 3]), s("b", [2, 2, 2])], categories: categories, stacked: true),
        Chart(.pie, [s("p", [1, 2, 3])], categories: categories),
        Chart(.scatter, [ChartSeries("s", [1, 2], xValues: [0, 5])], categoryAxisTitle: "x"),
    ]))
}

func formDocument() throws -> PortableDocument {
    try PortableDocument(DocumentMetadata(), Section(blocks: [
        Paragraph(inlines: [TextRun(text: "Formular")]),
        FormField(.text, name: "name", value: "Maik", toolTip: "Name"),
        FormField(.dropDown, name: "land", options: ["DE", "AT"], value: "AT"),
        FormField(.checkBox, name: "ok", isChecked: true),
        FormField(.radioButton, name: "pay", exportValue: "card"),
        FormField(.radioButton, name: "pay", isChecked: true, exportValue: "bank"),
    ]))
}

func barcodeDocument() throws -> PortableDocument {
    func pt(_ v: Double) throws -> Length { try Length(points: v) }
    return try PortableDocument(DocumentMetadata(), Section(blocks: [
        Barcode.create(.code128, "Reglet 123", moduleWidth: pt(1), height: pt(40)),
        Barcode.create(.ean13, "400638133393", moduleWidth: pt(1), height: pt(40)),
        Barcode.create(.qrCode, "https://example.com/ä", moduleWidth: pt(2)),
    ]))
}

if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "convert" {
    // convert <out-dir> <file>...: read each file and write it in the two other formats.
    let directory = CommandLine.arguments[2]
    for path in CommandLine.arguments.dropFirst(3) {
        let read: PortableDocument
        do {
            read = try DocumentReader.read(path).document
        } catch RegletError.validation(let message) {
            // An encrypted gallery example needs its password; both sides leave such a file out.
            print("read skipped \((path as NSString).lastPathComponent): \(message)")
            continue
        } catch {
            // A damaged file: .NET leaves it out too.
            print("read skipped \((path as NSString).lastPathComponent): \(error)")
            continue
        }
        let source = (path as NSString).pathExtension
        for target in ["docx", "odt", "pdf"] where target != source {
            let name = (path as NSString).lastPathComponent + "." + target
            do {
                // (not toFile: its atomic write needs a temporary file, which a sandbox may refuse)
                var bytes: [UInt8] = []
                let result = try DocumentWriter.write(read, to: &bytes, format: target == "docx" ? .docx : target == "odt" ? .odt : .pdf)
                try Data(bytes).write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
                // The write warnings beside the file, one per line, to compare with .NET.
                try Data(result.warnings.map(\.message).joined(separator: "\n").utf8)
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".w"))
            } catch {
                print("convert error \((path as NSString).lastPathComponent) -> \(target): \(error)")
            }
        }
    }
    exit(0)
}

if CommandLine.arguments.count > 3, CommandLine.arguments[1] == "html" {
    // html <out-dir> <list-file>: each HTML file of the list as PDF (<name>.swift) and its warnings (<name>.wswift).
    let directory = CommandLine.arguments[2]
    let files = (try String(contentsOfFile: CommandLine.arguments[3], encoding: .utf8)).split(separator: "\n").map(String.init)
    func one(_ i: Int) {
        let name = directory + "/" + (files[i] as NSString).lastPathComponent
        let bytes = [UInt8]((try? Data(contentsOf: URL(fileURLWithPath: files[i]))) ?? Data())
        var output: [UInt8] = []
        do {
            let result = try HtmlPdfWriter.write(bytes, to: &output)
            try? Data(output).write(to: URL(fileURLWithPath: name + ".swift"))
            try? Data(result.warnings.map(\.message).joined(separator: "\n").utf8).write(to: URL(fileURLWithPath: name + ".wswift"))
        } catch {
            try? Data("error \(error)".utf8).write(to: URL(fileURLWithPath: name + ".swift"))
        }
    }
    // Threads with 16 MB of stack, as the .NET runner: deeply nested documents overflow the 512 KB of a GCD thread.
    let slots = DispatchSemaphore(value: 8), done = DispatchGroup()
    for i in files.indices {
        slots.wait(); done.enter()
        let thread = Thread { defer { slots.signal(); done.leave() }; one(i) }
        thread.stackSize = 16 << 20
        thread.start()
    }
    done.wait()
    exit(0)
}

if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "dump" {
    dumpModels(Array(CommandLine.arguments.dropFirst(2)))
    exit(0)
}

do {
    let directory = CommandLine.arguments.count > 1
        ? CommandLine.arguments[1]
        : FileManager.default.currentDirectoryPath
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    for (name, document) in [
        ("parity", try parityDocument()), ("styles", try styledDocument()), ("lists", try listDocument()),
        ("sections", try sectionDocument()),
        ("tables", try tableDocument()),
        ("fields", try fieldDocument()),
        ("shapes", try shapeDocument()),
        ("tabs", try alignmentTabDocument()),
        ("charts", try chartDocument()),
        ("forms", try formDocument()),
        ("barcodes", try barcodeDocument()),
        ("comments", try commentDocument()),
        ("revisions", try revisionDocument()),
        ("macros", try macroDocument()),
        ("ole", try oleDocument()),
        ("flow", try flowDocument()),
        ("math", try mathDocument()),
        ("longflow", try longFlowDocument()),
    ] {
        for extensionName in ["docx", "odt", "pdf", "rtf"] {
            let path = (directory as NSString).appendingPathComponent("\(name).\(extensionName)")
            _ = try DocumentWriter.write(document, toFile: path)
            print("written: \(path)")
        }
    }
    // OF-F01: the PDF with non-link annotations.
    let annotations = [
        try PdfAnnotation(kind: .text, page: 1, x: 10, y: 700, content: "Notiz", author: "Maik", subject: "Review", icon: "Note"),
        try PdfAnnotation(kind: .highlight, page: 1, x: 20, y: 680, width: 100, height: 12, content: "wichtig", color: Color(r: 255, g: 255, b: 0)),
        try PdfAnnotation(kind: .stamp, page: 1, x: 200, y: 600, width: 80, height: 30, icon: "Approved"),
        try PdfAnnotation(kind: .freeText, page: 1, x: 300, y: 500, width: 120, height: 20, content: "Freitext"),
    ]
    var pdf: [UInt8] = []
    _ = try PdfDocumentWriter.write(
        try parityDocument(), to: &pdf, options: PdfWriteOptions(annotations: annotations))
    let annotationPath = (directory as NSString).appendingPathComponent("annotations.pdf")
    try Data(pdf).write(to: URL(fileURLWithPath: annotationPath))
    print("written: \(annotationPath)")
    // ADR-0032: HTML is written as one file; the bytes must be identical.
    _ = try DocumentWriter.write(
        try htmlDocument(), toFile: (directory as NSString).appendingPathComponent("html.html"))
    print("written: html.html")
    // ADR-0047: the workbook as ODS; the XML parts must be byte-identical.
    let workbook = Workbook()
    let sheet = try workbook.addWorksheet("Costs 2026")
    try sheet.cell("A1").setValue(.text("Item"))
    try sheet.cell("B1").setValue(.text("  two  spaces\tand a tab"))
    try sheet.cell("C1").setValue(.text("line 1\nline 2"))
    try sheet.cell("A2").setValue(.number(12.5))
    try sheet.cell("B2").setValue(.date(Date(timeIntervalSince1970: 1_795_996_800)))
    try sheet.cell("C2").setValue(.date(Date(timeIntervalSince1970: 1_795_996_800 + 14 * 3600 + 5 * 60)))
    try sheet.cell("D2").setValue(.boolean(true))
    try sheet.cell("E2").setValue(.richText(try RichText([
        RichTextRun("bold "),
        RichTextRun("red", font: CellFont(name: "Liberation Serif", bold: true, color: try Color(hex: "C00000"))),
    ])))
    try sheet.cell("A1").style = CellStyle(
        font: CellFont(size: 14, bold: true), fill: try Color(hex: "DDEEFF"),
        border: .all(CellBorderLine(.medium, color: try Color(hex: "336699"))),
        horizontalAlignment: .center, verticalAlignment: .top, wrapText: true)
    try sheet.cell("A3").style = CellStyle(indent: 2)
    try sheet.cell("A3").setValue(.text("indented"))
    try sheet.cell("F6").setValue(.text("far"))
    try sheet.merge("A5:C5")
    try sheet.cell("A5").setValue(.text("merged"))
    sheet.columnWidths[1] = 20
    sheet.columnWidths[2] = 20
    sheet.rowHeights[1] = 30
    try workbook.addWorksheet("Second").cell("A1").setValue(.number(1))
    for (reference, formula) in [("B1", "A1*2"), ("C1", "SUM(A1:B1)"), ("D1", "'Costs 2026'!A2+1"), ("E1", "IF(A1>0,\"pos\",\"neg\")"), ("F1", "CONCAT(\"a\",\"b\")"), ("G1", "AND(TRUE,NOT(FALSE))"), ("H1", "ROUND(2.345,2)"), ("I1", "_xlfn.TEXTJOIN(\"-\",TRUE,\"x\",\"y\")"), ("J1", "SUM($A$1:B1)*(1+1)")] {
        try workbook["Second"]!.cell(reference).formula = formula
    }
    let formats = try workbook.addWorksheet("Formats")
    let codes = ["0", "0.00", "#,##0", "#,##0.00", "#,##0.00;[Red]-#,##0.00", "#,##0.00;(#,##0.00);\"-\"", "0%", "0.0%", "0.00E+00", "# ?/?", "?/?", "# ?/8", "000-00-0000", "#,##0,", "[$€-407] #,##0.00", "#,##0.00 [$€-407]", "[>=100]\"big \"0;[<0]\"neg \"0;\"small \"0", "d.m.yyyy", "dd.mm.yyyy hh:mm", "dddd, d. mmmm yyyy", "mmm yy", "h:mm AM/PM", "[h]:mm:ss", "mm:ss.0", "@", "\"Nr. \"@", "General", "0.0#", "#.00", "0.00\" kg\"", "yyyy-mm-dd"]
    for (row, code) in codes.enumerated() {
        for (column, number) in [(1, 1234.567), (2, -45000.75)] {
            let cell = try formats.cell(row: row + 1, column: column)
            try cell.setValue(code.contains("@") ? .text("text") : .number(number))
            cell.style = CellStyle(numberFormat: code)
        }
    }
    let parityPng: [UInt8] = Array(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP4z8DwHwQZGBgAJPIF+08CpZgAAAAASUVORK5CYII=")!)
    formats.images.append(try WorksheetImage(parityPng, at: CellAddress(row: 2, column: 3), widthPixels: 80, heightPixels: 40, alternativeText: "Logo"))
    formats.pageSetup = SheetPageSetup(
        orientation: .landscape, paperSize: .letter, fitToPagesWide: 1, fitToPagesTall: 0,
        margins: try PageMargins(top: try Length(centimeters: 1), right: try Length(centimeters: 2), bottom: try Length(centimeters: 3), left: try Length(centimeters: 4)),
        printArea: try CellRange("A1:B20"), repeatRows: 2...3)
    _ = try OdsWorkbookWriter.write(workbook, toFile: (directory as NSString).appendingPathComponent("workbook.ods"))
    print("written: workbook.ods")
} catch {
    FileHandle.standardError.write(Data("ParityWriter error: \(error)\n".utf8))
    exit(1)
}
