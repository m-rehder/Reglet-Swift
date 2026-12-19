import Foundation
import RegletCore
import RegletXml

/// Writes `content.xml` (`office:document-content` with automatic styles).
enum OdtContentWriter {
    static func write(
        _ package: OdtPackageWriter,
        _ document: PortableDocument,
        _ images: [ObjectIdentifier: OdtImageResource],
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        progress: ((WriteProgress) -> Void)? = nil,
        isCancelled: () -> Bool = { false },
        preservedBlocks: [ObjectIdentifier: XmlElement]? = nil,
        paragraphNameStart: Int = 0,
        textNameStart: Int = 0,
        tableNameStart: Int = 0,
        cellStyleStart: Int = 0,
        rowStyleStart: Int = 0,
        tableStyleStart: Int = 0,
        tableBreakStart: Int = 0,
        preservedStyles: [XmlElement]? = nil,
        embeddedFonts: OdtEmbeddedFonts? = nil
    ) throws {
        let textStyles = OdtAutomaticStyles.collect(document, nameStart: textNameStart)
        let paragraphStyles = OdtParagraphStyles.collect(
            document, nameStart: paragraphNameStart, cellStart: cellStyleStart,
            rowStart: rowStyleStart, tableStart: tableStyleStart, tableBreakStart: tableBreakStart)
        paragraphStyles.characterStyles = document.characterStyles
        let bookmarks = BookmarkScan.collect(document)
        paragraphStyles.bookmarkRanges = bookmarks.rangeNames
        OdtComments.prepare(paragraphStyles, CommentScan.collect(document))
        let revisionPlan = OdtRevisions.makePlan(document)
        paragraphStyles.revisions = revisionPlan
        paragraphStyles.images = images
        paragraphStyles.fields = FieldContext.fromMetadata(document.metadata)
        let columnWidths = try collectColumnWidths(document)
        let charts = OdtCharts.collect(document)
        try OdtCharts.writeParts(package, charts, xmlBehavior)
        let embeddedObjects = OdtEmbeddedObjects.collect(document, firstNumber: charts.count + 1)
        try OdtEmbeddedObjects.writeParts(package, embeddedObjects)
        let equations = OdtMath.collect(document, firstNumber: charts.count + embeddedObjects.count + 1)
        try OdtMath.writeParts(package, equations)

        try package.addXmlPart("content.xml") { writer in
            writer.startElement("office", "document-content", OdtNamespaces.office)
            writer.attribute("office", "version", OdtNamespaces.office, "1.3")
            try OdtFontFaces.write(
                writer, textStyles.keys.flatMap { [$0.fontFamily, $0.eastAsianFontFamily].compactMap { $0 } }, xmlBehavior,
                embedded: embeddedFonts)

            writer.startElement("office", "automatic-styles", OdtNamespaces.office)
            try writeTextStyles(writer, textStyles, xmlBehavior)
            try writeImageStyles(writer, images)
            OdtShapes.writeStyles(writer, document)
            writeParagraphStyles(writer, paragraphStyles)
            try writeListStyles(
                writer, document.sections.flatMap { ListScan.collect($0.blocks) },
                NumberingLookup(document.numbering))
            if TableOfContentsScan.contains(document) || FigureIndexScan.hasListBlock(document) {
                writeTocStyles(writer)
            }

            writeColumnStyles(writer, columnWidths)
            if !columnWidths.isEmpty {
                writeTableCellStyles(writer)
                paragraphStyles.cellStyles.write(writer)
            }
            writePageBreakStyleIfNeeded(writer, document)
            if !equations.isEmpty { OdtMath.writeAlignmentStyles(writer) }
            writeSectionBreakStyles(writer, document)
            try writeTableBreakStyles(writer, document, paragraphStyles.breaks)

            if let preservedStyles, !preservedStyles.isEmpty {
                for style in preservedStyles {
                    writeAsOdf13(style, writer)
                }
            }
            writer.endElement()

            writer.startElement("office", "body", OdtNamespaces.office)
            writer.startElement("office", "text", OdtNamespaces.office)
            let formControls = OdtForms.collect(document)
            try OdtForms.writeForms(writer, formControls, xmlBehavior)
            try OdtRevisions.writeRegions(
                writer, revisionPlan,
                { target, inlines in
                    try writeInlines(target, inlines, textStyles, xmlBehavior, paragraphStyles, usePlan: false)
                },
                xmlBehavior)

            var seenSequences = Set<String>()
            let sequences = bookmarks.fields.compactMap { OdtFields.map($0.instruction)?.sequence }
                .filter { seenSequences.insert($0).inserted }
            if !sequences.isEmpty {
                writer.startElement("text", "sequence-decls", OdtNamespaces.text)
                for sequence in sequences {
                    writer.startElement("text", "sequence-decl", OdtNamespaces.text)
                    writer.attribute("text", "display-outline-level", OdtNamespaces.text, "0")
                    writer.attribute("text", "name", OdtNamespaces.text, sequence)
                    writer.endElement()
                }
                writer.endElement()
            }

            // Document variables are declared as user fields that
            // text:user-field-get shows.
            if let variables = document.metadata.variables, !variables.isEmpty {
                writer.startElement("text", "user-field-decls", OdtNamespaces.text)
                for (name, value) in variables.sorted(by: { OdtFormat.ordinalLess($0.key, $1.key) }) {
                    writer.startElement("text", "user-field-decl", OdtNamespaces.text)
                    writer.attribute("office", "value-type", OdtNamespaces.office, "string")
                    writer.attribute(
                        "office", "string-value", OdtNamespaces.office,
                        try XmlText.clean(value, xmlBehavior))
                    writer.attribute(
                        "text", "name", OdtNamespaces.text,
                        try XmlText.clean(name, xmlBehavior))
                    writer.endElement()
                }
                writer.endElement()
            }

            let state = OdtBlockState(tableIndexStart: tableNameStart, numbering: document.numbering)
            state.charts = Dictionary(uniqueKeysWithValues: charts.map { (ObjectIdentifier($0.chart), $0.name) })
            state.objects = Dictionary(uniqueKeysWithValues: embeddedObjects.map { (ObjectIdentifier($0.object), $0.name) })
            state.equations = Dictionary(uniqueKeysWithValues: equations.map { (ObjectIdentifier($0.equation), $0.name) })
            state.forms = Dictionary(uniqueKeysWithValues: formControls.map { (ObjectIdentifier($0.field), $0.id) })
            for (sectionIndex, section) in document.sections.enumerated() {
                if isCancelled() {
                    throw RegletError.write("The write operation was cancelled.")
                }
                let number = sectionIndex + 1
                writer.startElement("text", "section", OdtNamespaces.text)
                writer.attribute("text", "name", OdtNamespaces.text, "Section\(number)")
                writer.attribute("text", "style-name", OdtNamespaces.text, OdtSectionNames.sectionStyle(number))
                let availableWidth = contentWidth(section)

                if sectionIndex > 0 && section.startType != .continuous && !paragraphStyles.breaks.isSectionMerged(number) {
                    writer.startElement("text", "p", OdtNamespaces.text)
                    writer.attribute("text", "style-name", OdtNamespaces.text, OdtSectionNames.breakStyle(number))
                    writer.endElement()
                }

                for block in section.blocks {
                    // Re-emit an unmodified, style-free source block verbatim
                    // (keeps unmodelled XML); everything else is generated.
                    if let preservedBlocks, let sourceElement = preservedBlocks[ObjectIdentifier(block)] {
                        writeAsOdf13(sourceElement, writer)
                    } else {
                        try writeBlock(
                            writer, block, textStyles, paragraphStyles, images,
                            availableWidth, xmlBehavior, state)
                    }
                }

                progress?(WriteProgress(step: "section", completed: number, total: document.sections.count))
                writer.endElement()
            }

            writer.endElement()
            writer.endElement()
            writer.endElement()
        }
    }

    /// Automatic styles of the headers/footers; they live in styles.xml.
    struct BandStyles {
        let textStyles: [OdtTextStyleKey: String]
        let paragraphStyles: OdtParagraphStyles
        let columnWidths: [Double]
        let lists: [ListBlock]
        let numbering: NumberingLookup
    }

    /// Collects the styles of all headers/footers. Prefixes (MT, MP) separate
    /// them from the styles in content.xml.
    static func collectBandStyles(_ document: PortableDocument) throws -> BandStyles {
        var groups: [[Block]] = []
        for section in document.sections {
            for band in [section.header, section.footer, section.firstHeader, section.firstFooter,
                         section.evenHeader, section.evenFooter].compactMap({ $0 }) {
                groups.append(band.blocks)
            }
        }
        let defaultFontSize = document.defaults.fontSize.points
        let textStyles = OdtAutomaticStyles.collect(
            groups.flatMap { $0 }, prefix: "MT",
            characterStyles: document.characterStyles, defaultFontSize: defaultFontSize)
        let paragraphStyles = OdtParagraphStyles.collect(
            groups, prefix: "MP", bands: true, defaultFontSize: defaultFontSize,
            styles: document.styles, sourceStyles: document.sourceStyles)
        paragraphStyles.characterStyles = document.characterStyles
        let bookmarks = BookmarkScan.collect(document)
        paragraphStyles.bookmarkRanges = bookmarks.rangeNames
        paragraphStyles.fields = FieldContext.fromMetadata(document.metadata)

        var bands: [(blocks: [Block], available: Double)] = []
        for section in document.sections {
            for band in [section.header, section.footer, section.firstHeader, section.firstFooter,
                         section.evenHeader, section.evenFooter] {
                guard let band else { continue }
                bands.append((band.blocks, contentWidth(section)))
            }
        }
        return BandStyles(
            textStyles: textStyles, paragraphStyles: paragraphStyles,
            columnWidths: try collectColumnWidths(bands),
            lists: groups.flatMap { ListScan.collect($0) },
            numbering: NumberingLookup(document.numbering))
    }

    static func writeBandAutomaticStyles(
        _ writer: XmlWriter, _ styles: BandStyles, _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        try writeTextStyles(writer, styles.textStyles, xmlBehavior)
        writeParagraphStyles(writer, styles.paragraphStyles)
        try writeListStyles(writer, styles.lists, styles.numbering)
        writeColumnStyles(writer, styles.columnWidths)
        if !styles.columnWidths.isEmpty {
            writeTableCellStyles(writer)
            styles.paragraphStyles.cellStyles.write(writer)
        }
    }

    private static func needsImageStyle(_ image: ImageBlock) -> Bool {
        image.wrap != .none || !(image.crop?.isEmpty ?? true)
    }

    /// One graphic style per anchored or cropped image (OF-B06): ODF has no top-and-bottom wrap,
    /// so an anchored image without wrap does that; behind and in front use run-through with a layer.
    /// The position attributes of an anchored frame's graphic style (ODF 20.290, 20.291, 20.387, 20.388).
    static func writeFramePosition(_ writer: XmlWriter, _ placement: FloatPlacement) {
        let horizontalPos: String
        switch placement.horizontalAlignment {
        case .left: horizontalPos = "left"
        case .center: horizontalPos = "center"
        case .right: horizontalPos = "right"
        case nil: horizontalPos = "from-left"
        }
        let horizontalRel: String
        switch placement.horizontalRelativeTo {
        case .page: horizontalRel = "page"
        case .margin: horizontalRel = "page-content"
        case .character: horizontalRel = "char"
        case .column: horizontalRel = "paragraph-content"
        }
        let verticalPos: String
        switch placement.verticalAlignment {
        case .top: verticalPos = "top"
        case .center: verticalPos = "middle"
        case .bottom: verticalPos = "bottom"
        case nil: verticalPos = "from-top"
        }
        let verticalRel: String
        switch placement.verticalRelativeTo {
        case .page: verticalRel = "page"
        case .margin: verticalRel = "page-content"
        case .line: verticalRel = "line"
        case .paragraph: verticalRel = "paragraph"
        }
        writer.attribute("style", "horizontal-pos", OdtNamespaces.style, horizontalPos)
        writer.attribute("style", "horizontal-rel", OdtNamespaces.style, horizontalRel)
        writer.attribute("style", "vertical-pos", OdtNamespaces.style, verticalPos)
        writer.attribute("style", "vertical-rel", OdtNamespaces.style, verticalRel)
    }

    static func writeImageStyles(_ writer: XmlWriter, _ images: [ObjectIdentifier: OdtImageResource]) throws {
        for resource in images.values.sorted(by: { $0.index < $1.index }) {
            let image = resource.image
            guard needsImageStyle(image) else { continue }
            writer.startElement("style", "style", OdtNamespaces.style)
            writer.attribute("style", "name", OdtNamespaces.style, resource.styleName)
            writer.attribute("style", "family", OdtNamespaces.style, "graphic")
            writer.startElement("style", "graphic-properties", OdtNamespaces.style)
            if image.wrap != .none {
                let wrap: String
                switch image.wrap {
                case .square: wrap = "parallel"
                case .through, .behind, .inFront: wrap = "run-through"
                default: wrap = "none"
                }
                writer.attribute("style", "wrap", OdtNamespaces.style, wrap)
                if wrap == "run-through" {
                    writer.attribute("style", "run-through", OdtNamespaces.style, image.wrap == .inFront ? "foreground" : "background")
                }
                writeFramePosition(writer, FloatPlacement(image))
            }
            if let crop = image.crop, !crop.isEmpty {
                let (width, height) = try ImageLayout.resolve(image)
                writer.attribute(
                    "fo", "clip", OdtNamespaces.fo,
                    "rect(\(OdtFormat.points(crop.top * height.points)), \(OdtFormat.points(crop.right * width.points)), "
                        + "\(OdtFormat.points(crop.bottom * height.points)), \(OdtFormat.points(crop.left * width.points)))")
            }
            writer.endElement()
            writer.endElement()
        }
    }

    /// Writes `style:header` or `style:footer` with the same block rules as the body.
    static func writeBand(
        _ writer: XmlWriter,
        _ localName: String,
        _ band: HeaderFooter,
        _ section: Section,
        _ styles: BandStyles,
        _ images: [ObjectIdentifier: OdtImageResource],
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ state: OdtBlockState
    ) throws {
        writer.startElement("style", localName, OdtNamespaces.style)
        styles.paragraphStyles.images = images
        let scope = styles.paragraphStyles.spacing.enterCompact()
        for block in band.blocks {
            try writeBlock(
                writer, block, styles.textStyles, styles.paragraphStyles, images,
                contentWidth(section), xmlBehavior, state)
        }
        _ = scope
        writer.endElement()
    }

    /// Tables in the body; tables in headers/footers are numbered after them.
    static func countBodyTables(_ document: PortableDocument) -> Int {
        enumerateTables(document).count
    }

    private static func writeTextStyles(
        _ writer: XmlWriter, _ textStyles: [OdtTextStyleKey: String],
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        for (key, name) in textStyles.sorted(by: { styleIndex($0.value) < styleIndex($1.value) }) {
            writer.startElement("style", "style", OdtNamespaces.style)
            writer.attribute("style", "name", OdtNamespaces.style, name)
            writer.attribute("style", "family", OdtNamespaces.style, "text")
            if let styleName = key.styleName, !styleName.isEmpty {
                // The named character style provides the base; the properties below are the
                // direct formatting of the run.
                writer.attribute("style", "parent-style-name", OdtNamespaces.style, OdtStyleNames.of(styleName))
            }
            writer.startElement("style", "text-properties", OdtNamespaces.style)

            if let bold = key.bold { writer.attribute("fo", "font-weight", OdtNamespaces.fo, bold ? "bold" : "normal") }
            if let hidden = key.hidden { writer.attribute("text", "display", OdtNamespaces.text, hidden ? "none" : "true") }
            if let border = key.border { writer.attribute("fo", "border", OdtNamespaces.fo, border) }
            if let italic = key.italic { writer.attribute("fo", "font-style", OdtNamespaces.fo, italic ? "italic" : "normal") }
            if let allCaps = key.allCaps {
                writer.attribute("fo", "text-transform", OdtNamespaces.fo, allCaps ? "uppercase" : "none")
            }
            if let smallCaps = key.smallCaps {
                writer.attribute("fo", "font-variant", OdtNamespaces.fo, smallCaps ? "small-caps" : "normal")
            }

            OdtStylesWriter.writeEffects(writer, key.effects)
            if let strikethrough = key.strikethrough {
                // The line style stays solid; single or double is the line-through type.
                writer.attribute(
                    "style", "text-line-through-style", OdtNamespaces.style,
                    strikethrough == TextStrikethrough.none ? "none" : "solid")
                if strikethrough != TextStrikethrough.none {
                    writer.attribute(
                        "style", "text-line-through-type", OdtNamespaces.style,
                        strikethrough == .double ? "double" : "single")
                    if let color = key.colorHex {
                        writer.attribute("style", "text-line-through-color", OdtNamespaces.style, color)
                    }
                }
            }

            if let underlineStyle = key.underlineStyle {
                writer.attribute(
                    "style", "text-underline-style", OdtNamespaces.style,
                    underlineStyle == TextUnderlineStyle.none ? "none" : underlineValue(underlineStyle))
                if underlineStyle != TextUnderlineStyle.none {
                    if underlineStyle == .double {
                        writer.attribute("style", "text-underline-type", OdtNamespaces.style, "double")
                    }
                    writer.attribute("style", "text-underline-width", OdtNamespaces.style, "auto")
                    writer.attribute(
                        "style", "text-underline-color", OdtNamespaces.style,
                        key.underlineColorHex ?? "font-color")
                }
            }

            if let background = key.backgroundHex {
                writer.attribute("fo", "background-color", OdtNamespaces.fo, background)
            }

            if let characterSpacing = key.characterSpacingPoints {
                // An explicit 0 pt switches off a spacing inherited from the paragraph style.
                writer.attribute(
                    "fo", "letter-spacing", OdtNamespaces.fo, OdtFormat.number(characterSpacing) + "pt")
            }

            if let scaling = key.horizontalScaling {
                // An explicit 100 % switches off a scaling inherited from the paragraph style.
                writer.attribute("style", "text-scale", OdtNamespaces.style, OdtFormat.number(scaling) + "%")
            }

            if let kerning = key.kerning {
                writer.attribute("style", "letter-kerning", OdtNamespaces.style, kerning ? "true" : "false")
            }

            if let position = key.positionPercent {
                // An explicit 0 % switches off a shift inherited from the paragraph style.
                writer.attribute("style", "text-position", OdtNamespaces.style, OdtFormat.number(position) + "%")
            } else if key.baseline == .superscript {
                writer.attribute("style", "text-position", OdtNamespaces.style, "super 58%")
            } else if key.baseline == .subscript {
                writer.attribute("style", "text-position", OdtNamespaces.style, "sub 58%")
            } else if key.baseline == .normal {
                writer.attribute("style", "text-position", OdtNamespaces.style, "0% 0%")
            }

            if let fontFamily = key.fontFamily {
                writer.attribute(
                    "style", "font-name", OdtNamespaces.style,
                    try OdtFontFaces.name(fontFamily, xmlBehavior))
            }

            if let eastAsian = key.eastAsianFontFamily {
                writer.attribute(
                    "style", "font-name-asian", OdtNamespaces.style,
                    try OdtFontFaces.name(eastAsian, xmlBehavior))
            }

            if let size = key.fontSizePoints {
                writer.attribute("fo", "font-size", OdtNamespaces.fo, OdtFormat.number(size) + "pt")
            }

            if let color = key.colorHex {
                writer.attribute("fo", "color", OdtNamespaces.fo, color)
            }

            writer.endElement()
            writer.endElement()
        }
    }

    /// The ODF line style of an underline; a double line is a solid line of type double.
    static func underlineValue(_ style: TextUnderlineStyle) -> String {
        switch style {
        case .dotted: return "dotted"
        case .dashed: return "dash"
        case .wave: return "wave"
        default: return "solid"
        }
    }

    /// Counter at the end of a style name (T3, MP12, …) for a stable order.
    private static func styleIndex(_ styleName: String) -> Int {
        var start = styleName.count
        let chars = Array(styleName)
        while start > 0 && chars[start - 1].isNumber { start -= 1 }
        if start < styleName.count {
            return Int(String(chars[start...])) ?? 0
        }
        return 0
    }

    private static func writeParagraphStyles(_ writer: XmlWriter, _ paragraphStyles: OdtParagraphStyles) {
        for (key, name) in paragraphStyles.entries.sorted(by: { styleIndex($0.name) < styleIndex($1.name) }) {
            let style = key.style
            let parent = style.styleName.flatMap { name in paragraphStyles.styles.first { $0.styleName == name } }
            writer.startElement("style", "style", OdtNamespaces.style)
            writer.attribute("style", "name", OdtNamespaces.style, name)
            writer.attribute("style", "family", OdtNamespaces.style, "paragraph")
            if let styleName = style.styleName, !styleName.isEmpty {
                writer.attribute("style", "parent-style-name", OdtNamespaces.style, OdtStyleNames.of(styleName))
            }
            if let masterPage = key.breakBefore?.masterPage {
                writer.attribute("style", "master-page-name", OdtNamespaces.style, masterPage)
            }

            writer.startElement("style", "paragraph-properties", OdtNamespaces.style)
            if let pageBreak = key.breakBefore, !pageBreak.pageNumberOnly {
                writer.attribute("fo", "break-before", OdtNamespaces.fo, "page")
            }
            if let pageNumberStart = key.breakBefore?.pageNumberStart {
                writer.attribute("style", "page-number", OdtNamespaces.style, String(pageNumberStart))
            }

            // As in Word (compatibility mode 15), the space before stays after a page break and a section break.
            writeNullableLengthIfDifferent(writer, "margin-top", style.spaceBefore, parent?.spaceBefore)

            writeSpaceAfter(writer, style, compact: key.compact, parent: parent)
            writeParagraphFormat(writer, style, breakWritten: key.breakBefore != nil, parent: parent)
            writer.endElement()

            // ADR-0010: the run formatting of the paragraph style, so the spans only state deviations.
            let format = RunFormat.of(style)
            if !format.isEmpty {
                writer.startElement("style", "text-properties", OdtNamespaces.style)
                OdtStylesWriter.writeTextProperties(writer, format, defaultFontSize: paragraphStyles.defaultFontSize)
                writer.endElement()
            }

            writer.endElement()
        }
    }

    /// Writes the content of `style:paragraph-properties` that the automatic styles of the body
    /// and the named styles share: all attributes, then the tab stops. A child of a named style
    /// states a value that differs from the parent, including the built-in default (ADR-0011).
    /// Widow and orphan control as ODF states it: two lines, or none.
    static func writeWidowControl(_ writer: XmlWriter, _ on: Bool) {
        writer.attribute("fo", "widows", OdtNamespaces.fo, on ? "2" : "0")
        writer.attribute("fo", "orphans", OdtNamespaces.fo, on ? "2" : "0")
    }

    static func writeParagraphFormat(
        _ writer: XmlWriter, _ style: ParagraphStyle, breakWritten: Bool = false, parent: ParagraphStyle? = nil
    ) {
        func differs<T: Equatable>(_ value: T?, _ inherited: T?) -> Bool {
            value != nil && (parent == nil || value != inherited)
        }

        if let alignment = style.alignment, differs(style.alignment, parent?.alignment) {
            let text: String
            switch alignment {
            case .center: text = "center"
            case .right: text = "end"
            case .justify: text = "justify"
            default: text = "start"
            }
            writer.attribute("fo", "text-align", OdtNamespaces.fo, text)
        }

        writeNullableLengthIfDifferent(writer, "margin-left", style.leftIndent, parent?.leftIndent)
        writeNullableLengthIfDifferent(writer, "margin-right", style.rightIndent, parent?.rightIndent)
        writeNullableLengthIfDifferent(writer, "text-indent", style.firstLineIndent, parent?.firstLineIndent)

        if let keepWithNext = style.keepWithNext, differs(style.keepWithNext, parent?.keepWithNext) {
            writer.attribute("fo", "keep-with-next", OdtNamespaces.fo, keepWithNext ? "always" : "auto")
        }
        if let keepTogether = style.keepTogether, differs(style.keepTogether, parent?.keepTogether) {
            writer.attribute("fo", "keep-together", OdtNamespaces.fo, keepTogether ? "always" : "auto")
        }
        if let widowControl = style.widowControl, parent == nil || (parent?.widowControl ?? true) != widowControl {
            writeWidowControl(writer, widowControl)
        }
        // ODF has one switch for both: off when both are off, on when both are set on.
        let autoSpace: String? = style.eastAsianLatinSpacing == false && style.eastAsianDigitSpacing == false ? "none"
            : style.eastAsianLatinSpacing == true && style.eastAsianDigitSpacing == true ? "ideograph-alpha" : nil
        let parentAutoSpace = parent?.eastAsianLatinSpacing == false && parent?.eastAsianDigitSpacing == false ? "none" : "ideograph-alpha"
        if let autoSpace, parent == nil || autoSpace != parentAutoSpace {
            writer.attribute("style", "text-autospace", OdtNamespaces.style, autoSpace)
        }
        if let pageBreakBefore = style.pageBreakBefore, !breakWritten,
           differs(style.pageBreakBefore, parent?.pageBreakBefore) {
            writer.attribute("fo", "break-before", OdtNamespaces.fo, pageBreakBefore ? "page" : "auto")
        }
        if let background = style.background, differs(style.background, parent?.background) {
            writer.attribute("fo", "background-color", OdtNamespaces.fo, background.description)
        }
        if let borders = style.borders, differs(style.borders, parent?.borders) {
            writeParagraphBorders(writer, borders)
        }
        if let lineSpacing = style.lineSpacing, differs(style.lineSpacing, parent?.lineSpacing) {
            switch lineSpacing.rule {
            case .multiple:
                writer.attribute(
                    "fo", "line-height", OdtNamespaces.fo,
                    OdtFormat.number(max(0.01, lineSpacing.factor * 100)) + "%")
            case .atLeast:
                writer.attribute(
                    "style", "line-height-at-least", OdtNamespaces.style, positivePoints(lineSpacing.height))
            default:
                writer.attribute("fo", "line-height", OdtNamespaces.fo, positivePoints(lineSpacing.height))
            }
        }
        if let rightToLeft = style.rightToLeft, differs(style.rightToLeft, parent?.rightToLeft) {
            writer.attribute("style", "writing-mode", OdtNamespaces.style, rightToLeft ? "rl-tb" : "lr-tb")
        }
        if let tabStops = style.tabStops, differs(style.tabStops, parent?.tabStops) {
            writer.startElement("style", "tab-stops", OdtNamespaces.style)
            for tab in tabStops {
                writer.startElement("style", "tab-stop", OdtNamespaces.style)
                // ODF counts from the paragraph indent, the model from the margin.
                // shortcut: a stop left of the indent moves to the indent, because the reader's TabStop cannot be negative.
                let position = max(0, tab.position.points - (style.leftIndent?.points ?? 0))
                writer.attribute("style", "position", OdtNamespaces.style, OdtFormat.points(position))
                writer.attribute("style", "type", OdtNamespaces.style, tabTypeValue(tab.alignment))
                if tab.alignment == .decimal {
                    writer.attribute("style", "char", OdtNamespaces.style, ".")
                }
                if let leader = leaderText(tab.leader) {
                    writer.attribute("style", "leader-text", OdtNamespaces.style, leader)
                }
                writer.endElement()
            }
            writer.endElement()
        }
    }

    private static func writeParagraphBorders(_ writer: XmlWriter, _ borders: ParagraphBorders) {
        // An empty set is an explicit "no borders": every side is cleared, including sides the
        // inherited style may have (ADR-0016).
        let clearAll = ![borders.top, borders.right, borders.bottom, borders.left]
            .contains { $0 != nil && $0!.style != .none }
        writeParagraphBorder(writer, "border-top", borders.top, clearAll)
        writeParagraphBorder(writer, "border-right", borders.right, clearAll)
        writeParagraphBorder(writer, "border-bottom", borders.bottom, clearAll)
        writeParagraphBorder(writer, "border-left", borders.left, clearAll)
    }

    private static func writeParagraphBorder(
        _ writer: XmlWriter, _ name: String, _ border: ParagraphBorder?, _ clearAll: Bool
    ) {
        guard let border, border.style != .none else {
            if clearAll { writer.attribute("fo", name, OdtNamespaces.fo, "none") }
            return
        }
        writer.attribute(
            "fo", name, OdtNamespaces.fo,
            OdtFormat.points(border.width) + " "
                + OdtAutomaticStyles.borderStyleValue(border.style) + " " + border.color.description)
    }

    private static func tabTypeValue(_ alignment: TabStopAlignment) -> String {
        switch alignment {
        case .center: return "center"
        case .right: return "right"
        case .decimal: return "char"
        default: return "left"
        }
    }

    private static func leaderText(_ leader: TabStopLeader) -> String? {
        switch leader {
        case .dot: return "."
        case .hyphen: return "-"
        case .underscore: return "_"
        default: return nil
        }
    }

    /// A length that must stay above zero after rounding to two decimals.
    private static func positivePoints(_ length: Length) -> String {
        OdtFormat.points(max(0.01, length.points))
    }

    private static func writeLengthIfNonZero(_ writer: XmlWriter, _ name: String, _ length: Length) {
        if length != .zero {
            writer.attribute("fo", name, OdtNamespaces.fo, OdtFormat.points(length))
        }
    }

    /// Writes a set length unless the parent provides the same value.
    static func writeNullableLengthIfDifferent(
        _ writer: XmlWriter, _ name: String, _ length: Length?, _ parent: Length?
    ) {
        guard let length, parent != length else { return }
        writer.attribute("fo", name, OdtNamespaces.fo, OdtFormat.points(length))
    }

    /// Writes the spacing after a paragraph. An unset spacing inherits; compact paragraphs state
    /// an explicit 0 so they do not fall back to the document default on a read.
    static func writeSpaceAfter(
        _ writer: XmlWriter, _ style: ParagraphStyle, compact: Bool, parent: ParagraphStyle? = nil
    ) {
        if let parent, !compact, style.spaceAfter == parent.spaceAfter { return }
        if let spaceAfter = style.spaceAfter {
            if spaceAfter == .zero {
                writer.attribute("fo", "margin-bottom", OdtNamespaces.fo, "0pt")
            } else {
                writeLengthIfNonZero(writer, "margin-bottom", spaceAfter)
            }
        } else if compact {
            writer.attribute("fo", "margin-bottom", OdtNamespaces.fo, "0pt")
        }
    }

    private static func writeBlock(
        _ writer: XmlWriter,
        _ block: Block,
        _ textStyles: [OdtTextStyleKey: String],
        _ paragraphStyles: OdtParagraphStyles,
        _ images: [ObjectIdentifier: OdtImageResource],
        _ availableWidth: Double,
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ state: OdtBlockState
    ) throws {
        switch block {
        case let paragraph as Paragraph:
            let resolved = OdtParagraphStyles.resolve(
                paragraph, paragraphStyles.styles, paragraphStyles.sourceStyles)
            try writeParagraph(
                writer, resolved.style, paragraph.inlines, textStyles, paragraphStyles, xmlBehavior,
                compact: paragraphStyles.spacing.isCompact(paragraph),
                pageBreak: paragraphStyles.breaks.breakBefore(paragraph),
                referenceOnly: resolved.referenceOnly, forceStyle: resolved.forceStyle)
        case let heading as Heading:
            try writeHeading(writer, heading, heading.style, textStyles, paragraphStyles, xmlBehavior)
        case let list as ListBlock:
            try writeListBlock(writer, list, textStyles, paragraphStyles, images, availableWidth, xmlBehavior, state)
        case let table as TableBlock:
            try writeTableBlock(writer, table, textStyles, paragraphStyles, images, availableWidth, xmlBehavior, state)
        case let toc as TableOfContents:
            try writeTableOfContents(writer, toc, paragraphStyles, xmlBehavior) { entry in
                try writeBlock(writer, entry, textStyles, paragraphStyles, images, availableWidth, xmlBehavior, state)
            }
        case let figures as TableOfFigures:
            try writeTableOfFigures(writer, figures, paragraphStyles, xmlBehavior)
        case let index as AlphabeticalIndex:
            try writeAlphabeticalIndex(writer, index, paragraphStyles, xmlBehavior)
        case let image as ImageBlock:
            try writeImageBlock(writer, image, images, paragraphStyles, xmlBehavior)
        case let shape as DrawingShape:
            try writeDrawingShape(writer, shape, textStyles, paragraphStyles, images, xmlBehavior, state)
        case let diagram as ShapeGroup:
            try writeDiagram(writer, diagram, textStyles, paragraphStyles, images, xmlBehavior, state)
        case let equation as Equation where state.equations[ObjectIdentifier(equation)] != nil:
            try OdtMath.writePlacement(writer, equation, state.equations[ObjectIdentifier(equation)]!)
        case let embedded as EmbeddedObject where state.objects[ObjectIdentifier(embedded)] != nil:
            OdtEmbeddedObjects.writePlacement(writer, embedded, state.objects[ObjectIdentifier(embedded)]!)
        case let chart as Chart where state.charts[ObjectIdentifier(chart)] != nil:
            try OdtCharts.writePlacement(writer, chart, state.charts[ObjectIdentifier(chart)]!, xmlBehavior)
        case let field as FormField where state.forms[ObjectIdentifier(field)] != nil:
            OdtForms.writePlacement(writer, field, state.forms[ObjectIdentifier(field)]!, paragraphStyle: nil)
        case is PageBreak where paragraphStyles.suppressPageBreaks:
            break
        case is ColumnBreak where paragraphStyles.suppressPageBreaks:
            break
        case is ColumnBreak:
            writeColumnBreak(writer)
        case let pageBreak as PageBreak where paragraphStyles.breaks.isAbsorbed(pageBreak):
            // The following block carries the break itself.
            break
        case is PageBreak:
            writePageBreak(writer)
        default:
            break
        }
    }

    private static func writePageBreak(_ writer: XmlWriter) {
        writer.startElement("text", "p", OdtNamespaces.text)
        writer.attribute("text", "style-name", OdtNamespaces.text, "PageBreak")
        writer.endElement()
    }

    private static func writeColumnBreak(_ writer: XmlWriter) {
        writer.startElement("text", "p", OdtNamespaces.text)
        writer.attribute("text", "style-name", OdtNamespaces.text, "ColumnBreak")
        writer.endElement()
    }

    private static func writeSectionBreakStyles(_ writer: XmlWriter, _ document: PortableDocument) {
        for index in stride(from: 2, through: document.sections.count, by: 1) {
            writer.startElement("style", "style", OdtNamespaces.style)
            writer.attribute("style", "name", OdtNamespaces.style, OdtSectionNames.breakStyle(index))
            writer.attribute("style", "family", OdtNamespaces.style, "paragraph")
            writer.attribute("style", "master-page-name", OdtNamespaces.style, OdtSectionNames.masterPage(index))
            writer.startElement("style", "paragraph-properties", OdtNamespaces.style)
            writer.attribute("fo", "break-before", OdtNamespaces.fo, "page")
            if let pageNumberStart = document.sections[index - 1].pageNumberStart {
                writer.attribute("style", "page-number", OdtNamespaces.style, String(pageNumberStart))
            }
            writer.endElement()
            writer.endElement()
        }
    }

    /// Table styles for tables that carry a page or section break.
    private static func writeTableBreakStyles(
        _ writer: XmlWriter, _ document: PortableDocument, _ breaks: OdtBreakPlan
    ) throws {
        for section in document.sections {
            let available = contentWidth(section)
            for table in enumerateTables(section.blocks) {
                guard let name = breaks.tableStyleName(table),
                      let tableBreak = breaks.breakBefore(table) else { continue }

                let columns = TableLayout.logicalColumns(table)
                let width = try TableLayout.resolveColumnWidthsWithPercent(
                    table, columnCount: columns, availablePoints: available).reduce(0, +)

                writer.startElement("style", "style", OdtNamespaces.style)
                writer.attribute("style", "name", OdtNamespaces.style, name)
                writer.attribute("style", "family", OdtNamespaces.style, "table")
                if let masterPage = tableBreak.masterPage {
                    writer.attribute("style", "master-page-name", OdtNamespaces.style, masterPage)
                }
                // Width and alignment as for a table without a style (sum of columns, left).
                writer.startElement("style", "table-properties", OdtNamespaces.style)
                writer.attribute("style", "width", OdtNamespaces.style, OdtFormat.centimeters(width))
                writer.attribute("table", "align", OdtNamespaces.table, "left")
                if !tableBreak.pageNumberOnly {
                    writer.attribute("fo", "break-before", OdtNamespaces.fo, "page")
                }
                if let pageNumberStart = tableBreak.pageNumberStart {
                    writer.attribute("style", "page-number", OdtNamespaces.style, String(pageNumberStart))
                }
                writer.endElement()
                writer.endElement()
            }
        }
    }

    private static func writePageBreakStyleIfNeeded(_ writer: XmlWriter, _ document: PortableDocument) {
        if containsPageBreak(document) { writeBreakStyle(writer, "PageBreak", "page") }
        if document.sections.contains(where: { containsBreak($0.blocks) { $0 is ColumnBreak } }) {
            writeBreakStyle(writer, "ColumnBreak", "column")
        }
    }

    private static func writeBreakStyle(_ writer: XmlWriter, _ name: String, _ value: String) {
        writer.startElement("style", "style", OdtNamespaces.style)
        writer.attribute("style", "name", OdtNamespaces.style, name)
        writer.attribute("style", "family", OdtNamespaces.style, "paragraph")
        writer.startElement("style", "paragraph-properties", OdtNamespaces.style)
        writer.attribute("fo", "break-before", OdtNamespaces.fo, value)
        writer.endElement()
        writer.endElement()
    }

    private static func containsPageBreak(_ document: PortableDocument) -> Bool {
        document.sections.contains { containsPageBreak($0.blocks) }
    }

    static func containsPageBreak(_ blocks: [Block]) -> Bool { containsBreak(blocks) { $0 is PageBreak } }

    private static func containsBreak(_ blocks: [Block], _ isBreak: (Block) -> Bool) -> Bool {
        blocks.contains { block in
            switch block {
            case let list as ListBlock: return list.items.contains { containsBreak($0.blocks, isBreak) }
            case let table as TableBlock: return table.rows.contains { $0.cells.contains { containsBreak($0.blocks, isBreak) } }
            default: return isBreak(block)
            }
        }
    }

    /// A shape or text box (ADR-0022) in a paragraph of its own: the basic draw elements for lines,
    /// rectangles, ellipses and freeforms, a frame with a text box for text.
    private static func writeDrawingShape(
        _ writer: XmlWriter,
        _ shape: DrawingShape,
        _ textStyles: [OdtTextStyleKey: String],
        _ paragraphStyles: OdtParagraphStyles,
        _ images: [ObjectIdentifier: OdtImageResource],
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ state: OdtBlockState
    ) throws {
        writer.startElement("text", "p", OdtNamespaces.text)
        if let shapeBreak = paragraphStyles.breaks.breakBefore(shape),
           let breakStyle = paragraphStyles.name(for: .default, compact: false, pageBreak: shapeBreak) {
            writer.attribute("text", "style-name", OdtNamespaces.text, breakStyle)
        }

        try writeShapeElement(writer, shape, textStyles, paragraphStyles, images, xmlBehavior, state, nil)
        writer.endElement()
    }

    /// A diagram (ADR-0030) or a positioned area (ADR-0048): a group, anchored as a character, of its shapes.
    private static func writeDiagram(
        _ writer: XmlWriter,
        _ diagram: ShapeGroup,
        _ textStyles: [OdtTextStyleKey: String],
        _ paragraphStyles: OdtParagraphStyles,
        _ images: [ObjectIdentifier: OdtImageResource],
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ state: OdtBlockState
    ) throws {
        writer.startElement("text", "p", OdtNamespaces.text)
        writer.startElement("draw", "g", OdtNamespaces.draw)
        let floating = diagram.wrap != .none
        if floating { writer.attribute("draw", "style-name", OdtNamespaces.draw, OdtShapes.groupStyleName(diagram)) }
        writer.attribute("text", "anchor-type", OdtNamespaces.text, floating ? "paragraph" : "as-char")
        if let altText = diagram.altText, !altText.isEmpty {
            let cleaned = try XmlText.clean(altText, xmlBehavior)
            writer.element("svg", "title", OdtNamespaces.svg, cleaned)
            writer.element("svg", "desc", OdtNamespaces.svg, cleaned)
        }
        // A draw:g has no position of its own: its members carry the offset of a floating group.
        let offsetX = diagram.placement.offsetX?.points ?? 0, offsetY = diagram.placement.offsetY?.points ?? 0
        for member in OdtDiagrams.shapes(diagram) {
            let placed = floating
                ? PlacedShape(shape: member.shape, x: try Length(points: member.x.points + offsetX), y: try Length(points: member.y.points + offsetY))
                : member
            // A box that holds only a field is the control itself (ADR-0051): LibreOffice drops a control inside a text
            // box of a group, but takes a draw:control as a member of the group.
            if placed.shape.kind == .textBox, let content = placed.shape.content, content.count == 1, let field = content[0] as? FormField,
               let id = state.forms[ObjectIdentifier(field)] {
                OdtForms.writeGroupMember(writer, id, x: placed.x, y: placed.y, width: placed.shape.width, height: placed.shape.height)
                continue
            }
            try writeShapeElement(writer, placed.shape, textStyles, paragraphStyles, images, xmlBehavior, state, placed, figure: diagram.isFigure)
        }
        writer.endElement()
        writer.endElement()
    }

    private static func writeShapeElement(
        _ writer: XmlWriter,
        _ shape: DrawingShape,
        _ textStyles: [OdtTextStyleKey: String],
        _ paragraphStyles: OdtParagraphStyles,
        _ images: [ObjectIdentifier: OdtImageResource],
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ state: OdtBlockState,
        _ placed: PlacedShape?,
        figure: Bool = false
    ) throws {
        let element: String
        switch shape.kind {
        case .line: element = "line"
        case .ellipse: element = "ellipse"
        case .freeform: element = "path"
        case .textBox: element = "frame"
        default: element = "rect"
        }
        writer.startElement("draw", element, OdtNamespaces.draw)
        writer.attribute("draw", "style-name", OdtNamespaces.draw, OdtShapes.styleName(shape, centered: figure && shape.kind == .textBox))
        if placed == nil {
            writer.attribute("text", "anchor-type", OdtNamespaces.text, shape.wrap == .none ? "as-char" : "paragraph")
        }
        OdtShapes.writePlacement(writer, shape, atX: placed?.x, atY: placed?.y)
        if shape.kind == .roundRectangle {
            writer.attribute("draw", "corner-radius", OdtNamespaces.draw,
                             OdtFormat.centimeters(min(shape.width.points, shape.height.points) / 6))
        }
        if shape.kind == .freeform {
            let (viewBox, data) = OdtShapes.path(shape)
            writer.attribute("svg", "viewBox", OdtNamespaces.svg, viewBox)
            writer.attribute("svg", "d", OdtNamespaces.svg, data)
        }
        func writeContent(_ content: [Block]) throws {
            let scope = paragraphStyles.spacing.enterCompact()
            let listDepth = state.listDepth
            state.listDepth = 0 // the lists of a box are its own
            defer { state.listDepth = listDepth }
            for block in content {
                try writeBlock(writer, block, textStyles, paragraphStyles, images, shape.width.points, xmlBehavior, state)
            }
            withExtendedLifetime(scope) {}
        }
        if shape.kind == .textBox, let content = shape.content {
            writer.startElement("draw", "text-box", OdtNamespaces.draw)
            if shape.growsWithText {
                writer.attribute("fo", "min-height", OdtNamespaces.fo, OdtFormat.centimeters(shape.height))
            }
            try writeContent(content)
            writer.endElement()
        }
        if let altText = shape.altText, !altText.isEmpty {
            let cleaned = try XmlText.clean(altText, xmlBehavior)
            writer.element("svg", "title", OdtNamespaces.svg, cleaned)
            writer.element("svg", "desc", OdtNamespaces.svg, cleaned)
        }
        // The label of a line or path is its own text, after the title (ODF 10.3.1).
        if shape.kind != .textBox, let content = shape.content {
            try writeContent(content)
        }
        writer.endElement()
    }

    private static func writeImageBlock(
        _ writer: XmlWriter,
        _ image: ImageBlock,
        _ images: [ObjectIdentifier: OdtImageResource],
        _ paragraphStyles: OdtParagraphStyles,
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        guard let resource = images[ObjectIdentifier(image)] else {
            // All images are registered in advance; if one is missing, that must
            // not lead to silent data loss.
            throw RegletError.write("ODT: image without a registered resource.")
        }

        writer.startElement("text", "p", OdtNamespaces.text)
        if let imageBreak = paragraphStyles.breaks.breakBefore(image),
           let breakStyle = paragraphStyles.name(for: .default, compact: false, pageBreak: imageBreak) {
            writer.attribute("text", "style-name", OdtNamespaces.text, breakStyle)
        }
        try writeImageFrame(writer, image, resource, xmlBehavior, inLine: false)
        writer.endElement()
    }

    /// The `draw:frame` of an image; an inline image (or one without wrap) is anchored as a character.
    private static func writeImageFrame(
        _ writer: XmlWriter, _ image: ImageBlock, _ resource: OdtImageResource,
        _ xmlBehavior: InvalidXmlCharacterBehavior, inLine: Bool
    ) throws {
        let (width, height) = try ImageLayout.resolve(image)
        let floating = !inLine && image.wrap != .none
        writer.startElement("draw", "frame", OdtNamespaces.draw)
        writer.attribute("draw", "name", OdtNamespaces.draw, "Image \(resource.partName)")
        if needsImageStyle(image) {
            writer.attribute("draw", "style-name", OdtNamespaces.draw, resource.styleName)
        }
        writer.attribute(
            "text", "anchor-type", OdtNamespaces.text,
            floating ? "paragraph" : "as-char")
        writer.attribute("svg", "width", OdtNamespaces.svg, OdtFormat.centimeters(width))
        writer.attribute("svg", "height", OdtNamespaces.svg, OdtFormat.centimeters(height))

        if floating {
            if let offsetX = image.offsetX {
                writer.attribute("svg", "x", OdtNamespaces.svg, OdtFormat.centimeters(offsetX))
            }
            if let offsetY = image.offsetY {
                writer.attribute("svg", "y", OdtNamespaces.svg, OdtFormat.centimeters(offsetY))
            }
        }


        writer.startElement("draw", "image", OdtNamespaces.draw)
        writer.attribute("xlink", "href", OdtNamespaces.xlink, resource.partName)
        writer.attribute("xlink", "type", OdtNamespaces.xlink, "simple")
        writer.attribute("xlink", "show", OdtNamespaces.xlink, "embed")
        writer.attribute("xlink", "actuate", OdtNamespaces.xlink, "onLoad")
        writer.endElement()

        // Alternative text for accessibility; svg:title supplies the accessible
        // name, svg:desc the description (order per ODF schema after draw:image).
        if let altText = image.altText, !altText.isEmpty {
            let cleaned = try XmlText.clean(altText, xmlBehavior)
            writer.element("svg", "title", OdtNamespaces.svg, cleaned)
            writer.element("svg", "desc", OdtNamespaces.svg, cleaned)
        }

        writer.endElement()
    }

    /// Writes one `text:list-style` per numbering definition a list uses (OF-B01); the level
    /// styles carry kind, number format, start value, color and weight, so every level of the
    /// definition is in the file.
    private static func writeListStyles(
        _ writer: XmlWriter, _ lists: [ListBlock], _ numbering: NumberingLookup
    ) throws {
        var written = Set<String>()
        for list in lists {
            let definition = try numbering.definition(list)
            if written.insert(definition.name).inserted {
                writeListStyle(writer, definition)
            }
        }
    }

    private static func numberedFormat(_ format: ListNumberFormat) -> String {
        switch format {
        case .lowerRoman: return "i"
        case .upperRoman: return "I"
        case .lowerLetter: return "a"
        case .upperLetter: return "A"
        // (LibreOffice's and Word's name for numbers with a leading zero below 10)
        case .decimalZero: return "01, 02, 03, ..."
        default: return "1"
        }
    }

    /// A label pattern as ODF can keep it: the text before the first number, the text after the last and how many
    /// numbers it shows (0 when it shows none: then the whole text is the suffix).
    static func label(_ pattern: String) -> (prefix: String, suffix: String, levels: Int) {
        let characters = Array(pattern.utf16)
        var first = -1, last = -1, count = 0
        var index = 0
        while index + 1 < characters.count {
            if characters[index] == 0x25, characters[index + 1] >= 0x31, characters[index + 1] <= 0x39 {
                first = first < 0 ? index : first
                last = index
                count += 1
                index += 1
            }
            index += 1
        }
        guard count > 0 else { return ("", pattern, 0) }
        return (String(utf16CodeUnits: Array(characters[..<first]), count: first),
                String(utf16CodeUnits: Array(characters[(last + 2)...]), count: characters.count - last - 2), count)
    }

    /// A label pattern as LibreOffice's loext:num-list-format ("%1%/%2%"), or nil when num-prefix, display-levels and
    /// num-suffix keep it (the numbers of the last levels up to this one, joined by dots).
    static func listFormat(_ pattern: String, _ level: Int) -> String? {
        let (prefix, suffix, levels) = label(pattern)
        let kept = levels == 0
            ? suffix
            : prefix + (level - levels + 1...level).map { "%" + String($0) }.joined(separator: ".") + suffix
        guard kept != pattern else { return nil }
        return pattern.replacingOccurrences(of: "%([1-9])", with: "%$1%", options: .regularExpression)
    }

    private static func writeListStyle(_ writer: XmlWriter, _ definition: NumberingDefinition) {
        writer.startElement("text", "list-style", OdtNamespaces.text)
        writer.attribute("style", "name", OdtNamespaces.style, definition.name)

        for level in 1...NumberingDefinition.maxLevels {
            let properties = definition.levels[level - 1]
            if properties.kind == .bullet {
                writer.startElement("text", "list-level-style-bullet", OdtNamespaces.text)
                writer.attribute("text", "level", OdtNamespaces.text, String(level))
                writer.attribute("text", "bullet-char", OdtNamespaces.text,
                                 properties.label.flatMap { $0.isEmpty ? nil : String($0.prefix(1)) } ?? bulletChar(level))
            } else {
                writer.startElement("text", "list-level-style-number", OdtNamespaces.text)
                writer.attribute("text", "level", OdtNamespaces.text, String(level))
                // ODF has no free label pattern: the text before the first number, the text after the last, and
                // how many levels' numbers are shown (joined by dots) keep most of one ("Section %1.%2", "(%3)"); the
                // rest ("%1/%2", "%1)" on level 2) goes into LibreOffice's num-list-format.
                let pattern = properties.label ?? ListNumbers.defaultPattern(level - 1)
                let shown = label(pattern)
                writer.attribute("style", "num-format", OdtNamespaces.style,
                                 shown.levels == 0 ? "" : numberedFormat(properties.format))
                if !shown.prefix.isEmpty {
                    writer.attribute("style", "num-prefix", OdtNamespaces.style, shown.prefix)
                }
                if !shown.suffix.isEmpty {
                    writer.attribute("style", "num-suffix", OdtNamespaces.style, shown.suffix)
                }
                if shown.levels > 1 {
                    writer.attribute("text", "display-levels", OdtNamespaces.text, String(shown.levels))
                }
                if let listFormat = listFormat(pattern, level) {
                    writer.attribute("loext", "num-list-format", OdtNamespaces.libreOffice, listFormat)
                }
                if properties.legalNumbering {
                    writer.attribute("loext", "is-legal", OdtNamespaces.libreOffice, "true")
                }
                if properties.start != 1 {
                    writer.attribute("text", "start-value", OdtNamespaces.text, String(properties.start))
                }
            }

            // Same geometry as DOCX and PDF (ListIndents): by default the text is indented 36 pt per
            // level, the label hangs 18 pt before it and a tab leads to the text. label-alignment is
            // the mode LibreOffice writes itself; it also mirrors right to left.
            let textIndent = OdtFormat.points(ListIndents.left(properties, level - 1))
            writer.startElement("style", "list-level-properties", OdtNamespaces.style)
            writer.attribute("text", "list-level-position-and-space-mode", OdtNamespaces.text, "label-alignment")
            writer.startElement("style", "list-level-label-alignment", OdtNamespaces.style)
            writer.attribute("text", "label-followed-by", OdtNamespaces.text,
                             properties.suffix == .space ? "space" : properties.suffix == .nothing ? "nothing" : "listtab")
            writer.attribute("text", "list-tab-stop-position", OdtNamespaces.text, textIndent)
            writer.attribute("fo", "text-indent", OdtNamespaces.fo, OdtFormat.points(ListIndents.firstLine(properties)))
            writer.attribute("fo", "margin-left", OdtNamespaces.fo, textIndent)
            writer.endElement()
            writer.endElement()

            // AJ04: the color and the weight of the number (schema order: list-level-properties
            // before text-properties).
            if properties.numberColor != nil || properties.numberBold {
                writer.startElement("style", "text-properties", OdtNamespaces.style)
                if let color = properties.numberColor {
                    writer.attribute("fo", "color", OdtNamespaces.fo, color.description)
                }
                if properties.numberBold {
                    writer.attribute("fo", "font-weight", OdtNamespaces.fo, "bold")
                }
                writer.endElement()
            }

            writer.endElement()
        }

        writer.endElement()
    }

    private static func bulletChar(_ level: Int) -> String {
        switch (level - 1) % 3 {
        case 0: return "\u{2022}"
        case 1: return "\u{25E6}"
        default: return "\u{25AA}"
        }
    }

    private static func writeListBlock(
        _ writer: XmlWriter,
        _ list: ListBlock,
        _ textStyles: [OdtTextStyleKey: String],
        _ paragraphStyles: OdtParagraphStyles,
        _ images: [ObjectIdentifier: OdtImageResource],
        _ availableWidth: Double,
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ state: OdtBlockState
    ) throws {
        let scope = paragraphStyles.spacing.enterList(list)
        // The level follows the actual nesting; nestingLevel can increase it, as in the other writers. ODF only knows
        // nesting, so a list that starts deeper stands in lists with one item each, as LibreOffice writes it.
        let depth = state.listDepth
        let target = min(max(list.nestingLevel, depth + 1), max(ListBlock.maxNestingLevel, depth + 1))
        let level = try state.numbering.level(list, target)
        let definitionName = try state.numbering.definition(list).name
        let listId = state.nextListId()
        let previousId = depth == 0 ? state.lastListId(definitionName) : nil
        writer.startElement("text", "list", OdtNamespaces.text)
        writer.attribute("text", "style-name", OdtNamespaces.text, definitionName)
        writer.attribute("xml", "id", "http://www.w3.org/XML/1998/namespace", listId)
        if depth == 0 { state.setLastListId(definitionName, listId) }

        // OF-B02: lists that share a definition continue each other. ODF starts a list at the
        // start value of its style unless text:continue-list names the list that is continued.
        // The attribute is meant for top-level lists (the counter domain of a list and its
        // sub-lists), so a nested list never continues a sibling.
        let continues = previousId != nil
        if continues, let previousId {
            writer.attribute("text", "continue-list", OdtNamespaces.text, previousId)
        }

        for _ in 0..<(target - depth - 1) {
            writer.startElement("text", "list-item", OdtNamespaces.text)
            writer.startElement("text", "list", OdtNamespaces.text)
        }
        state.listDepth = target
        defer { state.listDepth = depth }
        var firstItem = true
        for item in list.items {
            writer.startElement("text", "list-item", OdtNamespaces.text)
            if firstItem && !continues && level.kind == .number && level.start != 1 {
                writer.attribute("text", "start-value", OdtNamespaces.text, String(level.start))
            }
            firstItem = false
            for block in item.blocks {
                try writeBlock(
                    writer, block, textStyles, paragraphStyles, images,
                    availableWidth, xmlBehavior, state)
            }
            writer.endElement()
        }

        for _ in 0..<(target - depth - 1) {
            writer.endElement()
            writer.endElement()
        }
        writer.endElement()
        _ = scope
    }

    private static func writeTableOfContents(
        _ writer: XmlWriter,
        _ toc: TableOfContents,
        _ paragraphStyles: OdtParagraphStyles,
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ writeEntry: (Block) throws -> Void
    ) throws {
        writer.startElement("text", "table-of-content", OdtNamespaces.text)
        writer.attribute("text", "name", OdtNamespaces.text, "TOC")
        writer.startElement("text", "table-of-content-source", OdtNamespaces.text)
        writer.attribute("text", "outline-level", OdtNamespaces.text, String(toc.maxLevel))
        writer.endElement()
        writer.startElement("text", "index-body", OdtNamespaces.text)

        if let title = toc.title, !title.isEmpty {
            try writeTocParagraph(writer, "TOCHeading", title, xmlBehavior)
        }

        if let entries = toc.entries, !entries.isEmpty {
            // The entries the source showed, with their numbers, page numbers and links, as DOCX and RTF write them.
            for entry in entries { try writeEntry(entry) }
        } else {
            for (level, text) in paragraphStyles.headings where level <= toc.maxLevel {
                try writeTocParagraph(writer, "TOC" + String(min(level, 6)), text, xmlBehavior)
            }
        }

        writer.endElement()
        writer.endElement()
    }

    /// A table of figures: an illustration index (a table index for the label "Table") over the
    /// captions of the label; the cached entries are the caption texts and the application fills in
    /// the page numbers when it updates the index.
    private static func writeTableOfFigures(
        _ writer: XmlWriter, _ figures: TableOfFigures, _ paragraphStyles: OdtParagraphStyles,
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        let isTable = figures.label.caseInsensitiveCompare("Table") == .orderedSame
        let kind = isTable ? "table-index" : "illustration-index"
        writer.startElement("text", kind, OdtNamespaces.text)
        writer.attribute("text", "name", OdtNamespaces.text, isTable ? "TableIndex" : "IllustrationIndex")
        writer.startElement("text", kind + "-source", OdtNamespaces.text)
        writer.attribute("text", "use-caption", OdtNamespaces.text, "true")
        writer.attribute("text", "caption-sequence-name", OdtNamespaces.text, try XmlText.clean(figures.label, xmlBehavior))
        writer.attribute("text", "caption-sequence-format", OdtNamespaces.text, "text")
        writer.endElement()
        writer.startElement("text", "index-body", OdtNamespaces.text)
        if let title = figures.title, !title.isEmpty {
            try writeTocParagraph(writer, "TOCHeading", title, xmlBehavior)
        }
        for caption in FigureIndexScan.captions(paragraphStyles.groups, label: figures.label) {
            try writeTocParagraph(writer, "TOC1", caption.text, xmlBehavior)
        }
        writer.endElement()
        writer.endElement()
    }

    /// An alphabetical index over the index marks; the cached entries are the sorted entries (a main
    /// entry once, its sub entries below it) and the application fills in the page numbers.
    private static func writeAlphabeticalIndex(
        _ writer: XmlWriter, _ index: AlphabeticalIndex, _ paragraphStyles: OdtParagraphStyles,
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        writer.startElement("text", "alphabetical-index", OdtNamespaces.text)
        writer.attribute("text", "name", OdtNamespaces.text, "AlphabeticalIndex")
        writer.startElement("text", "alphabetical-index-source", OdtNamespaces.text)
        writer.attribute("text", "index-scope", OdtNamespaces.text, "document")
        writer.attribute("text", "alphabetical-separators", OdtNamespaces.text, "true")
        writer.endElement()
        writer.startElement("text", "index-body", OdtNamespaces.text)
        if let title = index.title, !title.isEmpty {
            try writeTocParagraph(writer, "TOCHeading", title, xmlBehavior)
        }
        var previous: String?
        for entry in FigureIndexScan.entries(paragraphStyles.groups) {
            if entry.text != previous {
                try writeTocParagraph(writer, "TOC1", entry.text, xmlBehavior)
                previous = entry.text
            }
            if let sub = entry.subText { try writeTocParagraph(writer, "TOC2", sub, xmlBehavior) }
        }
        writer.endElement()
        writer.endElement()
    }

    private static func writeTocParagraph(
        _ writer: XmlWriter, _ styleName: String, _ text: String,
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        writer.startElement("text", "p", OdtNamespaces.text)
        writer.attribute("text", "style-name", OdtNamespaces.text, OdtStyleNames.of(styleName))
        writer.writeString(try XmlText.clean(text, xmlBehavior))
        writer.endElement()
    }

    private static func writeTocStyles(_ writer: XmlWriter) {
        writer.startElement("style", "style", OdtNamespaces.style)
        writer.attribute("style", "name", OdtNamespaces.style, "TOCHeading")
        writer.attribute("style", "family", OdtNamespaces.style, "paragraph")
        writer.startElement("style", "paragraph-properties", OdtNamespaces.style)
        writer.attribute("fo", "margin-bottom", OdtNamespaces.fo, OdtFormat.points(Typography.paragraphSpaceAfter))
        writer.endElement()
        writer.endElement()

        for level in 1...6 {
            writer.startElement("style", "style", OdtNamespaces.style)
            writer.attribute("style", "name", OdtNamespaces.style, "TOC\(level)")
            writer.attribute("style", "family", OdtNamespaces.style, "paragraph")
            writer.startElement("style", "paragraph-properties", OdtNamespaces.style)
            writer.attribute(
                "fo", "margin-left", OdtNamespaces.fo,
                OdtFormat.points(Length.unchecked(Double((level - 1) * 18))))
            writer.endElement()
            writer.endElement()
        }
    }

    private static func writeTableBlock(
        _ writer: XmlWriter,
        _ table: TableBlock,
        _ textStyles: [OdtTextStyleKey: String],
        _ paragraphStyles: OdtParagraphStyles,
        _ images: [ObjectIdentifier: OdtImageResource],
        _ availableWidth: Double,
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ state: OdtBlockState
    ) throws {
        let columns = TableLayout.logicalColumns(table)
        if columns == 0 { return }

        let widths = try TableLayout.resolveColumnWidthsWithPercent(
            table, columnCount: columns, availablePoints: availableWidth)
        // A table in a cell takes its percent of this table, as in .NET.
        let tableWidth = widths.reduce(0, +)
        var remaining = [Int](repeating: 0, count: columns)

        writer.startElement("table", "table", OdtNamespaces.table)
        state.tableIndex += 1
        writer.attribute("table", "name", OdtNamespaces.table, "Table\(state.tableIndex)")
        let breakStyle = paragraphStyles.breaks.tableStyleName(table)
        let tableStyle = paragraphStyles.cellStyles.tableStyleName(table, parent: breakStyle) ?? breakStyle
        if let tableStyle {
            writer.attribute("table", "style-name", OdtNamespaces.table, tableStyle)
        }

        for column in 0..<columns {
            writer.startElement("table", "table-column", OdtNamespaces.table)
            writer.attribute("table", "style-name", OdtNamespaces.table, columnStyleName(widths[column]))
            writer.endElement()
        }

        var index = 0
        while index < table.rows.count {
            if table.rows[index].isHeader {
                writer.startElement("table", "table-header-rows", OdtNamespaces.table)
                while index < table.rows.count && table.rows[index].isHeader {
                    try writeTableRow(
                        writer, table, table.rows[index], rowIndex: index, lastRow: index == table.rows.count - 1,
                        conditionalBackground: table.style?.headerBackground, style: table.style,
                        remaining: &remaining, columns: columns, textStyles: textStyles,
                        paragraphStyles: paragraphStyles, images: images,
                        availableWidth: tableWidth, xmlBehavior: xmlBehavior, state: state)
                    index += 1
                }
                writer.endElement()
            } else {
                var conditional = TableConditionalStyle.isBanded(table, rowIndex: index)
                    ? table.style?.bandBackground : nil
                if index == table.rows.count - 1, let lastRowBackground = table.style?.lastRowBackground {
                    conditional = lastRowBackground
                }
                try writeTableRow(
                    writer, table, table.rows[index], rowIndex: index, lastRow: index == table.rows.count - 1,
                    conditionalBackground: conditional, style: table.style,
                    remaining: &remaining, columns: columns, textStyles: textStyles,
                    paragraphStyles: paragraphStyles, images: images,
                    availableWidth: tableWidth, xmlBehavior: xmlBehavior, state: state)
                index += 1
            }
        }

        writer.endElement()
    }

    private static func writeTableRow(
        _ writer: XmlWriter,
        _ table: TableBlock,
        _ row: TableRow,
        rowIndex: Int,
        lastRow: Bool,
        conditionalBackground: Color?,
        style: TableStyle?,
        remaining: inout [Int],
        columns: Int,
        textStyles: [OdtTextStyleKey: String],
        paragraphStyles: OdtParagraphStyles,
        images: [ObjectIdentifier: OdtImageResource],
        availableWidth: Double,
        xmlBehavior: InvalidXmlCharacterBehavior,
        state: OdtBlockState
    ) throws {
        writer.startElement("table", "table-row", OdtNamespaces.table)
        if let rowStyle = paragraphStyles.cellStyles.rowStyleName(table, row, lastRow: lastRow) {
            writer.attribute("table", "style-name", OdtNamespaces.table, rowStyle)
        }

        var cellIndex = 0
        var column = 0
        while column < columns {
            if remaining[column] > 0 {
                remaining[column] -= 1
                writer.startElement("table", "covered-table-cell", OdtNamespaces.table)
                writer.endElement()
                column += 1
                continue
            }

            if cellIndex >= row.cells.count {
                column += 1
                continue
            }

            let cell = row.cells[cellIndex]
            cellIndex += 1
            let span = min(max(cell.columnSpan, 1), max(1, columns - column))
            if cell.rowSpan > 1 {
                for offset in 0..<span where column + offset < columns {
                    remaining[column + offset] = cell.rowSpan - 1
                }
            }

            var styleBackground = conditionalBackground
            if !row.isHeader && column == 0, let firstColumn = style?.firstColumnBackground {
                styleBackground = firstColumn
            } else if !row.isHeader && column + span - 1 == columns - 1,
                      let lastColumnBackground = style?.lastColumnBackground {
                styleBackground = lastColumnBackground
            }

            let lastColumn = cellIndex == row.cells.count || column + span - 1 == columns - 1
            let area = TableConditionalStyle.areaOf(table, style: style, row: row, rowIndex: rowIndex,
                                                    columnIndex: column, columnCount: columns)
            writer.startElement("table", "table-cell", OdtNamespaces.table)
            writer.attribute(
                "table", "style-name", OdtNamespaces.table,
                paragraphStyles.cellStyles.cellStyleName(
                    table, cell, lastColumn: lastColumn, lastRow: lastRow,
                    background: cell.background ?? styleBackground, area: area))
            if span > 1 {
                writer.attribute("table", "number-columns-spanned", OdtNamespaces.table, String(span))
            }
            if cell.rowSpan > 1 {
                writer.attribute("table", "number-rows-spanned", OdtNamespaces.table, String(cell.rowSpan))
            }

            writer.attribute("office", "value-type", OdtNamespaces.office, "string")
            let scope = paragraphStyles.spacing.enterCompact()

            if cell.blocks.isEmpty {
                writer.startElement("text", "p", OdtNamespaces.text)
                writer.endElement()
            } else {
                for block in cell.blocks {
                    switch block {
                    case let paragraph as Paragraph:
                        let resolved = OdtParagraphStyles.resolve(
                            paragraph, paragraphStyles.styles, paragraphStyles.sourceStyles)
                        let cellStyle = TableLayout.cellParagraphStyle(resolved.style, cell: cell)
                        try writeParagraph(
                            writer, cellStyle, paragraph.inlines, textStyles, paragraphStyles, xmlBehavior,
                            compact: true, pageBreak: paragraphStyles.breaks.breakBefore(paragraph),
                            referenceOnly: resolved.referenceOnly && cellStyle == resolved.style,
                            forceStyle: resolved.forceStyle || cellStyle != resolved.style)
                    case let heading as Heading:
                        try writeHeading(
                            writer, heading, TableLayout.cellParagraphStyle(heading.style, cell: cell),
                            textStyles, paragraphStyles, xmlBehavior)
                    default:
                        try writeBlock(
                            writer, block, textStyles, paragraphStyles, images,
                            availableWidth, xmlBehavior, state)
                    }
                }
            }
            _ = scope

            writer.endElement()
            for _ in 1..<span {
                writer.startElement("table", "covered-table-cell", OdtNamespaces.table)
                writer.endElement()
            }

            column += span
        }

        writer.endElement()
    }

    /// Cell styles with borders and padding as in DOCX. Each cell draws its
    /// border left and top, the last cell of a row additionally right and the
    /// last row additionally bottom; this way no double lines arise inside.
    private static func writeTableCellStyles(_ writer: XmlWriter) {
        let border = OdtFormat.points(Typography.tableBorderWidth) + " solid #000000"
        let horizontal = OdtFormat.points(Typography.tableCellPaddingHorizontal)
        let vertical = OdtFormat.points(Typography.tableCellPaddingVertical)

        for lastColumn in [false, true] {
            for lastRow in [false, true] {
                writer.startElement("style", "style", OdtNamespaces.style)
                writer.attribute("style", "name", OdtNamespaces.style, cellStyleName(lastColumn, lastRow))
                writer.attribute("style", "family", OdtNamespaces.style, "table-cell")
                writer.startElement("style", "table-cell-properties", OdtNamespaces.style)
                writer.attribute("fo", "padding-left", OdtNamespaces.fo, horizontal)
                writer.attribute("fo", "padding-right", OdtNamespaces.fo, horizontal)
                writer.attribute("fo", "padding-top", OdtNamespaces.fo, vertical)
                writer.attribute("fo", "padding-bottom", OdtNamespaces.fo, vertical)
                writer.attribute("fo", "border-left", OdtNamespaces.fo, border)
                writer.attribute("fo", "border-top", OdtNamespaces.fo, border)
                writer.attribute("fo", "border-right", OdtNamespaces.fo, lastColumn ? border : "none")
                writer.attribute("fo", "border-bottom", OdtNamespaces.fo, lastRow ? border : "none")
                writer.endElement()
                writer.endElement()
            }
        }
    }

    private static func cellStyleName(_ lastColumn: Bool, _ lastRow: Bool) -> String {
        "Cell" + (lastColumn ? "R" : "") + (lastRow ? "U" : "")
    }

    private static func writeColumnStyles(_ writer: XmlWriter, _ widths: [Double]) {
        for width in widths {
            writer.startElement("style", "style", OdtNamespaces.style)
            writer.attribute("style", "name", OdtNamespaces.style, columnStyleName(width))
            writer.attribute("style", "family", OdtNamespaces.style, "table-column")
            writer.startElement("style", "table-column-properties", OdtNamespaces.style)
            writer.attribute("style", "column-width", OdtNamespaces.style, OdtFormat.centimeters(width))
            writer.endElement()
            writer.endElement()
        }
    }

    private static func collectColumnWidths(_ document: PortableDocument) throws -> [Double] {
        try collectColumnWidths(document.sections.map { ($0.blocks, contentWidth($0)) })
    }

    private static func collectColumnWidths(_ groups: [(blocks: [Block], available: Double)]) throws -> [Double] {
        var widths: [Double] = []
        var styleNames = Set<String>()
        // The tables of a text box are laid out across the box, as writeContent writes them.
        let boxes = groups.flatMap { textBoxes($0.blocks) }.map { (blocks: $0.content ?? [], available: $0.width.points) }
        for (blocks, available) in groups + boxes {
            for table in enumerateTables(blocks, intoShapes: false) {
                let columns = TableLayout.logicalColumns(table)
                let resolved = try TableLayout.resolveColumnWidthsWithPercent(
                    table, columnCount: columns, availablePoints: available)
                for width in resolved where styleNames.insert(columnStyleName(width)).inserted {
                    widths.append(width)
                }
            }
        }
        return widths
    }

    private static func contentWidth(_ section: Section) -> Double {
        section.contentWidth
    }

    private static func enumerateTables(_ document: PortableDocument) -> [TableBlock] {
        document.sections.flatMap { enumerateTables($0.blocks) }
    }

    /// The text boxes among the blocks, at any depth, boxes in boxes included.
    private static func textBoxes(_ blocks: [Block]) -> [DrawingShape] {
        blocks.flatMap { block -> [DrawingShape] in
            let inner: [Block] = switch block {
            case let shape as DrawingShape: shape.content ?? []
            case let group as ShapeGroup: group.shapes.map(\.shape) // a diagram or a positioned area
            case let table as TableBlock: table.rows.flatMap(\.cells).flatMap(\.blocks)
            case let list as ListBlock: list.items.flatMap(\.blocks)
            default: []
            }
            let own = (block as? DrawingShape).flatMap { $0.content == nil ? nil : [$0] } ?? []
            return own + textBoxes(inner)
        }
    }

    private static func enumerateTables(_ blocks: [Block], intoShapes: Bool = true) -> [TableBlock] {
        var tables: [TableBlock] = []
        for block in blocks {
            switch block {
            case let table as TableBlock:
                tables.append(table)
                for row in table.rows {
                    for cell in row.cells {
                        tables.append(contentsOf: enumerateTables(cell.blocks, intoShapes: intoShapes))
                    }
                }
            case let list as ListBlock:
                for item in list.items {
                    tables.append(contentsOf: enumerateTables(item.blocks, intoShapes: intoShapes))
                }
            case let shape as DrawingShape where intoShapes:
                // A text box holds tables and lists of its own (ADR-0022).
                tables.append(contentsOf: enumerateTables(shape.content ?? []))
            case let group as ShapeGroup where intoShapes:
                tables.append(contentsOf: enumerateTables(group.shapes.flatMap { $0.shape.content ?? [] }))
            default:
                break
            }
        }
        return tables
    }

    private static func columnStyleName(_ points: Double) -> String {
        "co" + OdtFormat.centimeters(points).replacingOccurrences(of: ".", with: "_")
    }

    /// Writes the automatic styles for bound template content.
    static func writeTemplateAutomaticStyles(
        _ writer: XmlWriter,
        _ textStyles: [OdtTextStyleKey: String],
        _ paragraphStyles: OdtParagraphStyles,
        _ columnWidths: [Double],
        needsPageBreakStyle: Bool,
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ numbering: NumberingLookup,
        _ lists: [ListBlock]
    ) throws {
        try writeTextStyles(writer, textStyles, xmlBehavior)
        writeParagraphStyles(writer, paragraphStyles)
        try writeListStyles(writer, lists, numbering)
        writeColumnStyles(writer, columnWidths)
        if !columnWidths.isEmpty {
            writeTableCellStyles(writer)
            paragraphStyles.cellStyles.write(writer)
        }
        if needsPageBreakStyle {
            writeBreakStyle(writer, "PageBreak", "page")
            writeBreakStyle(writer, "ColumnBreak", "column")
        }
    }

    /// Writes bound blocks with the pre-collected styles (for templates).
    static func writeTemplateBlocks(
        _ writer: XmlWriter,
        _ blocks: [Block],
        _ textStyles: [OdtTextStyleKey: String],
        _ paragraphStyles: OdtParagraphStyles,
        _ images: [ObjectIdentifier: OdtImageResource],
        _ availableWidth: Double,
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ state: OdtBlockState
    ) throws {
        for block in blocks {
            try writeBlock(
                writer, block, textStyles, paragraphStyles, images,
                availableWidth, xmlBehavior, state)
        }
    }

    /// Collects the column widths of the tables of bound template content.
    static func collectTemplateColumnWidths(_ blocks: [Block], _ availableWidth: Double) throws -> [Double] {
        try collectColumnWidths([(blocks, availableWidth)])
    }

    private static func writeParagraph(
        _ writer: XmlWriter,
        _ style: ParagraphStyle,
        _ inlines: [Inline],
        _ textStyles: [OdtTextStyleKey: String],
        _ paragraphStyles: OdtParagraphStyles,
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        compact: Bool = false,
        pageBreak: OdtBreak? = nil,
        referenceOnly: Bool = false,
        forceStyle: Bool = false
    ) throws {
        writer.startElement("text", "p", OdtNamespaces.text)
        if let name = paragraphStyles.name(
            for: style, compact: compact, pageBreak: pageBreak,
            referenceOnly: referenceOnly, forceStyle: forceStyle) {
            writer.attribute("text", "style-name", OdtNamespaces.text, name)
        } else if let styleName = style.styleName, !styleName.isEmpty {
            writer.attribute("text", "style-name", OdtNamespaces.text, OdtStyleNames.of(styleName))
        }

        // The paragraph style (automatic or named) carries the run formatting; the spans state
        // the deviations only.
        try writeInlines(
            writer, inlines, textStyles, xmlBehavior, paragraphStyles,
            paragraphStyle: style, baseFormat: RunFormat.of(style))
        writer.endElement()
    }

    private static func writeHeading(
        _ writer: XmlWriter,
        _ heading: Heading,
        _ style: ParagraphStyle,
        _ textStyles: [OdtTextStyleKey: String],
        _ paragraphStyles: OdtParagraphStyles,
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        writer.startElement("text", "h", OdtNamespaces.text)
        writer.attribute("text", "outline-level", OdtNamespaces.text, String(heading.level.rawValue))
        if let name = paragraphStyles.name(
            for: style, compact: false, pageBreak: paragraphStyles.breaks.breakBefore(heading)) {
            writer.attribute("text", "style-name", OdtNamespaces.text, name)
        } else {
            writer.attribute("text", "style-name", OdtNamespaces.text, Heading.styleName(for: heading.level))
        }
        try writeInlines(writer, heading.inlines, textStyles, xmlBehavior, paragraphStyles, paragraphStyle: style)
        writer.endElement()
    }

    private static func writeNote(
        _ writer: XmlWriter,
        _ footnote: Footnote,
        _ textStyles: [OdtTextStyleKey: String],
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ paragraphStyles: OdtParagraphStyles
    ) throws {
        let isEndnote = footnote.kind == .endnote
        let number = isEndnote ? paragraphStyles.nextEndnoteIndex() : paragraphStyles.nextFootnoteIndex()
        let id = (isEndnote ? "end" : "ftn") + String(number)

        writer.startElement("text", "note", OdtNamespaces.text)
        writer.attribute("text", "id", OdtNamespaces.text, id)
        writer.attribute("text", "note-class", OdtNamespaces.text, isEndnote ? "endnote" : "footnote")
        writer.startElement("text", "note-citation", OdtNamespaces.text)
        writer.writeString(String(number))
        writer.endElement()
        writer.startElement("text", "note-body", OdtNamespaces.text)
        for block in footnote.blocks {
            switch block {
            case let paragraph as Paragraph:
                try writeParagraph(
                    writer, paragraph.style, paragraph.inlines, textStyles, paragraphStyles,
                    xmlBehavior, compact: true)
            case let heading as Heading:
                try writeHeading(writer, heading, heading.style, textStyles, paragraphStyles, xmlBehavior)
            default:
                break
            }
        }
        writer.endElement()
        writer.endElement()
    }

    static func writeInlines(
        _ writer: XmlWriter,
        _ inlines: [Inline],
        _ textStyles: [OdtTextStyleKey: String],
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ paragraphStyles: OdtParagraphStyles? = nil,
        paragraphStyle: ParagraphStyle? = nil,
        baseFormat: RunFormat = .empty,
        usePlan: Bool = true
    ) throws {
        // A paragraph with tracked changes (or inside a deletion) is written along its plan (ADR-0027).
        if usePlan, let plan = paragraphStyles?.revisions, !plan.paragraphs.isEmpty,
           let ops = plan.paragraphs[OdtRevisions.Plan.key(inlines)] {
            for op in ops {
                if case let .content(inline) = op {
                    try writeInlines(
                        writer, [inline], textStyles, xmlBehavior, paragraphStyles,
                        paragraphStyle: paragraphStyle, baseFormat: baseFormat, usePlan: false)
                } else {
                    OdtRevisions.writeMarker(writer, op)
                }
            }
            return
        }

        for inline in inlines {
            switch inline {
            case let textRun as TextRun:
                let (resolved, fontSize) = resolve(textRun, paragraphStyle, paragraphStyles, baseFormat)
                try writeTextRun(writer, resolved, textStyles, xmlBehavior, fontSizeForPosition: fontSize)
            case let hyperlink as Hyperlink:
                writer.startElement("text", "a", OdtNamespaces.text)
                writer.attribute(
                    "xlink", "href", OdtNamespaces.xlink,
                    try XmlText.clean(hyperlink.target, xmlBehavior))
                writer.attribute("xlink", "type", OdtNamespaces.xlink, "simple")
                try writeInlines(
                    writer, hyperlink.inlines, textStyles, xmlBehavior, paragraphStyles,
                    paragraphStyle: paragraphStyle, baseFormat: baseFormat)
                writer.endElement()
            case let bookmark as Bookmark:
                writer.startElement("text", paragraphStyles?.bookmarkRanges.contains(bookmark.name) == true ? "bookmark-start" : "bookmark", OdtNamespaces.text)
                writer.attribute("text", "name", OdtNamespaces.text, bookmark.name)
                writer.endElement()
            case is AlignmentTab:
                // Only left in a table cell or a text box (see AlignmentTabs): a plain tab there.
                writer.startElement("text", "tab", OdtNamespaces.text)
                writer.endElement()
            case let indexEntry as IndexEntry:
                // A sub entry is stated as the entry with the main entry as its first key.
                writer.startElement("text", "alphabetical-index-mark", OdtNamespaces.text)
                writer.attribute("text", "string-value", OdtNamespaces.text, try XmlText.clean(indexEntry.subText ?? indexEntry.text, xmlBehavior))
                if indexEntry.subText != nil {
                    writer.attribute("text", "key1", OdtNamespaces.text, try XmlText.clean(indexEntry.text, xmlBehavior))
                }
                writer.endElement()
            case let end as BookmarkEnd:
                writer.startElement("text", "bookmark-end", OdtNamespaces.text)
                writer.attribute("text", "name", OdtNamespaces.text, end.name)
                writer.endElement()
            case let comment as Comment where paragraphStyles != nil:
                try OdtComments.writeStart(writer, comment, paragraphStyles!, xmlBehavior)
            case let commentEnd as CommentEnd where paragraphStyles != nil:
                try OdtComments.writeEnd(writer, commentEnd, paragraphStyles!, nil)
            case let footnote as Footnote where paragraphStyles != nil:
                try writeNote(writer, footnote, textStyles, xmlBehavior, paragraphStyles!)
            case let picture as InlineImage:
                // All images are registered in advance (see writeImageBlock).
                guard let resource = paragraphStyles?.images[ObjectIdentifier(picture.image)] else {
                    throw RegletError.write("ODT: inline image without a registered resource.")
                }
                try writeImageFrame(writer, picture.image, resource, xmlBehavior, inLine: true)
            case is PageNumberField:
                // The text is only a placeholder; the application inserts the current page.
                writer.startElement("text", "page-number", OdtNamespaces.text)
                writer.attribute("text", "select-page", OdtNamespaces.text, "current")
                writer.writeString("1")
                writer.endElement()
            case is PageCountField:
                writer.startElement("text", "page-count", OdtNamespaces.text)
                writer.writeString("1")
                writer.endElement()
            case let dateField as DateField:
                // Like the reference: a field without a value shows the current local time with its
                // offset, a given instant is written in UTC as +00:00.
                let dateValue = dateField.value ?? Date()
                let zone = dateField.value == nil ? TimeZone.current : TimeZone(identifier: "UTC")!
                writer.startElement("text", "date", OdtNamespaces.text)
                writer.attribute("text", "date-value", OdtNamespaces.text, offsetTimestamp(dateValue, zone))
                writer.writeString(dateField.format == nil
                    ? String(offsetTimestamp(dateValue, zone).prefix(10))
                    : DatePicture.format(dateValue, dateField.format))
                writer.endElement()
            case let docProperty as DocPropertyField:
                // The built-in properties live in dc:/meta: elements, not in meta:user-defined;
                // LibreOffice shows them only through their own fields.
                if let info = OdtFields.infoElement(docProperty.name) {
                    writer.startElement("text", info, OdtNamespaces.text)
                    if info == "initial-creator" {
                        // As for AUTHOR (OdtFields.map): without fixed LibreOffice shows nothing.
                        writer.attribute("text", "fixed", OdtNamespaces.text, "true")
                    }
                } else {
                    writer.startElement("text", "user-defined", OdtNamespaces.text)
                    writer.attribute("text", "name", OdtNamespaces.text, docProperty.name)
                }
                if let value = paragraphStyles?.fields?.property(docProperty.name) {
                    writer.writeString(try XmlText.clean(value, xmlBehavior))
                }
                writer.endElement()
            case let docVariable as DocVariableField:
                writer.startElement("text", "user-field-get", OdtNamespaces.text)
                writer.attribute("text", "name", OdtNamespaces.text, docVariable.name)
                if let value = paragraphStyles?.fields?.variable(docVariable.name) {
                    writer.writeString(try XmlText.clean(value, xmlBehavior))
                }
                writer.endElement()
            case let pageRef as PageRefField:
                writer.startElement("text", "bookmark-ref", OdtNamespaces.text)
                writer.attribute("text", "ref-name", OdtNamespaces.text, pageRef.bookmarkName)
                writer.attribute("text", "reference-format", OdtNamespaces.text, "page")
                if let shownPage = pageRef.result {
                    writer.writeString(try XmlText.clean(shownPage, xmlBehavior))
                }
                writer.endElement()
            case let field as Field:
                let result = field.result ?? paragraphStyles?.fields.flatMap { FieldEvaluator.evaluate(field, context: $0) }
                if let mapping = OdtFields.map(field.instruction) {
                    writer.startElement("text", mapping.name, OdtNamespaces.text)
                    for attribute in mapping.attributes {
                        writer.attribute(attribute.prefix, attribute.name, attribute.namespace, try XmlText.clean(attribute.value, xmlBehavior))
                    }
                    if let result { writer.writeString(try XmlText.clean(result, xmlBehavior)) }
                    writer.endElement()
                } else if let result {
                    try writeTextRun(writer, TextRun(text: result), textStyles, xmlBehavior)
                }
            default:
                break
            }
        }
    }

    /// The run as it is written: the paragraph style provides the base, the character style
    /// overrides it and the own formatting wins (ADR-0010); the span states the difference to the
    /// base. Also returns the font size a baseline shift is relative to.
    private static func resolve(
        _ run: TextRun, _ paragraphStyle: ParagraphStyle?, _ paragraphStyles: OdtParagraphStyles?,
        _ baseFormat: RunFormat
    ) -> (TextRun, Double) {
        let defaultFontSize = paragraphStyles?.defaultFontSize ?? 11.0
        // The common case: nothing to resolve.
        if run.characterStyleName == nil && !(paragraphStyle.map(RunFormat.hasFormatting) ?? false) {
            return (run, run.fontSize?.points ?? paragraphStyle?.fontSize?.points ?? defaultFontSize)
        }
        let characterStyle = paragraphStyles.flatMap {
            RunFormatResolver.find($0.characterStyles, run.characterStyleName)
        }
        let resolved = RunFormatResolver.resolve(run, paragraphStyle: paragraphStyle, characterStyle: characterStyle)
        return (RunFormat.of(resolved).difference(baseFormat).toRun(run.text, characterStyleName: run.characterStyleName),
                resolved.fontSize?.points ?? defaultFontSize)
    }

    private static func writeTextRun(
        _ writer: XmlWriter,
        _ textRun: TextRun,
        _ textStyles: [OdtTextStyleKey: String],
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        fontSizeForPosition: Double? = nil
    ) throws {
        if let key = OdtAutomaticStyles.keyOf(textRun, effectiveFontSize: fontSizeForPosition),
           let styleName = textStyles[key] {
            writer.startElement("text", "span", OdtNamespaces.text)
            writer.attribute("text", "style-name", OdtNamespaces.text, OdtStyleNames.of(styleName))
            try writeText(writer, textRun.text, xmlBehavior)
            writer.endElement()
        } else {
            try writeText(writer, textRun.text, xmlBehavior)
        }
    }

    static func writeText(
        _ writer: XmlWriter, _ text: String, _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        let text = try XmlText.clean(text, xmlBehavior)
        // Iterate over Unicode scalars (not grapheme clusters) so that a CRLF
        // pair is handled as two code units, matching the .NET writer.
        let scalars = Array(text.unicodeScalars)
        func isSpace(_ scalar: Unicode.Scalar) -> Bool { scalar == " " }
        func isTab(_ scalar: Unicode.Scalar) -> Bool { scalar == "\t" }
        func isNewline(_ scalar: Unicode.Scalar) -> Bool { scalar == "\n" || scalar == "\r" }

        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]

            if isSpace(scalar) {
                let start = index
                while index < scalars.count && isSpace(scalars[index]) { index += 1 }
                let count = index - start
                writer.startElement("text", "s", OdtNamespaces.text)
                if count > 1 {
                    writer.attribute("text", "c", OdtNamespaces.text, String(count))
                }
                writer.endElement()
            } else if isTab(scalar) {
                writer.startElement("text", "tab", OdtNamespaces.text)
                writer.endElement()
                index += 1
            } else if isNewline(scalar) {
                writer.startElement("text", "line-break", OdtNamespaces.text)
                writer.endElement()
                index += scalar == "\r" && index + 1 < scalars.count && scalars[index + 1] == "\n" ? 2 : 1
            } else {
                let start = index
                while index < scalars.count && !isSpace(scalars[index]) && !isTab(scalars[index])
                    && !isNewline(scalars[index]) {
                    index += 1
                }
                var chunk = ""
                for value in scalars[start..<index] { chunk.unicodeScalars.append(value) }
                writer.writeString(chunk)
            }
        }
    }

    // MARK: - Date formatting (UTC, matching the .NET writer)
    //
    // Formatters are created per call because `DateFormatter` is not
    // thread-safe; the writers are documented as safe for parallel use.

    /// `yyyy-MM-ddTHH:mm:ss±HH:MM` in the given time zone (the reference's `zzz` format).
    static func offsetTimestamp(_ date: Date, _ zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let offset = zone.secondsFromGMT(for: date) / 60
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d%@%02d:%02d",
            parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!, parts.second!,
            offset < 0 ? "-" : "+", abs(offset) / 60, abs(offset) % 60)
    }

    static func utcTimestamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02dZ",
            parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!, parts.second!)
    }

    static func utcDate(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
}

extension OdtContentWriter {
    /// Kept source XML in the ODF 1.3 this writer declares: draw:decorative (ODF 1.4, Word writes it) becomes LibreOffice's
    /// loext:decorative, so the mark stays and the package stays valid. The source element is not changed.
    static func writeAsOdf13(_ element: XmlElement, _ writer: XmlWriter) {
        let decorative = XmlName(namespace: OdtNamespaces.draw, localName: "decorative")
        guard ([element] + element.descendants()).contains(where: { $0.attributes.contains { $0.name == decorative } }) else {
            element.writeXml(writer)
            return
        }
        writer.startElement(element.name.prefix, element.name.localName, element.name.namespace)
        let attributes = element.attributes.map {
            $0.name == decorative ? XmlAttribute(name: XmlName(namespace: OdtNamespaces.libreOffice, localName: "decorative", prefix: "loext"), value: $0.value) : $0
        }
        writer.attributes(attributes, declarations: element.declarations) { $0.prefix }
        for child in element.children {
            switch child {
            case let .text(value): writer.writeString(value)
            case let .element(inner): writeAsOdf13(inner, writer)
            }
        }
        writer.endElement()
    }
}
