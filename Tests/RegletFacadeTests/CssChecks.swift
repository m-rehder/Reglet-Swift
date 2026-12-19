import Foundation
import XCTest
@testable import RegletCore
@testable import RegletCss
@testable import RegletImaging
@testable import RegletPdf

/// HTML to PDF with a CSS layout, step 10a (ADR-0053 phase 10, as .NET `CssChecks`): the pages are drawn by the
/// rasterizer at 72 dpi, so a pixel is a point and the boxes are measured where CSS puts them.
final class CssChecks: XCTestCase {
    private static let square = "@page { size: 200pt 200pt; margin: 0 } body { margin: 0 }"

    fileprivate struct Picture {
        let image: PdfPageImage
        let samples: [UInt8]

        init(_ image: PdfPageImage) throws {
            self.image = image
            samples = try PdfPngDecoder.decode(image.png).samples
        }

        func isColor(_ x: Int, _ y: Int, _ r: Int, _ g: Int, _ b: Int, _ tolerance: Int = 8) -> Bool {
            guard x >= 0, y >= 0, x < image.width, y < image.height else { return false }
            let at = (y * image.width + x) * 3
            return abs(Int(samples[at]) - r) <= tolerance && abs(Int(samples[at + 1]) - g) <= tolerance && abs(Int(samples[at + 2]) - b) <= tolerance
        }
    }

    fileprivate func write(_ html: String, _ options: HtmlPdfOptions = .default) throws -> (pdf: [UInt8], result: WriteResult) {
        var output: [UInt8] = []
        let result = try HtmlPdfWriter.write(html, to: &output, options: options)
        return (output, result)
    }

    fileprivate func page(_ pdf: [UInt8], _ number: Int = 1) throws -> Picture {
        try Picture(PdfRasterizer.renderPage(pdf, pageNumber: number, options: PdfRasterOptions(resolution: 72)))
    }

    fileprivate func texts(_ pdf: [UInt8]) throws -> [String] { try PdfDocumentReader.readPageTexts(pdf) }

    fileprivate func raw(_ pdf: [UInt8]) -> String { String(decoding: pdf, as: UTF8.self) }

    fileprivate func count(_ text: String, _ part: String) -> Int { text.components(separatedBy: part).count - 1 }

    private func firstY(_ picture: Picture, x: Int, from: Int = 0, to: Int = 200, _ r: Int, _ g: Int, _ b: Int) -> Int? {
        (from..<to).first { picture.isColor(x, $0, r, g, b) }
    }

    func testWritesText() throws {
        let (pdf, result) = try write("<!DOCTYPE html><html><head><title>A  test</title></head><body><h1>Heading</h1><p>Hello <b>bold</b> world.</p></body></html>")
        let pages = try texts(pdf)
        XCTAssertEqual(pages.count, 1)
        XCTAssertTrue(pages[0].contains("Heading") && pages[0].contains("Hello bold world."), pages[0])
        XCTAssertTrue(result.warnings.isEmpty, result.warnings.map(\.message).joined(separator: "; "))
        XCTAssertTrue(raw(pdf).contains("(A test)"), "title from <title>")
    }

    /// letter-spacing is the PDF's character spacing, text state that outlives its text object: text after it is not spaced.
    func testResetsLetterSpacing() throws {
        func rightEdge(_ first: String) throws -> Int {
            let page = try page(write("<style>\(Self.square)</style><div>\(first)</div><p style='margin: 0'>iiiiiiiiiiiiiiiiiiii</p>").pdf)
            return (0..<200).last { x in (20..<35).contains { y in !page.isColor(x, y, 255, 255, 255, 120) } } ?? -1
        }
        let after = try rightEdge("<span style='letter-spacing: 3pt'>X</span>")
        let plain = try rightEdge("X")
        XCTAssertLessThanOrEqual(abs(after - plain), 1, "text after letter-spacing ends at \(after), without at \(plain)")
    }

    /// An invalid or unknown value leaves the valid one before it, in one rule, over several and in the style attribute.
    func testKeepsTheValidValue() throws {
        // A red box of 40 x 40 at the top left, each time with a later declaration that does not count.
        let box = "background-color: red; width: 40pt; height: 40pt; border: 4pt solid blue; box-sizing: border-box"
        let square = Self.square
        for wrong in [
            "width: min(1pt, 2pt)", "width: 10", "height: calc(1pt + 2pt)", "background-color: color-mix(in srgb, red, blue)", "background-color: rde",
            "background: linear-gradient(red, blue)", "background: nonsense", "border: 1pt wrong green", "border: 1pt 2pt solid green", "background: green blue",
            "border: 1pt solid var(--x)", "border-color: green wrong", "border-width: 1pt x", "box-sizing: other", "float: middle", "display: other",
            "font: 12x serif", "width: revert; width: 40pt", "width: 7pt; width: 40pt !important",
        ] {
            for html in [
                "<style>\(square) div { \(box); \(wrong) }</style><div></div>",
                "<style>\(square) div { \(box) } div.a { \(wrong) }</style><div class=a></div>",
                "<style>\(square)</style><div style='\(box); \(wrong)'></div>",
                "<style>\(square) div { \(box) }</style><div style='\(wrong)'></div>",
            ] {
                let page = try page(write(html).pdf)
                XCTAssertTrue(page.isColor(20, 20, 255, 0, 0) && page.isColor(2, 20, 0, 0, 255) && page.isColor(38, 38, 0, 0, 255)
                    && page.isColor(42, 20, 255, 255, 255) && page.isColor(20, 42, 255, 255, 255), "the valid value stays before \(wrong): \(html)")
            }
        }

        // What is valid still replaces what is before it, the keywords of every property as well.
        let plain = try page(write("<style>\(square) div { \(box); width: 100pt; max-width: 5pt; max-width: initial; border: currentcolor 4pt solid }</style><div></div>").pdf)
        XCTAssertTrue(plain.isColor(90, 20, 255, 0, 0) && plain.isColor(98, 20, 0, 0, 0), "later valid values win")
        let cleared = try write("<style>\(square) div { \(box); background: url(x.png); background: none }</style><div></div>")
        XCTAssertTrue(try page(cleared.pdf).isColor(20, 20, 255, 255, 255) && cleared.result.warnings.isEmpty, "a replaced value reports nothing")
        let flex = try page(write("<style>\(square) div { display: flex; display: other } p { margin: 0; width: 40pt; height: 40pt; background: red }</style><div><p></p><p></p></div>").pdf)
        XCTAssertTrue(flex.isColor(60, 20, 255, 0, 0) && flex.isColor(20, 60, 255, 255, 255), "an unknown display leaves flex")
        let link = try page(write("<style>\(square) a { font: 40pt Helvetica; color: rde; text-decoration: wrong; font: wrong 2pt Courier }</style><a href=x>HHH</a>").pdf)
        XCTAssertGreaterThan((0..<(60 * 100)).filter { link.isColor($0 % 100, $0 / 100, 0, 0, 238) }.count, 200, "a link with an invalid colour keeps its blue and its size")
        let margin = try texts(write("<style>@page { size: 200pt 300pt; size: 5furlong; @top-center { content: 'A'; content: counter(page) } }</style><p>x</p>").pdf)
        XCTAssertTrue(margin[0].contains("1"), "margin box content")
    }

    func testDrawsTheBoxModel() throws {
        let box = try page(write("<style>\(Self.square) div { margin: 10pt; padding: 10pt; border: 5pt solid blue; background: red; height: 20pt }</style><div></div>").pdf)

        // Border box from 10 to 190 across and from 10 to 60 down (5 + 10 + 20 + 10 + 5).
        XCTAssertTrue(box.isColor(5, 5, 255, 255, 255), "margin is white")
        XCTAssertTrue(box.isColor(12, 30, 0, 0, 255), "left border blue")
        XCTAssertTrue(box.isColor(100, 12, 0, 0, 255), "top border blue")
        XCTAssertTrue(box.isColor(100, 57, 0, 0, 255), "bottom border blue")
        XCTAssertTrue(box.isColor(20, 30, 255, 0, 0), "padding red")
        XCTAssertTrue(box.isColor(100, 65, 255, 255, 255), "below the box white")

        // Dashed and dotted borders leave gaps; a radius rounds the corner.
        let dashed = try page(write("<style>\(Self.square) div { margin: 10pt; height: 20pt; border: 4pt dashed black }</style><div></div>").pdf)
        let row = (14..<184).map { dashed.isColor($0, 12, 0, 0, 0, 60) }
        XCTAssertTrue(row.contains(true) && row.contains(false), "dashed border has gaps")
        let rounded = try page(write("<style>\(Self.square) div { margin: 10pt; height: 100pt; background: red; border-radius: 30pt }</style><div></div>").pdf)
        XCTAssertTrue(rounded.isColor(12, 12, 255, 255, 255) && rounded.isColor(40, 60, 255, 0, 0), "rounded corner")
    }

    func testCollapsesMargins() throws {
        // Siblings: 20 and 30 collapse to 30, so the second box starts at 10 + 30 = 40.
        let siblings = try page(write("<style>\(Self.square) div { height: 10pt; background: red }</style>"
            + "<div style='margin-bottom: 20pt'></div><div style='margin-top: 30pt'></div>").pdf)
        XCTAssertTrue(siblings.isColor(100, 5, 255, 0, 0) && siblings.isColor(100, 25, 255, 255, 255), "first box and the gap")
        let second = try XCTUnwrap(firstY(siblings, x: 100, from: 11, 255, 0, 0))
        XCTAssertLessThanOrEqual(abs(second - 40), 1, "second box at 40")

        // Parent and first child: the larger margin wins, outside the parent; a border keeps them apart.
        let nested = try page(write("<style>\(Self.square)</style><div style='margin-top: 20pt; background: blue'><div style='margin-top: 30pt; height: 10pt; background: red'></div></div>").pdf)
        let top = try XCTUnwrap((0..<200).first { !nested.isColor(100, $0, 255, 255, 255) })
        XCTAssertTrue(abs(top - 30) <= 1 && nested.isColor(100, top + 2, 255, 0, 0), "parent and child collapse to 30, found \(top)")
        let bordered = try page(write("<style>\(Self.square)</style><div style='margin-top: 20pt; border-top: 1pt solid blue'><div style='margin-top: 30pt; height: 10pt; background: red'></div></div>").pdf)
        let red = try XCTUnwrap(firstY(bordered, x: 100, 255, 0, 0))
        XCTAssertLessThanOrEqual(abs(red - 51), 1, "a border keeps the margins apart")

        // An empty box lets the margins through.
        let empty = try page(write("<style>\(Self.square) .box { height: 10pt; background: red }</style>"
            + "<div class='box'></div><div style='margin: 15pt 0'></div><div class='box' style='margin-top: 25pt'></div>").pdf)
        let after = try XCTUnwrap(firstY(empty, x: 100, from: 11, 255, 0, 0))
        XCTAssertLessThanOrEqual(abs(after - 35), 1, "empty box collapses through")
    }

    func testCentresAndSizesBoxes() throws {
        let box = try page(write("<style>\(Self.square) div { width: 100pt; height: 10pt; margin: 0 auto; background: red }</style><div></div>"
            + "<p style='margin: 10pt 0 0; width: 50%; box-sizing: border-box; padding: 0 10pt; background: blue; height: 10pt'></p>"
            + "<p style='margin: 10pt 0 0; max-width: 40pt; height: 10pt; background: green'></p>").pdf)
        XCTAssertTrue(box.isColor(49, 5, 255, 255, 255) && box.isColor(51, 5, 255, 0, 0) && box.isColor(149, 5, 255, 0, 0) && box.isColor(151, 5, 255, 255, 255), "auto margins centre")
        XCTAssertTrue(box.isColor(99, 25, 0, 0, 255) && box.isColor(101, 25, 255, 255, 255), "border-box width of 50 %")
        XCTAssertTrue(box.isColor(39, 45, 0, 128, 0) && box.isColor(41, 45, 255, 255, 255), "max-width")
    }

    func testBreaksPages() throws {
        let body = (1...80).map { "<p>Paragraph \($0)</p>" }.joined()
        let pages = try texts(write(body).pdf)
        XCTAssertGreaterThan(pages.count, 1)
        XCTAssertTrue(pages.joined().contains("Paragraph 80") && pages.reduce(0) { $0 + count($1, "Paragraph ") } == 80, "every paragraph once")

        let forced = try texts(write("<p>One</p><p style='page-break-before: always'>Two</p><h2 style='break-after: page'>Three</h2><p>Four</p>").pdf)
        XCTAssertTrue(forced.count == 3 && forced[0].contains("One") && forced[1].contains("Two") && forced[1].contains("Three") && forced[2].contains("Four"),
                      forced.joined(separator: " | "))

        // A break after the last box leaves no empty page.
        XCTAssertEqual(try texts(write("<p style='page-break-after: always'>Only</p>").pdf).count, 1)

        // The background of a box that breaks is drawn on both pages, its top border only on the first.
        let sliced = try write("<style>\(Self.square)</style><div style='height: 300pt; background: red; border-top: 4pt solid blue'></div>").pdf
        XCTAssertTrue(try page(sliced, 1).isColor(100, 2, 0, 0, 255) && page(sliced, 1).isColor(100, 150, 255, 0, 0), "first slice")
        XCTAssertTrue(try page(sliced, 2).isColor(100, 2, 255, 0, 0) && page(sliced, 2).isColor(100, 110, 255, 255, 255), "second slice without top border")
    }

    func testKeepsOrphansAndWidows() throws {
        // A page of 10 lines of 18 pt: a spacer leaves room for one line, so a paragraph of three lines moves whole (orphans 2).
        let lines = (1...3).map { "Line \($0)" }.joined(separator: "<br>")
        let html = "<style>@page { size: 300pt 180pt; margin: 0 } body { margin: 0; line-height: 18pt; font-size: 12pt } p { margin: 0 }</style>"
            + "<div style='height: 162pt'></div><p>" + lines + "</p>"
        let moved = try texts(write(html).pdf)
        XCTAssertTrue(moved.count == 2 && !moved[0].contains("Line"), "orphans: the paragraph moves whole")

        // Room for two lines of four: widows 2 leaves two for the next page; orphans and widows of 1 fill the page.
        let four = (1...4).map { "Line \($0)" }.joined(separator: "<br>")
        let shorter = html.replacingOccurrences(of: "height: 162pt", with: "height: 126pt").replacingOccurrences(of: lines, with: four)
        let widows = try texts(write(shorter).pdf)
        XCTAssertTrue(widows.count == 2 && count(widows[0], "Line") == 2 && count(widows[1], "Line") == 2, widows.joined(separator: " | "))
        let single = try texts(write(shorter.replacingOccurrences(of: "p { margin: 0 }", with: "p { margin: 0; orphans: 1; widows: 1 }")).pdf)
        XCTAssertEqual(count(single[0], "Line"), 3, single.joined(separator: " | "))
    }

    func testAvoidsBreaksInside() throws {
        let html = "<style>\(Self.square)</style><div style='height: 150pt'></div><div style='break-inside: avoid; height: 100pt; background: red'></div>"
        let pdf = try write(html).pdf
        XCTAssertTrue(try page(pdf, 1).isColor(100, 170, 255, 255, 255) && page(pdf, 2).isColor(100, 50, 255, 0, 0), "the box moves to the next page whole")
        let splits = try write(html.replacingOccurrences(of: "break-inside: avoid; ", with: "")).pdf
        XCTAssertTrue(try page(splits, 1).isColor(100, 170, 255, 0, 0), "without avoid it breaks")
    }

    func testDrawsListMarkers() throws {
        let text = try texts(write("<ol start='3'><li>Three</li><li>Four</li><li value='10'>Ten</li></ol><ol type='a'><li>A</li><li>B</li></ol>"
            + "<ol style='list-style-type: upper-roman'><li>I</li><li>II</li></ol><ul><li>Bullet</li></ul>").pdf)[0]
        for marker in ["3.", "4.", "10.", "a.", "b.", "I.", "II."] { XCTAssertTrue(text.contains(marker), "marker \(marker) in \(text)") }

        // The bullet is a filled circle left of the text.
        let bullet = try page(write("<style>\(Self.square) ul { margin: 0; padding-left: 40pt; font-size: 20pt }</style><ul><li>X</li></ul>").pdf)
        XCTAssertTrue((0..<40).contains { x in (0..<40).contains { bullet.isColor(x, $0, 0, 0, 0, 40) } }, "bullet drawn in front of the item")
    }

    func testAlignsAndWrapsText() throws {
        let word = "<span style='background: black; color: black'>MMMM</span>"
        let centre = try page(write("<style>\(Self.square) p { margin: 0; text-align: center; font-size: 20pt }</style><p>\(word)</p>").pdf)
        let black = (0..<200).filter { centre.isColor($0, 10, 0, 0, 0, 30) }
        XCTAssertTrue(!black.isEmpty && abs(Double(black[0] + black[black.count - 1]) / 2 - 100) < 3, "centred")
        let right = try page(write("<style>\(Self.square) p { margin: 0; text-align: right; font-size: 20pt }</style><p>\(word)</p>").pdf)
        XCTAssertGreaterThanOrEqual((0..<200).filter { right.isColor($0, 10, 0, 0, 0, 30) }.max() ?? 0, 197, "right aligned")

        // A long text wraps into several lines inside the width; pre keeps its lines.
        let wrapped = try texts(write("<p style='width: 100pt'>" + Array(repeating: "word", count: 40).joined(separator: " ") + "</p><pre>a  b\nc</pre>").pdf)[0]
        XCTAssertGreaterThan(wrapped.split(separator: "\n").filter { $0.contains("word") }.count, 5, "wrapped into lines")
        XCTAssertTrue(wrapped.contains("a  b") || wrapped.contains("a b"), "pre text")

        // The words carry a black background (the rasterizer may lack the standard fonts' outlines).
        let justified = try page(write("<style>\(Self.square) p { margin: 0; text-align: justify; font-size: 10pt }</style><p>"
            + Array(repeating: "<span style='background: black'>aa</span>", count: 60).joined(separator: " ") + "</p>").pdf)
        XCTAssertGreaterThanOrEqual((0..<200).filter { justified.isColor($0, 6, 0, 0, 0, 30) }.max() ?? -1, 195, "justified line reaches the right edge")
    }

    func testDrawsInlineBackgroundsAndLinks() throws {
        let pdf = try write("<style>\(Self.square) p { margin: 0; font-size: 20pt }</style><p>xx <mark>marked</mark> <a href='https://example.com/'>link</a> <a href='#end'>in</a></p><p id='end'>End</p>").pdf
        let picture = try page(pdf)
        XCTAssertTrue((0..<200).contains { picture.isColor($0, 10, 255, 255, 0) }, "mark has a yellow background")
        XCTAssertTrue(raw(pdf).contains("https://example.com/"), "link annotation")
        XCTAssertTrue(raw(pdf).contains("/Dest (end)") && raw(pdf).contains("/Names"), "internal link to a named destination")
        XCTAssertFalse(try raw(write("<a href='javascript:alert(1)'>x</a>").pdf).contains("javascript"), "unsafe link left out")
    }

    private func redPng() throws -> String {
        var pixels = [UInt8](repeating: 0, count: 4 * 4 * 4)
        for i in 0..<16 {
            pixels[i * 4] = 255
            pixels[i * 4 + 3] = 255
        }
        return Data(try PngEncoder.encode(width: 4, height: 4, rgba: pixels, alpha: false)).base64EncodedString()
    }

    func testDrawsImages() throws {
        let png = try redPng()
        let (pdf, result) = try write("<style>\(Self.square)</style><img src='data:image/png;base64,\(png)' style='width: 50pt'><img style='display: block; margin: 0 auto; width: 20pt' src='data:image/png;base64,\(png)'>")
        let picture = try page(pdf)
        XCTAssertTrue(picture.isColor(25, 25, 255, 0, 0) && picture.isColor(55, 25, 255, 255, 255), "inline image of 50 pt")
        let below = try XCTUnwrap(firstY(picture, x: 100, from: 50, 255, 0, 0))
        XCTAssertTrue(picture.isColor(91, below + 5, 255, 0, 0) && picture.isColor(88, below + 5, 255, 255, 255), "block image centred")
        XCTAssertTrue(result.warnings.isEmpty, "no warnings")

        // The same picture twice is written once; another one keeps its own colour.
        func images(_ pdf: [UInt8]) -> Int { String(decoding: pdf, as: UTF8.self).components(separatedBy: "/Subtype /Image").count - 1 }
        var pixels = [UInt8](repeating: 0, count: 4 * 4 * 4)
        for i in 0..<16 { (pixels[i * 4 + 2], pixels[i * 4 + 3]) = (255, 255) }
        let blue = Data(try PngEncoder.encode(width: 4, height: 4, rgba: pixels, alpha: false)).base64EncodedString()
        let two = try write("<style>\(Self.square) img { display: block; width: 40pt }</style><img src='data:image/png;base64,\(png)'><p><img src='data:image/png;base64,\(blue)'>").pdf
        XCTAssertTrue(try images(pdf) == 1 && images(two) == 2 && page(two).isColor(20, 20, 255, 0, 0) && page(two).isColor(20, 60, 0, 0, 255),
            "one picture once, two pictures each in its colour: \(images(pdf)), \(images(two))")
        let (missing, missingResult) = try write("<img src='https://example.com/a.png' alt='Alt text'>")
        XCTAssertTrue(try texts(missing)[0].contains("Alt text") && missingResult.warnings.contains { $0.message.contains("data: URI") }, "remote image: alt text and a warning")
    }

    func testReadsPageRules() throws {
        let a5 = try page(write("<style>@page { size: A5 landscape; margin: 1cm }</style><p>x</p>").pdf)
        XCTAssertTrue(abs(a5.image.width - 595) <= 1 && abs(a5.image.height - 420) <= 1, "A5 landscape, got \(a5.image.width)x\(a5.image.height)")
        XCTAssertEqual(try page(write("<p>x</p>", HtmlPdfOptions(pageSize: .letter)).pdf).image.width, 612, "options give the paper")
        XCTAssertLessThanOrEqual(abs(try page(write("<style>@page { size: 100mm 50mm }</style><p>x</p>").pdf).image.width - 283), 1, "two lengths")
    }

    /// Phase 14a: flex containers on one line, measured to the point on a 200pt square page (.NET `LaysOutFlexboxes`).
    func testLaysOutFlexboxes() throws {
        let square = Self.square
        let red = "background: #f00"
        let blue = "background: #00f"
        func redAt(_ pdf: [UInt8], _ x: Int, _ y: Int, page number: Int = 1) throws -> Bool { try page(pdf, number).isColor(x, y, 255, 0, 0) }
        func blueAt(_ pdf: [UInt8], _ x: Int, _ y: Int) throws -> Bool { try page(pdf).isColor(x, y, 0, 0, 255) }
        func whiteAt(_ pdf: [UInt8], _ x: Int, _ y: Int) throws -> Bool { try page(pdf).isColor(x, y, 255, 255, 255) }
        func flex(_ container: String, _ items: String) throws -> [UInt8] { try write("<style>\(square)</style><div style='display: flex; \(container)'>\(items)</div>").pdf }

        // Grow: the item with flex 1 takes what the fixed one leaves; both are stretched to the container's height.
        let grow = try flex("height: 20pt", "<div style='flex: 1; \(red)'></div><div style='width: 50pt; \(blue)'></div>")
        XCTAssertTrue(try redAt(grow, 2, 10) && redAt(grow, 148, 18) && blueAt(grow, 152, 10) && blueAt(grow, 198, 18) && whiteAt(grow, 75, 22), "grow and stretch")

        // Shrink: weighed by the factor and by the basis.
        let shrink = try flex("height: 10pt", "<div style='width: 150pt; \(red)'></div><div style='width: 150pt; \(blue)'></div>")
        XCTAssertTrue(try redAt(shrink, 98, 5) && blueAt(shrink, 102, 5) && blueAt(shrink, 198, 5), "shrink")
        let weighted = try flex("height: 10pt", "<div style='flex: 1 3 150pt; \(red)'></div><div style='flex: 1 1 150pt; \(blue)'></div>")
        XCTAssertTrue(try redAt(weighted, 72, 5) && blueAt(weighted, 78, 5), "shrink weighed by the factor (150 - 75, 150 - 25)")
        let bases = try flex("height: 10pt", "<div style='flex: 0 1 100pt; \(red)'></div><div style='flex: 0 1 200pt; \(blue)'></div>")
        XCTAssertTrue(try redAt(bases, 65, 5) && blueAt(bases, 68, 5), "shrink weighed by the basis (100 - 33.3, 200 - 66.7)")

        // justify-content and gaps.
        let two = "<div style='width: 20pt; height: 10pt; \(red)'></div><div style='width: 20pt; height: 10pt; \(blue)'></div>"
        let center = try flex("justify-content: center", two)
        XCTAssertTrue(try whiteAt(center, 78, 5) && redAt(center, 82, 5) && blueAt(center, 118, 5) && whiteAt(center, 122, 5), "center")
        let between = try flex("justify-content: space-between", two)
        XCTAssertTrue(try redAt(between, 2, 5) && whiteAt(between, 100, 5) && blueAt(between, 198, 5), "space-between")
        let evenly = try flex("justify-content: space-evenly", two)
        XCTAssertTrue(try whiteAt(evenly, 50, 5) && redAt(evenly, 62, 5) && blueAt(evenly, 138, 5), "space-evenly (thirds of 160)")
        let end = try flex("justify-content: flex-end", two)
        XCTAssertTrue(try redAt(end, 162, 5) && blueAt(end, 198, 5) && whiteAt(end, 150, 5), "flex-end")
        let gap = try flex("gap: 10pt; height: 10pt", "<div style='flex: 1; \(red)'></div><div style='flex: 1; \(blue)'></div>")
        XCTAssertTrue(try redAt(gap, 93, 5) && whiteAt(gap, 100, 5) && blueAt(gap, 107, 5), "gap between items (95 each)")

        // Auto margins take the free space before justify-content; row-reverse starts at the right.
        let pushed = try flex("", "<div style='width: 20pt; height: 10pt; \(red)'></div><div style='margin-left: auto; width: 20pt; height: 10pt; \(blue)'></div>")
        XCTAssertTrue(try redAt(pushed, 2, 5) && blueAt(pushed, 198, 5) && whiteAt(pushed, 100, 5), "auto margin")
        let reversed = try flex("flex-direction: row-reverse", two)
        XCTAssertTrue(try redAt(reversed, 198, 5) && blueAt(reversed, 162, 5) && whiteAt(reversed, 2, 5), "row-reverse")

        // align-items and align-self on the cross axis.
        let aligned = try flex("height: 100pt; align-items: center", "<div style='width: 20pt; height: 20pt; \(red)'></div><div style='align-self: flex-end; width: 20pt; height: 20pt; \(blue)'></div>")
        XCTAssertTrue(try whiteAt(aligned, 10, 38) && redAt(aligned, 10, 42) && redAt(aligned, 10, 58) && whiteAt(aligned, 10, 62) && blueAt(aligned, 30, 98) && whiteAt(aligned, 30, 78), "align-items center, align-self flex-end")

        // A column: flex 1 takes the rest of a definite height; items are stretched to the container's width.
        let column = try flex("flex-direction: column; height: 100pt", "<div style='flex: 1; \(red)'></div><div style='height: 20pt; \(blue)'></div>")
        XCTAssertTrue(try redAt(column, 198, 2) && redAt(column, 100, 78) && blueAt(column, 100, 82) && blueAt(column, 198, 98) && whiteAt(column, 100, 102), "column")
        let centred = try flex("flex-direction: column; align-items: center", "<div style='width: 20pt; height: 10pt; \(red)'></div>")
        XCTAssertTrue(try redAt(centred, 100, 5) && whiteAt(centred, 85, 5), "column, centred across")

        // Text in the container is an item of its own; the items stand on one line.
        let text = try write("<style>\(square)</style><div style='display: flex; gap: 20pt'>Alpha<b>Beta</b><span>Gamma</span></div>")
        let line = try texts(text.pdf)[0]
        XCTAssertTrue(line.contains("Alpha") && line.contains("Gamma") && !line.trimmingCharacters(in: .whitespacesAndNewlines).contains("\n"), "one line of items: " + line)
        XCTAssertFalse(text.result.warnings.contains { $0.message.contains("flex") }, "flex is laid out, not reported")

        // inline-flex shrinks to its items on the line (spans as items: a div would close the paragraph).
        let spans = "<span style='width: 20pt; height: 10pt; \(red)'></span><span style='width: 20pt; height: 10pt; \(blue)'></span>"
        let inline = try write("<style>\(square)</style><p style='margin: 0'><span style='display: inline-flex'>\(spans)</span></p>").pdf
        let row = try XCTUnwrap(try (0..<40).first { try redAt(inline, 10, $0) })
        XCTAssertTrue(try blueAt(inline, 30, row) && whiteAt(inline, 45, row), "inline-flex is as wide as its items")

        // An inline-flex box stands on the line by its first item's baseline.
        let badge = try page(write("<style>\(square) p { margin: 0; font: 24pt Helvetica }</style><p>H<span style='display: inline-flex; color: #f00'><span>H</span></span>H</p>").pdf)
        func top(_ ink: (Int, Int) -> Bool) -> Int? { (0..<60).first { y in (0..<80).contains { x in ink(x, y) } } }
        let redTop = try XCTUnwrap(top { badge.isColor($0, $1, 255, 0, 0, 60) })
        let blackTop = try XCTUnwrap(top { badge.isColor($0, $1, 0, 0, 0, 60) })
        XCTAssertLessThanOrEqual(abs(redTop - blackTop), 1, "inline-flex on the baseline")

        // A line that crosses the page break moves to the next page whole.
        let moved = try write("<style>\(square)</style><div style='height: 190pt'></div><div style='display: flex'><div style='width: 10pt; height: 20pt; \(red)'></div></div>").pdf
        XCTAssertTrue(try redAt(moved, 5, 2, page: 2) && !redAt(moved, 5, 195), "a line moves to the next page whole")

        // A list item as a flex item keeps its marker, side by side.
        let list = try texts(write("<style>\(square)</style><ol style='display: flex; gap: 40pt'><li>One</li><li>Two</li></ol>").pdf)[0]
        XCTAssertTrue(list.split(separator: "\n").contains { $0.contains("1.") && $0.contains("One") && $0.contains("2.") && $0.contains("Two") }, "markers of flex items, side by side: " + list)

        // Audit: a table as an item keeps its content; a link as an item keeps its link.
        let table = try texts(write("<style>\(square)</style><div style='display: flex'><table style='\(red)'><tr><td>cell</td></tr></table><div>next</div></div>").pdf)[0]
        XCTAssertTrue(table.split(separator: "\n").contains { $0.contains("cell") && $0.contains("next") }, "a table as a flex item: " + table)
        let links = raw(try write("<style>\(square)</style><div style='display: flex'><a href='https://example.com/'>link</a><span>s</span></div>").pdf)
        XCTAssertTrue(links.contains("/Subtype /Link") && links.contains("example.com"), "a link as a flex item")

        // Audit: an item holding only an absolute box or an anchor is an item; white space around an absolute child is none.
        let holder = try flex("", "<div style='width: 30pt; height: 20pt; position: relative; \(red)'><span style='position: absolute'>x</span></div><div style='width: 50pt; height: 20pt; \(blue)'><a id='a'></a></div>")
        XCTAssertTrue(try redAt(holder, 28, 18) && blueAt(holder, 32, 18) && blueAt(holder, 78, 18), "items holding an absolute box or an anchor")
        let spaced = try flex("justify-content: space-between", "\n  <div style='width: 20pt; height: 10pt; \(red)'></div>\n  <span style='position: absolute'></span>\n  <div style='width: 20pt; height: 10pt; \(blue)'></div>\n  <div style='width: 20pt; height: 10pt; background: #0f0'></div>\n")
        XCTAssertTrue(try redAt(spaced, 2, 5) && blueAt(spaced, 92, 5) && blueAt(spaced, 108, 5) && page(spaced).isColor(198, 5, 0, 255, 0), "white space around an absolute child is no item")

        // Audit: max-height holds an item and its line; column-reverse over a page break keeps its items apart.
        let lines = Array(repeating: "line", count: 8).joined(separator: "<br>")
        let held = try write("<style>\(square)</style><div style='display: flex; align-items: flex-start'><div style='max-height: 20pt; overflow: hidden; \(red)'>\(lines)</div></div><div style='height: 10pt; \(blue)'></div>").pdf
        XCTAssertTrue(try (0..<20).contains { try redAt(held, $0, 18) } && blueAt(held, 2, 25) && !(0..<20).contains { try redAt(held, $0, 40) }, "max-height in a row")
        let reversedColumn = try write("<style>\(square)</style><div style='height: 150pt'></div><div style='display: flex; flex-direction: column-reverse'><div style='height: 30pt; \(red)'></div><div style='height: 30pt; \(blue)'></div><div style='height: 30pt; background: #0f0'></div></div>").pdf
        // A column item breaks over the page as a block does (14c); one that avoids breaks inside moves whole, in visual order.
        XCTAssertTrue(try page(reversedColumn).isColor(5, 195, 0, 0, 255) && page(reversedColumn, 2).isColor(5, 5, 0, 0, 255) && redAt(reversedColumn, 5, 25, page: 2)
            && page(reversedColumn).isColor(5, 165, 0, 255, 0), "column-reverse over a page break")
        let avoiding = try write("<style>\(square)</style><div style='height: 150pt'></div><div style='display: flex; flex-direction: column-reverse'><div style='height: 30pt; \(red)'></div><div style='height: 30pt; break-inside: avoid; \(blue)'></div><div style='height: 30pt; background: #0f0'></div></div>").pdf
        XCTAssertTrue(try page(avoiding, 2).isColor(5, 15, 0, 0, 255) && redAt(avoiding, 5, 45, page: 2) && page(avoiding).isColor(5, 165, 0, 255, 0)
            && page(avoiding).isColor(5, 195, 255, 255, 255), "an item avoiding breaks inside moves whole")

        // Audit of the port: a card stretched to its line is a column of that height, its foot pushed to the bottom.
        let card = try flex("", "<div style='display: flex; flex-direction: column; width: 50pt'><div style='height: 10pt; \(red)'></div><div style='margin-top: auto; height: 10pt; \(blue)'></div></div><div style='width: 20pt; height: 100pt; background: #0f0'></div>")
        XCTAssertTrue(try redAt(card, 5, 5) && blueAt(card, 5, 95) && whiteAt(card, 5, 50), "a stretched column item lays out in its line's height")

        // Preserved white space between items is no item; a no-break space is.
        let preserved = try flex("justify-content: space-between; white-space: pre-wrap", "\n  <div style='width: 20pt; height: 10pt; \(red)'></div>\n  <div style='width: 20pt; height: 10pt; \(blue)'></div>\n")
        XCTAssertTrue(try redAt(preserved, 2, 5) && blueAt(preserved, 198, 5), "preserved white space is no flex item")
        let noBreak = try flex("gap: 20pt", "<div style='width: 20pt; height: 10pt; \(red)'></div>&#160;<div style='width: 20pt; height: 10pt; \(blue)'></div>")
        XCTAssertTrue(try redAt(noBreak, 2, 5) && whiteAt(noBreak, 50, 5) && blueAt(noBreak, 75, 5), "a no-break space is an item (between two gaps)")

        // An inline-flex box whose first item is a picture stands on the picture's bottom edge.
        let pixel = Data(try PngEncoder.encode(width: 1, height: 1, rgba: [255, 0, 0, 255], alpha: false)).base64EncodedString()
        let pictured = try page(write("<style>\(square) p { margin: 0; font: 24pt Helvetica }</style><p>H<span style='display: inline-flex'><img src='data:image/png;base64,\(pixel)' style='width: 10pt; height: 10pt'><span style='font-size: 8pt'>x</span></span>H</p>").pdf)
        func bottom(_ ink: (Int, Int) -> Bool) -> Int? { (0..<60).last { y in (0..<80).contains { x in ink(x, y) } } }
        let redBottom = try XCTUnwrap(bottom { pictured.isColor($0, $1, 255, 0, 0, 60) })
        let blackBottom = try XCTUnwrap(bottom { pictured.isColor($0, $1, 0, 0, 0, 60) })
        XCTAssertLessThanOrEqual(abs(redBottom - blackBottom), 1, "inline-flex on its picture's bottom edge")

        // Hostile input: many items with limits, deep nesting, huge factors and lengths.
        let start = Date()
        let many = try write("<div style='display: flex'>" + (0..<20000).map { "<i style='flex: \($0 % 7 + 1); max-width: \($0 % 50 + 1)pt'>x</i>" }.joined() + "</div>")
        let deepRow = String(repeating: "<div style='display: flex'>", count: 200) + "<div style='flex: 1'>deep</div>"
        let deepColumn = String(repeating: "<div style='display: flex; flex-direction: column'>", count: 200) + "<div>deep</div>"
        XCTAssertTrue(try texts(write(deepRow).pdf)[0].contains("deep") && texts(write(deepColumn).pdf)[0].contains("deep") && texts(many.pdf)[0].contains("x")
            && Date().timeIntervalSince(start) < 30, "many and nested flex items: \(Date().timeIntervalSince(start))")
        let huge = try write("<div style='display: flex; gap: 1e9pt'><div style='flex: 1e300 1e300 1e9pt'>a</div><div style='flex-grow: 999999999; min-width: -5pt'>b</div></div>")
        XCTAssertGreaterThanOrEqual(try texts(huge.pdf).count, 1, "huge factors and lengths")

        let reported = try write("<div style='display: flex; flex-wrap: wrap'><div style='order: 2'>a</div><div style='align-self: baseline'>b</div></div>").result.warnings.map(\.message).joined(separator: " | ")
        XCTAssertTrue(reported.isEmpty, "wrap, order and baselines are laid out (14b): " + reported)
    }

    /// Phase 14c: flex lines and items over page breaks, on a 200pt square page.
    func testBreaksFlexAcrossPages() throws {
        let square = Self.square
        let red = "background: #f00", green = "background: #0f0"
        let lines = (1...30).map { "line \($0)" }.joined(separator: "<br>") + "<br>END"

        // Whether the second word stands after the first: on a later page, or later on the same one.
        func after(_ pages: [String], _ first: String, _ second: String) -> Bool {
            guard let p1 = pages.firstIndex(where: { $0.contains(first) }), let p2 = pages.firstIndex(where: { $0.contains(second) }) else { return false }
            return p2 > p1 || (p2 == p1 && pages[p1].range(of: second)!.lowerBound > pages[p1].range(of: first)!.lowerBound)
        }

        // A row item higher than a page breaks inside; the stretched item beside it goes along; what follows comes after.
        let row = try write("<style>\(square)</style><div style='display: flex'><div style='width: 100pt'>\(lines)</div><div style='width: 50pt; \(red)'></div></div><p>AFTER</p>").pdf
        let rowPages = try texts(row)
        XCTAssertTrue(try rowPages.count >= 3 && after(rowPages, "END", "AFTER") && page(row, 2).isColor(120, 100, 255, 0, 0), "a row item higher than a page: " + rowPages.joined(separator: " | "))

        // A column item breaks inside as a block does; the next item follows its last line.
        let column = try texts(write("<style>\(square)</style><div style='display: flex; flex-direction: column'><div>\(lines)</div><div>AFTER</div></div><p>LAST</p>").pdf)
        XCTAssertTrue(after(column, "END", "AFTER") && after(column, "AFTER", "LAST"), "a column item over pages: " + column.joined(separator: " | "))

        // Measured from a page top an item's unbreakable blocks break once (it is 320pt high); from 90pt down they break
        // twice and it ends at 520pt, on page 3 at 120: the stretched item beside it and what follows go along.
        let spacer = "<div style='height: 90pt'></div>"
        let inner = "<div style='height: 120pt; break-inside: avoid'></div><div style='height: 120pt; break-inside: avoid'></div>"
        let grownRow = try write("<style>\(square)</style>\(spacer)<div style='display: flex'><div style='width: 100pt'>\(inner)</div><div style='width: 50pt; \(red)'></div></div>").pdf
        XCTAssertTrue(try page(grownRow, 3).isColor(120, 110, 255, 0, 0) && page(grownRow, 3).isColor(120, 130, 255, 255, 255), "a row item grows across a break inside")
        let grownColumn = try write("<style>\(square)</style>\(spacer)<div style='display: flex; flex-direction: column'><div>\(inner)</div><div style='height: 10pt; \(green)'></div></div>").pdf
        XCTAssertTrue(try page(grownColumn, 3).isColor(5, 125, 0, 255, 0) && page(grownColumn, 3).isColor(5, 15, 255, 255, 255), "a column item grows across a break inside")

        // Audit: a card's footer held at its bottom by margin-top: auto stays there when the line grows (the free space
        // takes up the push); a row of definite height and a column item with max-height keep their heights.
        let card = try write("<style>\(square)</style>\(spacer)<div style='display: flex'><div style='display: flex; flex-direction: column; width: 60pt; \(green)'><div>\(inner)</div>"
            + "<div style='margin-top: auto; height: 10pt; background: #00f'></div></div><div style='width: 50pt; \(red)'></div></div>").pdf
        XCTAssertTrue(try page(card, 3).isColor(5, 125, 0, 0, 255) && texts(card).count == 3, "a card's footer stays at its bottom")
        let definite = try write("<style>\(square)</style><div style='height: 100pt'></div><div style='display: flex; height: 250pt'><div style='width: 60pt'>\(lines)</div><div style='width: 50pt; \(red)'></div></div>").pdf
        XCTAssertTrue(try page(definite, 2).isColor(80, 140, 255, 0, 0) && page(definite, 2).isColor(80, 160, 255, 255, 255), "a row of definite height keeps it across a break")
        let clamped = try write("<style>\(square)</style><div style='height: 170pt'></div><div style='display: flex; flex-direction: column'><div style='max-height: 40pt; overflow: hidden; \(red)'>\(inner)\(inner)</div>"
            + "<div style='height: 10pt; \(green)'></div></div>").pdf
        XCTAssertTrue(try page(clamped, 2).isColor(30, 5, 255, 0, 0) && page(clamped, 2).isColor(30, 15, 0, 255, 0), "a column item keeps its max-height across a break")

        // break-before and break-after on items: a row's line, a column's item.
        let three = "<div style='width: 80pt; height: 10pt; \(red)'></div><div style='width: 80pt; height: 10pt; \(red)'></div><div style='width: 80pt; height: 10pt; break-before: page; \(green)'></div>"
        let forcedRow = try write("<style>\(square)</style><div style='display: flex; flex-wrap: wrap'>\(three)</div>").pdf
        XCTAssertTrue(try page(forcedRow, 2).isColor(5, 5, 0, 255, 0) && page(forcedRow).isColor(5, 15, 255, 255, 255), "break-before on an item starts its line on a new page")
        let forcedColumn = try write("<style>\(square)</style><div style='display: flex; flex-direction: column'><div style='height: 10pt; break-after: page; \(red)'></div><div style='height: 10pt; \(green)'></div></div>").pdf
        XCTAssertTrue(try page(forcedColumn, 2).isColor(5, 5, 0, 255, 0) && page(forcedColumn).isColor(5, 15, 255, 255, 255), "break-after on a column item")

        // Hostile input: nested containers over many pages are laid out a bounded number of times.
        let start = Date()
        let long = (1...400).map { "l\($0)" }.joined(separator: "<br>")
        let nestedRows = try write(String(repeating: "<div style='display: flex'><div>", count: 30) + long + "<p>NESTED</p>")
        let nestedColumns = try write(String(repeating: "<div style='display: flex; flex-direction: column'><div>", count: 30) + long + "<p>NESTED</p>")
        let bare = try write(String(repeating: "<div style='display: flex'>", count: 200) + "<div>" + long + "</div>")
        XCTAssertTrue(try texts(nestedRows.pdf).contains { $0.contains("NESTED") } && texts(nestedColumns.pdf).contains { $0.contains("NESTED") }
            && texts(bare.pdf).contains { $0.contains("l400") }
            && Date().timeIntervalSince(start) < 30, "nested containers over pages: \(Date().timeIntervalSince(start))")
    }

    /// After phase 14d (.NET 7952ea0): forced breaks inside flex items and at a container's ends, clipped content without pages.
    func testBreaksInsideFlexItems() throws {
        let square = Self.square
        let red = "background: #f00", green = "background: #0f0"
        let lines = (1...30).map { "line \($0)" }.joined(separator: "<br>") + "<br>END"
        let before = "break-before: page", behind = "break-after: page"
        func squeezed(_ text: String) -> String { String(text.filter { !$0.isWhitespace }) }
        func order(_ html: String) throws -> [String] { try texts(write("<style>\(square)</style>\(html)").pdf).map(squeezed) }
        func pages(_ what: String, _ html: String, _ expected: String...) throws { XCTAssertEqual(try order(html), expected.map(squeezed), what) }

        // Text around a line break is one item, on two lines; the element after it is the next.
        let next = "<div style='width: 20pt; \(red)'></div>"
        func image(_ html: String) throws -> [UInt8] { try PdfRasterizer.renderPage(write("<style>\(square)</style><div style='display: flex'>\(html)</div>").pdf, pageNumber: 1, options: PdfRasterOptions(resolution: 72)).png }
        XCTAssertEqual(try image("AA<br>BB\(next)"), try image("<div>AA<br>BB</div>\(next)"), "a line break in a container's text")

        // The container takes over the breaks at its ends; in wrapping and reversed order too. Nothing else moves.
        try pages("the first item's break-before", "<p>A</p><div style='display: flex; padding: 5pt'><div style='\(before)'>B</div><div>C</div></div><p>D</p>", "A", "B C D")
        try pages("any item of a single line", "<p>A</p><div style='display: flex'><div>B</div><div style='\(before)'>C</div></div>", "A", "B C")
        try pages("the last item's break-after", "<p>A</p><div style='display: flex; flex-direction: column'><div>B</div><div style='\(behind)'>C</div></div><p>D</p>", "A B C", "D")
        try pages("the visual last item's break-after", "<div style='display: flex; flex-direction: column-reverse'><div style='\(behind)'>B</div><div>C</div></div><p>D</p>", "C B", "D")
        try pages("through a nested container", "<p>A</p><div style='display: flex; flex-direction: column'><div>B</div><div style='display: flex'><div style='\(before)'>C</div></div></div>", "A B", "C")

        // Forced breaks inside an item: it breaks there, beside its neighbour, and what follows comes after it.
        try pages("a break inside a row item", "<div style='display: flex'><div>A<p style='\(before)'>B</p></div><div>C</div></div><p>D</p>", "A C", "B D")
        try pages("a break inside a column item", "<div style='display: flex; flex-direction: column'><div><p style='\(behind)'>A</p><p>B</p></div><div>C</div></div><p>D</p>", "A", "B C D")
        try pages("a break in nested containers", "<div style='display: flex'><div style='display: flex; flex-direction: column'><div><p>A</p><p style='\(before)'>B</p></div><div>C</div></div></div><p>D</p>", "A", "B C D")
        for direction in ["row", "column"] {
            let open = String(repeating: "<div style='display: flex; flex-direction: \(direction)'><div>", count: 12), close = String(repeating: "</div></div>", count: 12)
            try pages("breaks in twelve nested containers (\(direction))", "\(open)<p>A</p><p style='\(before)'>B</p><p style='\(before)'>C</p>\(close)<p>D</p>", "A", "B", "C D")
        }
        try pages("a break after an item's last child", "<div style='display: flex; flex-direction: column'><div><p style='\(behind)'>A</p></div><div>B</div></div>", "A", "B")
        try pages("a break between table rows in an item", "<div style='display: flex'><table><tr><td>A</td></tr><tr style='\(before)'><td>B</td></tr></table></div><p>D</p>", "A", "B D")
        try pages("no break in a table cell or float in an item", "<div style='display: flex'><div><table><tr><td><p>A</p><p style='\(before)'>B</p></td></tr></table><div style='float: left'><p style='\(before)'>C</p></div></div></div>", "A B C")
        try pages("a line with a break inside does not move whole", "<style>p { margin: 0 }</style><div style='height: 150pt'></div><div style='display: flex'><div><p>A</p><div style='height: 30pt'></div><p style='\(before)'>B</p></div></div><p>D</p>", "A", "B D")

        // Audit: the rest of a page before a break is no free space to share out in a container stretched over it: its
        // content starts where it did, and a footer still ends at the bottom, beside a higher neighbour too.
        let steps = "<div>" + (1...4).map { "<div style='height: 20pt; \(red); \($0 > 1 ? before : "")'>\($0)</div>" }.joined() + "</div>"
        for (outer, inside) in [("", "justify-content: center"), ("", "justify-content: flex-end"), ("", "flex-direction: column-reverse"), ("", "justify-content: space-around"), ("flex-direction: column", "justify-content: center")] {
            let nested = try write("<style>\(square)</style><div style='display: flex; \(outer)'><div style='display: flex; flex-direction: column; \(inside)'>\(steps)</div></div><p>D</p>").pdf
            let found = try texts(nested)
            XCTAssertTrue(try found.count == 4 && page(nested).isColor(5, 1, 255, 0, 0) && page(nested, 4).isColor(5, 18, 255, 0, 0) && found[3].contains("D"), "breaks in a stretched column (\(outer) \(inside)): \(found.count)")
        }
        let footer = "<div style='margin-top: auto; height: 10pt; \(green)'></div>"
        let high = try write("<style>\(square)</style><div style='display: flex'><div style='display: flex; flex-direction: column; width: 60pt'>\(steps)\(footer)</div><div style='width: 50pt; height: 700pt'></div></div>").pdf
        XCTAssertTrue(try page(high).isColor(5, 1, 255, 0, 0) && page(high, 4).isColor(5, 98, 0, 255, 0) && page(high, 4).isColor(5, 88, 255, 255, 255), "a footer beside a higher neighbour")
        let held = try write("<style>\(square)</style><div style='height: 100pt'></div><div style='display: flex; height: 60pt'><div style='display: flex; flex-direction: column; justify-content: center; width: 60pt'>\(steps)</div></div>").pdf
        XCTAssertTrue(try page(held).isColor(5, 92, 255, 0, 0) && page(held).isColor(5, 80, 255, 255, 255) && page(held, 4).isColor(5, 18, 255, 0, 0), "breaks in a row of definite height")

        // A picture beside an item with a break is not cut: its line moves. A break that falls at a page top changes no alignment.
        let picture = "<img style='width: 50pt; height: 100pt' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='10' height='20'%3E%3Crect width='10' height='20' fill='red'/%3E%3C/svg%3E\">"
        let beside = try write("<style>\(square)</style><div style='height: 150pt'></div><div style='display: flex'>\(picture)<div>A<p style='\(before)'>B</p></div></div>").pdf
        XCTAssertTrue(try page(beside, 2).isColor(25, 2, 255, 0, 0) && page(beside, 2).isColor(25, 97, 255, 0, 0) && texts(beside).count == 3, "a picture beside a break")
        let centred = try write("<style>\(square)</style><div style='display: flex; align-items: center'><div style='height: 100pt; width: 50pt'></div><div><div style='height: 20pt; width: 20pt; \(before); \(red)'></div></div></div>").pdf
        XCTAssertTrue(try page(centred).isColor(60, 42, 255, 0, 0) && page(centred).isColor(60, 38, 255, 255, 255), "a break at a page top keeps the alignment")

        try pages("wrap-reverse: the first line shown is the last of the document", "<p>A</p><div style='display: flex; flex-wrap: wrap-reverse'><div style='width: 100%; \(before)'>B</div><div style='width: 100%'>C</div></div><p>D</p>", "A C", "B D")
        try pages("a table's first row has no break before it", "<style>p { margin: 0 }</style><div style='height: 150pt'></div><div style='display: flex'><table><tr style='\(before)'><td>A</td></tr></table><div style='height: 100pt'></div></div><p>D</p>", "", "A D")
        try pages("a positioned table is not clipped", "<table style='position: relative; overflow: hidden'><tr><td>A<div style='position: absolute; top: 250pt'>B</div></td></tr></table><p>D</p>", "A D", "B")
        let many = String(repeating: "<div style='display: flex; flex-direction: column'>", count: 5) + String(repeating: "<div><p>A</p><p style='\(before)'>B</p></div>", count: 1100) + String(repeating: "</div>", count: 5)
        let all = try order(many + "<p>END</p>")
        XCTAssertTrue(all.count == 1101 && all.last == "BEND", "more items with breaks than trials in nested containers: \(all.count)")

        // Clipped content takes no pages, and links to it still have a target; content that is not clipped keeps its own.
        let clipped = try order("<div style='height: 50pt; overflow: hidden'>\(lines)<p id='x'>X</p></div><p>D</p><a href='#x'>E</a>")
        XCTAssertTrue(clipped.count == 1 && clipped[0].contains("D") && clipped[0].contains("E"), "a clipped block: " + clipped.joined(separator: " | "))
        let tall = "<div style='height: 900pt'></div>"
        try pages("clipped items", "<div style='display: flex'><div style='height: 50pt; overflow: hidden'>A\(tall)</div></div><p>D</p>", "A D")
        try pages("a clipped absolute box", "<div style='position: relative; height: 50pt; overflow: hidden'>A<div style='position: absolute'>\(tall)B</div></div><p>D</p>", "A D")
        try pages("a clipped column item", "<div style='display: flex; flex-direction: column'><div style='max-height: 50pt; overflow: hidden'>A\(tall)</div><div>B</div></div>", "A B")
        XCTAssertEqual(try order("<div style='overflow: hidden'>A\(tall)</div>").count, 5, "an unclipped block keeps its pages")

        // Hostile input: places that differ between the trial and the final layout on every level.
        let start = Date()
        let long = (1...400).map { "l\($0)" }.joined(separator: "<br>")
        _ = try write(String(repeating: "<div style='display: flex; flex-direction: column; min-height: 300pt; justify-content: center'><div style='display: flex; margin: auto 0'>", count: 40) + "<div>\(long)<p style='\(before)'>B</p></div>")
        XCTAssertLessThan(Date().timeIntervalSince(start), 30, "nested containers with different places")
    }

    /// Phase 14b: several lines (flex-wrap, align-content), order and baseline alignment, on a 200pt square page.
    func testWrapsFlexLines() throws {
        let square = Self.square
        let red = "background: #f00", blue = "background: #00f", green = "background: #0f0"
        func at(_ pdf: [UInt8], _ x: Int, _ y: Int, _ r: Int, _ g: Int, _ b: Int) throws -> Bool { try page(pdf).isColor(x, y, r, g, b) }
        func redAt(_ pdf: [UInt8], _ x: Int, _ y: Int) throws -> Bool { try at(pdf, x, y, 255, 0, 0) }
        func blueAt(_ pdf: [UInt8], _ x: Int, _ y: Int) throws -> Bool { try at(pdf, x, y, 0, 0, 255) }
        func greenAt(_ pdf: [UInt8], _ x: Int, _ y: Int) throws -> Bool { try at(pdf, x, y, 0, 255, 0) }
        func whiteAt(_ pdf: [UInt8], _ x: Int, _ y: Int) throws -> Bool { try at(pdf, x, y, 255, 255, 255) }
        func flex(_ container: String, _ items: String) throws -> [UInt8] { try write("<style>\(square)</style><div style='display: flex; \(container)'>\(items)</div>").pdf }
        let three = "<div style='width: 80pt; height: 10pt; \(red)'></div><div style='width: 80pt; height: 10pt; \(blue)'></div><div style='width: 80pt; height: 10pt; \(green)'></div>"

        // Two items of 80pt fit the 200pt line, the third starts the next; without wrap all three shrink onto one.
        let wrapped = try flex("flex-wrap: wrap", three)
        XCTAssertTrue(try redAt(wrapped, 5, 5) && blueAt(wrapped, 85, 5) && whiteAt(wrapped, 165, 5) && greenAt(wrapped, 5, 15) && whiteAt(wrapped, 5, 25), "wrap")
        let single = try flex("", three)
        XCTAssertTrue(try greenAt(single, 195, 5) && whiteAt(single, 5, 15), "nowrap keeps one line")
        let gapped = try flex("flex-wrap: wrap; gap: 10pt 0", three)
        XCTAssertTrue(try whiteAt(gapped, 5, 15) && greenAt(gapped, 5, 25), "row-gap between lines")
        let reversed = try flex("flex-wrap: wrap-reverse", three)
        XCTAssertTrue(try greenAt(reversed, 5, 5) && redAt(reversed, 5, 15), "wrap-reverse stacks the lines upwards")

        // align-content shares a definite height among the lines; stretch (the default) grows them.
        let centered = try flex("flex-wrap: wrap; height: 100pt; align-content: center", three)
        XCTAssertTrue(try whiteAt(centered, 5, 35) && redAt(centered, 5, 45) && greenAt(centered, 5, 55) && whiteAt(centered, 5, 65), "align-content center")
        let between = try flex("flex-wrap: wrap; height: 100pt; align-content: space-between", three)
        XCTAssertTrue(try redAt(between, 5, 5) && whiteAt(between, 5, 50) && greenAt(between, 5, 95), "align-content space-between")
        let grown = try flex("flex-wrap: wrap; height: 100pt", "<div style='width: 80pt; \(red)'></div><div style='width: 80pt; \(blue)'></div><div style='width: 80pt; \(green)'></div>")
        XCTAssertTrue(try redAt(grown, 5, 45) && greenAt(grown, 5, 55) && greenAt(grown, 5, 98), "align-content stretch")
        let packedLow = try flex("flex-wrap: wrap-reverse; height: 100pt; align-content: flex-start", three)
        XCTAssertTrue(try redAt(packedLow, 5, 95) && greenAt(packedLow, 5, 85) && whiteAt(packedLow, 5, 50), "flex-start is the far side with wrap-reverse")
        let packedHigh = try flex("flex-wrap: wrap-reverse; height: 100pt; align-content: start", three)
        XCTAssertTrue(try greenAt(packedHigh, 5, 5) && redAt(packedHigh, 5, 15) && whiteAt(packedHigh, 5, 50), "start stays at the top with wrap-reverse")
        let alignedLow = try flex("flex-wrap: wrap-reverse; height: 40pt; align-items: flex-start; align-content: stretch", three)
        XCTAssertTrue(try redAt(alignedLow, 5, 38) && whiteAt(alignedLow, 5, 22) && greenAt(alignedLow, 5, 18), "align-items flex-start is the line's bottom with wrap-reverse")

        // Audit: start stays at the top of a line with wrap-reverse; align-content baseline falls back to start.
        let alignedHigh = try flex("flex-wrap: wrap-reverse; height: 40pt; align-items: start; align-content: stretch", three)
        XCTAssertTrue(try redAt(alignedHigh, 5, 25) && whiteAt(alignedHigh, 5, 38) && greenAt(alignedHigh, 5, 5), "align-items start stays at the line's top with wrap-reverse")
        let baselinePacked = try flex("flex-wrap: wrap-reverse; height: 100pt; align-content: baseline", three)
        XCTAssertTrue(try greenAt(baselinePacked, 5, 5) && redAt(baselinePacked, 5, 15) && whiteAt(baselinePacked, 5, 50), "align-content baseline is start")

        // Audit: with wrap-reverse the baseline-aligned items stand at the line's bottom (its cross start).
        let low = try page(write("<style>\(square) body { font-family: Helvetica }</style><div style='display: flex; flex-wrap: wrap-reverse; align-items: baseline'><div style='align-self: flex-start; width: 20pt; height: 60pt; \(red)'></div><div style='font-size: 10pt; color: #00f'>H</div></div>").pdf)
        let lowest = try XCTUnwrap((0..<80).last { y in (20..<80).contains { x in low.isColor(x, y, 0, 0, 255, 120) } })
        XCTAssertGreaterThan(lowest, 45, "baselines at the line's bottom with wrap-reverse")

        // Audit: a wrapping column's min-height wins over its max-height when it breaks the items into columns.
        let minimum = try flex("flex-direction: column; flex-wrap: wrap; min-height: 100pt; max-height: 50pt", "<div style='width: 40pt; height: 30pt; \(red)'></div><div style='width: 40pt; height: 30pt; \(blue)'></div><div style='width: 40pt; height: 30pt; \(green)'></div>")
        XCTAssertTrue(try redAt(minimum, 5, 5) && blueAt(minimum, 5, 45) && greenAt(minimum, 5, 75), "min-height wins over max-height in a wrapping column")

        // A column wraps where its height ends; the columns share the width.
        let columns = try flex("flex-direction: column; flex-wrap: wrap; height: 30pt", "<div style='width: 40pt; height: 20pt; \(red)'></div><div style='width: 40pt; height: 20pt; \(blue)'></div>")
        XCTAssertTrue(try redAt(columns, 5, 5) && whiteAt(columns, 5, 25) && whiteAt(columns, 50, 5) && blueAt(columns, 105, 5), "a column wraps")

        // A wrapping row is as narrow as its widest item in a shrink-to-fit box.
        let cell = try write("<style>\(square)</style><table style='width: 1pt'><tr><td><div style='display: flex; flex-wrap: wrap'>\(three)</div></td></tr></table>").pdf
        XCTAssertTrue(try (0..<40).contains { try blueAt(cell, 10, $0) } && !(0..<40).contains { try blueAt(cell, 100, $0) }, "a wrapping row's minimum width is its widest item's")

        // order moves the boxes; the reading order and the drawing order stay the document's.
        let ordered = try flex("", "<div style='order: 2; width: 20pt; height: 10pt; \(red)'></div><div style='order: 1; width: 20pt; height: 10pt; \(blue)'></div><div style='width: 20pt; height: 10pt; \(green)'></div>")
        XCTAssertTrue(try greenAt(ordered, 5, 5) && blueAt(ordered, 25, 5) && redAt(ordered, 45, 5), "order")
        let tree = try structure(write("<style>\(square)</style><div style='display: flex; gap: 20pt'><p style='order: 2'>Alpha</p><p style='order: 1'>Beta</p></div>").pdf).tree
        let alpha = try XCTUnwrap(tree.range(of: "Alpha")), beta = try XCTUnwrap(tree.range(of: "Beta"))
        XCTAssertLessThan(alpha.lowerBound, beta.lowerBound, "order keeps the reading order: " + tree)
        let drawn = inflatedStreams(ordered)
        let redFill = try XCTUnwrap(drawn.range(of: "1 0 0 rg")), blueFill = try XCTUnwrap(drawn.range(of: "0 0 1 rg"))
        XCTAssertLessThan(redFill.lowerBound, blueFill.lowerBound, "order keeps the drawing order of the document")

        // Baseline alignment: a big and a small letter stand on one baseline.
        let letters = try page(write("<style>\(square) body { font-family: Helvetica }</style><div style='display: flex; align-items: baseline'><div style='font-size: 40pt; color: #f00'>H</div><div style='font-size: 10pt; color: #00f'>H</div></div>").pdf)
        func bottom(_ ink: (Int, Int) -> Bool) -> Int? { (0..<80).last { y in (0..<120).contains { x in ink(x, y) } } }
        let redBottom = try XCTUnwrap(bottom { letters.isColor($0, $1, 255, 0, 0, 120) })
        let blueBottom = try XCTUnwrap(bottom { letters.isColor($0, $1, 0, 0, 255, 120) })
        XCTAssertLessThanOrEqual(abs(redBottom - blueBottom), 1, "baseline alignment")

        // Hostile input: many wrapping items, deep wrapping nests, huge gaps.
        let start = Date()
        let many = try write("<div style='display: flex; flex-wrap: wrap; gap: 1pt'>" + (0..<20000).map { "<i style='order: \($0 % 5); width: \($0 % 50 + 1)pt'>x</i>" }.joined() + "</div>")
        let nested = try write(String(repeating: "<div style='display: flex; flex-wrap: wrap; align-items: baseline'>", count: 200) + "<div>deep</div>")
        let huge = try write("<div style='display: flex; flex-wrap: wrap; flex-direction: column; height: 1e9pt; gap: 1e9pt; align-content: space-around'><div>a</div><div>b</div></div>")
        XCTAssertTrue(try !texts(many.pdf).isEmpty && texts(nested.pdf)[0].contains("deep") && !texts(huge.pdf).isEmpty && Date().timeIntervalSince(start) < 60,
                      "hostile wrapping input: \(Date().timeIntervalSince(start))")
    }

    private static let gridColors = ["#f00", "#00f", "#0f0", "#ff0", "#0ff", "#f0f"]

    private func gridItem(_ index: Int, _ style: String = "", _ content: String = "") -> String {
        "<div style='height: 10pt; background: \(Self.gridColors[index]); \(style)'>\(content)</div>"
    }

    /// The colour at a place as the index of its item, -1 for white.
    private func gridAt(_ page: Picture, _ x: Int, _ y: Int) -> Int {
        Self.gridColors.firstIndex { color in
            let parts = color.dropFirst().map { $0 == "f" ? 255 : 0 }
            return page.isColor(x, y, parts[0], parts[1], parts[2])
        } ?? -1
    }

    /// Phase 15: tracks, placement and alignment of grids, on a 200pt square page; the places are Chromium's.
    func testLaysOutGrids() throws {
        let item = { (index: Int, style: String) in self.gridItem(index, style) }
        func items(_ count: Int) -> String { (0..<count).map { gridItem($0) }.joined() }
        // Each case: the container, its items, and places with the item that shows there.
        func check(_ name: String, _ container: String, _ items: String, _ places: (Int, Int, Int)...) throws {
            let (pdf, result) = try write("<style>\(Self.square)</style><div style='display: grid; \(container)'>\(items)</div>")
            let page = try page(pdf)
            for (x, y, expected) in places { XCTAssertEqual(gridAt(page, x, y), expected, "grid, \(name): at \(x), \(y)") }
            XCTAssertTrue(result.warnings.isEmpty, "grid, \(name): nothing to report")
        }
        let wide = { (width: Int) in "<p style='margin: 0; width: \(width)pt'></p>" }

        try check("fixed and fr", "grid-template-columns: 40pt 1fr 3fr", items(4), (38, 5, 0), (42, 5, 1), (78, 5, 1), (82, 5, 2), (198, 5, 2), (38, 15, 3), (42, 15, -1))
        try check("gaps", "grid-template-columns: repeat(2, 1fr); gap: 10pt 20pt", items(3), (88, 5, 0), (100, 5, -1), (112, 5, 1), (5, 15, -1), (5, 25, 2))
        try check("percent and minmax", "grid-template-columns: 25% minmax(30pt, 60pt) minmax(0, 1fr)", items(3), (48, 5, 0), (52, 5, 1), (108, 5, 1), (112, 5, 2))
        try check("auto-fill keeps empty tracks", "grid-template-columns: repeat(auto-fill, minmax(45pt, 1fr))", items(2), (48, 5, 0), (98, 5, 1), (102, 5, -1))
        try check("auto-fit drops them", "grid-template-columns: repeat(auto-fit, minmax(45pt, 1fr))", items(2), (98, 5, 0), (102, 5, 1), (198, 5, 1))
        try check("lines and spans", "grid-template-columns: repeat(4, 50pt)", item(0, "grid-column: 2 / span 2") + item(1, "grid-column: -2 / -1; grid-row: 2") + item(2, "") + item(3, "grid-column: 1 / -1"),
                  (48, 5, -1), (52, 5, 0), (148, 5, 0), (152, 5, 2), (152, 15, 1), (5, 15, -1), (5, 25, 3), (198, 25, 3))
        let spans = item(0, "grid-column: span 2") + item(1, "grid-column: span 2") + item(2, "")
        try check("sparse", "grid-template-columns: repeat(3, 1fr)", spans, (190, 5, -1), (5, 15, 1), (190, 15, 2))
        try check("dense", "grid-template-columns: repeat(3, 1fr); grid-auto-flow: dense", spans, (190, 5, 2), (5, 15, 1), (190, 15, -1))
        try check("flow by columns", "grid-auto-flow: column; grid-template-rows: 20pt 20pt; grid-auto-columns: 30pt 40pt", items(4), (28, 5, 0), (28, 25, 1), (32, 5, 2), (68, 25, 3), (72, 5, -1))
        try check("areas", "grid-template: \"a a\" 20pt \"b c\" 30pt / 50pt 1fr", item(0, "grid-area: c; height: auto") + item(1, "grid-area: a; height: auto") + item(2, "grid-area: b; height: auto"),
                  (198, 18, 1), (48, 22, 2), (48, 48, 2), (52, 48, 0), (52, 52, -1))
        try check("named lines", "grid-template-columns: [left] 50pt [middle] 50pt [right middle] 100pt", item(0, "grid-column: middle / right") + item(1, "grid-column: middle 2"), (48, 5, -1), (52, 5, 0), (98, 5, 0), (102, 5, 1))
        try check("content sizes", "grid-template-columns: min-content auto 1fr", gridItem(0, "", wide(30)) + gridItem(1, "", wide(50)) + gridItem(2), (28, 5, 0), (32, 5, 1), (78, 5, 1), (82, 5, 2))
        try check("a span over content tracks", "grid-template-columns: auto auto; justify-content: start", item(0, "grid-column: span 2; width: 100pt") + gridItem(1, "", wide(20)) + gridItem(2),
                  (98, 5, 0), (58, 15, 1), (62, 15, 2), (98, 15, 2), (102, 15, -1))
        try check("justify-content", "grid-template-columns: 40pt 40pt; justify-content: space-between", items(2), (38, 5, 0), (42, 5, -1), (158, 5, -1), (162, 5, 1))
        try check("align-content", "height: 60pt; align-content: end", items(2), (5, 38, -1), (5, 42, 0), (5, 52, 1))
        try check("items in their areas", "grid-template-columns: 100pt 100pt; grid-auto-rows: 40pt; place-items: center end", item(0, "width: 20pt") + item(1, "width: 20pt; place-self: end start"),
                  (78, 20, -1), (82, 20, 0), (98, 12, -1), (98, 24, 0), (102, 28, -1), (102, 38, 1), (118, 38, 1), (122, 38, -1))
        try check("auto margins and percentages", "grid-template-columns: 100pt 100pt; grid-auto-rows: 40pt", item(0, "margin: auto; width: 20pt") + item(1, "width: 50%; height: 50%"),
                  (38, 20, -1), (50, 20, 0), (148, 18, 1), (152, 18, -1), (148, 22, -1))
        try check("rows of fr", "height: 90pt; grid-template-rows: auto 1fr 2fr", item(0, "height: 30pt") + item(1, "height: auto") + item(2, "height: auto"), (5, 28, 0), (5, 32, 1), (5, 48, 1), (5, 52, 2), (5, 88, 2))
        try check("order", "grid-template-columns: repeat(3, 1fr)", item(0, "order: 1") + item(1, "") + item(2, "order: -1"), (5, 5, 2), (100, 5, 1), (198, 5, 0))
        try check("order beyond 32 bits is not valid", "grid-template-columns: repeat(2, 1fr)", item(0, "order: 2147483648") + item(1, ""), (5, 5, 0), (198, 5, 1))

        // What fit-content() cannot take of a span goes to the other track, and a limit a span made is final.
        let blocks = String(repeating: "<i style='display: inline-block; width: 50pt; height: 5pt'></i>", count: 2)
        try check("a span over fit-content", "grid-template-columns: auto fit-content(20pt); justify-content: start", gridItem(0, "grid-column: span 2; line-height: 0", blocks) + gridItem(1) + gridItem(2),
                  (98, 5, 0), (102, 5, -1), (73, 15, 1), (77, 15, 2), (98, 15, 2), (102, 15, -1))

        // Text directly in the container is an item, read in the order of the document; inline-grid is as wide as its columns.
        let text = try texts(write("<style>\(Self.square)</style><div style='display: grid; grid-template-columns: 1fr 1fr'>Alpha<span style='order: -1'>Beta</span></div>").pdf)[0]
        XCTAssertTrue(text.contains("Alpha") && text.contains("Beta") && !text.trimmingCharacters(in: .whitespacesAndNewlines).contains("\n"), "text items of a grid: " + text)
        let cells = items(2).replacingOccurrences(of: "div", with: "span")
        let inline = try page(write("<style>\(Self.square)</style><div><span style='display: inline-grid; grid-template-columns: 30pt 20pt'>\(cells)</span></div>").pdf)
        let line = try XCTUnwrap((0..<40).first { gridAt(inline, 5, $0) == 0 })
        XCTAssertTrue(gridAt(inline, 32, line) == 1 && gridAt(inline, 48, line) == 1 && gridAt(inline, 52, line) == -1, "inline-grid")

        // A declaration that is not valid leaves the one before it.
        for invalid in ["50pt nonsense", "repeat(0, 1fr)", "minmax(1fr, 2pt)", "[a 50pt", "1fr / 1fr"] {
            try check("not valid: " + invalid, "grid-template-columns: " + invalid, items(2), (5, 5, 0), (198, 5, 0), (5, 15, 1))
        }
    }

    /// Phase 15: rows of a grid over page breaks, on a 200pt square page.
    func testBreaksGridsAcrossPages() throws {
        func grid(_ before: Int, _ container: String, _ items: String) throws -> [UInt8] {
            try write("<style>\(Self.square) p { margin: 0; font: 8pt/10pt Helvetica }</style><div style='height: \(before)pt'></div><div style='display: grid; \(container)'>\(items)</div>").pdf
        }
        func at(_ pdf: [UInt8], _ number: Int, _ x: Int, _ y: Int) throws -> Int { gridAt(try page(pdf, number), x, y) }
        let two = "grid-template-columns: 1fr 1fr"

        // A row that fits on the next page moves there whole; the next one follows it.
        let moved = try grid(170, two, gridItem(0, "height: 50pt") + gridItem(1, "height: auto") + gridItem(2))
        XCTAssertTrue(try at(moved, 1, 5, 190) == -1 && at(moved, 2, 5, 48) == 0 && at(moved, 2, 150, 48) == 1 && at(moved, 2, 5, 55) == 2, "a row moves whole")

        // A row higher than a page breaks inside its items and grows by what they move down; no line is lost.
        let lines = (0..<45).map { "<p>line\($0).</p>" }.joined()
        let broken = try grid(95, two, gridItem(0, "height: auto", lines) + gridItem(1, "height: auto") + gridItem(2))
        let all = try texts(broken)
        XCTAssertTrue((0..<45).allSatisfy { index in all.contains { $0.contains("line\(index).") } } && all.count == 3, "a row over three pages")
        let last = try page(broken, 3)
        XCTAssertTrue(try at(broken, 2, 150, 100) == 1 && (140..<200).contains { gridAt(last, 95, $0) == 2 }, "the item beside it and the next row")

        // An item over several rows breaks where they do; a picture-like one takes its rows along.
        let spanning = try grid(150, two, gridItem(0, "grid-row: span 2; height: auto") + gridItem(1, "height: 40pt") + gridItem(2, "height: 40pt"))
        XCTAssertTrue(try at(spanning, 1, 5, 195) == 0 && at(spanning, 1, 150, 185) == 1 && at(spanning, 2, 150, 5) == 2 && at(spanning, 2, 5, 35) == 0 && at(spanning, 2, 5, 45) == -1, "an item over two rows breaks between them")
        let kept = try grid(150, two, gridItem(0, "grid-row: span 2; height: 80pt; break-inside: avoid") + gridItem(1, "height: 40pt") + gridItem(2, "height: 40pt"))
        XCTAssertTrue(try at(kept, 1, 5, 160) == -1 && at(kept, 2, 5, 78) == 0 && at(kept, 2, 150, 78) == 2, "break-inside: avoid over two rows")

        // Forced breaks: of any item of a row, also the first.
        let forced = try grid(20, two, gridItem(0) + gridItem(1) + gridItem(2) + gridItem(3, "break-before: page"))
        XCTAssertTrue(try at(forced, 1, 5, 25) == 0 && at(forced, 1, 5, 35) == -1 && at(forced, 2, 5, 5) == 2 && at(forced, 2, 150, 5) == 3, "break-before in a row")
        let first = try grid(20, two, gridItem(0) + gridItem(1, "break-before: page"))
        XCTAssertTrue(try at(first, 1, 5, 25) == -1 && at(first, 2, 5, 5) == 0 && texts(first).count == 2, "break-before in the first row")
        let after = try grid(20, "", gridItem(0, "break-after: page") + gridItem(1))
        XCTAssertTrue(try at(after, 1, 5, 25) == 0 && at(after, 2, 5, 5) == 1, "break-after between rows")
    }

    func testResistsHostileGrids() throws {
        let start = Date()
        let many = (0..<20000).map { "<i style='grid-column: span \($0 % 7 + 1)'>x</i>" }.joined()
        XCTAssertTrue(try texts(write("<div style='display: grid; grid-auto-flow: dense; grid-template-columns: repeat(20, auto)'>\(many)</div>").pdf)[0].contains("x"), "many items")
        XCTAssertFalse(try texts(write("<div style='display: grid; grid-auto-flow: column; grid-auto-columns: 1fr'>" + String(repeating: "<i>x</i>", count: 20000) + "</div>").pdf).isEmpty, "many columns")
        XCTAssertTrue(try texts(write(String(repeating: "<div style='display: grid; grid-template-columns: auto 1fr'>", count: 200) + "<div>deep</div>").pdf)[0].contains("deep"), "nested grids")
        XCTAssertTrue(try texts(write(String(repeating: "<div style='display: grid'>", count: 100) + String(repeating: "<p>line</p>", count: 200)).pdf).count > 1, "nested grids over pages")

        // Whether the document is laid out; a refused one ends with the error for it.
        func lays(_ html: String) throws -> Bool {
            do { return try !texts(write(html).pdf).isEmpty } catch RegletError.validation { return false }
        }
        for style in [
            "grid-template-columns: repeat(999999999, 1e300fr)", "grid-template-columns: repeat(auto-fill, 0)", "grid-template-columns: repeat(auto-fit, minmax(0, 1fr)); gap: 1e9pt",
            "grid-auto-columns: 1e9%", "grid: \"\" / \"\"", "grid-template: \"a\" \"b\" \"]\" \"[\" / [ ", "grid-template-areas: \"a b\" \"b a\"",
            "grid-template-columns: repeat(2, repeat(2, 1fr)) [", "grid: auto-flow dense /",
        ] {
            _ = try lays("<div style='display: grid; \(style)'><i style='grid-area: a'>x</i><i style='grid-row: -999999999 / 999999999; grid-column: span 0'>y</i><i style='grid-area: 1 / 2 / 3 / 4 / 5'>z</i></div>")
        }

        // Too many pages, and a hundred million cells, as a table of as many.
        XCTAssertFalse(try lays("<div style='display: grid; grid-auto-rows: 1e9pt'><i style='grid-row: 9999'>x</i></div>"), "pages without end")
        XCTAssertFalse(try lays("<div style='display: grid'><i style='grid-area: 1 / 1 / 9999 / 9999'>x</i></div>"), "cells without end")
        XCTAssertLessThan(Date().timeIntervalSince(start), 60, "hostile grids")
    }

    func testReportsWhatItLeavesOut() throws {
        let result = try write("<span style='display: grid; grid-template-columns: subgrid'>a</span><div style='float: left'>f</div><span style='position: relative'>p</span><input>").result
        let messages = result.warnings.map(\.message).joined(separator: "; ")
        XCTAssertTrue(messages.contains("subgrid") && !messages.contains("float") && messages.contains("relatively positioned inline") && messages.contains("<input>"), messages)
        XCTAssertEqual(result.warnings.count, Set(result.warnings).count, "each warning once")
    }

    func testResistsHostileInput() throws {
        let deep = String(repeating: "<div style='margin: 1px; padding: 1px; border: 1px solid'>", count: 400) + "x"
        XCTAssertTrue(try texts(write(deep).pdf).joined().contains("x"), "deep nesting")
        for hostile in [
            "<p style='font-size: 1e308px; margin: -1e308px; width: 1e308px; line-height: 1e308'>x</p>",
            "<p style='width: -50px; padding: -3px; border-width: -2px; font: ; margin: auto auto auto auto auto'>x</p>",
            "<style>@page { size: 0 0; margin: 900cm } @page :first { margin: 0 } @page { @top-center { content: 'x' } }</style><p>x</p>",
            "<div style='height: 1e9px'></div><p>after</p>",
        ] {
            do { _ = try write(hostile) } catch RegletError.validation { /* Too many pages is a valid answer to a hostile size. */ }
        }

        var random = CssRandom(53)
        let pieces = ["<p>", "</p>", "<div style='", "'>", "</div>", "<ul><li>", "<br>", "margin:", "-1e9px", "auto;", "border:3px dashed red;",
                      "page-break-before:always;", "break-inside:avoid;", "height:900pt;", "<img src='data:image/png;base64,AAAA'>", "text", " ", "&amp;", "<b>", "</b>", "@page{size:a3}"]
        let start = Date()
        for _ in 0..<300 {
            var html = ""
            for _ in 0..<random.next(1, 60) { html += pieces[random.next(0, pieces.count)] }
            do { _ = try write(html) } catch RegletError.validation {}
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 120, "fuzzing stays fast")

        // Many pages of breaks: bounded and fast.
        XCTAssertEqual(try texts(write(String(repeating: "<p style='break-before: page'>x</p>", count: 2000)).pdf).count, 2000)
    }

    /// The findings of the audit of step 10a, each with the input that showed it.
    func testKeepsAuditCases() throws {
        // An empty element with an id after a forced break: its destination is on the new page.
        XCTAssertEqual(try texts(write("<p>a</p><div id='x' style='break-before: page'></div>").pdf).count, 2)

        // A JPEG header claiming 65535 × 65535 pixels is left out with a warning.
        let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x11, 0x08, 0xFF, 0xFF, 0xFF, 0xFF, 0x03, 0x01, 0x22, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01, 0xFF, 0xD9]
        let huge = try write("<img src='data:image/jpeg;base64,\(Data(jpeg).base64EncodedString())'>").result
        XCTAssertTrue(huge.warnings.contains { $0.message.contains("pixel limit") }, "huge image reported")

        // Nested percentages stay finite.
        let nested = String(repeating: "<div style='width: 100000%'>", count: 110) + "<div style='width: 50%; margin: 0 auto; background: red'>hello</div>"
        let rawPdf = String(decoding: try write(nested).pdf, as: Unicode.ASCII.self)
        XCTAssertFalse(rawPdf.contains(" nan") || rawPdf.contains(" inf") || rawPdf.contains("-inf"), "no NaN or Infinity in the PDF")

        // Many distinct warnings and many spans on one line stay linear.
        let start = Date()
        _ = try write((0..<40_000).map { "<i style='display:x\($0)'>a</i>" }.joined())
        _ = try write("<p style='white-space: nowrap'>" + (0..<40_000).map { "<span id='a\($0)'>a</span> " }.joined() + "</p>")
        XCTAssertLessThan(Date().timeIntervalSince(start), 60, "linear warnings and spans")

        // The first line is narrower by the text indent: the indent stays empty.
        let indent = try page(write("<style>\(Self.square) p { margin: 0; text-indent: 50pt; font-size: 10pt }</style><p>"
            + Array(repeating: "<span style='background: black'>aa</span>", count: 40).joined(separator: " ") + "</p>").pdf)
        XCTAssertTrue((0..<49).allSatisfy { !indent.isColor($0, 6, 0, 0, 0, 30) }, "the indent stays empty")

        // A link inside sup is raised with it.
        let sup = try page(write("<style>\(Self.square) p { margin: 0; font-size: 30pt; line-height: 60pt }</style><p>x<sup><a href='#n' style='background: black; color: black'>1</a></sup><span style='background: blue'>y</span></p>").pdf)
        let linkTop = try XCTUnwrap((0..<60).first { y in (0..<200).contains { sup.isColor($0, y, 0, 0, 0, 30) } })
        let blueTop = try XCTUnwrap((0..<60).first { y in (0..<200).contains { sup.isColor($0, y, 0, 0, 255, 30) } })
        XCTAssertLessThan(linkTop + 3, blueTop, "the link in sup stands higher")

        // The font shorthand with a numeric weight.
        XCTAssertTrue(try raw(write("<p style='font: 700 14px/1.4 Arial'>Bold</p>").pdf).contains("Helvetica-Bold"), "font: 700 is bold")

        // One auto margin never pushes a box off the paper.
        XCTAssertTrue(try page(write("<style>\(Self.square)</style><div style='width: 400pt; margin-left: auto; height: 10pt; background: red'></div>").pdf).isColor(2, 5, 255, 0, 0))

        // A later sibling's background does not cover earlier text: all backgrounds come first.
        let order = try page(write("<style>\(Self.square) p { margin: 0; font-size: 20pt }</style><p><span style='background: black'>Hello</span></p><div style='margin-top: -20pt; height: 20pt; background: yellow'></div>").pdf)
        XCTAssertTrue((0..<100).contains { order.isColor($0, 10, 0, 0, 0, 30) }, "the inline background stays visible over the later block")

        // Each list item's marker is drawn, also when an item starts with another list.
        let markers = try texts(write("<ol><li><ol><li>x</li></ol></li></ol>").pdf)[0]
        XCTAssertEqual(count(markers, "1."), 2, markers)

        // A transparent border keeps its room.
        let transparent = try page(write("<style>\(Self.square)</style><div style='border: 20pt solid transparent; height: 10pt; background: red'></div>").pdf)
        XCTAssertTrue(transparent.isColor(10, 30, 255, 0, 0) && transparent.isColor(30, 30, 255, 0, 0), "background under a transparent border")
        let shifted = try page(write("<style>\(Self.square)</style><div style='border: 20pt solid transparent'><div style='height: 10pt; background: blue'></div></div>").pdf)
        XCTAssertTrue(shifted.isColor(30, 25, 0, 0, 255) && shifted.isColor(10, 25, 255, 255, 255), "content inside the transparent border")

        // A picture taller than the page area fits it.
        let tall = try write("<style>\(Self.square)</style><img style='display: block; height: 2000px' src='data:image/png;base64,\(redPng())'>").pdf
        XCTAssertTrue(try texts(tall).count == 1 && page(tall).isColor(5, 195, 255, 0, 0), "a tall picture is scaled to the page")

        // Word spacing: the text of the runs after widened spaces is there.
        let spaced = try texts(write("<p style='word-spacing: 20px'>a b c</p>").pdf)[0]
        XCTAssertTrue(spaced.contains("a") && spaced.contains("c"), "word spacing text")
    }
}

extension CssChecks {
    private func ink(_ picture: Picture, _ r: Int, _ g: Int, _ b: Int, x: Range<Int>, y: Int) -> [Int] {
        x.filter { picture.isColor($0, y, r, g, b) }
    }

    /// Step 10b: tables in the separated and the collapsing model, widths, spans, alignment and captions.
    func testLaysOutTables() throws {
        let cell = "padding: 0; height: 20pt"
        let square = "@page { size: 200pt 200pt; margin: 0 } body { margin: 0 }"

        // Separated: the spacing stands around every cell; widths as given.
        let separated = try page(write("<style>\(square)</style><table style='border-spacing: 10pt'><tr>"
            + "<td style='\(cell); width: 50pt; background: red'></td><td style='\(cell); width: 30pt; background: blue'></td></tr></table>").pdf)
        XCTAssertTrue(separated.isColor(5, 20, 255, 255, 255) && separated.isColor(12, 20, 255, 0, 0) && separated.isColor(58, 20, 255, 0, 0), "first cell from 10 to 60")
        XCTAssertTrue(separated.isColor(65, 20, 255, 255, 255) && separated.isColor(72, 20, 0, 0, 255), "second cell from 70")
        XCTAssertTrue(separated.isColor(98, 20, 0, 0, 255) && separated.isColor(103, 20, 255, 255, 255), "second cell to 100")
        XCTAssertTrue(separated.isColor(30, 8, 255, 255, 255) && separated.isColor(30, 12, 255, 0, 0) && separated.isColor(30, 32, 255, 255, 255), "cells from 10 to 30 down")

        // Collapsing: the wider border wins the shared edge, centred on the grid line (1 + 50 + 1 + 3 = 55).
        let collapsed = try page(write("<style>\(square)</style><table style='border-collapse: collapse'><tr>"
            + "<td style='\(cell); width: 50pt; border: 2pt solid red'></td><td style='\(cell); width: 50pt; border: 2pt solid red; border-left: 6pt solid black'></td></tr></table>").pdf)
        XCTAssertTrue(collapsed.isColor(53, 10, 0, 0, 0) && collapsed.isColor(57, 10, 0, 0, 0) && !collapsed.isColor(50, 10, 0, 0, 0, 30), "the wider border wins")
        XCTAssertTrue(collapsed.isColor(0, 10, 255, 0, 0) && collapsed.isColor(30, 0, 255, 0, 0), "outer borders red")

        // A hidden border hides the edge it meets.
        let hidden = try page(write("<style>\(square)</style><table style='border-collapse: collapse'><tr>"
            + "<td style='\(cell); width: 50pt; border: 4pt solid black; border-right-style: hidden'></td><td style='\(cell); width: 50pt; border: 4pt solid black'></td></tr></table>").pdf)
        XCTAssertTrue(!hidden.isColor(52, 12, 0, 0, 0, 30) && hidden.isColor(30, 1, 0, 0, 0, 30), "hidden wins the shared edge")

        // Automatic widths: a long text takes the room a short one does not need; a percentage is kept.
        let words = Array(repeating: "word", count: 30).joined(separator: " ")
        let auto = try page(write("<style>\(square) table { width: 100%; border-spacing: 0 } td { padding: 0 }</style><table><tr>"
            + "<td style='background: red'>a</td><td>\(words)</td></tr></table>").pdf)
        let red = ink(auto, 255, 0, 0, x: 0..<200, y: 5).count
        XCTAssertTrue(red > 0 && red < 40, "the short column stays narrow: \(red)")
        let percent = try page(write("<style>\(square) table { width: 200pt; border-spacing: 0 } td { padding: 0; height: 10pt }</style><table><tr>"
            + "<td style='width: 25%; background: red'></td><td>\(words)</td></tr></table>").pdf)
        XCTAssertTrue(percent.isColor(48, 5, 255, 0, 0) && !percent.isColor(53, 5, 255, 0, 0), "25 % of 200 pt")

        // Fixed layout: the first row decides, the other columns share what is left.
        let fixedLayout = try page(write("<style>\(square) table { table-layout: fixed; width: 200pt; border-spacing: 0 } td { padding: 0; height: 10pt }</style><table><tr>"
            + "<td style='width: 50pt; background: red'></td><td style='background: blue'></td><td style='background: lime'></td></tr>"
            + "<tr><td></td><td>" + String(repeating: "W", count: 200) + "</td><td></td></tr></table>").pdf)
        XCTAssertTrue(fixedLayout.isColor(48, 5, 255, 0, 0) && fixedLayout.isColor(52, 5, 0, 0, 255) && fixedLayout.isColor(130, 5, 0, 255, 0), "fixed: 50, 75, 75")

        // Spans: a cell over two rows covers both, one over two columns both columns; cells without a row share one.
        let spans = try page(write("<style>\(square) table { border-spacing: 0 } td { padding: 0; height: 20pt; width: 40pt }</style><table>"
            + "<tr><td rowspan='2' style='background: red'></td><td></td><td></td></tr><tr><td colspan='2' style='background: blue'></td></tr></table>").pdf)
        XCTAssertTrue(spans.isColor(20, 35, 255, 0, 0) && spans.isColor(50, 35, 0, 0, 255), "rowspan")
        XCTAssertTrue(spans.isColor(110, 35, 0, 0, 255) && spans.isColor(50, 10, 255, 255, 255), "colspan")
        let anonymous = try page(write("<style>\(square)</style><table style='border-spacing: 0'><td style='padding: 0; width: 20pt; height: 10pt; background: red'></td>"
            + "<td style='padding: 0; width: 20pt; height: 10pt; background: blue'></td></table>").pdf)
        XCTAssertTrue(anonymous.isColor(5, 5, 255, 0, 0) && anonymous.isColor(25, 5, 0, 0, 255), "cells without a row share an anonymous one")

        // Vertical alignment: middle by default, bottom on request.
        let aligned = try page(write("<style>\(square) table { border-spacing: 0 } td { padding: 0; width: 45pt } span { background: black; color: black; font-size: 10pt }</style><table><tr>"
            + "<td style='height: 90pt'></td><td><span>m</span></td><td style='vertical-align: bottom'><span>b</span></td><td style='vertical-align: top'><span>t</span></td></tr></table>").pdf)
        func inkTop(_ left: Int) -> Int {
            (left..<(left + 30)).compactMap { x in (0..<100).first { aligned.isColor(x + 2, $0, 0, 0, 0, 30) } }.min() ?? -1
        }
        let (middle, bottom, top) = (inkTop(45), inkTop(90), inkTop(135))
        XCTAssertTrue(top >= 0 && top < 5 && middle > 35 && middle < 50 && bottom > 75, "top \(top), middle \(middle), bottom \(bottom)")

        // A cell spanning two rows stands in the middle of both.
        let spanned = try page(write("<style>\(square) table { border-spacing: 0 } td { padding: 0; width: 40pt } span { background: black; color: black; font-size: 10pt }</style><table>"
            + "<tr><td rowspan='2'><span>m</span></td><td style='height: 40pt'></td></tr><tr><td style='height: 40pt'></td></tr></table>").pdf)
        let spannedTop = (0..<80).first { y in (0..<40).contains { spanned.isColor($0, y, 0, 0, 0, 30) } } ?? -1
        XCTAssertTrue(spannedTop > 30 && spannedTop < 40, "rowspan cell in the middle: \(spannedTop)")

        // Captions above and below; empty cells hidden on request; the border attribute draws grey borders.
        let captions = try texts(write("<table><caption>Above</caption><tr><td>Cell</td></tr></table><table style='caption-side: bottom'><caption>Below</caption><tr><td>Second</td></tr></table>").pdf)[0]
        let above = try XCTUnwrap(captions.range(of: "Above")).lowerBound, cellText = try XCTUnwrap(captions.range(of: "Cell")).lowerBound
        let second = try XCTUnwrap(captions.range(of: "Second")).lowerBound, below = try XCTUnwrap(captions.range(of: "Below")).lowerBound
        XCTAssertTrue(above < cellText && second < below, captions)
        let empty = try page(write("<style>\(square) td { width: 40pt; height: 20pt; background: red }</style><table style='empty-cells: hide'><tr><td></td><td>x</td></tr></table>").pdf)
        XCTAssertTrue(!empty.isColor(20, 12, 255, 0, 0) && !ink(empty, 255, 0, 0, x: 40..<100, y: 12).isEmpty, "empty cell not drawn")
        let attributes = try page(write("<style>\(square)</style><table border='1' cellpadding='10' cellspacing='0'><tr><td>x</td></tr></table>").pdf)
        XCTAssertTrue((0..<20).contains { attributes.isColor($0, 15, 128, 128, 128, 40) }, "border attribute draws grey")

        // Rows, groups and columns paint under the cells; a nested table is measured with its content.
        let layers = try page(write("<style>\(square) table { border-spacing: 0 } td { padding: 0; width: 40pt; height: 20pt }</style><table><col style='background: lime'><col>"
            + "<tr style='background: blue'><td></td><td></td></tr><tr><td></td><td style='background: red'></td></tr></table>").pdf)
        XCTAssertTrue(layers.isColor(20, 10, 0, 0, 255) && layers.isColor(20, 30, 0, 255, 0), "row over column")
        XCTAssertTrue(layers.isColor(60, 30, 255, 0, 0) && layers.isColor(60, 10, 0, 0, 255), "cell and row")
        let nested = try texts(write("<table><tr><td><table><tr><td>inner one</td><td>inner two</td></tr></table></td><td>outer</td></tr></table>").pdf)[0]
        XCTAssertTrue(nested.contains("inner one inner two outer"), "nested table on one line: \(nested)")
    }

    /// Step 10b over pages: rows move whole, the header repeats, the first row takes the header with it.
    func testBreaksTablesOverPages() throws {
        let rows = (1...60).map { "<tr><td>Row \($0)</td><td>\($0 % 7 == 0 ? "two<br>lines" : "one")</td></tr>" }.joined()
        let html = "<style>@page { size: 200pt 200pt; margin: 0 } body { margin: 0; font-size: 10pt }</style>"
            + "<table><thead><tr><th>Head</th><th>Note</th></tr></thead><tbody>" + rows + "</tbody></table>"
        let pages = try texts(write(html).pdf)
        XCTAssertGreaterThan(pages.count, 3)
        XCTAssertTrue(pages.allSatisfy { $0.contains("Head") }, "the header on every page")
        let seen = pages.joined(separator: "\n")
        for i in 1...60 {
            let matches = try NSRegularExpression(pattern: "Row \(i)(?![0-9])").numberOfMatches(in: seen, range: NSRange(seen.startIndex..., in: seen))
            XCTAssertEqual(matches, 1, "row \(i) once")
        }
        XCTAssertTrue(pages.allSatisfy { count($0, "two") == count($0, "lines") }, "a row of two lines stays on one page")

        // A row that fits moves whole.
        let moved = try write("<style>@page { size: 200pt 200pt; margin: 0 } body { margin: 0 }</style><div style='height: 170pt'></div>"
            + "<table style='border-spacing: 0'><tr><td style='height: 50pt; background: red; padding: 0; width: 50pt'></td></tr></table>").pdf
        XCTAssertTrue(try page(moved, 1).isColor(20, 185, 255, 255, 255) && page(moved, 2).isColor(20, 20, 255, 0, 0), "the row moves to the next page")

        // A header with room for itself only goes along with the first row.
        let lonely = try texts(write("<style>@page { size: 200pt 200pt; margin: 0 } body { margin: 0; font-size: 10pt }</style><div style='height: 175pt'></div>"
            + "<table><thead><tr><th>Head</th></tr></thead><tbody><tr><td>First</td></tr></tbody></table>").pdf)
        XCTAssertTrue(lonely.count == 2 && !lonely[0].contains("Head") && lonely[1].contains("Head"), lonely.joined(separator: " | "))

        // A row taller than a page breaks inside its cells.
        let tall = try texts(write("<style>@page { size: 200pt 200pt; margin: 0 }</style><table><tr><td>" + (1...40).map { "Line \($0)" }.joined(separator: "<br>") + "</td></tr></table>").pdf)
        XCTAssertTrue(tall.count >= 2 && count(tall.joined(), "Line ") == 40, "a tall row breaks")
    }

    func testResistsHostileTables() throws {
        for hostile in [
            "<table>" + String(repeating: "<tr><td colspan='5000' rowspan='0'>x</td><td rowspan='99999'>y</td></tr>", count: 50) + "</table>",
            String(repeating: "<table><tr><td>", count: 60) + "deep",
            "<table style='width: -5px; border-spacing: -3px 1e9px; table-layout: fixed'><col span='0'><col span='99999' style='width: 1e9px'><tr><td style='width: 300%'>a</td></tr></table>",
            "<table><caption><table><caption>x</caption></table></caption><tfoot><tr><td>f</td></tr></tfoot><thead><tr><td>h</td></tr></thead></table>",
            "<tr><td>outside</td></tr><td>cell</td><caption>c</caption>",
            "<table border='999999999' cellpadding='-4' cellspacing='abc'><tr><td nowrap valign='middle' align='right'>x</td></tr></table>",
        ] {
            do { _ = try write(hostile) } catch RegletError.validation { /* A table too large is a valid answer. */ }
        }

        var random = CssRandom(77)
        let pieces = ["<table>", "</table>", "<tr>", "</tr>", "<td>", "</td>", "<th>", "<thead>", "</thead>", "<tbody>", "<tfoot>", "<caption>",
                      "<td rowspan='3'>", "<td colspan='4'>", "<col span='2'>", "<colgroup>", "text", " ", "<p>", "</p>", "<div style='height: 300pt'>", "</div>",
                      "<table style='border-collapse: collapse; border: 3px double red'>", "<td style='vertical-align: middle; height: 50pt'>"]
        var start = Date()
        for _ in 0..<300 {
            var html = ""
            for _ in 0..<random.next(1, 80) { html += pieces[random.next(0, pieces.count)] }
            do { _ = try write(html) } catch RegletError.validation {}
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 120, "table fuzzing stays fast")

        // Nested tables whose cells are aligned in the middle: each level is not laid out again for every level around it.
        start = Date()
        _ = try write(String(repeating: "<table><tr><td>x<br>y</td><td>", count: 40) + "deep")
        _ = try write(String(repeating: "<table><tr><td>" + (0..<20).map(String.init).joined(separator: "<br>") + "</td><td>", count: 40) + "deep")
        _ = try write("<style>@page { size: 200pt 200pt; margin: 0 }</style>" + String(repeating: "<table><tr><td><div style='height: 150pt'></div></td></tr><tr><td>", count: 30) + "deep")
        XCTAssertLessThan(Date().timeIntervalSince(start), 60, "nested tables stay fast")

        // A large table stays fast.
        start = Date()
        let big = "<table>" + (0..<3000).map { "<tr><td>\($0)</td><td>Name \($0)</td><td>\($0 * 3)</td></tr>" }.joined() + "</table>"
        XCTAssertGreaterThan(try texts(write(big).pdf).count, 10)
        XCTAssertLessThan(Date().timeIntervalSince(start), 60, "3000 rows")
    }
}

extension CssChecks {
    /// The findings of the audit of step 10b, each with the input that showed it.
    func testLaysOutFloats() throws {
        let square = Self.square
        let black = "background: black; color: black"

        // A left float: the text stands to its right, then under it once it ends.
        let left = try page(write("<style>\(square) p { margin: 0; font-size: 10pt; line-height: 10pt } span { \(black) }</style>"
            + "<p><span style='float: left; display: block; width: 50pt; height: 30pt; \(black)'></span><span>x</span><br><span>x</span><br><span>x</span><br><span>x</span></p>").pdf)
        XCTAssertTrue(left.isColor(25, 15, 0, 0, 0) && !left.isColor(25, 35, 0, 0, 0, 30), "the float stands at the top left")
        XCTAssertTrue((50..<62).contains { left.isColor($0, 5, 0, 0, 0, 60) }, "the first line beside the float")
        XCTAssertTrue((0..<10).contains { left.isColor($0, 35, 0, 0, 0, 60) }, "the fourth line under the float")

        // A right float stands at the right edge; clear moves a block below it.
        let right = try page(write("<style>\(square)</style><div style='float: right; width: 40pt; height: 40pt; \(black)'></div><div style='clear: right; height: 10pt; \(black)'></div>").pdf)
        XCTAssertTrue(right.isColor(180, 20, 0, 0, 0) && !right.isColor(150, 20, 0, 0, 0), "a right float")
        XCTAssertTrue(right.isColor(10, 45, 0, 0, 0) && !right.isColor(10, 20, 0, 0, 0), "clear moves below it")

        // A box with its own context stands beside the float; a context holds its floats.
        let beside = try page(write("<style>\(square)</style><div style='float: left; width: 50pt; height: 50pt; background: red'></div><div style='overflow: hidden; height: 20pt; \(black)'></div>").pdf)
        XCTAssertTrue(beside.isColor(100, 10, 0, 0, 0) && beside.isColor(25, 10, 255, 0, 0), "a box with overflow hidden stands beside the float")
        let holds = try page(write("<style>\(square)</style><div style='display: flow-root; \(black)'><div style='float: left; width: 30pt; height: 60pt; background: red'></div></div>").pdf)
        XCTAssertTrue(holds.isColor(100, 50, 0, 0, 0), "flow-root holds its float")
        let spills = try page(write("<style>\(square)</style><div style='\(black)'><div style='float: left; width: 30pt; height: 60pt; background: red'></div></div>").pdf)
        XCTAssertFalse(spills.isColor(100, 50, 0, 0, 0), "a plain block does not hold its float")

        // Floats stack beside each other and paint above the backgrounds of the flow.
        let two = try page(write("<style>\(square)</style><div style='float: left; width: 30pt; height: 30pt; background: red'></div><div style='float: left; width: 30pt; height: 30pt; background: blue'></div><div style='height: 50pt; background: lime'></div>").pdf)
        XCTAssertTrue(two.isColor(15, 15, 255, 0, 0) && two.isColor(45, 15, 0, 0, 255) && two.isColor(100, 15, 0, 255, 0), "floats side by side, above the flow")

        // An inline-block stands on the line; a shrink-to-fit inline-block is as wide as its content.
        let inline = try page(write("<style>\(square) p { margin: 0; font-size: 10pt }</style><p>ab<span style='display: inline-block; width: 30pt; height: 20pt; \(black)'></span>cd</p>").pdf)
        let inlineLeft = (0..<200).first { inline.isColor($0, 15, 0, 0, 0) } ?? -1
        XCTAssertTrue(inlineLeft > 5 && inlineLeft < 20 && inline.isColor(inlineLeft + 28, 15, 0, 0, 0) && !inline.isColor(inlineLeft + 33, 15, 0, 0, 0), "an inline-block on the line: \(inlineLeft)")
        let words = try texts(write("<p>one <span style='display: inline-block'>two</span> three</p>").pdf)
        XCTAssertTrue(words[0].contains("one") && words[0].contains("two") && words[0].contains("three"), "inline-block text on the line")

        // An inline table stands on the line between the words.
        let inlineTable = try texts(write("<div>before <table style='display: inline-table'><tr><td>cell</td></tr></table> after</div>").pdf)[0]
        XCTAssertTrue(inlineTable.contains("before") && !inlineTable.contains("before\ncell"), "inline table: \(inlineTable)")
        let tableLine = try page(write("<style>\(square) p { margin: 0 }</style><p><span style='\(black)'>xx</span><span style='display: inline-table; border-spacing: 0'><span style='display: table-cell; width: 20pt; height: 20pt; \(black)'></span></span></p>").pdf)
        let tableX = (0..<200).first { tableLine.isColor($0, 3, 0, 0, 0) } ?? -1
        XCTAssertTrue(tableX > 5 && tableX < 30, "inline table beside the text: \(tableX)")

        // align on img and table floats; br clear moves below the floats.
        let aligned = try page(write("<style>\(square)</style><table align='right' style='border-spacing: 0'><tr><td style='padding: 0; width: 40pt; height: 40pt; \(black)'></td></tr></table><p style='margin: 0'>x<br clear='all'><span style='display: inline-block; width: 10pt; height: 10pt; \(black)'></span></p>").pdf)
        XCTAssertTrue(aligned.isColor(180, 20, 0, 0, 0) && aligned.isColor(5, 45, 0, 0, 0) && !aligned.isColor(5, 30, 0, 0, 0, 60), "table align right floats; br clear")

        // A float between paragraphs stands at the top of the next one; the margins between them do not add up.
        let between = try page(write("<style>\(square) p { margin: 20pt 0; height: 10pt; \(black) }</style><p></p><div style='float: right; width: 20pt; height: 20pt; background: red'></div><p></p>").pdf)
        XCTAssertTrue(between.isColor(10, 55, 0, 0, 0) && !between.isColor(10, 65, 0, 0, 0) && between.isColor(190, 55, 255, 0, 0) && !between.isColor(190, 45, 255, 0, 0), "a float between paragraphs")

        // A line breaks after a hyphen between letters.
        let hyphen = try texts(write("<style>@page { size: 75pt 200pt; margin: 0 } body { margin: 0; font-size: 10pt }</style><p>aaaa bbbbbbb-ccccccc</p>").pdf)[0]
        XCTAssertTrue(hyphen.contains("bbbbbbb-\nccccccc") || hyphen.contains("bbbbbbb-\r\nccccccc"), "break after a hyphen: \(hyphen)")

        // A float that does not fit on the page moves to the next one.
        let paged = try write("<style>\(square)</style><div style='height: 150pt'></div><div style='float: left; width: 50pt; height: 100pt; \(black)'></div>").pdf
        XCTAssertTrue(try texts(paged).count == 2 && page(paged, 2).isColor(25, 50, 0, 0, 0), "a float moves to the next page")
    }

    func testKeepsFloatAuditCases() throws {
        let square = Self.square
        let black = "background: black; color: black"

        // An outside marker waits for the item's first line, not for a line inside a float before it.
        let marker = try page(write("<style>\(square) ul { margin: 0; padding-left: 20pt; font-size: 10pt; line-height: 10pt }</style><ul><li><div style='float: left; padding-top: 60pt; width: 60pt'>Float</div>Text</li></ul>").pdf)
        func bullet(_ top: Int) -> Bool { (0..<20).contains { x in (top..<top + 10).contains { marker.isColor(x, $0, 0, 0, 0, 60) } } }
        XCTAssertTrue(bullet(0) && !bullet(60), "the marker beside the text, not in the float")

        // An inside marker does not go into the measurement of an inline-block.
        let inside = try page(write("<style>\(square) ul { margin: 0; padding: 0; font-size: 10pt; line-height: 10pt }</style><ul style='list-style-position: inside'><li><span style='display: inline-block'>abc def</span> text</li></ul><div style='height: 5pt; \(black)'></div>").pdf)
        XCTAssertTrue(inside.isColor(100, 12, 0, 0, 0) && !inside.isColor(100, 22, 0, 0, 0), "an inside marker and an inline-block: one line")

        // Anchors alone beside a float take no room.
        let anchors = try page(write("<style>\(square) p { margin: 0; font-size: 10pt; line-height: 10pt }</style><div style='float: left; width: 50pt; height: 100pt'></div><p><a name='x'></a></p><p style='\(black)'>after</p>").pdf)
        XCTAssertTrue(anchors.isColor(100, 3, 0, 0, 0), "anchors alone beside a float")

        // A table restarted on the next page takes the room there, no longer beside the float.
        let rows = String(repeating: "<tr><td style='padding: 0; height: 20pt; width: 150pt; \(black)'></td></tr>", count: 6)
        let restarted = try write("<style>\(square)</style><div style='height: 140pt'></div><div style='float: left; width: 100pt; height: 50pt'></div><table style='break-inside: avoid; border-spacing: 0'>\(rows)</table>").pdf
        XCTAssertTrue(try page(restarted, 2).isColor(10, 10, 0, 0, 0), "a restarted table takes the room of its new page")
    }

    func testPositionsBoxes() throws {
        let square = Self.square
        let black = "background: black; color: black"

        // An absolute box stands against its relatively positioned containing block and takes no room in the flow.
        let absolute = try page(write("<style>\(square)</style><div style='position: relative; height: 100pt; margin: 20pt'><div style='position: absolute; right: 10pt; bottom: 10pt; width: 30pt; height: 30pt; \(black)'></div></div><div style='height: 10pt; background: red'></div>").pdf)
        XCTAssertTrue(absolute.isColor(155, 105, 0, 0, 0) && !absolute.isColor(125, 105, 0, 0, 0) && !absolute.isColor(155, 75, 0, 0, 0), "absolute against its containing block")
        XCTAssertTrue(absolute.isColor(100, 145, 255, 0, 0), "an absolute box takes no room")

        // Without a positioned ancestor it stands against the first page; left and right give its width.
        let onPage = try page(write("<style>\(square)</style><div style='height: 50pt'></div><div style='position: absolute; top: 100pt; left: 20pt; right: 20pt; height: 10pt; \(black)'></div>").pdf)
        XCTAssertTrue(onPage.isColor(25, 105, 0, 0, 0) && onPage.isColor(175, 105, 0, 0, 0) && !onPage.isColor(15, 105, 0, 0, 0) && !onPage.isColor(185, 105, 0, 0, 0), "against the page, width from left and right")

        // Without insets it stays at its static position; shrink-to-fit without a width.
        let stat = try page(write("<style>\(square) p { margin: 0; height: 40pt }</style><p></p><div style='position: absolute; \(black)'>xx</div><p style='background: red; height: 10pt'></p>").pdf)
        XCTAssertTrue(stat.isColor(2, 45, 0, 0, 0, 40) && !stat.isColor(100, 45, 0, 0, 0, 40), "static position, shrink-to-fit")

        // A relatively positioned box moves after the layout; the flow does not.
        let relative = try page(write("<style>\(square) div { height: 20pt }</style><div style='position: relative; left: 50pt; top: 30pt; width: 20pt; \(black)'></div><div style='background: red; width: 20pt'></div>").pdf)
        XCTAssertTrue(relative.isColor(60, 40, 0, 0, 0) && !relative.isColor(10, 10, 0, 0, 0) && relative.isColor(10, 30, 255, 0, 0), "relative offset")

        // z-index: higher in front, negative behind the flow; tree order for equal ones.
        let stacked = try page(write("<style>\(square) i { position: absolute; top: 0; width: 50pt; height: 50pt }</style><div style='height: 100pt; background: lime'></div>"
            + "<i style='left: 0; background: red; z-index: 2'></i><i style='left: 25pt; background: blue; z-index: 1'></i><i style='left: 100pt; background: black; z-index: -1'></i>").pdf)
        XCTAssertTrue(stacked.isColor(40, 10, 255, 0, 0) && stacked.isColor(60, 10, 0, 0, 255) && stacked.isColor(120, 10, 0, 255, 0), "z-index order")

        // overflow hidden clips to the padding box; an absolute box inside a relative clipping box is clipped too.
        let clipped = try page(write("<style>\(square)</style><div style='overflow: hidden; height: 20pt'><div style='height: 60pt; \(black)'></div></div>"
            + "<div style='position: relative; overflow: hidden; height: 20pt; margin-top: 30pt'><div style='position: absolute; top: 0; width: 20pt; height: 80pt; \(black)'></div></div>").pdf)
        XCTAssertTrue(clipped.isColor(100, 10, 0, 0, 0) && !clipped.isColor(100, 30, 0, 0, 0) && clipped.isColor(10, 60, 0, 0, 0) && !clipped.isColor(10, 80, 0, 0, 0), "overflow hidden clips")

        // A fixed box stands on every page.
        let fixedPdf = try write("<style>\(square)</style><div style='position: fixed; top: 0; right: 0; width: 20pt; height: 20pt; \(black)'></div><div style='height: 500pt'></div>").pdf
        XCTAssertTrue(try texts(fixedPdf).count == 3 && (1...3).allSatisfy { (try? page(fixedPdf, $0).isColor(190, 10, 0, 0, 0)) == true }, "fixed on every page")

        // A link in a relatively positioned box moves with it.
        let linked = raw(try write("<style>\(square) p { margin: 0 }</style><p style='position: relative; left: 100pt'><a href='https://example.com/'>x</a></p>").pdf)
        let x1 = linked.range(of: #"/Rect\s*\[\s*([\d.]+)"#, options: .regularExpression).map { String(linked[$0]) } ?? ""
        let value = Double(x1.split(whereSeparator: { $0 == "[" || $0 == " " }).last ?? "") ?? 0
        XCTAssertTrue(value >= 99, "a link moves with its box: \(x1)")
    }

    func testKeepsPositioningAuditCases() throws {
        let square = Self.square
        let black = "background: black; color: black"

        // A fixed box inside a fixed box: both on every page.
        let nested = try write("<style>\(square)</style><div style='position: fixed; top: 0; left: 0; width: 20pt; height: 20pt; \(black)'><div style='position: fixed; top: 0; right: 0; width: 20pt; height: 20pt; \(black)'></div></div><div style='height: 300pt'></div>").pdf
        for n in 1...2 {
            let picture = try page(nested, n)
            XCTAssertTrue(picture.isColor(10, 10, 0, 0, 0) && picture.isColor(190, 10, 0, 0, 0), "a fixed box inside a fixed box, page \(n)")
        }

        // Percentage heights against the containing block.
        let percent = try page(write("<style>\(square)</style><div style='position: relative; height: 100pt'><div style='position: absolute; top: 0; left: 0; width: 50%; height: 50%; \(black)'></div></div>").pdf)
        XCTAssertTrue(percent.isColor(50, 45, 0, 0, 0) && !percent.isColor(50, 55, 0, 0, 0) && !percent.isColor(110, 20, 0, 0, 0), "percentage height of an absolute box")

        // Auto margins centre an absolute box with left, width and right (and top, height and bottom).
        let centred = try page(write("<style>\(square)</style><div style='position: absolute; left: 0; right: 0; top: 0; bottom: 0; width: 40pt; height: 40pt; margin: auto; \(black)'></div>").pdf)
        XCTAssertTrue(centred.isColor(100, 100, 0, 0, 0) && !centred.isColor(10, 10, 0, 0, 0) && !centred.isColor(100, 70, 0, 0, 0), "auto margins centre an absolute box")

        // A sticky box keeps its place.
        let sticky = try page(write("<style>\(square) p { margin: 0; height: 20pt }</style><p style='position: sticky; top: 100pt; \(black)'></p>").pdf)
        XCTAssertTrue(sticky.isColor(10, 10, 0, 0, 0) && !sticky.isColor(10, 110, 0, 0, 0), "sticky keeps its place")

        // An absolute box in a repeated table header stands where the header was first laid out.
        let rows = (0..<30).map { "<tr><td>Row \($0)</td></tr>" }.joined()
        let header = try write("<style>\(square)</style><table><thead><tr><th>H<span style='position: absolute; left: 150pt; width: 10pt; height: 10pt; \(black)'></span></th></tr></thead><tbody>\(rows)</tbody></table>").pdf
        let first = try page(header, 1)
        XCTAssertTrue((0..<30).contains { first.isColor(155, $0, 0, 0, 0) }, "an absolute box of a repeated header on the first page")
    }

    func testResistsHostilePositioning() throws {
        // Deeply nested positioned and clipping boxes: offsets and clips are applied once per drawing.
        var start = Date()
        let nested = String(repeating: "<div style='position: relative; left: 1px; overflow: hidden'><div style='position: absolute; top: 1px'>a</div>", count: 200) + "x"
        XCTAssertTrue(try texts(write(nested).pdf).joined().contains("x") && Date().timeIntervalSince(start) < 10, "nested positioned boxes: \(Date().timeIntervalSince(start))")

        // Many fixed boxes on many pages: the copies are bounded.
        start = Date()
        _ = try write(String(repeating: "<div style='position: fixed; top: 0'>f</div>", count: 2000) + "<div style='height: 200000px'></div>")
        XCTAssertTrue(Date().timeIntervalSince(start) < 30, "fixed boxes on many pages: \(Date().timeIntervalSince(start))")
    }

    func testResistsHostileFloats() throws {
        // Nested inline-blocks and floats are measured once per box: linear in the depth.
        var start = Date()
        let nested = String(repeating: "<div style='display: inline-block; padding: 1px'>", count: 60) + "x"
            + String(repeating: "<div style='float: left; padding: 1px'>", count: 60) + "y"
        let text = try texts(write(nested).pdf).joined()
        XCTAssertTrue(text.contains("x") && text.contains("y") && Date().timeIntervalSince(start) < 10, "nested inline-blocks and floats: \(Date().timeIntervalSince(start))")

        // Many floats: at most 1,000 float (reported), the others stand in the flow; time stays linear.
        start = Date()
        let many = try write("<style>i { float: left; width: 10px; height: 10px; background: red }</style>" + String(repeating: "<i></i>", count: 30000))
        XCTAssertTrue(many.result.warnings.contains { $0.message.contains("1,000 floats") } && Date().timeIntervalSince(start) < 10, "30000 floats: \(Date().timeIntervalSince(start))")

        // Many blocks after a float: each checks its context's lowest float bottom, not every float.
        start = Date()
        let blocks = String(repeating: "<i></i>", count: 1000) + String(repeating: "<p style='clear: left'>x</p>", count: 5000)
        XCTAssertTrue(try texts(write("<style>i { float: left; width: 1px; height: 1px }</style>" + blocks).pdf).count > 1 && Date().timeIntervalSince(start) < 15, "blocks after floats: \(Date().timeIntervalSince(start))")
    }

    func testKeepsTableAuditCases() throws {
        let square = "@page { size: 200pt 200pt; margin: 0 } body { margin: 0; font-size: 10pt }"

        // Many tables with many columns and rows take no memory per slot unless their borders collapse; those share one budget.
        let start = Date()
        _ = try write(String(repeating: "<table><col span='1000'>" + String(repeating: "<tr></tr>", count: 4000) + "</table>", count: 30))
        XCTAssertLessThan(Date().timeIntervalSince(start), 60, "wide empty tables")
        XCTAssertThrowsError(try write(String(repeating: "<table style='border-collapse: collapse'><col span='1000'>" + String(repeating: "<tr></tr>", count: 1000) + "</table>", count: 5)))

        // A list item's marker drawn by a cell that is aligned again stays.
        let marker = try texts(write("<ol><li><table border=1><tr><td>A</td><td>B<br>C<br>D</td></tr></table></li><li>second</li></ol>").pdf)[0]
        XCTAssertTrue(marker.contains("1.") && marker.contains("2."), marker)

        // break-inside: avoid on a table moves it whole.
        let rows = (0..<6).map { "<tr><td>R\($0)</td></tr>" }.joined()
        let avoided = try texts(write("<style>\(square)</style><div style='height: 120pt'></div><table style='page-break-inside: avoid'>\(rows)</table>").pdf)
        XCTAssertTrue(avoided.count == 2 && !avoided[0].contains("R") && count(avoided[1], "R") == 6, avoided.joined(separator: " | "))

        // When the first row moves, the table's top border and background go along.
        let moved = try write("<style>\(square)</style><div style='height: 175pt'></div><table border=1 style='background: yellow'><thead><tr><th>Head</th></tr></thead><tbody><tr><td>Body</td></tr></tbody></table>").pdf
        let first = try page(moved, 1)
        XCTAssertTrue((176..<200).allSatisfy { first.isColor(20, $0, 255, 255, 255) }, "nothing of the table left on the first page")
        let second = try page(moved, 2)
        XCTAssertTrue(second.isColor(20, 3, 255, 255, 0, 40) || second.isColor(20, 1, 128, 128, 128, 60), "the table starts at the top of the second page")

        // Rows joined by a rowspan move as one block, and the header still repeats.
        let groups = (0..<10).map { "<tr><td rowspan=3>G\($0)</td><td>a\($0)</td></tr><tr><td>b\($0)</td></tr><tr><td>c\($0)</td></tr>" }.joined()
        let grouped = try texts(write("<style>\(square)</style><table border=1><thead><tr><th>H1</th><th>H2</th></tr></thead><tbody>\(groups)</tbody></table>").pdf)
        XCTAssertTrue(grouped.count > 1 && grouped.allSatisfy { $0.contains("H1") }, grouped.joined(separator: " | "))
        for i in 0..<10 { XCTAssertEqual(grouped.filter { $0.contains("G\(i)") && $0.contains("c\(i)") }.count, 1, "group \(i) on one page") }

        // A form between table and rows keeps the rows.
        let form = try texts(write("<table border=1><form><tr><td>A1</td><td>B1</td></tr><tr><td>A2</td><td>B2</td></tr></form></table>").pdf)[0]
        XCTAssertTrue(form.contains("A1 B1"), form)

        // A header taller than a quarter of the page does not repeat.
        let header = (0..<8).map { "<tr><th>H\($0)</th></tr>" }.joined()
        let body = (0..<60).map { "<tr><td>B\($0)</td></tr>" }.joined()
        let tallHeader = try texts(write("<style>\(square)</style><table><thead>\(header)</thead><tbody>\(body)</tbody></table>").pdf)
        XCTAssertTrue(tallHeader.count > 1 && !tallHeader[tallHeader.count - 1].contains("H0"), "a tall header stands once")

        // No page holds a header alone: a row that does not fit after the repeated header breaks there.
        let lines = (1...15).map { "L\($0)" }.joined(separator: "<br>")
        let lone = try texts(write("<style>\(square)</style><table><thead><tr><th>Head</th></tr></thead><tbody><tr><td>First</td></tr><tr><td>\(lines)</td></tr></tbody></table>").pdf)
        XCTAssertTrue(lone.allSatisfy { !$0.contains("Head") || $0.contains("L") || $0.contains("First") }, lone.joined(separator: " | "))

        // break-before on a row starts a page.
        let forced = try texts(write("<table><tr><td>One</td></tr><tr style='break-before: page'><td>Two</td></tr></table>").pdf)
        XCTAssertTrue(forced.count == 2 && forced[1].contains("Two"), "a row breaks before")
    }
    private static let margined = "@page { size: 200pt 200pt; margin: 40pt } body { margin: 0 }"

    private func dark(_ page: Picture, _ xs: ClosedRange<Int>, _ ys: ClosedRange<Int>) -> Bool {
        ys.contains { y in xs.contains { x in page.isColor(x, y, 0, 0, 0, 100) } }
    }

    func testDrawsMarginBoxes() throws {
        let margined = Self.margined
        // A middle box alone takes the whole width between the corners; the corners keep theirs.
        let middle = try page(write("<style>\(margined) @page { @top-center { content: ''; background: black } @top-left-corner { content: ''; background: red } }</style><p>x</p>").pdf)
        XCTAssertTrue(middle.isColor(45, 20, 0, 0, 0) && middle.isColor(155, 20, 0, 0, 0) && middle.isColor(20, 20, 255, 0, 0) && middle.isColor(180, 20, 255, 255, 255), "top-center fills the row, a corner its square")

        // Without a middle box the two others share the row by their content; with one, the middle box is centred.
        let shared = try page(write("<style>\(margined) @page { @bottom-left { content: 'aaaaaaaaaaaaaa'; background: red; font-size: 8pt } @bottom-right { content: 'b'; background: blue; font-size: 8pt } }</style><p>x</p>").pdf)
        XCTAssertTrue(shared.isColor(130, 180, 255, 0, 0) && shared.isColor(155, 180, 0, 0, 255), "shared by content")
        let centred = try page(write("<style>\(margined) @page { @top-left { content: 'aaaaaaaaaaaa'; font-size: 8pt } @top-center { content: 'c'; background: blue; font-size: 8pt } }</style><p>x</p>").pdf)
        XCTAssertTrue(centred.isColor(100, 20, 0, 0, 255) && !centred.isColor(60, 20, 0, 0, 255) && !centred.isColor(140, 20, 0, 0, 255), "the middle box is centred")

        // Side boxes stand in the left and right margins; vertical-align places the content in the box's height.
        let side = try page(write("<style>\(margined) @page { @left-middle { content: ''; background: lime } @top-right { content: 'X'; vertical-align: top; font-size: 12pt } @bottom-right { content: 'X'; vertical-align: bottom; font-size: 12pt } }</style><p>x</p>").pdf)
        XCTAssertTrue(side.isColor(20, 100, 0, 255, 0) && !side.isColor(20, 30, 0, 255, 0), "left-middle in the left margin")
        XCTAssertTrue(dark(side, 140...160, 0...12) && !dark(side, 140...160, 25...39) && dark(side, 140...160, 188...199) && !dark(side, 140...160, 160...175), "vertical-align top and bottom")

        // counter(page) and counter(pages) with list styles; :first and :left/:right select pages; the cascade by specificity.
        let counted = try texts(write("<style>\(margined) @page { @top-center { content: 'Page ' counter(page) ' of ' counter(pages) } @bottom-center { content: counter(page, upper-roman) '\\2014' counter(page, lower-alpha) } }"
            + " @page :first { @top-center { content: none } } @page :left { @top-left { content: 'L' } } @page :right { @top-right { content: 'R' } }</style>"
            + "<p>a</p><p style='break-before: page'>b</p><p style='break-before: page'>c</p>").pdf)
        XCTAssertTrue(counted.count == 3 && !counted[0].contains("Page") && counted[1].contains("Page 2 of 3")
            && counted[2].contains("III\u{2014}c") && counted[0].contains("R") && counted[1].contains("L") && !counted[1].contains("R"), counted.joined(separator: " | "))

        // Declarations of the page context reach its margin boxes.
        let context = try page(write("<style>\(margined) @page { color: red; @top-center { content: 'XXXX'; font-size: 20pt } }</style><p>x</p>").pdf)
        XCTAssertTrue((70..<130).contains { context.isColor($0, 20, 255, 0, 0, 60) }, "the page context's colour")
    }

    func testNamesPages() throws {
        let margined = Self.margined
        // A box with another page name starts a page, and so does the box after it; the name selects the margin boxes.
        let named = try texts(write("<style>\(margined) @page { @top-center { content: 'plain' } } @page wide { @top-center { content: 'named' } } .w { page: wide }</style>"
            + "<p>one</p><div class='w'><p>two</p><p>three</p></div><p>four</p>").pdf)
        XCTAssertTrue(named.count == 3 && named[0].contains("plain") && named[1].contains("named") && named[1].contains("three")
            && named[2].contains("plain") && named[2].contains("four"), named.joined(separator: " | "))

        // A named first box names the first page without an empty page before it; nested auto boxes keep the name; in a cell it does nothing.
        let first = try texts(write("<style>\(margined) @page cover { @top-center { content: 'cover' } }</style><div style='page: cover'><p>a</p><div><p>b</p></div></div><table><tr><td><p style='page: cover'>c</p></td></tr></table>").pdf)
        XCTAssertTrue(first.count == 2 && first[0].contains("cover") && first[0].contains("b") && !first[1].contains("cover"), first.joined(separator: " | "))

        // A named box that avoids breaks inside and moves to the next page keeps its name there.
        let moved = try texts(write("<style>\(margined) @page n { @top-center { content: 'named' } }</style><div style='height: 100pt'></div><div style='break-inside: avoid'><p style='page: n; height: 60pt'>x</p></div>").pdf)
        XCTAssertTrue(moved.count == 2 && moved[1].contains("named") && !moved[0].contains("named"), moved.joined(separator: " | "))
    }

    func testSizesPages() throws {
        let margined = Self.margined
        let red = "background: #f00"
        func redAt(_ pdf: [UInt8], _ number: Int, _ x: Int, _ y: Int) throws -> Bool { try page(pdf, number).isColor(x, y, 255, 0, 0) }
        func wider(_ result: WriteResult) -> Bool { result.warnings.contains { $0.message.contains("wider or narrower") } }

        // :first has its own paper and top margin; each page holds the height of its own page area (140pt, then 120pt each).
        let (first, firstResult) = try write("<style>\(margined) @page :first { size: 300pt 200pt; margin-top: 20pt }</style><div style='height: 300pt; \(red)'></div>")
        let one = try page(first)
        let two = try page(first, 2)
        XCTAssertTrue(one.image.width == 300 && one.image.height == 200 && two.image.width == 200, "paper per page")
        XCTAssertTrue(try texts(first).count == 3 && redAt(first, 1, 45, 25) && !redAt(first, 1, 45, 15) && redAt(first, 1, 45, 155) && !redAt(first, 1, 45, 165)
            && redAt(first, 2, 45, 45) && redAt(first, 2, 45, 155) && !redAt(first, 2, 45, 165) && redAt(first, 3, 45, 75) && !redAt(first, 3, 45, 85),
            "page areas of their own height")
        XCTAssertTrue(wider(firstResult), "another area width is reported")

        // Mirrored margins: the flow keeps its width and moves to each page's left margin; nothing reported. The page
        // background covers the whole paper all the same.
        let (mirrored, mirroredResult) = try write("<style>\(margined) @page :right { margin: 40pt 20pt 40pt 60pt } @page :left { margin: 40pt 60pt 40pt 20pt }"
            + " html { background: #00f } .bar { height: 10pt; \(red) }</style><div class='bar'></div><div class='bar' style='break-before: page'></div>")
        XCTAssertTrue(try page(mirrored).isColor(5, 100, 0, 0, 255) && page(mirrored).isColor(195, 100, 0, 0, 255)
            && page(mirrored, 2).isColor(5, 100, 0, 0, 255) && page(mirrored, 2).isColor(195, 100, 0, 0, 255), "background over the whole paper")
        XCTAssertTrue(try redAt(mirrored, 1, 62, 45) && redAt(mirrored, 1, 178, 45) && !redAt(mirrored, 1, 58, 45) && !redAt(mirrored, 1, 182, 45), "right page: left margin 60pt")
        XCTAssertTrue(try redAt(mirrored, 2, 22, 45) && redAt(mirrored, 2, 138, 45) && !redAt(mirrored, 2, 18, 45) && !redAt(mirrored, 2, 142, 45), "left page: left margin 20pt")
        XCTAssertFalse(wider(mirroredResult), "same width, no warning")

        // A named page has the paper of its rule, the page after it that of the rules without a name; the margin boxes follow the paper.
        let named = try write("<style>\(margined) @page wide { size: 300pt 150pt } @page { @top-right-corner { content: ''; \(red) } } .w { page: wide }</style>"
            + "<p>one</p><p class='w'>two</p><p>three</p>").pdf
        XCTAssertTrue(try texts(named).count == 3 && page(named, 2).image.width == 300 && page(named, 2).image.height == 150 && page(named, 3).image.width == 200, "named paper")
        XCTAssertTrue(try redAt(named, 1, 180, 20) && redAt(named, 2, 280, 20) && !redAt(named, 2, 180, 20) && redAt(named, 3, 180, 20), "margin boxes on each paper")

        // A float that reaches onto the next page keeps that page's paper: the named page starts after it.
        let floated = try write("<style>\(margined) @page wide { size: 300pt 150pt } .w { page: wide }</style>"
            + "<div style='float: left; width: 10pt; height: 200pt; \(red)'></div><p>one</p><p class='w'>two</p>").pdf
        let floatedTexts = try texts(floated)
        XCTAssertTrue(try floatedTexts.count == 3 && page(floated, 2).image.width == 200 && redAt(floated, 2, 45, 45) && floatedTexts[2].contains("two")
            && page(floated, 3).image.width == 300, floatedTexts.joined(separator: " | "))

        // A named page of another width lays its content out in its own area; the page after it has the first width again.
        let (wide, wideResult) = try write("<style>\(margined) @page wide { size: 300pt 200pt } .w { page: wide } .bar { height: 10pt; \(red) }</style>"
            + "<div class='bar'></div><div class='w'><div class='bar'></div></div><div class='bar' style='break-before: page'></div>")
        XCTAssertTrue(try texts(wide).count == 3 && redAt(wide, 1, 158, 45) && !redAt(wide, 1, 162, 45) && redAt(wide, 2, 258, 45) && !redAt(wide, 2, 262, 45)
            && redAt(wide, 3, 158, 45) && !redAt(wide, 3, 162, 45), "each part in the width of its page")
        XCTAssertFalse(wider(wideResult), "named width, no warning")

        // A box around the split point comes in each part: its sides on every page, its top border on the first, its bottom border on the last.
        let framed = try write("<style>\(margined) @page wide { size: 300pt 200pt } .w { page: wide; height: 20pt } section { border: 2pt solid #00f }</style>"
            + "<section id='s'><p>one</p><div class='w'></div><p>three</p></section>").pdf
        let framedPages = try (1...3).map { try page(framed, $0) }
        func blueAt(_ number: Int, _ x: Int, _ y: Int) -> Bool { framedPages[number - 1].isColor(x, y, 0, 0, 255) }
        func blueIn(_ number: Int, _ x: Int, _ from: Int, _ to: Int) -> Bool { (from..<to).contains { blueAt(number, x, $0) } }
        XCTAssertTrue(try texts(framed).count == 3 && blueAt(1, 100, 41) && blueAt(1, 41, 60) && blueAt(1, 159, 60) && !blueIn(1, 100, 45, 160),
                      "first part: top border, no bottom border")
        XCTAssertTrue(blueAt(2, 41, 50) && blueAt(2, 259, 50) && !blueIn(2, 100, 40, 160), "middle part: sides in the wide area only")
        XCTAssertTrue(blueAt(3, 41, 45) && blueAt(3, 159, 45) && !blueAt(3, 100, 41) && blueIn(3, 100, 45, 100) && !blueIn(3, 259, 40, 160), "last part: bottom border")

        // An ancestor with its own page name: the wide part still takes the width of the wide page.
        let (nested, nestedResult) = try write("<style>\(margined) @page wide { size: 300pt 200pt } .w { page: wide } .bar { height: 10pt; \(red) }</style>"
            + "<div style='page: x'><div class='bar'></div><div class='w'><div class='bar'></div></div><div class='bar'></div></div>")
        XCTAssertTrue(try texts(nested).count == 3 && redAt(nested, 2, 258, 45) && redAt(nested, 3, 158, 45) && !redAt(nested, 3, 162, 45) && !wider(nestedResult),
                      "ancestor with a page name")

        // A box split twice: its middle part starts at the top of its page too.
        let twice = try write("<style>\(margined) @page wide { size: 300pt 200pt } .w { page: wide; height: 20pt } section { border: 2pt solid #00f } .m { margin-top: 20pt }</style>"
            + "<section><p>a</p><div class='w'></div><p class='m'>b</p><div class='w'></div><p class='m'>c</p></section>").pdf
        XCTAssertTrue(try texts(twice).count == 5 && page(twice, 3).isColor(41, 45, 0, 0, 255) && page(twice, 3).isColor(159, 45, 0, 0, 255), "middle part from the top of its page")

        // A fixed box keeps its place to the top of each page's area.
        let fixed = try write("<style>\(margined) @page :first { margin-top: 20pt } .f { position: fixed; top: 0; left: 0; width: 10pt; height: 10pt; \(red) }</style>"
            + "<div class='f'></div><p>a</p><p style='break-before: page'>b</p>").pdf
        XCTAssertTrue(try redAt(fixed, 1, 45, 25) && !redAt(fixed, 1, 45, 45) && redAt(fixed, 2, 45, 45) && !redAt(fixed, 2, 45, 25), "fixed box on pages with other margins")
    }

    func testResistsHostileMarginBoxes() throws {
        let margined = Self.margined
        // Broken rules, unknown selectors and functions, bad escapes and unclosed blocks are reported or ignored.
        for css in [
            "@page { @top-center { content: 'a",
            "@page :nth(2) { @top-center { content: 'x' } } @page ::first {} @page a b {} @page :left:right { @top-left { content: 'never' } }",
            "@page { @top-center { content: counter(chapter) string(title) attr(x) counters(a, '.') '\\110000\\D800\\0' } @foo { content: 'x' } }",
            "@page { @top-center { content: counter(page, unknown-style) counter(page, none) counter(page, lower-roman) } @page { } }",
            "@page { background: red; @bottom-center { content: ''; margin: -500pt; padding: 1e9pt; border: 1e9pt solid red } }",
            "@page { @left-top { content: 'x'; font-size: 1e9pt } @right-bottom { content: 'y'; line-height: 1e9 } }",
        ] {
            let pdf = try write("<style>\(margined) \(css)</style><p>x</p>").pdf
            let all = try texts(pdf)
            XCTAssertTrue(all.count >= 1 && !all[0].contains("never"), css)
        }

        // Many pages with a different counter on each, and many rules: bounded time.
        let start = Date()
        let rules = (0..<2000).map { "@page p\($0) { @top-left { content: '\($0)' } } " }.joined()
        let many = try write("<style>\(margined) \(rules) @page { @top-center { content: counter(page) ' / ' counter(pages) } @bottom-center { content: 'static' } } p { break-after: page; margin: 0 }</style>"
            + (0..<1000).map { "<p style='page: p\($0 % 3000)'>\($0)</p>" }.joined()).pdf
        let all = try texts(many)
        XCTAssertTrue(all.count == 1000 && all[999].contains("1000 / 1000") && all[5].contains("5"), "many pages")
        XCTAssertLessThan(Date().timeIntervalSince(start), 60, "many pages")
    }
    func testKeepsMarginBoxAuditCases() throws {
        let margined = Self.margined
        // Border, padding and width of the page context belong to the page box, not to its margin boxes.
        let context = try page(write("<style>\(margined) @page { border: 3pt solid red; padding: 20pt; width: 50pt; @top-center { content: 'X'; font-size: 10pt } }</style><p>x</p>").pdf)
        XCTAssertTrue(!(0..<200).contains { context.isColor($0, 1, 255, 0, 0, 60) } && dark(context, 95...105, 10...30), "page-context border, padding and width stay off the margin boxes")

        // A named first child inside a padded wrapper names the first page; no blank page before it.
        let cover = try texts(write("<style>\(margined) body { padding: 20px; border-top: 2px solid } @page cover { @top-center { content: 'cover' } } .c { page: cover }</style><section class='c'><p>Cover</p></section><p>body</p>"
            + "<table style='margin-top: 30pt'><caption style='page: cap'>Cap</caption><tr><td>t</td></tr></table>").pdf)
        XCTAssertTrue(cover.count == 3 && cover[0].contains("cover") && cover[0].contains("Cover") && cover[2].contains("Cap") && cover[2].contains("t"), cover.joined(separator: " | "))

        // An at-rule without a block ends at its semicolon; the margin box after it stays.
        let recovered = try texts(write("<style>\(margined) @page { @top-left; @bottom-center { content: 'B' } @top-center { content: 'T' } }</style><p>x</p>").pdf)
        XCTAssertTrue(recovered[0].contains("B") && recovered[0].contains("T"), recovered[0])

        // !important wins over a more specific rule; a backslash at the end of the input is dropped.
        let important = try write("<style>\(margined) @page { @top-center { content: 'A' !important } } @page :first { @top-center { content: 'B' } @bottom-center { content: 'q\\ } }</style><p>x</p>")
        let all = try texts(important.pdf)
        XCTAssertTrue(all[0].contains("A") && !all[0].contains("B") && all[0].contains("q") && !all[0].contains("\\") && !important.result.warnings.contains { $0.message.contains("important") }, all[0])
    }
    /// The structure tree as text: each element's role with its kids in brackets, marked content as its text in quotes,
    /// an annotation as OBJR; and the number of text operators drawn outside both marked content and artifacts.
    private func structure(_ pdf: [UInt8]) throws -> (tree: String, untagged: Int) {
        let file = try PdfFile.load(pdf)
        let catalog = try file.dictionary(file.trailer["Root"])!
        var pageObjects: [Int] = []
        var pending: [PdfValue] = [catalog["Pages"]!]
        while let node = pending.popLast() {
            let dictionary = try file.dictionary(node)!
            if try file.name(dictionary["Type"]) == "Pages" {
                pending += try file.array(dictionary["Kids"])!.reversed()
            } else if case let .reference(number) = node {
                pageObjects.append(number)
            }
        }

        var texts: [String: String] = [:]
        var untagged = 0
        let pattern = try NSRegularExpression(pattern: #"/\w+\s*<<\s*/MCID\s+(\d+)\s*>>\s*BDC|/\w+\s+BMC|\bEMC\b|\((?:\\.|[^\\)])*\)\s*Tj|\[[^\]]*\]\s*TJ|<[0-9A-Fa-f\s]*>\s*Tj|(?<=\s)(?:f\*?|S|B\*?|b\*?|Do)(?=\s)"#)
        let literal = try NSRegularExpression(pattern: #"\((?:\\.|[^\\)])*\)"#)
        for page in pageObjects {
            let dictionary = try file.dictionary(file.getObject(page))!
            let contents = try file.resolve(dictionary["Contents"])
            var streams: [PdfValue] = []
            if case let .array(items) = contents { streams = items } else { streams = [contents] }
            let content = try streams.map { String(try file.decodeStream(try file.getStream($0)!).map { Character(Unicode.Scalar($0)) }) }.joined()
            let ns = content as NSString
            var stack: [Int?] = []
            for match in pattern.matches(in: content, range: NSRange(location: 0, length: ns.length)) {
                let value = ns.substring(with: match.range)
                if value.hasSuffix("BDC") {
                    stack.append(Int(ns.substring(with: match.range(at: 1))))
                } else if value.hasSuffix("BMC") {
                    stack.append(nil)
                } else if value == "EMC" {
                    _ = stack.popLast()
                } else if stack.isEmpty {
                    untagged += 1
                } else if !value.hasSuffix("Tj") && !value.hasSuffix("TJ") {
                    // A painting inside marked content or an artifact.
                } else if stack.allSatisfy({ $0 != nil }), let mcid = stack.last! {
                    let vs = value as NSString
                    let text = literal.matches(in: value, range: NSRange(location: 0, length: vs.length)).map { item -> String in
                        let raw = vs.substring(with: item.range)
                        return String(raw.dropFirst().dropLast()).replacingOccurrences(of: "\\(", with: "(").replacingOccurrences(of: "\\)", with: ")")
                    }.joined()
                    texts["\(page):\(mcid)", default: ""] += text
                }
            }
        }

        var tree = ""
        func element(_ value: PdfValue, _ page: Int) throws {
            let node = try file.dictionary(value)!
            var page = page
            if case let .reference(pg)? = node["Pg"] { page = pg }
            tree += try file.name(node["S"]) ?? "?"
            if let attributes = try file.dictionary(node["A"]), let scope = try file.name(attributes["Scope"]) { tree += "(\(scope))" }
            if case let .string(alt)? = node["Alt"] { tree += "{" + String(decoding: alt, as: UTF8.self) + "}" }
            let k = try file.resolve(node["K"])
            var kids: [PdfValue] = []
            if case let .array(items) = k { kids = items } else if case .null = k {} else { kids = [node["K"]!] }
            tree += "["
            for kid in kids {
                let resolved = try file.resolve(kid)
                if case let .integer(mcid) = resolved {
                    tree += "'" + (texts["\(page):\(mcid)"] ?? "") + "'"
                } else if case let .dictionary(dictionary) = resolved, let type = try file.name(dictionary["Type"]), type == "MCR" || type == "OBJR" {
                    if type == "OBJR" {
                        tree += "OBJR"
                    } else {
                        var mcrPage = page
                        if case let .reference(mp)? = dictionary["Pg"] { mcrPage = mp }
                        let mcid = try file.integer(dictionary["MCID"]) ?? -1
                        tree += "'" + (texts["\(mcrPage):\(mcid)"] ?? "") + "'@\((pageObjects.firstIndex(of: mcrPage) ?? -1) + 1)"
                    }
                } else {
                    try element(kid, page)
                }
                tree += " "
            }
            tree += "]"
        }
        // Every link annotation is part of the structure.
        for page in pageObjects {
            for annotation in try file.array(try file.dictionary(file.getObject(page))!["Annots"]) ?? [] {
                if try file.dictionary(annotation)!["StructParent"] == nil { untagged += 1 }
            }
        }
        let root = try file.dictionary(catalog["StructTreeRoot"])!
        try element(try file.array(root["K"])![0], 0)
        return (tree.replacingOccurrences(of: " ]", with: "]"), untagged)
    }

    private func occurrences(_ text: String, _ pattern: String) throws -> Int {
        try NSRegularExpression(pattern: pattern).numberOfMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    /// Phase 11b: string-set on elements and string() in margin boxes (CSS GCPM §1).
    func testRunsHeaders() throws {
        let breakStyle = "style='break-before: page'"
        func pages(_ css: String, _ body: String) throws -> [String] {
            try texts(write("<style>\(Self.margined) h1, h2 { margin: 0; font-size: 10pt } \(css)</style>\(body)").pdf)
        }

        // content() of a heading; a page without an assignment takes the last value before it.
        let chapters = try pages("h1 { string-set: chapter content() } @page { @top-center { content: 'H:' string(chapter) } }",
                                 "<h1>Alpha</h1><p>a</p><p \(breakStyle)>b</p><h1 \(breakStyle)>Beta</h1>")
        XCTAssertTrue(chapters.count == 3 && chapters[0].contains("H:Alpha") && chapters[1].contains("H:Alpha") && chapters[2].contains("H:Beta"),
                      chapters.joined(separator: " | "))

        // The four keywords: first, last, first-except and start (the first assignment only when it starts the page).
        let policies = try pages("h2 { string-set: s content() } @page { @top-left { content: 'F:' string(s) } @top-right { content: 'L:' string(s, last) }"
            + " @bottom-left { content: 'X:' string(s, first-except) } @bottom-right { content: 'S:' string(s, start) } }",
            "<h2>One</h2><h2>Two</h2><p \(breakStyle)>b</p><p \(breakStyle)>c</p><h2>Three</h2>")
        XCTAssertEqual(policies.count, 3, policies.joined(separator: " | "))
        XCTAssertTrue(policies[0].contains("F:One") && policies[0].contains("L:Two") && !policies[0].contains("X:One") && !policies[0].contains("X:Two")
            && policies[0].contains("S:One"), "page 1: " + policies[0])
        XCTAssertTrue(policies[1].contains("F:Two") && policies[1].contains("X:Two") && policies[1].contains("S:Two"), "page 2: " + policies[1])
        XCTAssertTrue(policies[2].contains("F:Three") && policies[2].contains("S:Two"), "page 3, not at its start: " + policies[2])

        // Strings, attr() and content() joined; several names in one declaration; an inline element; document order of nested boxes.
        let mixed = try pages("h1 { string-set: c 'Ch ' attr(data-n) ': ' content(), d 'D' } span { string-set: i content() } section { string-set: n 'Outer' } section h2 { string-set: n content() }"
            + " @page { @top-left { content: string(c) '/' string(d) } @top-right { content: 'I:' string(i) } @bottom-left { content: 'N:' string(n) '+' string(n, last) } }",
            "<h1 data-n='7'>Alpha</h1><p>x <span>Inl</span></p><section><h2>Inner</h2></section>")
        XCTAssertTrue(mixed[0].contains("Ch 7: Alpha/D") && mixed[0].contains("I:Inl") && mixed[0].contains("N:Outer+Inner"), mixed[0])

        // A box that moves to the next page takes its assignment along.
        let moved = try pages("h2 { string-set: s content() } @page { @top-center { content: 'M:' string(s) } }",
            "<div style='height: 100pt'></div><div style='break-inside: avoid'><h2>Moved</h2><div style='height: 50pt'></div></div>")
        XCTAssertTrue(moved.count == 2 && !moved[0].contains("M:Moved") && moved[1].contains("M:Moved"), moved.joined(separator: " | "))

        // start with the default margins of headings: the heading after a break, or first on the first page, starts its page.
        let margined = try texts(write("<style>\(Self.margined) h1 { string-set: c content(); font-size: 10pt } @page { @top-center { content: 'S:' string(c, start) } }</style>"
            + "<h1>A</h1><p>a</p><h1 \(breakStyle)>B</h1>").pdf)
        XCTAssertTrue(margined.count == 2 && margined[0].contains("S:A") && margined[1].contains("S:B"), margined.joined(separator: " | "))

        // A repeated table header does not assign again; a row's assignment goes with its first cell.
        let rows = (1...30).map { "<tr><td class='s'>R\($0)</td></tr>" }.joined()
        let table = try pages("th, td.s { string-set: c content() } tr.r { string-set: r 'Row ' content() } @page { @top-center { content: 'T:' string(c, last) '|' string(r) } }",
            "<table><thead><tr><th>Head</th></tr></thead>\(rows)<tr class='r'><td>Z</td></tr></table>")
        XCTAssertTrue(table.count > 2 && table.dropFirst().allSatisfy { !$0.contains("T:Head") } && table.last!.contains("|Row Z"), table.joined(separator: " | "))

        // A hostile value is cut, not drawn whole on every page.
        let huge = try write("<style>\(Self.margined) body { string-set: c \(String(repeating: "content() ", count: 10_000)) } @page { @top-center { content: string(c) } }</style><p>\(String(repeating: "x", count: 5000))</p>")
        XCTAssertTrue(huge.result.warnings.contains { $0.message.contains("cut to 1000") }, "a long value is cut")

        // What is not evaluated is reported.
        let warnings = try write("<style>\(Self.margined) h1 { string-set: c content(before) } @page { @top-center { content: string(c, nonsense) } }</style><h1>x</h1>")
            .result.warnings.map(\.message).joined(separator: " | ")
        XCTAssertTrue(warnings.contains("content(before) in string-set") && warnings.contains("unknown keyword"), warnings)
    }

    /// Phase 11a: the PDF/UA claim of the PDF options reaches the CSS layout, with its checks. Only the CSS family has
    /// a font (no "" key), so the footnote font must not be looked up at page start.
    func testClaimsPdfUA() throws {
        let png = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        // XCTestCase on Linux has no init() (swift-corelibs-xctest), only init(name:testClosure:).
        #if canImport(ObjectiveC)
        let raster = RasterChecks()
        #else
        let raster = RasterChecks(name: "font", testClosure: { _ in })
        #endif
        let options = HtmlPdfOptions(pdf: PdfWriteOptions(fonts: ["Times New Roman": raster.testTrueType()], pdfUA: true))
        func warnings(_ result: WriteResult) -> [String] { result.warnings.map(\.message).filter { $0.hasPrefix("PDF/UA") } }
        func latin(_ pdf: [UInt8]) -> String { String(decoding: pdf, as: UTF8.self) }

        let (pdf, result) = try write("<html lang='en'><template><title>T</title></template><svg><title>Icon</title></svg><math><title>M</title></math><title>Report</title><img alt='dot' src='\(png)'><img alt='' src='\(png)'>", options)
        XCTAssertTrue(latin(pdf).contains("<pdfuaid:part>1</pdfuaid:part>"), "the CSS layout claims PDF/UA.")
        XCTAssertTrue(latin(pdf).contains("(Report)"), "the title without <head> is the document title, not one of SVG, MathML or a template.")
        XCTAssertEqual(warnings(result), [], "a title, language, alternative text and a decorative image give no warning.")
        XCTAssertTrue(latin(try write("<body><img alt='x' src='\(png)'><title>Late</title></body>", options).pdf).contains("(Late)"), "a title in the body counts.")

        // Without the fonts the standard fonts are drawn and the claim is left out.
        let (standard, standardResult) = try write("<html lang='en'><title>T</title><p>Hello</p>", HtmlPdfOptions(pdf: PdfWriteOptions(pdfUA: true)))
        XCTAssertTrue(!latin(standard).contains("pdfuaid") && warnings(standardResult).contains { $0.contains("does not claim PDF/UA") }, "standard fonts: no claim, a warning.")

        let missing = warnings(try write("<img src='\(png)'>", options).result)
        XCTAssertTrue(missing.contains { $0.contains("no title") } && missing.contains { $0.contains("no language") }
            && missing.contains { $0.contains("alternative text") }, "a missing title, language and alt are reported: \(missing)")
    }

    func testTagsThePdf() throws {
        let margined = Self.margined
        let png = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="

        // Headings, paragraphs, a link with its annotation, lists with labels and bodies, tables, figures; decorations are artifacts.
        let (tree, untagged) = try structure(write("<style>\(margined) @page { @bottom-center { content: counter(page) } }</style><h1>Title</h1><p>Intro <a href='https://example.com/'>link</a> end.</p>"
            + "<ol><li>One</li></ol><table><thead><tr><th>H</th></tr></thead><tr><td>c</td></tr></table><img alt='dot' src='\(png)'><p><img alt='' src='\(png)'>x</p>").pdf)
        XCTAssertEqual(tree, "Document[H1['Title'] P['Intro ' Link['link' OBJR] ' end.'] L[LI[Lbl['1. '] LBody['One']]] Table[THead[TR[TH(Column)['H']]] TBody[TR[TD['c']]]] P[Figure{dot}['']] P['x']]")
        XCTAssertEqual(untagged, 0)

        // The kids follow the document, not the painting: an absolute box painted last, a float painted before the text.
        let (order, _) = try structure(write("<style>\(margined)</style><p>first</p><div style='position: absolute; top: 0; z-index: 5'>abs</div><p>second <span style='float: right'>float</span> text</p>").pdf)
        XCTAssertEqual(order, "Document[P['first'] P['abs'] P['second text' P['float']]]")

        // A paragraph over two pages: one element, its second part marked on the second page.
        let (split, _) = try structure(write("<style>\(margined) p { orphans: 1; widows: 1; margin: 0; line-height: 50pt; width: 10pt }</style><p>one two three four</p>").pdf)
        let paragraphs = try occurrences(split, #"\bP\["#)
        XCTAssertTrue(split.contains("'@2") && paragraphs == 1, split)

        // A header repeated on every page and a fixed box are tagged once; margin boxes are artifacts.
        let rows = (0..<30).map { "<tr><td>r\($0)</td></tr>" }.joined()
        let (repeated, repeatedUntagged) = try structure(write("<style>\(margined) @page { @top-center { content: 'head' } }</style><div style='position: fixed; top: 0'>fixed</div><table><thead><tr><th>H</th></tr></thead>\(rows)</table>").pdf)
        XCTAssertTrue(try texts(write("<style>\(margined)</style><table><thead><tr><th>H</th></tr></thead>\(rows)</table>").pdf).count > 2)
        let (heads, fixed) = (try occurrences(repeated, "'H'"), try occurrences(repeated, "'fixed'"))
        XCTAssertTrue(heads == 1 && fixed == 1 && !repeated.contains("head'") && repeatedUntagged == 0, repeated)
    }

    func testResistsHostileTagging() throws {
        // Deep nesting and many links: the tree is made without recursion over the depth, in bounded time.
        let start = Date()
        let deep = try structure(write(String(repeating: "<div>", count: 240) + "x" + String(repeating: "</div>", count: 240)).pdf)
        XCTAssertTrue(deep.tree.contains("'x'") && deep.untagged == 0, "deep nesting")
        let links = try structure(write((0..<3000).map { "<a href='https://example.com/\($0)'>l\($0)</a> " }.joined()).pdf)
        let references = try occurrences(links.tree, "OBJR")
        XCTAssertTrue(references == 3000 && links.untagged == 0, "many links")
        XCTAssertLessThan(Date().timeIntervalSince(start), 60, "tagging")
    }
    func testKeepsTaggingAuditCases() throws {
        let margined = Self.margined
        // Underlines, line-throughs and inline backgrounds are artifacts, not untagged paintings.
        let decorated = try structure(write("<style>\(margined)</style><p><u>u</u> <s>s</s> <span style='background: #0f0'>b</span> <a href='https://example.com/'>l</a></p>").pdf)
        XCTAssertEqual(decorated.untagged, 0, decorated.tree)

        // A link in a repeated header, a fixed box and a margin box: every annotation has its structure parent.
        let rows = (0..<30).map { "<tr><td>r\($0)</td></tr>" }.joined()
        let repeated = try structure(write("<style>\(margined) @page { @top-center { content: 'x' } }</style><div style='position: fixed; top: 0'><a href='https://example.com/f'>f</a></div>"
            + "<table><thead><tr><th><a href='https://example.com/h'>h</a></th></tr></thead>\(rows)</table>").pdf)
        let heads = try occurrences(repeated.tree, "'h'")
        XCTAssertTrue(repeated.untagged == 0 && heads == 1, repeated.tree)

        // A link split by a block has an element in each paragraph, in reading order; a link inside another stands inside it.
        XCTAssertEqual(try structure(write("<style>\(margined)</style><div>pre <a href='https://u/'>in <div>blk</div> post</a> after</div>").pdf).tree,
                       "Document[Div[P['pre ' Link['in' OBJR]] P['blk'] P[Link['post' OBJR] ' after']]]")
        XCTAssertEqual(try structure(write("<style>\(margined)</style><p>o <a href='https://a/'>outer <a href='https://b/'>inner</a> tail</a></p>").pdf).tree,
                       "Document[P['o ' Link['outer ' Link['inner' OBJR] ' tail' OBJR]]]")

        // Row groups in the order the table lays them out, whatever their order in the source; header cells with a scope.
        XCTAssertEqual(try structure(write("<style>\(margined)</style><table><tbody><tr><th>b</th></tr></tbody><tfoot><tr><td>f</td></tr></tfoot><thead><tr><th>h</th></tr></thead></table>").pdf).tree,
                       "Document[Table[THead[TR[TH(Column)['h']]] TBody[TR[TH(Row)['b']]] TFoot[TR[TD['f']]]]]")

        // The language of <html lang> is the document's.
        let file = try PdfFile.load(write("<html lang='de-DE'><body><p>x</p></body></html>").pdf)
        guard case let .string(lang)? = try file.dictionary(file.trailer["Root"])!["Lang"] else { return XCTFail("language") }
        XCTAssertTrue(String(lang.map { Character(Unicode.Scalar($0)) }).contains("de-DE"), "language")
    }
}

/// A small deterministic generator, so the fuzzing inputs are the same on every run.
private struct CssRandom {
    private var state: UInt64

    init(_ seed: UInt64) { state = seed }

    mutating func next(_ low: Int, _ high: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return low + Int((state >> 33) % UInt64(high - low))
    }
}
