import RegletCore
import RegletHtml
import RegletPdf

/// The margin boxes of step 10e (CSS Paged Media §5), as .NET `CssMarginBoxes`: the boxes of the `@page` rules that
/// apply to a page, each laid out by the CSS layout in its place in the page margins, with `counter(page)` and
/// `counter(pages)` in its `content`. The widths of the top and bottom boxes and the heights of the side boxes follow
/// §5.3.2 from their content's widths; a box is aligned by `text-align` and `vertical-align` (top, middle, bottom) with
/// the defaults of §5.3. Their text is drawn as an artifact: a pagination of the page, not content of the document.
final class CssMarginBoxes {
    /// A generated margin box: its name, its declarations and the text of its `content`.
    private struct Box {
        let name: String
        let context: String
        let declarations: String
        let text: String

        var key: String { "\(name)\n\(context)\n\(declarations)\n\(text)" }
    }

    private let setup: CssPageSetup
    private let fonts: CssFonts
    private let warn: (String) -> Void
    private let isCancelled: () -> Bool
    private var intrinsicWidths: [String: (min: Double, max: Double)] = [:]
    private var heights: [String: Double] = [:]
    private var laidOut: [String: [CssOperation]] = [:]

    init(_ setup: CssPageSetup, _ fonts: CssFonts, warn: @escaping (String) -> Void, isCancelled: @escaping () -> Bool) {
        self.setup = setup
        self.fonts = fonts
        self.warn = warn
        self.isCancelled = isCancelled
    }

    /// The drawings of the margin boxes of every page.
    /// - Parameters:
    ///   - names: The name of each page.
    ///   - strings: The string-set assignments with their page and y on the paper.
    ///   - pageBox: The paper and margins of each page.
    func draw(_ names: [String?], _ strings: [(page: Int, y: Double, set: CssStringSet)], _ pageBox: (Int) -> CssPageBox) throws -> [CssOperation] {
        var result: [CssOperation] = []
        guard setup.rules.contains(where: { !$0.boxes.isEmpty }) else { return result }
        // Per page the assignments in document order; the entry value of a name is its last value on the pages before.
        let byPage = Dictionary(grouping: strings, by: \.page)
        var entry: [String: String] = [:]
        for page in 0..<names.count {
            if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
            let paper = pageBox(page)
            let (width, height, top, right, bottom, left) = (paper.width, paper.height, paper.top, paper.right, paper.bottom, paper.left)
            let areaTop = top
            let onPage = (byPage[page] ?? []).sorted { $0.set.order < $1.set.order }
            var span: [String: (first: Int, last: Int)] = [:]
            for (i, item) in onPage.enumerated() { span[item.set.name] = (span[item.set.name]?.first ?? i, i) }
            let entered = entry
            func string(_ name: String, _ policy: String) -> String {
                let start = entered[name] ?? ""
                guard let found = span[name] else { return start }
                let first = onPage[found.first]
                switch policy {
                case "start": return first.y <= areaTop + 0.01 ? first.set.value : start
                case "last": return onPage[found.last].set.value
                case "first-except": return ""
                default: return first.set.value
                }
            }
            let boxes = self.boxes(page, names[page], names.count, string)
            for item in onPage { entry[item.set.name] = item.set.value }
            if boxes.isEmpty { continue }

            var placed: [(box: Box, x: Double, y: Double, width: Double, height: Double)] = []
            func corner(_ name: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
                if let box = boxes[name] { placed.append((box, x, y, w, h)) }
            }
            corner("top-left-corner", 0, 0, left, top)
            corner("top-right-corner", width - right, 0, right, top)
            corner("bottom-left-corner", 0, height - bottom, left, bottom)
            corner("bottom-right-corner", width - right, height - bottom, right, bottom)
            for (side, y, h) in [("top", 0.0, top), ("bottom", height - bottom, bottom)] {
                let row = ["\(side)-left", "\(side)-center", "\(side)-right"].map { boxes[$0] }
                let sizes = try variable(row, width - left - right) { try self.intrinsic($0) }
                for i in 0..<3 { if let box = row[i] { placed.append((box, left + sizes[i].start, y, sizes[i].size, h)) } }
            }
            for (side, x, w) in [("left", 0.0, left), ("right", width - right, right)] {
                let column = ["\(side)-top", "\(side)-middle", "\(side)-bottom"].map { boxes[$0] }
                let sizes = try variable(column, height - top - bottom) { box in
                    let h = try self.height(box, w)
                    return (h, h)
                }
                for i in 0..<3 { if let box = column[i] { placed.append((box, x, top + sizes[i].start, w, sizes[i].size)) } }
            }

            for (box, x, y, w, h) in placed where w > 0 && h > 0 {
                for var operation in try layOut(box, x, y, w, h, height) {
                    operation.page = page
                    result.append(operation)
                }
            }
        }
        return result
    }

    /// The generated margin boxes of a page: the declarations of the rules that apply, by specificity and then in document order.
    private func boxes(_ page: Int, _ name: String?, _ pages: Int, _ strings: (String, String) -> String) -> [String: Box] {
        // A stable sort: equal specificities keep the document order.
        let rules = setup.rules.enumerated().filter { $0.element.matches(page, name) }
            .sorted { ($0.element.specificity, $0.offset) < ($1.element.specificity, $1.offset) }.map(\.element)
        let context = Self.cascade(rules.map(\.context))
        var declarations: [String: [String]] = [:]
        var order: [String] = []
        for rule in rules {
            for (box, body) in rule.boxes.sorted(by: { $0.key < $1.key }) {
                if declarations[box] == nil { order.append(box) }
                declarations[box, default: []].append(body)
            }
        }
        var boxes: [String: Box] = [:]
        for box in order {
            let text = Self.cascade(declarations[box]!)
            let content = CssPage.declarations(text).last { $0.0 == "content" }?.1
            if let content = self.content(content, page + 1, pages, strings) {
                boxes[box] = Box(name: box, context: context, declarations: text, text: content)
            }
        }
        return boxes
    }

    /// Declarations in cascade order: the normal ones, then those marked `!important` (without the mark).
    private static func cascade(_ bodies: [String]) -> String {
        var normal = ""
        var important = ""
        for body in bodies {
            for part in body.split(separator: ";", omittingEmptySubsequences: false) {
                if let mark = part.range(of: "!important", options: .caseInsensitive) {
                    important += part[..<mark.lowerBound] + ";"
                } else {
                    normal += part + ";"
                }
            }
        }
        return normal + important
    }

    /// The text of a `content` value: strings, `counter(page)` and `counter(pages)` with a list style and
    /// `string(name, first | start | last | first-except)` from `strings`; nil when the box is not generated (no value,
    /// `none`, `normal`).
    func content(_ value: String?, _ page: Int, _ pages: Int, _ strings: (String, String) -> String = { _, _ in "" }) -> String? {
        guard let value = value.map(CssValues.trim), !["", "none", "normal"].contains(value) else { return nil }
        let units = Array(value.utf16)
        var text: [UInt16] = []
        var i = 0
        func find(_ unit: UInt16, _ from: Int) -> Int? { units[from...].firstIndex(of: unit) }
        while i < units.count {
            let c = units[i]
            if c == 32 || c == 9 || c == 10 || c == 13 || c == 12 {
                i += 1
            } else if c == 34 || c == 39 {
                i = Self.string(units, i, &text)
            } else if units.count - i >= 8 && String(decoding: units[i..<(i + 8)], as: UTF16.self).lowercased() == "counter(" {
                let close = find(41, i) ?? units.count
                let arguments = String(decoding: units[(i + 8)..<close], as: UTF16.self)
                    .split(separator: ",", omittingEmptySubsequences: false).map { CssValues.trim(String($0)).lowercased() }
                let number: Int? = arguments[0] == "page" ? page : arguments[0] == "pages" ? pages : nil
                if let number {
                    text += Self.counter(number, arguments.count > 1 ? arguments[1] : "decimal").utf16
                } else {
                    // shortcut: only the page counters, no counters of the document.
                    warn("HTML to PDF: counter(\(arguments[0])) in a margin box is not known and left out.")
                }
                i = close + 1
            } else if units.count - i >= 7 && String(decoding: units[i..<(i + 7)], as: UTF16.self).lowercased() == "string(" {
                let close = find(41, i) ?? units.count
                let inner = String(decoding: units[(i + 7)..<close], as: UTF16.self)
                let arguments = inner.split(separator: ",", omittingEmptySubsequences: false).map { CssValues.trim(String($0)) }
                let policy = arguments.count > 1 ? arguments[1].lowercased() : "first"
                if ["first", "start", "last", "first-except"].contains(policy) {
                    text += strings(arguments[0], policy).utf16
                } else {
                    warn("HTML to PDF: string(\(inner)) in a margin box has an unknown keyword and is left out.")
                }
                i = close + 1
            } else {
                // attr(), counters() and the others: left out.
                var end = units[i...].firstIndex { $0 == 32 || $0 == 34 || $0 == 39 } ?? units.count
                if let open = find(40, i), open < end, let close = find(41, i), close >= end - 1 { end = close + 1 }
                warn("HTML to PDF: \(String(decoding: units[i..<end], as: UTF16.self)) in the content of a margin box is not supported and left out.")
                i = max(end, i + 1)
            }
        }
        return String(decoding: text, as: UTF16.self)
    }

    /// The assignments of a `string-set` value (CSS GCPM §1.1): per name the strings, `content()` (the text of the
    /// element, white space collapsed) and `attr()` joined. Other parts are reported and left out.
    /// The longest value of a named string: a running header, not the text of a whole document drawn on every page.
    private static let maxStringValue = 1000

    static func stringSets(_ value: String, _ element: HtmlNode, _ warn: (String) -> Void) -> [(name: String, value: String)] {
        var result: [(name: String, value: String)] = []
        for assignment in topLevel(Array(value.utf16), 44) {
            let parts = topLevel(assignment, 32)
            guard let head = parts.first, CssPage.isName(String(decoding: head, as: UTF16.self).lowercased()) else {
                warn("HTML to PDF: string-set: \(CssValues.trim(String(decoding: assignment, as: UTF16.self))) is not a valid assignment and left out.")
                continue
            }
            var text: [UInt16] = []
            for part in parts.dropFirst() {
                if text.count >= Self.maxStringValue { break }
                let string = String(decoding: part, as: UTF16.self)
                let lower = string.lowercased().replacingOccurrences(of: " ", with: "")
                if part[0] == 34 || part[0] == 39 {
                    _ = Self.string(part, 0, &text)
                } else if lower == "content()" || lower == "content(text)" {
                    text += element.textContent().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").utf16
                } else if lower.hasPrefix("attr("), lower.hasSuffix(")") {
                    text += (element.attribute(CssValues.trim(String(decoding: part[5..<(part.count - 1)], as: UTF16.self))) ?? "").utf16
                } else {
                    // shortcut: content(before|after|marker|first-letter) and counters are not evaluated.
                    warn("HTML to PDF: \(string) in string-set is not supported and left out.")
                }
            }
            if text.count > Self.maxStringValue {
                warn("HTML to PDF: the value of string-set \(String(decoding: head, as: UTF16.self)) is cut to \(Self.maxStringValue) characters.")
                text.removeSubrange(Self.maxStringValue...)
            }
            result.append((String(decoding: head, as: UTF16.self), String(decoding: text, as: UTF16.self)))
        }
        return result
    }

    /// The parts of a value split at `separator` (a space splits at any white space) outside strings and parentheses,
    /// trimmed, empty ones dropped.
    private static func topLevel(_ value: [UInt16], _ separator: UInt16) -> [[UInt16]] {
        func white(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 || c == 12 }
        func trimmed(_ part: ArraySlice<UInt16>) -> [UInt16] {
            var slice = part
            while let first = slice.first, white(first) { slice = slice.dropFirst() }
            while let last = slice.last, white(last) { slice = slice.dropLast() }
            return Array(slice)
        }
        var parts: [[UInt16]] = []
        var (start, depth) = (0, 0)
        var quote: UInt16?
        var i = 0
        while i <= value.count {
            let c = i < value.count ? value[i] : separator
            if let open = quote {
                if c == 92 {
                    i += 1
                } else if c == open {
                    quote = nil
                }
                if i < value.count {
                    i += 1
                    continue
                }
            }
            if (c == 34 || c == 39) && i < value.count {
                quote = c
            } else if c == 40 {
                depth += 1
            } else if c == 41 {
                depth = max(0, depth - 1)
            } else if (c == separator || (separator == 32 && white(c))) && depth == 0 || i == value.count {
                let part = trimmed(value[start..<min(i, value.count)])
                if !part.isEmpty { parts.append(part) }
                start = i + 1
            }
            i += 1
        }
        return parts
    }

    /// A CSS string from its opening quote, its escapes resolved; returns the index after it.
    private static func string(_ value: [UInt16], _ start: Int, _ text: inout [UInt16]) -> Int {
        let quote = value[start]
        var i = start + 1
        func hexDigit(_ c: UInt16) -> Bool { (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102) }
        while i < value.count && value[i] != quote {
            if value[i] == 92 && i + 1 < value.count {
                var hex = 0
                while hex < 6 && i + 1 + hex < value.count && hexDigit(value[i + 1 + hex]) { hex += 1 }
                if hex > 0 {
                    let code = Int(String(decoding: value[(i + 1)..<(i + 1 + hex)], as: UTF16.self), radix: 16) ?? 0
                    let scalar = code > 0 ? Unicode.Scalar(UInt32(code)) : nil
                    text += String(scalar.map(Character.init) ?? "\u{FFFD}").utf16
                    i += 1 + hex
                    if i < value.count && value[i] == 32 { i += 1 }
                    continue
                }
                text.append(value[i + 1])
                i += 2
                continue
            }
            if value[i] == 92 {
                // A backslash at the end of the input is dropped.
                i += 1
                continue
            }
            text.append(value[i])
            i += 1
        }
        return i + 1
    }

    /// A page number in a list style.
    private static func counter(_ number: Int, _ style: String) -> String {
        switch style {
        case "none": return ""
        case "decimal-leading-zero": return number >= 0 && number < 10 ? "0\(number)" : String(number)
        case "lower-roman" where number > 0 && number < 4000: return ListNumbers.format(number, .lowerRoman)
        case "upper-roman" where number > 0 && number < 4000: return ListNumbers.format(number, .upperRoman)
        case "lower-alpha" where number > 0, "lower-latin" where number > 0: return ListNumbers.format(number, .lowerLetter)
        case "upper-alpha" where number > 0, "upper-latin" where number > 0: return ListNumbers.format(number, .upperLetter)
        default: return String(number)
        }
    }

    /// The sizes of three boxes in a row (or column) of the margin (§5.3.2): without a middle box the two at the ends
    /// share the room by their content; with one, the middle box is centred and the two others take what is left on each side.
    private func variable(_ boxes: [Box?], _ room: Double, _ measure: (Box) throws -> (min: Double, max: Double)) throws -> [(start: Double, size: Double)] {
        let sizes: [(min: Double, max: Double)] = try boxes.map { box in try box.map(measure) ?? (0, 0) }
        var result = [(start: Double, size: Double)](repeating: (0, 0), count: 3)
        if boxes[1] == nil {
            let (first, last) = Self.share(sizes[0], sizes[2], room, boxes[0] != nil, boxes[2] != nil)
            result[0] = (0, first)
            result[2] = (room - last, last)
            return result
        }
        // The middle box against an imagined box twice as wide as the wider of the other two.
        let side = (min: max(sizes[0].min, sizes[2].min) * 2, max: max(sizes[0].max, sizes[2].max) * 2)
        let (middle, _) = Self.share(sizes[1], side, room, true, boxes[0] != nil || boxes[2] != nil)
        let rest = (room - middle) / 2
        result[0] = (0, rest)
        result[1] = (rest, middle)
        result[2] = (room - rest, rest)
        return result
    }

    /// Two boxes sharing a room (§5.3.2.2): by their max-content widths when both fit, else by the room between min and
    /// max, else by their min-content widths.
    private static func share(_ first: (min: Double, max: Double), _ last: (min: Double, max: Double), _ room: Double, _ hasFirst: Bool, _ hasLast: Bool) -> (Double, Double) {
        if !hasLast { return (room, 0) }
        if !hasFirst { return (0, room) }
        func part(_ a: Double, _ extra: Double, _ weightA: Double, _ weightB: Double) -> Double {
            a + (weightA + weightB > 0 ? extra * weightA / (weightA + weightB) : extra / 2)
        }
        if first.max + last.max <= room {
            let size = part(first.max, room - first.max - last.max, first.max, last.max)
            return (size, room - size)
        }
        if first.min + last.min <= room {
            let size = part(first.min, room - first.min - last.min, first.max - first.min, last.max - last.min)
            return (size, room - size)
        }
        let shrunk = first.min + last.min > 0 ? room * first.min / (first.min + last.min) : room / 2
        return (shrunk, room - shrunk)
    }

    /// The default alignments of a margin box (§5.3, table of the margin boxes).
    private static func defaults(_ name: String) -> (textAlign: String, verticalAlign: String) {
        switch name {
        case "top-left-corner", "bottom-left-corner": return ("right", "middle")
        case "top-right-corner", "bottom-right-corner": return ("left", "middle")
        case "top-left", "bottom-left": return ("left", "middle")
        case "top-center", "bottom-center": return ("center", "middle")
        case "top-right", "bottom-right": return ("right", "middle")
        case "left-top", "right-top": return ("center", "top")
        case "left-bottom", "right-bottom": return ("center", "bottom")
        default: return ("center", "middle")
        }
    }

    /// The box tree of a margin box: its own block inside a page context without margins.
    private func build(_ box: Box) throws -> (root: CssBlock, box: CssBlock) {
        func element(_ parent: HtmlNode, _ name: String, _ style: String) -> HtmlNode {
            let node = HtmlNode(name: name)
            node.attributes["style"] = style
            parent.append(node)
            return node
        }
        let root = HtmlNode(name: "#root")
        let html = element(root, "html", "margin:0;padding:0;border:0")
        let body = element(html, "body", "margin:0;padding:0;border:0;" + box.context)
        // A margin box is a block of its own in the page context.
        let div = element(body, "div", "text-align:\(Self.defaults(box.name).textAlign);\(box.declarations);display:block;position:static;float:none;width:auto;height:auto;min-height:0;max-height:none")
        div.append(HtmlNode(text: box.text))
        let block = try CssBoxBuilder(warn: warn, isCancelled: isCancelled).build(root)
        var stack = [block]
        while let current = stack.popLast() {
            if current.element == "div" { return (block, current) }
            stack += current.children
        }
        return (block, block)
    }

    private func newLayout(_ top: Double, _ paperHeight: Double) -> CssLayout {
        CssLayout(fonts, pageBox: { _, _ in CssPageBox(width: 1, height: paperHeight, top: top, right: 0, bottom: paperHeight - top - 1_000_000, left: 0) },
                  warn: warn, isCancelled: isCancelled)
    }

    /// The min-content and max-content widths of a margin box with its margins, borders and padding.
    private func intrinsic(_ box: Box) throws -> (min: Double, max: Double) {
        if let known = intrinsicWidths[box.key] { return known }
        let widths = try newLayout(0, 0).intrinsic(try build(box).box)
        intrinsicWidths[box.key] = widths
        return widths
    }

    /// The height a margin box's content takes at a width, with its margins, borders and padding.
    private func height(_ box: Box, _ width: Double) throws -> Double {
        let key = "\(box.key)\n\(width)"
        if let known = heights[key] { return known }
        let layout = newLayout(0, 0)
        try layout.layout(try build(box).root, left: 0, width: width)
        heights[key] = layout.height
        return layout.height
    }

    /// The drawings of a margin box in its place: its height filled, its content aligned by `vertical-align`.
    private func layOut(_ box: Box, _ x: Double, _ y: Double, _ width: Double, _ height: Double, _ paperHeight: Double) throws -> [CssOperation] {
        let key = "\(box.key)\n\(x),\(y),\(width),\(height),\(paperHeight)"
        if let known = laidOut[key] { return known }
        let keyword = CssPage.declarations(box.declarations).last { $0.0 == "vertical-align" }.map { CssValues.trim($0.1).lowercased() }
        let align = ["top", "middle", "bottom"].contains(keyword ?? "") ? keyword! : Self.defaults(box.name).verticalAlign
        let (root, block) = try build(box)
        let style = block.style
        let edges = style.margin[0].resolve(width) + style.margin[2].resolve(width) + style.border[0].used + style.border[2].used
            + style.padding[0].resolve(width) + style.padding[2].resolve(width)
        let content = try self.height(box, width) - edges
        let inner = max(0, height - edges)
        let offset = align == "middle" ? max(0, (inner - content) / 2) : align == "bottom" ? max(0, inner - content) : 0

        // The box fills the height of its place; the content moves down by the padding it gains above.
        style.borderBox = false
        style.padding[0] = .points(style.padding[0].resolve(width) + offset)
        style.height = .points(max(0, inner - offset))
        let layout = newLayout(y, paperHeight)
        try layout.layout(root, left: x, width: width)
        let operations = layout.operations.filter { $0.page == 0 }.map { operation in
            var wrapped = operation
            wrapped.draw = { page in
                page.layoutBeginArtifact()
                operation.draw(page)
                page.layoutEndArtifact()
            }
            return wrapped
        }
        laidOut[key] = operations
        return operations
    }
}
