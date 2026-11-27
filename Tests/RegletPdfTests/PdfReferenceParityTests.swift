import Foundation
import XCTest
@testable import RegletCore
@testable import RegletPdf

/// Cross-validation against the .NET reference writer. Skipped when `dotnet` is
/// unavailable or the reference project is missing. The produced object graph
/// must be structurally identical to the .NET output (compressed stream bytes
/// differ because the Swift DEFLATE compressor is a different implementation).
final class PdfReferenceParityTests: XCTestCase {
    private func dotnetAvailable() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["bash", "-c", "command -v dotnet"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try? process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// The .NET repository: `REGLET_REFERENCE`, otherwise `Reglet` next to this package
    /// (same rule as `build/cross-parity.sh`).
    static let reference = ProcessInfo.processInfo.environment["REGLET_REFERENCE"]
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Reglet").path

    func testMatchesDotNetObjectGraph() throws {
        try XCTSkipUnless(dotnetAvailable(), "dotnet is not installed")
        let reference = Self.reference
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: reference + "/Reglet.sln"),
            "the .NET reference repository is missing")

        // Build the reference PDF with a tiny throwaway project.
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdfparity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let csproj = """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <OutputType>Exe</OutputType>
            <TargetFramework>net10.0</TargetFramework>
            <Nullable>enable</Nullable>
            <ImplicitUsings>enable</ImplicitUsings>
          </PropertyGroup>
          <ItemGroup>
            <ProjectReference Include="\(reference)/src/Reglet/Reglet.csproj" />
            <ProjectReference Include="\(reference)/src/Reglet.Pdf/Reglet.Pdf.csproj" />
            <ProjectReference Include="\(reference)/src/Reglet.Core/Reglet.Core.csproj" />
          </ItemGroup>
        </Project>
        """
        let program = """
        using Reglet;
        var doc = PortableDocument.Create()
            .Metadata(title: "Parity", author: "Autor", language: "de-DE")
            .Heading("Titel", level: 1)
            .Paragraph("Ein Absatz mit Umlauten: äöü ß – Euro €.")
            .BulletList("eins", "zwei")
            .Table(t => t.Header("A", "B").Row("1", "2"))
            .Build();
        using var fs = File.Create("\(temp.path)/ref.pdf");
        new PdfDocumentWriter().WriteAsync(doc, fs).GetAwaiter().GetResult();
        """
        try csproj.write(to: temp.appendingPathComponent("P.csproj"), atomically: true, encoding: .utf8)
        try program.write(to: temp.appendingPathComponent("Program.cs"), atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["bash", "-c", "cd '\(temp.path)' && dotnet run -c Release >/dev/null 2>&1"]
        try process.run()
        process.waitUntilExit()
        try XCTSkipUnless(
            process.terminationStatus == 0, "the .NET reference project did not build/run")

        let referenceBytes = [UInt8](try Data(contentsOf: temp.appendingPathComponent("ref.pdf")))

        let builder = PortableDocumentBuilder()
        _ = builder.metadata(title: "Parity", author: "Autor", language: "de-DE")
        _ = try builder.heading("Titel", level: 1)
        _ = builder.paragraph("Ein Absatz mit Umlauten: äöü ß – Euro €.")
        _ = builder.bulletList("eins", "zwei")
        _ = try builder.table { $0.header("A", "B").row("1", "2") }
        let ours = try write(try builder.build())

        XCTAssertEqual(
            objectGraph(ours), objectGraph(referenceBytes),
            "the Swift PDF object graph differs from the .NET reference")
    }

    /// Reglet 1.7.2–1.7.4: an AutoFit table, a table without borders that reaches into the margin, a paragraph mark
    /// and a header past the top margin give the same PDF in both ports.
    func testMatchesDotNetTableAndMarkFixes() throws {
        try XCTSkipUnless(dotnetAvailable(), "dotnet is not installed")
        let reference = Self.reference
        try XCTSkipUnless(FileManager.default.fileExists(atPath: reference + "/Reglet.sln"), "the .NET reference repository is missing")
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("pdfparity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let csproj = """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup><OutputType>Exe</OutputType><TargetFramework>net10.0</TargetFramework><ImplicitUsings>enable</ImplicitUsings></PropertyGroup>
          <ItemGroup><ProjectReference Include="\(reference)/src/Reglet/Reglet.csproj" /></ItemGroup>
        </Project>
        """
        let program = """
        using Reglet;
        TableRow Row(params string[] texts) => new(texts.Select(text => new TableCell([new Paragraph(new TextRun(text))])));
        var mark = ParagraphStyle.Default with { MarkFontSize = Length.FromPoints(30) };
        var section = new Section([
            new TableBlock([Row("ID", "A long description of the article", "END"), Row("2", "short", "x")]) { AutoFit = true },
            new Paragraph([]) { Style = mark },
            new Paragraph(new TextRun("small") { FontSize = Length.FromPoints(6) }) { Style = mark },
            new TableBlock([Row("A", "B")]) { Border = ParagraphBorder.None, ColumnWidths = [Length.FromPoints(200), Length.FromPoints(271.28)], LeftIndent = Length.FromPoints(-20) },
        ])
        {
            HeaderDistance = Length.FromPoints(100),
            Header = new HeaderFooter(new Paragraph(new TextRun("HDR"))),
        };
        using var fs = File.Create("\(temp.path)/ref.pdf");
        new PdfDocumentWriter().WriteAsync(new PortableDocument(new DocumentMetadata(), section), fs).GetAwaiter().GetResult();
        """
        try csproj.write(to: temp.appendingPathComponent("P.csproj"), atomically: true, encoding: .utf8)
        try program.write(to: temp.appendingPathComponent("Program.cs"), atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["bash", "-c", "cd '\(temp.path)' && dotnet run -c Release >/dev/null 2>&1"]
        try process.run()
        process.waitUntilExit()
        try XCTSkipUnless(process.terminationStatus == 0, "the .NET reference project did not build/run")
        let referenceBytes = [UInt8](try Data(contentsOf: temp.appendingPathComponent("ref.pdf")))

        func row(_ texts: String...) throws -> TableRow { try TableRow(cells: try texts.map { try TableCell(blocks: [Paragraph(TextRun(text: $0))]) }) }
        let mark = try ParagraphStyle(markFontSize: Length(points: 30))
        let section = try Section(
            blocks: [
                try TableBlock(rows: [try row("ID", "A long description of the article", "END"), try row("2", "short", "x")], autoFit: true),
                Paragraph(inlines: [], style: mark),
                Paragraph(inlines: [try TextRun(text: "small", fontSize: Length(points: 6))], style: mark),
                try TableBlock(rows: [try row("A", "B")], columnWidths: [try Length(points: 200), try Length(points: 271.28)],
                               border: ParagraphBorder.none, leftIndent: Length(points: -20)),
            ],
            header: HeaderFooter(Paragraph(TextRun(text: "HDR"))), headerDistance: Length(points: 100))
        let ours = try write(try PortableDocument(DocumentMetadata(), sections: [section]))
        XCTAssertEqual(objectGraph(ours), objectGraph(referenceBytes), "the Swift PDF differs from the .NET reference for the 1.7.2–1.7.4 fixes")
    }

    private func write(_ document: PortableDocument) throws -> [UInt8] {
        var output: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &output)
        return output
    }

    /// The embedded-font path (phase P/H13–H15): the same font file is embedded by
    /// both writers; the object graph (FontFile2, descriptor, CIDFont, Type0,
    /// ToUnicode) must match.
    func testMatchesDotNetEmbeddedFontGraph() throws {
        try XCTSkipUnless(dotnetAvailable(), "dotnet is not installed")
        let reference = Self.reference
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: reference + "/Reglet.sln"),
            "the .NET reference repository is missing")

        let fontData = PdfSyntheticFont.build(family: "Parity", style: "Regular")

        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdfparity-font-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try Data(fontData).write(to: temp.appendingPathComponent("font.ttf"))

        let csproj = """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <OutputType>Exe</OutputType>
            <TargetFramework>net10.0</TargetFramework>
            <Nullable>enable</Nullable>
            <ImplicitUsings>enable</ImplicitUsings>
          </PropertyGroup>
          <ItemGroup>
            <ProjectReference Include="\(reference)/src/Reglet/Reglet.csproj" />
            <ProjectReference Include="\(reference)/src/Reglet.Pdf/Reglet.Pdf.csproj" />
            <ProjectReference Include="\(reference)/src/Reglet.Core/Reglet.Core.csproj" />
          </ItemGroup>
        </Project>
        """
        let program = """
        using Reglet;
        var font = File.ReadAllBytes("\(temp.path)/font.ttf");
        var doc = PortableDocument.Create()
            .Metadata(title: "Parity", author: "Autor", language: "de-DE")
            .Paragraph(p => p.Span("AB", fontFamily: "Parity"))
            .Build();
        using var fs = File.Create("\(temp.path)/ref.pdf");
        new PdfDocumentWriter().WriteAsync(
            doc, fs, new PdfWriteOptions { Fonts = new Dictionary<string, byte[]> { ["Parity"] = font } })
            .GetAwaiter().GetResult();
        """
        try csproj.write(to: temp.appendingPathComponent("P.csproj"), atomically: true, encoding: .utf8)
        try program.write(to: temp.appendingPathComponent("Program.cs"), atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["bash", "-c", "cd '\(temp.path)' && dotnet run -c Release >/dev/null 2>&1"]
        try process.run()
        process.waitUntilExit()
        try XCTSkipUnless(
            process.terminationStatus == 0, "the .NET reference project did not build/run")

        let referenceBytes = [UInt8](try Data(contentsOf: temp.appendingPathComponent("ref.pdf")))

        // Build the same synthetic font bytes so both writers use identical input.
        let builder = PortableDocumentBuilder()
        _ = builder.metadata(title: "Parity", author: "Autor", language: "de-DE")
        _ = try builder.paragraph { try $0.span("AB", fontFamily: "Parity") }
        let document = try builder.build()
        var ours: [UInt8] = []
        _ = try PdfDocumentWriter.write(
            document, to: &ours, options: PdfWriteOptions(fonts: ["Parity": fontData]))

        XCTAssertEqual(
            objectGraph(ours), objectGraph(referenceBytes),
            "the Swift PDF object graph differs from the .NET reference for an embedded font")
    }

    /// The text-shaping path (phase P): the same ligature font is embedded by both
    /// writers; the shaped content stream (ligature glyph + ToUnicode) must match.
    func testMatchesDotNetShapedText() throws {
        try XCTSkipUnless(dotnetAvailable(), "dotnet is not installed")
        let reference = Self.reference
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: reference + "/Reglet.sln"),
            "the .NET reference repository is missing")

        let fontData = PdfShapingFixture.ligatureFont()

        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdfparity-shaping-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try Data(fontData).write(to: temp.appendingPathComponent("font.ttf"))

        let csproj = """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <OutputType>Exe</OutputType>
            <TargetFramework>net10.0</TargetFramework>
            <Nullable>enable</Nullable>
            <ImplicitUsings>enable</ImplicitUsings>
          </PropertyGroup>
          <ItemGroup>
            <ProjectReference Include="\(reference)/src/Reglet/Reglet.csproj" />
            <ProjectReference Include="\(reference)/src/Reglet.Pdf/Reglet.Pdf.csproj" />
            <ProjectReference Include="\(reference)/src/Reglet.Core/Reglet.Core.csproj" />
          </ItemGroup>
        </Project>
        """
        let program = """
        using Reglet;
        var font = File.ReadAllBytes("\(temp.path)/font.ttf");
        var doc = PortableDocument.Create()
            .Paragraph(p => p.Span("fi", fontFamily: "Shape"))
            .Build();
        using var fs = File.Create("\(temp.path)/ref.pdf");
        new PdfDocumentWriter().WriteAsync(
            doc, fs, new PdfWriteOptions { Fonts = new Dictionary<string, byte[]> { ["Shape"] = font } })
            .GetAwaiter().GetResult();
        """
        try csproj.write(to: temp.appendingPathComponent("P.csproj"), atomically: true, encoding: .utf8)
        try program.write(to: temp.appendingPathComponent("Program.cs"), atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["bash", "-c", "cd '\(temp.path)' && dotnet run -c Release >/dev/null 2>&1"]
        try process.run()
        process.waitUntilExit()
        try XCTSkipUnless(
            process.terminationStatus == 0, "the .NET reference project did not build/run")

        let referenceBytes = [UInt8](try Data(contentsOf: temp.appendingPathComponent("ref.pdf")))

        let builder = PortableDocumentBuilder()
        _ = try builder.paragraph { try $0.span("fi", fontFamily: "Shape") }
        let document = try builder.build()
        var ours: [UInt8] = []
        _ = try PdfDocumentWriter.write(
            document, to: &ours, options: PdfWriteOptions(fonts: ["Shape": fontData]))

        XCTAssertEqual(
            objectGraph(ours), objectGraph(referenceBytes),
            "the Swift PDF object graph differs from the .NET reference for shaped text")
    }

    /// Phase R: the same synthetic font and metadata are written as PDF/A-2b by
    /// both writers; the object graph (OutputIntent, ICC profile, XMP, trailer
    /// ID) must match.
    func testMatchesDotNetPdfA2bGraph() throws {
        try XCTSkipUnless(dotnetAvailable(), "dotnet is not installed")
        let reference = Self.reference
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: reference + "/Reglet.sln"),
            "the .NET reference repository is missing")

        let fontData = PdfHalloFont.build()

        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdfparity-pdfa-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try Data(fontData).write(to: temp.appendingPathComponent("font.ttf"))

        let csproj = """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <OutputType>Exe</OutputType>
            <TargetFramework>net10.0</TargetFramework>
            <Nullable>enable</Nullable>
            <ImplicitUsings>enable</ImplicitUsings>
          </PropertyGroup>
          <ItemGroup>
            <ProjectReference Include="\(reference)/src/Reglet/Reglet.csproj" />
            <ProjectReference Include="\(reference)/src/Reglet.Pdf/Reglet.Pdf.csproj" />
            <ProjectReference Include="\(reference)/src/Reglet.Core/Reglet.Core.csproj" />
          </ItemGroup>
        </Project>
        """
        let program = """
        using Reglet;
        var font = File.ReadAllBytes("\(temp.path)/font.ttf");
        var doc = PortableDocument.Create()
            .Metadata(title: "Parity", author: "Autor", language: "de-DE")
            .Paragraph("Hallo")
            .Build();
        using var fs = File.Create("\(temp.path)/ref.pdf");
        new PdfDocumentWriter().WriteAsync(
            doc, fs,
            new PdfWriteOptions
            {
                PdfA = PdfAConformance.PdfA2b,
                Fonts = new Dictionary<string, byte[]> { [""] = font },
            }).GetAwaiter().GetResult();
        """
        try csproj.write(to: temp.appendingPathComponent("P.csproj"), atomically: true, encoding: .utf8)
        try program.write(to: temp.appendingPathComponent("Program.cs"), atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["bash", "-c", "cd '\(temp.path)' && dotnet run -c Release >/dev/null 2>&1"]
        try process.run()
        process.waitUntilExit()
        try XCTSkipUnless(
            process.terminationStatus == 0, "the .NET reference project did not build/run")

        let referenceBytes = [UInt8](try Data(contentsOf: temp.appendingPathComponent("ref.pdf")))

        let builder = PortableDocumentBuilder()
        _ = builder.metadata(title: "Parity", author: "Autor", language: "de-DE")
        _ = builder.paragraph("Hallo")
        let document = try builder.build()
        var ours: [UInt8] = []
        _ = try PdfDocumentWriter.write(
            document, to: &ours,
            options: PdfWriteOptions(fonts: ["" : fontData], pdfA: .pdfA2b))

        XCTAssertEqual(
            objectGraph(ours), objectGraph(referenceBytes),
            "the Swift PDF/A object graph differs from the .NET reference")
    }

    /// Phase Q: the tagged structure tree, MarkInfo, ViewerPreferences, XMP,
    /// `/Lang` and marked content must match the .NET reference output.
    func testMatchesDotNetTaggedPdfGraph() throws {
        try XCTSkipUnless(dotnetAvailable(), "dotnet is not installed")
        let reference = Self.reference
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: reference + "/Reglet.sln"),
            "the .NET reference repository is missing")

        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdfparity-tagged-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let imageData = taggedPng()
        try Data(imageData).write(to: temp.appendingPathComponent("img.png"))

        let csproj = """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <OutputType>Exe</OutputType>
            <TargetFramework>net10.0</TargetFramework>
            <Nullable>enable</Nullable>
            <ImplicitUsings>enable</ImplicitUsings>
          </PropertyGroup>
          <ItemGroup>
            <ProjectReference Include="\(reference)/src/Reglet/Reglet.csproj" />
            <ProjectReference Include="\(reference)/src/Reglet.Pdf/Reglet.Pdf.csproj" />
            <ProjectReference Include="\(reference)/src/Reglet.Core/Reglet.Core.csproj" />
          </ItemGroup>
        </Project>
        """
        let program = """
        using Reglet;
        var image = new ImageBlock(File.ReadAllBytes("\(temp.path)/img.png"), ImageMediaType.Png)
        {
            AltText = "Diagramm",
        };
        var table = new TableBlock(new TableRow[]
        {
            new TableRow(new TableCell("Header")) { IsHeader = true },
            new TableRow(new TableCell(new Block[] {
                new Heading(HeadingLevel.Level2, new TextRun("CellTitle")),
                new Paragraph(new TextRun("One")) { Style = new ParagraphStyle {
                    SpaceBefore = Length.FromPoints(7), SpaceAfter = Length.FromPoints(30),
                    LineSpacing = LineSpacing.Exactly(Length.FromPoints(40)) } },
                new Paragraph(new Inline[] { new TextRun("Two"), new Footnote(new Paragraph(new TextRun("CELLNOTE"))) }), image,
                new TableBlock(new[] { new TableRow(new TableCell(
                    new Heading(HeadingLevel.Level2, new TextRun("NestedTitle")))) }),
                new Heading(HeadingLevel.Level2, new TextRun("LastCellTitle")),
            })),
        });
        var section = new Section(new Block[]
        {
            new TableOfContents(),
            new Heading(HeadingLevel.Level1, new TextRun("Title")),
            new Paragraph(new Inline[] { new TextRun(string.Concat(Enumerable.Repeat("Marked ", 900))) {
                Highlight = new Color(255, 255, 0), FontSize = Length.FromPoints(24),
                Border = new ParagraphBorder(BorderStyle.Single, Length.FromPoints(1), new Color(255, 0, 0))
            }, new Footnote(new Paragraph(new Inline[] { new Bookmark("NoteTarget"),
                new TextRun("STARTNOTE " + string.Concat(Enumerable.Repeat("longnote ", 800)) + " ENDNOTE") }))
            }) { Style = new ParagraphStyle {
                Background = new Color(255, 255, 0), Borders = new ParagraphBorders {
                    Top = new ParagraphBorder(BorderStyle.Single, Length.FromPoints(1), new Color(255, 0, 0)),
                    Bottom = new ParagraphBorder(BorderStyle.Single, Length.FromPoints(1), new Color(255, 0, 0)) } } },
            table,
            image,
        })
        {
            Header = new HeaderFooter(new Paragraph(new TextRun("Header"))),
        };
        var doc = new PortableDocument(
            new DocumentMetadata { Title = "Barrierefrei", Language = "de-DE" }, section);
        using var fs = File.Create("\(temp.path)/ref.pdf");
        new PdfDocumentWriter().WriteAsync(doc, fs).GetAwaiter().GetResult();
        """
        try csproj.write(to: temp.appendingPathComponent("P.csproj"), atomically: true, encoding: .utf8)
        try program.write(to: temp.appendingPathComponent("Program.cs"), atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["bash", "-c", "cd '\(temp.path)' && dotnet run -c Release >/dev/null 2>&1"]
        try process.run()
        process.waitUntilExit()
        try XCTSkipUnless(
            process.terminationStatus == 0, "the .NET reference project did not build/run")

        let referenceBytes = [UInt8](try Data(contentsOf: temp.appendingPathComponent("ref.pdf")))

        let image = try ImageBlock(imageData, mediaType: .png, altText: "Diagramm")
        let table = try TableBlock(rows: [
            try TableRow(cells: [TableCell("Header")], isHeader: true),
            try TableRow(cells: [TableCell(blocks: [
                Heading(.level2, inlines: [TextRun(text: "CellTitle")]),
                Paragraph(inlines: [TextRun(text: "One")], style: ParagraphStyle(
                    spaceBefore: Length(points: 7), spaceAfter: Length(points: 30),
                    lineSpacing: .exactly(Length(points: 40)))),
                Paragraph(inlines: [TextRun(text: "Two"), Footnote(Paragraph(TextRun(text: "CELLNOTE")))]), image,
                TableBlock(rows: [TableRow(cells: [TableCell(blocks: [
                    Heading(.level2, inlines: [TextRun(text: "NestedTitle")]),
                ])])]),
                Heading(.level2, inlines: [TextRun(text: "LastCellTitle")]),
            ])]),
        ])
        let section = try Section(
            blocks: [
                TableOfContents(),
                Heading(.level1, inlines: [TextRun(text: "Title")]),
                Paragraph(inlines: [TextRun(text: String(repeating: "Marked ", count: 900),
                    highlight: Color(r: 255, g: 255, b: 0), fontSize: Length(points: 24),
                    border: ParagraphBorder(style: .single, width: Length(points: 1), color: Color(r: 255, g: 0, b: 0))),
                    Footnote(Paragraph(inlines: [Bookmark(name: "NoteTarget"),
                        TextRun(text: "STARTNOTE " + String(repeating: "longnote ", count: 800) + " ENDNOTE")]))],
                    style: ParagraphStyle(borders: ParagraphBorders(
                        top: ParagraphBorder(style: .single, width: Length(points: 1), color: Color(r: 255, g: 0, b: 0)),
                        bottom: ParagraphBorder(style: .single, width: Length(points: 1), color: Color(r: 255, g: 0, b: 0))),
                        background: Color(r: 255, g: 255, b: 0))),
                table,
                image,
            ],
            header: HeaderFooter(Paragraph(TextRun(text: "Header"))))
        let document = try PortableDocument(
            DocumentMetadata(title: "Barrierefrei", language: "de-DE"), section)
        let ours = try write(document)

        XCTAssertEqual(
            objectGraph(ours), objectGraph(referenceBytes),
            "the Swift tagged PDF object graph differs from the .NET reference")
    }

    /// The PNG used by the tagged-PDF parity test (matches `RenderFixtures.CreatePng`).
    private func taggedPng() -> [UInt8] {
        let width = 4, height = 4
        let (red, green, blue): (UInt8, UInt8, UInt8) = (10, 20, 30)
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var ihdr = [UInt8](repeating: 0, count: 13)
        ihdr[0] = UInt8((width >> 24) & 0xFF); ihdr[1] = UInt8((width >> 16) & 0xFF)
        ihdr[2] = UInt8((width >> 8) & 0xFF); ihdr[3] = UInt8(width & 0xFF)
        ihdr[4] = UInt8((height >> 24) & 0xFF); ihdr[5] = UInt8((height >> 16) & 0xFF)
        ihdr[6] = UInt8((height >> 8) & 0xFF); ihdr[7] = UInt8(height & 0xFF)
        ihdr[8] = 8; ihdr[9] = 2

        var raw: [UInt8] = []
        for _ in 0..<height {
            raw.append(0)
            for _ in 0..<width { raw.append(contentsOf: [red, green, blue]) }
        }
        appendChunk(&bytes, "IHDR", ihdr)
        appendChunk(&bytes, "IDAT", try! PdfStreamCompressor.compress(raw))
        appendChunk(&bytes, "IEND", [])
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

    /// A structural fingerprint of the PDF: every indirect object with its
    /// stream payload decompressed and the `/Length` normalised.
    private func objectGraph(_ pdf: [UInt8]) -> [String] {
        let data = pdf
        var result: [String] = []
        var cursor = 0
        let marker = Array(" 0 obj\n".utf8)
        while cursor < data.count {
            guard let offset = find(data, marker, cursor) else { break }
            // The object number is the digits immediately before the marker.
            var start = offset
            while start > 0, data[start - 1] >= 48, data[start - 1] <= 57 { start -= 1 }
            let number = String(decoding: data[start..<offset], as: UTF8.self)
            guard let end = find(data, Array("\nendobj".utf8), offset) else { break }
            var body = Array(data[(offset + marker.count)..<end])
            if let streamStart = find(body, Array("stream\n".utf8), 0) {
                let headerEnd = streamStart + "stream\n".utf8.count
                let header = String(decoding: body[0..<streamStart], as: UTF8.self)
                    .replacingOccurrences(of: "/Length \(body.count)", with: "/Length")
                let streamEnd = find(body, Array("\nendstream".utf8), headerEnd) ?? body.count
                let payload = Array(body[headerEnd..<streamEnd])
                let decoded = (try? PdfStreamCompressor.decompress(payload)) ?? payload
                let normalizedHeader = normalizeLength(header)
                body = Array("\(normalizedHeader)<PAYLOAD>\(String(decoding: decoded, as: UTF8.self))".utf8)
            }
            result.append("\(number):\(String(decoding: body, as: UTF8.self))")
            cursor = end
        }
        return result.sorted()
    }

    private func normalizeLength(_ header: String) -> String {
        guard let range = header.range(of: "/Length ") else { return header }
        var end = range.upperBound
        while end < header.endIndex, header[end].isNumber { end = header.index(after: end) }
        return header.replacingCharacters(in: range.upperBound..<end, with: "N")
    }

    private func find(_ data: [UInt8], _ needle: [UInt8], _ from: Int) -> Int? {
        guard !needle.isEmpty, data.count >= needle.count else { return nil }
        var index = max(0, from)
        while index + needle.count <= data.count {
            if Array(data[index..<(index + needle.count)]) == needle { return index }
            index += 1
        }
        return nil
    }
}
