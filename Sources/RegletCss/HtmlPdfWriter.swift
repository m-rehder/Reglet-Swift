import RegletCore
import RegletHtml
import RegletPdf

/// Options of `HtmlPdfWriter`.
public struct HtmlPdfOptions {
    /// The options with their defaults: A4, 10 mm margins, the default PDF options.
    public static let `default` = HtmlPdfOptions()

    /// The paper when the document has no `@page` rule with a `size`; A4 by default.
    public var pageSize: PageSize
    /// The page margins when the document's `@page` rule sets none; 10 mm on each side by default, as Chrome prints.
    public var margins: PageMargins
    /// The PDF options: fonts (`PdfWriteOptions.fontCollection`), PDF/A, encryption and the others.
    public var pdf: PdfWriteOptions

    public init(pageSize: PageSize = .a4, margins: PageMargins? = nil, pdf: PdfWriteOptions = .default) {
        self.pageSize = pageSize
        // swiftlint:disable:next force_try
        self.margins = margins ?? (try! PageMargins(Length(millimeters: 10)))
        self.pdf = pdf
    }
}

/// Writes HTML as PDF with a CSS layout (ADR-0053 phase 10 of the .NET reference): the boxes of CSS 2.1 laid out on
/// pages, not mapped to the document model as `HtmlDocumentReader` does: blocks and inline text with the box model
/// (margins that collapse, padding, borders, backgrounds), lists, tables, floats, positioned boxes, images from `data:`
/// URIs and pages from `@page` with their margin boxes and named pages. Nothing is fetched: external style sheets and
/// images are left out.
public enum HtmlPdfWriter {
    /// Writes the HTML document or fragment as PDF.
    /// - Returns: The warnings: what the layout left out or laid out otherwise than CSS says.
    /// - Throws: `RegletError.validation` if the document is too large (elements, boxes or pages); the errors of the
    ///   PDF writer.
    @discardableResult
    public static func write(
        _ html: String, to output: inout [UInt8], options: HtmlPdfOptions = .default, isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        try write(html, &output, options, [], isCancelled)
    }

    /// Writes HTML given as bytes, its encoding taken from a byte order mark or `<meta charset>` (UTF-8 by default).
    @discardableResult
    public static func write(
        _ html: [UInt8], to output: inout [UInt8], options: HtmlPdfOptions = .default, isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        var warnings: [String] = []
        let text = HtmlEncoding.decode(html) { warnings.append($0.replacingOccurrences(of: "HTML: ", with: "HTML to PDF: ")) }
        return try write(text, &output, options, warnings, isCancelled)
    }

    private static func write(
        _ html: String, _ output: inout [UInt8], _ options: HtmlPdfOptions, _ initial: [String], _ isCancelled: @escaping () -> Bool
    ) throws -> WriteResult {
        var warnings = initial
        var seen = Set(initial)
        let canvas = try layout(html, options, { if seen.insert($0).inserted { warnings.append($0) } }, isCancelled)
        let result = try canvas.write(to: &output, isCancelled: isCancelled)
        return WriteResult(warnings: warnings.map(WriteWarning.init) + result.warnings, metrics: result.metrics)
    }

    // The parts a box tree is split into for pages of another width at most; the pages after keep the width (reported).
    private static let maxSplits = 100

    /// The laid out pages as a canvas.
    static func layout(_ html: String, _ options: HtmlPdfOptions, _ warn: @escaping (String) -> Void, _ isCancelled: @escaping () -> Bool) throws -> PdfCanvas {
        let root = normalize(try HtmlParser.parse(html))
        try HtmlStylesheet.apply(root, warn: { warn($0.replacingOccurrences(of: "HTML: ", with: "HTML to PDF: ")) }, isCancelled: isCancelled)
        let setup = CssPage.read(root, options.pageSize, options.margins, warn)

        let canvas = try PdfCanvas(options: options.pdf)
        let fonts = CssFonts(canvas, options.pdf.fontCollection)
        let builder = CssBoxBuilder(warn: warn, isCancelled: isCancelled)
        let boxes = try builder.build(root)
        // The flow has the width of the first page's area, placed at each page's left margin. A named page of another area
        // width starts a part of the box tree laid out again in that width (step 11c); other pages of another width (a
        // :left page narrower than a :right one) keep the width of the part they are in.
        let first = setup.box(0, CssLayout.startName(boxes))
        var layout = CssLayout(fonts, pageBox: setup.box, warn: warn, isCancelled: isCancelled)
        try layout.layout(boxes, left: first.left, width: first.areaWidth)
        var splits: [(box: CssBlock, name: String?)] = []
        var width = first.areaWidth
        for (box, name, areaWidth) in layout.nameChanges where abs(areaWidth - width) > 0.01 && splits.count < maxSplits {
            splits.append((box, name))
            width = areaWidth
        }
        if !splits.isEmpty {
            layout = CssLayout(fonts, pageBox: setup.box, warn: warn, isCancelled: isCancelled)
            try layout.layout(CssSegments.split(boxes, splits), left: first.left, width: first.areaWidth)
        }
        if let background = builder.rootStyle?.background ?? builder.bodyStyle?.background {
            layout.paintCanvas(background)
        }

        // The language of the document (the tagged PDF's /Lang) from <html lang>.
        let language = root.children.first { $0.name == "html" }?.attribute("lang").map(CssValues.trim)
        canvas.metadata = DocumentMetadata(title: title(root), language: language?.isEmpty == false ? language : nil)
        var pages: [PdfCanvasPage] = []
        var shifts: [Double] = []
        for i in 0..<layout.pageCount {
            let paper = layout.pageBox(i)
            let flow = layout.flow(i)
            pages.append(canvas.addPage(try PageSize(width: Length(points: paper.width), height: Length(points: paper.height))))
            shifts.append(paper.left - flow.left)
            if abs(paper.areaWidth - flow.width) > 0.01 {
                warn("HTML to PDF: a page whose area is wider or narrower than the page its content starts on is laid out at the width of that page.")
            }
        }
        for operation in layout.operations {
            let (page, shift) = (pages[operation.page], shifts[operation.page])
            if shift == 0 {
                operation.draw(page)
            } else {
                page.layoutBeginTranslation(dx: shift, dy: 0)
                operation.draw(page)
                page.layoutEndTranslation()
            }
        }
        let marginBoxes = try CssMarginBoxes(setup, fonts, warn: warn, isCancelled: isCancelled).draw(layout.namesOfPages(), layout.strings, layout.pageBox)
        for operation in marginBoxes { operation.draw(pages[operation.page]) }

        // As in a browser, a link to an id goes to the first element that has it.
        var named = Set<String>()
        for (page, name, y) in layout.destinations where named.insert(name).inserted {
            pages[page].layoutBookmark(name, y: y)
        }
        return canvas
    }

    /// The tree with the `html` and `body` elements a browser implies when the document leaves them out.
    static func normalize(_ root: HtmlNode) -> HtmlNode {
        let htmlElement = root.children.first { $0.name == "html" }
        if let htmlElement, htmlElement.children.contains(where: { $0.name == "body" }) { return root }

        let result = HtmlNode(name: "#root")
        let newHtml = HtmlNode(name: "html")
        result.append(newHtml)
        if let htmlElement { newHtml.attributes = htmlElement.attributes }
        let body = HtmlNode(name: "body")
        for child in htmlElement?.children ?? root.children {
            if child.name == "head" { newHtml.append(clone(child)) } else { body.append(clone(child)) }
        }
        newHtml.append(body)
        return result
    }

    /// A copy of a subtree, without recursion.
    private static func clone(_ node: HtmlNode) -> HtmlNode {
        func copy(_ node: HtmlNode) -> HtmlNode {
            let copy = HtmlNode(name: node.name, text: node.text)
            copy.attributes = node.attributes
            return copy
        }

        let root = copy(node)
        var stack = [(node, root)]
        while let (source, target) = stack.popLast() {
            for child in source.children {
                let childCopy = copy(child)
                target.append(childCopy)
                stack.append((child, childCopy))
            }
        }
        return root
    }

    private static func title(_ root: HtmlNode) -> String? {
        var stack = [root]
        while let node = stack.popLast() {
            if node.name == "title" {
                let title = node.textContent().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                return title.isEmpty ? nil : title
            }
            // The first title in tree order, also one the parser put into the body; titles of SVG, MathML and templates are no document title.
            if node.name == "svg" || node.name == "math" || node.name == "template" { continue }
            for child in node.children.reversed() where !child.isText { stack.append(child) }
        }
        return nil
    }
}
