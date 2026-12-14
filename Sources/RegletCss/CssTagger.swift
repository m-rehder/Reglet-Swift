import RegletPdf

/// The structure of the tagged PDF (ADR-0053 step 10e), as .NET `CssTagger`: a structure element for each box, in the
/// order of the document, by the HTML element it comes from (headings, paragraphs, lists with their labels and bodies,
/// tables with their row groups, rows and cells, figures with their alternate text, links); a box with only text and no
/// element of its own is a paragraph. The layout draws each piece of text inside its element; the structure tree orders
/// the elements by these keys, whatever order the drawings come in.
final class CssTagger {
    private var key: Int64 = 0

    private func next() -> Int64 {
        defer { key += 1 }
        return key
    }

    /// Tags a box and what is inside it; `parent` is the element it stands in, nil for the document.
    /// `role` is given when the box's place sets it (a caption, a cell); `scope` is that of a header cell: a column in the
    /// header, a row elsewhere.
    func tag(_ box: CssBlock, _ parent: PdfTag?, role forced: String? = nil, scope: String? = nil) {
        let role = forced ?? Self.role(box)
        let own = role.map { PdfTag(parent, $0, next(), alt: box.image?.alt, scope: $0 == "TH" ? scope : nil) }
        box.tag = own
        var content = own ?? parent
        if role == "LI" {
            // A list item: its marker as the label, its content as the body.
            if let marker = box.marker { marker.tag = PdfTag(own, "Lbl", next()) }
            content = PdfTag(own, "LBody", next())
        }
        if let inlines = box.inlines {
            // A float or absolute box in the text of an anonymous block stands beside that text, not in its paragraph.
            box.inlineTags = self.inlines(inlines, content, box.element == nil ? parent : content)
        }
        if let table = box.table {
            for caption in table.captions { tag(caption, own, role: "Caption") }
            // The groups in the order the table lays them out: the first header, the bodies, the first footer.
            let header = table.groups.first { $0.kind == .tableHeaderGroup }
            let footer = table.groups.first { $0.kind == .tableFooterGroup }
            let groups = [header].compactMap { $0 } + table.groups.filter { $0 !== header && $0 !== footer } + [footer].compactMap { $0 }
            for group in groups {
                let groupTag = PdfTag(own, group === header ? "THead" : group === footer ? "TFoot" : "TBody", next())
                for row in group.rows {
                    let rowTag = PdfTag(groupTag, "TR", next())
                    for cell in row.cells {
                        tag(cell.block, rowTag, role: cell.block.element == "th" ? "TH" : "TD", scope: group === header ? "Column" : "Row")
                    }
                }
            }
        }
        for child in box.children { tag(child, content) }
    }

    private func inlines(_ inlines: [CssInline], _ content: PdfTag?, _ beside: PdfTag?) -> [(tag: PdfTag?, key: Int64)] {
        var result: [(tag: PdfTag?, key: Int64)] = []
        for inline in inlines {
            let key = next()
            var tag = content
            if case let span?? = Self.span(inline), span.link != nil {
                // The outermost span of the link is its element; a link split by a block has one element in each
                // block; a link inside another (invalid HTML the parser keeps) stands inside the outer one.
                var outer = span
                while let parent = outer.parent, parent.link == outer.link { outer = parent }
                var linkParent = content
                if let outerTag = Self.outer(outer)?.linkTag, outerTag.parent === content { linkParent = outerTag }
                if outer.linkTag?.parent !== linkParent { outer.linkTag = PdfTag(linkParent, "Link", key) }
                tag = outer.linkTag
            }
            switch inline {
            case let .image(image, _, _):
                // An empty alt marks a decoration: an artifact.
                result.append((image.alt == "" ? nil : PdfTag(tag, "Figure", next(), alt: image.alt), key))
            case let .floating(box, _, _), let .outOfFlow(box, _, _):
                self.tag(box, tag === content ? beside : tag)
                result.append((tag, key))
            case let .inlineBlock(box, _, _):
                self.tag(box, tag)
                result.append((tag, key))
            default:
                result.append((tag, key))
            }
        }
        return result
    }

    /// The span of the link around a link's outermost span, if any.
    private static func outer(_ span: CssSpan) -> CssSpan? {
        var current = span.parent
        while let candidate = current {
            if candidate.link != nil && (candidate.parent == nil || candidate.parent!.link != candidate.link) { return candidate }
            current = candidate.parent
        }
        return nil
    }

    private static func span(_ inline: CssInline) -> CssSpan?? {
        switch inline {
        case let .text(_, _, span), let .lineBreak(_, span), let .anchor(_, _, span, _), let .image(_, _, span),
             let .floating(_, _, span), let .inlineBlock(_, _, span), let .outOfFlow(_, _, span):
            return span
        }
    }

    /// The structure type of a box: by its element, a paragraph for a box with only text, none for the root.
    private static func role(_ box: CssBlock) -> String? {
        if box.table != nil { return "Table" }
        if let image = box.image { return image.alt == "" ? nil : "Figure" }
        let text = box.inlines != nil && box.children.isEmpty
        guard let element = box.element else { return "P" }
        switch element {
        case "html", "body": return text ? "P" : nil
        case "h1", "h2", "h3", "h4", "h5", "h6": return "H" + element.dropFirst()
        case "p": return "P"
        case "li": return "LI"
        case "ul", "ol": return "L"
        case "blockquote": return "BlockQuote"
        case "caption", "figcaption": return "Caption"
        case "section", "article": return "Sect"
        default: return text ? "P" : "Div"
        }
    }
}
