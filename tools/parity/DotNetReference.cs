// Phase 30 cross-parity helper: writes the same parity document as
// tools/ParityWriter/main.swift with the .NET reference library. Compiled and
// run by build/cross-parity.sh against the reference repository.
//
// Usage: dotnet run --project <this> -- <output-directory> <reference-repo>

using Reglet;

var directory = args.Length > 0 ? args[0] : Directory.GetCurrentDirectory();
Directory.CreateDirectory(directory);

var document = PortableDocument.Create()
    .Metadata(title: "Parity", author: "Autor", language: "de-DE")
    .Heading("Titel", level: 1)
    .Paragraph("Ein Absatz mit Umlauten: äöü ß – Euro €.")
    .BulletList("eins", "zwei")
    .Table(t => t.Header("A", "B").Row("1", "2"))
    .Build();

foreach (var (name, output) in new[] { ("parity", document), ("styles", StyledDocument()), ("lists", ListDocument()), ("sections", SectionDocument()), ("tables", TableDocument()), ("fields", FieldDocument()), ("shapes", ShapeDocument()), ("tabs", AlignmentTabDocument()), ("charts", ChartDocument()), ("forms", FormDocument()), ("barcodes", BarcodeDocument()), ("comments", CommentDocument()), ("revisions", RevisionDocument()), ("macros", MacroDocument()), ("ole", OleDocument()), ("flow", FlowDocument()), ("math", MathDocument()), ("longflow", LongFlowDocument()) })
{
    foreach (var extension in new[] { "docx", "odt", "pdf", "rtf" })
    {
        var path = Path.Combine(directory, name + "." + extension);
        await DocumentWriter.WriteAsync(output, path);
        Console.WriteLine("written: " + path);
    }
}

{
    // ADR-0032: HTML is written as one file; the bytes must be identical.
    await DocumentWriter.WriteAsync(HtmlDocument(), Path.Combine(directory, "html.html"));
    Console.WriteLine("written: html.html");
}

{
    // ADR-0047: the workbook as ODS; the XML parts must be byte-identical.
    var workbook = new Workbook();
    var sheet = workbook.AddWorksheet("Costs 2026");
    sheet.Cell("A1").Value = "Item";
    sheet.Cell("B1").Value = "  two  spaces\tand a tab";
    sheet.Cell("C1").Value = "line 1\nline 2";
    sheet.Cell("A2").Value = 12.5;
    sheet.Cell("B2").Value = new DateOnly(2026, 11, 30);
    sheet.Cell("C2").Value = new DateTime(2026, 11, 30, 14, 5, 0);
    sheet.Cell("D2").Value = true;
    sheet.Cell("E2").Value = new RichText(new RichTextRun("bold "), new RichTextRun("red", new CellFont { Bold = true, Color = Color.FromHex("C00000"), Name = "Liberation Serif" }));
    sheet.Cell("A1").Style = new CellStyle
    {
        Font = new CellFont { Bold = true, Size = 14 },
        Fill = Color.FromHex("DDEEFF"),
        Border = CellBorders.All(new CellBorderLine(CellBorderStyle.Medium, Color.FromHex("336699"))),
        HorizontalAlignment = CellHorizontalAlignment.Center,
        VerticalAlignment = CellVerticalAlignment.Top,
        WrapText = true,
    };
    sheet.Cell("A3").Style = new CellStyle { Indent = 2 };
    sheet.Cell("A3").Value = "indented";
    sheet.Cell("F6").Value = "far";
    sheet.Merge("A5:C5");
    sheet.Cell("A5").Value = "merged";
    sheet.ColumnWidths[1] = 20;
    sheet.ColumnWidths[2] = 20;
    sheet.RowHeights[1] = 30;
    workbook.AddWorksheet("Second").Cell("A1").Value = 1;
    foreach (var (reference, formula) in new[] { ("B1", "A1*2"), ("C1", "SUM(A1:B1)"), ("D1", "'Costs 2026'!A2+1"), ("E1", "IF(A1>0,\"pos\",\"neg\")"), ("F1", "CONCAT(\"a\",\"b\")"), ("G1", "AND(TRUE,NOT(FALSE))"), ("H1", "ROUND(2.345,2)"), ("I1", "_xlfn.TEXTJOIN(\"-\",TRUE,\"x\",\"y\")"), ("J1", "SUM($A$1:B1)*(1+1)") })
    {
        workbook["Second"].Cell(reference).Formula = formula;
    }

    var formats = workbook.AddWorksheet("Formats");
    var codes = new[] { "0", "0.00", "#,##0", "#,##0.00", "#,##0.00;[Red]-#,##0.00", "#,##0.00;(#,##0.00);\"-\"", "0%", "0.0%", "0.00E+00", "# ?/?", "?/?", "# ?/8", "000-00-0000", "#,##0,", "[$€-407] #,##0.00", "#,##0.00 [$€-407]", "[>=100]\"big \"0;[<0]\"neg \"0;\"small \"0", "d.m.yyyy", "dd.mm.yyyy hh:mm", "dddd, d. mmmm yyyy", "mmm yy", "h:mm AM/PM", "[h]:mm:ss", "mm:ss.0", "@", "\"Nr. \"@", "General", "0.0#", "#.00", "0.00\" kg\"", "yyyy-mm-dd" };
    for (var row = 0; row < codes.Length; row++)
    {
        formats.Cell(row + 1, 1).Value = codes[row].Contains('@') ? "text" : 1234.567;
        formats.Cell(row + 1, 2).Value = codes[row].Contains('@') ? "text" : -45000.75;
        formats.Cell(row + 1, 1).Style = new CellStyle { NumberFormat = codes[row] };
        formats.Cell(row + 1, 2).Style = new CellStyle { NumberFormat = codes[row] };
    }

    var parityPng = Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP4z8DwHwQZGBgAJPIF+08CpZgAAAAASUVORK5CYII=");
    formats.Images.Add(new WorksheetImage(parityPng, 2, 3) { WidthPixels = 80, HeightPixels = 40, AlternativeText = "Logo" });
    formats.PageSetup = formats.PageSetup with
    {
        Orientation = PageOrientation.Landscape,
        PaperSize = SheetPaperSize.Letter,
        FitToPagesWide = 1,
        FitToPagesTall = 0,
        Margins = new PageMargins(Length.FromCentimeters(1), Length.FromCentimeters(2), Length.FromCentimeters(3), Length.FromCentimeters(4)),
        PrintArea = "A1:B20",
        RepeatRows = (2, 3),
    };

    await using var stream = File.Create(Path.Combine(directory, "workbook.ods"));
    await new OdsWorkbookWriter().WriteAsync(workbook, stream);
    Console.WriteLine("written: workbook.ods");
}

{
    // OF-F01: the PDF with non-link annotations.
    await using var stream = File.Create(Path.Combine(directory, "annotations.pdf"));
    await new PdfDocumentWriter().WriteAsync(document, stream, new PdfWriteOptions
    {
        Annotations =
        [
            new PdfAnnotation { Kind = PdfAnnotationKind.Text, Page = 1, X = 10, Y = 700, Content = "Notiz", Author = "Maik", Subject = "Review", Icon = "Note" },
            new PdfAnnotation { Kind = PdfAnnotationKind.Highlight, Page = 1, X = 20, Y = 680, Width = 100, Height = 12, Content = "wichtig", Color = Color.FromRgb(0xFF, 0xFF, 0x00) },
            new PdfAnnotation { Kind = PdfAnnotationKind.Stamp, Page = 1, X = 200, Y = 600, Width = 80, Height = 30, Icon = "Approved" },
            new PdfAnnotation { Kind = PdfAnnotationKind.FreeText, Page = 1, X = 300, Y = 500, Width = 120, Height = 20, Content = "Freitext" },
        ],
    });
    Console.WriteLine("written: annotations.pdf");
}

static PortableDocument AlignmentTabDocument()
{
    var footer = new Paragraph([
        new TextRun("links"), new AlignmentTab(TabStopAlignment.Center), new TextRun("Mitte"),
        new AlignmentTab(TabStopAlignment.Right, TabStopLeader.Dot), new TextRun("rechts"),
    ]);
    var body = new Paragraph([new TextRun("Kapitel"), new AlignmentTab(TabStopAlignment.Right, relativeTo: AlignmentTabRelativeTo.Indent), new TextRun("7")])
        { Style = new ParagraphStyle { LeftIndent = Length.FromPoints(36), RightIndent = Length.FromPoints(18) } };
    return new PortableDocument(new DocumentMetadata(), new Section([body]) { Footer = new HeaderFooter(footer) });
}

static PortableDocument ShapeDocument()
{
    static Length P(double v) => Length.FromPoints(v);
    var box = new DrawingShape(ShapeKind.TextBox, P(200), P(60), content: [new Paragraph([new TextRun("Box")])])
    {
        Fill = Color.FromHex("EEEEEE"), Outline = Color.Black, Wrap = ImageWrap.InFront,
        OffsetX = P(10), OffsetY = P(20), AltText = "Kopf",
    };
    var image = new ImageBlock(Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="), ImageMediaType.Png)
    {
        Width = P(30), Height = P(30), Wrap = ImageWrap.InFront, OffsetX = P(300), OffsetY = P(5),
    };
    return new PortableDocument(new DocumentMetadata(), new Section([
        new DrawingShape(ShapeKind.Rectangle, P(100), P(50)) { Fill = Color.FromHex("FF0000"), Rotation = 15 },
        new DrawingShape(ShapeKind.Line, P(100), P(0)) { Outline = Color.Black, OutlineWidth = P(2), Dash = ShapeDash.Dash },
        new DrawingShape(ShapeKind.Ellipse, P(40), P(40)) { Outline = Color.Black },
        new DrawingShape(ShapeKind.Freeform, P(50), P(50), path: [
            new ShapePathStep(ShapePathCommand.MoveTo, P(0), P(0)),
            new ShapePathStep(ShapePathCommand.LineTo, P(50), P(0)),
            new ShapePathStep(ShapePathCommand.CubicTo, P(50), P(50), P(60), P(10), P(60), P(40)),
            new ShapePathStep(ShapePathCommand.Close, P(0), P(0)),
        ]) { Fill = Color.FromHex("00FF00") },
        new DrawingShape(ShapeKind.RoundRectangle, P(80), P(30)) { Fill = Color.FromHex("0000FF"), Wrap = ImageWrap.Square, OffsetX = P(100), OffsetY = P(60) },
        new Paragraph([new TextRun("Text")]),
    ]) { Header = new HeaderFooter([box, image]) });
}

static PortableDocument FieldDocument()
{
    return new PortableDocument(new DocumentMetadata(), new Section([
        new Paragraph([new Bookmark("Range"), new TextRun("hello")]),
        new Paragraph([new TextRun("world"), new BookmarkEnd("Range"), new TextRun(" "),
            new Field("REF Range"), new TextRun(" "), new Field("SEQ Figure")]),
    ]));
}

static PortableDocument TableDocument()
{
    var style = new TableStyle("Raster")
    {
        HeaderBackground = Color.FromHex("DDDDDD"),
        HeaderRow = new TableStyleArea { Border = new ParagraphBorder(BorderStyle.Double, Length.FromPoints(1), Color.FromHex("FF0000")), Bold = true, TextColor = Color.FromHex("0000FF") },
        BandRow = new TableStyleArea { Italic = true }, LastRow = new TableStyleArea { TextColor = Color.FromHex("00FF00") },
    };
    var table = new TableBlock([
        new TableRow([new TableCell("Kopf")]) { IsHeader = true },
        new TableRow([new TableCell("Zeile")]), new TableRow([new TableCell("Letzte")]),
    ]) { Style = style, CornerRadius = Length.FromPoints(6) };
    return new PortableDocument(new DocumentMetadata(), new Section([table]));
}

static PortableDocument SectionDocument()
{
    var borders = new PageBorders
    {
        Top = new ParagraphBorder(BorderStyle.Single, Length.FromPoints(2), Color.FromHex("FF0000")),
        Bottom = new ParagraphBorder(BorderStyle.Double), Offset = Length.FromPoints(12),
    };
    var numbering = new LineNumbering { CountBy = 2, Start = 1, Distance = Length.FromPoints(15), Restart = LineNumberRestart.Continuous };
    return new PortableDocument(new DocumentMetadata(), [
        new Section(new Paragraph(new TextRun("Erster"))) { LineNumbering = numbering, PageBorders = borders },
        new Section(new Paragraph(new TextRun("Zweiter"))) { StartType = SectionStartType.Continuous },
        new Section(new Paragraph(new TextRun("Dritter"))) { StartType = SectionStartType.OddPage },
    ]);
}

// Named paragraph and character styles, explicit offs and document defaults
// (ADR-0010 to ADR-0018). Mirrors styledDocument() in tools/ParityWriter/main.swift.
static PortableDocument StyledDocument()
{
    var red = Color.FromHex("C00000");
    var warn = ParagraphStyle.Default with
    {
        StyleName = "Warn",
        SpaceAfter = Length.FromPoints(0),
        KeepWithNext = true,
        TabStops = [new TabStop(Length.FromPoints(72)), new TabStop(Length.FromPoints(144))],
        Bold = true,
        Italic = true,
        UnderlineStyle = TextUnderlineStyle.Single,
        TextColor = red,
        FontSize = Length.FromPoints(13),
    };
    var quote = ParagraphStyle.Default with
    {
        StyleName = "Quote",
        Alignment = TextAlignment.Center,
        LeftIndent = Length.FromPoints(36),
        FirstLineIndent = Length.FromPoints(-18),
        LinkedStyleName = "QuoteChar",
        Italic = true,
    };
    var emphasis = new CharacterStyle("Emphasis2") { Bold = false, UnderlineStyle = TextUnderlineStyle.Dotted };
    var quoteChar = new CharacterStyle("QuoteChar") { LinkedStyleName = "Quote", Italic = true };
    var defaults = DocumentDefaults.Default with
    {
        FontFamily = "Calibri",
        FontSize = Length.FromPoints(11),
        TextColor = Color.FromHex("202020"),
        ParagraphStyle = ParagraphStyle.Default with { Alignment = TextAlignment.Justify, SpaceAfter = Length.FromPoints(4) },
    };
    var blocks = new Block[]
    {
        new Heading(HeadingLevel.Level1, new TextRun("Stile"))
        {
            Style = ParagraphStyle.Default with { StyleName = "Heading1", SpaceBefore = Length.FromPoints(0), SpaceAfter = Length.FromPoints(0) },
        },
        new Paragraph(new Inline[]
        {
            new TextRun("geerbt "),
            new TextRun("aus") { Bold = false, Italic = false, UnderlineStyle = TextUnderlineStyle.None },
            new TextRun(" Zeichenstil") { CharacterStyleName = "Emphasis2" },
        })
        {
            Style = warn with { Alignment = TextAlignment.Left },
        },
        new Paragraph(new TextRun("Zitat")) { Style = quote },
        new Paragraph(new TextRun("direkt") { Bold = true, FontSize = Length.FromPoints(9) })
        {
            Style = ParagraphStyle.Default with
            {
                SpaceBefore = Length.FromPoints(0),
                Borders = ParagraphBorders.None,
                KeepTogether = false,
                RightToLeft = false,
            },
        },
    };
    return new PortableDocument(new DocumentMetadata(), new Section(blocks))
    {
        Defaults = defaults,
        Styles = [warn, quote],
        CharacterStyles = [emphasis, quoteChar],
    };
}

// Shared numbering definitions (ADR-0009): a list that continues after a paragraph, a nested
// list on the next level, start value, number color and weight, a continuation paragraph and a
// list in a table cell. Mirrors listDocument() in tools/ParityWriter/main.swift.
static PortableDocument ListDocument()
{
    var steps = new NumberingDefinition("Steps",
    [
        new NumberingLevel { Kind = ListKind.Number, Start = 3, NumberColor = Color.FromHex("C00000"), NumberBold = true },
        new NumberingLevel { Kind = ListKind.Number, Format = ListNumberFormat.LowerLetter },
        new NumberingLevel { Kind = ListKind.Number, Format = ListNumberFormat.UpperRoman },
    ]);
    var dots = new NumberingDefinition("Dots", [new NumberingLevel { Kind = ListKind.Bullet }]);
    static ListItem Item(string text) => new(new Paragraph(new TextRun(text)));
    var nested = new ListBlock("Steps", [Item("b1"), Item("b2")]) { NestingLevel = 2 };
    var blocks = new Block[]
    {
        new ListBlock("Steps", [Item("a"), new ListItem([new Paragraph(new TextRun("b")), nested]), Item("c")]),
        new Paragraph(new TextRun("dazwischen")),
        new ListBlock("Steps", [Item("d")]),
        new ListBlock("Dots", [Item("x"), new ListItem([new Paragraph(new TextRun("y")), new Paragraph(new TextRun("y2"))])]),
        new TableBlock([new TableRow(new TableCell([new ListBlock("Dots", [Item("z")])]))]),
    };
    return new PortableDocument(new DocumentMetadata(), new Section(blocks)) { Numbering = [steps, dots] };
}

static PortableDocument ChartDocument()
{
    var categories = new[] { "A", "B", "C" };
    ChartSeries S(string name, params double[] values) => new(name, values);
    return new PortableDocument(new DocumentMetadata(), new Section(new Block[]
    {
        new Chart(ChartKind.Column, [S("x", 1, 2, 3), S("y", 3, 1, 2)], categories) { Title = "Titel & <mehr>", ValueAxisTitle = "Wert", Minimum = 0, Maximum = 10 },
        new Chart(ChartKind.Bar, [S("", 1, 2, 3)], categories) { Legend = ChartLegendPosition.Right, Stacked = true },
        new Chart(ChartKind.Line, [S("l", 1, 2.5, 3)], categories),
        new Chart(ChartKind.Area, [S("a", 1, 2, 3), S("b", 2, 2, 2)], categories) { Stacked = true },
        new Chart(ChartKind.Pie, [S("p", 1, 2, 3)], categories),
        new Chart(ChartKind.Scatter, [new ChartSeries("s", [1, 2], [0, 5])]) { CategoryAxisTitle = "x" },
    }));
}

static PortableDocument FormDocument()
    => new(new DocumentMetadata(), new Section(new Block[]
    {
        new Paragraph([new TextRun("Formular")]),
        new FormField(FormFieldKind.Text, "name") { Value = "Maik", ToolTip = "Name" },
        new FormField(FormFieldKind.DropDown, "land", options: ["DE", "AT"]) { Value = "AT" },
        new FormField(FormFieldKind.CheckBox, "ok") { Checked = true },
        new FormField(FormFieldKind.RadioButton, "pay") { ExportValue = "card" },
        new FormField(FormFieldKind.RadioButton, "pay") { Checked = true, ExportValue = "bank" },
    }));

static PortableDocument CommentDocument()
{
    var stamp = new DateTimeOffset(2026, 11, 18, 9, 30, 0, TimeSpan.Zero);
    var thread = new Comment(0, "Ann", new[] { "First & <more>", "Second\tline" })
    {
        Initials = "A", Date = stamp, Resolved = true,
        Replies = new[] { new Comment(1, "Bob", "Agreed") { Date = stamp.AddHours(1) } },
    };
    return new PortableDocument(new DocumentMetadata(), new Section(new Block[]
    {
        new Paragraph(new Inline[] { new TextRun("a "), thread, new TextRun("marked"), new CommentEnd(0), new TextRun(" b") }),
        new Paragraph(new Inline[] { new Comment(2, "Cy", "Spans") { Date = stamp }, new TextRun("one") }),
        new Paragraph(new Inline[] { new TextRun("two"), new CommentEnd(2) }),
        new Paragraph(new Inline[] { new TextRun("c"), new Comment(3, "Di", "Point"), new TextRun("d") }),
    }));
}

static PortableDocument OleDocument()
{
    var png = Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mNgAAIAAAUAAen63NgAAAAASUVORK5CYII=");
    return new PortableDocument(new DocumentMetadata(), new Section(new Block[]
    {
        new Paragraph(new TextRun("Vorher")),
        new EmbeddedObject(new byte[] { 0xD0, 0xCF, 0x11, 0xE0, 1, 2, 3, 4 }, EmbeddedObjectKind.OleStorage, Length.FromPoints(150), Length.FromPoints(75))
            { ProgId = "Package", Preview = new ImageBlock(png, ImageMediaType.Png) },
        new EmbeddedObject("PK-FAKE"u8.ToArray(), EmbeddedObjectKind.Package, Length.FromPoints(100), Length.FromPoints(50))
            { ProgId = "Excel.Sheet.12", FileExtension = "xlsx" },
        new Paragraph(new TextRun("Nachher")),
    }));
}

static PortableDocument FlowDocument()
{
    static FlowNode Node(string id, FlowNodeKind kind, string text, double x, double y, double w = 120, double h = 44, Color? fill = null, Color? textColor = null)
        => new(id, kind, text, Length.FromPoints(x), Length.FromPoints(y), Length.FromPoints(w), Length.FromPoints(h)) { Fill = fill, TextColor = textColor };
    var diagram = new Diagram(
        Length.FromPoints(400), Length.FromPoints(330),
        new[]
        {
            Node("start", FlowNodeKind.Terminator, "Start", 140, 0),
            Node("read", FlowNodeKind.InputOutput, "Eingabe lesen", 140, 66),
            Node("check", FlowNodeKind.Decision, "Gültig?", 140, 132, 120, 70),
            Node("work", FlowNodeKind.Process, "Verarbeiten", 140, 224, fill: new Color(255, 240, 200), textColor: new Color(0x80, 0, 0)),
            Node("fail", FlowNodeKind.Process, "Fehler melden", 290, 145, 110, 44),
            Node("end", FlowNodeKind.Terminator, "Ende", 140, 286),
        },
        new[]
        {
            new FlowConnector("start", FlowSide.Bottom, "read", FlowSide.Top),
            new FlowConnector("read", FlowSide.Bottom, "check", FlowSide.Top),
            new FlowConnector("check", FlowSide.Bottom, "work", FlowSide.Top) { Label = "Ja" },
            new FlowConnector("check", FlowSide.Right, "fail", FlowSide.Left) { Label = "Nein" },
            new FlowConnector("work", FlowSide.Bottom, "end", FlowSide.Top) { ArrowStart = true },
            new FlowConnector("fail", FlowSide.Bottom, "end", FlowSide.Right) { Dash = ShapeDash.Dash },
            new FlowConnector("read", FlowSide.Left, "end", FlowSide.Left) { Route = FlowRoute.Straight, Color = new Color(0, 0x70, 0xC0) },
        }) { AltText = "Ablauf der Eingabeprüfung" };
    return new PortableDocument(new DocumentMetadata(), new Section(new Block[]
    {
        new Paragraph(new TextRun("Vorher")), diagram, new Paragraph(new TextRun("Nachher")),
    }));
}

static PortableDocument MathDocument()
{
    static MathNode T(string text, MathTextStyle? style = null) => new MathText(text, style);
    static MathNode R(params MathNode[] items) => new MathRow(items);
    var quadratic = new Equation(
        R(T("x"), T("="),
            new MathFraction(
                R(T("−"), T("b"), T("±"), new MathRadical(R(new MathScript(T("b"), superscript: T("2")), T("−"), T("4"), T("a"), T("c")))),
                R(T("2"), T("a")))))
    { AltText = "Mitternachtsformel" };
    var sums = new Equation(R(
        new MathNary('∑', new MathScript(T("x"), subscript: T("i")), R(T("i"), T("="), T("1")), T("n")),
        T("="),
        new MathNary('∫', R(T("f"), new MathDelimiter('(', ')', new[] { T("t") }), T("d"), T("t")), T("0"), T("1")),
        T("+"), new MathRadical(T("y"), T("3"))))
    { Alignment = TextAlignment.Left };
    var more = new Equation(R(
        new MathNary('∏', new MathScript(T("a"), superscript: T("k"), subscript: T("j")), T("j"), T("m")),
        T("≠"), new MathDelimiter('⟨', '⟩', new[] { T("u"), T("v") }), new MathNary('∬', T("g")), new MathNary('⋃', T("A"), T("n"))))
    { Alignment = TextAlignment.Right };
    return new PortableDocument(new DocumentMetadata(), new Section(new Block[]
    {
        new Paragraph(new TextRun("Vorher")), quadratic, sums, more, new Paragraph(new TextRun("Nachher")),
        new TableBlock([new TableRow(new TableCell("Formel"),
            new TableCell(new Block[] { new Equation(R(T("a"), T("="), new MathFraction(T("1"), T("2")))) { Alignment = TextAlignment.Center } }))]),
    }));
}

static PortableDocument LongFlowDocument()
{
    var blocks = new List<Block>();
    for (var i = 0; i < 30; i++)
    {
        blocks.Add(new Heading(HeadingLevel.Level2, new TextRun("Abschnitt " + i)));
        blocks.Add(new Paragraph(new TextRun(string.Join(' ', Enumerable.Range(0, 140 + i).Select(n => "wort" + (n % 13))) + ".")));
    }

    blocks.Add(new TableBlock(Enumerable.Range(0, 70).Select(r => new TableRow(new TableCell("Zeile " + r), new TableCell("x"), new TableCell(r.ToString()))).ToList()));
    var columns = Enumerable.Range(0, 12).Select(i => (Block)new Paragraph(new TextRun(
        string.Join(' ', Enumerable.Range(0, 70 + i * 3).Select(n => "spalte" + i + "x" + (n % 9))) + "."))
    {
        Style = ParagraphStyle.Default with { SpaceAfter = Length.FromPoints(8) },
    }).ToList();
    return new PortableDocument(new DocumentMetadata(), [new Section(blocks), new Section(columns) { TextColumns = 2 }]);
}

static PortableDocument HtmlDocument()
{
    var png = Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==");
    static ListItem Item(string text) => new(new Paragraph(new TextRun(text)));
    var nested = new ListBlock("Nums", [Item("b1"), Item("b2")]) { NestingLevel = 2 };
    var table = new TableBlock([
        new TableRow([new TableCell("Kopf"), new TableCell("Zwei")]) { IsHeader = true },
        new TableRow([new TableCell([new Paragraph(new TextRun("breit"))]) { Alignment = TextAlignment.Right, ColumnSpan = 2, Background = Color.FromHex("DDEEFF") }]),
    ]);
    var blocks = new Block[]
    {
        new Heading(HeadingLevel.Level1, new TextRun("Größe & Maß")),
        new Heading(HeadingLevel.Level3, new TextRun("Unter")),
        new Paragraph(new Inline[]
        {
            new TextRun("Normal "),
            new TextRun("fett") { Bold = true }, new TextRun(" "),
            new TextRun("kursiv") { Italic = true, Underline = true }, new TextRun(" "),
            new TextRun("durch") { Strikethrough = TextStrikethrough.Single },
            new TextRun("hoch") { Baseline = TextBaseline.Superscript }, new TextRun("tief") { Baseline = TextBaseline.Subscript },
            new TextRun("bunt") { Background = Color.FromHex("FFFF00"), FontFamily = "Times New Roman", FontSize = Length.FromPoints(13.125), Color = Color.FromHex("1F4E79") },
            new TextRun("groß") { SmallCaps = true }, new TextRun("KAPITÄLCHEN") { AllCaps = true, FontSize = Length.FromPoints(12.5) },
            new TextRun(" é 😀 \"q\" 'a'\nZeile\tTab"),
        }),
        new Paragraph(new TextRun("zentriert eingerückt")) { Style = new ParagraphStyle { Alignment = TextAlignment.Center, LeftIndent = Length.FromPoints(36) } },
        new Paragraph(new TextRun("rechts")) { Style = new ParagraphStyle { Alignment = TextAlignment.Right } },
        new Paragraph(new Inline[]
        {
            new Bookmark("anker"), new TextRun("Link: "),
            new Hyperlink("https://example.org/?a=1&b=2", "Ziel"),
            new Footnote(new Paragraph(new TextRun("Fußnote <1>"))), new Footnote(new Paragraph(new TextRun("zwei"))),
        }),
        new ListBlock("Nums", [Item("a"), new ListItem([new Paragraph(new TextRun("b")), nested]), Item("c")]),
        new ListBlock("Dots", [Item("x"), Item("y")]),
        table,
        new ImageBlock(png, ImageMediaType.Png) { AltText = "Pünktchen", Width = Length.FromPoints(30), Height = Length.FromPoints(22.5) },
        new PageBreak(),
        new Paragraph(new TextRun("Ende")),
    };
    return new PortableDocument(new DocumentMetadata { Title = "Übersicht <A&B>", Language = "de" }, new Section(blocks))
    {
        Numbering =
        [
            new NumberingDefinition("Nums", [new NumberingLevel { Kind = ListKind.Number }, new NumberingLevel { Kind = ListKind.Number }]),
            new NumberingDefinition("Dots", [new NumberingLevel { Kind = ListKind.Bullet }]),
        ],
    };
}

static PortableDocument MacroDocument()
    => new PortableDocument(
        new DocumentMetadata { MacroProject = new MacroProject { Data = new byte[] { 0xD0, 0xCF, 0x11, 0xE0, 1, 2, 3, 4, 5, 6, 7, 8 } } },
        new Section(new Block[] { new Paragraph(new TextRun("Makro")) }));

static PortableDocument RevisionDocument()
{
    var stamp = new DateTimeOffset(2026, 11, 18, 9, 30, 0, TimeSpan.Zero);
    return new PortableDocument(new DocumentMetadata(), new Section(new Block[]
    {
        new Paragraph(new Inline[]
        {
            new TextRun("a "), new TrackedChange(0, TrackedChangeKind.Insertion, "Ann") { Date = stamp }, new TextRun("new"), new TrackedChangeEnd(0), new TextRun(" b "),
            new TrackedChange(1, TrackedChangeKind.Deletion, "Bob") { Date = stamp }, new TextRun("old"), new TrackedChangeEnd(1), new TextRun(" c"),
        }),
        new Paragraph(new Inline[] { new TextRun("x "), new TrackedChange(2, TrackedChangeKind.Deletion, "Ann") { Date = stamp }, new TextRun("gone") }),
        new Paragraph(new Inline[] { new TextRun("too"), new TrackedChangeEnd(2), new TextRun(" y") }),
        new Paragraph(new Inline[]
        {
            new TrackedChange(3, TrackedChangeKind.Insertion, "Cy"), new TextRun("p"),
            new Hyperlink("https://example.com/a", "link"), new TrackedChangeEnd(3),
        }),
    }));
}

static PortableDocument BarcodeDocument()
    => new(new DocumentMetadata(), new Section(new Block[]
    {
        Barcode.Create(BarcodeSymbology.Code128, "Reglet 123", Length.FromPoints(1), Length.FromPoints(40)),
        Barcode.Create(BarcodeSymbology.Ean13, "400638133393", Length.FromPoints(1), Length.FromPoints(40)),
        Barcode.Create(BarcodeSymbology.QrCode, "https://example.com/ä", Length.FromPoints(2)),
    }));
