import Foundation
import RegletCore

/// Renders the block elements of a section into the page content streams:
/// paragraphs with breaks and alignment, headings, lists, tables and page
/// breaks.
final class PdfBlockRenderer {
    /// Baseline shift superscript, relative to the font size.
    static let superscriptShiftFactor = 0.33
    /// Baseline shift subscript, relative to the font size.
    static let subscriptShiftFactor = 0.15
    /// Font size for lowercase letters in SmallCaps (relative).
    static let smallCapsSizeFactor = 0.8
    /// Height of the strikethrough line above the baseline, relative to the font size.
    static let strikethroughPositionFactor = 0.3
    /// Distance of the underline below the baseline, relative to the font size.
    static let underlinePositionFactor = 0.1
    /// Stroke width of the underline relative to the font size.
    static let underlineThicknessFactor = 0.05
    /// The smallest gap a tab leaves before the following text, in ems.
    static let minTabGapEm = 0.25
    /// Maximum nesting of tables inside table cells.
    static let maxNestedTableDepth = 4

    static let defaultTableBorder = try! ParagraphBorder(
        style: .single, width: Typography.tableBorderWidth, color: .black)

    let page: PdfPageRenderer
    let images: PdfImageManager
    let outline: PdfOutline
    let headings: [(level: Int, text: String)]
    let tocPages: [Int]?
    var collectedPages: [Int]?
    let fields: PdfFieldContext
    let band: Bool
    var headingIndex = 0
    private var pendingOutlineHeadings: [Int: (title: String, level: Int, page: Int, y: Double)] = [:]
    var repeatingTableHeader = false
    /// The indent of the table being drawn (a header table drawn on a page break keeps its own).
    var tableIndent = 0.0
    let handler: UnsupportedFeatureHandler
    let spacing = ParagraphSpacing()
    var defaults = DocumentDefaults.default
    /// Whether the document paragraph defaults are applied (a document built from the model; the
    /// readers already resolve them into the paragraph styles).
    let applyDefaults: Bool
    var characterStyles: [CharacterStyle] = []
    /// The numbering definitions of the document (level lookup).
    var numbering = NumberingLookup([])
    /// The last number written per numbering definition and level: lists that share a
    /// definition continue each other (OF-B02).
    private var listNumbers: [String: Int] = [:]
    var paragraphStyles: [ParagraphStyle] = []
    var sourceStyles: [ParagraphStyle] = []
    var footnoteNumber = 0
    var endnoteNumber = 0
    var endnotes: [(number: Int, text: String)] = []
    var noteBookmarks: [Int: [String]] = [:]
    struct FloatZone {
        let left: Double, right: Double, top: Double, bottom: Double
        let leftSide: Bool
        let pageNumber: Int
        let contour: ImageContour?
    }
    var floatZones: [FloatZone] = []
    /// SVGs converted once (the resources they register are the document's); nil (reported) when one cannot be. The
    /// image is kept with its drawing, so that its identifier is not reused by another image.
    var vectorDrawings: [ObjectIdentifier: (image: ImageBlock, drawing: SvgDrawing?)] = [:]
    /// One picture an object, so that its drawing is converted once however often the object is laid out.
    var previews: [ObjectIdentifier: ImageBlock] = [:]
    /// The space after of the last rendered paragraph (not part of a band's height).
    var trailingSpace = 0.0
    /// Space after the paragraph just drawn; the next paragraph takes the larger of it and its own space before.
    var lastAfter = 0.0
    var carriedAfter = 0.0
    /// Optional hyphenation patterns (BJ01); without them only soft hyphens in the text break words.
    let hyphenation: HyphenationPatterns?

    init(
        _ page: PdfPageRenderer, _ images: PdfImageManager, _ handler: UnsupportedFeatureHandler,
        _ outline: PdfOutline, _ headings: [(level: Int, text: String)],
        _ tocPages: [Int]? = nil, _ collectedPages: [Int]? = nil, fields: PdfFieldContext? = nil,
        hyphenation: HyphenationPatterns? = nil, band: Bool = false, applyDefaults: Bool = false
    ) {
        self.hyphenation = hyphenation
        self.applyDefaults = applyDefaults
        self.page = page
        self.images = images
        self.handler = handler
        self.outline = outline
        self.headings = headings
        self.tocPages = tocPages
        self.collectedPages = collectedPages
        self.fields = fields ?? PdfFieldContext(DocumentMetadata(), nil, nil)
        self.band = band
        if !band {
            page.noteBookmark = { [weak page, outline, fields = self.fields] names, baseline in
                guard let page else { return }
                for name in names {
                    outline.addBookmark(name, page.currentPageObject, baseline)
                    fields.recordBookmark(name, page.displayPageNumber)
                }
            }
        }
    }

    func render(
        _ blocks: [Block], _ defaults: DocumentDefaults, _ characterStyles: [CharacterStyle],
        _ paragraphStyles: [ParagraphStyle], _ sourceStyles: [ParagraphStyle], isCancelled: () -> Bool
    ) throws {
        self.defaults = defaults
        self.characterStyles = characterStyles
        self.paragraphStyles = paragraphStyles
        self.sourceStyles = sourceStyles
        for (index, block) in blocks.enumerated() {
            if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
            carriedAfter = lastAfter
            lastAfter = 0
            try renderBlock(block, 0, 0, index + 1 < blocks.count ? blocks[index + 1] : nil)
            if !(block is Paragraph || block is Heading) { lastAfter = 0 }
        }
    }

    func writeOutlineEntries() {
        for index in pendingOutlineHeadings.keys.sorted() {
            let heading = pendingOutlineHeadings[index]!
            outline.addHeading(heading.title, heading.level, heading.page, heading.y)
        }
    }

    func recordHeading(_ index: Int, _ level: Int, _ title: String, _ y: Double) {
        pendingOutlineHeadings[index] = (title, level, page.currentPageObject, y)
        if collectedPages != nil {
            while collectedPages!.count <= index { collectedPages!.append(0) }
            collectedPages![index] = page.currentPageNumber
        }
    }

    /// Renders the blocks of a header or footer at the cursor and returns the
    /// height they occupy, without the space after the last paragraph.
    func renderBand(
        _ blocks: [Block], _ defaults: DocumentDefaults,
        _ paragraphStyles: [ParagraphStyle], _ sourceStyles: [ParagraphStyle]
    ) throws -> Double {
        self.defaults = defaults
        self.paragraphStyles = paragraphStyles
        self.sourceStyles = sourceStyles
        floatZones.removeAll()
        let top = page.cursor
        for (index, block) in blocks.enumerated() {
            // The band is clipped there: the blocks below it would be laid out on every page for nothing.
            if top - page.cursor > page.height { break }
            trailingSpace = 0
            carriedAfter = lastAfter
            lastAfter = 0
            try renderBlock(block, 0, 0, index + 1 < blocks.count ? blocks[index + 1] : nil)
            if !(block is Paragraph || block is Heading) { lastAfter = 0 }
        }

        var bottom = page.cursor + trailingSpace
        for zone in floatZones { bottom = min(bottom, zone.bottom) }
        floatZones.removeAll()
        return top - bottom
    }

    /// The atoms of a band paragraph that can show above its clip: as many as fill the lines that fit at the smallest line
    /// height of the text, and two more lines; the text after them would be wrapped on every page for nothing. What is kept
    /// still fills at least that many lines, so the band stays taller than its clip and is reported.
    func bandVisibleAtoms(_ atoms: [TextAtom], _ width: Double, _ lineHeight: ([TextAtom]) -> Double) -> [TextAtom] {
        guard let smallest = atoms.filter({ !$0.text.isEmpty }).min(by: { $0.fontSize < $1.fontSize }) else { return atoms }
        let minLine = lineHeight([smallest])
        guard minLine > 0 else { return atoms }
        let budget = ((max(0, page.cursor - page.bandBottom) / minLine).rounded(.up) + 2) * width
        var used = 0.0
        for (index, atom) in atoms.enumerated() {
            let scalars = atom.text.unicodeScalars
            let count = scalars.count
            let atomWidth = max(0, atom.font.measure(atom.text, atom.fontSize) * atom.horizontalScaling / 100
                + atom.characterSpacing * Double(count))
            if used + atomWidth > budget {
                // A run is one atom: keep the share of its text that fills the budget, and a little more.
                let cut = min(count, Int((Double(count) * (budget - used) / atomWidth).rounded(.up)) + 16)
                var kept = Array(atoms[..<index])
                var piece = atom
                if cut < count {
                    piece.text = String(String.UnicodeScalarView(scalars.prefix(cut)))
                    piece.bidiLevels = atom.bidiLevels.map { Array($0.prefix(cut)) }
                }
                kept.append(piece)
                return kept
            }
            used += atomWidth
        }
        return atoms
    }

    /// The preview of an embedded object as an image of the object's size; nil (reported) without a preview (ADR-0029).
    func previewImage(_ embedded: EmbeddedObject) throws -> ImageBlock? {
        guard let preview = embedded.preview else {
            try handler.report("PDF: an embedded object without a preview is not drawn.")
            return nil
        }
        if let image = previews[ObjectIdentifier(embedded)] { return image }
        let image = try ImageBlock(
            preview.data, mediaType: preview.mediaType, altText: embedded.progId.isEmpty ? nil : embedded.progId,
            width: embedded.width, height: embedded.height)
        previews[ObjectIdentifier(embedded)] = image
        return image
    }

    /// DOCX and ODT carry a floating object in a paragraph of its own, which Word and LibreOffice lay
    /// out as an empty line; the PDF takes the same room, so the text after it lines up with theirs.
    private func renderAnchorParagraph(_ wrap: ImageWrap, _ indent: Double, _ listLevel: Int, _ next: Block?) throws {
        if wrap != .none { try renderBlock(Paragraph(inlines: []), indent, listLevel, next) }
    }

    func renderBlock(_ block: Block, _ indent: Double, _ listLevel: Int, _ next: Block?) throws {
        if band, block is PageBreak || block is ColumnBreak || block is TableOfContents
            || block is TableOfFigures || block is AlphabeticalIndex {
            try handler.report("PDF: \(type(of: block)) in a header or footer is not rendered.")
            return
        }

        switch block {
        case let paragraph as Paragraph:
            let style = styleOf(paragraph)
            try renderParagraph(
                style, paragraph.inlines, nil, indent,
                compact: spacing.isCompact(paragraph),
                keepWithNext: style.keepWithNext == true ? firstLineHeight(next) : 0)
        case let heading as Heading:
            try renderHeading(heading, indent, nil, firstLineHeight(next))
        case let list as ListBlock:
            try renderList(list, listLevel)
        case let table as TableBlock:
            try renderTable(table)
        case is PageBreak:
            try page.newPageByBreak()
        case is ColumnBreak:
            try page.nextColumnByBreak()
        case let image as ImageBlock:
            try renderImage(image)
            if image.takesAnchorLine { try renderAnchorParagraph(image.wrap, indent, listLevel, next) }
        case let canvas as CanvasBlock:
            try (canvas.drawing as? PdfCanvasPage)?.render(page, images) { [outline, page] name, y in
                outline.addBookmark(name, page.currentPageObject, y)
            }
        case let embedded as EmbeddedObject:
            if let previewImage = try previewImage(embedded) { try renderImage(previewImage) }
        case let toc as TableOfContents:
            try renderTableOfContents(toc)
        case let shape as DrawingShape:
            try renderShape(shape)
            try renderAnchorParagraph(shape.wrap, indent, listLevel, next)
        case let field as FormField:
            try renderFormField(field)
        case let chart as Chart:
            try renderChart(chart)
        case let group as ShapeGroup:
            try renderShapeGroup(group)
            try renderAnchorParagraph(group.wrap, indent, listLevel, next)
        case let equation as Equation:
            try renderEquation(equation)
        case let figures as TableOfFigures:
            try renderTableOfFigures(figures)
        case let index as AlphabeticalIndex:
            try renderAlphabeticalIndex(index)
        default:
            break
        }
    }

    /// Renders the collected endnotes at the end of the document.
    func renderEndnotes() throws {
        guard !endnotes.isEmpty else { return }
        try page.newPage()
        try renderParagraph(
            ParagraphStyle.default, [TextRun(text: "Endnotes")], nil, 0)
        for (number, text) in endnotes {
            let parts = text.components(separatedBy: "\n")
            for (index, part) in parts.enumerated() {
                let label = index == 0 ? "\(number). \(part)" : part
                try renderParagraph(
                    ParagraphStyle.default, [TextRun(text: label)], nil, 0, compact: true)
            }
        }
    }

    /// Places a floating image beside the text (Square wrap) and records the
    /// exclusion zone.
    func renderFloatingImage(_ image: ImageBlock, _ handle: PdfImageHandle) throws {
        try renderFloatingImage(image, handle.width, handle.height) { width, height, x, y in
            self.page.drawImage(handle.resourceName, width, height, x, y)
        }
    }

    /// Places a floating image of any kind; `draw` paints it into the given box (width, height, x, y).
    func renderFloatingImage(
        _ image: ImageBlock, _ imageWidth: Double, _ imageHeight: Double,
        _ drawImage: @escaping (Double, Double, Double, Double) -> Void
    ) throws {
        let spacingValue = 6.0
        let scale = min(1, min(page.width / imageWidth, max(1, page.height - spacingValue) / imageHeight))
        let width = imageWidth * scale
        let height = imageHeight * scale
        let placement = FloatPlacement(image)
        let (x, top) = try floatingPosition(placement, width, height)
        let leftSide = x - page.left <= page.left + page.width - x - width
        let y = top - height

        let page = self.page
        let draw = {
            page.beginStructure("Figure", image.altText)
            if let crop = image.crop, !crop.isEmpty {
                let scaledWidth = width / (1 - crop.left - crop.right)
                let scaledHeight = height / (1 - crop.top - crop.bottom)
                page.beginClip(x, y, width, height)
                drawImage(scaledWidth, scaledHeight, x - crop.left * scaledWidth, y - crop.bottom * scaledHeight)
                page.endClip()
            } else {
                drawImage(width, height, x, y)
            }
            page.endStructure()
        }
        if image.wrap == .inFront {
            page.drawDeferred(draw)
        } else {
            draw()
        }
        switch image.wrap {
        case .square, .through:
            floatZones.append(FloatZone(
                left: x, right: x + width, top: top, bottom: y, leftSide: leftSide,
                pageNumber: page.currentPageNumber,
                contour: image.wrap == .through ? ImageContour.read(image) : nil))
        // A page-relative object moves the text only when it covers the cursor.
        case .topAndBottom where !placement.isPageRelative || (page.cursor <= top && page.cursor > y):
            page.advance(max(0, page.cursor - y))
        default:
            break
        }
    }

    /// Where a floating object of the given size lands (ADR-0038): x and the top edge in PDF
    /// coordinates. A page- or margin-relative object does not depend on the paragraph that carries
    /// it, so it reserves no space at the cursor. A block-level object has no character or line of its
    /// own: those place like column and paragraph.
    func floatingPosition(_ placement: FloatPlacement, _ width: Double, _ height: Double) throws -> (x: Double, top: Double) {
        let offsetY = placement.offsetY?.points ?? 0
        if !placement.isPageRelative { try page.ensureSpace(min(height + max(0, offsetY), page.height)) }
        let box = page.pageBox
        let left: Double, right: Double
        switch placement.horizontalRelativeTo {
        case .page: (left, right) = (0, box.width)
        case .margin: (left, right) = (box.marginLeft, box.marginRight)
        case .column, .character: (left, right) = (page.left, page.left + page.width)
        }
        let x: Double
        switch placement.horizontalAlignment {
        case .left: x = left
        case .center: x = (left + right - width) / 2
        case .right: x = right - width
        case nil: x = left + (placement.offsetX?.points ?? 0)
        }
        let upper: Double, lower: Double
        switch placement.verticalRelativeTo {
        case .page: (upper, lower) = (box.height, 0)
        case .margin: (upper, lower) = (box.marginTop, box.marginBottom)
        case .paragraph, .line: (upper, lower) = (page.cursor, page.cursor - height)
        }
        let top: Double
        switch placement.verticalAlignment {
        case .top: top = upper
        case .center: top = (upper + lower + height) / 2
        case .bottom: top = lower + height
        case nil: top = upper - offsetY
        }
        return (x, top)
    }

    /// The width to reserve beside an active floating image on the current line.
    func wrapMargins(at top: Double, height: Double) -> (left: Double, right: Double) {
        var left = 0.0, right = 0.0
        for zone in floatZones {
            guard zone.pageNumber == page.currentPageNumber,
                  zone.right > page.left, zone.left < page.left + page.width,
                  top > zone.bottom, top - height < zone.top else { continue }
            var extentLeft = zone.left, extentRight = zone.right
            if let contour = zone.contour, zone.top > zone.bottom {
                let boxHeight = zone.top - zone.bottom
                let extents = contour.extents(top: (zone.top - top) / boxHeight,
                                              bottom: (zone.top - top + height) / boxHeight)
                if extents.right <= extents.left { continue }
                extentLeft += extents.left * (zone.right - zone.left)
                extentRight = zone.left + extents.right * (zone.right - zone.left)
            }
            if zone.leftSide { left = max(left, extentRight - page.left + 6) }
            else { right = max(right, page.left + page.width - extentLeft + 6) }
        }
        return (left, right)
    }

    func renderTableOfContents(_ toc: TableOfContents) throws {
        if let title = toc.title, !title.isEmpty {
            try renderParagraph(ParagraphStyle.default, [TextRun(text: title)], nil, 0)
        }

        for (index, heading) in headings.enumerated() {
            if heading.level > toc.maxLevel { continue }
            let pageText = (tocPages != nil && index < tocPages!.count)
                ? String(tocPages![index]) : "0"
            let entryIndent = Double(heading.level - 1) * 18.0
            let style = try! ParagraphStyle(
                alignment: .left, spaceBefore: .zero, spaceAfter: .zero,
                leftIndent: try! Length(points: entryIndent), rightIndent: .zero,
                firstLineIndent: .zero, lineSpacing: nil, borders: nil, background: nil,
                keepWithNext: false, keepTogether: false, pageBreakBefore: false,
                tabStops: [try! TabStop(
                    position: try! Length(points: page.width), alignment: .right, leader: .dot)],
                rightToLeft: false)
            try renderParagraph(
                style,
                [try! Hyperlink(target: "#" + tocAnchor(index), inlines: [TextRun(text: heading.text + "\t" + pageText)])],
                nil, 0, compact: true)
        }
    }

    func tocAnchor(_ index: Int) -> String { "_Toc\(index)" }

    /// The anchor of a caption field or an index mark, or nil for another inline.
    func listAnchor(_ inline: Inline) -> String? {
        if let entry = inline as? IndexEntry { return fields.lists?.markAnchor(entry) }
        if let field = inline as? Field { return fields.lists?.captionAnchor(field) }
        return nil
    }

    /// A table of figures: the captions of the label with a dot leader and the page number of the
    /// previous layout pass, each linked to its caption.
    func renderTableOfFigures(_ figures: TableOfFigures) throws {
        if let title = figures.title, !title.isEmpty {
            try renderParagraph(ParagraphStyle.default, [TextRun(text: title)], nil, 0)
        }
        for caption in fields.lists?.captions ?? []
        where caption.label.caseInsensitiveCompare(figures.label) == .orderedSame {
            let anchor = PdfListMarks.captionAnchor(caption.id)
            let pageText = fields.bookmarkPage(anchor).map(String.init) ?? "0"
            let style = try! ParagraphStyle(
                tabStops: [try! TabStop(position: try! Length(points: page.width), alignment: .right, leader: .dot)])
            try renderParagraph(
                style, [try! Hyperlink(target: "#" + anchor, inlines: [TextRun(text: caption.text + "\t" + pageText)])],
                nil, 0, compact: true)
        }
    }

    /// The alphabetical index: a letter heading, then the entries sorted without regard to case and
    /// accents; a sub entry is indented below its main entry; each line lists the pages of the marks
    /// from the previous layout pass.
    func renderAlphabeticalIndex(_ index: AlphabeticalIndex) throws {
        if let title = index.title, !title.isEmpty {
            try renderParagraph(ParagraphStyle.default, [TextRun(text: title)], nil, 0)
        }
        let marks = fields.lists?.marks ?? []
        var distinct = Set<FigureIndexScan.Entry>()
        for mark in marks { distinct.insert(FigureIndexScan.Entry(text: mark.entry.text, subText: mark.entry.subText)) }
        // Same order as FigureIndexScan.entries: sort key, sub key, then ordinal.
        let ordered = distinct.sorted { left, right in
            let keys = [(FigureIndexScan.sortKey(left.text), FigureIndexScan.sortKey(right.text)),
                        (left.subText.map(FigureIndexScan.sortKey) ?? "", right.subText.map(FigureIndexScan.sortKey) ?? ""),
                        (left.text, right.text), (left.subText ?? "", right.subText ?? "")]
            for (a, b) in keys where a != b { return FigureIndexScan.ordinalLess(a, b) }
            return left.subText == nil && right.subText != nil
        }
        var group: String?
        var previousMain: String?
        for entry in ordered {
            let letter = FigureIndexScan.groupOf(entry.text)
            if letter != group {
                group = letter
                try renderParagraph(
                    try! ParagraphStyle(keepWithNext: true), [try! TextRun(text: letter, bold: true)],
                    nil, 0, compact: true)
            }
            // The pages of the marks with exactly this entry, in ascending order.
            let own = marks.filter { $0.entry.text == entry.text && $0.entry.subText == entry.subText }
            let pages = Set(own.map { fields.bookmarkPage(PdfListMarks.markAnchor($0.id)) ?? 0 }).sorted().map(String.init)
            let anchor = PdfListMarks.markAnchor(own[0].id)
            if entry.subText != nil, entry.text != previousMain {
                // A main entry that only has sub entries stands alone as their heading.
                try renderParagraph(ParagraphStyle.default, [TextRun(text: entry.text)], nil, 0, compact: true)
            }
            previousMain = entry.text
            let line = (entry.subText ?? entry.text) + ", " + pages.joined(separator: ", ")
            try renderParagraph(
                try! ParagraphStyle(leftIndent: try! Length(points: entry.subText == nil ? 0 : 18)),
                [try! Hyperlink(target: "#" + anchor, inlines: [TextRun(text: line)])], nil, 0, compact: true)
        }
    }

    func renderImage(_ image: ImageBlock) throws {
        if image.mediaType == .svg {
            try renderVectorImage(image)
            return
        }

        let handle = try images.getImage(image)
        if image.wrap != .none {
            try renderFloatingImage(image, handle)
            return
        }

        let spacingValue = min(6, page.height / 10)
        let scale = min(1, min(page.width / handle.width, (page.height - spacingValue) / handle.height))
        let width = handle.width * scale
        let height = handle.height * scale
        try page.ensureSpace(height + spacingValue)
        let y = page.cursor - height
        page.beginStructure("Figure", image.altText)

        if let crop = image.crop, !crop.isEmpty {
            let scaledWidth = width / (1 - crop.left - crop.right)
            let scaledHeight = height / (1 - crop.top - crop.bottom)
            page.beginClip(page.left, y, width, height)
            page.drawImage(
                handle.resourceName, scaledWidth, scaledHeight,
                page.left - crop.left * scaledWidth, y - crop.bottom * scaledHeight)
            page.endClip()
        } else {
            page.drawImage(handle.resourceName, width, height, page.left, y)
        }

        page.endStructure()
        page.advance(height + spacingValue)
    }

    /// Draws an SVG as vector graphics; unsupported parts are reported.
    func convertSvg(_ image: ImageBlock) throws -> SvgDrawing? {
        let (drawing, warnings) = SvgConverter.tryConvert(image.data, alphaState: page.alphaState, registerGradient: page.registerSvgGradient,
            registerForm: page.registerSvgForm,
            registerMask: page.registerSvgMask,
            renderText: page.renderSvgText,
            registerImage: { [images] data, mediaType in
                guard let block = try? ImageBlock(data, mediaType: mediaType), let handle = try? images.getImage(block) else { return nil }
                return (handle.resourceName, handle.width, handle.height)
            },
            registerPattern: page.registerSvgPattern,
            registerAlphaMask: page.registerSvgAlphaMask)
        for warning in Set(warnings).sorted() { try handler.report(warning) }
        if drawing == nil { try handler.report("PDF: the SVG image could not be converted.") }
        return drawing
    }

    /// An SVG converted once per image (block and inline pictures); nil (reported) when it cannot be.
    func vectorDrawing(_ image: ImageBlock) throws -> SvgDrawing? {
        if let cached = vectorDrawings[ObjectIdentifier(image)] { return cached.drawing }
        let drawing = try convertSvg(image)
        vectorDrawings[ObjectIdentifier(image)] = (image, drawing)
        return drawing
    }

    private func renderVectorImage(_ image: ImageBlock) throws {
        let size = try ImageLayout.resolve(image)
        guard let drawing = try vectorDrawing(image) else { return }
        guard size.width.points > 0, size.height.points > 0 else { return }
        if image.wrap != .none {
            let page = self.page
            try renderFloatingImage(image, size.width.points, size.height.points) { width, height, x, y in
                page.drawVector(drawing, width, height, x, y)
            }
            return
        }
        let spacingValue = min(6, page.height / 10)
        let scale = min(1, min(page.width / size.width.points, (page.height - spacingValue) / size.height.points))
        let width = size.width.points * scale
        let height = size.height.points * scale
        try page.ensureSpace(height + spacingValue)
        let y = page.cursor - height
        page.beginStructure("Figure", image.altText)
        if let crop = image.crop, !crop.isEmpty {
            let scaledWidth = width / (1 - crop.left - crop.right)
            let scaledHeight = height / (1 - crop.top - crop.bottom)
            page.beginClip(page.left, y, width, height)
            page.drawVector(drawing, scaledWidth, scaledHeight, page.left - crop.left * scaledWidth, y - crop.bottom * scaledHeight)
            page.endClip()
        } else {
            page.drawVector(drawing, width, height, page.left, y)
        }
        page.endStructure()
        page.advance(height + spacingValue)
    }

    /// The height that must be free after a heading so that it stays with the
    /// first line of the following block on one page.
    func firstLineHeight(_ next: Block?) -> Double {
        let textLine = defaultLineHeight(defaults.fontSize.points)
        switch next {
        case let paragraph as Paragraph:
            return (styleOf(paragraph).spaceBefore ?? .zero).points + textLine
        case let heading as Heading:
            return (headingStyle(heading).spaceBefore ?? .zero).points + defaultLineHeight(Typography.headingSize(heading.level).points)
        case is ListBlock, is TableBlock:
            return textLine + 2 * Typography.tableCellPaddingVertical.points
        case let image as ImageBlock:
            return imageHeight(image)
        default:
            return 0
        }
    }

    func defaultLineHeight(_ fontSize: Double) -> Double {
        page.fontCatalog.getFont(nil, false, false).metrics.lineHeightEm * fontSize
    }

    func imageHeight(_ image: ImageBlock) -> Double {
        guard let size = try? ImageLayout.resolve(image) else { return 0 }
        let spacingValue = min(6, page.height / 10)
        let scale = min(1, min(page.width / size.width.points, (page.height - spacingValue) / size.height.points))
        return size.height.points * scale + spacingValue
    }

    /// The effective style of a paragraph (ADR-0011): a named style edited after reading is
    /// resolved against its source, direct formatting wins. Without a kept named style the
    /// document paragraph defaults apply: always for a document built from the model, for a read
    /// document only without a style reference (the reader already resolved the style).
    func styleOf(_ paragraph: Paragraph) -> ParagraphStyle {
        let resolved = ParagraphStyleResolver.tryResolve(
            paragraph.style, sourceBase: paragraph.sourceStyleBase,
            styles: paragraphStyles, sourceStyles: sourceStyles)
        if resolved.inheritedBase != nil { return resolved.effective }
        return applyDefaults || paragraph.style.styleName == nil
            ? ParagraphStyleResolver.applyDefaults(paragraph.style, defaults.paragraphStyle)
            : paragraph.style
    }

    /// A heading without any spacing of its own takes the built-in heading spacing; an explicit
    /// value, also 0 pt, stays.
    func headingStyle(_ heading: Heading) -> ParagraphStyle {
        var style = heading.style
        if style.spaceBefore == nil && style.spaceAfter == nil {
            style.spaceBefore = Typography.headingSpaceBefore
            style.spaceAfter = Typography.headingSpaceAfter
        }
        return applyDefaults ? ParagraphStyleResolver.applyDefaults(style, defaults.paragraphStyle) : style
    }

    func renderHeading(
        _ heading: Heading, _ indent: Double, _ marker: ListMarker? = nil, _ keepWithNext: Double = 0
    ) throws {
        let text = Self.inlineText(heading.inlines)
        let index = headingIndex
        var anchor: String?
        if !band, !text.isEmpty {
            headingIndex += 1
            if tocPages != nil || collectedPages != nil { anchor = tocAnchor(index) }
        }

        try renderParagraph(
            headingStyle(heading), heading.inlines,
            Typography.headingSize(heading.level).points, indent, marker,
            keepWithNext: keepWithNext, role: "H\(heading.level.rawValue)",
            outlineHeading: (heading.level.rawValue, text, index), anchor: anchor)
    }

    /// Plain text of inline content (for the outline title).
    func plainText(_ inlines: [Inline]) -> String {
        var builder = ""
        Self.appendInlines(&builder, inlines)
        return builder.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Plain text of block content (for the footnote text).
    func plainText(_ blocks: [Block]) -> String {
        var parts: [String] = []
        for block in blocks {
            switch block {
            case let paragraph as Paragraph:
                parts.append(noteText(paragraph.inlines))
            case let heading as Heading:
                parts.append(noteText(heading.inlines))
            case let list as ListBlock:
                for item in list.items {
                    parts.append("\u{2022} " + plainText(item.blocks))
                }
            case let table as TableBlock:
                for row in table.rows {
                    parts.append(row.cells.map { plainText($0.blocks).replacingOccurrences(of: "\n", with: " ") }
                        .joined(separator: " | "))
                }
            default:
                break
            }
        }
        return parts.joined(separator: "\n")
    }

    private func noteText(_ inlines: [Inline]) -> String {
        var text = ""
        func append(_ content: [Inline]) {
            for inline in content {
                if let run = inline as? TextRun {
                    if RunFormatResolver.resolve(run, paragraphStyle: nil,
                        characterStyle: RunFormatResolver.find(characterStyles, run.characterStyleName)).hidden != true {
                        text += run.text
                    }
                } else if let link = inline as? Hyperlink {
                    append(link.inlines)
                } else if let date = inline as? DateField {
                    text += DatePicture.format(date.value ?? Date(), date.format)
                }
            }
        }
        append(inlines)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func noteBookmarkNames(_ blocks: [Block]) -> [String] {
        var names: [String] = []
        func inlines(_ content: [Inline]) {
            for inline in content {
                if let bookmark = inline as? Bookmark, !names.contains(bookmark.name) {
                    names.append(bookmark.name)
                } else if let link = inline as? Hyperlink {
                    inlines(link.inlines)
                } else if let note = inline as? Footnote {
                    scan(note.blocks)
                }
            }
        }
        func scan(_ content: [Block]) {
            for block in content {
                if let paragraph = block as? Paragraph { inlines(paragraph.inlines) }
                else if let heading = block as? Heading { inlines(heading.inlines) }
                else if let list = block as? ListBlock {
                    for item in list.items { scan(item.blocks) }
                } else if let table = block as? TableBlock {
                    for row in table.rows { for cell in row.cells { scan(cell.blocks) } }
                }
            }
        }
        scan(blocks)
        return names
    }

    static func inlineText(_ inlines: [Inline]) -> String {
        var builder = ""
        appendInlines(&builder, inlines)
        return builder.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func appendInlines(_ builder: inout String, _ inlines: [Inline]) {
        for inline in inlines {
            switch inline {
            case let run as TextRun:
                builder += run.text
            case let hyperlink as Hyperlink:
                appendInlines(&builder, hyperlink.inlines)
            case let date as DateField:
                builder += DatePicture.format(date.value ?? Date(), date.format)
            default:
                break
            }
        }
    }

    // MARK: - Paragraphs

    func renderParagraph(
        _ style: ParagraphStyle, _ inlines: [Inline], _ headingSize: Double?, _ indent: Double,
        _ marker: ListMarker? = nil, compact: Bool = false, keepWithNext: Double = 0,
        role: String = "P", outlineHeading: (level: Int, title: String, index: Int)? = nil, anchor: String? = nil
    ) throws {
        if (style.pageBreakBefore ?? false), !page.isAtPageTop { try page.newPageByBreak() }

        let atoms = try buildAtoms(inlines, headingSize, style)

        // An empty paragraph occupies a blank line as in Word, in the font of its paragraph mark.
        let (defaultFont, emptySize) = markFormat(headingSize, style)
        let fontSize = Self.measured(atoms).map(\.fontSize).max() ?? emptySize

        let leftIndent = (style.leftIndent ?? .zero).points
        let rightIndent = (style.rightIndent ?? .zero).points
        let firstLineIndent = (style.firstLineIndent ?? .zero).points
        let mirrorAxis: Double? = style.rightToLeft == true ? 2 * page.left + page.width : nil
        func mirrored(_ left: Double, _ width: Double) -> Double {
            mirrorAxis.map { $0 - left - width } ?? left
        }
        func scaledHeight(_ line: [TextAtom]) -> Double {
            let height = lineHeightOf(line, defaultFont, fontSize)
            guard let lineSpacing = style.lineSpacing else { return height }
            switch lineSpacing.rule {
            case .multiple: return height * lineSpacing.factor
            case .atLeast: return max(height, lineSpacing.height.points)
            case .exactly: return lineSpacing.height.points
            }
        }
        var lineMargins: [(left: Double, right: Double)]?
        var lines: [[TextAtom]] = []
        var lineHeights: [Double] = []
        var available = 0.0
        var leftEdge = 0.0
        var firstLineOffset = 0.0
        var markerStart = 0.0
        var wrapLeft = 0.0
        var wrapRight = 0.0
        floatZones.removeAll { $0.pageNumber != page.currentPageNumber || page.cursor <= $0.bottom }
        var initialMargins = wrapMargins(at: page.cursor, height: defaults.fontSize.points * Typography.lineHeightFactor)
        if mirrorAxis != nil { initialMargins = (initialMargins.right, initialMargins.left) }
        if initialMargins.left + initialMargins.right > 0,
           initialMargins.left + initialMargins.right + indent + leftIndent + rightIndent >= page.width,
           let bottom = floatZones.filter({ $0.right > page.left && $0.left < page.left + page.width })
                .map(\.bottom).min() {
            page.advance(max(0, page.cursor - bottom + 6))
            floatZones.removeAll()
        }
        // AA01: lays the paragraph out at the position of the cursor. Every line takes the width
        // that the floating images of its own vertical band leave.
        func layout() {
            floatZones.removeAll { $0.pageNumber != page.currentPageNumber || page.cursor <= $0.bottom }
            (wrapLeft, wrapRight) = floatZones.isEmpty ? (0, 0)
                : wrapMargins(at: page.cursor, height: defaults.fontSize.points * Typography.lineHeightFactor)
            if mirrorAxis != nil { (wrapLeft, wrapRight) = (wrapRight, wrapLeft) }
            available = max(1, page.width - indent - leftIndent - rightIndent - wrapLeft - wrapRight)
            leftEdge = page.left + indent + leftIndent + wrapLeft
            // A floating image on the first line's band also moves the list marker aside.
            markerStart = (marker?.x ?? 0) + wrapLeft

            // The first line starts at its own indent and wraps at the width left from there. A
            // list marker wider than the hanging indent pushes it to the next default tab stop, as
            // the list tab does in Word and LibreOffice.
            firstLineOffset = firstLineIndent
            if let marker {
                let markerFont = page.fontCatalog.getFont(nil, marker.bold, false)
                let markerEnd = markerStart + markerFont.measure(marker.text, defaults.fontSize.points)
                let minGap = defaults.fontSize.points * Self.minTabGapEm
                if marker.suffix == .nothing {
                    // The text follows the marker directly (Space: after the width of a space).
                    firstLineOffset = markerEnd - leftEdge
                } else if marker.suffix == .space {
                    firstLineOffset = markerEnd + markerFont.measure(" ", defaults.fontSize.points) - leftEdge
                } else if markerEnd + minGap > leftEdge + firstLineOffset {
                    firstLineOffset = nextTab(nil, page.left, markerEnd, minGap).0 - leftEdge
                }
            }

            let firstLineWidth = max(1, available - firstLineOffset)
            let visible = band ? bandVisibleAtoms(atoms, available, scaledHeight) : atoms
            if floatZones.isEmpty {
                lineMargins = nil
                lines = wrapAtoms(visible, available, style.tabStops, firstLineWidth: firstLineWidth,
                                  tabOffset: indent + leftIndent, firstTabOffset: indent + leftIndent + firstLineOffset)
            } else {
                var plannedTop = page.cursor
                let limit = page.bottom
                let maximumHeight = scaledHeight(atoms)
                var margins: [(left: Double, right: Double)] = []
                lines = wrapAtoms(visible, available, style.tabStops, firstLineWidth: firstLineWidth,
                                  tabOffset: indent + leftIndent, firstTabOffset: indent + leftIndent + firstLineOffset) { completed in
                    while margins.count <= completed.count {
                        if !margins.isEmpty { plannedTop -= scaledHeight(completed[margins.count - 1]) }
                        let physical = plannedTop > limit ? self.wrapMargins(at: plannedTop, height: maximumHeight) : (0, 0)
                        margins.append(mirrorAxis == nil ? physical : (physical.1, physical.0))
                    }
                    let current = margins[completed.count]
                    let lineWidth = self.page.width - indent - leftIndent - rightIndent - current.left - current.right
                    return max(1, lineWidth - (completed.isEmpty ? firstLineOffset : 0))
                }
                lineMargins = margins
            }
            lineHeights = lines.map { scaledHeight($0) }
        }
        layout()

        let carried = carriedAfter
        carriedAfter = 0
        let spaceAfter = ParagraphSpacing.spaceAfter(style, compact: compact)

        // Word (compatibility mode 15) keeps the space before at the top of a page that a section break or a hard page
        // break began, and drops it only at the top of a page the flow began.
        var spaceBefore = (style.spaceBefore ?? .zero).points
        // The gap between two paragraphs is the larger of the space after and the space before, not their sum.
        if !page.isAtTopAfterBreak && !page.isAtTopOfContinuedPage { spaceBefore = max(0, spaceBefore - carried) }
        let together = spaceBefore + lineHeights.reduce(0, +) + spaceAfter + keepWithNext
        let keepBlockTogether = (keepWithNext > 0 || (style.keepTogether == true)) && together <= page.height
        let firstNotes = lines[0].compactMap(\.note)
        let firstNoteHeight = firstNotes.reduce(0) { $0 + page.heightOfFootnote($1.number, $1.text, firstNotes.count) }
        if firstNoteHeight > 0 {
            while page.hasPendingFootnotes { try page.newPage() }
        }
        try page.ensureSpace((keepBlockTogether ? together : spaceBefore + lineHeights[0]) + firstNoteHeight)
        // A paragraph that starts at the top of a page does not move on for widow control: the space before it does not count.
        let startsAtPageTop = page.isAtPageTop
        if !page.isAtTopOfContinuedPage { page.advance(spaceBefore) }
        layout()
        if keepBlockTogether, lineHeights.reduce(0, +) + spaceAfter + keepWithNext > page.cursor - page.bottom {
            try page.newPage()
            layout()
        }


        let boxTop = page.cursor

        if let outlineHeading, !outlineHeading.title.isEmpty, !band {
            recordHeading(outlineHeading.index, outlineHeading.level, outlineHeading.title, boxTop)
        }
        if let anchor {
            outline.addBookmark(anchor, page.currentPageObject, boxTop)
        }
        var firstLine = true
        var structurePage = -1
        var flowPage = page.currentPageNumber
        var borderLeft = leftEdge
        var borderRight = leftEdge + available
        var segmentTop = boxTop
        var segmentHeight = 0.0
        func closeSegment() {
            if structurePage >= 0 {
                page.endStructure()
                structurePage = -1
            }
            if segmentHeight > 0, let borders = style.borders {
                drawParagraphBorders(borders, mirrored(borderLeft, borderRight - borderLeft),
                                     borderRight - borderLeft, segmentTop, segmentHeight)
            }
            segmentHeight = 0
        }
        // Widow and orphan control (ADR-0033, as Word and LibreOffice do by default): a paragraph that has to
        // split leaves at least two lines on each page; a short one moves as a whole.
        func planBreak(_ start: Int) -> Int {
            if band || style.widowControl == false || lines.count < 2
                || lines[start...].contains(where: { $0.contains { $0.note != nil } }) {
                return -1
            }

            let remaining = lines.count - start
            var used = 0.0
            var fit = 0
            for index in start..<lines.count {
                used += lineHeights[index]
                if !page.hasSpace(for: used) { break }
                fit += 1
            }

            if fit >= remaining { return -1 }

            var split = remaining - fit < 2 ? remaining - 2 : fit
            if start == 0 && split < 2 { split = 0 }
            if split <= 0 && (start > 0 || page.isAtPageTop || startsAtPageTop) { return -1 }
            return start + split
        }

        var breakAt = planBreak(0)
        for (lineIndex, line) in lines.enumerated() {
            // A band is clipped there: the lines below it would be drawn on every page for nothing (its height still counts).
            if page.isBelowBand {
                page.advance(lineHeights[lineIndex...].reduce(0, +))
                break
            }
            if lineIndex == breakAt {
                closeSegment()
                try page.nextColumn()
                breakAt = planBreak(lineIndex)
            }

            let lineHeight = lineHeights[lineIndex]
            // Marked content must not span a page or column: the structure element ends before the
            // break and continues afterwards.
            let notes = line.compactMap(\.note)
            let noteHeight = notes.reduce(0) { $0 + page.heightOfFootnote($1.number, $1.text, notes.count) }
            if (noteHeight > 0 && page.hasPendingFootnotes) || !page.hasSpace(for: lineHeight + noteHeight) {
                closeSegment()
            }
            if noteHeight > 0 {
                while page.hasPendingFootnotes { try page.newPage() }
            }
            try page.ensureSpace(lineHeight + noteHeight)
            if segmentHeight == 0 { segmentTop = page.cursor }
            for note in notes {
                page.addFootnote(note.number, note.text, notes.count, noteBookmarks[note.number] ?? [])
            }

            if structurePage < 0 {
                page.beginStructure(role, nil)
                structurePage = page.currentPageNumber
            }

            if flowPage != page.currentPageNumber, lineMargins != nil {
                flowPage = page.currentPageNumber
                for rest in lineMargins!.indices.dropFirst(lineIndex) { lineMargins![rest] = (0, 0) }
                // A line without a planned margin falls back to the paragraph's start margins, which belong to the old page.
                (wrapLeft, wrapRight) = (0, 0)
            }
            // In a line of exact height, Word sets the baseline at a fixed share of it.
            let baseline = page.cursor - (style.lineSpacing.flatMap(Self.exactLineAscent)
                ?? lineAscentOf(line, defaultFont, fontSize) + Self.atLeastExtra(style.lineSpacing, lineHeightOf(line, defaultFont, fontSize)))
            if !line.isEmpty { page.writeLineNumber(baseline, defaults.fontSize.points) }
            if firstLine, let marker {
                // AJ04: the number or the bullet may have its own color and weight.
                let markerFont = page.fontCatalog.getFont(nil, marker.bold, false)
                let markerText = mirrorAxis == nil ? marker.text : Self.visualText(marker.text, rightToLeft: true)
                page.writeLine(
                    markerFont, markerText, defaults.fontSize.points, marker.color ?? defaults.textColor,
                    mirrored(markerStart, markerFont.measure(markerText, defaults.fontSize.points)), baseline)
            }
            firstLine = false
            let margin = lineMargins.flatMap { lineIndex < $0.count ? $0[lineIndex] : nil } ?? (left: wrapLeft, right: wrapRight)
            // Computed from the current column: a paragraph may continue in the next text column (ADR-0033 finding).
            let currentLeft = page.left + indent + leftIndent + margin.left
            let currentWidth = max(1, page.width - indent - leftIndent - rightIndent - margin.left - margin.right)
            let lineStart = currentLeft + (lineIndex == 0 ? firstLineOffset : 0)
            let lineAvailable = max(1, currentWidth - (lineIndex == 0 ? firstLineOffset : 0))
            borderLeft = min(borderLeft, currentLeft)
            borderRight = max(borderRight, currentLeft + currentWidth)
            if let background = style.background {
                let overlap = lineIndex < lines.count - 1 ? 0.25 : 0
                page.fillRectangle(mirrored(currentLeft, currentWidth), page.cursor - lineHeight - overlap,
                                   currentWidth, lineHeight + overlap, background)
            }
            let lineWidth = lineWidth(line)

            if (style.alignment ?? .left) == .justify, lineIndex < lines.count - 1, !line.isEmpty {
                let extra = justification(line, lineStart, lineStart + lineAvailable, style.tabStops, page.left)
                try writeAtoms(line, lineStart, baseline, extra, style.tabStops, mirrorAxis: mirrorAxis,
                               tabOrigin: page.left)
            } else {
                let x = lineStart + Self.alignmentOffset((style.alignment ?? .left), lineAvailable, lineWidth)
                try writeAtoms(line, x, baseline, 0, style.tabStops, mirrorAxis: mirrorAxis,
                               tabOrigin: page.left)
            }

            page.advance(lineHeight)
            segmentHeight += lineHeight
        }

        closeSegment()
        page.advance(spaceAfter)
        trailingSpace = spaceAfter
        lastAfter = spaceAfter
    }

    /// The height of a line by the metrics of its fonts; a line without visible text takes the default font at the
    /// paragraph's size. As in Word, a line with text takes its height from its runs; the paragraph mark sizes only an
    /// empty paragraph.
    func lineHeightOf(_ line: [TextAtom], _ defaultFont: PdfFontHandle, _ fontSize: Double) -> Double {
        let measured = Self.measured(line)
        return measured.isEmpty
            ? defaultFont.metrics.lineHeightEm * fontSize
            : measured.map(Self.atomLineHeight).max()!
    }

    /// The height above the baseline, as `lineHeightOf`.
    func lineAscentOf(_ line: [TextAtom], _ defaultFont: PdfFontHandle, _ fontSize: Double) -> Double {
        let measured = Self.measured(line)
        return measured.isEmpty
            ? defaultFont.metrics.ascentEm * fontSize
            : measured.map(Self.atomAscent).max()!
    }

    /// Word sets the baseline of a line of exact height at four fifths of it, whatever the size of its text: lines of
    /// 21 pt with 6 pt and 10 pt Arial both have their baseline 16.8 pt below the top of the line. Nil for other rules.
    /// The room a minimum line height (`.atLeast`) adds to a line: Word puts it above the text, so the baseline sits at
    /// the foot of the line as without the minimum.
    static func atLeastExtra(_ spacing: LineSpacing?, _ naturalHeight: Double) -> Double {
        guard let spacing, spacing.rule == .atLeast else { return 0 }
        return max(0, spacing.height.points - naturalHeight)
    }

    static func exactLineAscent(_ spacing: LineSpacing) -> Double? {
        spacing.rule == .exactly ? 0.8 * spacing.height.points : nil
    }

    static func alignmentOffset(_ alignment: TextAlignment, _ available: Double, _ lineWidth: Double) -> Double {
        switch alignment {
        case .center: return (available - lineWidth) / 2
        case .right: return available - lineWidth
        default: return 0
        }
    }

    func drawParagraphBorders(
        _ borders: ParagraphBorders, _ x: Double, _ width: Double, _ top: Double, _ height: Double
    ) {
        let bottom = top - height
        drawBorderLine(borders.top, x, top, x + width, top)
        drawBorderLine(borders.bottom, x, bottom, x + width, bottom)
        drawBorderLine(borders.left, x, top, x, bottom)
        drawBorderLine(borders.right, x + width, top, x + width, bottom)
    }

    func drawBorderLine(
        _ border: ParagraphBorder?, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double
    ) {
        guard let border, border.style != .none else { return }
        let style: TextUnderlineStyle
        switch border.style {
        case .dotted: style = .dotted
        case .dashed: style = .dashed
        default: style = .single
        }
        page.drawLine(x1, y1, x2, y2, border.color, border.width.points, style)

        guard border.style == .double else { return }
        let dx = x2 - x1
        let dy = y2 - y1
        let length = (dx * dx + dy * dy).squareRoot()
        if length <= 0 { return }
        let offset = border.width.points * 2.5
        let nx = -dy / length * offset
        let ny = dx / length * offset
        page.drawLine(x1 + nx, y1 + ny, x2 + nx, y2 + ny, border.color, border.width.points, .single)
    }

    // MARK: - Lists

    func renderList(_ list: ListBlock, _ parentLevel: Int) throws {
        let level = max(list.nestingLevel, parentLevel + 1)
        let scope = spacing.enterList(list)
        defer { _ = scope }

        let spec = try numbering.level(list, level)

        // The text starts at the level's indent (ListIndents), the marker at its first-line indent.
        let levelIndex = min(max(level, 1), NumberingDefinition.maxLevels) - 1
        let contentIndent = ListIndents.left(spec, levelIndex)

        // OF-B02: a list continues the numbering of the same definition and level (the model
        // shares one definition per list style); a fresh definition starts at its level start.
        func counter(_ level: Int) -> String { "\(level)\u{0}\(list.numberingName)" }
        var number = spec.kind == .number ? listNumbers[counter(level)] ?? spec.start - 1 : 0
        let definition = try numbering.definition(list)
        for item in list.items {
            // An item that only holds a nested list (as Word writes deeper ODT levels) has no number or marker of its
            // own: its lists are drawn at their own level, as DOCX writes them.
            if !item.blocks.isEmpty, item.blocks.allSatisfy({ $0 is ListBlock }) {
                for nested in item.blocks { try renderBlock(nested, contentIndent, level, nil) }
                continue
            }

            number += 1

            // A new item restarts the deeper levels, as Word and LibreOffice count them; its own number is known to the
            // lists inside it (a label such as "%1.%2" shows it).
            for deeper in stride(from: level + 1, through: NumberingDefinition.maxLevels, by: 1) {
                listNumbers[counter(deeper)] = nil
            }
            if spec.kind == .number { listNumbers[counter(level)] = number }

            // The marker stands where the item's first line starts: the paragraph's own indents over the level's.
            let firstStyle = (item.blocks.first as? Paragraph).map(styleOf) ?? ParagraphStyle.default
            let markerX = page.left + ListIndents.itemLeft(spec, levelIndex, firstStyle) + ListIndents.itemFirstLine(spec, firstStyle)
            let current = number
            var marker: ListMarker? = ListMarker(
                text: spec.kind == .number
                    ? ListNumbers.label(definition, levelIndex) { at in
                        at == levelIndex ? current : self.listNumbers[counter(at + 1)] ?? definition.levels[at].start
                    }
                    : bulletOf(spec, level),
                x: markerX, color: spec.numberColor,
                bold: spec.numberBold || (firstStyle.markBold ?? firstStyle.bold) == true,
                suffix: spec.suffix)

            for (index, block) in item.blocks.enumerated() {
                let next = index + 1 < item.blocks.count ? item.blocks[index + 1] : nil
                switch block {
                case let paragraph as Paragraph:
                    // (the numbered paragraph's first line starts with its marker, which stands at its first-line indent)
                    try renderParagraph(
                        marker == nil ? styleOf(paragraph) : styleOf(paragraph).with(firstLineIndent: nil),
                        paragraph.inlines, nil, contentIndent, marker,
                        compact: spacing.isCompact(paragraph))
                case let heading as Heading:
                    try renderHeading(heading, contentIndent, marker, firstLineHeight(next))
                default:
                    if let existing = marker {
                        try renderParagraph(
                            ParagraphStyle.default, [], nil, contentIndent, existing, compact: true)
                    }
                    try renderBlock(block, contentIndent, level, next)
                }
                marker = nil
            }

            if let existing = marker {
                try renderParagraph(ParagraphStyle.default, [], nil, contentIndent, existing, compact: true)
            }
        }

        // The counter moves on, so a later list with the same definition continues here.
        if spec.kind == .number {
            listNumbers[counter(level)] = number
        }
    }

    /// A bullet level's own character when the font can draw it, else the default bullet of the level.
    func bulletOf(_ spec: NumberingLevel, _ level: Int) -> String {
        if let own = spec.label, page.fontCatalog.getFont(nil, false, false).canEncode(own) { return own }
        return bullet(level)
    }

    /// The bullet of a level (three characters in rotation, as in DOCX and ODT); a font that
    /// cannot encode it falls back to "•".
    func bullet(_ level: Int) -> String {
        let symbol: String
        switch (level - 1) % 3 {
        case 0: symbol = "\u{2022}"
        case 1: symbol = "\u{25E6}"
        default: symbol = "\u{25AA}"
        }
        return page.fontCatalog.getFont(nil, false, false).canEncode(symbol) ? symbol : "\u{2022}"
    }
}


/// A marker of a list item (text and x position).
struct ListMarker {
    let text: String
    let x: Double
    var color: Color? = nil
    var bold = false
    var suffix = ListSuffix.tab
}
