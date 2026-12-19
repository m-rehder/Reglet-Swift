import Foundation
import RegletCore

/// Reads HTML into the content model (ADR-0032): a tolerant subset reader. It maps text, headings,
/// lists, tables, images from `data:` URIs and links; it never fetches anything and drops scripts
/// and styles.
public enum HtmlDocumentReader {
    /// Reads the HTML bytes.
    public static func read(_ input: [UInt8], isCancelled: @escaping () -> Bool = { false }) throws -> ReadResult {
        try ReaderGuard.run("HTML") {
            if isCancelled() { throw RegletError.write("The read operation was cancelled.") }
            let warnings = HtmlWarnings()
            let html = HtmlEncoding.decode(input) { warnings.add($0) }
            let root = try HtmlParser.parse(html)
            try HtmlStylesheet.apply(root, warn: { warnings.add($0) }, isCancelled: isCancelled)
            return try HtmlConverter(warnings, isCancelled).convert(root)
        }
    }
}

package final class HtmlWarnings {
    package var items: [ReadWarning] = []
    // Beside the list: searching it for each of many different warnings was quadratic.
    private var seen = Set<String>()

    package init() {}

    package func add(_ message: String) {
        if seen.insert(message).inserted { items.append(ReadWarning(message)) }
    }
}

/// Finds the character set of an HTML byte stream: a byte order mark, then a meta tag in the first 1,024 bytes.
package enum HtmlEncoding {
    package static func decode(_ bytes: [UInt8], warn: (String) -> Void) -> String {
        if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
            return String(decoding: bytes[3...], as: UTF8.self)
        }
        if bytes.count >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE { return utf16(bytes[2...], bigEndian: false) }
        if bytes.count >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF { return utf16(bytes[2...], bigEndian: true) }

        let head = Array(bytes.prefix(1024))
        let pattern = Array("charset".utf8)
        var index = -1
        var i = 0
        while i + pattern.count <= head.count {
            var match = true
            for k in 0..<pattern.count {
                var b = head[i + k]
                if b >= 65 && b <= 90 { b += 32 }
                if b != pattern[k] { match = false; break }
            }
            if match { index = i; break }
            i += 1
        }
        if index >= 0 {
            var start = index + pattern.count
            while start < head.count && (head[start] == 61 || head[start] == 32 || head[start] == 34 || head[start] == 39) { start += 1 }
            var end = start
            while end < head.count && (isLetterOrDigit(head[end]) || head[end] == 45 || head[end] == 95) { end += 1 }
            let name = String(head[start..<end].map { Character(Unicode.Scalar($0)) })
            switch name.lowercased() {
            case "utf-8", "utf8", "":
                break
            case "iso-8859-1", "latin1", "windows-1252", "cp1252", "us-ascii", "ascii":
                return windows1252(bytes)
            case "utf-16", "utf-16le":
                return utf16(bytes[...], bigEndian: false)
            case "utf-16be":
                return utf16(bytes[...], bigEndian: true)
            default:
                warn("HTML: the character set the file names is not known; the file is read as UTF-8.")
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// `char.IsLetterOrDigit` on a Latin-1 character.
    private static func isLetterOrDigit(_ b: UInt8) -> Bool {
        if b < 128 { return (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) }
        return Character(Unicode.Scalar(b)).isLetter || Character(Unicode.Scalar(b)).isNumber
    }

    private static func utf16(_ bytes: ArraySlice<UInt8>, bigEndian: Bool) -> String {
        let b = Array(bytes)
        var units: [UInt16] = []
        var i = 0
        while i + 1 < b.count {
            units.append(bigEndian ? UInt16(b[i]) << 8 | UInt16(b[i + 1]) : UInt16(b[i + 1]) << 8 | UInt16(b[i]))
            i += 2
        }
        return String(decoding: units, as: UTF16.self)
    }

    package static func windows1252(_ bytes: [UInt8]) -> String {
        String(decoding: Windows1252.decode(bytes), as: UTF16.self)
    }
}

/// Walks the parsed tree and builds the blocks.
package final class HtmlConverter {
    private static let bulletList = "html-bullet"
    private static let numberList = "html-number"
    private static let baseSize = 11.0
    private static let blockTags: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "table", "pre", "blockquote", "hr", "center", "section",
        "article", "aside", "header", "footer", "nav", "main", "figure", "figcaption", "address", "form", "fieldset", "dl", "dt", "dd",
        "details", "summary", "li", "body", "html",
    ]
    private static let skipped: Set<String> = ["script", "style", "head", "noscript", "template", "meta", "link", "title"]
    private static let embedded: Set<String> = ["iframe", "object", "embed", "video", "audio", "canvas", "svg", "math", "map"]
    private static let formControls: Set<String> = ["input", "select", "textarea", "button", "datalist"]
    /// The input types of HTML that are not form fields here.
    private static let inputTypes: Set<String> = [
        "button", "color", "date", "datetime-local", "file", "hidden", "image", "month", "range", "reset", "submit", "time", "week",
    ]

    private let warnings: HtmlWarnings
    private let media = ReaderGuard.MediaBudget()
    private let isCancelled: () -> Bool
    private var blocks = 0
    private var usesBullet = false
    private var usesNumber = false
    private var title: String?

    package init(_ warnings: HtmlWarnings, _ isCancelled: @escaping () -> Bool) {
        self.warnings = warnings
        self.isCancelled = isCancelled
    }

    private func warn(_ message: String) { warnings.add(message) }

    package func convert(_ root: HtmlNode) throws -> ReadResult {
        title = Self.findTitle(root)
        var output: [Block] = []
        let builder = Builder(nil)
        try flow(root, HtmlFormat(), builder, &output, 0)
        try flush(builder, &output)
        if output.isEmpty { output.append(Paragraph(TextRun(text: ""))) }

        var numbering: [NumberingDefinition] = []
        func levels(_ kind: ListKind) throws -> [NumberingLevel] {
            try (0..<NumberingDefinition.maxLevels).map { _ in try NumberingLevel(kind: kind) }
        }
        if usesBullet { numbering.append(try NumberingDefinition(name: Self.bulletList, levels: levels(.bullet))) }
        if usesNumber { numbering.append(try NumberingDefinition(name: Self.numberList, levels: levels(.number))) }

        let document = try PortableDocument(
            DocumentMetadata(title: title), sections: [Section(blocks: output)], numbering: numbering)
        return ReadResult(document: document, warnings: warnings.items)
    }

    private static func findTitle(_ root: HtmlNode) -> String? {
        var stack: [HtmlNode] = [root]
        while let node = stack.popLast() {
            if node.name == "title" {
                let t = HtmlStyles.trim(collapse(node.textContent()))
                return t.isEmpty ? nil : t
            }
            if node.name == "svg" || node.name == "math" || node.name == "template" { continue }
            for child in node.children.reversed() { stack.append(child) }
        }
        return nil
    }

    /// The paragraph that is being built: its inlines, the open run and the images that follow it.
    private final class Builder {
        let style: ParagraphStyle?
        var inlines: [Inline] = []
        var images: [Block] = []
        var runFormat: HtmlFormat?
        var run = ""
        var pendingSpace = false
        /// The format around the first page field; fields have no format of their own and take the paragraph's.
        var fieldFormat: HtmlFormat?
        /// How often the inlines were flushed into a paragraph (a block inside a link does that).
        var flushes = 0

        init(_ style: ParagraphStyle?) { self.style = style }

        var hasContent: Bool { !inlines.isEmpty || !run.isEmpty }
    }

    private static func isSpace(_ s: Unicode.Scalar) -> Bool {
        s == " " || s == "\t" || s == "\n" || s == "\r" || s == "\u{0C}"
    }

    private static func collapse(_ text: String) -> String {
        var builder = String.UnicodeScalarView()
        var space = false
        for c in text.unicodeScalars {
            if isSpace(c) { space = true; continue }
            if space { builder.append(" "); space = false }
            builder.append(c)
        }
        if space { builder.append(" ") }
        return String(builder)
    }

    private func makeRun(_ text: String, _ format: HtmlFormat) throws -> TextRun {
        try TextRun(
            text: text,
            bold: format.bold ? true : nil,
            italic: format.italic ? true : nil,
            underline: format.underline ? true : nil,
            strikethrough: format.strike ? .single : nil,
            baseline: format.baseline,
            background: format.background,
            fontFamily: format.family,
            fontSize: try format.size.map { try Length(points: $0) },
            color: format.color)
    }

    private func closeRun(_ builder: Builder) throws {
        if !builder.run.isEmpty, let format = builder.runFormat {
            builder.inlines.append(try makeRun(builder.run, format))
        }
        builder.run = ""
        builder.runFormat = nil
    }

    private func append(_ builder: Builder, _ text: String, _ format: HtmlFormat) throws {
        if text.isEmpty { return }
        if builder.runFormat != nil && builder.runFormat != format { try closeRun(builder) }
        builder.runFormat = format
        builder.run += text
    }

    private func appendText(_ builder: Builder, _ raw: String, _ format: HtmlFormat) throws {
        if format.preformatted {
            let text = raw.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
                .replacingOccurrences(of: "\r", with: "\n", options: .literal)
                .replacingOccurrences(of: "\u{0C}", with: "", options: .literal)
            try append(builder, text, format)
            return
        }

        var text = String.UnicodeScalarView()
        var last = builder.pendingSpace || !builder.hasContent
        for c in raw.unicodeScalars {
            let space = Self.isSpace(c)
            if space && last { continue }
            text.append(space ? " " : c)
            last = space
        }
        builder.pendingSpace = last
        try append(builder, String(text), format)
    }

    private func trimmedLast(_ builder: Builder) throws {
        if let lastRun = builder.inlines.last as? TextRun, lastRun.text.hasSuffix(" ") {
            var trimmed = lastRun.text
            while trimmed.hasSuffix(" ") { trimmed.removeLast() }
            builder.inlines.removeLast()
            if !trimmed.isEmpty { builder.inlines.append(try copy(lastRun, trimmed)) }
        }
    }

    private func flush(_ builder: Builder, _ output: inout [Block]) throws {
        try closeRun(builder)
        try trimmedLast(builder)
        if !builder.inlines.isEmpty {
            try count()
            var style = builder.style ?? ParagraphStyle.default
            if let field = builder.fieldFormat, style.fontSize == nil, style.fontFamily == nil {
                style.fontSize = try field.size.map { try Length(points: $0) }
                style.fontFamily = field.family
                // The field takes the paragraph's font; text without a size or font of its own keeps the default it had.
                builder.inlines = try pin(builder.inlines, size: style.fontSize != nil, family: style.fontFamily != nil)
            }
            // A browser puts a paragraph's top margin after a table; the model only has the space after paragraphs.
            if output.last is TableBlock, style.spaceBefore == nil { style.spaceBefore = Typography.paragraphSpaceAfter }
            output.append(Paragraph(inlines: builder.inlines, style: style))
        }
        output.append(contentsOf: builder.images)
        builder.inlines.removeAll()
        builder.images.removeAll()
        builder.pendingSpace = false
        builder.fieldFormat = nil
        builder.flushes += 1
    }

    private func copy(_ run: TextRun, _ text: String) throws -> TextRun {
        try copy(run, text, fontSize: run.fontSize, fontFamily: run.fontFamily)
    }

    private func copy(_ run: TextRun, _ text: String, fontSize: Length?, fontFamily: String?) throws -> TextRun {
        try TextRun(
            text: text, bold: run.bold, italic: run.italic, underline: run.underline, strikethrough: run.strikethrough,
            baseline: run.baseline, background: run.background, fontFamily: fontFamily, fontSize: fontSize,
            color: run.color)
    }

    /// The inlines with the document's default size and font on text runs (also in links) that have none.
    private func pin(_ inlines: [Inline], size: Bool, family: Bool) throws -> [Inline] {
        try inlines.map { inline in
            if let run = inline as? TextRun, (size && run.fontSize == nil) || (family && run.fontFamily == nil) {
                return try copy(run, run.text,
                                fontSize: run.fontSize ?? (size ? DocumentDefaults.default.fontSize : nil),
                                fontFamily: run.fontFamily ?? (family ? DocumentDefaults.default.fontFamily : nil))
            }
            if let link = inline as? Hyperlink { return try Hyperlink(target: link.target, inlines: try pin(link.inlines, size: size, family: family)) }
            return inline
        }
    }

    private func count() throws {
        blocks += 1
        if blocks > ResourceLimits.default.maxBlocks {
            throw RegletError.validation("The HTML document has too many blocks.")
        }
    }

    private func flow(_ node: HtmlNode, _ format: HtmlFormat, _ builder: Builder, _ output: inout [Block], _ listDepth: Int) throws {
        if isCancelled() { throw RegletError.write("The read operation was cancelled.") }
        ReaderGuard.ensureStack()
        for child in node.children {
            if child.isText {
                try appendText(builder, child.text, format)
                continue
            }

            let name = child.name!
            if Self.skipped.contains(name) { continue }
            if Self.embedded.contains(name) {
                warn("HTML: <\(name)> is not mapped when reading.")
                continue
            }
            if Self.formControls.contains(name) {
                // A field is a block (ADR-0051): the paragraph so far ends before it, as DOCX and ODT place a field.
                if let field = try readField(child, format) {
                    try flush(builder, &output)
                    try count()
                    output.append(field)
                }
                continue
            }
            if name == "br" {
                try append(builder, "\n", format)
                builder.pendingSpace = true
                continue
            }
            if name == "img" {
                try readImage(child, format, builder)
                continue
            }
            if Self.blockTags.contains(name) || name == "caption" {
                try flush(builder, &output)
                try block(child, format, &output, listDepth, builder.style)
                continue
            }

            let inner = HtmlStyles.apply(format, child, Self.baseSize)
            if let field = child.attribute("data-field"), let pageField = Self.pageField(field) {
                // <span data-field="page"> and "pages": the content is only a placeholder for the browser.
                try closeRun(builder)
                builder.inlines.append(pageField)
                if builder.fieldFormat == nil { builder.fieldFormat = inner }
                builder.pendingSpace = false
                continue
            }

            if name == "a", let href = child.attribute("href"), !href.allSatisfy(\.isWhitespace) {
                try closeRun(builder)
                var start = builder.inlines.count
                let flushes = builder.flushes
                try flow(child, inner, builder, &output, listDepth)
                try closeRun(builder)
                // A block inside the link flushed the inlines before it: the link holds what follows the block.
                if builder.flushes != flushes { start = 0 }
                let linked = Array(builder.inlines[start...])
                if !linked.isEmpty && ReaderGuard.isAllowedLinkTarget(href) {
                    builder.inlines.removeSubrange(start...)
                    builder.inlines.append(try Hyperlink(target: HtmlStyles.trim(href), inlines: linked))
                } else if !linked.isEmpty {
                    warn("HTML: a link with a disallowed target is read as text.")
                }
                continue
            }

            try flow(child, inner, builder, &output, listDepth)
        }
    }

    private func block(_ element: HtmlNode, _ format: HtmlFormat, _ output: inout [Block], _ listDepth: Int, _ outerStyle: ParagraphStyle?) throws {
        // A page break before or after a block (CSS page-break-* or break-*), as the HTML writer writes one.
        let css = HtmlStyles.declarations(element.attribute("style"))
        func breaks(_ side: String) -> Bool {
            css["page-break-" + side]?.lowercased() == "always" || css["break-" + side]?.lowercased() == "page"
        }
        if breaks("before") {
            try count()
            output.append(PageBreak())
        }
        try blockContent(element, format, &output, listDepth, outerStyle)
        if breaks("after") {
            try count()
            output.append(PageBreak())
        }
    }

    private func blockContent(_ element: HtmlNode, _ format: HtmlFormat, _ output: inout [Block], _ listDepth: Int, _ outerStyle: ParagraphStyle?) throws {
        let name = element.name!
        let inner = HtmlStyles.apply(format, element, Self.baseSize)
        if Self.isArea(element) {
            try readArea(element, inner, &output, listDepth)
            return
        }
        var style = HtmlStyles.paragraph(of: element, outerStyle)
        if ["p", "h1", "h2", "h3", "h4", "h5", "h6"].contains(name) {
            // Only the element's own paragraph takes its top and bottom margin (a div's would go to every paragraph in it).
            let (top, bottom, _) = HtmlStyles.margins(element, inner.size ?? Self.baseSize)
            let heading = name.hasPrefix("h")
            if top != nil || bottom != nil {
                var spaced = style ?? .default
                // A heading with one margin keeps the default of the other (the PDF takes both defaults only when neither is set).
                spaced.spaceBefore = try top.map { try Length(points: $0) } ?? (heading ? Typography.headingSpaceBefore : nil)
                spaced.spaceAfter = try bottom.map { try Length(points: $0) } ?? (heading ? Typography.headingSpaceAfter : nil)
                style = spaced
            }
        }
        switch name {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let builder = Builder(nil)
            try flow(element, inner, builder, &output, listDepth)
            try closeRun(builder)
            try trimmedLast(builder)
            if !builder.inlines.isEmpty {
                try count()
                let level = HeadingLevel(rawValue: Int(name.utf8.last! - 48))!
                output.append(Heading(level, inlines: builder.inlines, style: (style ?? .default).with(styleName: Heading.styleName(for: level))))
            }
            output.append(contentsOf: builder.images)
        case "ul", "ol":
            try readList(element, inner, &output, listDepth + 1)
        case "table":
            try readTable(element, inner, &output)
        case "pre":
            let builder = Builder(style)
            var text = element.textContent()
            if text.unicodeScalars.first == "\n" { text.unicodeScalars.removeFirst() }
            var preformatted = inner
            preformatted.preformatted = true
            preformatted.family = inner.family ?? "Courier New"
            while text.unicodeScalars.last == "\n" { text.unicodeScalars.removeLast() }
            try append(builder, text, preformatted)
            try flush(builder, &output)
        case "hr":
            warn("HTML: a horizontal rule is not mapped when reading.")
        case "blockquote":
            var quote = style ?? ParagraphStyle.default
            quote.leftIndent = try Length(points: (style?.leftIndent?.points ?? 0) + 36)
            try container(element, inner, quote, &output, listDepth)
        case "center":
            var centered = style ?? ParagraphStyle.default
            centered.alignment = .center
            try container(element, inner, centered, &output, listDepth)
        case "dd":
            var indented = style ?? ParagraphStyle.default
            indented.leftIndent = try Length(points: 36)
            try container(element, inner, indented, &output, listDepth)
        default:
            try container(element, inner, style, &output, listDepth)
        }
    }

    /// A box with a height and position:relative whose element children are placed absolutely (ADR-0048).
    private static func isArea(_ element: HtmlNode) -> Bool {
        let style = HtmlStyles.declarations(element.attribute("style"))
        return style["position"].map(HtmlStyles.trim) == "relative" && style["height"] != nil
            && element.children.contains { !$0.isText && absolute($0) }
    }

    private static func absolute(_ element: HtmlNode) -> Bool {
        HtmlStyles.declarations(element.attribute("style"))["position"].map(HtmlStyles.trim) == "absolute"
    }

    /// A positioned area (ADR-0048): each absolutely placed child becomes a text box at its left/top with its width and
    /// height (its text, border and background), a box without text a rectangle, a box of no height or width a line.
    /// The area is as wide as its width, else as its items reach.
    private func readArea(_ element: HtmlNode, _ format: HtmlFormat, _ output: inout [Block], _ listDepth: Int) throws {
        let style = HtmlStyles.declarations(element.attribute("style"))
        let height = HtmlStyles.parseLength(style["height"], Self.baseSize) ?? 0
        var items: [DrawingShape] = []
        for child in element.children {
            if child.isText {
                if !HtmlStyles.trim(child.text).isEmpty {
                    warn("HTML: text in a positioned area outside its placed boxes is not read.")
                }
                continue
            }
            if !Self.absolute(child) {
                warn("HTML: an element in a positioned area that is not placed absolutely is not read.")
                continue
            }
            if let item = try item(child, format, listDepth, height) { items.append(item) }
        }

        let width: Double
        if let given = HtmlStyles.parseLength(style["width"], 0), !HtmlStyles.trim(style["width"]!).hasSuffix("%") {
            width = given
        } else {
            width = items.map { ($0.offsetX?.points ?? 0) + $0.width.points }.max() ?? 1
        }
        if height <= 0 || width <= 0 || !width.isFinite || !height.isFinite || items.count > PositionedArea.maxItems {
            warn("HTML: a positioned area without a height or with too many items is not read.")
            return
        }
        try count()
        output.append(try PositionedArea(width: Length(points: width), height: Length(points: height), items: items))
    }

    private var fields = 0

    private static func resized(_ field: FormField, _ width: Length, _ height: Length) throws -> FormField {
        try FormField(field.kind, name: field.name, width: width, height: height, options: field.options, value: field.value,
            isChecked: field.isChecked, exportValue: field.exportValue, multiline: field.multiline, maxLength: field.maxLength,
            readOnly: field.readOnly, required: field.required, fontSize: field.fontSize, toolTip: field.toolTip,
            placeholder: field.placeholder)
    }

    /// A form control as a form field (ADR-0051): `input` of type text (and the other text types), checkbox or radio,
    /// `select` and `textarea`; the name from `name` (else `id`, else a number), the value, the checked state, the
    /// options, `maxlength`, `readonly` (or `disabled`), `required`, `title` as tool tip, and the size from the CSS
    /// `width` and `height`. Buttons, hidden and file inputs are reported and left out.
    private func readField(_ element: HtmlNode, _ parent: HtmlFormat) throws -> FormField? {
        let name = element.name!
        let type = name == "input" ? HtmlStyles.trim(element.attribute("type") ?? "text").lowercased() : name
        let kind: FormFieldKind
        switch type {
        case "text", "email", "tel", "url", "number", "date", "search", "password", "textarea": kind = .text
        case "checkbox": kind = .checkBox
        case "radio": kind = .radioButton
        case "select": kind = .dropDown
        default:
            // Only a type HTML knows is named: the warnings carry no values of the file, and each other one would be its own.
            warn("HTML: a <\(name)\(name == "input" && Self.inputTypes.contains(type) ? " type=\"\(type)\"" : "")> is not a form field Reglet writes; it is left out.")
            return nil
        }

        // A field name has no period (it separates the levels of a PDF field name); empty names get a number.
        var fieldName = HtmlStyles.trim(element.attribute("name") ?? element.attribute("id") ?? "").replacingOccurrences(of: ".", with: "_")
        if fieldName.isEmpty {
            fields += 1
            fieldName = "Field\(fields)"
        }

        let style = HtmlStyles.declarations(element.attribute("style"))
        let format = HtmlStyles.apply(parent, element, Self.baseSize) // the control's own font size
        let size = format.size ?? Self.baseSize
        func length(_ property: String) throws -> Length? {
            guard let raw = style[property], !HtmlStyles.trim(raw).hasSuffix("%"), let points = HtmlStyles.parseLength(raw, size), points > 1, points < 5000 else { return nil }
            return try Length(points: points)
        }
        let entries = element.children.flatMap { $0.name == "optgroup" ? $0.children : [$0] }.filter { $0.name == "option" }
        let options = kind == .dropDown ? entries.map { HtmlStyles.trim(Self.collapse($0.textContent())) }.filter { !$0.isEmpty } : nil
        if let options, options.isEmpty {
            warn("HTML: a <select> without options is left out.")
            return nil
        }
        var value: String?
        switch kind {
        case .text:
            if name == "textarea" {
                // A text area drops one line break right after its start tag, as HTML does.
                let text = element.textContent()
                // "\r\n" is one Character in Swift, so dropping the first drops the whole break.
                value = text.hasPrefix("\r\n") || text.hasPrefix("\n") ? String(text.dropFirst()) : text
            } else {
                value = element.attribute("value")
            }
        case .dropDown:
            value = entries.filter { $0.attribute("selected") != nil }.map { HtmlStyles.trim(Self.collapse($0.textContent())) }.first { !$0.isEmpty }
        default:
            value = nil
        }
        let maxLength = HtmlStyles.parseDigits(element.attribute("maxlength")).flatMap { $0 > 0 && kind == .text ? $0 : nil }
        do {
            let field = try FormField(
                kind, name: fieldName, width: try length("width"), height: try length("height"), options: options, value: value,
                isChecked: element.attribute("checked") != nil,
                exportValue: kind == .radioButton ? element.attribute("value") ?? "on" : nil,
                multiline: name == "textarea", maxLength: maxLength,
                readOnly: element.attribute("readonly") != nil || element.attribute("disabled") != nil,
                required: element.attribute("required") != nil,
                fontSize: try format.size.map { try Length(points: $0) },
                toolTip: element.attribute("title").flatMap { $0.isEmpty ? nil : $0 },
                placeholder: kind == .text ? element.attribute("placeholder").flatMap { $0.isEmpty ? nil : $0 } : nil)
            if type == "password" || type == "date" || type == "number" {
                warn("HTML: an <input type=\"\(type)\"> is read as a plain text field.")
            }
            return field
        } catch let error as RegletError {
            warn("HTML: a form field is left out: \(error.description)")
            return nil
        }
    }

    private func item(_ child: HtmlNode, _ format: HtmlFormat, _ listDepth: Int, _ areaHeight: Double) throws -> DrawingShape? {
        let style = HtmlStyles.declarations(child.attribute("style"))
        func size(_ name: String) -> Double? { HtmlStyles.parseLength(style[name], Self.baseSize).map { max(0, $0) } }
        let left = size("left") ?? 0
        let top = size("top") ?? 0
        let width = size("width") ?? 0
        let height = size("height") ?? max(0, areaHeight - top)
        let (outline, outlineWidth) = Self.border(style["border"] ?? style["border-top"] ?? style["border-left"])
        let fill = HtmlStyles.parseColor(style["background-color"] ?? style["background"])
        var blocks: [Block] = []
        try container(child, HtmlStyles.apply(format, child, Self.baseSize), HtmlStyles.paragraph(of: child, nil), &blocks, listDepth)
        if !TextBoxContent.holds(blocks) {
            warn("HTML: a positioned box holds paragraphs, headings, form fields, and lists and tables of them; a picture in it stands in a paragraph, other content is not read.")
            blocks = try TextBoxContent.flatten(blocks).blocks
        }
        // A box that holds only a field is the field's frame (ADR-0051): the field takes the box's size.
        if blocks.count == 1, let only = blocks[0] as? FormField, width > 1, height > 1 {
            blocks[0] = try Self.resized(only, Length(points: width), Length(points: height))
        }

        let kind: ShapeKind = !blocks.isEmpty ? .textBox : width == 0 || height == 0 ? .line : .rectangle
        if (kind == .line && (outline == nil || (width == 0 && height == 0)))
            || (kind == .textBox && (width == 0 || height == 0))
            || (kind == .rectangle && outline == nil && fill == nil) {
            return nil
        }
        return try DrawingShape(
            kind, width: Length(points: width), height: Length(points: height),
            content: kind == .textBox ? blocks : nil, fill: fill, outline: outline,
            outlineWidth: Length(points: (outlineWidth ?? 0) > 0 ? outlineWidth! : 1),
            offsetX: Length(points: left), offsetY: Length(points: top))
    }

    /// A CSS border shorthand ("0.5pt solid #000"): its colour (black when none is given) and width.
    private static func border(_ value: String?) -> (color: Color?, width: Double?) {
        guard let value, !HtmlStyles.trim(value).isEmpty, value.range(of: "none", options: .caseInsensitive) == nil else {
            return (nil, nil)
        }
        var width: Double?
        var color: Color?
        for part in value.split(separator: " ") {
            if part.first!.isASCII && (part.first!.isNumber || part.first == ".") {
                width = HtmlStyles.parseLength(String(part), baseSize)
            } else {
                color = color ?? HtmlStyles.parseColor(String(part))
            }
        }
        return (color ?? Color(r: 0, g: 0, b: 0), width)
    }

    private func container(_ element: HtmlNode, _ format: HtmlFormat, _ style: ParagraphStyle?, _ output: inout [Block], _ listDepth: Int) throws {
        let builder = Builder(style)
        try flow(element, format, builder, &output, listDepth)
        try flush(builder, &output)
    }

    private static func pageField(_ name: String) -> Inline? {
        switch HtmlStyles.trim(name).lowercased() {
        case "page": return PageNumberField()
        case "pages": return PageCountField()
        default: return nil
        }
    }

    private func readList(_ list: HtmlNode, _ format: HtmlFormat, _ output: inout [Block], _ level: Int) throws {
        let ordered = list.name == "ol"
        usesBullet = usesBullet || !ordered
        usesNumber = usesNumber || ordered
        var items: [ListItem] = []
        for li in list.children where li.name == "li" {
            let inner = HtmlStyles.apply(format, li, Self.baseSize)
            var blocks: [Block] = []
            let builder = Builder(HtmlStyles.paragraph(of: li, nil))
            try flow(li, inner, builder, &blocks, level)
            try flush(builder, &blocks)
            if blocks.isEmpty { blocks.append(Paragraph(TextRun(text: ""))) }
            items.append(ListItem(blocks: blocks))
        }

        if items.isEmpty { return }
        try count()
        output.append(try ListBlock(
            numberingName: ordered ? Self.numberList : Self.bulletList, items: items,
            nestingLevel: min(level, ListBlock.maxNestingLevel)))
    }

    private func readTable(_ table: HtmlNode, _ format: HtmlFormat, _ output: inout [Block]) throws {
        var rows: [(row: HtmlNode, inHead: Bool)] = []
        for child in table.children {
            if child.name == "tr" {
                rows.append((child, false))
            } else if child.name == "thead" || child.name == "tbody" || child.name == "tfoot" {
                for row in child.children where row.name == "tr" { rows.append((row, child.name == "thead")) }
            } else if child.name == "caption" {
                var caption: [Block] = []
                try container(child, format, nil, &caption, 0)
                output.append(contentsOf: caption)
            }
        }

        var cellCount = 0
        var tableRows: [TableRow] = []
        for (row, inHead) in rows {
            var cells: [TableCell] = []
            var allHeader = true
            for cell in row.children where cell.name == "td" || cell.name == "th" {
                allHeader = allHeader && cell.name == "th"
                cellCount += 1
                if cellCount > ResourceLimits.default.maxTableCells {
                    throw RegletError.validation("The HTML table has too many cells.")
                }

                var inner = HtmlStyles.apply(format, cell, Self.baseSize)
                if cell.name == "th" { inner.bold = true }
                var blocks: [Block] = []
                let builder = Builder(HtmlStyles.paragraph(of: cell, nil))
                try flow(cell, inner, builder, &blocks, 0)
                try flush(builder, &blocks)
                if blocks.isEmpty { blocks.append(Paragraph(TextRun(text: ""))) }

                cells.append(try TableCell(
                    blocks: blocks,
                    alignment: HtmlStyles.alignment(of: cell) ?? .left,
                    columnSpan: Self.span(cell.attribute("colspan")),
                    rowSpan: Self.span(cell.attribute("rowspan")),
                    background: HtmlStyles.background(of: cell)))
            }

            if !cells.isEmpty { tableRows.append(try TableRow(cells: cells, isHeader: inHead || allHeader)) }
        }

        if tableRows.isEmpty { return }

        try count()
        // As in a browser: no grid without a border attribute, columns sized by their content unless widths are given.
        let border: ParagraphBorder = (HtmlStyles.parseDigits(table.attribute("border")).map { $0 > 0 } ?? false) ? try ParagraphBorder() : .none
        let percents = columnPercents(table, rows, tableRows)
        // table-layout:fixed as in a browser: the widths of the first row (or col elements), the rest shared equally,
        // whatever the content; a word wider than its column breaks inside.
        let fixedLayout = HtmlStyles.declarations(table.attribute("style"))["table-layout"].map { HtmlStyles.trim($0).lowercased() == "fixed" } ?? false
        do {
            output.append(try TableBlock(
                rows: tableRows, border: border, widthPercent: Self.tableWidthPercent(table),
                fixedColumnWidths: fixedLayout, columnWidthPercents: percents, autoFit: percents == nil && !fixedLayout))
        } catch is RegletError {
            warn("HTML: a table with inconsistent rows is read as text.")
            for cell in tableRows.flatMap({ $0.cells }) { output.append(contentsOf: cell.blocks) }
        }
    }

    /// Column widths in percent from `col` elements or, without them, from the cells of the first row; columns
    /// without a width share the rest. Nil when no column has a percent width or the widths do not fit the table.
    // shortcut: only percent widths are read (pixel widths are ignored); add pixels when templates need fixed widths.
    private func columnPercents(_ table: HtmlNode, _ rows: [(row: HtmlNode, inHead: Bool)], _ tableRows: [TableRow]) -> [Double]? {
        let cols = table.children.flatMap { $0.name == "colgroup" ? $0.children : [$0] }.filter { $0.name == "col" }
        // The width of a col applies to each column it spans; the width of a cell to all its columns together.
        let sources: [(node: HtmlNode, span: Int, share: Int)] = !cols.isEmpty
            ? cols.map { ($0, Self.span($0.attribute("span")), 1) }
            : (rows.first?.row.children ?? []).filter { $0.name == "td" || $0.name == "th" }.map {
                let span = Self.span($0.attribute("colspan"))
                return ($0, span, span)
            }
        let columns = tableRows.map { $0.cells.reduce(0) { $0 + $1.columnSpan } }.max() ?? 0
        var declared: [Double?] = []
        for source in sources {
            // More declared columns than the table has cannot fit; stop before many col spans grow the list.
            if declared.count > columns { break }
            let percent = Self.percent(source.node).map { $0 / Double(source.share) }
            declared.append(contentsOf: repeatElement(percent, count: source.span))
        }

        if declared.allSatisfy({ $0 == nil }) { return nil }
        let known = declared.reduce(0) { $0 + ($1 ?? 0) }
        let missing = declared.filter { $0 == nil }.count
        if declared.count != columns || known > 100 + 1e-9 || (missing > 0 && known >= 100) {
            warn("HTML: column widths that do not fit the table are ignored.")
            return nil
        }

        return declared.map { $0 ?? (100 - known) / Double(missing) }
    }

    /// The width of a table in percent of the text width: a percent width as it is, an absolute one (cm, mm, in, pt, px)
    /// against the text width of the default page, at most 100 % (a table wider than the text shrinks to it).
    // shortcut: an absolute width is measured against the default page (A4, 1 in margins), not the section's; a page set
    // later with other margins changes the result only for tables narrower than the text.
    private static func tableWidthPercent(_ table: HtmlNode) -> Double? {
        if let percent = percent(table) { return percent <= TableBlock.maxWidthPercent ? percent : nil }
        guard let raw = HtmlStyles.declarations(table.attribute("style"))["width"] ?? table.attribute("width") else { return nil }
        let value = HtmlStyles.trim(raw)
        guard !value.hasSuffix("%"), !value.lowercased().hasSuffix("em"), let points = HtmlStyles.parseLength(value, baseSize), points > 0 else { return nil }
        let textWidth = PageSize.a4.width.points - PageMargins.normal.left.points - PageMargins.normal.right.points
        return min(100, max(1, points / textWidth * 100))
    }

    /// A width in percent from the `style` or the `width` attribute; nil for other units.
    /// Below 0.1 % a browser keeps the content's width; the column is one without a width of its own.
    private static func percent(_ element: HtmlNode) -> Double? {
        guard let raw = HtmlStyles.declarations(element.attribute("style"))["width"] ?? element.attribute("width") else { return nil }
        let value = HtmlStyles.trim(raw)
        guard value.hasSuffix("%"), let percent = HtmlStyles.parseDouble(String(value.dropLast())), percent.isFinite, percent >= 0.1 else { return nil }
        return percent
    }

    private static func span(_ value: String?) -> Int {
        HtmlStyles.parseDigits(value).map { min(max($0, 1), TableCell.maxSpan) } ?? 1
    }

    private func readImage(_ element: HtmlNode, _ format: HtmlFormat, _ builder: Builder) throws {
        let alt = element.attribute("alt") ?? ""
        guard let image = dataUri(element.attribute("src")) else {
            // A data: URI that cannot be read has been reported where it was decoded.
            if element.attribute("src")?.lowercased().hasPrefix("data:") != true {
                warn("HTML: an image that is not a data: URI is not read (nothing is fetched).")
            }
            if !alt.isEmpty { try appendText(builder, alt, format) }
            return
        }

        try count()
        do {
            let block = try ImageBlock(
                image.data, mediaType: image.type, altText: alt.isEmpty ? nil : alt,
                width: Self.pixelLength(element.attribute("width")),
                height: Self.pixelLength(element.attribute("height")))
            try closeRun(builder)
            builder.images.append(block)
        } catch is RegletError {
            warn("HTML: an image that cannot be decoded is not read.")
            if !alt.isEmpty { try appendText(builder, alt, format) }
        }
    }

    private static func pixelLength(_ value: String?) -> Length? {
        guard let value else { return nil }
        var text = HtmlStyles.trim(value)
        if text.lowercased().hasSuffix("px") { text = String(text.dropLast(2)) }
        guard let pixels = HtmlStyles.parseDouble(text), pixels > 0, pixels < 100_000 else { return nil }
        return try? Length(points: pixels * 0.75)
    }

    private func dataUri(_ source: String?) -> (data: [UInt8], type: ImageMediaType)? {
        Self.decodeDataUri(source, media: media, warn: { [weak self] in self?.warn($0) })
    }

    /// The picture of a `data:` URI (PNG, JPEG, SVG; GIF, BMP, TIFF and metafiles converted), charged against `media`.
    package static func decodeDataUri(_ source: String?, media: ReaderGuard.MediaBudget, warn: @escaping (String) -> Void) -> (data: [UInt8], type: ImageMediaType)? {
        guard let source, source.lowercased().hasPrefix("data:") else { return nil }
        guard let comma = source.firstIndex(of: ",") else {
            warn("HTML: an image data: URI cannot be decoded.")
            return nil
        }
        let header = source[source.index(source.startIndex, offsetBy: 5)..<comma].lowercased()
        let type: ImageMediaType
        switch header.split(separator: ";", omittingEmptySubsequences: false).first.map(String.init) ?? "" {
        case "image/png": type = .png
        case "image/jpeg", "image/jpg": type = .jpeg
        case "image/svg+xml": type = .svg
        // Converted to PNG below (ADR-0053).
        case "image/gif", "image/bmp", "image/x-ms-bmp", "image/tiff": type = .png
        default:
            warn("HTML: an image of a type other than PNG, JPEG, SVG, GIF, BMP or TIFF is not read.")
            return nil
        }

        let payload = String(source[source.index(after: comma)...])
        if payload.utf16.count > ResourceLimits.default.maxImageBytes * 4 / 3 + 16 {
            warn("HTML: an image exceeds the size limit and is not read.")
            return nil
        }

        if header.contains(";base64") {
            let compact = payload.replacingOccurrences(of: " ", with: "", options: .literal)
                .replacingOccurrences(of: "\r", with: "", options: .literal)
                .replacingOccurrences(of: "\n", with: "", options: .literal)
                .replacingOccurrences(of: "\t", with: "", options: .literal)
            guard let data = Data(base64Encoded: compact) else {
                warn("HTML: an image data: URI cannot be decoded.")
                return nil
            }
            return picture([UInt8](data), type)
        }
        return picture(Array((payload.removingPercentEncoding ?? payload).utf8), type)

        // The bytes decide the type: BMP, GIF and TIFF become PNG, a picture under another MIME type is taken as it is.
        func picture(_ bytes: [UInt8], _ declared: ImageMediaType) -> (data: [UInt8], type: ImageMediaType)? {
            ImageConversion.forReading(bytes, declared: declared, format: "HTML", name: "data: URI", media: media, warn: { warn($0) })
        }
    }
}
