import Foundation
import RegletCore
import RegletCrypto
import RegletFonts

/// Whether the paged HTML is a whole document or an element to embed in a host page.
public enum HtmlOutput: Hashable, Sendable {
    /// A complete HTML document.
    case document
    /// Only the root element (a `div` with the class `{classPrefix}document`) and its scoped styles,
    /// without `html`, `head` and `body`.
    case fragment
}

/// Options of the paged HTML (ADR-0039 of the .NET reference): the pages of the PDF writer as HTML,
/// one element per page, drawn as SVG with real text and the fonts of
/// `PdfWriteOptions.fontCollection` embedded as `@font-face`.
public struct PdfHtmlOptions: Hashable, Sendable {
    /// The default options.
    public static let `default` = PdfHtmlOptions()

    /// A complete document (default) or a fragment for a host page.
    public var output: HtmlOutput
    /// The prefix of every class, font family and id (default `reglet-`). The root element has the
    /// class `{prefix}document`, every page the class `{prefix}page` and a `data-page` number. The
    /// styles select only these classes, so a host page and other fragments are not changed.
    public let classPrefix: String

    /// Creates the options.
    /// - Throws: `RegletError.invalidArgument` if the prefix is not an ASCII letter followed by
    ///   letters, digits, hyphens or underscores.
    public init(output: HtmlOutput = .document, classPrefix: String = "reglet-") throws {
        guard let first = classPrefix.unicodeScalars.first, first.isASCII, first.properties.isAlphabetic,
              classPrefix.unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "-" || $0 == "_") })
        else {
            throw RegletError.invalidArgument(
                "The class prefix must start with a letter and contain only letters, digits, '-' and '_'.")
        }
        self.output = output
        self.classPrefix = classPrefix
    }

    private init() {
        output = .document
        classPrefix = "reglet-"
    }
}

extension PdfDocumentWriter {
    /// Writes the document as paged HTML: laid out exactly as the PDF (page breaks, line breaks,
    /// headers, footers, fields, floating objects), one element per page drawn as SVG with selectable
    /// text in reading order and the fonts of `PdfWriteOptions.fontCollection` embedded. Encryption and
    /// signature of `options` are ignored.
    @discardableResult
    public static func writeHtml(
        _ document: PortableDocument, to output: inout [UInt8], options: PdfWriteOptions = .default,
        html: PdfHtmlOptions = .default, isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        try PdfHtmlWriter.write(document, to: &output, options, html, isCancelled)
    }
}

extension PdfCanvas {
    /// Writes the pages as paged HTML: every drawing at the coordinates of the PDF, with the same
    /// fonts (embedded as `@font-face`), anchors and measurement; an image drawn several times is
    /// embedded once.
    /// - Throws: `RegletError.invalidArgument` if no page was added; the errors of the PDF writer.
    @discardableResult
    public func writeHtml(
        to output: inout [UInt8], html: PdfHtmlOptions = .default, isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        let (document, options) = try toDocument()
        return try PdfHtmlWriter.write(document, to: &output, options, html, isCancelled)
    }
}

/// The document is laid out by the PDF writer, and every PDF page becomes an SVG page with real text.
enum PdfHtmlWriter {
    static func write(
        _ document: PortableDocument, to output: inout [UInt8], _ options: PdfWriteOptions, _ html: PdfHtmlOptions,
        _ isCancelled: @escaping () -> Bool
    ) throws -> WriteResult {
        // Encryption and a signature protect the file, not the layout; the preview needs neither.
        var pdfOptions = options
        pdfOptions.encryption = nil
        pdfOptions.signature = nil
        var pdf: [UInt8] = []
        let result = try PdfDocumentWriter.write(document, to: &pdf, options: pdfOptions, isCancelled: isCancelled)
        let fonts = try PdfDocumentBuilder.resolveFonts(pdfOptions)
        let handler = UnsupportedFeatureHandler(pdfOptions.unsupportedContent)
        let text = try PdfDocumentReader.pagesToHtml(pdf, document.metadata, fonts, html, handler, pdfOptions.progress, isCancelled)
        output.append(contentsOf: Array(text.utf8))
        var seen = Set<String>()
        let warnings = (result.warnings + handler.collectedWarnings).filter { seen.insert($0.message).inserted }
        return WriteResult(warnings: warnings, metrics: result.metrics)
    }
}

extension PdfDocumentReader {
    static func pagesToHtml(
        _ data: [UInt8], _ metadata: DocumentMetadata, _ fonts: FontCollection?, _ settings: PdfHtmlOptions,
        _ handler: UnsupportedFeatureHandler, _ progress: ((WriteProgress) -> Void)?, _ isCancelled: () -> Bool
    ) throws -> String {
        let file = try PdfFile.load(data, password: nil)
        guard let catalog = try file.dictionary(file.trailer["Root"]),
              let pagesRoot = try file.dictionary(catalog["Pages"]) else {
            throw RegletError.validation("PDF catalog or page tree is missing.")
        }
        var pages: [PageEntry] = []
        var visited: Set<ObjectIdentifier> = []
        try collectPages(file, pagesRoot, PageEntry(page: pagesRoot, resources: nil, mediaBox: nil), &pages, &visited)

        // Ids and font families carry a token of the document, so two fragments on one host page do not collide.
        let p = settings.classPrefix
        let hash = SHA256.hash(data).prefix(4).map { String(format: "%02x", $0) }.joined()
        let painter = HtmlPagePainter(file, fonts, prefix: p, token: p + hash, handler)
        var body = ""
        for (index, page) in pages.enumerated() {
            if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
            try painter.paint(page, &body)
            progress?(WriteProgress(step: "html page", completed: index + 1, total: pages.count))
        }

        var html = ""
        if settings.output != .fragment {
            html += "<!DOCTYPE html>\n<html"
            if let language = metadata.language, !language.isEmpty { html += " lang=\"\(HtmlPagePainter.escape(language))\"" }
            html += ">\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<title>"
                + HtmlPagePainter.escape(metadata.title ?? "") + "</title>\n"
                + "<style>body{margin:0;padding:12pt 0;background:#e6e6e6}</style>\n</head>\n<body>\n"
        }
        html += "<div class=\"\(p)document\">\n<style>"
            + ".\(p)page{position:relative;overflow:hidden;background:#fff;margin:0 auto 12pt}"
            + ".\(p)page>svg{display:block;width:100%;height:100%}"
            + ".\(p)page text{white-space:pre}"
        try painter.writeStyles(&html)
        html += "</style>\n<svg width=\"0\" height=\"0\" style=\"position:absolute\" aria-hidden=\"true\"><defs>"
        html += painter.definitions
        html += "</defs></svg>\n" + body + "</div>\n"
        if settings.output != .fragment { html += "</body>\n</html>\n" }
        return html
    }
}

/// Turns the content streams of the port's own PDF into SVG: paths, images, clips and text.
private final class HtmlPagePainter {
    typealias Matrix = PdfTextExtractor.Matrix

    private static let maxFormDepth = 16

    /// A PDF font: its decoder, its CSS, and the PostScript name of its face in the collection when that face is embedded.
    private struct FontInfo {
        let decoder: PdfFontDecoder
        let css: String
        let face: String?
    }

    /// A text piece with its position in PDF space (for the reading order of PdfDocumentReader), its placement in page
    /// space, its advance as the PDF has it, its style (font, size, paint, as CSS) and its clip.
    private struct TextItem {
        let x, y, size, endX: Double
        let text: String
        let placement: Matrix
        let advance: Double
        let style: String
        let clip: String?
    }

    private struct State {
        var ctm = Matrix.identity
        var fill = "#000"
        var stroke = "#000"
        var fillAlpha = 1.0
        var strokeAlpha = 1.0
        var lineWidth = 1.0
        var dash: String?
        var cap = 0
        var join = 0
        var miter = 10.0
        var clip: String?
        var font: FontInfo?
        var fontSize = 12.0
        var leading = 0.0
        var charSpacing = 0.0
        var wordSpacing = 0.0
        var scale = 1.0
        var rise = 0.0
        var render = 0
    }

    private let file: PdfFile
    private let collection: FontCollection?
    /// The class prefix of the page elements.
    private let prefix: String
    /// The prefix plus a token of the document, for ids and font families.
    private let token: String
    private let handler: UnsupportedFeatureHandler
    private var fonts: [ObjectIdentifier: FontInfo] = [:]
    private var images: [ObjectIdentifier: String?] = [:]
    private var faces: [String: (family: String, face: FontFace)] = [:]
    private var faceOrder: [String] = []
    /// The characters written in each embedded face; the face is embedded reduced to their glyphs.
    private var written: [String: Set<Int>] = [:]
    private(set) var definitions = ""
    private var reported = Set<String>()
    private var textClasses: [String: String] = [:]
    private var textClassOrder: [String] = []
    private var clipCount = 0
    private var pageNumber = 0

    init(_ file: PdfFile, _ collection: FontCollection?, prefix: String, token: String, _ handler: UnsupportedFeatureHandler) {
        self.file = file
        self.collection = collection
        self.prefix = prefix
        self.token = token
        self.handler = handler
    }

    func paint(_ page: PdfDocumentReader.PageEntry, _ output: inout String) throws {
        pageNumber += 1
        var box = (x0: 0.0, y0: 0.0, x1: 595.28, y1: 841.89)
        if let items = try? file.array(page.mediaBox), items.count == 4 {
            let values = items.compactMap { try? file.number($0) }
            if values.count == 4, values.allSatisfy(\.isFinite) {
                box = (min(values[0], values[2]), min(values[1], values[3]), max(values[0], values[2]), max(values[1], values[3]))
            }
        }
        let width = box.x1 - box.x0
        let height = box.y1 - box.y0

        // PDF space (y up) to page space (y down, origin at the top left of the media box).
        var initial = State()
        initial.ctm = Matrix(1, 0, 0, -1, -box.x0, box.y1)
        var graphics = ""
        var texts: [TextItem] = []
        try run(try PdfDocumentReader.readContents(file, page.page), page.resources, initial, &graphics, &texts, depth: 0)

        output += "<div class=\"\(prefix)page\" data-page=\"\(pageNumber)\" style=\"width:\(n(width))pt;height:\(n(height))pt\">"
            + "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(n(width)) \(n(height))\">\n" + graphics
        writeTexts(texts, &output)
        output += "</svg></div>\n"
    }

    /// The font file to embed: reduced to the glyphs of the characters the page text writes with it (with the browser's
    /// cmap kept for them), as in the PDF; the whole file when the license forbids subsetting or the reduction is not
    /// possible. The glyphs come from the characters, not from the PDF's glyph ids, since the browser lays out the text.
    private static func embedded(_ face: FontFace, _ written: Set<Int>?) throws -> [UInt8] {
        guard face.allowsSubsetting, let written else { return try face.rawData }
        let font = try face.font
        let glyphs = Set(written.map { font.glyphId($0) }.filter { $0 != 0 })
        return TrueTypeSubsetter.trySubset(font, glyphs) ?? font.rawData
    }

    func writeStyles(_ output: inout String) throws {
        for name in faceOrder {
            guard let entry = faces[name] else { continue }
            output += try "@font-face{font-family:\"\(entry.family)\";src:url(data:font/ttf;base64,"
                + Data(Self.embedded(entry.face, written[name])).base64EncodedString() + ") format(\"truetype\")}"
        }
        for style in textClassOrder {
            output += "." + textClasses[style]! + "{" + style + "}"
        }
    }

    /// The class of a text style; font, size and paint are written once per document, not on every text.
    private func textClass(_ style: String) -> String {
        if let name = textClasses[style] { return name }
        let name = token + "-t\(textClasses.count + 1)"
        textClasses[style] = name
        textClassOrder.append(style)
        return name
    }

    /// Text goes last and in the order PdfDocumentReader extracts it, so selection, search and copy follow the reading
    /// order. Pieces of a line that go on where the one before ends, in the same style, become one text whose length is
    /// the sum of their PDF advances; a gap (justification, a tab, kerning) starts a new text at its own place.
    private func writeTexts(_ texts: [TextItem], _ output: inout String) {
        var lines: [[TextItem]] = []
        // A stable sort, as .NET's OrderByDescending.
        for item in texts.enumerated().sorted(by: { $0.element.y != $1.element.y ? $0.element.y > $1.element.y : $0.offset < $1.offset }).map(\.element) {
            if let first = lines.last?.first, abs(first.y - item.y) <= max(1, item.size * 0.3) {
                lines[lines.count - 1].append(item)
            } else {
                lines.append([item])
            }
        }
        for line in lines {
            let ordered = line.enumerated().sorted(by: { $0.element.x != $1.element.x ? $0.element.x < $1.element.x : $0.offset < $1.offset }).map(\.element)
            var previous: TextItem?
            var index = 0
            while index < ordered.count {
                let item = ordered[index]
                // An invisible space where the reader inserts one, so a copied line keeps its words apart.
                if let previous, !previous.text.hasSuffix(" "), !item.text.hasPrefix(" ") {
                    let size = max(1, min(previous.size, item.size))
                    if item.x - previous.endX > size * 0.15 || item.x < previous.x - size * 0.5 {
                        output += "<text x=\"\(n(previous.endX))\" y=\"\(n(-previous.y))\" font-size=\"\(n(max(1, previous.size)))\" fill-opacity=\"0\"> </text>"
                    }
                }
                var text = item.text
                var advance = item.advance
                var last = index
                while last + 1 < ordered.count, Self.continues(ordered[last], ordered[last + 1]) {
                    last += 1
                    text += ordered[last].text
                    advance += ordered[last].advance
                }
                writeText(item, text, advance, &output)
                previous = ordered[last]
                index = last + 1
            }
            output += "\n"
        }
    }

    /// Whether a piece goes on seamlessly from the one before: same style and clip, upright and not mirrored, same
    /// baseline, no gap.
    private static func continues(_ before: TextItem, _ next: TextItem) -> Bool {
        let (a, b) = (before.placement, next.placement)
        return before.style == next.style && before.clip == next.clip && before.advance > 0 && next.advance > 0
            && a.a > 0 && a.d > 0 && abs(a.b) < 1e-9 && abs(a.c) < 1e-9 && abs(a.a - b.a) < 1e-9 && abs(a.d - b.d) < 1e-9
            && abs(b.b) < 1e-9 && abs(b.c) < 1e-9 && abs(a.f - b.f) < 0.001 && abs(next.x - before.endX) < 0.01
    }

    private func writeText(_ first: TextItem, _ text: String, _ advance: Double, _ output: inout String) {
        let m = first.placement
        var element = "<text class=\"\(textClass(first.style))\""
        if abs(m.a - 1) < 1e-9, abs(m.b) < 1e-9, abs(m.c) < 1e-9, abs(m.d - 1) < 1e-9 {
            element += " x=\"\(n(m.e))\" y=\"\(n(m.f))\""
        } else {
            element += " transform=\"\(self.m(m))\""
        }
        if advance > 0 { element += " textLength=\"\(n(advance))\" lengthAdjust=\"spacingAndGlyphs\"" }
        element += ">" + Self.escape(text) + "</text>"
        if let clip = first.clip {
            output += "<g clip-path=\"url(#\(clip))\">\(element)</g>"
        } else {
            output += element
        }
    }

    private func run(
        _ content: [UInt8], _ resources: PdfDictionary?, _ initial: State, _ graphics: inout String,
        _ texts: inout [TextItem], depth: Int
    ) throws {
        let parser = PdfObjectParser(PdfLexer(content))
        var operands: [PdfValue] = []
        var state = initial
        var stack: [State] = []
        var path = ""
        var current = (x: 0.0, y: 0.0), start = (x: 0.0, y: 0.0)
        var pendingClip: String?
        var text = Matrix.identity
        var line = Matrix.identity

        while true {
            let token = parser.peek(0)
            if token.kind == .endOfFile { break }
            if token.kind != .keyword {
                if operands.count > 4096 { operands.removeAll(keepingCapacity: true) }
                operands.append(try parser.parseValue())
                continue
            }
            let operation = parser.advance().text ?? ""
            defer { operands.removeAll(keepingCapacity: true) }
            switch operation {
            case "BI":
                PdfTextExtractor.skipInlineImage(content, parser)
                try report("an inline image is not shown")
            case "q":
                stack.append(state)
            case "Q":
                if let saved = stack.popLast() { state = saved }
            case "cm":
                if let m = numbers(operands, 6) { state.ctm = Matrix.multiply(Matrix(m[0], m[1], m[2], m[3], m[4], m[5]), state.ctm) }
            case "w":
                if let w = numbers(operands, 1) { state.lineWidth = w[0] }
            case "J":
                if let cap = numbers(operands, 1) { state.cap = Int(saturating: cap[0]) }
            case "j":
                if let join = numbers(operands, 1) { state.join = Int(saturating: join[0]) }
            case "M":
                if let miter = numbers(operands, 1) { state.miter = miter[0] }
            case "d":
                if case let .array(items)? = operands.first, !items.isEmpty {
                    state.dash = items.map { n((try? file.number($0)) ?? 0) }.joined(separator: " ")
                } else {
                    state.dash = nil
                }
            case "gs":
                if let stateName = name(operands, 0),
                   let extGState = try? file.dictionary(try? file.dictionary(resources?["ExtGState"])?[stateName]) {
                    state.fillAlpha = (try? file.number(extGState["ca"])) ?? state.fillAlpha
                    state.strokeAlpha = (try? file.number(extGState["CA"])) ?? state.strokeAlpha
                    if let mask = extGState["SMask"], (try? file.name(mask)) != "None" {
                        try report("a soft mask (the mask or opacity group of an SVG image) is ignored")
                    }
                }
            case "g", "rg", "k", "sc", "scn":
                state.fill = try color(operands) ?? state.fill
            case "G", "RG", "K", "SC", "SCN":
                state.stroke = try color(operands) ?? state.stroke
            case "cs":
                state.fill = "#000"
            case "CS":
                state.stroke = "#000"
            case "m":
                if let move = numbers(operands, 2) {
                    path += "M" + point(move[0], move[1])
                    current = (move[0], move[1])
                    start = current
                }
            case "l":
                if let to = numbers(operands, 2) {
                    path += "L" + point(to[0], to[1])
                    current = (to[0], to[1])
                }
            case "c":
                if let curve = numbers(operands, 6) {
                    path += "C" + point(curve[0], curve[1]) + " " + point(curve[2], curve[3]) + " " + point(curve[4], curve[5])
                    current = (curve[4], curve[5])
                }
            case "v":
                // The first control point is the current point.
                if let v = numbers(operands, 4) {
                    path += "C" + point(current.x, current.y) + " " + point(v[0], v[1]) + " " + point(v[2], v[3])
                    current = (v[2], v[3])
                }
            case "y":
                // The second control point is the end point.
                if let y = numbers(operands, 4) {
                    path += "C" + point(y[0], y[1]) + " " + point(y[2], y[3]) + " " + point(y[2], y[3])
                    current = (y[2], y[3])
                }
            case "h":
                path += "Z"
                current = start
            case "re":
                if let r = numbers(operands, 4) {
                    path += "M" + point(r[0], r[1]) + "L" + point(r[0] + r[2], r[1])
                        + "L" + point(r[0] + r[2], r[1] + r[3]) + "L" + point(r[0], r[1] + r[3]) + "Z"
                    current = (r[0], r[1])
                    start = current
                }
            case "W", "W*":
                pendingClip = operation
            case "S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n":
                if ["s", "b", "b*"].contains(operation) { path += "Z" }
                if !path.isEmpty, operation != "n" { emit(&graphics, state, pathElement(path, state, operation)) }
                if let pending = pendingClip, !path.isEmpty { state.clip = addClip(path, state, evenOdd: pending == "W*") }
                pendingClip = nil
                path = ""
            case "sh":
                try report("a gradient is shown as a flat area or not at all")
            case "Do":
                guard let xobjectName = name(operands, 0),
                      let xobject = try? file.getStream(try? file.dictionary(resources?["XObject"])?[xobjectName]) else { break }
                if (try? file.name(xobject.dictionary["Subtype"])) == "Image" {
                    if let id = try image(xobject) {
                        let placement = Matrix.multiply(Matrix(1, 0, 0, -1, 0, 1), state.ctm)
                        emit(&graphics, state, "<use href=\"#\(id)\" transform=\"\(m(placement))\"\(opacity("opacity", state.fillAlpha))/>")
                    }
                } else if depth < Self.maxFormDepth {
                    var formState = state
                    let matrix = ((try? file.array(xobject.dictionary["Matrix"])) ?? nil) ?? []
                    if let f = numbers(matrix, 6) {
                        formState.ctm = Matrix.multiply(Matrix(f[0], f[1], f[2], f[3], f[4], f[5]), state.ctm)
                    }
                    // shortcut: the form's /BBox is not applied as a clip; the port's forms draw inside it.
                    let formResources = ((try? file.dictionary(xobject.dictionary["Resources"])) ?? nil) ?? resources
                    try run(try file.decodeStream(xobject), formResources, formState, &graphics, &texts, depth: depth + 1)
                }
            case "BT":
                text = .identity
                line = .identity
            case "Tf":
                if let fontName = name(operands, 0), let size = numbers(Array(operands.dropFirst()), 1) {
                    state.fontSize = size[0]
                    if let dictionary = try? file.dictionary(try? file.dictionary(resources?["Font"])?[fontName]) {
                        state.font = try font(dictionary)
                    } else {
                        state.font = nil
                    }
                }
            case "Tc":
                if let tc = numbers(operands, 1) { state.charSpacing = tc[0] }
            case "Tw":
                if let tw = numbers(operands, 1) { state.wordSpacing = tw[0] }
            case "Tz":
                if let tz = numbers(operands, 1) { state.scale = tz[0] / 100 }
            case "TL":
                if let tl = numbers(operands, 1) { state.leading = tl[0] }
            case "Ts":
                if let ts = numbers(operands, 1) { state.rise = ts[0] }
            case "Tr":
                if let tr = numbers(operands, 1) { state.render = Int(saturating: tr[0]) % 4 }
            case "Td", "TD":
                if let td = numbers(operands, 2) {
                    if operation == "TD" { state.leading = -td[1] }
                    line = Matrix.multiply(.translation(td[0], td[1]), line)
                    text = line
                }
            case "Tm":
                if let tm = numbers(operands, 6) {
                    line = Matrix(tm[0], tm[1], tm[2], tm[3], tm[4], tm[5])
                    text = line
                }
            case "T*":
                line = Matrix.multiply(.translation(0, -state.leading), line)
                text = line
            case "Tj":
                if let shown = string(operands, 0) { text = show(shown, text, state, &texts) }
            case "'":
                if let next = string(operands, 0) {
                    line = Matrix.multiply(.translation(0, -state.leading), line)
                    text = show(next, line, state, &texts)
                }
            case "\"":
                if operands.count >= 3, let spacing = numbers(operands, 2), let quoted = string(operands, 2) {
                    state.wordSpacing = spacing[0]
                    state.charSpacing = spacing[1]
                    line = Matrix.multiply(.translation(0, -state.leading), line)
                    text = show(quoted, line, state, &texts)
                }
            case "TJ":
                guard case let .array(items)? = operands.first else { break }
                for item in items {
                    if case let .string(piece) = item {
                        text = show(piece, text, state, &texts)
                    } else if let adjustment = try? file.number(item) {
                        text = Matrix.multiply(.translation(-adjustment / 1000 * state.fontSize * state.scale, 0), text)
                    }
                }
            default:
                break
            }
        }
    }

    /// Draws one shown string as one SVG text whose length is the PDF's advance, and returns the text
    /// matrix after it.
    private func show(_ bytes: [UInt8], _ textMatrix: Matrix, _ state: State, _ texts: inout [TextItem]) -> Matrix {
        guard let font = state.font, !bytes.isEmpty else { return textMatrix }
        let decoder = font.decoder
        var content = ""
        var advance = 0.0
        var index = 0
        while index + decoder.codeLength <= bytes.count {
            let code = decoder.codeLength == 2 ? Int(bytes[index]) << 8 | Int(bytes[index + 1]) : Int(bytes[index])
            let decoded = decoder.decodeCode(code)
            content += decoded.text
            advance += decoded.width / 1000 * state.fontSize + state.charSpacing
                + (decoder.codeLength == 1 && code == 32 ? state.wordSpacing : 0)
            index += decoder.codeLength
        }
        let start = Matrix.multiply(textMatrix, state.ctm)
        let after = Matrix.multiply(.translation(advance * state.scale, 0), textMatrix)
        guard !content.isEmpty else { return after }
        if let faceName = font.face {
            written[faceName, default: []].formUnion(content.unicodeScalars.map { Int($0.value) })
        }

        // Glyphs upright in page space: rise and horizontal scaling in text space, then the text and page matrices.
        let placement = Matrix.multiply(Matrix(1, 0, 0, -1, 0, 0), Matrix.multiply(Matrix(state.scale, 0, 0, 1, 0, state.rise), start))
        let paint: String
        switch state.render {
        case 1:
            paint = "fill:none;stroke:\(state.stroke);stroke-width:\(n(state.lineWidth))\(cssOpacity("stroke-opacity", state.strokeAlpha))"
        case 2:
            paint = "fill:\(state.fill)\(cssOpacity("fill-opacity", state.fillAlpha));stroke:\(state.stroke);stroke-width:\(n(state.lineWidth))\(cssOpacity("stroke-opacity", state.strokeAlpha))"
        case 3:
            paint = "fill-opacity:0"
        default:
            paint = "fill:\(state.fill)\(cssOpacity("fill-opacity", state.fillAlpha))"
        }

        // Page space has y down; the negated y orders lines like the reader's y-up baselines.
        let end = Matrix.multiply(after, state.ctm)
        texts.append(TextItem(
            x: start.e, y: -start.f, size: state.fontSize * max(abs(start.d), abs(start.b)), endX: end.e,
            text: content, placement: placement, advance: advance, style: "\(font.css);font-size:\(n(state.fontSize))px;\(paint)", clip: state.clip))
        return after
    }

    private func pathElement(_ d: String, _ state: State, _ operation: String) -> String {
        let fill = ["f", "F", "f*", "B", "B*", "b", "b*"].contains(operation)
        let stroke = ["S", "s", "B", "B*", "b", "b*"].contains(operation)
        var element = "<path d=\"\(d)\" transform=\"\(m(state.ctm))\" fill=\"\(fill ? state.fill : "none")\""
        if fill {
            element += opacity("fill-opacity", state.fillAlpha)
            if ["f*", "B*", "b*"].contains(operation) { element += " fill-rule=\"evenodd\"" }
        }
        if stroke {
            element += " stroke=\"\(state.stroke)\" stroke-width=\"\(n(max(state.lineWidth, 0.01)))\""
                + opacity("stroke-opacity", state.strokeAlpha)
            if state.cap != 0 { element += " stroke-linecap=\"\(state.cap == 1 ? "round" : "square")\"" }
            if state.join != 0 {
                element += " stroke-linejoin=\"\(state.join == 1 ? "round" : "bevel")\""
            } else if abs(state.miter - 4) > 1e-9 {
                element += " stroke-miterlimit=\"\(n(max(1, state.miter)))\""
            }
            if let dash = state.dash { element += " stroke-dasharray=\"\(dash)\"" }
        }
        return element + "/>"
    }

    private func emit(_ graphics: inout String, _ state: State, _ element: String) {
        if let clip = state.clip {
            graphics += "<g clip-path=\"url(#\(clip))\">\(element)</g>\n"
        } else {
            graphics += element + "\n"
        }
    }

    /// A clip path in page space, intersected with the current clip.
    private func addClip(_ d: String, _ state: State, evenOdd: Bool) -> String {
        clipCount += 1
        let id = token + "-c\(clipCount)"
        definitions += "<clipPath id=\"\(id)\" clipPathUnits=\"userSpaceOnUse\""
        if let outer = state.clip { definitions += " clip-path=\"url(#\(outer))\"" }
        definitions += "><path d=\"\(d)\" transform=\"\(m(state.ctm))\"" + (evenOdd ? " clip-rule=\"evenodd\"" : "") + "/></clipPath>"
        return id
    }

    /// The id of an image in the shared definitions; drawn several times, it is embedded once.
    private func image(_ stream: PdfStreamValue) throws -> String? {
        let key = ObjectIdentifier(stream.dictionary)
        if let existing = images[key] { return existing }
        var readWarnings: [ReadWarning] = []
        var id: String?
        if let image = PdfImageRecovery.decode(file, stream, &readWarnings) {
            id = token + "-i\(images.count + 1)"
            definitions += "<image id=\"\(id!)\" width=\"1\" height=\"1\" preserveAspectRatio=\"none\" href=\"data:"
                + (image.mediaType == .jpeg ? "image/jpeg" : "image/png") + ";base64,"
                + Data(image.data).base64EncodedString() + "\"/>"
        } else {
            try report("an image could not be converted and is not shown")
        }
        images[key] = id
        return id
    }

    /// The CSS of a PDF font: an embedded font of the collection becomes an @font-face of its own, a
    /// standard font the matching system families.
    private func font(_ dictionary: PdfDictionary) throws -> FontInfo {
        let key = ObjectIdentifier(dictionary)
        if let known = fonts[key] { return known }
        let baseFont = (try? file.name(dictionary["BaseFont"])) ?? nil ?? ""
        let scalars = Array(baseFont.unicodeScalars)
        let subset = scalars.count > 7 && scalars[6] == "+" && scalars[..<6].allSatisfy { ("A"..."Z").contains($0) }
        let postScriptName = subset ? String(String.UnicodeScalarView(scalars[7...])) : baseFont
        let decoder = try PdfFontDecoder.create(file, dictionary)
        if faces[postScriptName] == nil, let match = collection?.allFaces.first(where: { $0.postScriptName == postScriptName }) {
            faces[postScriptName] = (token + "-f\(faces.count + 1)", match)
            faceOrder.append(postScriptName)
        }
        let css: String
        if let face = faces[postScriptName] {
            css = "font-family:'\(face.family)'"
        } else {
            let family: String
            if baseFont.hasPrefix("Times") {
                family = "'Times New Roman',Times,serif"
            } else if baseFont.hasPrefix("Courier") {
                family = "'Courier New',Courier,monospace"
            } else if baseFont.hasPrefix("Symbol") || baseFont.hasPrefix("ZapfDingbats") {
                family = "serif"
            } else {
                family = "Helvetica,Arial,sans-serif"
            }
            css = "font-family:\(family)" + (decoder.bold ? ";font-weight:bold" : "") + (decoder.italic ? ";font-style:italic" : "")
            if decoder.isType0 {
                try report("the font '\(postScriptName)' is not in the font collection and is shown in a system font")
            }
        }
        let info = FontInfo(decoder: decoder, css: css, face: faces[postScriptName] != nil ? postScriptName : nil)
        fonts[key] = info
        return info
    }

    private func color(_ operands: [PdfValue]) throws -> String? {
        if case .name? = operands.last {
            try report("a pattern fill is shown in grey")
            return "#808080"
        }
        let values = operands.map { try? file.number($0) }
        guard values.allSatisfy({ $0 != nil }) else { return nil }
        let v = values.map { $0! }
        func byte(_ value: Double) -> Int { Int((min(max(value, 0), 1) * 255).rounded(.toNearestOrEven)) }
        switch v.count {
        case 1: return Self.hex(byte(v[0]), byte(v[0]), byte(v[0]))
        case 3: return Self.hex(byte(v[0]), byte(v[1]), byte(v[2]))
        case 4: return Self.hex(byte((1 - v[0]) * (1 - v[3])), byte((1 - v[1]) * (1 - v[3])), byte((1 - v[2]) * (1 - v[3])))
        default: return nil
        }
    }

    private static func hex(_ red: Int, _ green: Int, _ blue: Int) -> String {
        String(format: "#%02x%02x%02x", red, green, blue)
    }

    private func report(_ message: String) throws {
        // With UnsupportedContent = fail this throws, as the other writers do.
        if reported.insert(message).inserted { try handler.report("HTML: " + message + ".") }
    }

    private func numbers(_ operands: [PdfValue], _ count: Int) -> [Double]? {
        guard operands.count >= count else { return nil }
        var values: [Double] = []
        for index in 0..<count {
            guard let value = (try? file.number(operands[index])) ?? nil, value.isFinite else { return nil }
            values.append(value)
        }
        return values
    }

    private func name(_ operands: [PdfValue], _ index: Int) -> String? {
        guard index < operands.count, case let .name(value) = operands[index] else { return nil }
        return value
    }

    private func string(_ operands: [PdfValue], _ index: Int) -> [UInt8]? {
        guard index < operands.count, case let .string(value) = operands[index] else { return nil }
        return value
    }

    private func point(_ x: Double, _ y: Double) -> String { n(x) + " " + n(y) }

    private func cssOpacity(_ name: String, _ value: Double) -> String {
        value < 1 ? ";\(name):\(n(max(0, value)))" : ""
    }

    private func opacity(_ name: String, _ value: Double) -> String {
        value < 1 ? " \(name)=\"\(n(max(0, value)))\"" : ""
    }

    private func m(_ m: Matrix) -> String { "matrix(\(n(m.a)) \(n(m.b)) \(n(m.c)) \(n(m.d)) \(n(m.e)) \(n(m.f)))" }

    /// `WebUtility.HtmlEncode`: `< > & " '`, and the characters from U+00A0 up to U+00FF and above
    /// U+FFFF as numeric references.
    static func escape(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "&": result += "&amp;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default:
                if (scalar.value >= 160 && scalar.value < 256) || scalar.value > 0xFFFF {
                    result += "&#\(scalar.value);"
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result
    }
}

/// Numbers with up to three decimals, as .NET's `0.###`.
private func n(_ value: Double) -> String { PdfFormat.number(value, decimals: 3) }
