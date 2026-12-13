import Foundation
import XCTest
@testable import Reglet
@testable import RegletCore
import RegletFonts
@testable import RegletImaging
@testable import RegletPdf
import RegletXml

/// XPS (ADR-0053 phase 8), port of the .NET `RasterChecks.Xps`: a document laid out by the PDF writer and each page
/// translated by the painter in vector mode; the package's parts and relationships, text as glyphs of a subset font,
/// links, the outline, and what XPS cannot draw as images in their place.
extension RasterChecks {
    private static let xps = "http://schemas.microsoft.com/xps/2005/06"

    func testXpsDocuments() throws {
        let png = try PngEncoder.encode(width: 4, height: 2, components: 3, samples: [UInt8](repeating: 200, count: 24), alpha: nil)
        let document = try PortableDocument(DocumentMetadata(title: "XPS check", author: "Reglet"), sections: [try Section(blocks: [
            Heading(.level1, inlines: [TextRun(text: "AOA")]),
            Paragraph(inlines: [
                TextRun(text: "AOAOA OAOAO "), try Hyperlink(target: "https://example.com/a?b=1&c=2", text: "CACA"), TextRun(text: " "),
                try Hyperlink(target: "#Far", text: "SASA"),
            ]),
            try ImageBlock(png, mediaType: .png),
            PageBreak(),
            Paragraph(inlines: [try Bookmark(name: "Far"), TextRun(text: "AAAA OOOO")]),
        ])])

        // The standard fonts the layout leaves unembedded are drawn by the test font standing in for Helvetica.
        var options = PdfWriteOptions.default
        options.fontCollection = try FontCollection.empty.add("Arimo", try FontFace.load(testTrueType()))
        let written = try XpsDocumentWriter.run(document, options: options)
        XCTAssertTrue(written.result.warnings.isEmpty, "no warnings: \(written.result.warnings.map(\.message))")
        let package = try XpsPackage(written.data)

        XCTAssertEqual(package.pages.count, 2, "two pages")
        let text = package.pages.flatMap { Self.descendants($0, "Glyphs") }.compactMap { $0.attribute("", "UnicodeString") }.joined()
        XCTAssertTrue(text.contains("AOAOA") && text.contains("OAOAO") && text.contains("AAAA") && text.contains("CACA"), "the text as glyphs: \(text)")
        XCTAssertFalse(package.pages.flatMap { Self.descendants($0, "Path") }.contains { ($0.attribute("", "Data")?.count ?? 0) > 2000 }, "no text drawn as outlines")

        // One font part, subset to what is shown, its glyph numbers kept; and an image part.
        let fonts = package.parts.keys.filter { $0.hasSuffix(".ttf") }
        XCTAssertEqual(fonts.count, 1, "one font: \(fonts)")
        if let font = fonts.first, let program = try TrueTypeProgram.load(package.parts[font]!) as? TrueTypeProgram {
            XCTAssertTrue(program.outline(1) != nil && program.glyphCount == 8 && package.parts[font]!.count < testTrueType().count / 4, "subset with its glyph numbers kept")
        } else {
            XCTFail("the font part is a TrueType program")
        }
        XCTAssertTrue(package.parts.keys.contains { $0.hasSuffix(".png") }, "the image as a PNG part")

        // Each page names what it draws as required resources; every relationship's target is a part.
        for (index, page) in package.pages.enumerated() {
            let used = Set(Self.all(page).flatMap { element in ["FontUri", "ImageSource"].compactMap { element.attribute("", $0) } }.map { String($0.drop { $0 == "/" }) })
            let required = Set(try package.targets("Documents/1/Pages/\(index + 1).fpage"))
            XCTAssertTrue(used.isSubset(of: required), "page \(index + 1) requires what it draws: \(used.subtracting(required))")
        }
        XCTAssertTrue(package.relationships.allSatisfy { package.parts[$0] != nil }, "every relationship has its part")

        // Links: the web address as it is, the bookmark as a named element of page 2 listed in the fixed document.
        let links = Self.descendants(package.pages[0], "Path").compactMap { $0.attribute("", "FixedPage.NavigateUri") }
        XCTAssertTrue(links.contains("https://example.com/a?b=1&c=2") && links.contains { $0.hasPrefix("/Documents/1/FixedDocument.fdoc#") }, "both links: \(links)")
        if let inner = links.first(where: { $0.contains("#") }), let hash = inner.firstIndex(of: "#") {
            let target = String(inner[inner.index(after: hash)...])
            let fixedDocument = try package.xml("Documents/1/FixedDocument.fdoc")
            XCTAssertTrue(Self.all(package.pages[1]).contains { $0.attribute("", "Name") == target }
                && Self.descendants(fixedDocument, "LinkTarget").contains { $0.attribute("", "Name") == target },
                "the bookmark is a link target on page 2")
        }

        // The outline of headings, and the metadata.
        let outline = Self.all(try package.xml("Documents/1/Structure/DocStructure.struct")).filter { $0.name.localName == "OutlineEntry" }
        XCTAssertTrue(outline.count == 1 && outline[0].attribute("", "Description") == "AOA", "the outline holds the heading")
        XCTAssertTrue(String(decoding: package.parts["docProps/core.xml"] ?? [], as: UTF8.self).contains("XPS check"), "the title")
    }

    func testXpsPages() throws {
        // A red rectangle, a dashed stroke, a clip, a shading (as an image, between the two shapes), then a blend mode.
        let shading = "<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 100 0] /Function << /FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [0 0 1] /N 1 >> >>"
        var (package, warnings) = try translatedPage(
            "1 0 0 rg 10 10 20 20 re f 0 0 1 RG 2 w [4 2] 0 d 10 50 m 90 50 l S q 50 50 40 40 re W n /Sh sh 1 1 1 rg 55 55 5 5 re f Q 0 1 0 rg 60 10 20 20 re f /G gs 0 0 0 rg 0 0 5 5 re f",
            "/Resources << /Shading << /Sh 5 0 R >> /ExtGState << /G 6 0 R >> >>", [shading, "<< /BM /Multiply >>"])
        var page = package.pages[0]
        let elements = Self.descendants(page, "Path")
        let red = elements.firstIndex { $0.attribute("", "Fill") == "#FFFF0000" }
        let picture = elements.firstIndex { !Self.descendants($0, "ImageBrush").isEmpty }
        let green = elements.firstIndex { $0.attribute("", "Fill") == "#FF00FF00" }
        XCTAssertTrue(red != nil && picture != nil && green != nil && red! < picture! && picture! < green!, "the shading as an image between the shapes it lies between")
        let dashed = elements.filter { $0.attribute("", "Stroke") != nil }
        XCTAssertTrue(dashed.count == 1 && dashed[0].attribute("", "StrokeDashArray") == "2 1" && dashed[0].attribute("", "StrokeThickness") == "2", "dashes in line widths")
        XCTAssertTrue(Self.descendants(page, "Canvas").contains { $0.attribute("", "Clip") != nil }, "the clip as a canvas")
        XCTAssertTrue(warnings.contains { $0.contains("blend mode") } && warnings.allSatisfy { $0.hasPrefix("XPS:") }, "a blend mode is reported: \(warnings)")

        // The same pixels drawn twice (as a shading in each page's header) are one image part, placed twice.
        (package, _) = try translatedPage("q 0 0 50 50 re W n /Sh sh Q 0 0 0 rg 60 60 5 5 re f q 0 0 50 50 re W n /Sh sh Q",
            "/Resources << /Shading << /Sh 5 0 R >> >>", [shading])
        let sources = Self.descendants(package.pages[0], "ImageBrush").compactMap { $0.attribute("", "ImageSource") }
        XCTAssertTrue(sources.count == 2 && sources[0] == sources[1] && package.parts.keys.filter { $0.hasSuffix(".png") }.count == 1,
            "the same pixels are one image part: \(sources)")

        // Clips nested past 64 stop nesting, with a warning; the deepest becomes the box of them all (10 to 15 points here,
        // 8/3 device units a point, y from the top).
        (package, warnings) = try translatedPage(String(repeating: "0 0 100 100 re W n ", count: 100) + "10 10 5 5 re W n 0 0 100 100 re f")
        let clips = Self.descendants(package.pages[0], "Canvas").filter { $0.attribute("", "Clip") != nil }
        XCTAssertTrue(clips.count == 64 && (clips.last?.attribute("", "Clip") ?? "").hasPrefix("F 1 M 26.6667,226.6667 L 40,226.6667")
            && warnings.contains { $0.contains("64 deep") }, "clips nested 64 deep at most, the deepest their box: \(clips.last?.attribute("", "Clip") ?? "")")

        // An image on its unit square, its first row at the top.
        (package, _) = try translatedPage("q 20 0 0 10 30 40 cm /Im Do Q", "/Resources << /XObject << /Im 5 0 R >> >>",
            [stream("\u{FF}\0\0\0\u{FF}\0", "/Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8")])
        XCTAssertEqual(Self.descendants(package.pages[0], "Path").first?.attribute("", "RenderTransform"), "53.3333,0,0,26.6667,80,133.3333", "the image's placement")

        // TJ kerning moves the glyph after it: A at 10 points, O after A's width (667) and 1,000 units at 12 points.
        let fonts = try FontCollection.empty.add("Arimo", try FontFace.load(testTrueType()))
        (package, _) = try translatedPage("BT /F 12 Tf 10 50 Td [(A) -1000 (O)] TJ ET", "/Resources << /Font << /F 5 0 R >> >>",
            ["<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"], fonts: fonts)
        var origins: [Double] = []
        for element in Self.descendants(package.pages[0], "Glyphs") {
            let matrix = (element.attribute("", "RenderTransform") ?? "").split(separator: ",").compactMap { Double($0) }
            var x = matrix[4]
            for entry in (element.attribute("", "Indices") ?? "").split(separator: ";") {
                origins.append(x)
                let parts = entry.split(separator: ",")
                x += parts.count > 1 ? matrix[0] * (Double(parts[1]) ?? 0) : 0
            }
        }
        XCTAssertTrue(origins.count == 2 && abs(origins[0] - 10 * 8 / 3.0) < 0.01 && abs(origins[1] - (10 + 1.667 * 12) * 8 / 3.0) < 0.01, "glyph origins with kerning: \(origins)")

        // Invisible text (an OCR layer) stays findable as transparent glyphs; the stand-in is stretched glyph by glyph.
        (package, _) = try translatedPage("BT /F 12 Tf 3 Tr 10 10 Td (AOA) Tj ET", "/Resources << /Font << /F 5 0 R >> >>",
            ["<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"], fonts: fonts)
        page = package.pages[0]
        let glyphs = Self.descendants(page, "Glyphs")
        XCTAssertTrue(!glyphs.isEmpty && glyphs.allSatisfy { $0.attribute("", "Fill") == "#00000000" }
            && glyphs.compactMap { $0.attribute("", "UnicodeString") }.joined() == "AOA", "invisible text as transparent glyphs")

        // Damaged copies of a written document: each gives a package that reads, or is refused as damaged.
        var source: [UInt8] = []
        try PdfDocumentWriter.write(try PortableDocumentBuilder().heading("AOA", level: 1).paragraph("AOAOA OAOAO").build(), to: &source)
        var generator = SeededRandom(seed: 8)
        var translated = 0
        for _ in 0..<300 {
            var damaged = source
            for _ in 0..<8 { damaged[Int.random(in: 0..<damaged.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator) }
            do {
                let file = try ReaderGuard.run("PDF") { try PdfFile.load(damaged) }
                _ = try XpsPackage(try XpsDocumentWriter.translate(file, DocumentMetadata(), fonts: fonts) { _ in })
                translated += 1
            } catch is RegletError {
            }
        }
        XCTAssertGreaterThan(translated, 30, "damaged copies are translated where they can be read")
    }

    private func translatedPage(_ content: String, _ pageExtra: String = "", _ extra: [String] = [], fonts: FontCollection = .empty) throws -> (XpsPackage, [String]) {
        var warnings: [String] = []
        let data = try XpsDocumentWriter.translate(try PdfFile.load(page(content, pageExtra, extra)), DocumentMetadata(), fonts: fonts) { warnings.append($0) }
        return (try XpsPackage(data), warnings)
    }

    private static func all(_ element: XmlElement) -> [XmlElement] { [element] + element.elements.flatMap(all) }

    private static func descendants(_ element: XmlElement, _ name: String) -> [XmlElement] { all(element).filter { $0.name.localName == name } }

    /// An XPS package read back: its parts, its pages as XML and the targets of its relationships.
    private struct XpsPackage {
        var parts: [String: [UInt8]] = [:]
        var pages: [XmlElement] = []
        var relationships: [String] = []

        init(_ bytes: [UInt8]) throws {
            let zip = try ZipReader(bytes)
            for entry in zip.allEntries { parts[entry.name] = try zip.read(entry) }

            // Every part named by an extension or an override has a content type; every XML part parses.
            let types = try xml("[Content_Types].xml").elements
            for name in parts.keys {
                let ext = name.split(separator: ".").last.map(String.init) ?? ""
                XCTAssertTrue(types.contains { $0.attribute("", "Extension") == ext || $0.attribute("", "PartName") == "/" + name }, "a content type for \(name)")
                if ["xml", "rels", "fdseq", "fdoc", "fpage", "struct"].contains(ext) { _ = try xml(name) }
            }

            for rels in parts.keys where rels.hasSuffix(".rels") {
                relationships += try xml(rels).elements.compactMap { $0.attribute("", "Target") }.map { String($0.drop { $0 == "/" }) }
            }

            let start = try xml("_rels/.rels").elements.first { $0.attribute("", "Type")?.hasSuffix("/fixedrepresentation") == true }?.attribute("", "Target") ?? ""
            for document in try xml(String(start.drop { $0 == "/" })).elements.compactMap({ $0.attribute("", "Source") }) {
                for content in try xml(String(document.drop { $0 == "/" })).elements where content.name.localName == "PageContent" {
                    pages.append(try xml(String((content.attribute("", "Source") ?? "").drop { $0 == "/" })))
                }
            }
        }

        func xml(_ name: String) throws -> XmlElement { try XmlPullParser.parse(parts[name] ?? []) }

        /// The targets of a part's relationships.
        func targets(_ source: String) throws -> [String] {
            let directory = (source as NSString).deletingLastPathComponent
            let rels = "\(directory)/_rels/\((source as NSString).lastPathComponent).rels"
            guard parts[rels] != nil else { return [] }
            return try xml(rels).elements.compactMap { $0.attribute("", "Target") }.map { String($0.drop { $0 == "/" }) }
        }
    }
}
