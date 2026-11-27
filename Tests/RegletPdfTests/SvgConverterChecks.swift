import XCTest
@testable import RegletCore
@testable import RegletPdf

/// The SVG converter (stage A: shapes, paths, transforms, style sheets, opacity).
final class SvgConverterChecks: XCTestCase {
    private func convert(_ svg: String) -> (drawing: SvgDrawing?, warnings: [String], keys: [String]) {
        var keys: [String] = []
        let result = SvgConverter.tryConvert(Array(svg.utf8)) { key in keys.append(key); return "GS\(keys.count)" }
        return (result.drawing, result.warnings, keys)
    }

    func testShapesAndViewport() throws {
        let result = convert("""
            <svg xmlns="http://www.w3.org/2000/svg" width="100" height="50" viewBox="0 0 200 100">
              <rect x="10" y="20" width="30" height="40" fill="#ff0000"/>
              <circle cx="50" cy="50" r="10" fill="none" stroke="blue" stroke-width="2"/>
            </svg>
            """)
        let drawing = try XCTUnwrap(result.drawing)
        XCTAssertEqual(drawing.width, 75, accuracy: 0.001) // 100 px in points
        XCTAssertEqual(drawing.userWidth, 200)
        XCTAssertTrue(drawing.content.contains("10 20 30 40 re"))
        XCTAssertTrue(drawing.content.contains("1 0 0 rg"))
        XCTAssertTrue(drawing.content.contains("0 0 1 RG") && drawing.content.contains("2 w"))
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
    }

    func testPathStyleSheetAndOpacity() throws {
        let result = convert("""
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10" width="10" height="10">
              <style>.a { fill: green } #b { stroke: red }</style>
              <path class="a" d="M0 0 H10 v10 h-10 z" fill-opacity="0.5"/>
              <path id="b" d="M0,0 A5 5 0 0 1 10 0" fill="none" opacity="0.25"/>
            </svg>
            """)
        let drawing = try XCTUnwrap(result.drawing)
        XCTAssertTrue(drawing.content.contains("0 0.502 0 rg") || drawing.content.contains("0 0.5020 0 rg"))
        XCTAssertTrue(drawing.content.contains("10 0 l") && drawing.content.contains("10 10 l") && drawing.content.contains("h\n"))
        XCTAssertTrue(drawing.content.contains(" c\n"), "the arc becomes curves")
        XCTAssertEqual(result.keys, ["pair:0.5:1", "pair:1:0.25"])
    }

    func testReportsUnsupportedParts() {
        let result = convert("""
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10" width="10" height="10">
              <text>Hi</text><rect width="5" height="5" fill="url(#g)"/>
            </svg>
            """)
        XCTAssertNotNil(result.drawing)
        XCTAssertTrue(result.warnings.contains { $0.contains("unsupported positioning") }, "text needs the font callback")
        XCTAssertTrue(result.warnings.contains { $0.contains("paint server") })
    }

    private func gradient(_ svg: String) -> (content: String, gradients: [SvgGradient], warnings: [String]) {
        var registered: [SvgGradient] = []
        let result = SvgConverter.tryConvert(Array(svg.utf8), alphaState: { "GS\($0.count)" }, registerGradient: { registered.append($0); return "Sh\(registered.count)" })
        return (result.drawing?.content ?? "", registered, result.warnings)
    }

    func testLinearGradientFill() {
        let result = gradient("""
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
              <defs><linearGradient id="g"><stop offset="0" stop-color="red"/><stop offset="1" stop-color="blue" stop-opacity="1"/></linearGradient></defs>
              <rect x="10" y="20" width="50" height="40" fill="url(#g)"/>
            </svg>
            """)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        XCTAssertEqual(result.gradients.count, 1)
        XCTAssertEqual(result.gradients[0].coordinates, [0, 0, 1, 0])
        XCTAssertEqual(result.gradients[0].stops.count, 2)
        XCTAssertTrue(result.content.contains("10 20 50 40 re\nW n"))
        XCTAssertTrue(result.content.contains("50 0 0 40 10 20 cm\n/Sh1 sh"), result.content)
    }

    func testRadialGradientViaHrefAndUnsupported() {
        let result = gradient("""
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
              <linearGradient id="base"><stop offset="0%" stop-color="#fff"/><stop offset="100%" style="stop-color:#000"/></linearGradient>
              <radialGradient id="r" href="#base" cx="0.5" cy="0.5" r="0.4"/>
              <circle cx="50" cy="50" r="30" fill="url(#r)"/>
              <rect width="5" height="5" fill="url(#base)" stroke="red" />
              <path d="M0 0 L10 10" fill="url(#missing)"/>
            </svg>
            """)
        XCTAssertEqual(result.gradients.filter(\.radial).count, 1)
        XCTAssertEqual(result.gradients.first(where: \.radial)?.coordinates, [0.5, 0.5, 0, 0.5, 0.5, 0.4])
        XCTAssertEqual(result.gradients.first(where: \.radial)?.stops.last?.color, Color.black)
        XCTAssertTrue(result.warnings.contains { $0.contains("missing") })
    }

    func testClipPath() throws {
        let result = convert("""
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
              <clipPath id="c"><circle cx="50" cy="50" r="20"/></clipPath>
              <clipPath id="b" clipPathUnits="objectBoundingBox"><rect width="0.5" height="1"/></clipPath>
              <rect transform="translate(5 5)" width="100" height="100" clip-path="url(#c)" fill="red"/>
              <rect x="10" y="10" width="40" height="40" clip-path="url(#b)"/>
              <rect width="1" height="1" clip-path="url(#nope)"/>
            </svg>
            """)
        let content = try XCTUnwrap(result.drawing).content
        // The transform is applied before the clip; the clipped element then needs none of its own.
        XCTAssertTrue(content.contains("q\n1 0 0 1 5 5 cm\nq\n"), content)
        XCTAssertTrue(content.contains("W n\n"))
        XCTAssertTrue(content.contains("40 0 0 40 10 10 cm\nq\n0 0 0.5 1 re") || content.contains("40 0 0 40 10 10 cm\n0 0 0.5 1 re"), content)
        XCTAssertEqual(content.components(separatedBy: "q\n").count, content.components(separatedBy: "Q\n").count, "balanced")
        XCTAssertTrue(result.warnings.contains { $0.contains("nope") })
    }

    func testGroupOpacityBecomesForm() throws {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10" width="10" height="10">
              <g opacity="0.5"><rect width="6" height="6" fill="red"/><rect x="3" y="3" width="6" height="6" fill="blue"/></g>
            </svg>
            """
        var forms: [(String, Double, Double, Double, Double)] = []
        var keys: [String] = []
        let result = SvgConverter.tryConvert(Array(svg.utf8), alphaState: { keys.append($0); return "GS" }, registerForm: { content, a, b, c, d in
            forms.append((content, a, b, c, d)); return "Fm1"
        })
        // The children are drawn opaque inside the form; the form carries the opacity once.
        let form = try XCTUnwrap(forms.first)
        XCTAssertEqual(forms.count, 1)
        XCTAssertEqual([form.1, form.2, form.3, form.4], [0, 0, 10, 10])
        XCTAssertTrue(form.0.contains("1 0 0 rg") && form.0.contains("0 0 1 rg"))
        XCTAssertFalse(form.0.contains(" gs"), "no per-shape alpha inside the group")
        XCTAssertEqual(keys, ["both:0.5"])
        XCTAssertTrue(try XCTUnwrap(result.drawing).content.contains("/GS gs\n/Fm1 Do"))
    }

    func testMaskBecomesSoftMask() throws {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10" width="10" height="10">
              <mask id="m"><rect width="10" height="10" fill="white"/><circle cx="5" cy="5" r="3" fill="black"/></mask>
              <mask id="bad"><rect width="10" height="10" fill="white" fill-opacity="0.5"/></mask>
              <rect width="10" height="10" fill="red" mask="url(#m)"/>
              <rect width="4" height="4" fill="blue" mask="url(#bad)"/>
              <rect width="2" height="2" mask="url(#none)"/>
            </svg>
            """
        var masks: [String] = []
        let result = SvgConverter.tryConvert(Array(svg.utf8), alphaState: { "GS\($0)" }, registerMask: { content, _, _, _, _ in
            masks.append(content); return "Mk\(masks.count)"
        })
        let content = try XCTUnwrap(result.drawing).content
        XCTAssertEqual(masks.count, 1)
        XCTAssertTrue(masks[0].contains("1 1 1 rg") && masks[0].contains("0 0 0 rg"))
        XCTAssertTrue(content.contains("q\n/Mk1 gs\n"))
        XCTAssertEqual(content.components(separatedBy: "q\n").count, content.components(separatedBy: "Q\n").count, "balanced")
        XCTAssertTrue(result.warnings.contains { $0.contains("needs unsupported content") })
        XCTAssertTrue(result.warnings.contains { $0.contains("'url(#none)'") })
    }

    func testTextWithTspansAndAnchor() throws {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50" width="100" height="50">
              <text x="50" y="20" text-anchor="middle" font-family="Helvetica, sans" font-size="12pt" font-weight="700" fill="red">Hello <tspan font-style="italic">big</tspan>
                world</text>
              <text x="1" y="2" dx="3">complex</text>
            </svg>
            """
        var calls: [(String, String?, Bool, Bool, Double)] = []
        let result = SvgConverter.tryConvert(Array(svg.utf8), alphaState: { $0 }, renderText: { text, family, bold, italic, size, _ in
            calls.append((text, family, bold, italic, size))
            return ("(\(text)) Tj\n", Double(text.count) * 10)
        })
        let content = try XCTUnwrap(result.drawing).content
        XCTAssertEqual(calls.map(\.0), ["Hello", " big", " world"])
        XCTAssertEqual(calls[0].1, "Helvetica")
        XCTAssertTrue(calls[0].2 && !calls[0].3 && calls[1].3)
        XCTAssertEqual(calls[0].4, 16, accuracy: 0.001) // 12pt in px
        // 5 + 4 + 6 characters at 10 each: the anchor shifts the start by half of 150.
        XCTAssertTrue(content.contains("1 0 0 -1 -25 20 cm\n(Hello) Tj"), content)
        XCTAssertTrue(content.contains("1 0 0 -1 25 20 cm\n( big) Tj"), content)
        XCTAssertTrue(result.warnings.contains { $0.contains("complex texts") })
    }

    func testTextInPdf() throws {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50" width="100" height="50"><text x="5" y="30">Hi</text></svg>
            """
        let image = try ImageBlock(Array(svg.utf8), mediaType: .svg, width: try Length(points: 100), height: try Length(points: 50))
        let document = try PortableDocument(DocumentMetadata(), sections: [Section(blocks: [image])])
        var output: [UInt8] = []
        let result = try PdfDocumentWriter.write(document, to: &output, options: .default)
        XCTAssertFalse(result.warnings.contains { $0.message.contains("text is not drawn") || $0.message.contains("unsupported positioning") }, "\(result.warnings)")
        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("/Font"), "the page uses a font resource")
    }

    func testEmbeddedImage() throws {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 100 100" width="100" height="100">
              <image x="10" y="20" width="30" xlink:href="data:image/png;base64,AAAA"/>
              <image href="data:image/gif;base64,AAAA"/>
              <image href="http://example.com/a.png"/>
              <image href="data:image/png;base64,@@@"/>
            </svg>
            """
        var received: [(ImageMediaType, Int)] = []
        let result = SvgConverter.tryConvert(Array(svg.utf8), alphaState: { $0 }, registerImage: { data, type in
            received.append((type, data.count)); return ("Im1", 60, 30) // 80 x 40 px
        })
        let content = try XCTUnwrap(result.drawing).content
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received[0].1, 3)
        // Width 30 px with the intrinsic ratio 2:1 gives a height of 15 px.
        XCTAssertTrue(content.contains("10 20 30 15 re W n\n30 0 0 -15 10 35 cm\n/Im1 Do\nQ"), content)
        XCTAssertEqual(result.warnings.filter { $0.contains("not drawn") }.count, 3, "\(result.warnings)")
    }

    func testMarkersOnPathAndLine() throws {
        let result = convert("""
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
              <marker id="m" markerWidth="4" markerHeight="4" refX="2" refY="2" orient="auto"><rect width="4" height="4" fill="red"/></marker>
              <marker id="bad" markerWidth="4" markerHeight="4"><rect width="4" height="4" fill-opacity="0.5"/></marker>
              <path d="M10 10 L50 10 L50 50" fill="none" stroke="black" stroke-width="2" marker-start="url(#m)" marker-mid="url(#m)" marker-end="url(#m)"/>
              <line x1="0" y1="90" x2="30" y2="90" stroke="black" marker-end="url(#bad)"/>
              <line x1="0" y1="95" x2="30" y2="95" stroke="black" marker-end="url(#gone)"/>
            </svg>
            """)
        let content = try XCTUnwrap(result.drawing).content
        // Three vertices; the scale is the stroke width and the first marker points along +x.
        XCTAssertEqual(content.components(separatedBy: "0 0 4 4 re W n").count - 1, 3, content)
        XCTAssertTrue(content.contains("2 0 0 2 10 10 cm\n1 0 0 1 -2 -2 cm"), content)
        XCTAssertTrue(content.contains("1 -1 -1 -1") || content.contains("1.4142 -1.4142 1.4142 1.4142 50 10 cm"), content)
        XCTAssertEqual(content.components(separatedBy: "q\n").count, content.components(separatedBy: "Q\n").count, "balanced")
        XCTAssertTrue(result.warnings.contains { $0.contains("needs unsupported content") })
        XCTAssertTrue(result.warnings.contains { $0.contains("'url(#gone)' is not found") })
    }

    func testPatternFill() throws {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
              <pattern id="p" x="0" y="0" width="10" height="10" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">
                <rect width="5" height="5" fill="green"/></pattern>
              <pattern id="o" width="0.5" height="0.5"><circle cx="5" cy="5" r="3" fill="red" fill-opacity="0.5"/></pattern>
              <rect x="10" y="10" width="50" height="40" fill="url(#p)"/>
              <rect x="0" y="0" width="20" height="20" fill="url(#o)"/>
            </svg>
            """
        var patterns: [SvgPattern] = []
        let result = SvgConverter.tryConvert(Array(svg.utf8), alphaState: { $0 }, registerPattern: { patterns.append($0); return "P\(patterns.count)" })
        let drawing = try XCTUnwrap(result.drawing)
        XCTAssertTrue(drawing.usesPatterns)
        XCTAssertEqual(patterns.count, 1, "the pattern with opacity inside is not drawn")
        XCTAssertEqual([patterns[0].x, patterns[0].y, patterns[0].width, patterns[0].height], [0, 0, 10, 10])
        XCTAssertEqual(patterns[0].matrix[0], 0.7071, accuracy: 0.001)
        XCTAssertTrue(patterns[0].content.contains("0 0.502 0 rg"))
        XCTAssertTrue(drawing.content.contains("/Pattern cs\n/P1 scn\n10 10 50 40 re\nf\n"), drawing.content)
        XCTAssertTrue(result.warnings.contains { $0.contains("pattern content requiring unsupported") })
    }

    func testPatternInPdfIsAFormWithPatternResource() throws {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
              <pattern id="p" width="10" height="10" patternUnits="userSpaceOnUse"><rect width="5" height="5" fill="green"/></pattern>
              <rect width="100" height="100" fill="url(#p)"/></svg>
            """
        let image = try ImageBlock(Array(svg.utf8), mediaType: .svg, width: try Length(points: 80), height: try Length(points: 80))
        var output: [UInt8] = []
        let result = try PdfDocumentWriter.write(PortableDocument(DocumentMetadata(), sections: [Section(blocks: [image])]), to: &output, options: .default)
        let text = String(decoding: output, as: UTF8.self)
        XCTAssertTrue(text.contains("/PatternType 1") && text.contains("/Pattern <<") && text.contains("/Subtype /Form"), text)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
    }

    func testStrokeGradientUsesAlphaMask() throws {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
              <linearGradient id="g"><stop offset="0" stop-color="red"/><stop offset="1" stop-color="blue"/></linearGradient>
              <rect transform="translate(5 5)" x="10" y="10" width="50" height="40" fill="none" stroke="url(#g)" stroke-width="6"/>
            </svg>
            """
        var masks: [String] = []
        var gradients = 0
        let result = SvgConverter.tryConvert(Array(svg.utf8), alphaState: { $0 }, registerGradient: { _ in gradients += 1; return "Sh1" },
                                             registerAlphaMask: { content, _, _, _, _ in masks.append(content); return "Am\(masks.count)" })
        let content = try XCTUnwrap(result.drawing).content
        XCTAssertEqual(masks.count, 1)
        // The silhouette is a solid black stroke, drawn once with the element's transform (not twice).
        XCTAssertEqual(masks[0].components(separatedBy: "1 0 0 1 5 5 cm").count - 1, 1, masks[0])
        XCTAssertTrue(masks[0].contains("0 0 0 RG") && masks[0].contains("6 w") && masks[0].hasSuffix("S\nQ\n"), masks[0])
        XCTAssertEqual(gradients, 1)
        XCTAssertTrue(content.contains("q\n/Am1 gs\n"), content)
        XCTAssertTrue(content.contains("/Sh1 sh"))
        XCTAssertEqual(content.components(separatedBy: "q\n").count, content.components(separatedBy: "Q\n").count, "balanced")
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
    }

    func testRepeatingGradients() throws {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
              <linearGradient id="l" x1="0" y1="0" x2="20" y2="0" gradientUnits="userSpaceOnUse" spreadMethod="reflect">
                <stop offset="0" stop-color="red"/><stop offset="1" stop-color="blue"/></linearGradient>
              <radialGradient id="r" cx="0.5" cy="0.5" r="0.25" spreadMethod="repeat">
                <stop offset="0" stop-color="white"/><stop offset="1" stop-color="black"/></radialGradient>
              <radialGradient id="t" r="0.25" spreadMethod="repeat" gradientTransform="scale(2)">
                <stop offset="0" stop-color="white"/><stop offset="1" stop-color="black"/></radialGradient>
              <g transform="translate(10 0)"><rect width="100" height="50" fill="url(#l)"/></g>
              <rect y="50" width="100" height="50" fill="url(#r)"/>
              <rect y="50" width="10" height="10" fill="url(#t)"/>
            </svg>
            """
        var gradients: [SvgGradient] = []
        var patterns: [SvgPattern] = []
        let result = SvgConverter.tryConvert(Array(svg.utf8), alphaState: { $0 },
            registerGradient: { gradients.append($0); return "Sh\(gradients.count)" },
            registerPattern: { patterns.append($0); return "P\(patterns.count)" })
        let drawing = try XCTUnwrap(result.drawing)
        // Linear reflect: two shadings (forward and backward) in a 40 x 20 cell, placed under the group's translate.
        XCTAssertEqual(patterns.count, 1)
        XCTAssertEqual([patterns[0].width, patterns[0].height], [40, 20])
        XCTAssertEqual(patterns[0].matrix, [1, 0, 0, 1, 10, 0])
        XCTAssertEqual(gradients.filter { !$0.radial }.map(\.extend), [false, false])
        // Radial repeat: one sampled shading reaching the farthest corner (distance sqrt(0.5) / 0.25 periods).
        let radial = try XCTUnwrap(gradients.first(where: \.radial))
        XCTAssertEqual(radial.samples?.count, 512)
        XCTAssertEqual(radial.samples?.first, Color.white)
        XCTAssertTrue(drawing.usesPatterns)
        XCTAssertTrue(result.warnings.contains { $0.contains("repeating gradient with a transform") })
    }

    func testPatternMatrixIncludesEnclosingTransforms() throws {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10" width="20" height="20">
              <pattern id="p" width="2" height="2" patternUnits="userSpaceOnUse"><rect width="1" height="1"/></pattern>
              <g transform="translate(1 0)"><rect transform="scale(2)" width="4" height="4" fill="url(#p)"/></g>
            </svg>
            """
        var patterns: [SvgPattern] = []
        _ = SvgConverter.tryConvert(Array(svg.utf8), alphaState: { $0 }, registerPattern: { patterns.append($0); return "P1" })
        // The form lives in user units (the placement scale is applied outside it): translate(1 0) x scale(2).
        let matrix = try XCTUnwrap(patterns.first).matrix
        XCTAssertEqual(matrix, [2, 0, 0, 2, 1, 0])
    }

    private func svgImage(wrap: ImageWrap = .none) throws -> ImageBlock {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10" width="40" height="40">
              <rect width="10" height="10" fill="#0000ff" fill-opacity="0.5"/></svg>
            """
        return try ImageBlock(Array(svg.utf8), mediaType: .svg, width: try Length(points: 40), height: try Length(points: 40), wrap: wrap)
    }

    func testFloatingAndTableCellSvgAreDrawn() throws {
        let table = try TableBlock(rows: [TableRow(cells: [TableCell(block: svgImage()), TableCell("text")])])
        let document = try PortableDocument(DocumentMetadata(), sections: [
            Section(blocks: [svgImage(wrap: .square), Paragraph(TextRun(text: "Fließtext neben dem Bild")), table]),
        ])
        var output: [UInt8] = []
        let result = try PdfDocumentWriter.write(document, to: &output, options: .default)
        XCTAssertFalse(result.warnings.contains { $0.message.contains("not rendered") }, "\(result.warnings)")
        // Three drawings of the same SVG (floating, cell) share the alpha state: one ExtGState with ca 0.5.
        let text = String(decoding: output, as: UTF8.self)
        XCTAssertTrue(text.contains("/ca 0.5 /CA 1"))
        XCTAssertEqual(try PdfDocumentReader.readPageTexts(output).count, 1)
    }

    func testRejectsInvalidInput() {
        XCTAssertNil(convert("<svg").drawing)
        XCTAssertNil(convert("<html/>").drawing)
        XCTAssertNil(convert("<svg xmlns=\"http://www.w3.org/2000/svg\"/>").drawing)
    }

    func testPdfContainsVectorOperators() throws {
        let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10" width="40" height="40">
              <rect width="10" height="10" fill="#00ff00" fill-opacity="0.5"/></svg>
            """
        let image = try ImageBlock(Array(svg.utf8), mediaType: .svg, width: try Length(points: 50), height: try Length(points: 50))
        let document = try PortableDocumentBuilder().paragraph("Vor").build()
        let withImage = try PortableDocument(document.metadata, sections: [Section(blocks: [image])])
        let options = PdfWriteOptions.default
        var output: [UInt8] = []
        let result = try PdfDocumentWriter.write(withImage, to: &output, options: options)
        let text = String(decoding: output, as: UTF8.self)
        XCTAssertTrue(text.contains("/ca 0.5 /CA 1"), "the fill opacity becomes an ExtGState")
        XCTAssertTrue(text.contains("/ExtGState"))
        XCTAssertFalse(result.warnings.contains { $0.message.contains("SVG images are not rendered") })
    }
}
