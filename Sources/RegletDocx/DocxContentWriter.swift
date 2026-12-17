import Foundation
import RegletCore

/// Writes WordprocessingML content (paragraphs, runs, lists, notes, fields,
/// hyperlinks, breaks) for the fresh-document and template paths.
enum DocxContentWriter {
    /// List numbering position (level and numId).
    struct Numbering {
        let ilvl: Int
        let numId: Int
    }

    // MARK: - Blocks

    static func writeBlock(
        _ writer: XmlWriter,
        _ block: Block,
        availableWidth: Int64,
        _ context: DocxWriteContext
    ) throws {
        switch block {
        case let paragraph as Paragraph:
            try writeParagraph(writer, paragraph, context, compact: context.spacing.isCompact(paragraph))
        case let heading as Heading:
            try writeParagraph(writer, heading.style, heading.inlines, context)
        case let list as ListBlock:
            try writeListBlock(writer, list, availableWidth: availableWidth, context)
        case let table as TableBlock:
            try DocxTableWriter.writeTableBlock(writer, table, availableWidth: availableWidth, context)
        case let toc as TableOfContents:
            try writeTableOfContents(writer, toc, context)
        case let figures as TableOfFigures:
            try writeTableOfFigures(writer, figures, context)
        case let index as AlphabeticalIndex:
            try writeAlphabeticalIndex(writer, index, context)
        case let image as ImageBlock:
            try DocxImageWriter.writeImageBlock(writer, image, context)
        case let shape as DrawingShape:
            try DocxShapeWriter.writeDrawingShape(writer, shape, context)
        case let field as FormField:
            try DocxFormControls.write(writer, field, context)
        case let equation as Equation where context.bandName == nil:
            try DocxMath.write(writer, equation)
        case is Equation:
            try context.handler.report("DOCX: an equation in a header or footer is not written.")
        case let group as ShapeGroup where context.bandName == nil || group.wrap != .none:
            try DocxShapeWriter.writeShapeGroup(writer, group, availableWidth: availableWidth, context)
        case let group as ShapeGroup:
            try context.handler.report(
                "DOCX: a \(group.isFigure ? "diagram" : "positioned area") in a header or footer is not written.")
        case let chart as Chart where context.bandName == nil && context.chartRelationships[ObjectIdentifier(chart)] != nil:
            try DocxCharts.writeInline(
                writer, chart, context.chartRelationships[ObjectIdentifier(chart)]!, context.takeDrawingId(),
                context.xmlBehavior, availableWidth: availableWidth)
        case is Chart:
            try context.handler.report("DOCX: a chart in a header or footer is not written.")
        case let embedded as EmbeddedObject where context.bandName == nil && context.objectParts[ObjectIdentifier(embedded)] != nil:
            try DocxEmbeddedObjects.write(
                writer, embedded, context.objectParts[ObjectIdentifier(embedded)]!, availableWidth: availableWidth,
                context.xmlBehavior)
        case is EmbeddedObject:
            try context.handler.report("DOCX: an embedded object outside the body is not written.")
        case is ColumnBreak where context.bandName != nil:
            try context.handler.report("DOCX: column breaks in the \(context.bandName!) are omitted.")
        case is ColumnBreak:
            writeColumnBreak(writer)
        case is PageBreak where context.bandName != nil:
            try context.handler.report("DOCX: page breaks in the \(context.bandName!) are omitted.")
        case is PageBreak:
            writePageBreak(writer)
        default:
            break
        }
    }

    static func writePageBreak(_ writer: XmlWriter) {
        writer.startElement("w", "p", DocxConstants.wordprocessingML)
        writer.startElement("w", "r", DocxConstants.wordprocessingML)
        writer.startElement("w", "br", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "type", "page")
        writer.endElement()
        writer.endElement()
        writer.endElement()
    }

    static func writeColumnBreak(_ writer: XmlWriter) {
        writer.startElement("w", "p", DocxConstants.wordprocessingML)
        writer.startElement("w", "r", DocxConstants.wordprocessingML)
        writer.startElement("w", "br", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "type", "column")
        writer.endElement()
        writer.endElement()
        writer.endElement()
    }

    /// A paragraph with a kept named style states only its direct formatting (ADR-0011).
    static func writeParagraph(
        _ writer: XmlWriter, _ paragraph: Paragraph, _ context: DocxWriteContext, compact: Bool = false,
        before: ((XmlWriter) -> Void)? = nil, after: ((XmlWriter) -> Void)? = nil
    ) throws {
        let resolved = ParagraphStyleResolver.tryResolve(
            paragraph.style, sourceBase: paragraph.sourceStyleBase,
            styles: context.styles, sourceStyles: context.sourceStyles)
        try writeParagraph(
            writer, resolved.effective, paragraph.inlines, context,
            compact: compact, inheritedBase: resolved.inheritedBase, before: before, after: after)
    }

    static func writeParagraph(
        _ writer: XmlWriter,
        _ style: ParagraphStyle,
        _ inlines: [Inline],
        _ context: DocxWriteContext,
        numbering: Numbering? = nil,
        compact: Bool = false,
        inheritedBase: ParagraphStyle? = nil,
        before: ((XmlWriter) -> Void)? = nil,
        after: ((XmlWriter) -> Void)? = nil
    ) throws {
        writer.startElement("w", "p", DocxConstants.wordprocessingML)
        try writeParagraphProperties(
            writer, style, numbering: numbering, compact: compact, inheritedBase: inheritedBase, markContext: context)
        // (runs outside the content, as the start of a field whose result runs over several paragraphs)
        before?(writer)

        let previousParagraph = context.paragraph
        context.paragraph = style
        defer { context.paragraph = previousParagraph }
        // A tracked change that runs on from the previous paragraph is opened again here (ADR-0027).
        try DocxRevisions.resume(writer, context)
        for inline in inlines {
            try writeInline(writer, inline, context)
        }

        DocxRevisions.suspend(writer, context)
        after?(writer)
        writer.endElement()
    }

    /// The run formatting the runs of the paragraph inherit: its style when the paragraph
    /// references it by name (then Word applies the `w:rPr` of the style), otherwise nothing
    /// (ADR-0010).
    private static func runBase(_ context: DocxWriteContext) -> RunFormat {
        guard let style = context.paragraph, let name = style.styleName, !name.isEmpty,
              RunFormat.hasFormatting(style) else { return .empty }
        return RunFormat.of(style)
    }

    private static func writeListBlock(
        _ writer: XmlWriter,
        _ list: ListBlock,
        availableWidth: Int64,
        _ context: DocxWriteContext
    ) throws {
        // Lists with the same numbering definition share their numbering and continue each
        // other, as in ODT and PDF.
        let numId = try context.numId(list)

        // The level follows the actual nesting; NestingLevel can increase it and selects the
        // level of the numbering definition.
        let level = max(list.nestingLevel, context.listLevel + 1)
        let ilvl = min(max(level - 1, 0), 8)
        let parentLevel = context.listLevel
        context.listLevel = level
        let scope = context.spacing.enterList(list)
        let spec = try context.numbering.definition(list).levels[ilvl]

        for item in list.items {
            var wroteContent = false

            for block in item.blocks {
                if !wroteContent, let paragraph = block as? Paragraph {
                    // The item's left indent adds to the level's (ListIndents); w:ind states the sum.
                    let itemStyle = paragraph.style.leftIndent == nil
                        ? paragraph.style
                        : paragraph.style.with(leftIndent: try Length(points: ListIndents.itemLeft(spec, ilvl, paragraph.style)))
                    try writeParagraph(
                        writer, itemStyle, paragraph.inlines, context,
                        numbering: Numbering(ilvl: ilvl, numId: numId),
                        compact: context.spacing.isCompact(paragraph))
                    wroteContent = true
                } else if !wroteContent, let heading = block as? Heading {
                    let headingStyle = heading.style.leftIndent == nil
                        ? heading.style
                        : heading.style.with(leftIndent: try Length(points: ListIndents.itemLeft(spec, ilvl, heading.style)))
                    try writeParagraph(
                        writer, headingStyle, heading.inlines, context, numbering: Numbering(ilvl: ilvl, numId: numId))
                    wroteContent = true
                } else if let continuation = block as? Paragraph {
                    // Further paragraphs of the item line up with its text.
                    let resolved = ParagraphStyleResolver.tryResolve(
                        continuation.style, sourceBase: continuation.sourceStyleBase,
                        styles: context.styles, sourceStyles: context.sourceStyles)
                    let indented = resolved.effective.with(leftIndent: try Length(points: ListIndents.itemLeft(spec, ilvl, resolved.effective)))
                    try writeParagraph(
                        writer, indented, continuation.inlines, context,
                        compact: context.spacing.isCompact(continuation),
                        inheritedBase: resolved.inheritedBase)
                } else {
                    try writeBlock(writer, block, availableWidth: availableWidth, context)
                }
            }

            // An item that only carries a nested list (ODT writes deeper levels so: a text:list-item holding a text:list)
            // has no paragraph and no number of its own; an empty numbered paragraph after the nested list would be one
            // more item.
            if !wroteContent, !(!item.blocks.isEmpty && item.blocks.allSatisfy { $0 is ListBlock }) {
                try writeParagraph(
                    writer, .default, [], context,
                    numbering: Numbering(ilvl: ilvl, numId: numId), compact: true)
            }
        }

        context.listLevel = parentLevel
        _ = scope
    }

    static func writeTableOfContents(
        _ writer: XmlWriter, _ toc: TableOfContents, _ context: DocxWriteContext
    ) throws {
        if let title = toc.title, !title.isEmpty {
            try writeParagraph(
                writer, try ParagraphStyle(styleName: "TOCHeading"),
                [TextRun(text: title)], context)
        }

        // TOC field so that Word fills in the page numbers on update.
        let instruction = " TOC \\o \"1-\(toc.maxLevel)\" \\h \\z \\u "
        if let entries = toc.entries, !entries.isEmpty {
            // The entries the source showed are the field's result, as Word writes it: the field begins in the first
            // entry and ends in the last.
            func begin(_ fieldWriter: XmlWriter) {
                writeFieldRun(fieldWriter, fldCharType: "begin", instruction: nil)
                writeFieldRun(fieldWriter, fldCharType: nil, instruction: instruction)
                writeFieldRun(fieldWriter, fldCharType: "separate", instruction: nil)
            }
            for (index, entry) in entries.enumerated() {
                try writeParagraph(
                    writer, entry, context,
                    before: index == 0 ? begin : nil,
                    after: index == entries.count - 1 ? { writeFieldRun($0, fldCharType: "end", instruction: nil) } : nil)
            }
            return
        }

        writer.startElement("w", "p", DocxConstants.wordprocessingML)
        writeFieldRun(writer, fldCharType: "begin", instruction: nil)
        writeFieldRun(writer, fldCharType: nil, instruction: instruction)
        writeFieldRun(writer, fldCharType: "separate", instruction: nil)
        writer.endElement()

        for (level, text) in context.headingList where level <= toc.maxLevel {
            writer.startElement("w", "p", DocxConstants.wordprocessingML)
            writer.startElement("w", "pPr", DocxConstants.wordprocessingML)
            writer.startElement("w", "ind", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "left", Int64((level - 1) * 360))
            writer.endElement()
            writer.endElement()
            writer.startElement("w", "r", DocxConstants.wordprocessingML)
            writer.startElement("w", "t", DocxConstants.wordprocessingML)
            writer.attribute("xml", "space", "", "preserve")
            writer.writeString(try XmlText.clean(text, context.xmlBehavior))
            writer.endElement()
            writer.endElement()
            writer.endElement()
        }

        writer.startElement("w", "p", DocxConstants.wordprocessingML)
        writeFieldRun(writer, fldCharType: "end", instruction: nil)
        writer.endElement()
    }

    /// A table of figures: a `TOC \c` field over the captions of one label; the cached entries are the
    /// caption texts and the application fills in the page numbers on update.
    static func writeTableOfFigures(
        _ writer: XmlWriter, _ figures: TableOfFigures, _ context: DocxWriteContext
    ) throws {
        if let title = figures.title, !title.isEmpty {
            try writeParagraph(writer, try ParagraphStyle(styleName: "TOCHeading"), [TextRun(text: title)], context)
        }
        let captions = context.document.map { FigureIndexScan.captions($0, label: figures.label) } ?? []
        try writeListField(
            writer, " TOC \\h \\z \\c \"\(figures.label)\" ", captions.map(\.text), baseIndent: 0, context)
    }

    /// An alphabetical index: an `INDEX` field over the `XE` entries; the cached entries are the
    /// sorted entries and the application fills in the page numbers on update.
    static func writeAlphabeticalIndex(
        _ writer: XmlWriter, _ index: AlphabeticalIndex, _ context: DocxWriteContext
    ) throws {
        if let title = index.title, !title.isEmpty {
            try writeParagraph(writer, try ParagraphStyle(styleName: "TOCHeading"), [TextRun(text: title)], context)
        }
        let entries = context.document.map { FigureIndexScan.entries($0) } ?? []
        // A main entry appears once, followed by its sub entries.
        var lines: [(text: String, level: Int)] = []
        var previous: String?
        for entry in entries {
            if entry.text != previous {
                lines.append((entry.text, 0))
                previous = entry.text
            }
            if let sub = entry.subText { lines.append((sub, 1)) }
        }
        try writeListField(
            writer, " INDEX \\h \"A\" \\c \"1\" ", lines.map(\.text), baseIndent: 0, context, levels: lines.map(\.level))
    }

    /// A field over several cached paragraphs (table of figures, index): begin, entries, end.
    private static func writeListField(
        _ writer: XmlWriter, _ instruction: String, _ entries: [String], baseIndent: Int,
        _ context: DocxWriteContext, levels: [Int]? = nil
    ) throws {
        writer.startElement("w", "p", DocxConstants.wordprocessingML)
        writeFieldRun(writer, fldCharType: "begin", instruction: nil)
        writeFieldRun(writer, fldCharType: nil, instruction: instruction)
        writeFieldRun(writer, fldCharType: "separate", instruction: nil)
        writer.endElement()

        for (position, entry) in entries.enumerated() {
            let level = levels?[position] ?? 0
            writer.startElement("w", "p", DocxConstants.wordprocessingML)
            writer.startElement("w", "pPr", DocxConstants.wordprocessingML)
            writer.startElement("w", "ind", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "left", Int64(baseIndent + level * 360))
            writer.endElement()
            writer.endElement()
            writer.startElement("w", "r", DocxConstants.wordprocessingML)
            writer.startElement("w", "t", DocxConstants.wordprocessingML)
            writer.attribute("xml", "space", "", "preserve")
            writer.writeString(try XmlText.clean(entry, context.xmlBehavior))
            writer.endElement()
            writer.endElement()
            writer.endElement()
        }

        writer.startElement("w", "p", DocxConstants.wordprocessingML)
        writeFieldRun(writer, fldCharType: "end", instruction: nil)
        writer.endElement()
    }

    /// An index entry is a hidden `XE` field (Word shows it only with the formatting marks): the main
    /// entry and the sub entry are separated by a colon; a quotation mark, a backslash and a colon
    /// inside an entry are escaped.
    private static func writeIndexEntry(_ writer: XmlWriter, _ entry: IndexEntry) {
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: ":", with: "\\:")
        }
        let code = entry.subText.map { escape(entry.text) + ":" + escape($0) } ?? escape(entry.text)
        let steps: [(String?, String?)] = [("begin", nil), (nil, " XE \"\(code)\" "), ("end", nil)]
        for (type, instruction) in steps {
            writer.startElement("w", "r", DocxConstants.wordprocessingML)
            writer.startElement("w", "rPr", DocxConstants.wordprocessingML)
            DocxXml.empty(writer, "vanish")
            writer.endElement()
            if let type {
                writeFieldChar(writer, type)
            } else if let instruction {
                writer.startElement("w", "instrText", DocxConstants.wordprocessingML)
                writer.attribute("xml", "space", "", "preserve")
                writer.writeString(instruction)
                writer.endElement()
            }
            writer.endElement()
        }
    }

    static func writeFieldRun(_ writer: XmlWriter, fldCharType: String?, instruction: String?) {
        writer.startElement("w", "r", DocxConstants.wordprocessingML)
        if let fldCharType {
            writer.startElement("w", "fldChar", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "fldCharType", fldCharType)
            writer.endElement()
        } else if let instruction {
            writer.startElement("w", "instrText", DocxConstants.wordprocessingML)
            writer.attribute("xml", "space", "", "preserve")
            writer.writeString(instruction)
            writer.endElement()
        }
        writer.endElement()
    }

    // MARK: - Paragraph properties

    static func writeParagraphProperties(
        _ writer: XmlWriter,
        _ style: ParagraphStyle,
        numbering: Numbering? = nil,
        compact: Bool = false,
        inheritedBase: ParagraphStyle? = nil,
        markContext: DocxWriteContext? = nil
    ) throws {
        // A value is stated when it is set and differs from what the paragraph inherits.
        func overrides<T: Equatable>(_ value: T?, _ inherited: T?) -> Bool {
            value != nil && (inheritedBase == nil || value != inherited)
        }
        let base = inheritedBase

        writer.startElement("w", "pPr", DocxConstants.wordprocessingML)

        if let styleName = style.styleName, !styleName.isEmpty {
            DocxXml.val(writer, "pStyle", DocxStyleNames.id(styleName))
        }

        // ADR-0011: a paragraph that references a named style states only its direct
        // formatting; the properties it inherits from the style are left to Word.
        if overrides(style.keepWithNext, base?.keepWithNext) { writeToggle(writer, "keepNext", style.keepWithNext) }
        if overrides(style.keepTogether, base?.keepTogether) { writeToggle(writer, "keepLines", style.keepTogether) }
        if overrides(style.pageBreakBefore, base?.pageBreakBefore) {
            writeToggle(writer, "pageBreakBefore", style.pageBreakBefore)
        }
        // Word takes a missing w:widowControl as on: only an explicit off is written.
        if let widowControl = style.widowControl, widowControl != (base?.widowControl ?? true) {
            writeToggle(writer, "widowControl", widowControl)
        }

        if let numbering {
            writer.startElement("w", "numPr", DocxConstants.wordprocessingML)
            DocxXml.val(writer, "ilvl", String(numbering.ilvl))
            DocxXml.val(writer, "numId", String(numbering.numId))
            writer.endElement()
        }

        if let borders = style.borders, overrides(style.borders, base?.borders) {
            writeParagraphBorders(writer, borders)
        }
        if let background = style.background, overrides(style.background, base?.background) {
            writeParagraphShading(writer, background)
        }

        // w:tabs needs at least one w:tab: an explicit empty list clears the stops it would inherit (from the source
        // base, else from its named style), and with none to clear nothing is written.
        let clearBasis = base?.tabStops
            ?? (style.styleName.map { name in name.isEmpty ? nil : markContext?.styles.first { $0.styleName == name }?.tabStops } ?? nil)
        if let tabStops = style.tabStops, overrides(style.tabStops, base?.tabStops),
           !tabStops.isEmpty || clearBasis?.contains(where: { tab in !tabStops.contains { $0.position == tab.position } }) == true {
            writer.startElement("w", "tabs", DocxConstants.wordprocessingML)
            for tab in tabStops {
                writer.startElement("w", "tab", DocxConstants.wordprocessingML)
                DocxXml.wAttribute(writer, "val", tabValue(tab.alignment))
                DocxXml.wAttribute(writer, "pos", DocxXml.twips(tab.position))
                DocxXml.wAttribute(writer, "leader", tabLeaderValue(tab.leader))
                writer.endElement()
            }
            // ADR-0018: clear the inherited stops the explicit set no longer contains.
            for tab in clearBasis ?? [] where !tabStops.contains(where: { $0.position == tab.position }) {
                writer.startElement("w", "tab", DocxConstants.wordprocessingML)
                DocxXml.wAttribute(writer, "val", "clear")
                DocxXml.wAttribute(writer, "pos", DocxXml.twips(tab.position))
                writer.endElement()
            }
            writer.endElement()
        }

        // Word takes a missing w:autoSpaceDE/w:autoSpaceDN as on: only an explicit off is written (schema order: before bidi).
        if let latin = style.eastAsianLatinSpacing, latin != (base?.eastAsianLatinSpacing ?? true) { writeToggle(writer, "autoSpaceDE", latin) }
        if let digits = style.eastAsianDigitSpacing, digits != (base?.eastAsianDigitSpacing ?? true) { writeToggle(writer, "autoSpaceDN", digits) }
        if overrides(style.rightToLeft, base?.rightToLeft) { writeToggle(writer, "bidi", style.rightToLeft) }

        // An unset spacing inherits; compact paragraphs (lists, cells, headers/footers) state an
        // explicit 0 so the built-in 6 pt after does not apply.
        let writeBefore = overrides(style.spaceBefore, base?.spaceBefore)
        let writeAfter = compact || overrides(style.spaceAfter, base?.spaceAfter)
        let writeLine = overrides(style.lineSpacing, base?.lineSpacing)
        if writeBefore || writeAfter || writeLine {
            writer.startElement("w", "spacing", DocxConstants.wordprocessingML)
            if writeBefore {
                DocxXml.wAttribute(writer, "before", DocxXml.twips(style.spaceBefore ?? .zero))
            }
            if writeAfter {
                DocxXml.wAttribute(writer, "after", DocxXml.twips(style.spaceAfter ?? .zero))
            }
            if writeLine, let lineSpacing = style.lineSpacing {
                // w:line="0" would mean automatic.
                switch lineSpacing.rule {
                case .multiple:
                    DocxXml.wAttribute(writer, "line", max(1, DocxXml.roundAway(lineSpacing.factor * 240.0)))
                    DocxXml.wAttribute(writer, "lineRule", "auto")
                case .atLeast:
                    DocxXml.wAttribute(writer, "line", max(1, DocxXml.twips(lineSpacing.height)))
                    DocxXml.wAttribute(writer, "lineRule", "atLeast")
                default:
                    DocxXml.wAttribute(writer, "line", max(1, DocxXml.twips(lineSpacing.height)))
                    DocxXml.wAttribute(writer, "lineRule", "exact")
                }
            }
            writer.endElement()
        }

        let writeLeft = overrides(style.leftIndent, base?.leftIndent)
        let writeRight = overrides(style.rightIndent, base?.rightIndent)
        let writeFirst = overrides(style.firstLineIndent, base?.firstLineIndent)
        if writeLeft || writeRight || writeFirst {
            writer.startElement("w", "ind", DocxConstants.wordprocessingML)
            if writeLeft, let left = style.leftIndent {
                DocxXml.wAttribute(writer, "left", DocxXml.twips(left))
            }
            if writeRight, let right = style.rightIndent {
                DocxXml.wAttribute(writer, "right", DocxXml.twips(right))
            }
            if writeFirst, let first = style.firstLineIndent {
                // The schema has no negative first line: that is what w:hanging is for.
                DocxXml.wAttribute(writer, first.points < 0 ? "hanging" : "firstLine", abs(DocxXml.twips(first)))
            }
            writer.endElement()
        }

        if let alignment = style.alignment, overrides(style.alignment, base?.alignment) {
            DocxXml.val(writer, "jc", alignmentValue(alignment))
        }

        // The paragraph mark (only in a paragraph: a style's w:pPr has no w:rPr): its own font, else the paragraph's.
        if let markContext {
            var mark = RunFormat()
            mark.fontFamily = style.markFontFamily ?? (overrides(style.fontFamily, base?.fontFamily) ? style.fontFamily : nil)
            mark.fontSize = style.markFontSize ?? (overrides(style.fontSize, base?.fontSize) ? style.fontSize : nil)
            mark.bold = style.markBold
            if !mark.isEmpty {
                writer.startElement("w", "rPr", DocxConstants.wordprocessingML)
                try writeRunFormat(writer, mark, markContext.xmlBehavior, markContext.handler)
                writer.endElement()
            }
        }

        writer.endElement()
    }

    static func writeParagraphBorders(_ writer: XmlWriter, _ borders: ParagraphBorders) {
        writer.startElement("w", "pBdr", DocxConstants.wordprocessingML)
        // An empty set is an explicit "no borders": every side is cleared, including sides the
        // inherited style may have (ADR-0016).
        let clearAll = ![borders.top, borders.left, borders.bottom, borders.right]
            .contains { $0 != nil && $0!.style != .none }
        writeParagraphBorder(writer, "top", borders.top, clearAll: clearAll)
        writeParagraphBorder(writer, "left", borders.left, clearAll: clearAll)
        writeParagraphBorder(writer, "bottom", borders.bottom, clearAll: clearAll)
        writeParagraphBorder(writer, "right", borders.right, clearAll: clearAll)
        writer.endElement()
    }

    static func writeParagraphBorder(
        _ writer: XmlWriter, _ side: String, _ border: ParagraphBorder?, clearAll: Bool = false
    ) {
        guard let border, border.style != .none else {
            if clearAll {
                writer.startElement("w", side, DocxConstants.wordprocessingML)
                DocxXml.wAttribute(writer, "val", "nil")
                writer.endElement()
            }
            return
        }
        writer.startElement("w", side, DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "val", borderValue(border.style))
        DocxXml.wAttribute(writer, "sz", DocxXml.eighthPoints(border.width))
        DocxXml.wAttribute(writer, "space", Int64(0))
        DocxXml.wAttribute(writer, "color", DocxXml.hexColor(border.color))
        writer.endElement()
    }

    /// Writes a toggle: nothing when unset, `<w:name/>` when on, `<w:name w:val="0"/>` when off.
    static func writeToggle(_ writer: XmlWriter, _ name: String, _ value: Bool?) {
        switch value {
        case true?: DocxXml.empty(writer, name)
        case false?: writeOff(writer, name)
        case nil: break
        }
    }

    static func writeOff(_ writer: XmlWriter, _ name: String) {
        writer.startElement("w", name, DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "val", "0")
        writer.endElement()
    }

    static func writeParagraphShading(_ writer: XmlWriter, _ color: Color) {
        writer.startElement("w", "shd", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "val", "clear")
        DocxXml.wAttribute(writer, "color", "auto")
        DocxXml.wAttribute(writer, "fill", DocxXml.hexColor(color))
        writer.endElement()
    }

    // MARK: - Inlines

    static func writeInline(_ writer: XmlWriter, _ inline: Inline, _ context: DocxWriteContext) throws {
        switch inline {
        case let textRun as TextRun:
            try writeTextRun(writer, textRun, context)
        case let hyperlink as Hyperlink:
            try writeHyperlink(writer, hyperlink, context)
        case let bookmark as Bookmark:
            try writeBookmark(writer, bookmark, context)
        case let end as BookmarkEnd:
            if let id = context.openBookmarks.removeValue(forKey: end.name) {
                writer.startElement("w", "bookmarkEnd", DocxConstants.wordprocessingML)
                DocxXml.wAttribute(writer, "id", String(id))
                writer.endElement()
                if let permission = context.openPermissions.removeValue(forKey: end.name) {
                    writer.startElement("w", "permEnd", DocxConstants.wordprocessingML)
                    DocxXml.wAttribute(writer, "id", permission)
                    writer.endElement()
                }
            } else {
                try context.handler.report("DOCX: the end of the bookmark '\(end.name)' has no start; it is omitted.")
            }
        case let comment as Comment:
            DocxComments.writeStart(writer, comment, context)
        case let end as CommentEnd:
            try DocxComments.writeEnd(writer, end, context)
        case let change as TrackedChange:
            try DocxRevisions.writeStart(writer, change, context)
        case let end as TrackedChangeEnd:
            try DocxRevisions.writeEnd(writer, end, context)
        case let footnote as Footnote:
            try writeNoteReference(writer, footnote, context)
        case let picture as InlineImage:
            try DocxImageWriter.writeImageBlock(writer, picture.image, context, inLine: true)
        case is PageNumberField:
            try writeField(writer, " PAGE ", result: nil, context)
        case is PageCountField:
            try writeField(writer, " NUMPAGES ", result: nil, context)
        case let dateField as DateField:
            try writeField(
                writer, " " + DatePicture.instruction(dateField) + " ",
                result: dateField.value.map { DatePicture.format($0, dateField.format) }, context)
        case let docProperty as DocPropertyField:
            try writeField(writer, " DOCPROPERTY \(fieldArgument(docProperty.name)) ", result: context.fields?.property(docProperty.name), context)
        case let docVariable as DocVariableField:
            try writeField(writer, " DOCVARIABLE \(fieldArgument(docVariable.name)) ", result: context.fields?.variable(docVariable.name), context)
        case let entry as IndexEntry:
            writeIndexEntry(writer, entry)
        case let tab as AlignmentTab:
            writer.startElement("w", "r", DocxConstants.wordprocessingML)
            writer.startElement("w", "ptab", DocxConstants.wordprocessingML)
            writer.attribute("w", "relativeTo", DocxConstants.wordprocessingML, tab.relativeTo == .indent ? "indent" : "margin")
            writer.attribute("w", "alignment", DocxConstants.wordprocessingML, tab.alignment == .center ? "center" : tab.alignment == .right ? "right" : "left")
            let leader: String
            switch tab.leader {
            case .dot: leader = "dot"
            case .hyphen: leader = "hyphen"
            case .underscore: leader = "underscore"
            case .none: leader = "none"
            }
            writer.attribute("w", "leader", DocxConstants.wordprocessingML, leader)
            writer.endElement()
            writer.endElement()
        case let pageRef as PageRefField:
            try writeField(writer, " PAGEREF \(context.bookmarkName(pageRef.bookmarkName)) \\h ", result: pageRef.result, context)
        case let field as Field:
            let result = field.result ?? context.fields.flatMap { FieldEvaluator.evaluate(field, context: $0) }
            try writeField(writer, " \(field.instruction) ", result: result, context)
        default:
            break
        }
    }

    private static func writeBookmark(_ writer: XmlWriter, _ bookmark: Bookmark, _ context: DocxWriteContext) throws {
        let id = try context.takeBookmarkId()
        let idText = String(id)
        writer.startElement("w", "bookmarkStart", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "id", idText)
        DocxXml.wAttribute(writer, "name", context.bookmarkName(bookmark.name))
        writer.endElement()
        if context.bookmarkRanges.contains(bookmark.name) {
            context.openBookmarks[bookmark.name] = id
            if context.editableRanges.contains(bookmark.name) {
                writer.startElement("w", "permStart", DocxConstants.wordprocessingML)
                DocxXml.wAttribute(writer, "id", context.openPermission(bookmark.name))
                DocxXml.wAttribute(writer, "edGrp", "everyone")
                writer.endElement()
            }
            return
        }
        if context.editableRanges.contains(bookmark.name) {
            try context.handler.report("DOCX: the bookmark '\(bookmark.name)' has no end, so it cannot be an editable range.")
        }
        writer.startElement("w", "bookmarkEnd", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "id", idText)
        writer.endElement()
    }

    /// DOCX bookmark names must start with a letter and contain no spaces;
    /// other characters are replaced with an underscore. Matches .NET's
    /// `char.IsLetterOrDigit`/`char.IsLetter` (Unicode categories, so letters,
    /// digits and combining marks behave like the reference).
    static func docxBookmarkName(_ name: String) -> String {
        // Iterate UTF-16 code units like .NET's `foreach (char …)`, so surrogate
        // halves are replaced individually. `char.IsLetterOrDigit` is Unicode
        // categories Lu/Ll/Lt/Lm/Lo plus Nd.
        let lettersAndDigits = CharacterSet.letters.union(.decimalDigits)
        var result = ""
        result.reserveCapacity(name.count)
        for unit in name.utf16 {
            if unit == 0x5F {
                result.append("_")
            } else if let scalar = Unicode.Scalar(unit), lettersAndDigits.contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else {
                result.append("_")
            }
        }
        if result.isEmpty || !(result.unicodeScalars.first.map { $0 == "_" || CharacterSet.letters.contains($0) } ?? false) {
            result = "_" + result
        }
        return result
    }

    private static func writeNoteReference(
        _ writer: XmlWriter, _ footnote: Footnote, _ context: DocxWriteContext
    ) throws {
        guard let reference = context.noteReference(footnote) else {
            try context.handler.report("DOCX: a note reference without an assigned ID is omitted.")
            return
        }
        let isEndnote = reference.kind == .endnote
        writer.startElement("w", "r", DocxConstants.wordprocessingML)
        writer.startElement("w", "rPr", DocxConstants.wordprocessingML)
        writer.startElement("w", "rStyle", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "val", isEndnote ? "EndnoteReference" : "FootnoteReference")
        writer.endElement()
        writer.endElement()
        writer.startElement(
            "w", isEndnote ? "endnoteReference" : "footnoteReference", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "id", String(reference.id))
        writer.endElement()
        writer.endElement()
    }

    static func isInternalTarget(_ target: String) -> Bool {
        target.hasPrefix("#") && target.count > 1
    }

    private static func writeHyperlink(
        _ writer: XmlWriter, _ hyperlink: Hyperlink, _ context: DocxWriteContext
    ) throws {
        // A tracked change cannot run across the hyperlink element: it is closed before and opened inside (ADR-0027).
        if isInternalTarget(hyperlink.target) {
            DocxRevisions.suspend(writer, context)
            writer.startElement("w", "hyperlink", DocxConstants.wordprocessingML)
            writer.attribute(
                "w", "anchor", DocxConstants.wordprocessingML,
                context.bookmarkName(String(hyperlink.target.dropFirst())))
            try DocxRevisions.resume(writer, context)
            for inline in hyperlink.inlines {
                try writeInline(writer, inline, context)
            }
            DocxRevisions.suspend(writer, context)
            writer.endElement()
            try DocxRevisions.resume(writer, context)
            return
        }

        let relationshipId = context.hyperlinkRelationships[hyperlink.target]
        if let relationshipId {
            DocxRevisions.suspend(writer, context)
            writer.startElement("w", "hyperlink", DocxConstants.wordprocessingML)
            writer.attribute("r", "id", DocxConstants.relationships, relationshipId)
            try DocxRevisions.resume(writer, context)
        } else {
            try context.handler.report("DOCX: hyperlink is not linked (body only).")
        }

        for inline in hyperlink.inlines {
            try writeInline(writer, inline, context)
        }

        if relationshipId != nil {
            DocxRevisions.suspend(writer, context)
            writer.endElement()
            try DocxRevisions.resume(writer, context)
        }
    }

    static func writeTextRun(_ writer: XmlWriter, _ textRun: TextRun, _ context: DocxWriteContext) throws {
        writer.startElement("w", "r", DocxConstants.wordprocessingML)
        try writeRunProperties(writer, textRun, context)
        try writeText(writer, textRun.text, context.xmlBehavior, deleted: DocxRevisions.inDeletion(context))
        writer.endElement()
    }

    /// Writes the run: the character style stays a reference, the rest is the formatting the run
    /// shows next to what it inherits (ADR-0010).
    static func writeRunProperties(_ writer: XmlWriter, _ run: TextRun, _ context: DocxWriteContext) throws {
        // The common case: neither the run nor its paragraph style formats anything.
        if run.characterStyleName == nil && !RunFormat.hasFormatting(run)
            && !(context.paragraph.map(RunFormat.hasFormatting) ?? false) {
            return
        }

        let characterStyle = RunFormatResolver.find(context.characterStyles, run.characterStyleName)
        let format = RunFormat.of(
            RunFormatResolver.resolve(run, paragraphStyle: context.paragraph, characterStyle: characterStyle)
        ).difference(runBase(context))
        let styleName = run.characterStyleName.flatMap { $0.isEmpty ? nil : $0 }
        if format.isEmpty && styleName == nil { return }

        writer.startElement("w", "rPr", DocxConstants.wordprocessingML)
        if let styleName { DocxXml.val(writer, "rStyle", DocxStyleNames.id(styleName)) }
        try writeRunFormat(writer, format, context.xmlBehavior, context.handler)
        writer.endElement()
    }

    /// Writes the run formatting (ADR-0010). A property the source does not set stays absent, so
    /// the inherited value applies; an explicit off is `w:val="0"` or `w:u w:val="none"`.
    static func writeRunFormat(
        _ writer: XmlWriter, _ format: RunFormat, _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ handler: UnsupportedFeatureHandler? = nil
    ) throws {
        if format.fontFamily != nil || format.eastAsianFontFamily != nil {
            try writeFonts(
                writer, format.fontFamily.map { try XmlText.clean(FontFamilies.resolve($0).name, xmlBehavior) },
                eastAsian: format.eastAsianFontFamily.map { try XmlText.clean($0, xmlBehavior) })
        }
        writeToggle(writer, "b", format.bold)
        writeToggle(writer, "i", format.italic)
        writeToggle(writer, "caps", format.allCaps)
        writeToggle(writer, "smallCaps", format.smallCaps)
        switch format.strikethrough {
        case .single?: DocxXml.empty(writer, "strike")
        case .double?: DocxXml.empty(writer, "dstrike")
        case TextStrikethrough.none?:
            writeOff(writer, "strike")
            writeOff(writer, "dstrike")
        case nil: break
        }
        if let effects = format.effects {
            // CT_RPr: outline, shadow, emboss, imprint follow the strikethrough.
            writeToggle(writer, "outline", effects.contains(.outline))
            writeToggle(writer, "shadow", effects.contains(.shadow))
            writeToggle(writer, "emboss", effects.contains(.emboss))
            writeToggle(writer, "imprint", effects.contains(.engrave))
        }
        writeToggle(writer, "vanish", format.hidden)
        if let color = format.color {
            DocxXml.val(writer, "color", DocxXml.hexColor(color))
        }
        if let characterSpacing = format.characterSpacing, characterSpacing.points != 0 {
            DocxXml.val(writer, "spacing", String(DocxXml.twips(characterSpacing)))
        }
        if let scaling = format.horizontalScaling, abs(scaling - 100) > 1e-9 {
            DocxXml.val(writer, "w", String(DocxXml.roundAway(scaling)))
        }
        if let kerning = format.kerning {
            // 0 means "kerning from every font size"; ODT's boolean enables kerning that way.
            DocxXml.val(writer, "kern", String(DocxXml.halfPoints(kerning)))
        }
        if let position = format.position {
            DocxXml.val(writer, "position", String(DocxXml.halfPoints(position)))
        }
        if let fontSize = format.fontSize {
            let size = String(DocxXml.halfPoints(fontSize))
            DocxXml.val(writer, "sz", size)
            DocxXml.val(writer, "szCs", size)
        }
        // Word's marker knows 16 colours; any other highlight falls back to shading below.
        let highlightName = format.highlight.flatMap(DocxHighlight.name(of:))
        if let highlightName { DocxXml.val(writer, "highlight", highlightName) }
        if let underline = format.effectiveUnderline {
            writer.startElement("w", "u", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "val", underlineValue(underline))
            if let underlineColor = format.underlineColor {
                DocxXml.wAttribute(writer, "color", DocxXml.hexColor(underlineColor))
            }
            writer.endElement()
        }
        if let runBorder = format.border {
            writeParagraphBorder(writer, "bdr", runBorder)
        }
        var background = format.background
        if let unnamed = format.highlight, highlightName == nil {
            let hex = DocxXml.hexColor(unnamed)
            try handler?.reportOnce(background == nil
                ? "DOCX: the highlight colour \(hex) is not one of Word's 16 marker colours; it is written as shading."
                : "DOCX: the highlight colour \(hex) is not one of Word's 16 marker colours and the run has a background; the highlight is omitted.")
            background = background ?? unnamed
        }
        if let fill = background {
            writer.startElement("w", "shd", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "val", "clear")
            DocxXml.wAttribute(writer, "color", "auto")
            DocxXml.wAttribute(writer, "fill", DocxXml.hexColor(fill))
            writer.endElement()
        }
        if format.position == nil, let baseline = format.baseline {
            DocxXml.val(
                writer, "vertAlign",
                baseline == .superscript ? "superscript" : baseline == .subscript ? "subscript" : "baseline")
        }
    }

    static func writeFonts(_ writer: XmlWriter, _ fontFamily: String?, eastAsian: String? = nil) {
        writer.startElement("w", "rFonts", DocxConstants.wordprocessingML)
        if let fontFamily {
            DocxXml.wAttribute(writer, "ascii", fontFamily)
            DocxXml.wAttribute(writer, "hAnsi", fontFamily)
        }
        if let eastAsian { DocxXml.wAttribute(writer, "eastAsia", eastAsian) }
        if let fontFamily { DocxXml.wAttribute(writer, "cs", fontFamily) }
        writer.endElement()
    }

    /// Writes run text; line breaks and tabs become `w:br` and `w:tab`, which `w:t` cannot carry.
    static func writeText(
        _ writer: XmlWriter, _ text: String, _ xmlBehavior: InvalidXmlCharacterBehavior, deleted: Bool = false
    ) throws {
        let scalars = Array(try XmlText.clean(text, xmlBehavior).unicodeScalars)
        func element(_ range: Range<Int>) {
            var part = String.UnicodeScalarView()
            part.append(contentsOf: scalars[range])
            writeTextElement(writer, String(part), deleted)
        }
        var start = 0
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar == "\t" || scalar == "\n" || scalar == "\r" else {
                index += 1
                continue
            }
            if index > start { element(start..<index) }
            writer.startElement("w", scalar == "\t" ? "tab" : "br", DocxConstants.wordprocessingML)
            writer.endElement()
            // \r\n is one break.
            index += scalar == "\r" && index + 1 < scalars.count && scalars[index + 1] == "\n" ? 2 : 1
            start = index
        }
        if start < scalars.count || scalars.isEmpty { element(start..<scalars.count) }
    }

    private static func writeTextElement(_ writer: XmlWriter, _ text: String, _ deleted: Bool) {
        // Deleted text is w:delText (ADR-0027).
        writer.startElement("w", deleted ? "delText" : "t", DocxConstants.wordprocessingML)
        if needsSpacePreservation(text) {
            writer.attribute("xml", "space", "", "preserve")
        }
        writer.writeString(text)
        writer.endElement()
    }

    static func needsSpacePreservation(_ text: String) -> Bool {
        if text.isEmpty { return false }
        let scalars = Array(text.unicodeScalars)
        if isWhitespace(scalars[0]) || isWhitespace(scalars[scalars.count - 1]) {
            return true
        }
        if scalars.count > 1 {
            for index in 1..<scalars.count where isWhitespace(scalars[index]) && isWhitespace(scalars[index - 1]) {
                return true
            }
        }
        return scalars.contains { $0 == "\t" || $0 == "\n" || $0 == "\r" }
    }

    private static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case " ", "\t", "\n", "\r", "\u{000B}", "\u{000C}", "\u{0085}", "\u{00A0}", "\u{1680}",
            "\u{2000}"..."\u{200A}", "\u{2028}", "\u{2029}", "\u{202F}", "\u{205F}", "\u{3000}":
            return true
        default:
            return false
        }
    }

    /// An empty run: a field takes the run formatting of its paragraph, as a text run without its own does (and as
    /// the PDF draws it).
    private static let fieldRun = TextRun(text: "")

    static func writeField(
        _ writer: XmlWriter, _ instruction: String, result: String?, _ context: DocxWriteContext
    ) throws {
        let xmlBehavior = context.xmlBehavior
        writer.startElement("w", "r", DocxConstants.wordprocessingML)
        try writeRunProperties(writer, fieldRun, context)
        writeFieldChar(writer, "begin")
        writer.endElement()

        writer.startElement("w", "r", DocxConstants.wordprocessingML)
        try writeRunProperties(writer, fieldRun, context)
        writer.startElement("w", "instrText", DocxConstants.wordprocessingML)
        writer.attribute("xml", "space", "", "preserve")
        writer.writeString(try XmlText.clean(instruction, xmlBehavior))
        writer.endElement()
        writer.endElement()

        if let result {
            writer.startElement("w", "r", DocxConstants.wordprocessingML)
            try writeRunProperties(writer, fieldRun, context)
            writeFieldChar(writer, "separate")
            writer.endElement()

            writer.startElement("w", "r", DocxConstants.wordprocessingML)
            try writeRunProperties(writer, fieldRun, context)
            try writeText(writer, result, xmlBehavior)
            writer.endElement()
        }

        writer.startElement("w", "r", DocxConstants.wordprocessingML)
        try writeRunProperties(writer, fieldRun, context)
        writeFieldChar(writer, "end")
        writer.endElement()
    }

    private static func writeFieldChar(_ writer: XmlWriter, _ type: String) {
        writer.startElement("w", "fldChar", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "fldCharType", type)
        writer.endElement()
    }


    // MARK: - Notes

    static func writeNotes(
        _ writer: XmlWriter,
        _ notes: [(id: Int, note: Footnote)],
        isEndnote: Bool,
        _ context: DocxWriteContext
    ) throws {
        let root = isEndnote ? "endnotes" : "footnotes"
        let element = isEndnote ? "endnote" : "footnote"
        writer.startElement("w", root, DocxConstants.wordprocessingML)
        DocxConstants.writeCompatibilityNamespaces(writer)
        writeNoteSeparator(writer, element: element, type: "separator", id: -1)
        writeNoteSeparator(writer, element: element, type: "continuationSeparator", id: 0)

        for (id, note) in notes {
            writer.startElement("w", element, DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "id", String(id))
            try writeNoteBlocks(writer, note, isEndnote: isEndnote, context)
            writer.endElement()
        }
        writer.endElement()
    }

    private static func writeNoteSeparator(
        _ writer: XmlWriter, element: String, type: String, id: Int
    ) {
        writer.startElement("w", element, DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "type", type)
        DocxXml.wAttribute(writer, "id", String(id))
        writer.startElement("w", "p", DocxConstants.wordprocessingML)
        writer.startElement("w", "r", DocxConstants.wordprocessingML)
        writer.startElement("w", type, DocxConstants.wordprocessingML)
        writer.endElement()
        writer.endElement()
        writer.endElement()
        writer.endElement()
    }

    private static func writeNoteBlocks(
        _ writer: XmlWriter, _ note: Footnote, isEndnote: Bool, _ context: DocxWriteContext
    ) throws {
        var first = true
        var wroteAny = false
        for block in note.blocks {
            switch block {
            case let paragraph as Paragraph:
                try writeNoteParagraph(writer, paragraph.inlines, first: first, isEndnote: isEndnote, context)
                first = false
                wroteAny = true
            case let heading as Heading:
                try writeNoteParagraph(writer, heading.inlines, first: first, isEndnote: isEndnote, context)
                first = false
                wroteAny = true
            default:
                try context.handler.report("DOCX: \(type(of: block)) in a note is not rendered.")
            }
        }
        if !wroteAny {
            try writeNoteParagraph(writer, [], first: first, isEndnote: isEndnote, context)
        }
    }

    private static func writeNoteParagraph(
        _ writer: XmlWriter,
        _ inlines: [Inline],
        first: Bool,
        isEndnote: Bool,
        _ context: DocxWriteContext
    ) throws {
        writer.startElement("w", "p", DocxConstants.wordprocessingML)
        writer.startElement("w", "pPr", DocxConstants.wordprocessingML)
        writer.startElement("w", "pStyle", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "val", isEndnote ? "EndnoteText" : "FootnoteText")
        writer.endElement()
        writer.endElement()

        if first {
            writer.startElement("w", "r", DocxConstants.wordprocessingML)
            writer.startElement("w", "rPr", DocxConstants.wordprocessingML)
            writer.startElement("w", "rStyle", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "val", isEndnote ? "EndnoteReference" : "FootnoteReference")
            writer.endElement()
            writer.endElement()
            writer.startElement(
                "w", isEndnote ? "endnoteRef" : "footnoteRef", DocxConstants.wordprocessingML)
            writer.endElement()
            writer.endElement()
        }

        let previousParagraph = context.paragraph
        context.paragraph = nil
        defer { context.paragraph = previousParagraph }
        for inline in inlines {
            try writeInline(writer, inline, context)
        }

        writer.endElement()
    }

    // MARK: - Enumeration helpers

    static func enumerateImages(_ blocks: [Block]) -> [ImageBlock] {
        var images: [ImageBlock] = []
        for block in blocks {
            switch block {
            case let image as ImageBlock:
                images.append(image)
            case let paragraph as Paragraph:
                images.append(contentsOf: InlineImage.images(in: paragraph.inlines))
            case let heading as Heading:
                images.append(contentsOf: InlineImage.images(in: heading.inlines))
            case let list as ListBlock:
                for item in list.items {
                    images.append(contentsOf: enumerateImages(item.blocks))
                }
            case let shape as DrawingShape:
                images.append(contentsOf: enumerateImages(shape.content ?? []))
            case let group as ShapeGroup:
                images.append(contentsOf: enumerateImages(group.shapes.map(\.shape)))
            case let table as TableBlock:
                for row in table.rows {
                    for cell in row.cells {
                        images.append(contentsOf: enumerateImages(cell.blocks))
                    }
                }
            default:
                break
            }
        }
        return images
    }

    static func enumerateHyperlinks(_ blocks: [Block]) -> [String] {
        var targets: [String] = []
        for block in blocks {
            switch block {
            case let paragraph as Paragraph:
                targets.append(contentsOf: hyperlinkTargets(paragraph.inlines))
            case let heading as Heading:
                targets.append(contentsOf: hyperlinkTargets(heading.inlines))
            case let list as ListBlock:
                for item in list.items {
                    targets.append(contentsOf: enumerateHyperlinks(item.blocks))
                }
            case let table as TableBlock:
                for row in table.rows {
                    for cell in row.cells {
                        targets.append(contentsOf: enumerateHyperlinks(cell.blocks))
                    }
                }
            case let toc as TableOfContents:
                targets.append(contentsOf: enumerateHyperlinks(toc.entries ?? []))
            default:
                break
            }
        }
        return targets
    }

    /// A name as the argument of a field: in quotation marks when it holds a space or one itself.
    private static func fieldArgument(_ name: String) -> String {
        guard name.contains(where: { $0.isWhitespace || $0 == "\"" }) else { return name }
        return "\"" + name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func hyperlinkTargets(_ inlines: [Inline]) -> [String] {
        inlines.compactMap { ($0 as? Hyperlink)?.target }
    }

    // MARK: - Values

    static func borderValue(_ style: BorderStyle) -> String {
        switch style {
        case .double: return "double"
        case .dotted: return "dotted"
        case .dashed: return "dashed"
        default: return "single"
        }
    }

    static func tabValue(_ alignment: TabStopAlignment) -> String {
        switch alignment {
        case .center: return "center"
        case .right: return "right"
        case .decimal: return "decimal"
        default: return "left"
        }
    }

    static func tabLeaderValue(_ leader: TabStopLeader) -> String {
        switch leader {
        case .dot: return "dot"
        case .hyphen: return "hyphen"
        case .underscore: return "underscore"
        default: return "none"
        }
    }

    static func underlineValue(_ style: TextUnderlineStyle) -> String {
        switch style {
        case TextUnderlineStyle.none: return "none"
        case .double: return "double"
        case .dotted: return "dotted"
        case .dashed: return "dash"
        case .wave: return "wave"
        default: return "single"
        }
    }

    static func alignmentValue(_ alignment: TextAlignment) -> String {
        switch alignment {
        case .center: return "center"
        case .right: return "right"
        case .justify: return "both"
        default: return "left"
        }
    }
}
