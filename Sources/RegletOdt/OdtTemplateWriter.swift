import Foundation
import RegletCore
import RegletXml

/// Writes a `PortableDocument` based on an ODT template: the package of the
/// template is adopted, the `{{Name}}` placeholders in `content.xml` are bound,
/// and for inserted content automatic styles, images and manifest entries are
/// added. Named styles, headers/footers and page design of the template are
/// preserved.
enum OdtTemplateWriter {
    private static let office = OdtNamespaces.office
    private static let text = OdtNamespaces.text
    private static let table = OdtNamespaces.table
    private static let style = OdtNamespaces.style
    private static let manifest = OdtNamespaces.manifest
    private static let fo = OdtNamespaces.fo

    private static let contentPart = "content.xml"
    private static let stylesPart = "styles.xml"
    private static let manifestPart = "META-INF/manifest.xml"

    private static let fragmentNamespaces: [(prefix: String, uri: String)] = [
        ("office", OdtNamespaces.office),
        ("text", OdtNamespaces.text),
        ("table", OdtNamespaces.table),
        ("style", OdtNamespaces.style),
        ("fo", OdtNamespaces.fo),
        ("draw", OdtNamespaces.draw),
        ("svg", OdtNamespaces.svg),
        ("xlink", OdtNamespaces.xlink),
    ]

    /// Builds the bound template package.
    /// - Throws: `RegletError.validation` if the template is not a valid
    ///   ODF package or contains invalid XML.
    static func build(
        _ document: PortableDocument,
        _ template: DocumentTemplate,
        _ options: OdtWriteOptions,
        _ handler: UnsupportedFeatureHandler,
        isCancelled: () -> Bool
    ) throws -> [UInt8] {
        do {
            return try buildCore(document, template, options, handler, isCancelled: isCancelled)
        } catch let error as RegletError {
            throw error
        } catch let error as XmlError {
            throw RegletError.validation(
                "The ODT template contains invalid XML. (\(error.message))")
        } catch {
            throw RegletError.validation("The ODT template is not a valid ODF package.")
        }
    }

    private static func buildCore(
        _ document: PortableDocument,
        _ template: DocumentTemplate,
        _ options: OdtWriteOptions,
        _ handler: UnsupportedFeatureHandler,
        isCancelled: () -> Bool
    ) throws -> [UInt8] {
        try DocumentLimits.enforce(document, limits: options.limits)
        if isCancelled() {
            throw RegletError.write("The write operation was cancelled.")
        }

        try template.validateTypes()

        let source = try ZipReader(template.rawData)
        guard let contentBytes = try readPart(source, contentPart) else {
            throw RegletError.validation("The ODT template contains no content.xml.")
        }
        let content = TemplateXmlElement.from(try TemplatePackage.loadXml(contentBytes))

        let bodyBlocks = document.sections.flatMap { $0.blocks }
        var bindings = template.placeholders
        var bodySections: [TemplateXmlElement] = []
        var perSection = false
        if let bodyName = template.bodyPlaceholder {
            if document.sections.count > 1 {
                let sections = try body(content).elements(text, "section")
                perSection = sections.count == document.sections.count
                    && sections.allSatisfy { containsPlaceholder($0, bodyName) }
                if perSection { bodySections = sections }
            }

            if perSection {
                // The body placeholder occurs once per template section; each occurrence receives
                // the blocks of the model section at the same position (S02/S03).
                bindings[bodyName] = nil
            } else {
                bindings[bodyName] = TemplateContent.fromBlocks(bodyBlocks)
                if document.sections.count > 1 {
                    try handler.report("ODT: multiple sections in the template are merged into one area.")
                }
            }
        }

        // All blocks that are produced (for styles, images, table names).
        var insertedBlocks: [Block] = []
        for name in bindings.keys.sorted() {
            let contentValue = bindings[name]!
            if contentValue.kind == .block {
                insertedBlocks.append(contentsOf: contentValue.blocks)
            } else {
                insertedBlocks.append(Paragraph(inlines: contentValue.inlines))
            }
        }
        if template.bodyPlaceholder == nil || perSection { insertedBlocks.append(contentsOf: bodyBlocks) }
        if TableScan.enumerate(insertedBlocks).contains(where: { ($0.cornerRadius?.points ?? 0) > 0 }) {
            try handler.report("ODT: rounded table corners are not supported; the table is written with square corners.")
        }
        let fieldMessages = Set(BookmarkScan.collect([insertedBlocks]).fields.filter { OdtFields.map($0.instruction) == nil }
            .map { "ODT: the field '\($0.instruction)' is written as text; ODF has no element for it." })
        for message in fieldMessages.sorted() { try handler.report(message) }

        var stylesXml = try readPart(source, stylesPart).map { TemplateXmlElement.from(try TemplatePackage.loadXml($0)) }
        var stylesChanged = false
        if options.autoHyphenation, let stylesXml {
            OdtStylesWriter.ensureHyphenation(stylesXml)
            stylesChanged = true
        }

        let availableWidth = templateContentWidth(content, stylesXml)

        var additions: [(partName: String, mediaType: String, data: [UInt8])] = []
        let images = try registerImages(source, insertedBlocks, options, &additions)

        let prefixes = choosePrefixes(content, stylesXml)
        let defaultFontSize = document.defaults.fontSize.points
        let textStyles = OdtAutomaticStyles.collect(
            insertedBlocks, prefix: prefixes.text,
            characterStyles: document.characterStyles, defaultFontSize: defaultFontSize)
        let paragraphStyles = OdtParagraphStyles.collect(
            [insertedBlocks], prefix: prefixes.paragraph, bands: false, defaultFontSize: defaultFontSize,
            styles: document.styles, sourceStyles: document.sourceStyles)
        paragraphStyles.characterStyles = document.characterStyles
        let bookmarks = BookmarkScan.collect(document)
        paragraphStyles.bookmarkRanges = bookmarks.rangeNames
        paragraphStyles.fields = FieldContext.fromMetadata(document.metadata)
        paragraphStyles.images = images
        let columnWidths = try OdtContentWriter.collectTemplateColumnWidths(
            insertedBlocks, availableWidth)
        let needsPageBreakStyle = insertedBlocks.contains(where: containsPageBreak)

        let styleFragment = try XmlFragment.write(
            { writer in
                try OdtContentWriter.writeTemplateAutomaticStyles(
                    writer, textStyles, paragraphStyles, columnWidths,
                    needsPageBreakStyle: needsPageBreakStyle, options.invalidXmlCharacters,
                    NumberingLookup(document.numbering), ListScan.collect(insertedBlocks))
            }, namespaces: fragmentNamespaces)
            .compactMap { $0.element }
            .map { TemplateXmlElement.from($0) }

        let renameMap = renameCollidingStyles(content, stylesXml, styleFragment)
        applyStyleRenames(styleFragment, renameMap)
        appendAutomaticStyles(content, styleFragment.map { $0.clone() })

        let binder = OdtTemplateBinder(
            content, textStyles, paragraphStyles, images, availableWidth,
            options.invalidXmlCharacters, renameMap, template.conditions, template.repeats,
            template.regionData(), handler, document.numbering, options.limits)
        var found = Set<String>()
        if perSection, let sectionPlaceholder = template.bodyPlaceholder {
            for index in bodySections.indices {
                var sectionBindings = bindings
                sectionBindings[sectionPlaceholder] = TemplateContent.fromBlocks(document.sections[index].blocks)
                found.formUnion(try binder.bind(body: bodySections[index], sectionBindings))
            }
        } else {
            found.formUnion(try binder.bind(content, bindings))
        }

        if let placeholder = template.bodyPlaceholder, !found.contains(placeholder) {
            try handler.report(
                "ODT: body placeholder '{{\(placeholder)}}' was not found in the template; the content is appended.")
            try binder.append(content, bodyBlocks)
        } else if template.bodyPlaceholder == nil, !bodyBlocks.isEmpty {
            try binder.append(content, bodyBlocks)
        }

        // The character styles of the model that the template lacks are added, so the span styles
        // that name them as parent resolve; a style the template defines stays the template's.
        if let stylesXml, try addMissingCharacterStyles(stylesXml, document) { stylesChanged = true }

        if let current = stylesXml {
            let bandNames: Set<String> = ["header", "header-left", "header-first", "footer", "footer-left", "footer-first"]
            let bands = current.descendants().filter { $0.name.namespace == style && bandNames.contains($0.name.localName) }
            let bandBinder = OdtTemplateBinder(
                current, textStyles, paragraphStyles, images, availableWidth,
                options.invalidXmlCharacters, renameMap, template.conditions, template.repeats,
                template.regionData(), handler, document.numbering, options.limits)
            var modified = false
            for band in bands {
                if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
                guard band.descendantTexts().map(\.value).joined().contains("{{") else { continue }
                found.formUnion(try bandBinder.bind(body: band, template.placeholders))
                modified = true
            }
            if modified {
                appendAutomaticStyles(current, styleFragment)
                stylesChanged = true
            }
            if !stylesChanged { stylesXml = nil }
        }

        try reportMissingBindings(template, found, handler)

        let manifestElement: TemplateXmlElement?
        if let manifestBytes = try readPart(source, manifestPart) {
            manifestElement = TemplateXmlElement.from(try TemplatePackage.loadXml(manifestBytes))
        } else {
            manifestElement = nil
        }
        if source.contains(OdtSignatureWriter.signaturePartName) {
            try handler.report("ODT: the signature of the template is removed; it does not cover the filled document.")
        }
        if let manifestElement {
            for entry in manifestElement.elements(manifest, "file-entry") {
                let path = entry.attribute(manifest, "full-path")
                if path == OdtSignatureWriter.signaturePartName || path == thumbnailPart || path == "Thumbnails/" {
                    entry.removeFromParent()
                }
            }
            for addition in additions {
                let entry = TemplateXmlElement(name: XmlName(namespace: manifest, localName: "file-entry"))
                entry.setAttribute(manifest, "full-path", addition.partName)
                entry.setAttribute(manifest, "media-type", addition.mediaType)
                manifestElement.appendChild(entry)
            }
        }

        return try writePackage(source, content, stylesXml, manifestElement, additions)
    }

    private static let thumbnailPart = "Thumbnails/thumbnail.png"

    private static func body(_ content: TemplateXmlElement) throws -> TemplateXmlElement {
        guard let body = content.element(office, "body")?.element(office, "text") else {
            throw RegletError.validation("The ODT template contains no body (office:text).")
        }
        return body
    }

    /// Whether a section contains the marker of a placeholder in its text.
    private static func containsPlaceholder(_ section: TemplateXmlElement, _ name: String) -> Bool {
        guard let marker = try? DocumentTemplate.marker(name) else { return false }
        return section.descendantTexts().map(\.value).joined().contains(marker)
    }

    /// Reports bindings whose placeholder never occurred in the body or a band. Without this the
    /// caller's content would be dropped silently.
    private static func reportMissingBindings(
        _ template: DocumentTemplate, _ found: Set<String>, _ handler: UnsupportedFeatureHandler
    ) throws {
        for name in template.placeholders.keys.sorted() where !found.contains(name) && name != template.bodyPlaceholder {
            try handler.report("ODT: the bound placeholder '{{\(name)}}' is not present in the template; its content is not written.")
        }
    }

    /// Adds the missing character styles to the template's styles; returns whether any was added.
    private static func addMissingCharacterStyles(
        _ styles: TemplateXmlElement, _ document: PortableDocument
    ) throws -> Bool {
        let existing = Set(styles.descendants(OdtNamespaces.style, "style")
            .filter { $0.attribute(OdtNamespaces.style, "family") == "text" }
            .compactMap { $0.attribute(OdtNamespaces.style, "name") })
        let missing = document.characterStyles.filter { !existing.contains($0.name) }
        guard !missing.isEmpty else { return false }

        let container: TemplateXmlElement
        if let found = styles.element(office, "styles") {
            container = found
        } else {
            // ODF order: font-face-decls, styles, automatic-styles, master-styles.
            container = TemplateXmlElement(name: XmlName(namespace: office, localName: "styles", prefix: "office"))
            let fonts = styles.children.firstIndex {
                ($0 as? TemplateXmlElement)?.name == XmlName(namespace: office, localName: "font-face-decls")
            }
            styles.insertChild(container, at: fonts.map { $0 + 1 } ?? 0)
        }
        let defaultFontSize = document.defaults.fontSize.points
        for element in try XmlFragment.write(
            { writer in OdtStylesWriter.writeNamedCharacterStyles(writer, missing, defaultFontSize) },
            namespaces: fragmentNamespaces).compactMap({ $0.element }) {
            container.appendChild(TemplateXmlElement.from(element))
        }
        return true
    }

    private static func registerImages(
        _ source: ZipReader,
        _ blocks: [Block],
        _ options: OdtWriteOptions,
        _ additions: inout [(partName: String, mediaType: String, data: [UInt8])]
    ) throws -> [ObjectIdentifier: OdtImageResource] {
        var resources: [ObjectIdentifier: OdtImageResource] = [:]
        var used = Set(source.allEntries.map { $0.name })

        for image in OdtImageResources.enumerateImages(blocks) {
            let key = ObjectIdentifier(image)
            if resources[key] != nil { continue }
            try ImageGuard.check(image, limits: options.limits)
            let (fileExtension, mediaType) = OdtImageResources.media(of: image.mediaType)
            let partName = nextPictureName(&used, fileExtension)
            resources[key] = OdtImageResource(partName: partName, mediaType: mediaType, index: resources.count + 1, image: image)
            additions.append((partName, mediaType, image.data))
        }
        return resources
    }

    private static func nextPictureName(_ used: inout Set<String>, _ fileExtension: String) -> String {
        var index = 1
        while true {
            let name = "Pictures/image\(index).\(fileExtension)"
            if used.insert(name).inserted { return name }
            index += 1
        }
    }

    /// Chooses style prefixes that do not yet occur in the template.
    private static func choosePrefixes(
        _ content: TemplateXmlElement, _ styles: TemplateXmlElement?
    ) -> (text: String, paragraph: String) {
        var existing = existingStyleNames(content)
        if let styles { existing.formUnion(existingStyleNames(styles)) }
        var attempt = 0
        while true {
            let suffix = attempt == 0 ? "PD" : "PD\(attempt)"
            let textPrefix = suffix + "T"
            let paragraphPrefix = suffix + "P"
            if !existing.contains(where: { $0.hasPrefix(textPrefix) || $0.hasPrefix(paragraphPrefix) }) {
                return (textPrefix, paragraphPrefix)
            }
            attempt += 1
        }
    }

    /// Renames generated styles whose name already occurs in the template and
    /// returns the mapping (generated name → final name).
    private static func renameCollidingStyles(
        _ content: TemplateXmlElement, _ styles: TemplateXmlElement?, _ styleFragment: [TemplateXmlElement]
    ) -> [String: String] {
        var existing = existingStyleNames(content)
        if let styles { existing.formUnion(existingStyleNames(styles)) }
        var map: [String: String] = [:]

        for element in styleFragment {
            guard let nameAttribute = element.attribute(style, "name"),
                  existing.contains(nameAttribute) else { continue }
            var index = 2
            while true {
                let candidate = nameAttribute + "_PD" + (index == 2 ? "" : String(index))
                if existing.insert(candidate).inserted {
                    map[nameAttribute] = candidate
                    element.setAttribute(style, "name", candidate)
                    break
                }
                index += 1
            }
        }
        return map
    }

    private static func applyStyleRenames(
        _ styleFragment: [TemplateXmlElement], _ map: [String: String]
    ) {
        guard !map.isEmpty else { return }
        for element in styleFragment {
            for node in element.descendantsAndSelf() {
                for index in node.attributes.indices
                where node.attributes[index].name.localName == "style-name" {
                    if let mapped = map[node.attributes[index].value] {
                        node.attributes[index] = XmlAttribute(
                            name: node.attributes[index].name, value: mapped)
                    }
                }
            }
        }
    }

    private static func existingStyleNames(_ content: TemplateXmlElement) -> Set<String> {
        var names = Set<String>()
        if let automaticStyles = content.element(office, "automatic-styles") {
            for element in automaticStyles.children {
                if let element = element as? TemplateXmlElement,
                   let name = element.attribute(style, "name") {
                    names.insert(name)
                }
            }
        }
        return names
    }

    private static func appendAutomaticStyles(
        _ content: TemplateXmlElement, _ styleFragment: [TemplateXmlElement]
    ) {
        let automaticStyles: TemplateXmlElement
        if let existing = content.element(office, "automatic-styles") {
            automaticStyles = existing
        } else {
            automaticStyles = TemplateXmlElement(name: XmlName(namespace: office, localName: "automatic-styles", prefix: "office"))
            if let body = content.element(office, "body") {
                body.addBeforeSelf(automaticStyles)
            } else {
                content.appendChild(automaticStyles)
            }
        }
        for element in styleFragment { automaticStyles.appendChild(element) }
    }

    /// Available text width from the template's page template (fallback: A4 with 1 inch margin).
    private static func templateContentWidth(
        _ content: TemplateXmlElement, _ styles: TemplateXmlElement?
    ) -> Double {
        for document in [styles, content] {
            guard let document else { continue }
            // The layout of the page style the text uses, not the first one in the file.
            let masters = document.descendants(style, "master-page")
            let master = masters.first { $0.attribute(style, "name") == "Standard" } ?? masters.first
            let layoutName = master?.attribute(style, "page-layout-name")
            let layouts = document.descendants(style, "page-layout")
            let layout = layouts.first { $0.attribute(style, "name") == layoutName } ?? layouts.first
            guard let properties = layout?.element(style, "page-layout-properties") else { continue }
            let width = parseLength(properties.attribute(fo, "page-width"))
            let left = parseLength(properties.attribute(fo, "margin-left")) ?? 0
            let right = parseLength(properties.attribute(fo, "margin-right")) ?? 0
            if let width, width > 0 { return max(1, width - left - right) }
        }
        return PageSize.a4.width.points - PageMargins.normal.left.points - PageMargins.normal.right.points
    }

    private static func parseLength(_ value: String?) -> Double? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let unit = text.count >= 2 ? String(text.suffix(2)) : "cm"
        let numberText = text.count >= 2 ? String(text.dropLast(2)) : ""
        if Double(numberText).map({ $0.isFinite }) == true {
            let number = Double(numberText)!
            switch unit {
            case "cm": return number * (72.0 / 2.54)
            case "mm": return number * (72.0 / 25.4)
            case "in": return number * 72.0
            case "pt": return number
            case "pc": return number * 12.0
            default: return number * (72.0 / 2.54)
            }
        }
        // A bare number is interpreted as centimeters, like .NET's fallback.
        guard let raw = Double(text), raw.isFinite else { return nil }
        return raw * (72.0 / 2.54)
    }

    private static func containsPageBreak(_ block: Block) -> Bool {
        switch block {
        case is PageBreak, is ColumnBreak: return true
        case let list as ListBlock:
            return list.items.contains { $0.blocks.contains(where: containsPageBreak) }
        case let table as TableBlock:
            return table.rows.contains { $0.cells.contains { $0.blocks.contains(where: containsPageBreak) } }
        default: return false
        }
    }

    private static func writePackage(
        _ source: ZipReader,
        _ content: TemplateXmlElement,
        _ styles: TemplateXmlElement?,
        _ manifest: TemplateXmlElement?,
        _ additions: [(partName: String, mediaType: String, data: [UInt8])]
    ) throws -> [UInt8] {
        let writer = ZipWriter()
        // ODF package rule: mimetype MUST be the first entry and uncompressed.
        _ = try writer.add("mimetype", Array(OdtNamespaces.mimeType.utf8), store: true)

        for entry in source.allEntries {
            // A signature does not match the filled document, and the preview shows the empty template.
            if entry.name == "mimetype" || entry.name.hasSuffix("/") || entry.name.isEmpty
                || entry.name == OdtSignatureWriter.signaturePartName || entry.name == thumbnailPart {
                continue
            }
            let data: [UInt8]
            switch (entry.name, manifest) {
            case (contentPart, _):
                data = try content.serialized()
            case (stylesPart, _) where styles != nil:
                data = try styles!.serialized()
            case (manifestPart, let manifest?):
                data = try manifest.serialized()
            default:
                data = try TemplatePackage.readEntry(source, entry)
            }
            try writer.add(entry.name, data)
        }

        for addition in additions {
            try writer.add(addition.partName, addition.data)
        }
        return writer.finalize()
    }

    private static func readPart(_ source: ZipReader, _ name: String) throws -> [UInt8]? {
        guard let entry = source.allEntries.first(where: { $0.name == name }) else { return nil }
        return try TemplatePackage.readEntry(source, entry)
    }
}
