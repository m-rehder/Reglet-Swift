import Foundation
import RegletCore

/// Options for the HTML writer (ADR-0032).
public struct HtmlWriteOptions {
    /// The default options.
    public static let `default` = HtmlWriteOptions()

    /// The shared writer options (limits, warnings behavior, metrics, progress).
    public var options: WriteOptions
    /// Whether images are written as `data:` URIs (default); false drops them with a report.
    public var embedImages: Bool

    public init(options: WriteOptions = WriteOptions(), embedImages: Bool = true) {
        self.options = options
        self.embedImages = embedImages
    }

    /// Behavior for unsupported features.
    public var unsupportedContent: UnsupportedContentBehavior {
        get { options.unsupportedContent }
        set { options.unsupportedContent = newValue }
    }
}

/// Writes a `PortableDocument` as one self-contained UTF-8 HTML5 file (ADR-0032).
public enum HtmlDocumentWriter {
    /// Produces the HTML bytes together with the write result.
    public static func run(
        _ document: PortableDocument,
        options: HtmlWriteOptions = .default,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteOutput {
        if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
        // The same resource limits as the other writers (blocks, cells, text, nesting depth).
        try DocumentLimits.enforce(document, limits: options.options.limits)
        let handler = UnsupportedFeatureHandler(options.unsupportedContent)
        try TableScan.reportEmptyTables(document, handler, "HTML")
        let timed = try WriterOutput.timed(collectMetrics: options.options.collectMetrics) { () throws -> [UInt8] in
            let html = try HtmlBuilder(document, options, handler, isCancelled).build()
            return Array(html.utf8)
        }
        let result = WriterOutput.result(
            warnings: handler.collectedWarnings, pages: nil, bytes: timed.value.count,
            duration: timed.duration, collectMetrics: options.options.collectMetrics)
        return WriteOutput(data: timed.value, result: result)
    }

    /// Writes the document as HTML into `output` and returns the collected warnings.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        to output: inout [UInt8],
        options: HtmlWriteOptions = .default,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        let produced = try run(document, options: options, isCancelled: isCancelled)
        output.append(contentsOf: produced.data)
        return produced.result
    }
}

private final class HtmlBuilder {
    private let document: PortableDocument
    private let options: HtmlWriteOptions
    private let handler: UnsupportedFeatureHandler
    private let isCancelled: () -> Bool
    private var out = ""
    private var notes: [[Block]] = []
    private var reported = Set<String>()
    private var kinds: [String: ListKind] = [:]

    init(_ document: PortableDocument, _ options: HtmlWriteOptions, _ handler: UnsupportedFeatureHandler, _ isCancelled: @escaping () -> Bool) {
        self.document = document
        self.options = options
        self.handler = handler
        self.isCancelled = isCancelled
        for definition in document.numbering { kinds[definition.name] = definition.levels.first?.kind ?? .bullet }
    }

    func build() throws -> String {
        out += "<!DOCTYPE html>\n<html"
        if let language = document.metadata.language, !language.isEmpty {
            out += " lang=\"" + Self.escape(language) + "\""
        }
        out += ">\n<head>\n<meta charset=\"utf-8\">\n<title>" + Self.escape(document.metadata.title ?? "") + "</title>\n"
        out += "<style>body{font-family:serif;line-height:1.4;max-width:50em;margin:2em auto}table{border-collapse:collapse}td,th{padding:.2em .5em;vertical-align:top}table.b td,table.b th{border:1px solid #000}.area p,.area h1,.area h2,.area h3,.area h4,.area h5,.area h6{margin:0}</style>\n</head>\n<body>\n"
        for section in document.sections { try blocks(section.blocks) }

        if !notes.isEmpty {
            out += "<hr>\n<ol class=\"notes\">\n"
            var i = 0
            while i < notes.count {
                out += "<li id=\"note\(i + 1)\">"
                try blocks(notes[i])
                out += "</li>\n"
                i += 1
            }
            out += "</ol>\n"
        }

        out += "</body>\n</html>\n"
        return out
    }

    private func report(_ what: String) throws {
        if reported.insert(what).inserted { try handler.report("HTML: \(what) is not written.") }
    }

    /// `WebUtility.HtmlEncode`: `< > & " '`, and the characters from U+00A0 up to U+00FF and above U+FFFF as numeric references.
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

    private static func css(_ color: Color) -> String {
        "#" + String(format: "%02x%02x%02x", color.red, color.green, color.blue)
    }

    /// `double.ToString("0.##")` / `("0")`: 15 significant digits, then rounded half away from zero.
    static func number(_ value: Double, decimals: Int) -> String {
        var d = Decimal(string: String(format: "%.15g", value)) ?? Decimal(value)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &d, decimals, .plain)
        let text = "\(rounded)"
        return text == "-0" ? "0" : text
    }

    private func blocks(_ list: [Block]) throws {
        if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
        ReaderGuard.ensureStack()
        for block in list {
            switch block {
            case let paragraph as Paragraph:
                try element("p", style(paragraph.style), paragraph.inlines)
            case let heading as Heading:
                try element("h\(heading.level.rawValue)", style(heading.style), heading.inlines)
            case let list as ListBlock:
                try writeList(list)
            case let table as TableBlock:
                try writeTable(table)
            case let image as ImageBlock:
                try writeImage(image)
            case let area as PositionedArea:
                try writeArea(area)
            case let field as FormField:
                out += "<div>"
                writeField(field)
                out += "</div>\n"
            case is ColumnBreak:
                break
            case is PageBreak:
                out += "<div style=\"page-break-after:always\"></div>\n"
            default:
                try report(String(describing: type(of: block)))
            }
        }
    }

    private func style(_ style: ParagraphStyle?) -> String {
        guard let style else { return "" }
        var css = ""
        if let alignment = style.alignment, alignment != .left {
            css += "text-align:\(Self.name(alignment));"
        }
        if let indent = style.leftIndent, indent.points > 0 {
            css += "margin-left:\(Self.number(indent.points, decimals: 2))pt;"
        }
        return css.isEmpty ? "" : " style=\"\(Self.escape(css))\""
    }

    private static func name(_ alignment: TextAlignment) -> String {
        switch alignment {
        case .left: return "left"
        case .center: return "center"
        case .right: return "right"
        case .justify: return "justify"
        }
    }

    private func element(_ tag: String, _ attributes: String, _ inlines: [Inline]) throws {
        out += "<\(tag)\(attributes)>"
        try self.inlines(inlines)
        out += "</\(tag)>\n"
    }

    private func inlines(_ list: [Inline]) throws {
        for inline in list {
            switch inline {
            case let run as TextRun:
                writeRun(run)
            case let link as Hyperlink:
                let allowed = ReaderGuard.isAllowedLinkTarget(link.target)
                if allowed {
                    out += "<a href=\"" + Self.escape(link.target) + "\">"
                } else {
                    try report("a link with a disallowed target (kept as text)")
                }
                try inlines(link.inlines)
                if allowed { out += "</a>" }
            case let bookmark as Bookmark:
                out += "<a id=\"" + Self.escape(bookmark.name) + "\"></a>"
            case is BookmarkEnd:
                break
            case let picture as InlineImage:
                try writeImage(picture.image, inLine: true)
            case let note as Footnote:
                notes.append(note.blocks)
                out += "<sup><a href=\"#note\(notes.count)\">\(notes.count)</a></sup>"
            default:
                try report(String(describing: type(of: inline)))
            }
        }
    }

    private func writeRun(_ run: TextRun) {
        var css = ""
        if let color = run.color { css += "color:" + Self.css(color) + ";" }
        if run.background != nil || run.highlight != nil {
            css += "background-color:" + Self.css((run.background ?? run.highlight)!) + ";"
        }
        if let family = run.fontFamily, !family.isEmpty {
            // A font name comes from foreign files: only name characters, so neither a quote nor a
            // character reference (&#39) can end the CSS string.
            func name(_ family: String) -> String {
                var cleaned = String.UnicodeScalarView()
                cleaned.append(contentsOf: family.unicodeScalars.filter { scalar in
                    switch scalar.properties.generalCategory {
                    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: return true
                    default: return " -_.".unicodeScalars.contains(scalar)
                    }
                })
                return String(cleaned)
            }
            css += "font-family:'" + name(family) + "'"
            // The East Asian font follows as the browser's fallback for the characters the first one lacks.
            if let eastAsian = run.eastAsianFontFamily, !eastAsian.isEmpty { css += ",'" + name(eastAsian) + "'" }
            css += ";"
        }
        if let size = run.fontSize { css += "font-size:\(Self.number(size.points, decimals: 2))pt;" }
        if run.smallCaps == true { css += "font-variant:small-caps;" }
        if run.allCaps == true { css += "text-transform:uppercase;" }

        var tags: [String] = []
        if run.bold == true { tags.append("b") }
        if run.italic == true { tags.append("i") }
        if run.underline == true { tags.append("u") }
        if let strike = run.strikethrough, strike != .none { tags.append("s") }
        if run.baseline == .superscript { tags.append("sup") }
        if run.baseline == .subscript { tags.append("sub") }

        let styled = !css.isEmpty
        if styled { out += "<span style=\"\(Self.escape(css))\">" }
        for tag in tags { out += "<\(tag)>" }
        out += Self.escape(run.text).replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
            .replacingOccurrences(of: "\n", with: "<br>", options: .literal)
            .replacingOccurrences(of: "\t", with: "&emsp;", options: .literal)
        for tag in tags.reversed() { out += "</\(tag)>" }
        if styled { out += "</span>" }
    }

    private func writeList(_ list: ListBlock) throws {
        let ordered = (kinds[list.numberingName] ?? .bullet) == .number
        let tag = ordered ? "ol" : "ul"
        out += "<\(tag)>\n"
        for item in list.items {
            out += "<li>"
            try blocks(item.blocks)
            out += "</li>\n"
        }
        out += "</\(tag)>\n"
    }

    private func writeTable(_ table: TableBlock) throws {
        out += "<table class=\"b\">\n"
        for row in table.rows {
            out += row.keepTogether ? "<tr style=\"break-inside:avoid\">" : "<tr>"
            for cell in row.cells {
                let tag = row.isHeader ? "th" : "td"
                out += "<" + tag
                if cell.columnSpan > 1 { out += " colspan=\"\(cell.columnSpan)\"" }
                if cell.rowSpan > 1 { out += " rowspan=\"\(cell.rowSpan)\"" }
                var css = ""
                if let background = cell.background { css += "background-color:\(Self.css(background));" }
                if cell.alignment != .left { css += "text-align:\(Self.name(cell.alignment));" }
                if !css.isEmpty { out += " style=\"\(Self.escape(css))\"" }
                out += ">"
                try blocks(cell.blocks)
                out += "</\(tag)>"
            }
            out += "</tr>\n"
        }
        out += "</table>\n"
    }

    /// A positioned area (ADR-0048): a box of its size whose items are placed absolutely, text boxes with their text,
    /// rectangles and ellipses with outline and fill, straight horizontal and vertical lines as borders.
    private func writeArea(_ area: PositionedArea) throws {
        if area.wrap != .none { try report("The floating of a positioned area (it stands in the text flow)") }
        out += "<div class=\"area\" style=\"position:relative;width:\(Self.pt(area.width));height:\(Self.pt(area.height))\">\n"
        for item in area.items {
            var css = "position:absolute;box-sizing:border-box;overflow:hidden;left:\(Self.pt(item.offsetX ?? .zero))"
                + ";top:\(Self.pt(item.offsetY ?? .zero));width:\(Self.pt(item.width));height:\(Self.pt(item.height))"
            let border = item.outline.map { outline in
                let dash = item.dash == .solid ? "solid" : item.dash == .dash ? "dashed" : "dotted"
                return "\(Self.pt(item.outlineWidth)) \(dash) \(Self.css(outline))"
            }
            switch item.kind {
            case .line where item.height.points == 0 || item.width.points == 0:
                if item.startArrow != .none || item.endArrow != .none {
                    try report("The arrowheads of a line in a positioned area")
                }
                css += (item.height.points == 0 ? ";border-top:" : ";border-left:") + (border ?? "1pt solid #000")
            case .line, .freeform:
                try report("A slanted line or a freeform shape in a positioned area")
                try writeLabel(item)
                continue
            default:
                if let border { css += ";border:" + border }
                if let fill = item.fill { css += ";background:" + Self.css(fill) }
                if item.kind == .ellipse {
                    css += ";border-radius:50%"
                } else if item.kind == .roundRectangle {
                    css += ";border-radius:" + Self.pt(try Length(points: min(item.width.points, item.height.points) / 6))
                }
            }
            out += "<div style=\"\(css)\">"
            if item.kind == .textBox, let content = item.content {
                out += "\n"
                try blocks(content)
            }
            out += "</div>\n"
            try writeLabel(item)
        }
        out += "</div>\n"
    }

    /// The label of a line or freeform in a positioned area: aligned in its box as in the PDF, outside the box so that it is
    /// not clipped.
    private func writeLabel(_ item: DrawingShape) throws {
        guard item.kind != .textBox, let content = item.content else { return }
        // The aligned edge or middle of the label at the same place in the box, moved by its offsets.
        let (across, shiftX): (Double, String) = switch item.labelHorizontalAlignment {
        case .left: (0, "0")
        case .right: (1, "-100%")
        default: (0.5, "-50%")
        }
        let (down, shiftY): (Double, String) = switch item.labelVerticalAlignment {
        case .top: (0, "0")
        case .bottom: (1, "-100%")
        default: (0.5, "-50%")
        }
        let left = try Length(points: (item.offsetX?.points ?? 0) + item.width.points * across + item.labelOffsetX.points)
        let top = try Length(points: (item.offsetY?.points ?? 0) + item.height.points * down + item.labelOffsetY.points)
        out += "<div style=\"position:absolute;transform:translate(\(shiftX),\(shiftY));white-space:nowrap;left:\(Self.pt(left));top:\(Self.pt(top))\">\n"
        try blocks(content)
        out += "</div>\n"
    }

    /// A form field as the HTML control the reader reads back (ADR-0051), with its size as CSS.
    private func writeField(_ field: FormField) {
        let tag = field.kind == .dropDown ? "select" : field.kind == .text && field.multiline ? "textarea" : "input"
        out += "<" + tag
        if tag == "input" {
            out += " type=\"" + (field.kind == .checkBox ? "checkbox" : field.kind == .radioButton ? "radio" : "text") + "\""
        }
        out += " name=\"" + Self.escape(field.name) + "\""
        if field.kind == .radioButton, let export = field.exportValue {
            out += " value=\"" + Self.escape(export) + "\""
        } else if tag == "input", field.kind == .text, let value = field.value {
            out += " value=\"" + Self.escape(value) + "\""
        }
        if field.isChecked && (field.kind == .checkBox || field.kind == .radioButton) { out += " checked" }
        if let maxLength = field.maxLength { out += " maxlength=\"\(maxLength)\"" }
        if field.readOnly { out += (tag == "input" && field.kind != .text) || tag == "select" ? " disabled" : " readonly" }
        if field.required { out += " required" }
        if let toolTip = field.toolTip { out += " title=\"" + Self.escape(toolTip) + "\"" }
        if field.kind == .text, let placeholder = field.placeholder { out += " placeholder=\"" + Self.escape(placeholder) + "\"" }
        out += " style=\"width:" + Self.pt(field.width) + ";height:" + Self.pt(field.height) + (field.fontSize.map { ";font-size:" + Self.pt($0) } ?? "") + "\">"
        switch tag {
        case "textarea":
            out += Self.escape(field.value ?? "") + "</textarea>"
        case "select":
            for option in field.options ?? [] {
                out += "<option" + (option == field.value ? " selected" : "") + ">" + Self.escape(option) + "</option>"
            }
            out += "</select>"
        default:
            break
        }
    }

    private static func pt(_ length: Length) -> String { number(length.points, decimals: 2) + "pt" }

    private func writeImage(_ image: ImageBlock, inLine: Bool = false) throws {
        try ImageGuard.check(image, limits: options.options.limits)
        if !options.embedImages {
            try report("an image (EmbedImages is off)")
            return
        }

        let mime: String
        switch image.mediaType {
        case .png: mime = "image/png"
        case .jpeg: mime = "image/jpeg"
        case .svg: mime = "image/svg+xml"
        }

        out += (inLine ? "<img style=\"vertical-align:baseline\" src=\"data:" : "<p><img src=\"data:")
        out += "\(mime);base64,\(Data(image.data).base64EncodedString())\" alt=\"" + Self.escape(image.altText ?? "") + "\""
        if let width = image.width { out += " width=\"\(Self.number(width.points / 0.75, decimals: 0))\"" }
        if let height = image.height { out += " height=\"\(Self.number(height.points / 0.75, decimals: 0))\"" }
        out += inLine ? ">" : "></p>\n"
    }
}
