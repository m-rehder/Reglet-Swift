// Reader parity helper. "gen <dir>" writes a document with the model features the writers
// support (features.docx/.odt/...); "rtf <dir> <file>..." writes files as RTF; "dump <file>..." writes <file>.net.txt with the model the .NET
// reader builds, normalized like the Swift dumper (ParityWriter dump). Run by
// build/reader-parity.sh against the reference repository.
using System.Collections;
using System.Globalization;
using System.IO.Compression;
using System.Buffers.Binary;
using System.Reflection;
using System.Text;
using Reglet;

if (args.Length > 0 && args[0] == "convert")
{
    // convert <out-dir> <file>...: read each file and write it in the two other formats, so the
    // writers can be compared on the same (read) model.
    foreach (var path in args.Skip(2))
    {
        PortableDocument read;
        try
        {
            read = DocumentReader.Read(path).Document;
        }
        catch (DocumentValidationException exception)
        {
            // An encrypted gallery example needs its password; both sides leave such a file out.
            Console.WriteLine($"read skipped {Path.GetFileName(path)}: {exception.Message}");
            continue;
        }

        var source = Path.GetExtension(path).TrimStart('.');
        foreach (var target in new[] { "docx", "odt", "pdf" }.Where(target => target != source))
        {
            try
            {
                await DocumentWriter.WriteAsync(read, Path.Combine(args[1], Path.GetFileName(path) + "." + target));
            }
            catch (Exception exception)
            {
                Console.WriteLine($"convert error {Path.GetFileName(path)} -> {target}: {exception.Message}");
            }
        }
    }

    return;
}

if (args.Length > 0 && args[0] == "rtf")
{
    // rtf <out-dir> <file>...: read each file and write it as RTF (<name>.<ext>.rtf), the corpus of the RTF reader parity.
    foreach (var path in args.Skip(2))
    {
        try
        {
            await DocumentWriter.WriteAsync(DocumentReader.Read(path).Document, Path.Combine(args[1], Path.GetFileName(path) + ".rtf"));
        }
        catch (Exception exception)
        {
            Console.WriteLine($"rtf skipped {Path.GetFileName(path)}: {exception.Message}");
        }
    }

    return;
}

if (args.Length > 0 && args[0] == "dump")
{
    foreach (var path in args.Skip(1))
    {
        var lines = new List<string>();
        try
        {
            // "x.recover.pdf": a PDF read with the structure recovery (ADR-0033).
            var result = path.EndsWith(".recover.pdf", StringComparison.Ordinal)
                ? new PdfDocumentReader().Read(File.OpenRead(path), new PdfReadOptions { RecoverStructure = true, RecoverFormulas = true })
                : DocumentReader.Read(path);
            Walk("doc", result.Document, lines, 0, new HashSet<object>(ReferenceEqualityComparer.Instance));
            foreach (var warning in result.Warnings) lines.Add("warning = " + warning.Message);
        }
        catch (Exception exception)
        {
            lines.Add("error = " + exception.GetType().Name + ": " + exception.Message);
        }

        File.WriteAllLines(path + ".net.txt", lines);
    }
    return;
}

var dir = args[1];
static Length P(double points) => Length.FromPoints(points);
var red = Color.FromHex("C00000");
var blue = Color.FromHex("1F4E79");
var png = SolidPng(40, 20);
var svg = Encoding.UTF8.GetBytes("<svg xmlns='http://www.w3.org/2000/svg' width='40' height='20'><rect width='40' height='20' fill='red'/></svg>");

var numbering = new[]
{
    new NumberingDefinition("Bullets", [new NumberingLevel { Kind = ListKind.Bullet }, new NumberingLevel { Kind = ListKind.Bullet }]),
    new NumberingDefinition("Numbers", [new NumberingLevel { Kind = ListKind.Number, Format = ListNumberFormat.Decimal, Start = 3, NumberColor = red, NumberBold = true },
        new NumberingLevel { Kind = ListKind.Number, Format = ListNumberFormat.LowerLetter }]),
};

var run = new TextRun("Formatiert") { Bold = true, Italic = true, Underline = true, UnderlineStyle = TextUnderlineStyle.Double, UnderlineColor = blue,
    Strikethrough = TextStrikethrough.Single, Color = red, Background = blue, Highlight = Color.FromHex("FFFF00"), FontFamily = "Courier New",
    FontSize = P(14), AllCaps = true, Kerning = P(8), CharacterSpacing = P(1.5), HorizontalScaling = 90, Position = P(2), Border = new ParagraphBorder() };
var paragraphStyle = new ParagraphStyle
{
    Alignment = TextAlignment.Justify, LeftIndent = P(20), RightIndent = P(10), FirstLineIndent = P(-10), SpaceBefore = P(6), SpaceAfter = P(3),
    LineSpacing = LineSpacing.Multiple(1.5), KeepWithNext = true, KeepTogether = true, Background = Color.FromHex("EEEEEE"),
    Borders = new ParagraphBorders { Top = new ParagraphBorder(BorderStyle.Double, P(1), red), Bottom = new ParagraphBorder() },
    TabStops = [new TabStop(P(100), TabStopAlignment.Right, TabStopLeader.Dot)],
};

var cellBorders = new ParagraphBorders { Top = new ParagraphBorder(BorderStyle.Single, P(1), red), Left = new ParagraphBorder(BorderStyle.None) };
var table = new TableBlock(
[
    new TableRow(new TableCell("Kopf breit") { ColumnSpan = 2, Background = blue }, new TableCell("K3")) { IsHeader = true, Height = P(30), HeightRule = TableRowHeightRule.Exactly },
    new TableRow(new TableCell("Hoch") { RowSpan = 2, VerticalAlignment = TableCellVerticalAlignment.Center, Borders = cellBorders }, new TableCell("b"), new TableCell("c")) { Height = P(20), HeightRule = TableRowHeightRule.AtLeast },
    new TableRow(new TableCell("e") { VerticalAlignment = TableCellVerticalAlignment.Bottom }, new TableCell(new Paragraph(new TextRun("f")) { Style = new ParagraphStyle { Alignment = TextAlignment.Right } })),
])
{ ColumnWidths = [P(100), P(80), P(60)], Border = new ParagraphBorder(BorderStyle.Single, P(1.5), blue), CellPadding = P(4) };
var percentTable = new TableBlock([new TableRow(new TableCell("Hälfte"))]) { WidthPercent = 50 };

var blocks = new List<Block>
{
    new TableOfContents { Title = "Inhalt" },
    new Heading(HeadingLevel.Level1, new TextRun("Überschrift")),
    new Heading(HeadingLevel.Level2, new TextRun("Unterpunkt")),
    new Paragraph([new TextRun("Normal "), run, new TextRun(" hoch") { Baseline = TextBaseline.Superscript }, new TextRun("tief") { Baseline = TextBaseline.Subscript },
        new TextRun("klein") { SmallCaps = true }, new TextRun("versteckt") { Hidden = true }, new TextRun("Tab\tZeile\nUmbruch")]) { Style = paragraphStyle },
    new Paragraph([new TextRun("Rechts nach links")]) { Style = new ParagraphStyle { RightToLeft = true, PageBreakBefore = true } },
    new Paragraph([new TextRun("Genau"), ]) { Style = new ParagraphStyle { LineSpacing = LineSpacing.Exactly(P(18)) } },
    new Paragraph([new TextRun("Mindestens")]) { Style = new ParagraphStyle { LineSpacing = LineSpacing.AtLeast(P(14)), SpaceAfter = P(0) } },
    new Paragraph([new Hyperlink("https://example.com/a?b=c", "Link"), new TextRun(" und "), new Hyperlink("#ziel", "intern"),
        new Bookmark("ziel"), new TextRun("Ziel"), new BookmarkEnd("ziel"), new Footnote(new Paragraph(new TextRun("Fußnote"))),
        new Footnote(new Paragraph(new TextRun("Endnote"))) { Kind = NoteKind.Endnote }]),
    new Paragraph(new Inline[] { new TextRun("k "), new Comment(0, "Ann", "Kommentar") { Initials = "A", Date = new DateTimeOffset(2026, 11, 18, 9, 30, 0, TimeSpan.Zero), Resolved = true,
        Replies = new[] { new Comment(1, "Bob", "Antwort") } }, new TextRun("markiert"), new CommentEnd(0), new Comment(2, "Cy", "Punkt") }),
    new Paragraph(new Inline[] { new TextRun("r "), new TrackedChange(0, TrackedChangeKind.Insertion, "Ann") { Date = new DateTimeOffset(2026, 11, 18, 9, 30, 0, TimeSpan.Zero) }, new TextRun("neu"), new TrackedChangeEnd(0),
        new TextRun(" "), new TrackedChange(1, TrackedChangeKind.Deletion, "Bob"), new TextRun("alt"), new TrackedChangeEnd(1) }),
    new EmbeddedObject(new byte[] { 0xD0, 0xCF, 0x11, 0xE0, 1, 2, 3, 4 }, EmbeddedObjectKind.OleStorage, Length.FromPoints(150), Length.FromPoints(75))
        { ProgId = "Package", Preview = new ImageBlock(Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mNgAAIAAAUAAen63NgAAAAASUVORK5CYII="), ImageMediaType.Png) },
    new Paragraph([new PageNumberField(), new TextRun("/"), new PageCountField(), new TextRun(" "), new DateField(new DateTimeOffset(2026, 1, 2, 0, 0, 0, TimeSpan.Zero)),
        new DocPropertyField("Title"), new DocVariableField("Kunde"), new PageRefField("ziel"), new Field("SEQ Abbildung"), new Field("REF ziel \\h", "Ziel"), new Field("IF 1 = 1 \"ja\" \"nein\"")]),
    new ListBlock("Bullets", [new ListItem(new Paragraph(new TextRun("Punkt eins"))), new ListItem([new Paragraph(new TextRun("Punkt zwei")),
        new ListBlock("Bullets", [new ListItem(new Paragraph(new TextRun("innen")))]) { NestingLevel = 2 }])]),
    new ListBlock("Numbers", [new ListItem(new Paragraph(new TextRun("drei"))), new ListItem(new Paragraph(new TextRun("vier")))]),
    table,
    percentTable,
    new ImageBlock(png, ImageMediaType.Png) { AltText = "Bild", Width = P(80), Height = P(40) },
    new ImageBlock(png, ImageMediaType.Png) { Wrap = ImageWrap.Square, OffsetX = P(20), OffsetY = P(10), Crop = new ImageCrop(0.1, 0, 0.1, 0) },
    new ImageBlock(png, ImageMediaType.Png) { Wrap = ImageWrap.TopAndBottom },
    new ImageBlock(png, ImageMediaType.Png) { Wrap = ImageWrap.Through },
    new ImageBlock(png, ImageMediaType.Png) { Wrap = ImageWrap.Behind },
    new ImageBlock(png, ImageMediaType.Png) { Wrap = ImageWrap.InFront },
    new ImageBlock(svg, ImageMediaType.Svg) { Width = P(40), Height = P(20) },
    new Chart(ChartKind.Column, [new ChartSeries("x", new double[] { 1, 2.5, 3 }), new ChartSeries("y", new double[] { 3, 1, 2 }) { Color = Color.FromHex("#112233") }], ["Q1", "Q2", "Q3"])
        { Title = "Umsatz", CategoryAxisTitle = "Quartal", ValueAxisTitle = "Wert", Minimum = 0, Maximum = 10, AltText = "Säulen" },
    new Chart(ChartKind.Scatter, [new ChartSeries("s", new double[] { 1, 4, 9 }, new double[] { 1, 2, 3 })]),
    new ColumnBreak(),
    new PageBreak(),
    new Paragraph(new TextRun("Ende")),
};

var section1 = new Section(blocks)
{
    PageSize = PageSize.Letter, Orientation = PageOrientation.Portrait, Margins = new PageMargins(P(50), P(40), P(60), P(30)),
    Header = new HeaderFooter(new Paragraph(new TextRun("Kopf"))), Footer = new HeaderFooter(new Paragraph([new TextRun("Seite "), new PageNumberField()])),
    FirstHeader = new HeaderFooter(new Paragraph(new TextRun("Erster Kopf"))), EvenFooter = new HeaderFooter(new Paragraph(new TextRun("Gerade"))),
    PageNumberStart = 5, TextColumns = 2,
    LineNumbering = new LineNumbering { CountBy = 5, Start = 1, Distance = P(12), Restart = LineNumberRestart.Continuous },
    PageBorders = new PageBorders { Top = new ParagraphBorder(BorderStyle.Single, P(2), red), Bottom = new ParagraphBorder(), Offset = P(24) },
};
var section2 = new Section(new Paragraph(new TextRun("Quer"))) { Orientation = PageOrientation.Landscape, StartType = SectionStartType.OddPage };

var document = new PortableDocument(new DocumentMetadata
{
    Title = "Funktionen", Author = "Prüfer", Subject = "Reader", Keywords = ["a", "b"], Language = "de-DE",
    Created = new DateTimeOffset(2026, 11, 12, 8, 0, 0, TimeSpan.Zero),
    CustomProperties = new Dictionary<string, string> { ["Projekt"] = "X" }, Variables = new Dictionary<string, string> { ["Kunde"] = "Muster" },
}, [section1, section2])
{
    Numbering = numbering,
    Styles = [new ParagraphStyle { StyleName = "Zitat", Italic = true, LeftIndent = P(36) }],
    CharacterStyles = [new CharacterStyle("Betont") { Bold = true, Color = red }],
};
foreach (var ext in new[] { "docx", "odt", "pdf", "html", "rtf" })
{
    var result = await DocumentWriter.WriteAsync(document, Path.Combine(dir, "features." + ext));
    foreach (var w in result.Warnings) Console.WriteLine(ext + ": " + w.Message);
}

// Hand-written HTML for the reader parity: tolerant parsing, entities, spans, nesting, data: image, script/style.
var onePixel = Convert.ToBase64String(SolidPng(1, 1));
File.WriteAllText(Path.Combine(dir, "hand-1.html"), "<!DOCTYPE html><html><head><meta charset=utf-8><title>Handarbeit &amp; Co</title><style>p{color:red}</style><script>var x = '<p>no</p>';</script></head>"
    + "<body><h1>Kopf</h1><p>Eins <b>fett <i>und schief</b> nur schief</i><br>Zeile &auml;&ouml;&uuml; &#8364; &#x41; &bogus; &amp;amp;<p>Zwei <a href=\"https://example.org/?a=1&amp;b=2\">Link</a> und <a href=\"javascript:x()\">böse</a>"
    + "<ul><li>a<ul><li>b<li>c</ul><li>d</ul><ol><li>x<li>y</ol><pre>  roh\n text </pre></body></html>");
File.WriteAllText(Path.Combine(dir, "hand-2.html"), "<table border=1><thead><tr><th>A<th colspan=2>B</thead><tr><td rowspan=2>x<td>y<td>z<tr><td>1<td>2</table><p style=\"text-align:center;margin-left:20pt\"><span style=\"color:#f00;font-size:14pt;font-family:'Courier New', monospace;text-decoration:underline line-through\">Rot</span>"
    + "<font color=blue face=Arial size=5>Blau</font><sup>2</sup><sub>i</sub><img src=\"data:image/png;base64," + onePixel + "\" alt=\"Pixel\" width=40 height=30><img src=\"http://example.org/a.png\" alt=\"Fern\">");
File.WriteAllBytes(Path.Combine(dir, "hand-3.html"), Encoding.Latin1.GetBytes("<meta http-equiv=\"Content-Type\" content=\"text/html; charset=iso-8859-1\"><p>Gr\u00FC\u00DFe &nbsp;da &lt;tag&gt;</p><iframe src=x></iframe><input value=y><div>Block <div>innen</div> nach</div><blockquote>Zitat</blockquote><center>Mitte</center>"));

static string Name(string name) => char.ToLowerInvariant(name[0]) + name[1..];

static void Walk(string path, object? value, List<string> lines, int depth, HashSet<object> seen)
{
    if (value is null) return;
    if (depth > 60) { lines.Add(path + " = <deep>"); return; }
    switch (value)
    {
        case string text: lines.Add(path + " = " + text.Replace("\n", "\\n").Replace("\r", "\\r")); return;
        case bool flag: lines.Add(path + " = " + (flag ? "true" : "false")); return;
        case double number: lines.Add(path + " = " + Math.Round(number, 3).ToString(CultureInfo.InvariantCulture)); return;
        case float number: lines.Add(path + " = " + Math.Round(number, 3).ToString(CultureInfo.InvariantCulture)); return;
        case int or long or short or byte or uint or ulong or ushort or sbyte:
            lines.Add(path + " = " + Convert.ToString(value, CultureInfo.InvariantCulture)); return;
        case Enum e: lines.Add(path + " = " + Name(e.ToString())); return;
        case DateTimeOffset date: lines.Add(path + " = " + date.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture)); return;
        case DateTime date: lines.Add(path + " = " + date.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture)); return;
        case Length length: lines.Add(path + " = " + Math.Round(length.Points, 3).ToString(CultureInfo.InvariantCulture) + "pt"); return;
        case Color color: lines.Add(path + " = " + $"#{color.Red:X2}{color.Green:X2}{color.Blue:X2}"); return;
        case ReadOnlyMemory<byte> bytes: lines.Add(path + " = <" + bytes.Length + " bytes>"); return;
        case byte[] bytes: lines.Add(path + " = <" + bytes.Length + " bytes>"); return;
    }

    var type = value.GetType();
    if (!type.IsValueType && !seen.Add(value)) { lines.Add(path + " = <cycle>"); return; }
    if (value is IDictionary dictionary)
    {
        foreach (var key in dictionary.Keys.Cast<object>().OrderBy(k => k.ToString(), StringComparer.Ordinal))
            Walk(path + "[" + key + "]", dictionary[key], lines, depth + 1, seen);
        seen.Remove(value);
        return;
    }

    if (value is IEnumerable sequence)
    {
        var index = 0;
        foreach (var item in sequence) Walk(path + "[" + index++ + "]", item, lines, depth + 1, seen);
        seen.Remove(value);
        return;
    }

    lines.Add(path + ".@type = " + type.Name);
    foreach (var property in type.GetProperties(BindingFlags.Public | BindingFlags.Instance).OrderBy(p => Name(p.Name), StringComparer.Ordinal))
    {
        if (property.GetIndexParameters().Length > 0) continue;
        var name = Name(property.Name);
        if (name.StartsWith("source", StringComparison.Ordinal) && name != "sourceHasUnmodelledContent") continue;
        object? child;
        try { child = property.GetValue(value); } catch { continue; }
        Walk(path + "." + name, child, lines, depth + 1, seen);
    }

    // Only ancestors count as a cycle; a shared instance (a style) is dumped at each use.
    if (!type.IsValueType) seen.Remove(value);
}

static byte[] SolidPng(int width, int height)
{
    var raw = new byte[height * (1 + width * 3)];
    for (var i = 0; i < raw.Length; i++) raw[i] = i % (1 + width * 3) == 0 ? (byte)0 : (byte)120;
    using var output = new MemoryStream();
    using (var z = new ZLibStream(output, CompressionLevel.Optimal, true)) z.Write(raw);
    var png = new List<byte> { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
    var ihdr = new byte[13]; BinaryPrimitives.WriteInt32BigEndian(ihdr, width); BinaryPrimitives.WriteInt32BigEndian(ihdr.AsSpan(4), height); ihdr[8] = 8; ihdr[9] = 2;
    Chunk(png, "IHDR", ihdr); Chunk(png, "IDAT", output.ToArray()); Chunk(png, "IEND", []);
    return png.ToArray();
}
static void Chunk(List<byte> target, string type, byte[] data)
{
    var len = new byte[4]; BinaryPrimitives.WriteInt32BigEndian(len, data.Length); target.AddRange(len);
    var body = Encoding.ASCII.GetBytes(type).Concat(data).ToArray(); target.AddRange(body);
    var crc = new byte[4]; BinaryPrimitives.WriteUInt32BigEndian(crc, Crc(body)); target.AddRange(crc);
}

static uint Crc(byte[] bytes)
{
    var crc = 0xFFFFFFFFu;
    foreach (var b in bytes) { crc ^= b; for (var k = 0; k < 8; k++) crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320u : crc >> 1; }
    return ~crc;
}
