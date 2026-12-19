import Foundation
import RegletCore
import RegletXml

/// Reads an ODT package (subset) into the content model: paragraphs,
/// headings, text with formatting, lists (also nested), tables, page number
/// fields, sections (page/margins/orientation) and metadata from meta.xml.
/// Layout is not preserved; unmappable content (e.g. images, tables in
/// headers/footers) is reported instead of being swallowed.
public enum OdtDocumentReader {
    private static let office = OdtNamespaces.office
    private static let text = OdtNamespaces.text
    private static let table = OdtNamespaces.table
    private static let style = OdtNamespaces.style
    private static let fo = OdtNamespaces.fo
    private static let dc = OdtNamespaces.dublinCore
    private static let meta = OdtNamespaces.meta
    private static let draw = OdtNamespaces.draw
    private static let svg = OdtNamespaces.svg
    private static let xlink = OdtNamespaces.xlink

    private static func name(_ namespace: String, _ localName: String) -> XmlName {
        XmlName(namespace: namespace, localName: localName)
    }

    private static let textP = name(text, "p")
    private static let textH = name(text, "h")
    private static let textList = name(text, "list")
    private static let textSection = name(text, "section")
    private static let drawFrame = name(draw, "frame")
    private static let drawGroup = name(draw, "g")

    /// Reads an ODT from the bytes into the content model.
    /// - Throws: `RegletError.validation` if the package is malformed.
    public static func read(
        _ input: [UInt8], password: String? = nil, isCancelled: () -> Bool = { false }
    ) throws -> ReadResult {
        try ReaderGuard.run("ODT") {
            // OF-E05: an encrypted package is decrypted to a plain one first, so the rest of the reader
            // and the preserved source see a plain ODT.
            let input = try OdtEncryption.tryDecryptPackage(input, password: password) ?? input
            let zip = try ZipReader(input)
            let warnings = Warnings()
            // ODF's paragraph indent replaces the list level's; the model's adds to it (ListIndents).
            let document = try ListIndents.relative(parse(
                zip, warnings, sourcePackage: input, isCancelled: isCancelled))
            SourcePreservation.markPristine(document)
            return ReadResult(document: document, warnings: warnings.items)
        }
    }

    private static func parse(
        _ zip: ZipReader,
        _ warnings: Warnings,
        sourcePackage: [UInt8],
        isCancelled: () -> Bool
    ) throws -> PortableDocument {
        var metadata: DocumentMetadata
        do {
            metadata = try readMetadata(zip)
        } catch is XmlError {
            // LibreOffice opens a document whose meta.xml is damaged; only the properties are lost.
            warnings.warn("ODT: meta.xml is damaged; the document properties are not read.")
            metadata = DocumentMetadata()
        }
        guard let content = try readXml(zip, "content.xml") ?? emptyContent(zip, warnings) else {
            throw RegletError.validation("The ODT package contains no content.xml.")
        }
        metadata = DocumentMetadata(
            title: metadata.title, author: metadata.author, subject: metadata.subject,
            keywords: metadata.keywords, language: metadata.language,
            created: metadata.created, customProperties: metadata.customProperties,
            variables: readUserFields(content))
        let styles = try readXml(zip, "styles.xml")

        let paragraphDefaults = try OdtStyleReading.readDefaultParagraphFormat(styles)
        let documentDefaults = try OdtStyleReading.readDocumentDefaults(
            styles, paragraphStyle: try paragraphDefaults.toStyle())
        let characterStyles = try OdtStyleReading.readNamedCharacterStyles(styles, documentDefaults.fontSize)
        let runDefaults = OdtStyleReading.readDefaultRunProperties(styles)
        let paragraphStyles = try OdtStyleReading.readParagraphStyles(content, styles)
        let paragraphRunFormats = try OdtStyleReading.readParagraphRunFormats(
            paragraphStyles, runDefaults, documentDefaults.fontSize)
        let namedStyles = try OdtStyleReading.readNamedStyles(styles, paragraphStyles, paragraphRunFormats)
        let pageLayouts = readPageLayouts(styles)
        let masterPages = readMasterPages(styles)
        let paragraphRunDefault = try runDefaults.map {
            OdtStyleReading.runOf(try OdtStyleReading.readCharacterStyle("default", $0, documentDefaults.fontSize), nil)
        } ?? TextRun(text: "")
        let listNames = ListNames(try readListDefinitions(content, styles))
        let tableBreaks = readTableBreaks(content, styles)
        // Headers and footers live in styles.xml and only see its styles (automatic: nil).
        func makeContext(_ textStyles: [String: OdtStyleReading.TextStyle], _ automatic: XmlElement?) throws -> ReadContext {
            ReadContext(
                zip: zip,
                paragraphStyles: paragraphStyles,
                textStyles: textStyles,
                listNames: listNames,
                tableBreaks: tableBreaks,
                cellStyles: readCellStyles(automatic, styles, warnings),
                tables: TableStyles(
                    columns: readColumnStyles(automatic, styles, warnings),
                    rows: readRowStyles(automatic, styles, warnings),
                    tables: try readTableStyles(automatic, styles, warnings)),
                graphicStyles: readGraphicStyles(automatic, styles, warnings),
                warnings: warnings,
                paragraphDefaults: paragraphDefaults,
                defaultFontSize: documentDefaults.fontSize,
                paragraphRunFormats: paragraphRunFormats,
                namedStyleNames: Set(namedStyles.compactMap(\.styleName)),
                paragraphRunDefault: paragraphRunDefault)
        }
        let context = try makeContext(OdtStyleReading.readTextStyles(content, characterStyles), content)
        context.controls = OdtForms.readControls(content)
        context.shapeDefaults = styles?.descendants(style, "default-style").first { $0.attribute(style, "family") == "graphic" }?
            .firstElement(style, "graphic-properties")
        context.bookmarkNames = bookmarkNamesOf(content)
        context.datePictures = OdtDates.read(content, styles)
        context.comments = OdtComments.read(content, warn: { warnings.warn($0) })
        context.revisions = OdtRevisions.read(content)
        // Headers and footers live in styles.xml with their own automatic styles.
        let bandContext = try styles.map { styles in
            try makeContext(OdtStyleReading.readTextStyles(
                styles.firstElement(office, "automatic-styles")
                    ?? XmlElement(name: XmlName(namespace: office, localName: "automatic-styles")),
                characterStyles), nil)
        } ?? context
        // As .NET's `context with`: the bands see the date styles and the bookmarks of the package too.
        bandContext.datePictures = context.datePictures
        bandContext.bookmarkNames = context.bookmarkNames
        bandContext.shapeDefaults = context.shapeDefaults
        let masterPageBands = try readMasterPageBands(styles, bandContext, pageLayouts)

        let sections = try readSections(
            content, context, pageLayouts, masterPages, masterPageBands, isCancelled)
        return try PortableDocument(
            metadata, sections: sections,
            defaults: documentDefaults,
            styles: namedStyles,
            characterStyles: characterStyles,
            numbering: listNames.numbering,
            sourcePackage: sourcePackage,
            sourceHasUnmodelledContent: !warnings.items.isEmpty,
            sourceUnmodelledWarnings: warnings.items.map(\.message))
            .with(sourceStyles: namedStyles)
            .with(odfStyleNames: true)
    }

    // MARK: - Metadata

    private static func readMetadata(_ zip: ZipReader) throws -> DocumentMetadata {
        guard let meta = try readXml(zip, "meta.xml") else {
            return DocumentMetadata()
        }

        var keywords: [String]?
        let keywordList = meta.descendants()
            .filter { $0.name == name(self.meta, "keyword") }
            .map { $0.allText }
            .filter { !$0.isEmpty }
        if !keywordList.isEmpty { keywords = keywordList }

        var created: Date?
        if let raw = meta.descendants().first(where: {
            $0.name == name(self.meta, "creation-date")
        })?.allText, let parsed = parseDate(raw) {
            created = parsed
        }

        return DocumentMetadata(
            title: firstValue(meta, dc, "title"),
            author: firstValue(meta, dc, "creator"),
            subject: firstValue(meta, dc, "subject"),
            keywords: keywords,
            language: firstValue(meta, dc, "language"),
            created: created)
    }

    /// The declared user fields (`text:user-field-decl`) as document variables;
    /// a string field carries `office:string-value`, other types `office:value`.
    private static func readUserFields(_ content: XmlElement) -> [String: String]? {
        var variables: [String: String]?
        for declaration in content.descendants() where declaration.name == name(text, "user-field-decl") {
            if let variableName = declaration.attribute(text, "name"), !variableName.isEmpty {
                let value = declaration.attribute(office, "string-value")
                    ?? declaration.attribute(office, "value")
                    ?? ""
                if variables == nil { variables = [:] }
                if variables![variableName] == nil { variables![variableName] = value }
            }
        }
        return variables
    }

    private static func firstValue(_ root: XmlElement, _ namespace: String, _ localName: String) -> String? {
        let value = root.descendants().first { $0.name == name(namespace, localName) }?.allText
        return (value ?? "").isEmpty ? nil : value
    }

    // MARK: - Styles

    /// The list styles of the package as numbering definitions, one per `text:list-style`:
    /// every `text:list-level-style-*` becomes the level with its number; kind, number format,
    /// start value, color and weight come from the level style. Lists that use the same style
    /// therefore share one definition (OF-B01). Foreign files name their styles freely
    /// (LibreOffice: "L1"), so the name alone says nothing about bullet or number.
    private static func readListDefinitions(
        _ content: XmlElement, _ styles: XmlElement?
    ) throws -> [String: NumberingDefinition] {
        var result: [String: NumberingDefinition] = [:]
        var used = Set<String>()
        for root in [styles, content] {
            guard let root else { continue }
            for listStyle in root.descendants() where listStyle.name == name(text, "list-style") {
                guard let styleName = listStyle.attribute(style, "name") else { continue }
                let levels = readListLevels(listStyle)
                if levels.isEmpty { continue }

                // The style name is the definition name, so the model keeps the identity of the
                // source; a name ODF allows but the model does not is replaced.
                let definitionName = NumberingDefinition.isNcName(styleName) && used.insert(styleName).inserted
                    ? styleName : nextDefinitionName(&used)
                result[styleName] = try NumberingDefinition(name: definitionName, levels: levels)
            }
        }
        return result
    }

    /// The levels of a `text:list-style`, level 1 first, without gaps.
    private static func suffixOf(_ value: String?) -> ListSuffix {
        value == "space" ? .space : value == "nothing" ? .nothing : .tab
    }

    private static func readListLevels(_ listStyle: XmlElement) -> [NumberingLevel] {
        var byLevel: [Int: NumberingLevel] = [:]
        for level in listStyle.elements {
            let isBullet = level.name == name(text, "list-level-style-bullet")
            guard isBullet || level.name == name(text, "list-level-style-number") else { continue }
            let levelText = level.attribute(text, "level")
            let number = levelText == nil ? 1 : asciiNumber(levelText) ?? 0
            // A level the model has no room for (LibreOffice writes ten) is left out; it must not replace level 1.
            guard (1...NumberingDefinition.maxLevels).contains(number) else { continue }
            let properties = level.firstElement(style, "text-properties")
            let start = asciiNumber(level.attribute(text, "start-value")).flatMap { $0 >= 1 ? $0 : nil } ?? 1
            var (left, firstLine) = levelIndents(level.firstElement(style, "list-level-properties"))
            if ListIndents.areDefault(left?.points, firstLine?.points, number - 1) {
                (left, firstLine) = (nil, nil)
            }
            let font = properties?.attribute(style, "font-name")
                ?? properties?.attribute(fo, "font-family")?.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            byLevel[number] = try! NumberingLevel(
                kind: isBullet ? .bullet : .number,
                format: numberFormatOf(level.attribute(style, "num-format")),
                start: start,
                numberColor: properties?.attribute(fo, "color").flatMap { try? Color(hex: $0) },
                numberBold: OdtStyleReading.isBold(properties?.attribute(fo, "font-weight") ?? ""),
                suffix: Self.suffixOf(level.firstElement(style, "list-level-properties")?.firstElement(style, "list-level-label-alignment")?.attribute(text, "label-followed-by")),
                label: isBullet
                    ? ListNumbers.bulletOrNull(level.attribute(text, "bullet-char"), font, number - 1)
                    : ListNumbers.patternOrNull(labelPattern(level, number), number - 1),
                legalNumbering: !isBullet && level.attribute(OdtNamespaces.libreOffice, "is-legal") == "true",
                leftIndent: left,
                firstLineIndent: firstLine)
        }
        guard let firstKey = byLevel.keys.min() else { return [] }

        // A level without a style of its own repeats the one before it; levels before the first
        // defined one repeat the first (the model keeps nine levels without gaps).
        var current = byLevel[firstKey]!
        return (1...NumberingDefinition.maxLevels).map { number in
            if let level = byLevel[number] { current = level }
            return current
        }
    }

    /// The label of a numbered ODT level as the model's pattern: num-prefix, the numbers of the display-levels last
    /// levels joined by dots, num-suffix ("Section " 2 levels "" is "Section %1.%2").
    private static func labelPattern(_ level: XmlElement, _ number: Int) -> String {
        let around = (level.attribute(style, "num-prefix") ?? "") + (level.attribute(style, "num-suffix") ?? "")
        // An empty format shows no number, only the text around it.
        if !around.isEmpty, (level.attribute(style, "num-format") ?? "").isEmpty { return around }
        // LibreOffice keeps the whole pattern ("%1%/%2%"); one with levels past 9 or a literal % falls back to the attributes.
        if let listFormat = level.attribute(OdtNamespaces.libreOffice, "num-list-format"),
           !listFormat.replacingOccurrences(of: "%[1-9]%", with: "", options: .regularExpression).contains("%") {
            return listFormat.replacingOccurrences(of: "%([1-9])%", with: "%$1", options: .regularExpression)
        }
        let shown = asciiNumber(level.attribute(text, "display-levels")).map { min(max($0, 1), number) } ?? 1
        let numbers = (number - shown + 1...number).map { "%" + String($0) }.joined(separator: ".")
        return (level.attribute(style, "num-prefix") ?? "") + numbers + (level.attribute(style, "num-suffix") ?? "")
    }

    /// The text indent and the first-line indent of a list level (`style:list-level-properties`): in the
    /// label-alignment mode LibreOffice writes, `fo:margin-left` and `fo:text-indent` of
    /// `style:list-level-label-alignment`; in the older mode the label starts at `text:space-before` and the text
    /// `text:min-label-width` after it. Nil for what the level does not set.
    private static func levelIndents(_ properties: XmlElement?) -> (left: Length?, firstLine: Length?) {
        guard let properties else { return (nil, nil) }
        if properties.attribute(text, "list-level-position-and-space-mode") == "label-alignment" {
            let alignment = properties.firstElement(style, "list-level-label-alignment")
            return (OdtStyleReading.parseLength(alignment?.attribute(fo, "margin-left")),
                    OdtStyleReading.parseLength(alignment?.attribute(fo, "text-indent")))
        }
        let before = OdtStyleReading.parseLength(properties.attribute(text, "space-before"))
        let width = OdtStyleReading.parseLength(properties.attribute(text, "min-label-width"))
        if before == nil && width == nil { return (nil, nil) }
        return (try? Length(points: (before?.points ?? 0) + (width?.points ?? 0)), .unchecked(-(width?.points ?? 0)))
    }

    /// A non-negative decimal number without sign or spaces (.NET `NumberStyles.None`).
    private static func asciiNumber(_ value: String?) -> Int? {
        guard let value, !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int32(value).map(Int.init)
    }

    /// A definition name that is free and a valid NCName.
    private static func nextDefinitionName(_ used: inout Set<String>) -> String {
        var index = 1
        while !used.insert("Numbering\(index)").inserted { index += 1 }
        return "Numbering\(index)"
    }

    /// The number format of a list level (ODF uses the XSL-FO values).
    private static func numberFormatOf(_ value: String?) -> ListNumberFormat {
        switch value {
        case "i": return .lowerRoman
        case "I": return .upperRoman
        case "a": return .lowerLetter
        case "A": return .upperLetter
        case "01, 02, 03, ...": return .decimalZero
        default: return .decimal
        }
    }

    /// The numbering definitions collected while reading, shared by the body and the bands.
    private final class ListNames {
        let definitions: [String: NumberingDefinition]
        private(set) var numbering: [NumberingDefinition] = []
        private var names: [String: String] = [:]

        init(_ definitions: [String: NumberingDefinition]) { self.definitions = definitions }

        /// The name of the numbering definition of a list style with the given start value of its
        /// first item; the definition is created once, so all lists that use the style share it
        /// (OF-B01). A start value that differs from the style needs a definition of its own,
        /// because the model keeps the start value on the level.
        func name(_ styleName: String, _ start: Int, level: Int) throws -> String {
            let template = try definitions[styleName] ?? NumberingDefinition(
                name: "ListFallback",
                levels: [NumberingLevel(kind: styleName.contains("Bullet") ? .bullet : .number)])
            // The style as it is has one name for all its levels; only another start value belongs to a level.
            let asItIs = start == template.levels[level].start
            let key = asItIs ? styleName : "\(level)\u{0}\(start)\u{0}\(styleName)"
            if let existing = names[key] { return existing }

            let definition: NumberingDefinition
            if asItIs {
                definition = try NumberingDefinition(name: uniqueName(template.name), levels: template.levels)
            } else {
                var levels = template.levels
                let own = levels[level]
                levels[level] = try NumberingLevel(
                    kind: own.kind, format: own.format, start: start,
                    numberColor: own.numberColor, numberBold: own.numberBold, suffix: own.suffix,
                    label: own.label, legalNumbering: own.legalNumbering,
                    leftIndent: own.leftIndent, firstLineIndent: own.firstLineIndent)
                definition = try NumberingDefinition(name: uniqueName(template.name + "_\(start)"), levels: levels)
            }
            numbering.append(definition)
            names[key] = definition.name
            return definition.name
        }

        /// A definition name that is free in this document and a valid NCName.
        private func uniqueName(_ name: String) -> String {
            if NumberingDefinition.isNcName(name), !numbering.contains(where: { $0.name == name }) {
                return name
            }
            var index = 1
            while numbering.contains(where: { $0.name == "\(name)_\(index)" }) { index += 1 }
            return "\(name)_\(index)"
        }
    }

    /// Page layouts (pm1 …) from styles.xml, in document order (the first is
    /// the fallback for sections without their own break, like .NET's
    /// insertion-ordered `Dictionary.Values.First()`).
    /// Whether an element of the body carries content (instead of, e.g.,
    /// variable declarations).
    private static func isContent(_ element: XmlElement) -> Bool {
        element.name == textP || element.name == textH || element.name == textList
            || element.name == name(table, "table") || isDrawing(element)
            || element.name == name(text, "table-of-content")
            || (element.name.namespace == text && otherIndexes.contains(element.name.localName))
    }

    private static func readPageLayouts(_ styles: XmlElement?) -> [(name: String, props: SectionProps)] {
        var result: [(name: String, props: SectionProps)] = []
        guard let styles else { return result }

        for layout in styles.descendants() where layout.name == name(style, "page-layout") {
            guard let name = layout.attribute(style, "name"),
                  let props = layout.descendants().first(where: {
                      $0.name == OdtDocumentReader.name(style, "page-layout-properties")
                  }) else {
                continue
            }

            // LibreOffice writes lengths in cm or in; negative or missing
            // values fall back.
            var width = points(props.attribute(fo, "page-width"), fallback: PageSize.a4.width.points)
            var height = points(props.attribute(fo, "page-height"), fallback: PageSize.a4.height.points)
            if width <= 0 || height <= 0 {
                width = PageSize.a4.width.points
                height = PageSize.a4.height.points
            }

            let margins = try! PageMargins(
                top: Length(points: max(0, points(props.attribute(fo, "margin-top"), fallback: 72))),
                right: Length(points: max(0, points(props.attribute(fo, "margin-right"), fallback: 72))),
                bottom: Length(points: max(0, points(props.attribute(fo, "margin-bottom"), fallback: 72))),
                left: Length(points: max(0, points(props.attribute(fo, "margin-left"), fallback: 72))))
            let top = try? OdtStyleReading.parseBorder(props.attribute(fo, "border-top"))
            let bottom = try? OdtStyleReading.parseBorder(props.attribute(fo, "border-bottom"))
            let left = try? OdtStyleReading.parseBorder(props.attribute(fo, "border-left"))
            let right = try? OdtStyleReading.parseBorder(props.attribute(fo, "border-right"))
            let borders = [top, bottom, left, right].contains { $0 != nil }
                ? PageBorders(top: top, right: right, bottom: bottom, left: left) : nil
            // ODF states the page as it lies; the model turns pageSize for landscape.
            let landscape = props.attribute(style, "print-orientation") == "landscape" || width > height
            result.append((name, SectionProps(
                pageSize: try! landscape
                    ? PageSize(width: Length(points: height), height: Length(points: width))
                    : PageSize(width: Length(points: width), height: Length(points: height)),
                margins: margins,
                orientation: landscape ? .landscape : .portrait, pageBorders: borders)))
        }
        return result
    }

    /// Reads the header/footer blocks of the master pages (styles.xml), in
    /// document order.
    private struct MasterBands {
        let name: String
        let header: [Block]?
        let footer: [Block]?
        let firstHeader: [Block]?
        let firstFooter: [Block]?
        let evenHeader: [Block]?
        let evenFooter: [Block]?
    }

    private static func readMasterPageBands(
        _ styles: XmlElement?, _ context: ReadContext, _ pageLayouts: [(name: String, props: SectionProps)]
    ) throws -> [MasterBands] {
        var result: [MasterBands] = []
        guard let styles else { return result }

        let defaultWidth = context.availableWidth
        defer { context.availableWidth = defaultWidth }
        for master in styles.descendants() where master.name == name(style, "master-page") {
            guard let name = master.attribute(style, "name") else { continue }
            // A table in a band with relative columns needs the width of its page layout.
            let layout = master.attribute(style, "page-layout-name").flatMap { layoutName in pageLayouts.first { $0.name == layoutName }?.props }
            context.availableWidth = layout.map { contentWidth($0.pageSize, $0.margins, $0.orientation) } ?? defaultWidth
            result.append(try MasterBands(
                name: name,
                header: readBand(generalBand(master, "header"), context),
                footer: readBand(generalBand(master, "footer"), context),
                firstHeader: readBand(master.firstElement(style, "header-first"), context),
                firstFooter: readBand(master.firstElement(style, "footer-first"), context),
                evenHeader: readBand(master.firstElement(style, "header-left"), context),
                evenFooter: readBand(master.firstElement(style, "footer-left"), context)))
        }
        return result
    }

    /// The header or footer of all pages; a hidden one that only stands before a first or left one is none.
    private static func generalBand(_ master: XmlElement, _ name: String) -> XmlElement? {
        guard let band = master.firstElement(style, name) else { return nil }
        let others = master.firstElement(style, name + "-first") != nil || master.firstElement(style, name + "-left") != nil
        return band.attribute(style, "display") == "false" && others ? nil : band
    }

    /// A band element is a band even when it is empty; `style:display="false"` hides its content.
    private static func readBand(_ band: XmlElement?, _ context: ReadContext) throws -> [Block]? {
        guard let band else { return nil }
        return band.attribute(style, "display") == "false" ? [] : try readBlocks(context, withoutBareParagraph(band.elements))
    }

    private static func readMasterPages(_ styles: XmlElement?) -> [String: String] {
        var result: [String: String] = [:]
        guard let styles else { return result }
        for master in styles.descendants() where master.name == name(style, "master-page") {
            if let name = master.attribute(style, "name"),
               let layout = master.attribute(style, "page-layout-name") {
                result[name] = layout
            }
        }
        return result
    }

    /// Paragraph styles from content.xml (automatic) and styles.xml (shared)
    /// with `style:master-page-name` and `style:parent-style-name`. Automatic
    /// styles take priority.
    private static func points(_ value: String?, fallback: Double) -> Double {
        OdtStyleReading.parseLength(value)?.points ?? fallback
    }

    // MARK: - Sections

    private struct CellStyle {
        let background: Color?
        let padding: (horizontal: Length?, vertical: Length?)
        let borders: ParagraphBorders?
        let alignment: TableCellVerticalAlignment
    }

    private static func readCellStyles(_ content: XmlElement?, _ styles: XmlElement?, _ warnings: Warnings) -> [String: CellStyle] {
        var links: [String: (parent: String?, properties: XmlElement?)] = [:]
        for root in [styles, content].compactMap({ $0 }) {
            for element in root.descendants(style, "style") where element.attribute(style, "family") == "table-cell" {
                guard let name = element.attribute(style, "name"), !name.isEmpty else { continue }
                let source = element.firstElement(style, "table-cell-properties")
                let props = source.map { XmlElement(name: $0.name, attributes: $0.attributes) }
                if let props {
                    for kind in ["border", "padding"] {
                        guard let general = props.attribute(fo, kind) else { continue }
                        for side in ["top", "right", "bottom", "left"] where props.attribute(fo, kind + "-" + side) == nil {
                            props.setAttribute(XmlName(namespace: fo, localName: kind + "-" + side, prefix: "fo"), general)
                        }
                    }
                }
                links[name] = (element.attribute(style, "parent-style-name"), props)
            }
        }
        if hasBrokenChain(links) {
            warnings.warn("ODT: a table cell style has a missing or cyclic parent and may be incomplete.")
        }
        let resolved = StyleChain.resolveAll(Array(links.keys), parent: { links[$0]?.parent },
            has: { links[$0] != nil }, base: XmlElement?.none) { parent, name in
                OdtStyleReading.mergeProperties(parent, links[name]?.properties)
            }
        var result: [String: CellStyle] = [:]
        for (name, value) in resolved {
            guard let props = value else { continue }
            func border(_ side: String) -> ParagraphBorder? {
                let value = props.attribute(fo, "border-" + side) ?? props.attribute(fo, "border")
                if value == "none" || value == "hidden" { return try? ParagraphBorder(style: .none) }
                return try? OdtStyleReading.parseBorder(value)
            }
            let top = border("top"), right = border("right"), bottom = border("bottom"), left = border("left")
            let borders = [top, right, bottom, left].contains { $0 != nil }
                ? ParagraphBorders(top: top, right: right, bottom: bottom, left: left) : nil
            let uniformPadding = props.attribute(fo, "padding")
            let horizontalPadding = nonNegative(props.attribute(fo, "padding-left") ?? uniformPadding)
            let verticalPadding = nonNegative(props.attribute(fo, "padding-top") ?? uniformPadding)
            let alignment: TableCellVerticalAlignment
            switch props.attribute(style, "vertical-align") {
            case "middle": alignment = .center
            case "bottom": alignment = .bottom
            default: alignment = .top
            }
            result[name] = CellStyle(background: OdtStyleReading.parseColor(props.attribute(fo, "background-color")),
                                     padding: (horizontalPadding, verticalPadding),
                                     borders: borders, alignment: alignment)
        }
        return result
    }

    private static func hasBrokenChain(_ links: [String: (parent: String?, properties: XmlElement?)]) -> Bool {
        StyleChain.hasBrokenChain(Array(links.keys), parent: { links[$0]?.parent }, has: { links[$0] != nil })
    }

    /// The styles of one family (`table-column`, `table-row`, `table`) with their properties element.
    private static func styleLinks(
        _ content: XmlElement?, _ styles: XmlElement?, family: String, properties: String
    ) -> [String: (parent: String?, properties: XmlElement?)] {
        var links: [String: (parent: String?, properties: XmlElement?)] = [:]
        for root in [styles, content].compactMap({ $0 }) {
            for element in root.descendants(style, "style") where element.attribute(style, "family") == family {
                guard let name = element.attribute(style, "name"), !name.isEmpty else { continue }
                links[name] = (element.attribute(style, "parent-style-name"), element.firstElement(style, properties))
            }
        }
        return links
    }

    /// Column widths from automatic and named styles, including inheritance: an absolute width
    /// or a relative weight (`rel-column-width="2*"`).
    private static func readColumnStyles(
        _ content: XmlElement?, _ styles: XmlElement?, _ warnings: Warnings
    ) -> [String: (width: Length?, weight: Double?)] {
        let links = styleLinks(content, styles, family: "table-column", properties: "table-column-properties")
        if hasBrokenChain(links) {
            warnings.warn("ODT: a table column style has a missing or cyclic parent and may be incomplete.")
        }
        let resolved = StyleChain.resolveAll(Array(links.keys), parent: { links[$0]?.parent },
            has: { links[$0] != nil }, base: XmlElement?.none) { parent, name in
                OdtStyleReading.mergeProperties(parent, links[name]?.properties)
            }
        var result: [String: (width: Length?, weight: Double?)] = [:]
        for name in links.keys {
            let properties = resolved[name] ?? nil
            let width = OdtStyleReading.parseLength(properties?.attribute(style, "column-width")).flatMap { $0.points > 0 ? $0 : nil }
            var weight: Double?
            if let relative = properties?.attribute(style, "rel-column-width")?.trimmingCharacters(in: .whitespaces),
               relative.count > 1, relative.hasSuffix("*"),
               let number = parseDigits(String(relative.dropLast())), number > 0 {
                weight = Double(number)
            }
            // An automatic column is what the file asks for, not a width that got lost.
            let automatic = properties?.attribute(style, "use-optimal-column-width") == "true"
            if width != nil || weight != nil || automatic { result[name] = (width, weight) }
        }
        return result
    }

    /// Row heights: the nearest style along the chain that states a height wins.
    private static func readRowStyles(
        _ content: XmlElement?, _ styles: XmlElement?, _ warnings: Warnings
    ) -> [String: (height: Length?, rule: TableRowHeightRule, keepTogether: Bool)] {
        let links = styleLinks(content, styles, family: "table-row", properties: "table-row-properties")
        if hasBrokenChain(links) {
            warnings.warn("ODT: a table row style has a missing or cyclic parent and may be incomplete.")
        }
        typealias Height = (value: String?, minimum: Bool, optimal: String?, keep: String?)
        let heights = StyleChain.resolveAll(Array(links.keys), parent: { links[$0]?.parent },
            has: { links[$0] != nil }, base: Height(nil, false, nil, nil)) { inherited, name -> Height in
                let properties = links[name]?.properties
                let optimal = properties?.attribute(style, "use-optimal-row-height") ?? inherited.optimal
                let keep = properties?.attribute(fo, "keep-together") ?? inherited.keep
                if let exact = properties?.attribute(style, "row-height") { return (exact, false, optimal, keep) }
                if let least = properties?.attribute(style, "min-row-height") { return (least, true, optimal, keep) }
                return (inherited.value, inherited.minimum, optimal, keep)
            }
        var result: [String: (height: Length?, rule: TableRowHeightRule, keepTogether: Bool)] = [:]
        for name in links.keys {
            guard let entry = heights[name] else { continue }
            let keep = entry.keep == "always"
            if let height = OdtStyleReading.parseLength(entry.value), height.points > 0 {
                // Earlier Reglet versions wrote a minimum height as row-height with optimal=true.
                let rule: TableRowHeightRule = entry.minimum || entry.optimal == "true" || entry.optimal == "1" ? .atLeast : .exactly
                result[name] = (height, rule, keep)
            } else if keep {
                result[name] = (nil, .auto, true)
            }
        }
        return result
    }

    /// A non-negative length, or nil.
    private static func nonNegative(_ text: String?) -> Length? {
        OdtStyleReading.parseLength(text).flatMap { $0.points >= 0 ? $0 : nil }
    }

    /// The properties of a table style: relative and absolute width, border, default cell padding and indent.
    struct TableStyleInfo {
        let relative: String?
        let absolute: Length?
        let border: ParagraphBorder?
        let padding: Length?
        let paddingHorizontal: Length?
        let paddingVertical: Length?
        let leftIndent: Length?
    }

    private static func readTableStyles(
        _ content: XmlElement?, _ styles: XmlElement?, _ warnings: Warnings
    ) throws -> [String: TableStyleInfo] {
        let links = styleLinks(content, styles, family: "table", properties: "table-properties")
        if hasBrokenChain(links) {
            warnings.warn("ODT: a table style has a missing or cyclic parent and may be incomplete.")
        }
        typealias Values = (width: String?, absolute: String?, border: String?, padding: String?, left: String?, top: String?, margin: String?)
        let values = StyleChain.resolveAll(Array(links.keys), parent: { links[$0]?.parent },
            has: { links[$0] != nil }, base: Values(nil, nil, nil, nil, nil, nil, nil)) { inherited, name -> Values in
                let properties = links[name]?.properties
                return (properties?.attribute(style, "rel-width") ?? inherited.width,
                        properties?.attribute(style, "width") ?? inherited.absolute,
                        // Reglet's own attributes; files from Reglet 1.5 and older carry them as fo:* (outside the schema).
                        properties?.attribute(OdtNamespaces.reglet, "border") ?? properties?.attribute(fo, "border") ?? inherited.border,
                        properties?.attribute(OdtNamespaces.reglet, "padding") ?? properties?.attribute(fo, "padding") ?? inherited.padding,
                        properties?.attribute(OdtNamespaces.reglet, "padding-left") ?? properties?.attribute(fo, "padding-left") ?? inherited.left,
                        properties?.attribute(OdtNamespaces.reglet, "padding-top") ?? properties?.attribute(fo, "padding-top") ?? inherited.top,
                        properties?.attribute(fo, "margin-left") ?? inherited.margin)
            }
        var result: [String: TableStyleInfo] = [:]
        for name in links.keys {
            guard let entry = values[name] else { continue }
            let length = OdtStyleReading.parseLength(entry.absolute).flatMap { $0.points > 0 ? $0 : nil }
            let border = try OdtStyleReading.parseBorder(entry.border)
            let padding = nonNegative(entry.padding)
            let horizontal = nonNegative(entry.left), vertical = nonNegative(entry.top)
            let leftIndent = OdtStyleReading.parseLength(entry.margin).flatMap { $0.points != 0 ? $0 : nil }
            if entry.width != nil || length != nil || border != nil || padding != nil
                || horizontal != nil || vertical != nil || leftIndent != nil {
                result[name] = TableStyleInfo(
                    relative: entry.width, absolute: length, border: border, padding: padding,
                    paddingHorizontal: horizontal, paddingVertical: vertical, leftIndent: leftIndent)
            }
        }
        return result
    }

    /// The table styles a read context resolves against.
    struct TableStyles {
        let columns: [String: (width: Length?, weight: Double?)]
        let rows: [String: (height: Length?, rule: TableRowHeightRule, keepTogether: Bool)]
        let tables: [String: TableStyleInfo]
    }

    /// Rows and cells of the expanded tables of one read; repeated rows and columns count fully.
    final class TableReadBudget {
        private(set) var rows = 0
        private(set) var cells = 0

        func add(_ rows: Int, _ cells: Int) throws {
            let limits = ResourceLimits.default
            guard rows <= limits.maxBlocks - self.rows, cells <= limits.maxTableCells - self.cells else {
                throw RegletError.validation("ODT: expanded tables exceed the reader resource limits.")
            }
            self.rows += rows
            self.cells += cells
        }
    }

    private static func contentWidth(_ pageSize: PageSize, _ margins: PageMargins, _ orientation: PageOrientation) -> Double {
        let width = orientation == .landscape ? pageSize.height.points : pageSize.width.points
        return width - margins.left.points - margins.right.points
    }

    /// Digits only (`NumberStyles.None`): no sign, no spaces.
    private static func parseDigits(_ value: String?) -> Int? {
        guard let value, !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int32(value).map(Int.init)
    }

    private static func readSections(
        _ content: XmlElement,
        _ context: ReadContext,
        _ pageLayouts: [(name: String, props: SectionProps)],
        _ masterPages: [String: String],
        _ masterPageBands: [MasterBands],
        _ isCancelled: () -> Bool
    ) throws -> [Section] {
        let paragraphStyles = context.paragraphStyles
        guard let bodyText = content.firstElement(office, "body")?.firstElement(office, "text") else {
            throw RegletError.validation("content.xml contains no office:text.")
        }

        // Our writer puts each section into a text:section. Foreign files
        // (LibreOffice, Word) usually have content directly in office:text;
        // contiguous content outside a text:section therefore form their own
        // section.
        // The master page of every paragraph style: the nearest one along its parent chain, each
        // style resolved once (StyleChain).
        let styleMasterPages = StyleChain.resolveAll(
            Array(paragraphStyles.keys),
            parent: { paragraphStyles[$0]?.parent },
            has: { paragraphStyles[$0] != nil },
            base: String?.none
        ) { inherited, name in paragraphStyles[name]?.masterPage ?? inherited }
        var sections: [Section] = []
        var loose: [XmlElement] = []

        func addSection(_ elements: [XmlElement]) throws {
            if isCancelled() { throw RegletError.write("The read operation was cancelled.") }
            let (props, masterPageName) = resolveSectionProps(
                elements, styleMasterPages, masterPages, pageLayouts)
            // Relative column widths need the width of the text area; it is known before the
            // blocks are read, so a table without an absolute width can still be resolved.
            context.availableWidth = contentWidth(
                props?.pageSize ?? .a4, props?.margins ?? .normal, props?.orientation ?? .portrait)
            let blocks = try readBlocks(context, elements)
            let bands = masterPageName.flatMap { pageName in
                    masterPageBands.first { $0.name == pageName }
                } ?? masterPageBands.first
            sections.append(try Section(
                blocks: blocks,
                pageSize: props?.pageSize ?? .a4,
                orientation: props?.orientation ?? .portrait,
                margins: props?.margins ?? .normal,
                header: bands?.header.map { HeaderFooter(blocks: $0) },
                footer: bands?.footer.map { HeaderFooter(blocks: $0) },
                firstHeader: bands?.firstHeader.map { HeaderFooter(blocks: $0) },
                firstFooter: bands?.firstFooter.map { HeaderFooter(blocks: $0) },
                evenHeader: bands?.evenHeader.map { HeaderFooter(blocks: $0) },
                evenFooter: bands?.evenFooter.map { HeaderFooter(blocks: $0) },
                pageBorders: props?.pageBorders))
        }

        for element in bodyText.elements {
            if element.name != textSection {
                loose.append(element)
                continue
            }
            if loose.contains(where: isContent) {
                try addSection(loose)
            }
            loose = []
            try addSection(element.elements)
        }

        if loose.contains(where: isContent) || sections.isEmpty {
            try addSection(loose)
        }

        return sections
    }

    /// Determines the page layout of a section. The section break is
    /// represented in ODT by a paragraph style with `style:master-page-name`
    /// (break paragraph before the section or indented into its first
    /// paragraph). The first paragraph of the section whose style names a
    /// master page therefore determines the page layout.
    private static func resolveSectionProps(
        _ sectionElements: [XmlElement],
        _ styleMasterPages: [String: String?],
        _ masterPages: [String: String],
        _ pageLayouts: [(name: String, props: SectionProps)]
    ) -> (props: SectionProps?, masterPage: String?) {
        for element in sectionElements.flatMap({ [$0] + $0.descendants() }) {
            guard element.name == textP || element.name == textH else { continue }
            guard let styleName = element.attribute(text, "style-name"),
                  let masterPage = styleMasterPages[styleName] ?? nil,
                  let layoutName = masterPages[masterPage],
                  let layout = pageLayouts.first(where: { $0.name == layoutName })?.props else {
                continue
            }
            return (layout, masterPage)
        }

        // Fallback for sections without their own break (e.g. the first) or
        // foreign files: the first page layout.
        if let fallback = pageLayouts.first?.props {
            return (fallback, nil)
        }
        return (nil, nil)
    }

    /// Table styles (automatic and shared) that start the table on a new page.
    private static func readTableBreaks(_ content: XmlElement, _ styles: XmlElement?) -> Set<String> {
        var result: Set<String> = []
        for root in [styles, content] {
            guard let root else { continue }
            for styleElement in root.descendants() where styleElement.name == name(style, "style") {
                if styleElement.attribute(style, "family") == "table",
                   let name = styleElement.attribute(style, "name"),
                   styleElement.firstElement(style, "table-properties")?
                       .attribute(fo, "break-before") == "page" {
                    result.insert(name)
                }
            }
        }
        return result
    }

    // MARK: - Blocks

    /// The style tables and the warning list shared while reading one package.
    private final class ReadContext {
        let zip: ZipReader
        let paragraphStyles: [String: OdtStyleReading.ParagraphStyleLink]
        let textStyles: [String: OdtStyleReading.TextStyle]
        let listNames: ListNames
        let tableBreaks: Set<String>
        let cellStyles: [String: CellStyle]
        let tables: TableStyles
        /// The resolved graphic properties per graphic style (a band only sees styles.xml).
        let graphicStyles: [String: XmlElement]
        /// The graphic properties shapes have without a style of their own.
        var shapeDefaults: XmlElement?
        let warnings: Warnings
        /// Rows and cells of expanded tables (repeated rows and columns) so far.
        let tableBudget = TableReadBudget()
        /// The media budget of this read.
        let media = ReaderGuard.MediaBudget()
        /// The chart point budget of this read.
        let charts = ReaderGuard.ChartBudget()
        /// The width of the text area of the current section in points. Relative column widths and
        /// a percent table width are resolved against it when the table states no absolute width.
        var availableWidth = contentWidth(.a4, .normal, .portrait)
        /// How many lists are open around the element being read (a table cell and a text box start anew).
        var listDepth = 0
        /// The form controls of `office:forms` by id (ADR-0024).
        var controls: [String: XmlElement] = [:]
        /// The bookmark names of `content.xml`: a table of contents entry linked to one gets a page reference.
        var bookmarkNames = Set<String>()
        /// The date styles of the package as Word date pictures, by style name.
        var datePictures: [String: String] = [:]
        /// The comments of `content.xml` (ADR-0026).
        var comments = OdtComments.Comments.empty
        /// The tracked changes of `content.xml` (ADR-0027).
        var revisions = OdtRevisions.Source.empty
        /// The paragraph format of the default style.
        let paragraphDefaults: OdtStyleReading.ParagraphFormat
        let defaultFontSize: Length
        /// Paragraph style name → the run formatting it gives its text.
        let paragraphRunFormats: [String: TextRun]
        /// The names of the named styles kept in the model.
        let namedStyleNames: Set<String>
        /// The run formatting of a paragraph without a style.
        let paragraphRunDefault: TextRun

        init(
            zip: ZipReader, paragraphStyles: [String: OdtStyleReading.ParagraphStyleLink],
            textStyles: [String: OdtStyleReading.TextStyle], listNames: ListNames,
            tableBreaks: Set<String>, cellStyles: [String: CellStyle], tables: TableStyles,
            graphicStyles: [String: XmlElement], warnings: Warnings,
            paragraphDefaults: OdtStyleReading.ParagraphFormat, defaultFontSize: Length,
            paragraphRunFormats: [String: TextRun], namedStyleNames: Set<String>,
            paragraphRunDefault: TextRun
        ) {
            self.zip = zip
            self.paragraphStyles = paragraphStyles
            self.textStyles = textStyles
            self.listNames = listNames
            self.tableBreaks = tableBreaks
            self.cellStyles = cellStyles
            self.tables = tables
            self.graphicStyles = graphicStyles
            self.warnings = warnings
            self.paragraphDefaults = paragraphDefaults
            self.defaultFontSize = defaultFontSize
            self.paragraphRunFormats = paragraphRunFormats
            self.namedStyleNames = namedStyleNames
            self.paragraphRunDefault = paragraphRunDefault
        }

        private lazy var formats = OdtStyleReading.ParagraphFormatResolver(paragraphStyles, defaults: paragraphDefaults)

        func resolveFormat(_ name: String) -> OdtStyleReading.ParagraphFormat { formats.resolve(name) }

        /// The format without the writer's own heading style, which is the heading default.
        func resolveFormat(_ name: String, excluding excluded: String) -> OdtStyleReading.ParagraphFormat {
            formats.resolve(name, excluding: excluded)
        }

        func runFormat(_ name: String?) -> RunFormat {
            RunFormat.of(paragraphRunFormats[name ?? ""] ?? paragraphRunDefault)
        }

        /// The paragraph style of a named style: the format over the defaults plus its run formatting.
        func resolveParagraphStyle(_ name: String) throws -> ParagraphStyle {
            runFormat(name).applyTo(try resolveFormat(name).toStyle())
        }

        /// The effective style of a paragraph element.
        func resolveParagraphStyle(_ element: XmlElement) throws -> ParagraphStyle {
            if let name = element.attribute(OdtNamespaces.text, "style-name") {
                return try resolveParagraphStyle(name)
            }
            return runFormat(nil).applyTo(try paragraphDefaults.toStyle())
        }

        /// The named style a paragraph's style stands for: the style itself when it is a named one, else the named
        /// style its automatic style is made from (Word and LibreOffice give most paragraphs an automatic style, P1,
        /// whose parent is the style the user chose). Nil when neither is a named style the model keeps (Standard).
        func namedStyleOf(_ name: String?) -> String? {
            guard let name else { return nil }
            if namedStyleNames.contains(name) { return name }
            if let parent = paragraphStyles[name]?.parent, namedStyleNames.contains(parent) { return parent }
            return nil
        }
    }

    /// Reads a sequence of block elements. A page break that the writer
    /// absorbed into the following paragraph or table style
    /// (`fo:break-before="page"`) is read back as a page break, except before
    /// the first block (there it is the section break).
    private static func readBlocks(
        _ context: ReadContext, _ elements: [XmlElement], listStyle: String? = nil
    ) throws -> [Block] {
        var blocks: [Block] = []
        for element in elements {
            if !blocks.isEmpty, breaksBefore(context, element), !(blocks.last is PageBreak) {
                blocks.append(PageBreak())
            }
            try readBlock(context, element, &blocks, listStyle: listStyle)
        }
        return blocks
    }

    private static func breaksBefore(_ context: ReadContext, _ element: XmlElement) -> Bool {
        if element.name == name(table, "table") {
            guard let tableStyle = element.attribute(table, "style-name") else { return false }
            return context.tableBreaks.contains(tableStyle)
        }
        guard element.name == textP || element.name == textH,
              !isPageBreakParagraph(element),
              let styleName = element.attribute(text, "style-name") else {
            return false
        }
        return context.resolveFormat(styleName).breakBefore == true
    }

    private static func readBlock(
        _ context: ReadContext, _ element: XmlElement, _ blocks: inout [Block], listStyle: String? = nil
    ) throws {
        ReaderGuard.ensureStack()
        if element.name == textH {
            let level = outlineLevel(element)
            let headingStyleName = element.attribute(text, "style-name")
            // The formatting of the writer's named heading style (HeadingN) is
            // the heading default and not direct formatting of this heading.
            let headingStyle = try headingStyleName.map {
                try context.resolveFormat($0, excluding: Heading.styleName(for: level)).toStyle()
            } ?? context.paragraphDefaults.toStyle()
            let headingFontSize = headingStyleName.flatMap { context.paragraphRunFormats[$0]?.fontSize }
            let inlines = try readParagraphContent(element, context, headingFontSize ?? context.defaultFontSize)
            blocks.append(Heading(
                level, inlines: inlines,
                style: withoutBreak(headingStyle).with(styleName: Heading.styleName(for: level))))
            try readFrames(context, element, &blocks)
        } else if element.name == textP {
            let paragraphStyleName = element.attribute(text, "style-name")
            let paragraphStyle = withoutBreak(try context.resolveParagraphStyle(element))
            let inlines = try readParagraphContent(
                element, context, paragraphStyle.fontSize ?? context.defaultFontSize)
            if isPageBreakParagraph(element) {
                blocks.append(PageBreak())
            } else if paragraphStyleName == "ColumnBreak", inlines.isEmpty {
                blocks.append(ColumnBreak())
            } else if !inlines.isEmpty || isEmptyLine(element) {
                let namedStyleName = context.namedStyleOf(paragraphStyleName)
                blocks.append(Paragraph(
                    inlines: inlines,
                    style: namedStyleName != nil ? paragraphStyle.with(styleName: namedStyleName) : paragraphStyle,
                    // ADR-0011: the formatting of the named style is kept apart, so a later edit
                    // of the style reaches this paragraph and the writer writes a reference.
                    sourceStyleBase: try namedStyleName.map { withoutBreak(try context.resolveParagraphStyle($0)) }))
            }
            try readFrames(context, element, &blocks)
        } else if element.name == textList {
            blocks.append(contentsOf: try readList(context, element, listStyle))
        } else if element.name == name(text, "table-of-content") {
            blocks.append(try readTableOfContents(context, element))
        } else if element.name == name(text, "section") {
            // A section inside another one, a list or a table cell: its content in place (the page
            // layout belongs to the outer section).
            blocks.append(contentsOf: try readBlocks(context, element.elements, listStyle: listStyle))
        } else if element.name.namespace == text, otherIndexes.contains(element.name.localName) {
            // An index the model keeps no field for: its title and entries as the document showed them.
            context.warnings.warn("ODT: the index 'text:\(element.name.localName)' is read as its entries; the index itself is not kept.")
            let body = element.firstElement(text, "index-body")?.elements ?? []
            blocks.append(contentsOf: try readBlocks(
                context, body.flatMap { $0.name == name(text, "index-title") ? $0.elements : [$0] }, listStyle: listStyle))
        } else if element.name == name(table, "table") {
            blocks.append(try readTable(context, element))
        } else if isDrawing(element) {
            try readDrawing(context, element, parentStyle: nil, &blocks)
        }
    }

    private static let basicShapes: Set<String> = [
        "rect", "ellipse", "circle", "line", "path", "polygon", "polyline", "connector", "measure", "custom-shape",
    ]

    /// A table of contents: the levels its source names, its title and its entries as the document
    /// showed them. The page number of an entry linked to a heading's bookmark becomes a page
    /// reference to it, as Word writes its own entries, so an update keeps it right.
    private static func readTableOfContents(_ context: ReadContext, _ toc: XmlElement) throws -> TableOfContents {
        let maxLevel = asciiNumber(toc.firstElement(text, "table-of-content-source")?.attribute(text, "outline-level"))
            .map { min(max($0, 1), 6) } ?? 3
        guard let body = toc.firstElement(text, "index-body") else {
            return try TableOfContents(maxLevel: maxLevel)
        }

        // The title is in text:index-title, or (as Reglet writes it) a first paragraph in the
        // contents heading style.
        var titleElements = body.elements.filter { $0.name == name(text, "index-title") }.flatMap(\.elements)
        if titleElements.isEmpty, let first = body.elements.first, first.name == textP {
            let styleName = first.attribute(text, "style-name")
            if ["TOCHeading", "Contents_20_Heading", "Contents Heading"].contains(context.namedStyleOf(styleName) ?? styleName) {
                titleElements.append(first)
            }
        }

        var titleBlocks: [Block] = []
        for titleElement in titleElements {
            try readBlock(context, titleElement, &titleBlocks)
        }
        let title = titleBlocks.compactMap { $0 as? Paragraph }
            .map { $0.inlines.compactMap { ($0 as? TextRun)?.text }.joined().trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        var entryBlocks: [Block] = []
        for entry in body.elements where entry.name != name(text, "index-title") && !titleElements.contains(where: { $0 === entry }) {
            try readBlock(context, entry, &entryBlocks)
        }
        let entries = try entryBlocks.compactMap { $0 as? Paragraph }.filter { !$0.inlines.isEmpty }.map { try withPageReference($0, context.bookmarkNames) }
        return try TableOfContents(
            title: title.isEmpty ? nil : title, maxLevel: maxLevel, entries: entries.isEmpty ? nil : entries)
    }

    /// The entry with the page number after its last tab as a page reference to the bookmark its
    /// link names; unchanged when the link names no bookmark of the document.
    private static func withPageReference(_ entry: Paragraph, _ bookmarks: Set<String>) throws -> Paragraph {
        var inlines = entry.inlines
        for index in inlines.indices {
            if let link = inlines[index] as? Hyperlink, link.target.hasPrefix("#"),
               case let bookmark = String(link.target.dropFirst()), bookmarks.contains(bookmark),
               let linked = try pageReferenceOf(link.inlines, bookmark) {
                inlines[index] = try Hyperlink(target: link.target, inlines: linked)
                return Paragraph(inlines: inlines, style: entry.style, sourceStyleBase: entry.sourceStyleBase)
            }
        }
        return entry
    }

    /// The inlines with the text after the last tab as a page reference; nil when that text is no page number.
    private static func pageReferenceOf(_ inlines: [Inline], _ bookmark: String) throws -> [Inline]? {
        var tabRun = -1
        var index = inlines.count - 1
        while index >= 0 && tabRun < 0 {
            guard let run = inlines[index] as? TextRun else { return nil }
            if run.text.contains("\t") { tabRun = index }
            index -= 1
        }
        guard tabRun >= 0, let withTab = inlines[tabRun] as? TextRun,
              let lastTab = withTab.text.lastIndex(of: "\t") else { return nil }
        let cut = withTab.text.index(after: lastTab)
        let page = (String(withTab.text[cut...])
            + inlines[(tabRun + 1)...].compactMap { ($0 as? TextRun)?.text }.joined())
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // A page number is short and one word (1, iv, A-3).
        guard !page.isEmpty, page.utf16.count <= 12, !page.contains(where: \.isWhitespace) else { return nil }
        var result = Array(inlines[..<tabRun])
        result.append(try DocumentSearch.copy(
            withTab, String(withTab.text[..<cut]), underlineStyle: withTab.underlineStyle,
            strikethrough: withTab.strikethrough, color: withTab.color))
        result.append(try PageRefField(bookmarkName: bookmark, result: page))
        return result
    }

    /// The names of the bookmarks (points and starts) of `content.xml`.
    private static func bookmarkNamesOf(_ content: XmlElement) -> Set<String> {
        Set(content.descendants()
            .filter { $0.name == name(text, "bookmark") || $0.name == name(text, "bookmark-start") }
            .compactMap { $0.attribute(text, "name") })
    }

    /// The indexes other than the table of contents (ODF 1.3, 8.4 to 8.9).
    private static let otherIndexes: Set<String> = [
        "illustration-index", "table-index", "object-index", "user-index", "alphabetical-index", "bibliography",
    ]

    /// A frame, a shape or a group of them.
    private static func isDrawing(_ element: XmlElement) -> Bool {
        element.name == drawFrame || element.name == drawGroup
            || (element.name.namespace == draw && basicShapes.contains(element.name.localName))
    }

    /// Images and shapes are anchored to paragraphs in ODT; they are read as block-level images and
    /// shapes. A frame or shape inside another one, or inside a group, belongs to it and is not read on its own.
    private static func readFrames(
        _ context: ReadContext, _ paragraph: XmlElement, _ blocks: inout [Block]
    ) throws {
        // ADR-0024: a form control placed in the paragraph becomes a form field block.
        func controls(_ element: XmlElement) {
            for child in element.elements where !isDrawing(child) {
                if child.name == name(draw, "control") {
                    if let formField = OdtForms.toField(child, context.controls) {
                        blocks.append(formField)
                    } else {
                        context.warnings.warn("ODT: a form control that is not a text, check box, list box or radio button is not mapped when reading.")
                    }
                }
                controls(child)
            }
        }
        controls(paragraph)

        func read(_ element: XmlElement) throws {
            for child in element.elements {
                if isDrawing(child) {
                    try readDrawing(context, child, parentStyle: element.attribute(text, "style-name"), &blocks)
                } else {
                    try read(child)
                }
            }
        }
        try read(paragraph)
    }

    /// Reads a frame, a shape or a group.
    private static func readDrawing(
        _ context: ReadContext, _ drawing: XmlElement, parentStyle: String?, _ blocks: inout [Block]
    ) throws {
        let block: Block?
        if drawing.name == drawGroup {
            block = try readGroup(context, drawing)
        } else if drawing.name != drawFrame || drawing.firstElement(draw, "text-box") != nil {
            block = try readShape(context, drawing)
        } else {
            block = try readFrame(context, drawing, parentStyle: parentStyle)
        }
        if let block { blocks.append(block) }
    }

    private static let maxGroupDepth = 32

    /// Reads a group (`draw:g`) as a `PositionedArea` (ADR-0048). A group has no place or size of its own: the area is the
    /// box around its members, whose offsets hold the place of a floating group.
    private static func readGroup(_ context: ReadContext, _ group: XmlElement) throws -> PositionedArea? {
        let warnings = context.warnings
        var members: [(element: XmlElement, place: OdtShapeGeometry.Place)] = []
        func collect(_ parent: XmlElement, _ depth: Int) {
            for member in parent.elements where member.name.namespace == draw {
                let local = member.name.localName
                if member.name == drawGroup || local == "a" {
                    if depth < maxGroupDepth {
                        collect(member, depth + 1)
                    } else {
                        warnings.warn("ODT: shape groups nested too deep are not mapped when reading.")
                    }
                } else if !isDrawing(member) && local != "control" {
                    if local != "glue-point" { warnUnmapped(warnings, member) }
                } else if let place = readPlace(member, warnings) {
                    members.append((member, place))
                } else {
                    warnUnmapped(warnings, member)
                }
            }
        }
        collect(group, 0)
        if members.count > PositionedArea.maxItems {
            warnings.warn("ODT: only the first \(PositionedArea.maxItems) shapes of a shape group are mapped when reading.")
            members.removeLast(members.count - PositionedArea.maxItems)
        }

        var left = Double.greatestFiniteMagnitude, top = left, right = -left, bottom = -left
        for (_, place) in members {
            // A turned shape keeps the offset of its unturned box, so the area holds both.
            let cx = place.x + (place.width / 2), cy = place.y + (place.height / 2)
            for (x, y) in [(place.x, place.y), (place.x + place.width, place.y), (place.x + place.width, place.y + place.height),
                           (place.x, place.y + place.height)] {
                let turned = OdtShapes.rotate(x, y, cx, cy, place.rotation)
                (left, right) = (min(left, x, turned.x), max(right, x, turned.x))
                (top, bottom) = (min(top, y, turned.y), max(bottom, y, turned.y))
            }
        }

        var items: [DrawingShape] = []
        for (element, place) in members {
            var place = place
            place.x -= left
            place.y -= top
            if let item = try readMember(context, element, place) { items.append(item) }
        }
        if items.isEmpty { return nil }

        let (wrap, placement) = readWrap(context, group)
        return try PositionedArea(
            width: Length(points: max(1, right - left)), height: Length(points: max(1, bottom - top)), items: items,
            altText: group.firstElement(svg, "title")?.text, wrap: wrap,
            horizontalRelativeTo: placement.horizontalRelativeTo, verticalRelativeTo: placement.verticalRelativeTo,
            horizontalAlignment: placement.horizontalAlignment, verticalAlignment: placement.verticalAlignment,
            offsetX: wrap == .none ? nil : Length(points: left), offsetY: wrap == .none ? nil : Length(points: top))
    }

    /// Reads the member of a group; a picture or a form field becomes the content of a text box.
    private static func readMember(
        _ context: ReadContext, _ element: XmlElement, _ place: OdtShapeGeometry.Place
    ) throws -> DrawingShape? {
        let content: Block?
        if element.name.localName == "control" {
            content = OdtForms.toField(element, context.controls)
            if content == nil {
                context.warnings.warn("ODT: a form control that is not a text, check box, list box or radio button is not mapped when reading.")
            }
        } else if element.name != drawFrame || element.firstElement(draw, "text-box") != nil {
            return try readShape(context, element, inGroup: place)
        } else {
            let read = try readFrame(context, element)
            content = (read as? ImageBlock).map { Paragraph(inlines: [InlineImage($0)]) }
            if read != nil, content == nil {
                context.warnings.warn("ODT: a chart, formula or other object in a shape group is not mapped when reading.")
            }
        }
        guard let content, place.width > 0, place.height > 0 else { return nil }
        return try DrawingShape(
            .textBox, width: Length(points: place.width), height: Length(points: place.height), content: [content],
            rotation: place.rotation, offsetX: Length(points: place.x), offsetY: Length(points: place.y))
    }

    private static func warnUnmapped(_ warnings: Warnings, _ element: XmlElement) {
        if let drawingName = element.attribute(draw, "name"), !drawingName.trimmingCharacters(in: .whitespaces).isEmpty {
            warnings.warn("ODT: the drawing object 'draw:\(element.name.localName)' ('\(drawingName)') is not mapped when reading.")
        } else {
            warnings.warn("ODT: the drawing object 'draw:\(element.name.localName)' is not mapped when reading.")
        }
    }

    /// The wrapping and the anchors of a shape or group; none for one that stands in the line.
    private static func readWrap(_ context: ReadContext, _ element: XmlElement) -> (wrap: ImageWrap, placement: FloatPlacement) {
        guard let anchor = element.attribute(text, "anchor-type"), anchor != "as-char" else { return (.none, FloatPlacement()) }
        let properties = element.attribute(draw, "style-name").flatMap { context.graphicStyles[$0] }
        let wrap: ImageWrap
        switch properties?.attribute(style, "wrap") {
        case "none": wrap = .topAndBottom
        case "run-through": wrap = properties?.attribute(style, "run-through") == "foreground" ? .inFront : .behind
        default: wrap = .square
        }
        return (wrap, readFramePlacement(properties, context.warnings))
    }

    /// The unturned box of a shape and its rotation; nil without a size or end points.
    private static func readPlace(_ element: XmlElement, _ warnings: Warnings) -> OdtShapeGeometry.Place? {
        func number(_ attribute: String) -> Double? { readImageLength(element.attribute(svg, attribute), positive: false, warnings)?.points }
        if ["line", "connector", "measure"].contains(element.name.localName) {
            if let route = OdtShapeGeometry.connector(element) { return route.place }
            let ends = ["x1", "y1", "x2", "y2"].map(number)
            guard let x1 = ends[0], let y1 = ends[1], let x2 = ends[2], let y2 = ends[3] else { return nil }
            return OdtShapeGeometry.Place(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1))
        }

        // A text frame that grows with its text states the least size in the text box; readShape makes it fit.
        let box = element.firstElement(draw, "text-box")
        func least(_ attribute: String) -> Double? { OdtStyleReading.parseLength(box?.attribute(fo, attribute))?.points }
        guard let width = number("width") ?? least("min-width"), width >= 0,
              let height = number("height") ?? least("min-height"), height >= 0 else { return nil }
        let place = OdtShapeGeometry.Place(x: number("x") ?? 0, y: number("y") ?? 0, width: width, height: height)
        guard let transform = element.attribute(draw, "transform") else { return place }
        let turned = OdtShapeGeometry.transform(transform, width, height) { readImageLength($0, positive: false, warnings)?.points }
        if turned.place == nil || !turned.exact {
            warnings.warn("ODT: a shape transform other than move, turn and scale is not mapped when reading.")
        }
        return turned.place ?? place
    }

    /// The padding of a text box (fo:padding and its sides); a frame without one has none (the ODF default), another shape
    /// with text keeps the default of the format it is written to.
    private static func textInsets(_ properties: XmlElement?, frame: Bool) -> PageMargins? {
        let all = OdtStyleReading.parseLength(properties?.attribute(fo, "padding"))
        func side(_ name: String) -> Length? { OdtStyleReading.parseLength(properties?.attribute(fo, "padding-" + name)) ?? all }
        let (top, right, bottom, left) = (side("top"), side("right"), side("bottom"), side("left"))
        if top == nil && right == nil && bottom == nil && left == nil && !frame { return nil }
        func valid(_ length: Length?) -> Length { if let length, (0...4032).contains(length.points) { return length } else { return .zero } }
        return try? PageMargins(top: valid(top), right: valid(right), bottom: valid(bottom), left: valid(left))
    }

    /// Reads a shape or text box (ADR-0022): the drawing objects of `basicShapes` and a frame with a text box. Solid fill
    /// and outline are mapped; a rotated line comes back as an unrotated line between its end points. The member of a
    /// group has the place worked out for it and no wrapping.
    private static func readShape(
        _ context: ReadContext, _ element: XmlElement, inGroup: OdtShapeGeometry.Place? = nil
    ) throws -> DrawingShape? {
        let warnings = context.warnings
        guard let place = inGroup ?? readPlace(element, warnings),
              var width = try? Length(points: place.width), var height = try? Length(points: place.height) else {
            warnUnmapped(warnings, element)
            return nil
        }
        let (wrap, placement) = inGroup == nil ? readWrap(context, element) : (.none, FloatPlacement())
        let hasOffset = inGroup != nil || wrap != .none

        let shape = element.name.localName
        var look = readLook(context, element)
        let kind: ShapeKind
        var grows = false
        var content: [Block]?
        var steps: [ShapePathStep]?
        let geometry = element.firstElement(draw, "enhanced-geometry")
        let type = geometry?.attribute(draw, "type")
        var shapeText = element.elements.filter { $0.name.namespace == text }
        if shapeText.allSatisfy({ $0.allText.isEmpty }) { shapeText = [] }
        // The text of a line or a path is its label (a path of the model has no text box).
        let isLine = ["line", "connector", "measure", "path", "polyline", "polygon"].contains(shape)
        let hasArea = place.width > 0 && place.height > 0
        if shape == "frame" || (!shapeText.isEmpty && !isLine && hasArea) {
            // A shape with text is a text box, as in DOCX; the model has text in no other outline.
            kind = .textBox
            if type?.hasPrefix("fontwork") == true || geometry?.attribute(draw, "text-path") == "true" {
                warnings.warn("ODT: the text of a Fontwork object is read as plain text.")
                (look.fill, look.outline) = (nil, nil) // they belong to the letters
            } else if shape != "frame", shape != "rect", look.fill != nil || look.outline != nil,
                      !["rectangle", "ooxml-rect", "round-rectangle", "ooxml-roundRect", "flowchart-process"].contains(type) {
                warnings.warn("ODT: a shape with text is read as a rectangular text box.")
            }
            let blocks = try readBoxContent(context, element.firstElement(draw, "text-box")?.elements ?? shapeText)
            content = blocks
            if shape == "frame", element.attribute(svg, "width") == nil {
                let paragraphs = blocks.compactMap { $0 as? Paragraph }
                let picture = paragraphs.flatMap(\.inlines).compactMap { ($0 as? InlineImage)?.image.width?.points }.max() ?? 0
                // Spelled out: as one expression the Linux compiler gives up type-checking it.
                var words = 0.0
                for paragraph in paragraphs {
                    var line = 0.0
                    for case let run as TextRun in paragraph.inlines {
                        let size: Length = run.fontSize ?? paragraph.style.fontSize ?? context.defaultFontSize
                        line += Double(run.text.utf16.count) * size.points * 0.6
                    }
                    words = max(words, line)
                }
                width = try Length(points: min(context.availableWidth, max(width.points, picture, words)))
            }
            // A frame whose text box states a least height, or a shape set to grow, is as tall as its text needs.
            let properties = element.attribute(draw, "style-name").flatMap { context.graphicStyles[$0] }
            grows = (element.firstElement(draw, "text-box")?.attribute(fo, "min-height").flatMap { OdtStyleReading.parseLength($0) } != nil
                        && element.attribute(svg, "height") == nil)
                || properties?.attribute(draw, "auto-grow-height") == "true"
                || (shape == "frame" && properties?.attribute(fo, "min-height") != nil)
            if grows && height.points <= 0 {
                // A least height of zero (fo:min-height="0cm"): the box is only as tall as its text, the model needs a size.
                height = try Length(points: 1)
            }
        } else {
            switch shape {
            case "ellipse", "circle": kind = .ellipse
            case "line", "connector", "measure":
                if hasArea, let route = OdtShapeGeometry.connector(element), route.steps.count > 2 {
                    kind = .freeform
                    steps = route.steps
                    look.fill = nil
                    break
                }
                if shape == "connector", hasArea, element.attribute(draw, "type") != "line" {
                    warnings.warn("ODT: a connector is read as a straight line.")
                }
                func end(_ name: String) -> Double { OdtStyleReading.parseLength(element.attribute(svg, name))?.points ?? 0 }
                // A line of the model falls to the right; one that rises is a path.
                let rises = (end("x2") - end("x1")) * (end("y2") - end("y1")) < 0
                kind = rises ? .freeform : .line
                steps = rises ? [ShapePathStep(.moveTo, x: .zero, y: height), ShapePathStep(.lineTo, x: width, y: .zero)] : nil
            case "rect":
                kind = (element.attribute(draw, "corner-radius").flatMap { OdtStyleReading.parseLength($0) }?.points ?? 0) > 0
                    ? .roundRectangle : .rectangle
            case "custom-shape" where !hasArea: kind = .line
            case "custom-shape" where ["rectangle", "ooxml-rect", "flowchart-process"].contains(type): kind = .rectangle
            case "custom-shape" where ["round-rectangle", "ooxml-roundRect", "flowchart-alternate-process"].contains(type):
                kind = .roundRectangle
            case "custom-shape" where ["ellipse", "circle", "ooxml-ellipse", "flowchart-connector"].contains(type): kind = .ellipse
            default:
                kind = .freeform
                if shape != "custom-shape" {
                    steps = OdtShapeGeometry.path(element, width, height)
                    if shape == "polyline" { look.fill = nil }
                } else if let geometry, let path = OdtShapeGeometry.enhanced(geometry, width, height) {
                    steps = path.steps
                    if !path.filled { look.fill = nil }
                }
                if steps == nil {
                    warnings.warn("ODT: the outline of a shape ('\(type ?? "draw:" + shape)') is not mapped when reading.")
                    return nil
                }
            }
        }

        var label = (look.labelX, look.labelY)
        if !shapeText.isEmpty, kind != .textBox {
            if kind == .line || kind == .freeform {
                content = try readBoxContent(context, shapeText)
            } else {
                warnings.warn("ODT: the text of a shape without a size is not mapped when reading.")
            }
        }
        if content == nil || kind == .textBox { label = ((.center, 0), (.center, 0)) }

        // The markers of a line or an open path; a line drawn from right to left (or upwards) runs the other way than the model's.
        var (startArrow, endArrow) = (ShapeArrow.none, ShapeArrow.none)
        var (startSize, endSize) = (ShapeArrowSize.medium, ShapeArrowSize.medium)
        if kind == .line || kind == .freeform, look.fill == nil {
            (startArrow, endArrow) = (OdtShapes.arrow(of: look.startMarker), OdtShapes.arrow(of: look.endMarker))
            // A marker has one width; LibreOffice keeps its proportions, so the length follows it.
            let lineWidth = look.outlineWidth?.points ?? 1
            (startSize, endSize) = (OdtShapes.arrowSize(markerWidth: look.startMarkerWidth, lineWidth: lineWidth),
                                    OdtShapes.arrowSize(markerWidth: look.endMarkerWidth, lineWidth: lineWidth))
            if ["line", "measure", "connector"].contains(shape), steps == nil || steps?.count == 2 {
                func end(_ name: String) -> Double { OdtStyleReading.parseLength(element.attribute(svg, name))?.points ?? 0 }
                let (x, y) = (end("x2") - end("x1"), end("y2") - end("y1"))
                if x < 0 || (x == 0 && y < 0) {
                    (startArrow, endArrow) = (endArrow, startArrow)
                    (startSize, endSize) = (endSize, startSize)
                }
            }
        }

        do {
            return try DrawingShape(
                kind, width: width, height: height, content: content, path: steps,
                fill: look.fill, outline: look.outline, outlineWidth: look.outlineWidth, dash: look.dash,
                startArrow: startArrow, endArrow: endArrow,
                startArrowWidth: startSize, startArrowLength: startSize, endArrowWidth: endSize, endArrowLength: endSize,
                labelHorizontalAlignment: label.0.0, labelVerticalAlignment: label.1.0,
                labelOffsetX: try Length(points: label.0.1), labelOffsetY: try Length(points: label.1.1),
                rotation: place.rotation,
                wrap: wrap,
                offsetX: hasOffset ? try Length(points: place.x) : nil,
                offsetY: hasOffset ? try Length(points: place.y) : nil,
                horizontalRelativeTo: placement.horizontalRelativeTo, verticalRelativeTo: placement.verticalRelativeTo,
                horizontalAlignment: placement.horizontalAlignment, verticalAlignment: placement.verticalAlignment,
                altText: element.firstElement(svg, "title")?.text,
                textInsets: kind == .textBox
                    ? textInsets(element.attribute(draw, "style-name").flatMap { context.graphicStyles[$0] }, frame: shape == "frame") : nil,
                growsWithText: kind == .textBox && grows)
        } catch is RegletError {
            warnings.warn("ODT: a shape with an invalid size or path is not mapped when reading.")
            return nil
        }
    }

    /// The paragraphs of a text box or a shape with text.
    private static func readBoxContent(_ context: ReadContext, _ elements: [XmlElement]) throws -> [Block] {
        let listDepth = context.listDepth
        context.listDepth = 0 // the lists of a box are its own
        defer { context.listDepth = listDepth }
        var blocks: [Block] = []
        for child in elements {
            var read: [Block] = []
            try readBlock(context, child, &read)
            // A picture at the start of a paragraph, as in a frame with a caption, stands above the text.
            if case .element(let first)? = child.children.first, isDrawing(first) || first.name == name(draw, "a") {
                blocks.append(contentsOf: read.filter { $0 is ImageBlock })
                blocks.append(contentsOf: read.filter { !($0 is ImageBlock) })
            } else {
                blocks.append(contentsOf: read)
            }
        }
        let content = try TextBoxContent.flatten(blocks)
        if content.simplified {
            context.warnings.warn("ODT: a box or picture inside a text box gives its blocks when read; other content in it is not mapped.")
        }
        return content.blocks
    }

    private struct ShapeLook {
        var fill: Color?
        var outline: Color?
        var outlineWidth: Length?
        var dash = ShapeDash.solid
        var startMarker: String?
        var endMarker: String?
        var startMarkerWidth: Double?
        var endMarkerWidth: Double?
        var labelX: (HorizontalFloatAlignment, Double) = (.center, 0)
        var labelY: (VerticalFloatAlignment, Double) = (.center, 0)
    }

    /// The fill and the outline of a shape or frame.
    private static func readLook(_ context: ReadContext, _ element: XmlElement) -> ShapeLook {
        let warnings = context.warnings
        let properties = element.attribute(draw, "style-name").flatMap { context.graphicStyles[$0] }
        // LibreOffice states the colours of a shape among the defaults and leaves out that it is filled and outlined.
        let isFrame = element.name == drawFrame
        let defaults = isFrame ? nil : context.shapeDefaults
        func value(_ namespace: String, _ name: String) -> String? {
            properties?.attribute(namespace, name) ?? defaults?.attribute(namespace, name)
        }
        var look = ShapeLook()
        let fillText = value(draw, "fill-color")
        let fillKind = value(draw, "fill") ?? (defaults != nil && fillText != nil ? "solid" : nil)
        if fillKind == "solid", let color = Color.parseHex(fillText) {
            look.fill = color
        } else if let fillKind, fillKind != "none", fillKind != "solid" {
            warnings.warn("ODT: the shape fill '\(fillKind)' is not mapped when reading.")
        }

        // The text area of a label is the box less its padding (negative: more); the label is aligned in it.
        func pad(_ side: String) -> Double {
            OdtStyleReading.parseLength(value(fo, "padding-" + side) ?? value(fo, "padding"))?.points ?? 0
        }
        switch value(draw, "textarea-horizontal-align") {
        case "left": look.labelX = (.left, pad("left"))
        case "right": look.labelX = (.right, -pad("right"))
        default: look.labelX = (.center, (pad("left") - pad("right")) / 2)
        }
        switch value(draw, "textarea-vertical-align") {
        case "top": look.labelY = (.top, pad("top"))
        case "bottom": look.labelY = (.bottom, -pad("bottom"))
        default: look.labelY = (.center, (pad("top") - pad("bottom")) / 2)
        }
        look.startMarker = value(draw, "marker-start")
        look.startMarkerWidth = OdtStyleReading.parseLength(value(draw, "marker-start-width"))?.points
        look.endMarkerWidth = OdtStyleReading.parseLength(value(draw, "marker-end-width"))?.points
        look.endMarker = value(draw, "marker-end")
        let strokeText = value(svg, "stroke-color")
        let strokeKind = value(draw, "stroke") ?? (defaults != nil && strokeText != nil ? "solid" : nil)
        if strokeKind == "solid" || strokeKind == "dash" {
            look.outline = Color.parseHex(strokeText) ?? .black
            if let strokeWidth = OdtStyleReading.parseLength(value(svg, "stroke-width")), strokeWidth.points > 0 {
                look.outlineWidth = strokeWidth
            }
            if strokeKind == "dash" {
                look.dash = (value(draw, "stroke-dash") ?? "").lowercased().contains("dot") ? .dot : .dash
            }
        } else if let strokeKind, strokeKind != "none" {
            warnings.warn("ODT: the shape outline '\(strokeKind)' is not mapped when reading.")
        }

        // A text frame has a border and a background like a paragraph.
        if isFrame {
            if look.fill == nil, fillKind == nil { look.fill = Color.parseHex(properties?.attribute(fo, "background-color")) }
            if look.outline == nil, let border = try? OdtStyleReading.parseBorder(properties?.attribute(fo, "border")) {
                (look.outline, look.outlineWidth) = (border.color, border.width)
                look.dash = border.style == .dotted ? .dot : border.style == .dashed ? .dash : .solid
            }
        }
        return look
    }

    /// The break before a paragraph is represented by a separate page break block.
    private static func withoutBreak(_ style: ParagraphStyle) -> ParagraphStyle {
        style.pageBreakBefore == true ? style.with(pageBreakBefore: false) : style
    }

    /// Whether a paragraph is empty in the file and so a line of its own. One whose drawing or field was not mapped is not.
    private static func isEmptyLine(_ p: XmlElement) -> Bool {
        p.allText.isEmpty && p.descendants().allSatisfy { $0.name == name(text, "span") || $0.name == name(text, "soft-page-break") }
    }

    /// The content of a cell, header or footer; the bare paragraph an empty one holds is left out.
    private static func withoutBareParagraph(_ elements: [XmlElement]) -> [XmlElement] {
        guard elements.count == 1, elements[0].name == textP, elements[0].attribute(text, "style-name") == nil, isEmptyLine(elements[0])
        else { return elements }
        return []
    }

    private static func isPageBreakParagraph(_ p: XmlElement) -> Bool {
        // A paragraph whose style sets fo:break-before="page" and that carries
        // no text.
        guard let styleName = p.attribute(text, "style-name") else { return false }
        return p.allText.isEmpty
            && (styleName == "PageBreak" || styleName.hasPrefix("SectBreak"))
    }

    // MARK: - Lists / tables

    /// Reads a list. ODF puts a list that starts below level 1 into lists whose items hold nothing but the next list
    /// (they take no number): the inner list is read with its level. Paragraphs of a `text:list-header` have no number
    /// either and stand between the parts of the list, which continue each other.
    private static func readList(
        _ context: ReadContext, _ list: XmlElement, _ parentStyle: String?
    ) throws -> [Block] {
        ReaderGuard.ensureStack()
        let depth = context.listDepth
        context.listDepth += 1
        defer { context.listDepth = depth }
        // A nested list without a style name continues the list of its parent.
        let styleName = list.attribute(text, "style-name") ?? parentStyle ?? ""
        let level = min(depth, NumberingDefinition.maxLevels - 1)
        var start = context.listNames.definitions[styleName]?.levels[level].start ?? 1
        var startRead = false
        var result: [Block] = []
        var items: [ListItem] = []
        // OF-B01: lists that use the same list style share one definition; the level follows
        // from the nesting depth.
        func closeList() throws {
            if items.isEmpty { return }
            result.append(try ListBlock(numberingName: context.listNames.name(styleName, start, level: level), items: items))
            items = []
        }

        for item in list.elements {
            if item.name == name(text, "list-header") {
                try closeList()
                result += try readBlocks(context, item.elements, listStyle: styleName)
                continue
            }
            if item.name != name(text, "list-item") { continue }
            if !startRead, let parsed = asciiNumber(item.attribute(text, "start-value")), parsed >= 1 {
                start = parsed
                startRead = true
            }
            let itemBlocks = try readBlocks(context, item.elements, listStyle: styleName)
            let inner = itemBlocks.compactMap { $0 as? ListBlock }
            if !inner.isEmpty, inner.count == itemBlocks.count {
                try closeList()
                result += try inner.map {
                    try ListBlock(numberingName: $0.numberingName, items: $0.items,
                                  nestingLevel: min(max($0.nestingLevel, depth + 2), ListBlock.maxNestingLevel))
                }
            } else if !itemBlocks.isEmpty {
                items.append(ListItem(blocks: itemBlocks))
            }
        }
        try closeList()
        return result
    }

    private static func readTable(_ context: ReadContext, _ table: XmlElement) throws -> TableBlock {
        ReaderGuard.ensureStack()
        var rows: [TableRow] = []
        for group in table.elements {
            if group.name == name(self.table, "table-header-rows") {
                for tr in group.elements(self.table, "table-row") {
                    try addRepeatedRow(context, &rows, tr, isHeader: true)
                }
            } else if group.name == name(self.table, "table-row") {
                try addRepeatedRow(context, &rows, group, isHeader: false)
            } else if group.name == name(self.table, "table-rows") {
                for tr in group.elements(self.table, "table-row") {
                    try addRepeatedRow(context, &rows, tr, isHeader: false)
                }
            }
        }

        // The column widths (the automatic column styles of the table).
        var columns: [(width: Length?, weight: Double?)] = []
        var namedMissingWidth = false
        for column in table.elements(self.table, "table-column") {
            let count = try repeatCount(column, "number-columns-repeated")
            guard count <= ResourceLimits.default.maxTableCells - columns.count else {
                throw RegletError.validation("ODT: expanded table columns exceed the reader resource limits.")
            }
            let styleName = column.attribute(self.table, "style-name")
            let columnStyle = styleName.flatMap { context.tables.columns[$0] }
            if columnStyle == nil { namedMissingWidth = namedMissingWidth || styleName != nil }
            columns += Array(repeating: columnStyle ?? (nil, nil), count: count)
        }
        let usedColumns = rows.map { $0.cells.reduce(0) { $0 + $1.columnSpan } }.max() ?? 0
        if columns.count > usedColumns {
            context.warnings.warn("ODT: excess table column widths are ignored.")
            columns.removeSubrange(usedColumns...)
        }

        var widthPercent: Double?
        var info: TableStyleInfo?
        if let styleName = table.attribute(self.table, "style-name") { info = context.tables.tables[styleName] }
        if let raw = info?.relative {
            let text = raw.trimmingCharacters(in: .whitespaces)
            if text.hasSuffix("%"), let percent = OdtStyleReading.parseFloat(String(text.dropLast())), percent > 0, percent <= TableBlock.maxWidthPercent {
                widthPercent = percent
            } else {
                context.warnings.warn("ODT: the table width '\(raw)' cannot be represented and is ignored.")
            }
        }

        var missingWidth = columns.contains { $0.width == nil && $0.weight == nil }
        let relativeWeight = columns.filter { $0.width == nil }.reduce(0) { $0 + ($1.weight ?? 0) }
        let fixedWidth = columns.reduce(0) { $0 + ($1.width?.points ?? 0) }
        // A relative column width is a share of the table width. Without an absolute table width
        // the model still needs points: the percent width or, when absent, the text area is used.
        let tableWidth = info?.absolute?.points
            ?? (widthPercent.map { context.availableWidth * $0 / 100.0 } ?? context.availableWidth)
        let remaining = tableWidth - fixedWidth
        if relativeWeight > 0 && (!remaining.isFinite || remaining <= 0) { missingWidth = true }
        if missingWidth && (columns.contains { $0.width != nil || $0.weight != nil } || namedMissingWidth) {
            context.warnings.warn("ODT: some table column widths cannot be represented; automatic widths are used.")
        }
        let widths = missingWidth ? nil : try columns.map { column in
            try column.width ?? Length(points: remaining * (column.weight! / relativeWeight))
        }

        func makeTable(_ rows: [TableRow]) throws -> TableBlock {
            try TableBlock(
                rows: rows, columnWidths: widths?.isEmpty == false ? widths : nil, border: info?.border,
                cellPadding: info?.padding, widthPercent: widthPercent,
                cellPaddingHorizontal: info?.paddingHorizontal, cellPaddingVertical: info?.paddingVertical,
                leftIndent: info?.leftIndent)
        }
        let block = try makeTable(rows)
        guard block.rows.contains(where: { $0.height != nil && $0.heightRule != .exactly }) else { return block }
        return try makeTable(block.rows.indices.map { try contentMinimum(block, block.rows[$0], lastRow: $0 == block.rows.count - 1) })
    }

    /// ODF's min-row-height covers the whole row, the model's minimum only the content (as in Word): the cells' top and
    /// bottom padding, the table's grid above the row and, in the last row, the border below come off. A minimum they fill
    /// completely is no minimum.
    private static func contentMinimum(_ table: TableBlock, _ row: TableRow, lastRow: Bool) throws -> TableRow {
        guard let height = row.height, row.heightRule != .exactly else { return row }
        // Rounded so that 15 pt written as 17.9 pt (1.2 pt padding, 0.5 pt border) reads back as 15 pt.
        let content = ((height.points - OdtTableCellStyles.rowExtra(table, row, lastRow: lastRow)) * 1e6).rounded() / 1e6
        return try TableRow(cells: row.cells, isHeader: row.isHeader, height: content > 1e-6 ? Length(points: content) : nil,
                            heightRule: content > 1e-6 ? row.heightRule : .auto, keepTogether: row.keepTogether)
    }

    private static func addRepeatedRow(_ context: ReadContext, _ rows: inout [TableRow], _ tr: XmlElement, isHeader: Bool) throws {
        let count = try repeatCount(tr, "number-rows-repeated")
        let budget = context.tableBudget
        let previousRows = budget.rows, previousCells = budget.cells
        try budget.add(1, 0)
        let row = try readTableRow(context, tr, isHeader: isHeader)
        try budget.add((budget.rows - previousRows) * (count - 1), (budget.cells - previousCells) * (count - 1))
        rows += Array(repeating: row, count: count)
    }

    private static func repeatCount(_ element: XmlElement, _ attribute: String) throws -> Int {
        guard let value = element.attribute(table, attribute) else { return 1 }
        guard let count = parseDigits(value), count >= 1, count <= ResourceLimits.default.maxTableCells else {
            throw RegletError.validation("ODT: invalid or excessive \(attribute).")
        }
        return count
    }

    private static func readTableRow(
        _ context: ReadContext, _ tr: XmlElement, isHeader: Bool
    ) throws -> TableRow {
        let listDepth = context.listDepth
        context.listDepth = 0 // the lists of a cell are its own
        defer { context.listDepth = listDepth }
        var cells: [TableCell] = []
        for tc in tr.elements(table, "table-cell") {
            let count = try repeatCount(tc, "number-columns-repeated")
            let span = parseDigits(tc.attribute(table, "number-columns-spanned")).map { $0 > 1 ? min($0, TableCell.maxSpan) : 1 } ?? 1
            let rowSpan = parseDigits(tc.attribute(table, "number-rows-spanned")).map { $0 > 1 ? min($0, TableCell.maxSpan) : 1 } ?? 1
            let cellStyle = tc.attribute(table, "style-name").flatMap { context.cellStyles[$0] }
            let budget = context.tableBudget
            let previousRows = budget.rows, previousCells = budget.cells
            try budget.add(0, count)
            let cell = try TableCell(
                blocks: try readBlocks(context, withoutBareParagraph(tc.elements)),
                verticalAlignment: cellStyle?.alignment ?? .top, columnSpan: span, rowSpan: rowSpan,
                background: cellStyle?.background,
                padding: cellStyle.flatMap { $0.padding.horizontal == $0.padding.vertical ? $0.padding.horizontal : nil },
                paddingHorizontal: cellStyle.flatMap { $0.padding.horizontal != $0.padding.vertical ? $0.padding.horizontal : nil },
                paddingVertical: cellStyle.flatMap { $0.padding.horizontal != $0.padding.vertical ? $0.padding.vertical : nil },
                borders: cellStyle?.borders)
            try budget.add((budget.rows - previousRows) * (count - 1), (budget.cells - previousCells - count) * (count - 1))
            cells += Array(repeating: cell, count: count)
        }
        let height = tr.attribute(table, "style-name").flatMap { context.tables.rows[$0] }
        return try TableRow(
            cells: cells, isHeader: isHeader, height: height?.height, heightRule: height?.rule ?? .auto,
            keepTogether: height?.keepTogether ?? false)
    }

    // MARK: - Images

    private static func readGraphicStyles(_ content: XmlElement?, _ styles: XmlElement?, _ warnings: Warnings) -> [String: XmlElement] {
        let links = styleLinks(content, styles, family: "graphic", properties: "graphic-properties")
        if hasBrokenChain(links) {
            warnings.warn("ODT: a graphic style has a missing or cyclic parent and may be incomplete.")
        }
        let resolved = StyleChain.resolveAll(Array(links.keys), parent: { links[$0]?.parent },
            has: { links[$0] != nil }, base: XmlElement?.none) { parent, name in
                OdtStyleReading.mergeProperties(parent, links[name]?.properties)
            }
        return resolved.compactMapValues { $0 }
    }

    /// A frame with a chart object (ADR-0025) becomes a chart, any other frame is read as an image.
    private static func readFrame(_ context: ReadContext, _ frame: XmlElement, parentStyle: String? = nil) throws -> Block? {
        if let ole = frame.firstElement(draw, "object-ole") { return try readEmbeddedObject(context, frame, ole) }
        guard let object = frame.firstElement(draw, "object"), let href = object.attribute(xlink, "href"), !href.isEmpty else {
            return try readImage(context, frame)
        }
        let path = (href.removingPercentEncoding ?? href)
        let base = (path.hasPrefix("./") ? String(path.dropFirst(2)) : path).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let entry = context.zip.allEntries.first(where: { $0.name == base + "/content.xml" }) else {
            context.warnings.warn("ODT: the embedded object '\(href)' is missing and is not mapped when reading.")
            return nil
        }
        let bytes: [UInt8]
        do {
            bytes = try context.media.read(context.zip, entry, limit: ResourceLimits.default.maxImageBytes)
        } catch {
            context.warnings.warn("ODT: the embedded object '\(href)' cannot be read and is not mapped.")
            return nil
        }
        if let formula = try? XmlPullParser.parse(bytes),
           let equation = try OdtMath.read(
               formula, altText: frame.firstElement(svg, "title")?.allText, warn: { [context] in context.warnings.warn($0) }) {
            if let alignment = OdtMath.alignmentOf(parentStyle) {
                return Equation(equation.root, alignment: alignment, altText: equation.altText)
            }
            return equation
        }
        guard let root = try? XmlPullParser.parse(bytes, options: odfNamespaces), root.firstElement(office, "body")?.firstElement(office, "chart") != nil else {
            context.warnings.warn("ODT: the embedded object '\(href)' is not a chart and is not mapped when reading.")
            return nil
        }
        let alt = frame.firstElement(svg, "title")?.allText
        return OdtChartReader.read(
            root, width: OdtStyleReading.parseLength(frame.attribute(svg, "width")), height: OdtStyleReading.parseLength(frame.attribute(svg, "height")),
            altText: (alt ?? "").isEmpty ? nil : alt, budget: context.charts,
            warnings: { [context] in context.warnings.warn($0) })
    }

    /// A frame with `draw:object-ole` becomes an `EmbeddedObject` (ADR-0029).
    private static func readEmbeddedObject(_ context: ReadContext, _ frame: XmlElement, _ ole: XmlElement) throws -> Block? {
        func partOf(_ element: XmlElement) -> String? {
            guard let href = element.attribute(xlink, "href"), !href.isEmpty, !href.contains("://") else { return nil }
            let path = href.removingPercentEncoding ?? href
            return (path.hasPrefix("./") ? String(path.dropFirst(2)) : path).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }

        let name = partOf(ole)
        guard let name, let entry = context.zip.allEntries.first(where: { $0.name == name }), entry.uncompressedSize > 0 else {
            context.warnings.warn("ODT: the embedded object '\(name ?? "draw:object-ole")' has no data part (a linked object?) and is not mapped when reading.")
            return nil
        }
        guard let width = OdtStyleReading.parseLength(frame.attribute(svg, "width")), width.points > 0,
              let height = OdtStyleReading.parseLength(frame.attribute(svg, "height")), height.points > 0 else {
            context.warnings.warn("ODT: the embedded object '\(name)' has no size and is not mapped when reading.")
            return nil
        }
        // Charged to the media budget: every reference becomes its own copy of the data.
        let data: [UInt8]
        do {
            data = try context.media.read(context.zip, entry, limit: ReaderGuard.maxDecodedBytes)
        } catch is DecodedSizeLimitExceeded {
            context.warnings.warn("ODT: the embedded object '\(name)' exceeds the size limit and is not mapped.")
            return nil
        }

        var preview: ImageBlock?
        if let image = frame.firstElement(draw, "image"), let previewName = partOf(image),
           let previewEntry = context.zip.allEntries.first(where: { $0.name == previewName }), previewEntry.uncompressedSize > 0 {
            do {
                let bytes = try context.media.read(context.zip, previewEntry, limit: ResourceLimits.default.maxImageBytes)
                // PNG and JPEG as they are, BMP, GIF and TIFF as PNG, EMF and WMF as SVG, an SVG as it is; other bytes (SVM) are reported.
                let declared: ImageMediaType = ImageLayout.svgSize(bytes) != nil ? .svg : .png
                if let picture = ImageConversion.forReading(
                    bytes, declared: declared, format: "ODT", name: previewName, media: context.media, warn: { context.warnings.warn($0) }) {
                    preview = try ImageBlock(picture.data, mediaType: picture.type)
                }
            } catch is DecodedSizeLimitExceeded {
                context.warnings.warn("ODT: the preview of the embedded object '\(name)' exceeds the size limit and is dropped.")
            }
        }
        return try EmbeddedObject(data, kind: .oleStorage, width: width, height: height, preview: preview)
    }

    /// Reads a body-level `draw:frame` with an embedded image (phase AC): size, alternative text,
    /// and for an anchored frame the wrap (OF-B06), the offsets and the crop.
    private static func readImage(_ context: ReadContext, _ frame: XmlElement) throws -> ImageBlock? {
        let warnings = context.warnings
        let image = frame.firstElement(draw, "image")
        let href = image?.attribute(xlink, "href")
        guard let href, !href.isEmpty else {
            warnings.warn("ODT: a frame without an image is not mapped when reading.")
            return nil
        }

        let path = href.removingPercentEncoding ?? href
        let lookup = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        guard let entry = context.zip.allEntries.first(where: { $0.name == lookup }) else {
            warnings.warn("ODT: the image part '\(href)' is missing.")
            return nil
        }

        // Bounded while inflating: a compressed image bomb must not occupy
        // unbounded memory. An oversized image is left out instead of failing
        // the whole document; corruption propagates to the guard.
        let stored: [UInt8]
        do {
            stored = try context.media.read(
                context.zip, entry, limit: ResourceLimits.default.maxImageBytes)
        } catch is DecodedSizeLimitExceeded {
            warnings.warn("ODT: the image part '\(href)' exceeds the size limit and is not mapped.")
            return nil
        }

        guard !stored.isEmpty, let declaredType = mediaTypeOf(href) else {
            warnings.warn("ODT: the image part '\(href)' cannot be mapped.")
            return nil
        }

        // The bytes decide the type: BMP, GIF and TIFF become PNG, a picture under another name is taken as it is.
        guard let picture = ImageConversion.forReading(
            stored, declared: declaredType, format: "ODT", name: href, media: context.media, warn: { warnings.warn($0) }) else { return nil }
        let (bytes, mediaType) = picture

        let properties = frame.attribute(draw, "style-name").flatMap { context.graphicStyles[$0] }
        let anchorType = frame.attribute(text, "anchor-type")
        let anchored = anchorType != nil && anchorType != "as-char"
        let wrap = properties?.attribute(style, "wrap") ?? frame.attribute(style, "wrap")
        if anchored, let wrap, !["none", "parallel", "run-through"].contains(wrap) {
            warnings.warn("ODT: image wrap '\(wrap)' is approximated when reading.")
        }
        if anchored && anchorType != "paragraph" {
            warnings.warn("ODT: an image anchor other than paragraph is approximated when reading.")
        }
        let placement = anchored ? readFramePlacement(properties, warnings) : FloatPlacement()
        // OF-B06: run-through carries the layer in style:run-through (background = behind the text).
        let imageWrap: ImageWrap
        if !anchored {
            imageWrap = .none
        } else {
            switch wrap {
            case "none": imageWrap = .topAndBottom
            case "run-through": imageWrap = properties?.attribute(style, "run-through") == "foreground" ? .inFront : .behind
            default: imageWrap = .square
            }
        }
        let width = readImageLength(frame.attribute(svg, "width"), positive: true, warnings)
        let height = readImageLength(frame.attribute(svg, "height"), positive: true, warnings)
        let clip = properties?.attribute(fo, "clip") ?? frame.attribute(fo, "clip")
        return try ImageBlock(
            bytes, mediaType: mediaType,
            altText: frame.firstElement(svg, "title")?.text ?? frame.attribute(draw, "name"),
            width: width, height: height,
            crop: readImageCrop(clip, width, height, warnings),
            wrap: imageWrap,
            offsetX: anchored ? readImageLength(frame.attribute(svg, "x"), positive: false, warnings) : nil,
            offsetY: anchored ? readImageLength(frame.attribute(svg, "y"), positive: false, warnings) : nil,
            horizontalRelativeTo: placement.horizontalRelativeTo, verticalRelativeTo: placement.verticalRelativeTo,
            horizontalAlignment: placement.horizontalAlignment, verticalAlignment: placement.verticalAlignment)
    }

    /// The anchor and alignment of a frame from its graphic style (ADR-0038); the offsets are svg:x and svg:y.
    private static func readFramePlacement(_ properties: XmlElement?, _ warnings: Warnings) -> FloatPlacement {
        let horizontalPos = properties?.attribute(style, "horizontal-pos")
        let verticalPos = properties?.attribute(style, "vertical-pos")
        let horizontal: HorizontalAnchor?
        switch properties?.attribute(style, "horizontal-rel") {
        case nil, "paragraph", "paragraph-content": horizontal = .column
        case "page": horizontal = .page
        case "page-content": horizontal = .margin
        case "char": horizontal = .character
        default: horizontal = nil
        }
        let vertical: VerticalAnchor?
        switch properties?.attribute(style, "vertical-rel") {
        case nil, "paragraph", "paragraph-content": vertical = .paragraph
        case "page": vertical = .page
        case "page-content": vertical = .margin
        case "line": vertical = .line
        default: vertical = nil
        }
        let horizontalAlignment: HorizontalFloatAlignment?
        switch horizontalPos {
        case "left": horizontalAlignment = .left
        case "center": horizontalAlignment = .center
        case "right": horizontalAlignment = .right
        default: horizontalAlignment = nil
        }
        let verticalAlignment: VerticalFloatAlignment?
        switch verticalPos {
        case "top": verticalAlignment = .top
        case "middle": verticalAlignment = .center
        case "bottom": verticalAlignment = .bottom
        default: verticalAlignment = nil
        }
        if horizontal == nil || vertical == nil
            || (horizontalPos != nil && horizontalPos != "from-left" && horizontalAlignment == nil)
            || (verticalPos != nil && verticalPos != "from-top" && verticalAlignment == nil) {
            warnings.warn("ODT: a frame position other than page, margin, paragraph, character or line with an offset, left, centre, right, top, middle or bottom is approximated when reading.")
        }
        return FloatPlacement(
            horizontalRelativeTo: horizontal ?? .column, verticalRelativeTo: vertical ?? .paragraph,
            horizontalAlignment: horizontalAlignment, verticalAlignment: verticalAlignment)
    }

    /// An image length with a two-letter unit; an invalid value is reported and ignored.
    private static func readImageLength(_ value: String?, positive: Bool, _ warnings: Warnings) -> Length? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespaces)
        if text.count > 2, OdtStyleReading.parseFloat(String(text.dropLast(2))) != nil,
           let length = OdtStyleReading.parseLength(text), !positive || length.points > 0 {
            return length
        }
        warnings.warn("ODT: an invalid image length was ignored when reading.")
        return nil
    }

    /// `fo:clip="rect(top, right, bottom, left)"` as fractions of the frame.
    private static func readImageCrop(_ clip: String?, _ width: Length?, _ height: Length?, _ warnings: Warnings) -> ImageCrop? {
        guard let clip, !clip.isEmpty, clip != "auto" else { return nil }
        let pattern = #"^rect\(\s*([^,\s]+)[,\s]+([^,\s]+)[,\s]+([^,\s]+)[,\s]+([^,\s]+)\s*\)$"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: clip, range: NSRange(clip.startIndex..., in: clip)),
           let w = width?.points, w > 0, let h = height?.points, h > 0 {
            let values = (1...4).map { index in
                Range(match.range(at: index), in: clip).flatMap { readImageLength(String(clip[$0]), positive: false, warnings)?.points }
            }
            if values.allSatisfy({ $0.map { $0 >= 0 && $0.isFinite } ?? false }) {
                let crop = ImageCrop(left: values[3]! / w, top: values[0]! / h, right: values[1]! / w, bottom: values[2]! / h)
                if crop.left <= 0.5, crop.top <= 0.5, crop.right <= 0.5, crop.bottom <= 0.5,
                   crop.left + crop.right < 1, crop.top + crop.bottom < 1 {
                    return crop
                }
            }
        }
        warnings.warn("ODT: an image crop could not be mapped when reading.")
        return nil
    }

    private static func mediaTypeOf(_ href: String) -> ImageMediaType? {
        switch (href as NSString).pathExtension.lowercased() {
        case "png": return .png
        case "jpg", "jpeg": return .jpeg
        case "svg": return .svg
        // Converted when read (ADR-0053): rasters to PNG, metafiles to SVG; the bytes decide.
        case "gif", "bmp", "dib", "tif", "tiff", "emf", "wmf": return .png
        default: return nil
        }
    }

    // MARK: - Inline content

    private static func readParagraphContent(
        _ paragraph: XmlElement, _ context: ReadContext, _ inheritedFontSize: Length?
    ) throws -> [Inline] {
        // The runs carry their own formatting only; the paragraph's comes from its style (ADR-0010).
        var result: [Inline] = []
        try readInto(
            paragraph.children, TextRun(text: ""), inheritedFontSize, context, &result)
        return result
    }

    /// Reads inline nodes into `inlines`, keeping the read buffer in a shared
    /// reference box so that nested spans flush into the same paragraph.
    /// ODF fields the model cannot represent; their displayed text is kept and reported.
    private static let unmappedFieldElements: Set<String> = [
        "chapter", "page-continuation", "page-variable-set", "page-variable-get",
        "sheet-name", "creation-date", "creation-time", "description",
        "user-field-input", "sequence-ref", "expression", "text-input",
        "database-display", "database-next", "database-row-select", "database-row-number",
        "database-name", "table-formula", "cell-address", "measure", "time",
        "editing-duration", "editing-cycles", "print-date", "print-time", "printed-by",
        "modification-date", "modification-time", "author-name", "author-initials",
        "variable-set", "variable-get", "variable-input", "reference-ref",
    ]

    private static func readInto(
        _ nodes: [XmlNode], _ format: TextRun, _ size: Length?, _ context: ReadContext, _ inlines: inout [Inline]
    ) throws {
        let buffer = InlineBuffer()
        try readNodes(nodes, format, size, context, buffer, &inlines)
        buffer.flush(format, &inlines)
    }

    private static func readNodes(
        _ nodes: [XmlNode], _ format: TextRun, _ size: Length?, _ context: ReadContext,
        _ buffer: InlineBuffer, _ inlines: inout [Inline]
    ) throws {
        ReaderGuard.ensureStack()
        let textStyles = context.textStyles
        let warnings = context.warnings
        for node in nodes {
            if case let .text(value) = node {
                // Unformatted text stands directly in the paragraph.
                try buffer.append(value)
                continue
            }
            guard case let .element(element) = node else { continue }

            let childName = element.name
            if childName == name(text, "s") {
                let count = parseInt(element.attribute(text, "c")) ?? 1
                try buffer.append(" ", max(1, count))
            } else if childName == name(text, "tab") {
                try buffer.append("\t")
            } else if childName == name(text, "line-break") {
                try buffer.append("\n")
            } else if childName == name(text, "page-number") {
                buffer.flush(format, &inlines)
                inlines.append(PageNumberField())
            } else if childName == name(text, "page-count") {
                buffer.flush(format, &inlines)
                inlines.append(PageCountField())
            } else if childName == name(text, "date") {
                buffer.flush(format, &inlines)
                inlines.append(DateField(
                    value: parseDate(element.attribute(text, "date-value")),
                    format: element.attribute(style, "data-style-name").flatMap { context.datePictures[$0] }))
            } else if childName == name(text, "user-defined") {
                buffer.flush(format, &inlines)
                // The model rejects empty names; .NET keeps an empty-name field.
                // A missing name is malformed, so the field is dropped rather
                // than fabricating a different inline type.
                if let field = try? DocPropertyField(name: element.attribute(text, "name") ?? element.attribute(meta, "name") ?? "") {
                    inlines.append(field)
                }
            } else if childName == name(text, "user-field-get") {
                buffer.flush(format, &inlines)
                if let field = try? DocVariableField(name: element.attribute(text, "name") ?? "") {
                    inlines.append(field)
                }
            } else if let instruction = OdtFields.instruction(element) {
                buffer.flush(format, &inlines)
                if let field = try? Field(instruction: instruction, result: element.text) { inlines.append(field) }
            } else if childName == name(text, "bookmark") || childName == name(text, "bookmark-start") {
                buffer.flush(format, &inlines)
                if let bookmark = try? Bookmark(name: element.attribute(text, "name") ?? "") { inlines.append(bookmark) }
            } else if childName == name(text, "bookmark-end") {
                buffer.flush(format, &inlines)
                if let end = try? BookmarkEnd(name: element.attribute(text, "name") ?? "") { inlines.append(end) }
            } else if childName == name(text, "bookmark-ref"),
                      [nil, "page"].contains(element.attribute(text, "reference-format")) {
                buffer.flush(format, &inlines)
                let shown = element.allText
                if let field = try? PageRefField(
                    bookmarkName: element.attribute(text, "ref-name") ?? "", result: shown.isEmpty ? nil : shown) {
                    inlines.append(field)
                }
            } else if childName == name(text, "span") {
                buffer.flush(format, &inlines)
                let spanStyle = element.attribute(text, "style-name").flatMap { textStyles[$0] }
                let spanFormat = try spanStyle.map { try OdtStyleReading.formatOf($0, size) } ?? format
                // A nested span inherits the size the outer span states, or the paragraph size.
                let spanSize = OdtStyleReading.parseLength(spanStyle?.properties?.attribute(fo, "font-size"))
                    ?? spanStyle?.namedFontSize ?? size
                try readNodes(element.children, spanFormat, spanSize, context, buffer, &inlines)
                buffer.flush(spanFormat, &inlines)
            } else if childName == name(text, "a") {
                buffer.flush(format, &inlines)
                var inner: [Inline] = []
                let innerBuffer = InlineBuffer()
                try readNodes(element.children, format, size, context, innerBuffer, &inner)
                innerBuffer.flush(format, &inner)
                var href = element.attribute(xlink, "href")
                if let candidate = href, !candidate.isEmpty, !ReaderGuard.isAllowedLinkTarget(candidate) {
                    warnings.warn("ODT: a hyperlink with a disallowed target is read as text.")
                    href = nil
                }
                if let href, !href.isEmpty {
                    inlines.append(try Hyperlink(target: href, inlines: inner))
                } else {
                    inlines.append(contentsOf: inner)
                }
            } else if isDrawing(element) || childName == name(draw, "control") {
                // Read as a block-level image, shape, group or form field by readBlock.
            } else if childName.namespace == draw {
                warnUnmapped(warnings, element)
            } else if childName == name(text, "note") {
                buffer.flush(format, &inlines)
                let endnote = element.attribute(text, "note-class") == "endnote"
                var noteBlocks: [Block] = []
                if let body = element.firstElement(text, "note-body") {
                    // Paragraphs in lists, tables or indexes of the note are read as paragraphs.
                    var paragraphs: [XmlElement] = []
                    func collect(_ parent: XmlElement, inParagraph: Bool) {
                        for child in parent.elements {
                            if child.name == textList || child.name == name(table, "table") {
                                warnings.warn("ODT: a list or table in a note is read as its paragraphs.")
                            }
                            let isParagraph = child.name == textP || child.name == textH
                            if isParagraph, !inParagraph { paragraphs.append(child) }
                            collect(child, inParagraph: inParagraph || isParagraph)
                        }
                    }
                    collect(body, inParagraph: false)
                    for child in paragraphs {
                        // A note body is its own text flow: the style of the note's paragraph
                        // counts, not the style of the paragraph with the note.
                        let noteStyle = withoutBreak(try context.resolveParagraphStyle(child))
                        var childInlines: [Inline] = []
                        let childBuffer = InlineBuffer()
                        let empty = TextRun(text: "")
                        try readNodes(child.children, empty, noteStyle.fontSize ?? context.defaultFontSize, context, childBuffer, &childInlines)
                        childBuffer.flush(empty, &childInlines)
                        noteBlocks.append(Paragraph(inlines: childInlines, style: noteStyle))
                    }
                }
                inlines.append(Footnote(blocks: noteBlocks, kind: endnote ? .endnote : .footnote))
            } else if childName.namespace == text,
                      ["change-start", "change-end", "change"].contains(childName.localName) {
                // ADR-0027: an insertion is a start and an end in the text; a deletion is a point, its text lives in the region.
                guard let changeId = element.attribute(text, "change-id"),
                      let region = context.revisions.regions[changeId] else {
                    warnings.warn("ODT: a tracked change without a region is not mapped when reading.")
                    continue
                }
                guard let kind = region.kind else {
                    if childName.localName != "change-end" {
                        warnings.warn("ODT: a tracked change of the formatting is not mapped when reading.")
                    }
                    continue
                }
                buffer.flush(format, &inlines)
                if childName.localName == "change-start", kind == .insertion {
                    let id = context.revisions.next
                    context.revisions.next += 1
                    context.revisions.started[changeId] = id
                    inlines.append(try TrackedChange(id: id, kind: .insertion, author: region.author, date: region.date))
                } else if childName.localName == "change-end", let started = context.revisions.started.removeValue(forKey: changeId) {
                    inlines.append(try TrackedChangeEnd(id: started))
                } else if childName.localName == "change", kind == .deletion {
                    let id = context.revisions.next
                    context.revisions.next += 1
                    inlines.append(try TrackedChange(id: id, kind: .deletion, author: region.author, date: region.date))
                    let paragraphs = region.element.elements.filter {
                        $0.name == name(text, "p") || $0.name == name(text, "h")
                    }
                    for (index, paragraph) in paragraphs.enumerated() {
                        if index > 0 {
                            warnings.warn("ODT: a deleted text across paragraphs is read as one paragraph with line breaks.")
                            inlines.append(TextRun(text: "\n"))
                        }
                        try readNodes(paragraph.children, format, size, context, buffer, &inlines)
                        buffer.flush(format, &inlines)
                    }
                    inlines.append(try TrackedChangeEnd(id: id))
                }
            } else if childName.namespace == office,
                      childName.localName.hasPrefix("annotation") {
                if childName.localName == "annotation" {
                    if let entry = context.comments.byElement[ObjectIdentifier(element)] {
                        if !entry.isReply {
                            buffer.flush(format, &inlines)
                            inlines.append(entry.comment)
                        }
                    } else {
                        // An annotation outside content.xml (a master page): not mapped.
                        let author = element.descendants().first { $0.name == name(OdtNamespaces.dublinCore, "creator") }?
                            .text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let author, !author.isEmpty {
                            warnings.warn("ODT: the comment by '\(author)' is not mapped when reading.")
                        } else {
                            warnings.warn("ODT: a comment is not mapped when reading.")
                        }
                    }
                } else if childName.localName == "annotation-end",
                          let endName = element.attribute(office, "name"),
                          let ended = context.comments.byName[endName], !ended.isReply {
                    // The end of a commented range; one that follows its start directly leaves a point comment.
                    buffer.flush(format, &inlines)
                    if !(inlines.last === ended.comment), let end = try? CommentEnd(id: ended.comment.id) {
                        inlines.append(end)
                    }
                }
            } else {
                if childName.namespace == text, unmappedFieldElements.contains(childName.localName) {
                    // An ODF field the model cannot represent: keep its displayed text.
                    warnings.warn("ODT: the field 'text:\(childName.localName)' is not mapped when reading; its text is kept.")
                }
                // Other elements (e.g. text:bookmark-ref) are read with their
                // content; recursively so that text:s/text:tab within them are
                // preserved.
                try readNodes(element.children, format, size, context, buffer, &inlines)
            }
        }
    }

    /// A mutable text buffer shared across recursive inline reads (reference
    /// semantics), enforcing the text limit.
    private final class InlineBuffer {
        private var text = ""
        private(set) var count = 0

        func append(_ value: String) throws {
            try check(value.count)
            text += value
            count += value.count
        }

        /// Appends `value` repeated `count` times; the limit is checked before
        /// the repeat is built (so a hostile counter cannot allocate first).
        func append(_ value: Character, _ repeatCount: Int) throws {
            try check(repeatCount)
            text.append(String(repeating: String(value), count: repeatCount))
            count += repeatCount
        }

        private func check(_ additional: Int) throws {
            // Compare in a wider type so a hostile counter (e.g. `text:c` at
            // `Int.max`) cannot overflow the addition and trap.
            guard additional <= ReaderGuard.maxTextLength - count else {
                throw RegletError.validation(
                    "ODT: a paragraph exceeds the limit of \(ReaderGuard.maxTextLength) characters.")
            }
        }

        func flush(_ format: TextRun, _ inlines: inout [Inline]) {
            guard !text.isEmpty else { return }
            inlines.append(OdtStyleReading.format(text, format))
            text = ""
            count = 0
        }
    }

    /// Outline level of a heading (1–6); missing or invalid values yield 1.
    private static func outlineLevel(_ heading: XmlElement) -> HeadingLevel {
        let level = parseInt(heading.attribute(text, "outline-level")) ?? 1
        return HeadingLevel(rawValue: min(6, max(1, level))) ?? .level1
    }

    // MARK: - Number / date parsing

    /// Parses a non-negative integer with .NET's `NumberStyles.None`: digits
    /// only, no sign, no surrounding whitespace, no overflow trap.
    private static func parseInt(_ value: String?) -> Int? {
        guard let value, !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }),
              let parsed = Int(value) else {
            return nil
        }
        return parsed
    }


    /// Parses an ISO-8601 / W3CDTF timestamp like the .NET
    /// `DateTimeOffset.TryParse(..., RoundtripKind)`.
    private static func parseDate(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }

        // Fractional seconds without an offset (LibreOffice writes nine digits): parse the whole
        // seconds below and add the fraction.
        if let dot = text.lastIndex(of: "."), text[text.index(after: dot)...].allSatisfy(\.isNumber),
           text.distance(from: dot, to: text.endIndex) > 1, text[..<dot].contains("T"),
           let whole = parseDate(String(text[..<dot])), let fraction = Double("0" + text[dot...]) {
            return whole.addingTimeInterval(fraction)
        }

        let fallback = DateFormatter()
        fallback.locale = Locale(identifier: "en_US_POSIX")
        // .NET's DateTimeOffset.TryParse treats an offset-less timestamp as
        // local time.
        fallback.timeZone = TimeZone.current
        for format in [
            "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd",
        ] {
            fallback.dateFormat = format
            if let date = fallback.date(from: text) { return date }
        }
        return nil
    }

    // MARK: - XML

    /// A template of styles only (LibreOffice's Default, Modern and Simple) has no content.xml; LibreOffice opens it as an
    /// empty document with its styles and page layout. Without styles.xml either the package holds no document.
    private static func emptyContent(_ zip: ZipReader, _ warnings: Warnings) throws -> XmlElement? {
        guard zip.allEntries.contains(where: { $0.name == "styles.xml" }) else { return nil }
        warnings.warn("ODT: the package has no content.xml (a template of styles only); it is read as an empty document.")
        let o = OdtNamespaces.office
        return try XmlPullParser.parse(Array("<office:document-content xmlns:office=\"\(o)\"><office:body><office:text/></office:body></office:document-content>".utf8))
    }

    private static func readXml(_ zip: ZipReader, _ part: String) throws -> XmlElement? {
        guard let entry = zip.allEntries.first(where: { $0.name == part }) else {
            return nil
        }
        let bytes = try ReaderGuard.readBoundedBytes(
            zip, entry, limit: ReaderGuard.maxDecodedBytes)
        return try XmlPullParser.parse(bytes, options: odfNamespaces)
    }

    /// Older documents (among them templates LibreOffice still ships) declare fo: and svg: with the W3C namespaces;
    /// LibreOffice reads them as the ODF ones. Without this the positions, sizes, margins and fonts in them were lost.
    static let odfNamespaces = XmlParserOptions(namespaceAliases: [
        "http://www.w3.org/1999/XSL/Format": OdtNamespaces.fo,
        "http://www.w3.org/2000/svg": OdtNamespaces.svg,
    ])

    /// Collects read warnings as unique messages (a document reports each
    /// unmappable feature once).
    private final class Warnings {
        private(set) var items: [ReadWarning] = []
        // Beside the list: searching it for each of many different warnings was quadratic.
        private var seen = Set<String>()

        func warn(_ message: String) {
            if seen.insert(message).inserted {
                items.append(ReadWarning(message))
            }
        }
    }

    private struct SectionProps {
        let pageSize: PageSize
        let margins: PageMargins
        let orientation: PageOrientation
        let pageBorders: PageBorders?
    }
}
