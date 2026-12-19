import RegletCore
import RegletXml

/// Writes `styles.xml`: document styles (office:styles), one page layout per
/// section (automatic styles), a master page and section styles that assign a
/// master page. Content styles remain in content.xml.
enum OdtStylesWriter {
    static func write(
        _ package: OdtPackageWriter,
        _ document: PortableDocument,
        _ images: [ObjectIdentifier: OdtImageResource],
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        autoHyphenation: Bool = false,
        embeddedFonts: OdtEmbeddedFonts? = nil
    ) throws {
        let bandStyles = try OdtContentWriter.collectBandStyles(document)

        try package.addXmlPart("styles.xml") { writer in
            writer.startElement("office", "document-styles", OdtNamespaces.office)
            writer.attribute("office", "version", OdtNamespaces.office, "1.3")

            var families = bandStyles.textStyles.keys.flatMap { [$0.fontFamily, $0.eastAsianFontFamily].compactMap { $0 } }
            families.append(document.defaults.fontFamily)
            if let eastAsian = document.defaults.eastAsianFontFamily { families.append(eastAsian) }
            try OdtFontFaces.write(writer, families, xmlBehavior, embedded: embeddedFonts)

            writer.startElement("office", "styles", OdtNamespaces.office)
            writer.startElement("style", "default-style", OdtNamespaces.style)
            writer.attribute("style", "family", OdtNamespaces.style, "paragraph")
            writer.startElement("style", "paragraph-properties", OdtNamespaces.style)
            let paragraphDefaults = document.defaults.paragraphStyle
            writer.attribute(
                "fo", "margin-bottom", OdtNamespaces.fo,
                OdtFormat.points(paragraphDefaults.spaceAfter ?? Typography.paragraphSpaceAfter))
            if let spaceBefore = paragraphDefaults.spaceBefore {
                writer.attribute("fo", "margin-top", OdtNamespaces.fo, OdtFormat.points(spaceBefore))
            }
            // On unless switched off, as in Word; LibreOffice takes missing fo:widows/fo:orphans as none.
            if paragraphDefaults.widowControl == nil { OdtContentWriter.writeWidowControl(writer, true) }
            if autoHyphenation { writer.attribute("fo", "hyphenate", OdtNamespaces.fo, "true") }
            // (last: it may write child elements, after which no attribute can follow)
            OdtContentWriter.writeParagraphFormat(writer, paragraphDefaults)
            writer.endElement()
            writer.startElement("style", "text-properties", OdtNamespaces.style)
            writer.attribute(
                "style", "font-name", OdtNamespaces.style,
                try OdtFontFaces.name(document.defaults.fontFamily, xmlBehavior))
            if let eastAsian = document.defaults.eastAsianFontFamily {
                writer.attribute("style", "font-name-asian", OdtNamespaces.style, try OdtFontFaces.name(eastAsian, xmlBehavior))
            }
            writer.attribute("fo", "font-size", OdtNamespaces.fo, OdtFormat.points(document.defaults.fontSize))
            if document.defaults.textColor != .black {
                writer.attribute("fo", "color", OdtNamespaces.fo, document.defaults.textColor.description)
            }
            if let language = document.metadata.language, !language.isEmpty {
                // Language markup at the document level.
                let parts = language.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                writer.attribute("fo", "language", OdtNamespaces.fo, String(parts[0]))
                if parts.count == 2 && parts[1].count == 2 {
                    writer.attribute("fo", "country", OdtNamespaces.fo, parts[1].uppercased())
                }
            }
            writer.endElement()
            writer.endElement()

            OdtShapes.writeDashStyles(writer)
            OdtShapes.writeMarkerStyles(writer, document)
            OdtShapes.writeFrameStyle(writer, document)
            writeHeadingStyles(writer)
            let defaultFontSize = document.defaults.fontSize.points
            writeNamedStyles(writer, document.styles, defaultFontSize)
            writeNamedCharacterStyles(writer, document.characterStyles, defaultFontSize)

            if let numbering = document.sections.compactMap(\.lineNumbering).first {
                writer.startElement("text", "linenumbering-configuration", OdtNamespaces.text)
                writer.attribute("text", "number-lines", OdtNamespaces.text, "true")
                writer.attribute("text", "increment", OdtNamespaces.text, String(numbering.countBy))
                writer.attribute("text", "offset", OdtNamespaces.text, OdtFormat.points(numbering.distance))
                writer.attribute("text", "number-position", OdtNamespaces.text, "left")
                writer.attribute("text", "restart-on-page", OdtNamespaces.text,
                                 numbering.restart == .continuous ? "false" : "true")
                writer.endElement()
            }

            for index in 1...document.sections.count {
                writeSectionStyle(writer, index, document.sections[index - 1])
            }
            writer.endElement()

            writer.startElement("office", "automatic-styles", OdtNamespaces.office)
            try OdtContentWriter.writeImageStyles(writer, images)
            OdtShapes.writeStyles(writer, document)
            for index in 1...document.sections.count {
                writePageLayout(writer, index, document.sections[index - 1], document.defaults)
            }
            if document.sections.contains(where: {
                $0.header != nil || $0.footer != nil || $0.firstHeader != nil || $0.firstFooter != nil
                    || $0.evenHeader != nil || $0.evenFooter != nil
            }) {
                try OdtContentWriter.writeBandAutomaticStyles(writer, bandStyles, xmlBehavior)
            }
            writer.endElement()

            writer.startElement("office", "master-styles", OdtNamespaces.office)
            let state = OdtBlockState(
                tableIndexStart: OdtContentWriter.countBodyTables(document), numbering: document.numbering)
            for index in 1...document.sections.count {
                try writeMasterPage(
                    writer, index, document.sections[index - 1], bandStyles, images,
                    xmlBehavior, state)
            }
            writer.endElement()

            writer.endElement()
        }
    }

    /// Writes the document's named paragraph styles, so ODT parent-style references resolve.
    private static func writeNamedStyles(
        _ writer: XmlWriter, _ styles: [ParagraphStyle], _ defaultFontSize: Double
    ) {
        for style in styles {
            guard let styleName = style.styleName, !styleName.isEmpty else { continue }
            writer.startElement("style", "style", OdtNamespaces.style)
            OdtStyleNames.write(writer, styleName)
            writer.attribute("style", "family", OdtNamespaces.style, "paragraph")
            writer.startElement("style", "paragraph-properties", OdtNamespaces.style)
            OdtContentWriter.writeNullableLengthIfDifferent(writer, "margin-top", style.spaceBefore, nil)
            OdtContentWriter.writeSpaceAfter(writer, style, compact: false)
            OdtContentWriter.writeParagraphFormat(writer, style)
            writer.endElement()

            // ADR-0010: the run formatting of the paragraph style; the runs inherit it.
            let format = RunFormat.of(style)
            if !format.isEmpty {
                writer.startElement("style", "text-properties", OdtNamespaces.style)
                writeTextProperties(writer, format, defaultFontSize: defaultFontSize)
                writer.endElement()
            }
            writer.endElement()
        }
    }

    static func writeNamedCharacterStyles(
        _ writer: XmlWriter, _ styles: [CharacterStyle], _ defaultFontSize: Double
    ) {
        for style in styles {
            writer.startElement("style", "style", OdtNamespaces.style)
            OdtStyleNames.write(writer, style.name)
            writer.attribute("style", "family", OdtNamespaces.style, "text")
            writer.startElement("style", "text-properties", OdtNamespaces.style)
            writeTextProperties(writer, RunFormat.of(style), defaultFontSize: defaultFontSize)
            writer.endElement()
            writer.endElement()
        }
    }

    /// The `style:text-properties` attributes of a style's run formatting (tri-state, ADR-0010).
    /// Writes the text effects as outline, shadow and relief attributes.
    static func writeEffects(_ writer: XmlWriter, _ effects: TextEffects?) {
        guard let effects else { return }
        writer.attribute("style", "text-outline", OdtNamespaces.style, effects.contains(.outline) ? "true" : "false")
        writer.attribute("fo", "text-shadow", OdtNamespaces.fo, effects.contains(.shadow) ? "1pt 1pt" : "none")
        writer.attribute("style", "font-relief", OdtNamespaces.style,
                         effects.contains(.emboss) ? "embossed" : effects.contains(.engrave) ? "engraved" : "none")
    }

    static func writeTextProperties(_ writer: XmlWriter, _ format: RunFormat, defaultFontSize: Double? = nil) {
        if let bold = format.bold { writer.attribute("fo", "font-weight", OdtNamespaces.fo, bold ? "bold" : "normal") }
        if let italic = format.italic { writer.attribute("fo", "font-style", OdtNamespaces.fo, italic ? "italic" : "normal") }
        if let allCaps = format.allCaps {
            writer.attribute("fo", "text-transform", OdtNamespaces.fo, allCaps ? "uppercase" : "none")
        }
        if let smallCaps = format.smallCaps {
            writer.attribute("fo", "font-variant", OdtNamespaces.fo, smallCaps ? "small-caps" : "normal")
        }
        writeEffects(writer, format.effects)
        if let strikethrough = format.strikethrough {
            // The line style stays solid; single or double is the line-through type.
            writer.attribute(
                "style", "text-line-through-style", OdtNamespaces.style,
                strikethrough == TextStrikethrough.none ? "none" : "solid")
            if strikethrough != TextStrikethrough.none {
                writer.attribute(
                    "style", "text-line-through-type", OdtNamespaces.style,
                    strikethrough == .double ? "double" : "single")
            }
        }
        if let underline = format.effectiveUnderline {
            writer.attribute(
                "style", "text-underline-style", OdtNamespaces.style,
                underline == TextUnderlineStyle.none ? "none" : OdtContentWriter.underlineValue(underline))
            if underline != TextUnderlineStyle.none {
                if underline == .double {
                    writer.attribute("style", "text-underline-type", OdtNamespaces.style, "double")
                }
                writer.attribute("style", "text-underline-width", OdtNamespaces.style, "auto")
                if let underlineColor = format.underlineColor {
                    writer.attribute("style", "text-underline-color", OdtNamespaces.style, underlineColor.description)
                }
            }
        }
        if let spacing = format.characterSpacing {
            writer.attribute("fo", "letter-spacing", OdtNamespaces.fo, OdtFormat.points(spacing))
        }
        if let scaling = format.horizontalScaling {
            writer.attribute("style", "text-scale", OdtNamespaces.style, OdtFormat.number(scaling) + "%")
        }
        if let border = OdtAutomaticStyles.borderText(format.border) {
            writer.attribute("fo", "border", OdtNamespaces.fo, border)
        }
        if format.kerning != nil {
            writer.attribute("style", "letter-kerning", OdtNamespaces.style, "true")
        }
        if let position = format.position, let size = format.fontSize?.points ?? defaultFontSize, size > 0 {
            // The style may inherit the font size from its parent or the document defaults; ODF
            // needs the size to turn the absolute shift into a percentage.
            writer.attribute(
                "style", "text-position", OdtNamespaces.style,
                OdtFormat.number(position.points / size * 100.0) + "%")
        } else if let baseline = format.baseline {
            writer.attribute(
                "style", "text-position", OdtNamespaces.style,
                baseline == .superscript ? "super" : baseline == .subscript ? "sub" : "0% 0%")
        }
        if let hidden = format.hidden {
            writer.attribute("text", "display", OdtNamespaces.text, hidden ? "none" : "true")
        }
        if let family = format.fontFamily {
            // shortcut: the raw family name as in .NET, without a matching font-face declaration;
            // declare it in office:font-face-decls once .NET does.
            writer.attribute("style", "font-name", OdtNamespaces.style, family)
        }
        if let size = format.fontSize {
            writer.attribute("fo", "font-size", OdtNamespaces.fo, OdtFormat.points(size))
        }
        if let color = format.color {
            writer.attribute("fo", "color", OdtNamespaces.fo, color.description)
        }
        // ODF has one background color; a highlight wins when both are set.
        if let background = format.highlight ?? format.background {
            writer.attribute("fo", "background-color", OdtNamespaces.fo, background.description)
        }
    }

    private static func writeHeadingStyles(_ writer: XmlWriter) {
        for level in 1...6 {
            writer.startElement("style", "style", OdtNamespaces.style)
            writer.attribute("style", "name", OdtNamespaces.style, "Heading\(level)")
            writer.attribute("style", "family", OdtNamespaces.style, "paragraph")
            // The schema orders the paragraph properties before the text properties.
            writer.startElement("style", "paragraph-properties", OdtNamespaces.style)
            writer.attribute("fo", "margin-top", OdtNamespaces.fo, OdtFormat.points(Typography.headingSpaceBefore))
            writer.attribute("fo", "margin-bottom", OdtNamespaces.fo, OdtFormat.points(Typography.headingSpaceAfter))
            // Like keepNext in DOCX: a heading never stands alone at the end of a page.
            writer.attribute("fo", "keep-with-next", OdtNamespaces.fo, "always")
            writer.endElement()
            writer.startElement("style", "text-properties", OdtNamespaces.style)
            writer.attribute("fo", "font-weight", OdtNamespaces.fo, "bold")
            writer.attribute(
                "fo", "font-size", OdtNamespaces.fo,
                OdtFormat.points(Typography.headingSize(HeadingLevel(rawValue: level)!)))
            writer.endElement()
            writer.endElement()
        }
    }

    private static func writeSectionStyle(_ writer: XmlWriter, _ index: Int, _ section: Section) {
        writer.startElement("style", "style", OdtNamespaces.style)
        writer.attribute("style", "name", OdtNamespaces.style, OdtSectionNames.sectionStyle(index))
        writer.attribute("style", "family", OdtNamespaces.style, "section")
        writer.startElement("style", "section-properties", OdtNamespaces.style)
        if let columns = section.textColumns, columns > 1 {
            writer.startElement("style", "columns", OdtNamespaces.style)
            writer.attribute("fo", "column-count", OdtNamespaces.fo, String(columns))
            writer.attribute("fo", "column-gap", OdtNamespaces.fo, "0.5cm")
            writer.endElement()
        }
        writer.endElement()
        writer.endElement()
    }

    private static func writePageLayout(
        _ writer: XmlWriter, _ index: Int, _ section: Section, _ defaults: DocumentDefaults
    ) {
        let landscape = section.orientation == .landscape
        let width = landscape ? section.pageSize.height : section.pageSize.width
        let height = landscape ? section.pageSize.width : section.pageSize.height

        writer.startElement("style", "page-layout", OdtNamespaces.style)
        writer.attribute("style", "name", OdtNamespaces.style, OdtSectionNames.pageLayout(index))
        writer.startElement("style", "page-layout-properties", OdtNamespaces.style)
        writer.attribute("fo", "page-width", OdtNamespaces.fo, OdtFormat.points(width))
        writer.attribute("fo", "page-height", OdtNamespaces.fo, OdtFormat.points(height))
        // As in DOCX, a header/footer lies within the page margin, at the
        // distance Typography.HeaderFooterDistance from the sheet edge. In ODT
        // it counts towards the type area; the page margin is therefore reduced
        // to this distance and the rest is added to the area so that the body
        // still begins at the page margin.
        let header = bandLayout(section.header ?? section.firstHeader ?? section.evenHeader, section.margins.top, section.headerDistance, defaults, isFooter: false)
        let footer = bandLayout(section.footer ?? section.firstFooter ?? section.evenFooter, section.margins.bottom, section.footerDistance, defaults, isFooter: true)
        writer.attribute("fo", "margin-top", OdtNamespaces.fo, OdtFormat.points(header?.pageMargin ?? section.margins.top))
        writer.attribute("fo", "margin-bottom", OdtNamespaces.fo, OdtFormat.points(footer?.pageMargin ?? section.margins.bottom))
        writer.attribute("fo", "margin-left", OdtNamespaces.fo, OdtFormat.points(section.margins.left))
        writer.attribute("fo", "margin-right", OdtNamespaces.fo, OdtFormat.points(section.margins.right))
        if let borders = section.pageBorders, !borders.isEmpty {
            for (side, border) in [("border-top", borders.top), ("border-bottom", borders.bottom),
                                   ("border-left", borders.left), ("border-right", borders.right)] {
                if let value = OdtAutomaticStyles.borderText(border) {
                    writer.attribute("fo", side, OdtNamespaces.fo, value)
                }
            }
        }
        writer.endElement()

        if let headerLayout = header {
            writeBandStyle(writer, "header-style", headerLayout, "margin-bottom")
        }
        if let footerLayout = footer {
            writeBandStyle(writer, "footer-style", footerLayout, "margin-top")
        }

        writer.endElement()
    }

    /// Page margin, minimum height and body spacing of an area.
    private struct BandMetrics {
        let pageMargin: Length
        let minHeight: Length
        let spacing: Length
    }

    /// Reproduces Word's rule: the body begins at max(page margin, distance +
    /// height of the area). The header fills the whole rest of the page margin
    /// as a minimum height; its content sits at the top. The footer has one line
    /// of minimum height and the rest as fixed spacing.
    private static func bandLayout(
        _ band: HeaderFooter?, _ margin: Length, _ distance: Length?, _ defaults: DocumentDefaults, isFooter: Bool
    ) -> BandMetrics? {
        guard band != nil else { return nil }
        let pageMargin = min((distance ?? Typography.headerFooterDistance).points, margin.points)
        let available = margin.points - pageMargin
        let minHeight = isFooter
            ? min(defaults.fontSize.points * Typography.lineHeightFactor, available)
            : available
        return BandMetrics(
            pageMargin: Length.unchecked(pageMargin),
            minHeight: Length.unchecked(minHeight),
            spacing: Length.unchecked(available - minHeight))
    }

    private static func writeBandStyle(
        _ writer: XmlWriter, _ localName: String, _ metrics: BandMetrics, _ spacingAttribute: String
    ) {
        writer.startElement("style", localName, OdtNamespaces.style)
        writer.startElement("style", "header-footer-properties", OdtNamespaces.style)
        writer.attribute("fo", "min-height", OdtNamespaces.fo, OdtFormat.points(metrics.minHeight))
        writer.attribute("fo", spacingAttribute, OdtNamespaces.fo, OdtFormat.points(metrics.spacing))
        // Without explicit spacing, LibreOffice actually reserves the spacing.
        writer.attribute("style", "dynamic-spacing", OdtNamespaces.style, "false")
        writer.endElement()
        writer.endElement()
    }

    /// The general header or footer of a section that has none: hidden, with the paragraph LibreOffice needs to keep the others.
    private static func writeHiddenBand(_ writer: XmlWriter, _ localName: String) {
        writer.startElement("style", localName, OdtNamespaces.style)
        writer.attribute("style", "display", OdtNamespaces.style, "false")
        writer.startElement("text", "p", OdtNamespaces.text)
        writer.endElement()
        writer.endElement()
    }

    private static func writeMasterPage(
        _ writer: XmlWriter,
        _ index: Int,
        _ section: Section,
        _ bandStyles: OdtContentWriter.BandStyles,
        _ images: [ObjectIdentifier: OdtImageResource],
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ state: OdtBlockState
    ) throws {
        writer.startElement("style", "master-page", OdtNamespaces.style)
        writer.attribute("style", "name", OdtNamespaces.style, OdtSectionNames.masterPage(index))
        writer.attribute("style", "page-layout-name", OdtNamespaces.style, OdtSectionNames.pageLayout(index))

        // The bands of the first and the left pages are only allowed after the general one; LibreOffice drops them without it.
        if let header = section.header {
            try OdtContentWriter.writeBand(writer, "header", header, section, bandStyles, images, xmlBehavior, state)
        } else if section.evenHeader != nil || section.firstHeader != nil {
            writeHiddenBand(writer, "header")
        }
        if let header = section.evenHeader {
            try OdtContentWriter.writeBand(writer, "header-left", header, section, bandStyles, images, xmlBehavior, state)
        }
        if let header = section.firstHeader {
            try OdtContentWriter.writeBand(writer, "header-first", header, section, bandStyles, images, xmlBehavior, state)
        }
        if let footer = section.footer {
            try OdtContentWriter.writeBand(writer, "footer", footer, section, bandStyles, images, xmlBehavior, state)
        } else if section.evenFooter != nil || section.firstFooter != nil {
            writeHiddenBand(writer, "footer")
        }
        if let footer = section.evenFooter {
            try OdtContentWriter.writeBand(writer, "footer-left", footer, section, bandStyles, images, xmlBehavior, state)
        }
        if let footer = section.firstFooter {
            try OdtContentWriter.writeBand(writer, "footer-first", footer, section, bandStyles, images, xmlBehavior, state)
        }

        writer.endElement()
    }

    /// Adds `fo:hyphenate="true"` to the paragraph default style of an adopted `styles.xml`. A
    /// missing default style is created so the option also reaches a template or a source package
    /// with a minimal styles part.
    static func ensureHyphenation(_ styles: TemplateXmlElement) {
        let style = OdtNamespaces.style
        let defaultStyle: TemplateXmlElement
        if let existing = styles.descendants(style, "default-style").first(where: { $0.attribute(style, "family") == "paragraph" }) {
            defaultStyle = existing
        } else {
            defaultStyle = TemplateXmlElement(name: XmlName(namespace: style, localName: "default-style", prefix: "style"))
            defaultStyle.setAttribute(style, "family", "paragraph")
            (styles.descendants(OdtNamespaces.office, "styles").first ?? styles).insertChild(defaultStyle, at: 0)
        }
        let properties: TemplateXmlElement
        if let existing = defaultStyle.element(style, "paragraph-properties") {
            properties = existing
        } else {
            properties = TemplateXmlElement(name: XmlName(namespace: style, localName: "paragraph-properties", prefix: "style"))
            defaultStyle.insertChild(properties, at: 0)
        }
        properties.setAttribute(OdtNamespaces.fo, "hyphenate", "true")
    }
}
