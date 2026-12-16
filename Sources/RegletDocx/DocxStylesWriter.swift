import RegletCore

/// Writes `word/styles.xml`: document defaults, the `Normal`/heading styles,
/// note styles, table styles and the named character and paragraph styles.
enum DocxStylesWriter {
    static func writeStyles(
        _ writer: XmlWriter,
        _ defaults: DocumentDefaults,
        _ language: String?,
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ tableStyles: [TableStyle],
        _ namedStyles: [ParagraphStyle],
        _ characterStyles: [CharacterStyle]
    ) throws {
        writer.startElement("w", "styles", DocxConstants.wordprocessingML)

        try writeDocDefaults(writer, defaults, language, xmlBehavior)

        // A style of the model replaces the built-in one of the same id: an id can exist only once.
        let ownIds = Set(namedStyles.compactMap { $0.styleName.flatMap { $0.isEmpty ? nil : DocxStyleNames.id($0) } }
            + characterStyles.map { DocxStyleNames.id($0.name) })

        if !ownIds.contains("Normal") {
            writer.startElement("w", "style", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "type", "paragraph")
            DocxXml.wAttribute(writer, "default", "1")
            DocxXml.wAttribute(writer, "styleId", "Normal")
            writeStyleName(writer, "Normal")
            writer.endElement()
        }

        for level in 1...6 where !ownIds.contains("Heading\(level)") {
            writeHeadingStyle(writer, level)
        }

        writeNoteStyles(writer, ownIds)

        for tableStyle in tableStyles {
            writeTableStyle(writer, tableStyle)
        }

        // (two model names can give one Word id, as LibreOffice's "Text body" and a Word "BodyText": the first is written)
        var writtenIds = Set<String>()
        for characterStyle in characterStyles where writtenIds.insert(DocxStyleNames.id(characterStyle.name)).inserted {
            try writeCharacterStyle(writer, characterStyle, xmlBehavior)
        }

        for namedStyle in namedStyles {
            guard let styleName = namedStyle.styleName, !styleName.isEmpty,
                  writtenIds.insert(DocxStyleNames.id(styleName)).inserted else { continue }
            let styleId = DocxStyleNames.id(styleName)
            writer.startElement("w", "style", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "type", "paragraph")
            if styleId == "Normal" {
                DocxXml.wAttribute(writer, "default", "1")
            }
            DocxXml.wAttribute(writer, "styleId", styleId)
            // Word recognizes a heading style by this name, which carries its outline level.
            let scalars = Array(styleId.unicodeScalars)
            let isHeading = scalars.count == 8 && styleId.hasPrefix("Heading")
                && ("1"..."6").contains(scalars[7])
            writeStyleName(writer, isHeading ? "heading \(scalars[7])" : DocxStyleNames.name(styleName))
            writeStyleLink(writer, namedStyle.linkedStyleName.map(DocxStyleNames.id))
            try DocxContentWriter.writeParagraphProperties(writer, namedStyle.with(styleName: nil))
            try writeRunFormat(writer, RunFormat.of(namedStyle), xmlBehavior)
            writer.endElement()
        }

        writer.endElement()
    }

    /// Writes a named character style (a reusable set of run formatting).
    private static func writeCharacterStyle(
        _ writer: XmlWriter, _ style: CharacterStyle, _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        writer.startElement("w", "style", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "type", "character")
        DocxXml.wAttribute(writer, "styleId", DocxStyleNames.id(style.name))
        writeStyleName(writer, DocxStyleNames.name(style.name))
        writeStyleLink(writer, style.linkedStyleName.map(DocxStyleNames.id))
        try writeRunFormat(writer, RunFormat.of(style), xmlBehavior)
        writer.endElement()
    }

    /// The `w:rPr` of a style, omitted when the style formats no run property.
    private static func writeRunFormat(
        _ writer: XmlWriter, _ format: RunFormat, _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        guard !format.isEmpty else { return }
        writer.startElement("w", "rPr", DocxConstants.wordprocessingML)
        try DocxContentWriter.writeRunFormat(writer, format, xmlBehavior)
        writer.endElement()
    }

    private static func writeStyleLink(_ writer: XmlWriter, _ name: String?) {
        if let name, !name.isEmpty { DocxXml.val(writer, "link", name) }
    }

    static func writeTableStyle(_ writer: XmlWriter, _ style: TableStyle) {
        writer.startElement("w", "style", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "type", "table")
        DocxXml.wAttribute(writer, "styleId", style.name)
        writeStyleName(writer, style.name)

        writer.startElement("w", "tblPr", DocxConstants.wordprocessingML)
        DocxTableWriter.writeTableBorders(writer, style.border)
        DocxTableWriter.writeTableCellMargins(
            writer, "tblCellMar",
            (style.cellPadding ?? Typography.tableCellPaddingHorizontal, style.cellPadding ?? Typography.tableCellPaddingVertical))
        writer.endElement()

        writeTableStyleConditional(writer, "firstRow", style.headerBackground, style.headerRow)
        writeTableStyleConditional(writer, "band1Horz", style.bandBackground, style.bandRow)
        writeTableStyleConditional(writer, "lastRow", style.lastRowBackground, style.lastRow)
        writeTableStyleConditional(writer, "firstCol", style.firstColumnBackground, style.firstColumn)
        writeTableStyleConditional(writer, "lastCol", style.lastColumnBackground, style.lastColumn)

        writer.endElement()
    }

    private static func writeTableStyleConditional(
        _ writer: XmlWriter, _ type: String, _ background: Color?, _ area: TableStyleArea?
    ) {
        guard background != nil || area != nil else { return }
        writer.startElement("w", "tblStylePr", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "type", type)
        if let area, area.bold != nil || area.italic != nil || area.textColor != nil {
            writer.startElement("w", "rPr", DocxConstants.wordprocessingML)
            if area.bold == true { DocxXml.empty(writer, "b") }
            if area.italic == true { DocxXml.empty(writer, "i") }
            if let color = area.textColor { DocxXml.val(writer, "color", DocxXml.hexColor(color)) }
            writer.endElement()
        }
        if background != nil || area?.border != nil {
            writer.startElement("w", "tcPr", DocxConstants.wordprocessingML)
            if let border = area?.border {
                writer.startElement("w", "tcBorders", DocxConstants.wordprocessingML)
                for side in ["top", "left", "bottom", "right"] {
                    DocxTableWriter.writeCellBorder(writer, side, border)
                }
                writer.endElement()
            }
            if let background {
                writer.startElement("w", "shd", DocxConstants.wordprocessingML)
                DocxXml.wAttribute(writer, "val", "clear")
                DocxXml.wAttribute(writer, "color", "auto")
                DocxXml.wAttribute(writer, "fill", DocxXml.hexColor(background))
                writer.endElement()
            }
            writer.endElement()
        }
        writer.endElement()
    }

    private static func writeNoteStyles(_ writer: XmlWriter, _ ownIds: Set<String>) {
        for id in ["FootnoteReference", "EndnoteReference"] where !ownIds.contains(id) {
            writeNoteCharacterStyle(writer, id)
        }
        for id in ["FootnoteText", "EndnoteText"] where !ownIds.contains(id) {
            writeNoteParagraphStyle(writer, id)
        }
    }

    private static func writeNoteCharacterStyle(_ writer: XmlWriter, _ styleId: String) {
        writer.startElement("w", "style", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "type", "character")
        DocxXml.wAttribute(writer, "styleId", styleId)
        writeStyleName(writer, styleId)
        writer.startElement("w", "rPr", DocxConstants.wordprocessingML)
        DocxXml.val(writer, "vertAlign", "superscript")
        writer.endElement()
        writer.endElement()
    }

    private static func writeNoteParagraphStyle(_ writer: XmlWriter, _ styleId: String) {
        writer.startElement("w", "style", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "type", "paragraph")
        DocxXml.wAttribute(writer, "styleId", styleId)
        writeStyleName(writer, styleId)
        writer.startElement("w", "pPr", DocxConstants.wordprocessingML)
        writer.startElement("w", "spacing", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "after", "0")
        writer.endElement()
        writer.endElement()
        writer.endElement()
    }

    private static func writeDocDefaults(
        _ writer: XmlWriter, _ defaults: DocumentDefaults, _ language: String?,
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        let size = String(DocxXml.halfPoints(defaults.fontSize))

        writer.startElement("w", "docDefaults", DocxConstants.wordprocessingML)

        writer.startElement("w", "rPrDefault", DocxConstants.wordprocessingML)
        writer.startElement("w", "rPr", DocxConstants.wordprocessingML)
        DocxContentWriter.writeFonts(
            writer, try XmlText.clean(FontFamilies.resolve(defaults.fontFamily).name, xmlBehavior),
            eastAsian: try defaults.eastAsianFontFamily.map { try XmlText.clean($0, xmlBehavior) })
        if defaults.textColor != .black {
            DocxXml.val(writer, "color", DocxXml.hexColor(defaults.textColor))
        }
        DocxXml.val(writer, "sz", size)
        DocxXml.val(writer, "szCs", size)
        if let language, !language.isEmpty {
            // Language markup at the document level (screen readers, hyphenation).
            writer.startElement("w", "lang", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "val", language)
            DocxXml.wAttribute(writer, "eastAsia", language)
            DocxXml.wAttribute(writer, "bidi", language)
            writer.endElement()
        }
        writer.endElement()
        writer.endElement()

        writer.startElement("w", "pPrDefault", DocxConstants.wordprocessingML)
        var paragraphDefaults = defaults.paragraphStyle.with(styleName: nil)
        if paragraphDefaults.spaceAfter == nil {
            paragraphDefaults = try paragraphDefaults.with(spaceAfter: Typography.paragraphSpaceAfter)
        }
        if paragraphDefaults.lineSpacing == nil {
            paragraphDefaults = paragraphDefaults.with(lineSpacing: try .multiple(1))
        }
        try DocxContentWriter.writeParagraphProperties(writer, paragraphDefaults)
        writer.endElement()

        writer.endElement()
    }

    private static func writeHeadingStyle(_ writer: XmlWriter, _ level: Int) {
        let size = String(DocxXml.halfPoints(Typography.headingSize(HeadingLevel(rawValue: level)!)))

        writer.startElement("w", "style", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "type", "paragraph")
        DocxXml.wAttribute(writer, "styleId", "Heading\(level)")
        writeStyleName(writer, "heading \(level)")

        writer.startElement("w", "basedOn", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "val", "Normal")
        writer.endElement()
        writer.startElement("w", "next", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "val", "Normal")
        writer.endElement()

        writer.startElement("w", "pPr", DocxConstants.wordprocessingML)
        writer.startElement("w", "keepNext", DocxConstants.wordprocessingML)
        writer.endElement()
        writer.startElement("w", "spacing", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "before", DocxXml.twips(Typography.headingSpaceBefore))
        DocxXml.wAttribute(writer, "after", DocxXml.twips(Typography.headingSpaceAfter))
        writer.endElement()
        writer.startElement("w", "outlineLvl", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "val", String(level - 1))
        writer.endElement()
        writer.endElement()

        writer.startElement("w", "rPr", DocxConstants.wordprocessingML)
        writer.element("w", "b", DocxConstants.wordprocessingML, "")
        DocxXml.val(writer, "sz", size)
        DocxXml.val(writer, "szCs", size)
        writer.endElement()

        writer.endElement()
    }

    static func writeStyleName(_ writer: XmlWriter, _ name: String) {
        DocxXml.val(writer, "name", name)
    }
}
