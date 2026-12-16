/// Turns the `AlignmentTab` of a document into normal tabs with matching tab stops, for the formats
/// that have no alignment tab (ODT, PDF). Paragraphs in the body, headers, footers and lists are
/// changed; the tabs in table cells and text boxes become plain tabs because their width is not known
/// here. An untouched document comes back as the same instance.
package enum AlignmentTabs {
    package static func expand(_ document: PortableDocument) throws -> PortableDocument {
        var changed = false
        let sections = try document.sections.map { section -> Section in
            var width = section.pageSize.width.points
            if section.orientation == .landscape, section.pageSize.width.points < section.pageSize.height.points {
                width = section.pageSize.height.points
            }
            width = max(1, width - section.margins.left.points - section.margins.right.points)

            let blocks = try expandBlocks(section.blocks, width)
            let header = try band(section.header, width), footer = try band(section.footer, width)
            let firstHeader = try band(section.firstHeader, width), firstFooter = try band(section.firstFooter, width)
            let evenHeader = try band(section.evenHeader, width), evenFooter = try band(section.evenFooter, width)
            if blocks.same, header === section.header, footer === section.footer,
               firstHeader === section.firstHeader, firstFooter === section.firstFooter,
               evenHeader === section.evenHeader, evenFooter === section.evenFooter { return section }
            changed = true
            return try Section(
                blocks: blocks.blocks, pageSize: section.pageSize, orientation: section.orientation,
                margins: section.margins, header: header, footer: footer, firstHeader: firstHeader,
                firstFooter: firstFooter, evenHeader: evenHeader, evenFooter: evenFooter,
                pageNumberStart: section.pageNumberStart, textColumns: section.textColumns,
                lineNumbering: section.lineNumbering, startType: section.startType,
                pageBorders: section.pageBorders,
                headerDistance: section.headerDistance, footerDistance: section.footerDistance,
                headerPushesBody: section.headerPushesBody,
                pageNumberFormat: section.pageNumberFormat)
        }
        return try changed ? document.with(sections: sections) : document
    }

    private static func band(_ value: HeaderFooter?, _ width: Double) throws -> HeaderFooter? {
        guard let value else { return nil }
        let blocks = try expandBlocks(value.blocks, width)
        return blocks.same ? value : HeaderFooter(blocks: blocks.blocks)
    }

    private static func expandBlocks(_ blocks: [Block], _ width: Double) throws -> (blocks: [Block], same: Bool) {
        var same = true
        let result = try blocks.map { block -> Block in
            let replaced = try expandBlock(block, width)
            if replaced !== block { same = false }
            return replaced
        }
        return (same ? blocks : result, same)
    }

    private static func expandBlock(_ block: Block, _ width: Double) throws -> Block {
        switch block {
        case let paragraph as Paragraph where hasTab(paragraph.inlines):
            let (inlines, style) = try expandInlines(paragraph.inlines, paragraph.style, width)
            return Paragraph(inlines: inlines, style: style, sourceStyleBase: paragraph.sourceStyleBase)
        case let heading as Heading where hasTab(heading.inlines):
            let (inlines, style) = try expandInlines(heading.inlines, heading.style, width)
            return Heading(heading.level, inlines: inlines, style: style)
        case let list as ListBlock:
            var changed = false
            let items = try list.items.map { item -> ListItem in
                let inner = try expandBlocks(item.blocks, width)
                if inner.same { return item }
                changed = true
                return ListItem(blocks: inner.blocks)
            }
            return changed
                ? try ListBlock(numberingName: list.numberingName, items: items, nestingLevel: list.nestingLevel)
                : list
        default:
            return block
        }
    }

    private static func hasTab(_ inlines: [Inline]) -> Bool {
        inlines.contains { ($0 is AlignmentTab) || (($0 as? Hyperlink).map { hasTab($0.inlines) } ?? false) }
    }

    private static func expandInlines(
        _ inlines: [Inline], _ style: ParagraphStyle, _ width: Double
    ) throws -> ([Inline], ParagraphStyle) {
        var stops = style.tabStops ?? []
        let left = style.leftIndent?.points ?? 0, right = style.rightIndent?.points ?? 0
        var added = false

        func walk(_ source: [Inline]) throws -> [Inline] {
            try source.map { inline -> Inline in
                if let tab = inline as? AlignmentTab {
                    let (start, end) = tab.relativeTo == .indent ? (left, width - right) : (0, width)
                    let position: Double
                    switch tab.alignment {
                    case .right: position = end
                    case .center: position = start + (end - start) / 2
                    default: position = start
                    }
                    let stop = try TabStop(
                        position: Length(points: max(0, position)), alignment: tab.alignment, leader: tab.leader)
                    if !stops.contains(stop) {
                        stops.append(stop)
                        added = true
                    }
                    return TextRun(text: "\t")
                }
                if let link = inline as? Hyperlink, hasTab(link.inlines) {
                    return try Hyperlink(target: link.target, inlines: walk(link.inlines))
                }
                return inline
            }
        }

        let walked = try walk(inlines)
        return (walked, added ? style.copy { $0.tabStops = stops } : style)
    }
}
