import Foundation
import RegletCore
import RegletPdf
import RegletHtml

/// A block box: either block children or inline content (an anonymous block holds the inline runs between blocks).
final class CssBlock {
    let style: CssStyle
    var children: [CssBlock] = []
    /// The inline content when the box holds no block children.
    var inlines: [CssInline]?
    /// The `id` of the element, a named destination for links to it.
    var id: String?
    var marker: CssMarker?
    /// A replaced element shown as a block (`img` with `display: block`).
    var image: CssImage?
    /// The element of the box, or nil for an anonymous box.
    var element: String?
    /// The table when the box is a table wrapper (`display: table`).
    var table: CssTable?
    /// Its structure element in the tagged PDF; nil for a box that has none of its own (`html`, `body`).
    var tag: PdfTag?
    /// For each of its inlines: the element its content is tagged with (nil for an artifact) and its place in the document.
    var inlineTags: [(tag: PdfTag?, key: Int64)] = []
    /// Its `string-set` assignments, recorded where the box starts; nil without any.
    var strings: [CssStringSet]?
    /// The second part of a box split over a change of page width (step 11c): without a top edge, it still keeps its
    /// children's margins inside.
    var continued = false

    init(_ style: CssStyle) { self.style = style }

    /// In a flex container, a box that is no flex item: an anonymous box holding only out-of-flow boxes, anchors and
    /// collapsible white space (css-flexbox-1 §4: absolutely positioned children are not items).
    var outsideFlex: Bool {
        guard element == nil, let inlines else { return false }
        return inlines.allSatisfy { inline in
            switch inline {
            case .outOfFlow, .anchor: return true
            case .text(let text, _, _): return Self.documentWhiteSpace(text)
            default: return false
            }
        }
    }

    /// White space as CSS means it (space, tab, line feed, carriage return, form feed): a no-break space is text.
    static func documentWhiteSpace(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { [" ", "\t", "\n", "\r", "\u{0C}"].contains($0) }
    }
}

/// A `string-set` assignment (CSS GCPM §1.1): the string's name, its value and its place in document order.
struct CssStringSet {
    let name: String
    let value: String
    let order: Int
}

/// A table: its captions, columns and row groups, in the order of the source (CSS 2.1 §17.2).
final class CssTable {
    var captions: [CssBlock] = []
    var columns: [CssColumn] = []
    var groups: [CssRowGroup] = []
}

/// A column element (or its column group when it has none) standing for `span` columns.
struct CssColumn {
    let style: CssStyle
    let group: CssStyle?
    let span: Int
}

final class CssRowGroup {
    let style: CssStyle
    /// Header, footer or body group.
    let kind: CssDisplay
    var rows: [CssRow] = []

    init(_ style: CssStyle, _ kind: CssDisplay) { (self.style, self.kind) = (style, kind) }
}

final class CssRow {
    let style: CssStyle
    var cells: [CssCell] = []

    init(_ style: CssStyle) { self.style = style }
}

/// A cell: its content as a block box, and how many columns and rows it spans (0 rows: to the end of its group).
struct CssCell {
    let block: CssBlock
    let columnSpan: Int
    let rowSpan: Int
}

/// The marker of a list item.
final class CssMarker {
    let type: String
    let ordinal: Int
    let inside: Bool
    let style: CssStyle
    /// Its label element (`Lbl`) in the tagged PDF.
    var tag: PdfTag?

    init(_ type: String, _ ordinal: Int, _ inside: Bool, _ style: CssStyle) {
        (self.type, self.ordinal, self.inside, self.style) = (type, ordinal, inside, style)
    }
}

/// An inline element's part in the boxes of its text: its link and its background.
final class CssSpan {
    let style: CssStyle
    let link: String?
    let parent: CssSpan?
    let depth: Int
    /// The link element in the tagged PDF of the outermost span of a link.
    var linkTag: PdfTag?

    init(_ style: CssStyle, _ link: String?, _ parent: CssSpan?) {
        self.style = style
        self.link = link ?? parent?.link
        self.parent = parent
        self.depth = parent.map { $0.depth + 1 } ?? 0
    }
}

enum CssInline {
    case text(String, CssStyle, CssSpan?)
    case lineBreak(CssStyle, CssSpan?)
    /// A named destination inside the text (an inline element with an `id`), or a `string-set` assignment when its set is given.
    case anchor(String, CssStyle, CssSpan?, CssStringSet?)
    case image(CssImage, CssStyle, CssSpan?)
    /// A float, standing in the inline content where it appears (CSS 2.1 §9.5.1 places it from that line).
    case floating(CssBlock, CssStyle, CssSpan?)
    /// An inline-block: a block box laid out on its own and placed on the line like a picture.
    case inlineBlock(CssBlock, CssStyle, CssSpan?)
    /// A box with `position: absolute` or `fixed`, standing in the content where it appears (its static position).
    case outOfFlow(CssBlock, CssStyle, CssSpan?)
}

/// A picture with its size in points before CSS sizes it.
struct CssImage {
    let data: [UInt8]
    let type: ImageMediaType
    let width: Double
    let height: Double
    /// The `alt` of the element: the alternate text of its figure; empty for a decoration.
    var alt: String?
}

/// Builds the box tree of step 10a from the parsed and styled HTML.
final class CssBoxBuilder {
    private let warn: (String) -> Void
    private let isCancelled: () -> Bool
    private let media = ReaderGuard.MediaBudget()
    private var boxes = 0
    private var cellCount = 0
    // Floats are placed against the others of their context: more than this many stand in the flow (reported).
    private static let maxFloats = 1000
    private var floatCount = 0
    private var rootFontSize = 12.0

    /// The style of the `html` element, for the page background.
    private(set) var rootStyle: CssStyle?
    /// The style of the `body` element, for the page background.
    private(set) var bodyStyle: CssStyle?

    init(warn: @escaping (String) -> Void, isCancelled: @escaping () -> Bool) {
        self.warn = warn
        self.isCancelled = isCancelled
    }

    func build(_ root: HtmlNode) throws -> CssBlock {
        let top = CssCascade.root()
        let block = CssBlock(top)
        var inlines: [CssInline] = []
        for child in root.children { _ = try walk(child, top, nil, block, &inlines, 0) }
        try flush(block, &inlines, last: true)
        // The root box stands for the document itself.
        let tagger = CssTagger()
        for child in block.children { tagger.tag(child, nil) }
        return block
    }

    private func count() throws {
        boxes += 1
        if boxes > ResourceLimits.default.maxBlocks { throw RegletError.validation("The HTML document has too many boxes.") }
        if boxes & 1023 == 0 && isCancelled() { throw RegletError.write("The write operation was cancelled.") }
    }

    private var assignments = 0

    /// The `string-set` assignments of an element in document order, nil without any.
    private func strings(_ element: HtmlNode, _ style: CssStyle) -> [CssStringSet]? {
        guard let value = style.stringSet else { return nil }
        return CssMarginBoxes.stringSets(value, element, warn).map { set in
            defer { assignments += 1 }
            return CssStringSet(name: set.name, value: set.value, order: assignments)
        }
    }

    private func buildBlock(_ element: HtmlNode, _ style: CssStyle, _ depth: Int, _ marker: CssMarker?) throws -> CssBlock {
        try count()
        let block = CssBlock(style)
        block.id = element.attribute("id")
        block.element = element.name
        block.marker = marker
        block.strings = strings(element, style)
        var inlines: [CssInline] = []
        // A link laid out as a block (a flex item, display: block) keeps its link on its text.
        let span = element.name == "a" ? Self.link(element.attribute("href")).map { CssSpan(style.inherit(), $0, nil) } : nil
        var ordinal = element.name == "ol" ? (Self.integer(element.attribute("start")).map { $0 - 1 } ?? 0) : 0
        for child in element.children {
            if !child.isText && child.name == "li", let value = Self.integer(child.attribute("value")) { ordinal = value - 1 }
            ordinal = try walk(child, style, span, block, &inlines, depth + 1, ordinal, blockify: style.flexContainer)
        }
        // Text directly in a flex container is an anonymous item of its own (css-flexbox-1 §4).
        try flush(block, &inlines, last: !style.flexContainer)
        return block
    }

    /// An integer attribute as .NET parses it (a leading sign, no spaces); nil when out of range.
    private static func integer(_ value: String?) -> Int? {
        guard let value, let number = Int(value), number > Int(Int32.min), number < Int(Int32.max) else { return nil }
        return number
    }

    /// Adds a node to the block: text and inline elements to the current inline run, blocks as children. Returns the list counter.
    private func walk(
        _ node: HtmlNode, _ parentStyle: CssStyle, _ span: CssSpan?, _ block: CssBlock, _ inlines: inout [CssInline], _ depth: Int,
        _ ordinal: Int = 0, blockify: Bool = false
    ) throws -> Int {
        var ordinal = ordinal
        if node.isText {
            if !node.text.isEmpty { inlines.append(.text(node.text, parentStyle, span)) }
            return ordinal
        }

        let name = node.name ?? ""
        let style = CssCascade.compute(node, parentStyle, rootFontSize, warn)
        if name == "html" {
            rootFontSize = style.fontSize
            rootStyle = style
        } else if name == "body" {
            bodyStyle = style
        }
        if style.display == .none { return ordinal }

        if blockify && !style.outOfFlow && name != "br" {
            // A flex item is a block whatever its display, and does not float (css-flexbox-1 §4). A line break is no item:
            // it belongs to the text around it, as in browsers.
            if style.display == .inline || style.display == .inlineBlock { style.display = .block }
            style.inlineTable = false
            style.float = "none"
        }

        report(style)
        if ["input", "select", "textarea", "button", "svg", "math", "iframe", "object", "embed", "video", "audio", "canvas"].contains(name) {
            warn("HTML to PDF: <\(name)> is not drawn in this step.")
            return ordinal
        }

        if style.outOfFlow && name != "html" && name != "body" {
            if let positioned = try ownBox(node, style, depth) { inlines.append(.outOfFlow(positioned, style, span)) }
            return ordinal
        }
        if style.floats && name != "html" && name != "body" {
            floatCount += 1
            if floatCount > Self.maxFloats {
                warn("HTML to PDF: more than 1,000 floats; the others are laid out in the flow.")
                style.float = "none"
            }
        }
        if style.floats && name != "html" && name != "body" {
            if let box = try ownBox(node, style, depth) {
                inlines.append(.floating(box, style, span))
            } else if name == "img", let alt = node.attribute("alt"), !alt.isEmpty {
                inlines.append(.text(alt, style, span))
            }
            return ordinal
        }
        if style.display == .inlineBlock && name != "img" {
            inlines.append(.inlineBlock(try buildBlock(node, style, depth, nil), style, span))
            return ordinal
        }
        if style.display == .table && style.inlineTable {
            inlines.append(.inlineBlock(try tableBox(node, style, depth), style.inherit(), span))
            return ordinal
        }

        if name == "img" {
            if let image = image(node) {
                if style.display == .inline || style.display == .inlineBlock {
                    inlines.append(.image(image, style, span))
                } else {
                    try flush(block, &inlines, last: false)
                    try count()
                    let box = CssBlock(style)
                    box.image = image
                    box.id = node.attribute("id")
                    box.element = "img"
                    box.strings = strings(node, style)
                    block.children.append(box)
                }
            } else if let alt = node.attribute("alt"), !alt.isEmpty {
                inlines.append(.text(alt, style, span))
            }
            return ordinal
        }

        if style.display == .table {
            try flush(block, &inlines, last: false)
            if blockify {
                // A table as a flex item: laid out as a box holding it, which takes the item's flex properties.
                let item = try tableBox(node, style, depth)
                (item.style.flexGrow, item.style.flexShrink, item.style.flexBasis, item.style.flexBasisContent, item.style.alignSelf, item.style.order)
                    = (style.flexGrow, style.flexShrink, style.flexBasis, style.flexBasisContent, style.alignSelf, style.order)
                block.children.append(item)
            } else {
                block.children.append(try buildTable(node, style, depth))
            }
            return ordinal
        }
        if style.display == .tableColumn || style.display == .tableColumnGroup { return ordinal }
        if [.tableRowGroup, .tableHeaderGroup, .tableFooterGroup, .tableRow, .tableCell, .tableCaption].contains(style.display) {
            // shortcut: a table part outside a table is laid out as a block (CSS wraps it in an anonymous table).
            warn("HTML to PDF: a table part outside a table is laid out as a block.")
            style.display = .block
        }

        if style.display == .block || style.display == .listItem {
            try flush(block, &inlines, last: false)
            var marker: CssMarker?
            if style.display == .listItem {
                ordinal += 1
                marker = style.listStyleType == "none" ? nil : CssMarker(style.listStyleType, ordinal, style.listStyleInside, style)
            }
            block.children.append(try buildBlock(node, style, depth, marker))
            return ordinal
        }

        if name == "br" {
            inlines.append(.lineBreak(style, span))
            return ordinal
        }

        // shortcut: only block-level boxes are offset.
        if style.relative { warn("HTML to PDF: a relatively positioned inline element is not offset in this step.") }
        try count()
        let link = name == "a" ? Self.link(node.attribute("href")) : nil
        let inner = CssSpan(style, link, span)
        if let id = node.attribute("id"), !id.isEmpty {
            inlines.append(.anchor(id, style, inner, nil))
        } else if name == "a", let anchor = node.attribute("name"), !anchor.isEmpty {
            inlines.append(.anchor(anchor, style, inner, nil))
        }
        for set in strings(node, style) ?? [] {
            inlines.append(.anchor(set.name, style, inner, set))
        }
        for child in node.children {
            ordinal = try walk(child, style, inner, block, &inlines, depth + 1, ordinal)
        }
        return ordinal
    }

    /// The box of a float or positioned box: a block, a picture, or a block holding a table; nil for a picture that cannot be read.
    private func ownBox(_ node: HtmlNode, _ style: CssStyle, _ depth: Int) throws -> CssBlock? {
        if node.name == "img" {
            try count()
            guard let image = image(node) else { return nil }
            let box = CssBlock(style)
            box.image = image
            box.id = node.attribute("id")
            box.element = "img"
            box.strings = strings(node, style)
            return box
        }
        if style.display == .table {
            let box = try tableBox(node, style, depth)
            (box.style.float, box.style.position, box.style.zIndex, box.style.inset) = (style.float, style.position, style.zIndex, style.inset)
            return box
        }
        // A float or positioned box is a block box whatever its display (CSS 2.1 §9.7); a list item keeps no marker (shortcut).
        style.display = .block
        return try buildBlock(node, style, depth, nil)
    }

    /// A block holding a table, for a float or inline table: the table keeps its own margins and width inside a box that shrinks to it.
    private func tableBox(_ node: HtmlNode, _ style: CssStyle, _ depth: Int) throws -> CssBlock {
        let wrapper = style.inherit()
        wrapper.display = .block
        let box = CssBlock(wrapper)
        box.children.append(try buildTable(node, style, depth))
        return box
    }

    /// A table and its parts; rows, cells and other content outside their parent get anonymous ones (CSS 2.1 §17.2.1).
    private func buildTable(_ element: HtmlNode, _ style: CssStyle, _ depth: Int) throws -> CssBlock {
        try count()
        let table = CssTable()
        let box = CssBlock(style)
        box.table = table
        box.id = element.attribute("id")
        box.element = element.name
        box.strings = strings(element, style)
        var implicitGroup: CssRowGroup?
        var openRow: CssRow?
        let cells = CellRun(self, depth)

        func group() -> CssRowGroup {
            if let implicitGroup { return implicitGroup }
            let made = CssRowGroup(Self.anonymous(style, .tableRowGroup), .tableRowGroup)
            table.groups.append(made)
            implicitGroup = made
            return made
        }

        for child in Self.parts(element) {
            if child.isText {
                if !Self.blank(child.text) { try cells.add(child, Self.row(group(), style, &openRow), style) }
                continue
            }
            let childStyle = CssCascade.compute(child, style, rootFontSize, warn)
            if childStyle.display == .none { continue }
            report(childStyle)
            if ![.tableCell, .inline, .block, .listItem, .table].contains(childStyle.display) { openRow = nil }
            switch childStyle.display {
            case .tableCaption:
                try cells.close()
                table.captions.append(try buildBlock(child, childStyle, depth + 1, nil))
            case .tableColumnGroup:
                try cells.close()
                Self.columns(table, child, childStyle, rootFontSize)
            case .tableColumn:
                try cells.close()
                table.columns.append(CssColumn(style: childStyle, group: nil, span: Self.span(child.attribute("span"))))
            case .tableRowGroup, .tableHeaderGroup, .tableFooterGroup:
                try cells.close()
                implicitGroup = nil
                table.groups.append(try buildGroup(child, childStyle, depth + 1))
            case .tableRow:
                try cells.close()
                group().rows.append(try buildRow(child, childStyle, depth + 1))
            case .tableCell:
                try cells.close()
                Self.row(group(), style, &openRow).cells.append(try buildCell(child, childStyle, depth + 1))
            default:
                try cells.add(child, Self.row(group(), style, &openRow), style)
            }
        }
        try cells.close()
        return box
    }

    /// Text of nothing but white space, as .NET's `string.IsNullOrWhiteSpace`.
    private static func blank(_ text: String) -> Bool { text.unicodeScalars.allSatisfy { $0.properties.isWhitespace } }

    /// The anonymous row that takes cells and content directly in a group or table, while no row or group came between.
    private static func row(_ group: CssRowGroup, _ parent: CssStyle, _ open: inout CssRow?) -> CssRow {
        if let current = open, let last = group.rows.last, last === current { return current }
        let made = CssRow(anonymous(parent, .tableRow))
        group.rows.append(made)
        open = made
        return made
    }

    fileprivate static func anonymous(_ parent: CssStyle, _ display: CssDisplay) -> CssStyle {
        let style = parent.inherit()
        style.display = display
        return style
    }

    private static func span(_ value: String?) -> Int {
        guard let text = value.map(CssValues.trim), !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return 1 }
        guard let span = Int(text), span <= Int(Int32.max) else { return 1 }
        return span >= 1 ? min(span, 1000) : 1
    }

    /// The children of a table, group or row, with those of a `form` in their place: old pages put forms between rows,
    /// and the HTML parser of a browser moves them out of the table.
    private static func parts(_ element: HtmlNode) -> [HtmlNode] {
        var result: [HtmlNode] = []
        for child in element.children {
            if !child.isText && child.name == "form" { result += parts(child) } else { result.append(child) }
        }
        return result
    }

    private static func columns(_ table: CssTable, _ group: HtmlNode, _ groupStyle: CssStyle, _ rootFontSize: Double) {
        var any = false
        for child in group.children where !child.isText && child.name == "col" {
            any = true
            table.columns.append(CssColumn(style: CssCascade.compute(child, groupStyle, rootFontSize, { _ in }), group: groupStyle, span: span(child.attribute("span"))))
        }
        if !any { table.columns.append(CssColumn(style: groupStyle, group: groupStyle, span: span(group.attribute("span")))) }
    }

    private func buildGroup(_ element: HtmlNode, _ style: CssStyle, _ depth: Int) throws -> CssRowGroup {
        try count()
        let group = CssRowGroup(style, style.display)
        // shortcut: a row group's assignments are not taken; put them on its first row.
        if style.stringSet != nil { warn("HTML to PDF: string-set on a row group is not applied.") }
        var openRow: CssRow?
        let cells = CellRun(self, depth)
        for child in Self.parts(element) {
            if child.isText {
                if !Self.blank(child.text) { try cells.add(child, Self.row(group, style, &openRow), style) }
                continue
            }
            let childStyle = CssCascade.compute(child, style, rootFontSize, warn)
            if childStyle.display == .none { continue }
            report(childStyle)
            if childStyle.display == .tableRow {
                try cells.close()
                openRow = nil
                group.rows.append(try buildRow(child, childStyle, depth + 1))
            } else if childStyle.display == .tableCell {
                try cells.close()
                Self.row(group, style, &openRow).cells.append(try buildCell(child, childStyle, depth + 1))
            } else {
                try cells.add(child, Self.row(group, style, &openRow), style)
            }
        }
        try cells.close()
        return group
    }

    private func buildRow(_ element: HtmlNode, _ style: CssStyle, _ depth: Int) throws -> CssRow {
        try count()
        let row = CssRow(style)
        let rowStrings = strings(element, style)
        let cells = CellRun(self, depth)
        for child in Self.parts(element) {
            if child.isText {
                if !Self.blank(child.text) { try cells.add(child, row, style) }
                continue
            }
            let childStyle = CssCascade.compute(child, style, rootFontSize, warn)
            if childStyle.display == .none { continue }
            if childStyle.display == .tableCell {
                try cells.close()
                report(childStyle)
                row.cells.append(try buildCell(child, childStyle, depth + 1))
            } else {
                try cells.add(child, row, style)
            }
        }
        try cells.close()
        // A row's assignments go with its first cell, where the row starts.
        if let rowStrings, let first = row.cells.first?.block { first.strings = rowStrings + (first.strings ?? []) }
        return row
    }

    fileprivate func countCell() throws {
        cellCount += 1
        if cellCount > ResourceLimits.default.maxTableCells { throw RegletError.validation("The HTML document has too many table cells.") }
    }

    private func buildCell(_ element: HtmlNode, _ style: CssStyle, _ depth: Int) throws -> CssCell {
        try countCell()
        let isCell = element.name == "td" || element.name == "th"
        var rowSpan = 1
        if isCell, let text = element.attribute("rowspan").map(CssValues.trim), !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }),
           let rows = Int(text), rows <= Int(Int32.max) {
            rowSpan = min(rows, 65_534)
        }
        return CssCell(block: try buildBlock(element, style, depth, nil), columnSpan: isCell ? Self.span(element.attribute("colspan")) : 1, rowSpan: rowSpan)
    }

    /// Content of a table, group or row that is no cell: consecutive pieces share one anonymous cell, which a proper cell,
    /// row or group closes.
    private final class CellRun {
        private unowned let builder: CssBoxBuilder
        private let depth: Int
        private var cell: CssBlock?
        private var inlines: [CssInline] = []

        init(_ builder: CssBoxBuilder, _ depth: Int) {
            self.builder = builder
            self.depth = depth
        }

        func add(_ node: HtmlNode, _ row: CssRow, _ parent: CssStyle) throws {
            if cell == nil {
                try builder.countCell()
                try builder.count()
                let made = CssBlock(CssBoxBuilder.anonymous(parent, .tableCell))
                row.cells.append(CssCell(block: made, columnSpan: 1, rowSpan: 1))
                cell = made
            }
            _ = try builder.walk(node, cell!.style, nil, cell!, &inlines, depth + 1)
        }

        func close() throws {
            if let current = cell {
                try builder.flush(current, &inlines, last: true)
                cell = nil
            }
        }
    }

    /// The inline run so far: the block's own content, or an anonymous block once the block has block children.
    private func flush(_ block: CssBlock, _ inlines: inout [CssInline], last: Bool) throws {
        if inlines.isEmpty { return }
        let collapsible = inlines.allSatisfy { inline in
            if case let .text(text, style, _) = inline {
                // In a flex container white space alone is no item, also where it is preserved (css-flexbox-1 §4).
                if block.style.flexContainer { return CssBlock.documentWhiteSpace(text) }
                return !style.preservesSpaces && text.unicodeScalars.allSatisfy { $0.properties.isWhitespace }
            }
            return false
        }
        if last && block.children.isEmpty {
            if !collapsible { block.inlines = inlines }
        } else if !collapsible {
            try count()
            let anonymous = block.style.inherit()
            anonymous.display = .block
            let box = CssBlock(anonymous)
            box.inlines = inlines
            block.children.append(box)
        }
        inlines.removeAll()
    }

    private func image(_ element: HtmlNode) -> CssImage? {
        guard let source = element.attribute("src"), source.lowercased().hasPrefix("data:") else {
            warn("HTML to PDF: an image that is not a data: URI is not loaded.")
            return nil
        }
        let warn = self.warn
        guard let picture = HtmlConverter.decodeDataUri(source, media: media, warn: {
            warn($0.replacingOccurrences(of: "HTML: ", with: "HTML to PDF: "))
        }) else { return nil }

        if picture.type == .svg {
            let (width, height) = ImageLayout.svgSize(picture.data) ?? (300 * CssValues.pixel, 150 * CssValues.pixel)
            return CssImage(data: picture.data, type: picture.type, width: width, height: height, alt: element.attribute("alt"))
        }
        do {
            let info = try ImageInfo.read(picture.data)
            if info.pixelWidth * info.pixelHeight > ResourceLimits.default.maxImagePixels {
                warn("HTML to PDF: an image exceeds the pixel limit and is not drawn.")
                return nil
            }
            return CssImage(data: picture.data, type: picture.type,
                            width: Double(info.pixelWidth) * CssValues.pixel, height: Double(info.pixelHeight) * CssValues.pixel, alt: element.attribute("alt"))
        } catch {
            warn("HTML to PDF: an image cannot be read (\(error)).")
            return nil
        }
    }

    /// A link target that is safe to write: an internal `#name` or an absolute URI of a known scheme.
    private static func link(_ href: String?) -> String? {
        guard let target = href.map(CssValues.trim), !target.isEmpty else { return nil }
        if target.hasPrefix("#") { return target.count > 1 ? target : nil }
        guard let colon = target.firstIndex(of: ":"), URL(string: target) != nil else { return nil }
        let scheme = target[..<colon].lowercased()
        return ["http", "https", "mailto", "ftp", "tel"].contains(scheme) ? target : nil
    }

    /// What step 10a lays out otherwise than CSS says, reported once per kind.
    private func report(_ style: CssStyle) {
        if let display = style.displayAsBlock {
            warn("HTML to PDF: display '\(display)' is laid out as a block in this step.")
        }
    }
}
