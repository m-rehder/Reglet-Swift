import Foundation
import XCTest
@testable import RegletCore
@testable import RegletFonts
@testable import RegletPdf

/// Paged HTML with the layout of the PDF writer, for documents and for PdfCanvas (ADR-0039; port of
/// the .NET `HtmlPagedChecks`).
final class HtmlPagedChecks: XCTestCase {
    private func options() throws -> PdfWriteOptions {
        var options = PdfWriteOptions()
        options.fontCollection = try FontCollection.empty.add("Hallo Sans", FontFace.load(PdfHalloFont.build()))
        return options
    }

    private func sample() throws -> PortableDocument {
        var rows = [try TableRow(cells: [TableCell("Item"), TableCell("Price")], isHeader: true)]
        for index in 1...110 { rows.append(try TableRow(cells: [TableCell("Position \(index)"), TableCell("\(index * 3),50 EUR")])) }
        let footer = HeaderFooter(Paragraph(inlines: [TextRun(text: "Page "), PageNumberField(), TextRun(text: " of "), PageCountField()]))
        let header = HeaderFooter(Paragraph(inlines: [try TextRun(text: "Hallo", fontFamily: "Hallo Sans")]))
        let logo = try ImageBlock(
            TestPng.rgb(40, 20), mediaType: .png, width: try Length(points: 80), height: try Length(points: 40), wrap: .inFront,
            offsetY: try Length(millimeters: 15), horizontalRelativeTo: .page, verticalRelativeTo: .page, horizontalAlignment: .right)
        return try PortableDocument(DocumentMetadata(title: "Offer"), sections: [
            try Section(
                blocks: [logo, Paragraph(TextRun(text: "Dear customer, this offer lists the positions below.")), try TableBlock(rows: rows)],
                header: header, footer: footer),
            try Section(blocks: [Paragraph(TextRun(text: "Landscape appendix."))], orientation: .landscape, footer: footer),
        ])
    }

    private func html(_ document: PortableDocument, _ options: PdfWriteOptions? = nil, _ html: PdfHtmlOptions = .default) throws -> (String, WriteResult) {
        var output: [UInt8] = []
        let result = try PdfDocumentWriter.writeHtml(document, to: &output, options: try options ?? self.options(), html: html)
        return (String(decoding: output, as: UTF8.self), result)
    }

    private func matches(_ text: String, _ pattern: String, options: NSRegularExpression.Options = []) throws -> [[String]] {
        let regex = try NSRegularExpression(pattern: pattern, options: options)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
    }

    private func decode(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
        while let range = result.range(of: #"&#(\d+);"#, options: .regularExpression) {
            let number = UInt32(result[range].dropFirst(2).dropLast()) ?? 63
            result.replaceSubrange(range, with: String(UnicodeScalar(number).map(Character.init) ?? "?"))
        }
        return result.replacingOccurrences(of: "&amp;", with: "&")
    }

    private func pageTexts(_ html: String) throws -> [String] {
        try html.components(separatedBy: "<div class=\"reglet-page\"").dropFirst().map { page in
            try matches(page, "<text[^>]*>([^<]*)</text>").map { decode($0[1]) }.joined()
        }
    }

    private func squeeze(_ text: String) -> String { text.filter { !$0.isWhitespace } }

    func testPagesMatchThePdf() throws {
        let document = try sample()
        var pdf: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &pdf, options: try options())
        let (html, result) = try self.html(document)
        let pdfTexts = try PdfDocumentReader.readPageTexts(pdf)
        let htmlTexts = try pageTexts(html)
        if let directory = ProcessInfo.processInfo.environment["HTML_FILES"], !directory.isEmpty {
            // Files to compare by eye in a browser.
            try Data(pdf).write(to: URL(fileURLWithPath: directory + "/paged.pdf"))
            try Data(html.utf8).write(to: URL(fileURLWithPath: directory + "/paged.html"))
        }
        XCTAssertGreaterThanOrEqual(pdfTexts.count, 4)
        XCTAssertEqual(htmlTexts.count, pdfTexts.count, "the same page count")
        for (index, (htmlText, pdfText)) in zip(htmlTexts, pdfTexts).enumerated() {
            XCTAssertEqual(squeeze(htmlText), squeeze(pdfText), "page \(index + 1): the text and its reading order are the PDF's")
        }
        XCTAssertTrue(htmlTexts[1].contains("Page 2 of \(pdfTexts.count)"), "the footer fields are resolved per page")
        XCTAssertGreaterThanOrEqual(htmlTexts.filter { $0.contains("Item") && $0.contains("Price") }.count, 3, "the header row repeats")
        XCTAssertFalse(try matches(html, #"style="width:841.89\d*pt;height:595.27\d*pt""#).isEmpty, "the landscape page has its size")
        XCTAssertEqual(try matches(html, "@font-face").count, 1)
        XCTAssertTrue(html.contains("data:font/ttf;base64,"), "the used font of the collection is embedded once")
        XCTAssertEqual(try matches(html, "<image id=").count, 1, "the logo is embedded once")
        XCTAssertTrue(html.hasPrefix("<!DOCTYPE html>") && html.contains("<title>Offer</title>"), "a complete document")
        XCTAssertEqual(result.warnings, [], "no warnings")
    }

    func testCanvasPagesMatchThePdf() throws {
        let canvas = try PdfCanvas(options: try options())
        let font = PdfCanvasFont("Hallo Sans")
        let png = TestPng.rgb(10, 10)
        let page = canvas.addPage(.a3, orientation: .landscape)
        try page.drawRectangle(x: 20, y: 20, width: 200, height: 30, fill: try Color(hex: "#E6E6E6"))
        try page.drawLine(x1: 20, y1: 50, x2: 220, y2: 50, width: 0.5)
        try page.drawText("Hallo", font: font, size: 12, x: 220, y: 40, anchor: .centerRight)
        try page.drawImage(png, x: 300, y: 100, width: 50, height: 50)
        try page.drawImage(png, x: 400, y: 100, width: 20, height: 20)
        var output: [UInt8] = []
        try canvas.writeHtml(to: &output)
        let html = String(decoding: output, as: UTF8.self)

        XCTAssertFalse(try matches(html, #"style="width:1190.55\d*pt;height:841.8\d*pt""#).isEmpty, "A3 landscape")
        XCTAssertEqual(try matches(html, "<image id=").count, 1)
        XCTAssertEqual(try matches(html, "<use href=").count, 2, "the image drawn twice is embedded once")

        // The text matrix is (1 0 0 1 x baseline) in page space; right-aligned text ends at 220.
        let text = try XCTUnwrap(try matches(html, #"<text class="[^"]+" x="([^"]+)" y="([^"]+)" textLength="([^"]+)"[^>]*>Hallo</text>"#).first)
        let x = try XCTUnwrap(Double(text[1]))
        let length = try XCTUnwrap(Double(text[3]))
        XCTAssertEqual(x + length, 220, accuracy: 0.01, "the right-aligned text ends at its point")
        // Centre anchor with ascender 800 and descender 200: the baseline is 12 * 0.3 below the point.
        XCTAssertEqual(try XCTUnwrap(Double(text[2])), 43.6, accuracy: 0.01, "the text sits on the PDF's baseline")
        XCTAssertFalse(try matches(html, #"<path d="M20 791.89L220 791.89" transform="matrix\(1 0 0 -1 0 841.89\)""#).isEmpty,
                       "the line is at the PDF's place")
    }

    // Each word is drawn with the PDF's advance as textLength; a bold or italic standard font measured with the regular
    // metrics was squeezed and left a gap before the next word.
    func testStandardFontsKeepTheirWidths() throws {
        let document = try PortableDocument(DocumentMetadata(), sections: [
            try Section(blocks: [Paragraph(inlines: [
                TextRun(text: "Please pay "), try TextRun(text: "the following", bold: true), TextRun(text: " by "),
                try TextRun(text: "Friday", italic: true), TextRun(text: " now"),
            ])]),
        ])
        let (html, _) = try self.html(document, PdfWriteOptions())
        let texts = try matches(html, #"<text class="[^"]+" x="([\d.]+)" y="[\d.]+" textLength="([\d.]+)""#)
            .map { (x: Double($0[1])!, length: Double($0[2])!) }
        XCTAssertEqual(texts.count, 5, "one text per run of one style")
        for index in 0..<(texts.count - 1) {
            XCTAssertEqual(texts[index].x + texts[index].length, texts[index + 1].x, accuracy: 0.01, "text \(index) ends where the next begins")
        }
    }

    // A line of one style is one text element with classes for font, size and fill, not one element per word.
    func testTextDocumentsStaySmall() throws {
        let words = "the quick brown fox jumps over a lazy dog while five boxing wizards jump quickly".split(separator: " ").map(String.init)
        let paragraphs: [Block] = (0..<40).map { index in
            Paragraph(inlines: [TextRun(text: (0..<60).map { words[($0 * 7 + index) % words.count] }.joined(separator: " ") + ".")])
        }
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: paragraphs)])
        var pdf: [UInt8] = []
        _ = try PdfDocumentWriter.write(document, to: &pdf, options: PdfWriteOptions())
        let (html, _) = try self.html(document, PdfWriteOptions(), try PdfHtmlOptions(output: .fragment))
        let pdfTexts = try PdfDocumentReader.readPageTexts(pdf)
        let htmlTexts = try pageTexts(html)
        XCTAssertGreaterThanOrEqual(pdfTexts.count, 3, "several pages")
        XCTAssertLessThanOrEqual(html.utf8.count, pdf.count * 4, "the HTML is at most four times the PDF")
        XCTAssertEqual(htmlTexts.map(squeeze), pdfTexts.map(squeeze), "the text and its reading order are still the PDF's")
        XCTAssertFalse(html.contains("<text transform"), "upright text has x and y, no matrix")
        XCTAssertTrue(try matches(html, "<text[^>]* style=").isEmpty, "text has a class, no inline style")
    }

    func testFragmentsAreScoped() throws {
        let fragment = try PdfHtmlOptions(output: .fragment, classPrefix: "doc-")
        let (html, _) = try self.html(try sample(), nil, fragment)
        XCTAssertTrue(html.hasPrefix("<div class=\"doc-document\">"))
        XCTAssertFalse(html.contains("<html") || html.contains("<body"), "a fragment is one root element")
        let css = try XCTUnwrap(try matches(html, "<style>(.*?)</style>", options: .dotMatchesLineSeparators).first)[1]
        let rules = css.replacingOccurrences(of: #"@font-face\{[^}]*\}"#, with: "", options: .regularExpression)
        XCTAssertTrue(try matches(rules, #"(^|\})([^{]+)\{"#).allSatisfy { $0[2].hasPrefix(".doc-") }, "every rule selects a prefixed class: \(rules)")

        let other = try PortableDocument(DocumentMetadata(), sections: [
            try Section(blocks: [Paragraph(inlines: [try TextRun(text: "Hallo", fontFamily: "Hallo Sans")])]),
        ])
        let (second, _) = try self.html(other, nil, fragment)
        let ids = Set(try matches(html, #"id="([^"]+)""#).map { $0[1] })
        let families = Set(try matches(html, #"font-family:"([^"]+)""#).map { $0[1] })
        XCTAssertFalse(try matches(second, #"id="([^"]+)""#).contains { ids.contains($0[1]) }, "two fragments share no id")
        XCTAssertFalse(try matches(second, #"font-family:"([^"]+)""#).contains { families.contains($0[1]) }, "two fragments share no font family")
        XCTAssertThrowsError(try PdfHtmlOptions(classPrefix: "a}b"), "a prefix with CSS syntax is rejected")
        XCTAssertThrowsError(try PdfHtmlOptions(classPrefix: "1a"))
    }

    func testClipsCroppedImages() throws {
        let cropped = try ImageBlock(
            TestPng.rgb(20, 20), mediaType: .png, width: try Length(points: 100), height: try Length(points: 100),
            crop: ImageCrop(left: 0.25, top: 0.25, right: 0.25, bottom: 0.25))
        let (html, _) = try self.html(try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [cropped])]))
        let clip = try XCTUnwrap(try matches(html, #"<clipPath id="([^"]+)"[^>]*><path d="([^"]+)""#).first, "the crop becomes a clip path")
        XCTAssertTrue(html.contains("<g clip-path=\"url(#\(clip[1]))\"><use href="), "the image is drawn inside the clip")
    }

    func testFailsOnApproximationWhenAsked() throws {
        // A gradient in an SVG picture is drawn with a shading, which the HTML only approximates.
        let svg = Array(##"<svg xmlns="http://www.w3.org/2000/svg" width="100" height="50"><defs><linearGradient id="g"><stop offset="0" stop-color="#f00"/><stop offset="1" stop-color="#00f"/></linearGradient></defs><rect width="100" height="50" fill="url(#g)"/></svg>"##.utf8)
        let document = try PortableDocument(DocumentMetadata(), sections: [try Section(blocks: [try ImageBlock(svg, mediaType: .svg)])])
        let (_, result) = try self.html(document)
        XCTAssertTrue(result.warnings.contains { $0.message.contains("gradient") }, "\(result.warnings)")
        var failing = try options()
        failing.unsupportedContent = .fail
        XCTAssertThrowsError(try self.html(document, failing), "with fail the approximation throws")
    }
}
