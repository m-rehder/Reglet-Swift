import XCTest
@testable import RegletCore
@testable import RegletDocx
import RegletOdt
@testable import RegletPdf
import RegletXml

/// Shapes and text boxes (ADR-0022; port of the .NET `DrawingShapeChecks`): the model rules, the
/// DOCX and ODT writers and readers and the PDF renderer, also in a header.
final class DrawingShapeChecks: XCTestCase {
    private func pt(_ value: Double) throws -> Length { try Length(points: value) }

    private func box(_ text: String) throws -> DrawingShape {
        try DrawingShape(
            .textBox, width: pt(200), height: pt(60),
            content: [Paragraph(inlines: [TextRun(text: text)])],
            fill: try Color(hex: "#EEEEEE"), outline: .black, wrap: .inFront,
            offsetX: pt(10), offsetY: pt(20), altText: "Letterhead")
    }

    private func blocks() throws -> [Block] {
        [
            try DrawingShape(.rectangle, width: pt(100), height: pt(50), fill: try Color(hex: "#FF0000"), rotation: 15),
            try DrawingShape(.line, width: pt(100), height: pt(0), outline: .black, outlineWidth: pt(2), dash: .dash),
            try DrawingShape(.ellipse, width: pt(40), height: pt(40), outline: .black),
            try DrawingShape(.freeform, width: pt(50), height: pt(50), path: [
                ShapePathStep(.moveTo, x: pt(0), y: pt(0)),
                ShapePathStep(.lineTo, x: pt(50), y: pt(0)),
                ShapePathStep(.cubicTo, x: pt(50), y: pt(50), x1: pt(60), y1: pt(10), x2: pt(60), y2: pt(40)),
                ShapePathStep(.close, x: pt(0), y: pt(0)),
            ], fill: try Color(hex: "#00FF00")),
            Paragraph(inlines: [TextRun(text: "Body text")]),
        ]
    }

    private func document() throws -> PortableDocument {
        try PortableDocument(DocumentMetadata(), Section(blocks: try blocks(), header: HeaderFooter(try box("In the header"))))
    }

    private func part(_ package: [UInt8], _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipReader(package).read(name)), as: UTF8.self)
    }

    func testRejectsInvalidShapes() throws {
        XCTAssertThrowsError(try DrawingShape(.rectangle, width: pt(0), height: pt(10)))
        XCTAssertThrowsError(try DrawingShape(.line, width: pt(0), height: pt(0)))
        XCTAssertThrowsError(try DrawingShape(.rectangle, width: pt(-1), height: pt(10)))
        XCTAssertThrowsError(try DrawingShape(.textBox, width: pt(10), height: pt(10)))
        XCTAssertThrowsError(try DrawingShape(.rectangle, width: pt(10), height: pt(10), content: [PageBreak()]))
        XCTAssertThrowsError(try DrawingShape(.textBox, width: pt(10), height: pt(10), content: [PageBreak()]))
        XCTAssertThrowsError(try DrawingShape(
            .freeform, width: pt(10), height: pt(10), path: [ShapePathStep(.lineTo, x: pt(1), y: pt(1))]))
        XCTAssertThrowsError(try DrawingShape(.rectangle, width: pt(10), height: pt(10), outlineWidth: pt(0)))
    }

    func testWritesAndReadsDocx() throws {
        var output: [UInt8] = []
        _ = try DocxDocumentWriter.write(try document(), to: &output)
        let body = try part(output, "word/document.xml")
        XCTAssertTrue(body.contains("prst=\"rect\"") && body.contains("prst=\"line\"") && body.contains("prst=\"ellipse\""))
        XCTAssertTrue(body.contains("rot=\"900000\""))
        XCTAssertTrue(body.contains("<a:srgbClr val=\"FF0000\""))
        XCTAssertTrue(body.contains("prstDash val=\"dash\"") && body.contains("w=\"25400\""))
        XCTAssertTrue(body.contains("<a:custGeom") && body.contains("<a:cubicBezTo") && body.contains("<a:close"))
        let header = try part(output, "word/header1.xml")
        XCTAssertTrue(header.contains("txBox=\"1\"") && header.contains("<w:txbxContent>") && header.contains("In the header"))
        XCTAssertTrue(header.contains("<wp:posOffset>127000</wp:posOffset>") && header.contains("descr=\"Letterhead\""))

        let read = try DocxDocumentReader.read(output)
        XCTAssertFalse(read.warnings.contains { $0.message.lowercased().contains("shape") }, "\(read.warnings)")
        let shapes = read.document.sections[0].blocks.compactMap { $0 as? DrawingShape }
        XCTAssertEqual(shapes.map(\.kind), [.rectangle, .line, .ellipse, .freeform])
        XCTAssertEqual(shapes[0].fill, try Color(hex: "#FF0000"))
        XCTAssertNil(shapes[0].outline)
        XCTAssertEqual(shapes[0].rotation, 15, accuracy: 1e-9)
        XCTAssertEqual(shapes[1].dash, .dash)
        XCTAssertEqual(shapes[1].outlineWidth.points, 2)
        XCTAssertEqual(shapes[1].height.points, 0)
        let path = try XCTUnwrap(shapes[3].path)
        XCTAssertEqual(path.count, 4)
        XCTAssertEqual(path[2].command, .cubicTo)
        XCTAssertEqual(path[2].x1.points, 60, accuracy: 1e-6)
        XCTAssertEqual(path[3].command, .close)
        XCTAssertTrue(read.document.sections[0].blocks.contains { $0 is Paragraph })

        let box = try XCTUnwrap(read.document.sections[0].header?.blocks.first as? DrawingShape)
        XCTAssertEqual(box.kind, .textBox)
        XCTAssertEqual(box.wrap, .inFront)
        XCTAssertEqual(box.offsetX?.points, 10)
        XCTAssertEqual(box.offsetY?.points, 20)
        XCTAssertEqual(box.altText, "Letterhead")
        XCTAssertEqual(box.fill, try Color(hex: "#EEEEEE"))
        XCTAssertEqual(box.outline, .black)
        let text = try XCTUnwrap((box.content?.first as? Paragraph)?.inlines.compactMap { ($0 as? TextRun)?.text }.joined())
        XCTAssertEqual(text, "In the header")

        // Word's own wrapping, and an unknown geometry.
        var xml = try part(output, "word/document.xml")
        xml = xml.replacingOccurrences(
            of: "<w:drawing>",
            with: "<mc:AlternateContent xmlns:mc=\"http://schemas.openxmlformats.org/markup-compatibility/2006\"><mc:Choice Requires=\"wps\"><w:drawing>")
            .replacingOccurrences(of: "</w:drawing>", with: "</w:drawing></mc:Choice><mc:Fallback /></mc:AlternateContent>")
            .replacingOccurrences(of: "prst=\"ellipse\"", with: "prst=\"star5\"")
        let rewritten = try rewrite(output, "word/document.xml", Array(xml.utf8))
        let foreign = try DocxDocumentReader.read(rewritten)
        XCTAssertEqual(foreign.document.sections[0].blocks.compactMap { $0 as? DrawingShape }.count, 3)
        XCTAssertTrue(foreign.warnings.contains { $0.message.contains("star5") })

        // Theme colors (with a luminance change) and the colors of a shape style.
        var themedXml = try part(output, "word/document.xml")
        for (old, new) in [
            ("<a:solidFill><a:srgbClr val=\"FF0000\" /></a:solidFill>",
             "<a:solidFill><a:schemeClr val=\"accent2\"><a:lumMod val=\"50000\" /></a:schemeClr></a:solidFill>"),
            ("<a:solidFill><a:srgbClr val=\"00FF00\" /></a:solidFill>", ""),
            ("<wps:bodyPr />",
             "<wps:style><a:lnRef idx=\"0\"><a:schemeClr val=\"accent1\" /></a:lnRef><a:fillRef idx=\"1\"><a:schemeClr val=\"accent1\"><a:shade val=\"50000\" /></a:schemeClr></a:fillRef></wps:style><wps:bodyPr />"),
        ] {
            XCTAssertTrue(themedXml.contains(old), "Swift output has \(old)")
            themedXml = themedXml.replacingOccurrences(of: old, with: new)
        }
        let themedRead = try DocxDocumentReader.read(try rewrite(output, "word/document.xml", Array(themedXml.utf8)))
        let themedShapes = themedRead.document.sections[0].blocks.compactMap { $0 as? DrawingShape }
        let darker = try XCTUnwrap(themedShapes[0].fill)
        XCTAssertEqual(Double(darker.red), 0x84, accuracy: 1)
        XCTAssertEqual(Double(darker.green), 0x3C, accuracy: 1)
        XCTAssertEqual(Double(darker.blue), 0x0C, accuracy: 1)
        XCTAssertEqual(themedShapes[3].fill, try Color(hex: "#223962"))
        XCTAssertFalse(themedRead.warnings.contains { $0.message.lowercased().contains("color") }, "\(themedRead.warnings)")

        // A second round trip is stable.
        var again: [UInt8] = []
        _ = try DocxDocumentWriter.write(read.document, to: &again)
        XCTAssertEqual(try DocxDocumentReader.read(again).document.sections[0].blocks.compactMap { $0 as? DrawingShape }.count, 4)
    }

    /// Replaces one part of a package: stored entries of a new ZIP built from the other parts.
    private func rewrite(_ package: [UInt8], _ name: String, _ replacement: [UInt8]) throws -> [UInt8] {
        let source = try ZipReader(package)
        let target = ZipWriter()
        for entry in source.allEntries {
            let data = entry.name == name ? replacement : try XCTUnwrap(try source.read(entry.name))
            _ = try target.add(entry.name, data)
        }
        return target.finalize()
    }

    func testWritesAndReadsOdt() throws {
        let anchored = try DrawingShape(
            .rectangle, width: pt(150), height: pt(40), fill: try Color(hex: "#FF0000"), rotation: 30,
            wrap: .inFront, offsetX: pt(100), offsetY: pt(60))
        let doc = try PortableDocument(DocumentMetadata(), Section(
            blocks: try blocks() + [anchored], header: HeaderFooter(try box("In the header"))))
        var output: [UInt8] = []
        let result = try OdtDocumentWriter.write(doc, to: &output)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let content = try part(output, "content.xml")
        XCTAssertTrue(content.contains("<draw:rect ") && content.contains("<draw:line ")
            && content.contains("<draw:ellipse ") && content.contains("<draw:path "))
        XCTAssertTrue(content.contains("draw:transform=\"rotate (-0.2618)"))
        XCTAssertTrue(content.contains("svg:d=\"M 0 0 L 500 0 C 600 100 600 400 500 500 Z\""))
        XCTAssertTrue(content.contains("draw:fill-color=\"#FF0000\"") && content.contains("draw:stroke=\"dash\"")
            && content.contains("svg:stroke-width=\"0.071cm\""))
        let styles = try part(output, "styles.xml")
        XCTAssertTrue(styles.contains("<draw:stroke-dash ") && styles.contains("<draw:frame ")
            && styles.contains("<draw:text-box>") && styles.contains("header</text:p>"))
        XCTAssertTrue(styles.contains("svg:x=\"0.353cm\"") && styles.contains("text:anchor-type=\"paragraph\""))

        let read = try OdtDocumentReader.read(output)
        XCTAssertFalse(read.warnings.contains {
            $0.message.lowercased().contains("drawing object") || $0.message.lowercased().contains("shape")
        }, "\(read.warnings)")
        let shapes = read.document.sections[0].blocks.compactMap { $0 as? DrawingShape }
        XCTAssertEqual(shapes.map(\.kind), [.rectangle, .line, .ellipse, .freeform, .rectangle])
        XCTAssertEqual(shapes[0].fill, try Color(hex: "#FF0000"))
        XCTAssertNil(shapes[0].outline)
        XCTAssertEqual(shapes[0].rotation, 15, accuracy: 0.01)
        XCTAssertEqual(shapes[1].dash, .dash)
        XCTAssertEqual(shapes[1].outlineWidth.points, 2, accuracy: 0.05)
        XCTAssertEqual(shapes[1].height.points, 0)
        let path = try XCTUnwrap(shapes[3].path)
        XCTAssertEqual(path.count, 4)
        XCTAssertEqual(path[2].command, .cubicTo)
        XCTAssertEqual(path[2].x1.points, 60, accuracy: 0.05)
        XCTAssertEqual(shapes[4].rotation, 30, accuracy: 0.01)
        XCTAssertEqual(shapes[4].wrap, .inFront)
        XCTAssertEqual(try XCTUnwrap(shapes[4].offsetX).points, 100, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(shapes[4].offsetY).points, 60, accuracy: 0.1)

        let box = try XCTUnwrap(read.document.sections[0].header?.blocks.first as? DrawingShape)
        XCTAssertEqual(box.kind, .textBox)
        XCTAssertEqual(box.wrap, .inFront)
        XCTAssertEqual(try XCTUnwrap(box.offsetX).points, 10, accuracy: 0.05)
        XCTAssertEqual(box.altText, "Letterhead")
        XCTAssertEqual(box.fill, try Color(hex: "#EEEEEE"))
        XCTAssertEqual(box.outline, .black)
        let text = (box.content?.first as? Paragraph)?.inlines.compactMap { ($0 as? TextRun)?.text }.joined()
        XCTAssertEqual(text?.replacingOccurrences(of: "\u{00A0}", with: " "), "In the header")
    }

    func testRendersPdf() throws {
        var list = try blocks()
        list.insert(try DrawingShape(
            .textBox, width: pt(220), height: pt(60),
            content: [Paragraph(inlines: [TextRun(text: "Inline box text")]),
                      Heading(.level1, inlines: [TextRun(text: "Not an outline entry")])],
            outline: .black), at: 4)
        list.append(Heading(.level1, inlines: [TextRun(text: "Real heading")]))
        let doc = try PortableDocument(DocumentMetadata(), Section(blocks: list, header: HeaderFooter(try box("In the header"))))
        var output: [UInt8] = []
        let result = try PdfDocumentWriter.write(doc, to: &output)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let text = try PdfDocumentReader.readPageTexts(output).joined(separator: "\n")
        XCTAssertTrue(text.contains("In the header"), text)
        XCTAssertTrue(text.contains("Inline box text") && text.contains("Body text"), text)
    }

    /// PDF/A-2b with shapes and a text box in the header, validated with veraPDF when it and a
    /// system font are available.
    func testShapesKeepPdfAConformance() throws {
        let environment = ProcessInfo.processInfo.environment
        let verapdf = environment["REGLET_VERAPDF"] ?? environment["PATH"]?
            .split(separator: ":").map { "\($0)/verapdf" }
            .first(where: FileManager.default.isExecutableFile(atPath:))
        let fontPath = "/System/Library/Fonts/Supplemental/Arial.ttf"
        guard let verapdf, FileManager.default.isExecutableFile(atPath: verapdf),
              let font = FileManager.default.contents(atPath: fontPath)
        else { throw XCTSkip("veraPDF or the system font is not available.") }

        var output: [UInt8] = []
        let result = try PdfDocumentWriter.write(
            try document(), to: &output,
            options: PdfWriteOptions(fonts: ["": [UInt8](font)], pdfA: .pdfA2b))
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("reglet-shapes-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: path) }
        try Data(output).write(to: path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: verapdf)
        process.arguments = ["--flavour", "2b", "--format", "text", path.path]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "veraPDF reports deviations.")
    }
}
