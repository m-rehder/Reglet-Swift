import RegletCore

/// Key of an automatic paragraph style: style, compact spacing and break before.
struct OdtParagraphKey: Hashable {
    let style: ParagraphStyle
    let compact: Bool
    let breakBefore: OdtBreak?
    /// The paragraph only references its named style (ADR-0011): no automatic style.
    var referenceOnly = false
    /// The paragraph needs an automatic style although no property is set (direct formatting
    /// that undoes the named style, or a cell alignment).
    var forceStyle = false
}

/// Automatic ODT paragraph styles. The same `ParagraphSpacing` state is carried
/// along when collecting and when writing, so that both passes recognize compact
/// paragraphs (lists, table cells) identically.
final class OdtParagraphStyles {
    private var names: [OdtParagraphKey: String]

    private init(
        names: [OdtParagraphKey: String],
        breaks: OdtBreakPlan,
        cellStyles: OdtTableCellStyles,
        headings: [(level: Int, text: String)],
        defaultFontSize: Double
    ) {
        self.names = names
        self.breaks = breaks
        self.cellStyles = cellStyles
        self.headings = headings
        self.defaultFontSize = defaultFontSize
    }

    /// The document font size, used when a style states a baseline shift but no size of its own
    /// (ODF needs a percentage).
    let defaultFontSize: Double
    /// The named paragraph styles of the document (ADR-0011).
    private(set) var styles: [ParagraphStyle] = []
    /// The named paragraph styles as they were read (ADR-0011).
    private(set) var sourceStyles: [ParagraphStyle] = []
    /// The named character styles (ADR-0010); a run resolves the style it references.
    var characterStyles: [CharacterStyle] = []
    var bookmarkRanges: Set<String> = []
    /// The comments of the body (ADR-0026) with their annotation names.
    var commentNames: [ObjectIdentifier: String] = [:]
    /// The model ids of the comments that have an explicit `CommentEnd`; the others are points.
    var commentEnded: Set<Int> = []
    /// The comments whose range is open: model id → comment.
    var openComments: [Int: Comment] = [:]
    /// The plan for the tracked changes of the body (ADR-0027); nil in a band, where there are none.
    var revisions: OdtRevisions.Plan?
    /// The registered images, for the inline images a paragraph writes (`InlineImage`).
    var images: [ObjectIdentifier: OdtImageResource] = [:]
    /// The block groups of the document, for the captions and index entries of a list block.
    var groups: [[Block]] = []
    var fields: FieldContext?

    /// Planned page and section breaks.
    let breaks: OdtBreakPlan
    /// Automatic cell, row and table styles (table features).
    let cellStyles: OdtTableCellStyles
    /// The headings of the document (for a table of contents).
    let headings: [(level: Int, text: String)]
    /// State for the write pass.
    let spacing = ParagraphSpacing()
    /// In headers/footers page breaks cannot be represented; they are reported
    /// in advance and skipped when writing.
    private(set) var suppressPageBreaks = false

    private var footnoteIndex = 0
    private var endnoteIndex = 0

    /// Returns the next footnote citation number.
    func nextFootnoteIndex() -> Int { footnoteIndex += 1; return footnoteIndex }
    /// Returns the next endnote citation number.
    func nextEndnoteIndex() -> Int { endnoteIndex += 1; return endnoteIndex }

    var entries: [(key: OdtParagraphKey, name: String)] { names.map { ($0.key, $0.value) } }

    func name(
        for style: ParagraphStyle, compact: Bool, pageBreak: OdtBreak?,
        referenceOnly: Bool = false, forceStyle: Bool = false
    ) -> String? {
        referenceOnly ? nil : names[OdtParagraphKey(
            style: style, compact: compact, breakBefore: pageBreak, forceStyle: forceStyle)]
    }

    /// The style a paragraph is written with and whether it only references its named style
    /// (ADR-0011). A reference-only paragraph keeps the named style; a direct formatting change
    /// gets an automatic style built from the resolved formatting.
    static func resolve(
        _ paragraph: Paragraph, _ styles: [ParagraphStyle]?, _ sourceStyles: [ParagraphStyle]?
    ) -> (style: ParagraphStyle, referenceOnly: Bool, forceStyle: Bool) {
        let resolved = ParagraphStyleResolver.tryResolve(
            paragraph.style, sourceBase: paragraph.sourceStyleBase, styles: styles, sourceStyles: sourceStyles)
        guard let inheritedBase = resolved.inheritedBase else { return (paragraph.style, false, false) }
        let referenceOnly = !ParagraphStyleResolver.hasDirectFormatting(resolved.effective, inheritedBase)
        return (resolved.effective, referenceOnly, !referenceOnly)
    }

    static func collect(
        _ document: PortableDocument,
        nameStart: Int = 0,
        cellStart: Int = 0,
        rowStart: Int = 0,
        tableStart: Int = 0,
        tableBreakStart: Int = 0
    ) -> OdtParagraphStyles {
        collect(
            document.sections.map { $0.blocks }, prefix: "P", bands: false,
            breaks: OdtBreakPlan.create(document, tableBreakStart: tableBreakStart),
            nameStart: nameStart, cellStart: cellStart, rowStart: rowStart, tableStart: tableStart,
            defaultFontSize: document.defaults.fontSize.points,
            styles: document.styles, sourceStyles: document.sourceStyles)
    }

    /// Collects the paragraph styles of several block groups. Headers/footers
    /// (`bands`) are compact and suppress page breaks.
    static func collect(
        _ groups: [[Block]],
        prefix: String,
        bands: Bool,
        breaks: OdtBreakPlan? = nil,
        nameStart: Int = 0,
        cellStart: Int = 0,
        rowStart: Int = 0,
        tableStart: Int = 0,
        defaultFontSize: Double = 11.0,
        styles: [ParagraphStyle]? = nil,
        sourceStyles: [ParagraphStyle]? = nil
    ) -> OdtParagraphStyles {
        let breaks = breaks ?? OdtBreakPlan.empty
        var names: [OdtParagraphKey: String] = [:]
        let spacing = ParagraphSpacing()
        for blocks in groups {
            let compactScope = bands ? spacing.enterCompact() : nil
            for key in enumerate(blocks, spacing: spacing, breaks: breaks, styles, sourceStyles)
            where !key.referenceOnly && (key.forceStyle || hasDirectFormatting(key)) {
                if names[key] == nil {
                    names[key] = prefix + String(nameStart + names.count + 1)
                }
            }
            _ = compactScope
        }

        let cellStyles = OdtTableCellStyles.collect(
            groups, breaks: breaks,
            cellStart: cellStart, rowStart: rowStart, tableStart: tableStart)
        let headings = HeadingScan.collect(groups, maxLevel: 6)
        let result = OdtParagraphStyles(
            names: names, breaks: breaks, cellStyles: cellStyles, headings: headings,
            defaultFontSize: defaultFontSize)
        result.suppressPageBreaks = bands
        result.groups = groups
        result.styles = styles ?? []
        result.sourceStyles = sourceStyles ?? []
        return result
    }

    /// Whether the paragraph sets a layout property at all (tri-state, ADR-0012 to ADR-0018).
    private static func hasDirectFormatting(_ key: OdtParagraphKey) -> Bool {
        let style = key.style
        return style.alignment != nil || style.spaceBefore != nil || style.spaceAfter != nil
            || style.leftIndent != nil || style.rightIndent != nil || style.firstLineIndent != nil
            || style.lineSpacing != nil || style.borders != nil || style.background != nil
            || style.keepWithNext != nil || style.keepTogether != nil || style.pageBreakBefore != nil
            || style.widowControl != nil || style.eastAsianLatinSpacing != nil || style.eastAsianDigitSpacing != nil
            || style.tabStops != nil || style.rightToLeft != nil
            || key.compact || key.breakBefore != nil
    }

    private static func enumerate(
        _ blocks: [Block], spacing: ParagraphSpacing, breaks: OdtBreakPlan,
        _ styles: [ParagraphStyle]?, _ sourceStyles: [ParagraphStyle]?
    ) -> [OdtParagraphKey] {
        var keys: [OdtParagraphKey] = []
        for block in blocks {
            switch block {
            case let paragraph as Paragraph:
                let resolved = resolve(paragraph, styles, sourceStyles)
                keys.append(OdtParagraphKey(
                    style: resolved.style, compact: spacing.isCompact(paragraph),
                    breakBefore: breaks.breakBefore(paragraph),
                    referenceOnly: resolved.referenceOnly, forceStyle: resolved.forceStyle))
            case let heading as Heading:
                keys.append(OdtParagraphKey(
                    style: heading.style, compact: false, breakBefore: breaks.breakBefore(heading)))
            case let image as ImageBlock where breaks.breakBefore(image) != nil:
                keys.append(OdtParagraphKey(
                    style: .default, compact: false, breakBefore: breaks.breakBefore(image)))
            case let list as ListBlock:
                let scope = spacing.enterList(list)
                for item in list.items {
                    keys.append(contentsOf: enumerate(item.blocks, spacing: spacing, breaks: breaks, styles, sourceStyles))
                }
                _ = scope
            case let toc as TableOfContents:
                keys.append(contentsOf: enumerate(toc.entries ?? [], spacing: spacing, breaks: breaks, styles, sourceStyles))
            case let shape as DrawingShape:
                let scope = spacing.enterCompact()
                keys.append(contentsOf: enumerate(shape.content ?? [], spacing: spacing, breaks: breaks, styles, sourceStyles))
                _ = scope
            case let diagram as ShapeGroup:
                let scope = spacing.enterCompact()
                keys.append(contentsOf: enumerate(OdtDiagrams.shapes(diagram).flatMap { $0.shape.content ?? [] }, spacing: spacing, breaks: breaks, styles, sourceStyles))
                _ = scope
            case let table as TableBlock:
                for row in table.rows {
                    for cell in row.cells {
                        let scope = spacing.enterCompact()
                        for cellBlock in cell.blocks {
                            switch cellBlock {
                            // As in the writer: the cell alignment applies to direct paragraphs.
                            case let paragraph as Paragraph:
                                let resolved = resolve(paragraph, styles, sourceStyles)
                                let cellStyle = TableLayout.cellParagraphStyle(resolved.style, cell: cell)
                                keys.append(OdtParagraphKey(
                                    style: cellStyle, compact: true, breakBefore: breaks.breakBefore(paragraph),
                                    referenceOnly: resolved.referenceOnly && cellStyle == resolved.style,
                                    forceStyle: resolved.forceStyle || cellStyle != resolved.style))
                            case let heading as Heading:
                                keys.append(OdtParagraphKey(
                                    style: TableLayout.cellParagraphStyle(heading.style, cell: cell),
                                    compact: false, breakBefore: breaks.breakBefore(heading)))
                            default:
                                keys.append(contentsOf: enumerate(
                                    [cellBlock], spacing: spacing, breaks: breaks, styles, sourceStyles))
                            }
                        }
                        _ = scope
                    }
                }
            default:
                break
            }
        }
        return keys
    }
}
