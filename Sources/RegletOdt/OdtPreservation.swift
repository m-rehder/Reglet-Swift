import RegletCore
import RegletXml

/// AF11–AF13: the preserving-read paths of the ODT writer. Everything here
/// works on the opaque source package the reader stored on the model: carry
/// over unmodelled parts byte-identically, adopt the source styles when the
/// model did not change them, and re-emit unchanged body blocks verbatim so
/// their unmodelled XML survives a partial edit.
enum OdtPreservation {
    /// The source `content.xml` block elements that may be re-emitted verbatim
    /// plus the automatic-style maxima the generated names must stay above.
    struct PreservedBody {
        let blocks: [ObjectIdentifier: XmlElement]
        let paragraphStart: Int
        let textStart: Int
        let cellStyleStart: Int
        let rowStyleStart: Int
        let tableStyleStart: Int
        let tableBreakStart: Int
        let tableNameStart: Int
        /// Automatic style names a kept block may reference.
        let styleNames: Set<String>
        /// The source automatic style elements (their names collide with none of
        /// the generated ones because the counters start above the maxima).
        let styleElements: [XmlElement]
    }

    private static let office = OdtNamespaces.office
    private static let text = OdtNamespaces.text
    private static let table = OdtNamespaces.table
    private static let style = OdtNamespaces.style
    private static let draw = OdtNamespaces.draw
    private static let xlink = OdtNamespaces.xlink
    private static let manifest = OdtNamespaces.manifest

    // MARK: - Source access

    private static func readPart(_ zip: ZipReader, _ name: String) throws -> [UInt8]? {
        guard let entry = zip.allEntries.first(where: { $0.name == name }) else { return nil }
        return try TemplatePackage.readEntry(zip, entry)
    }

    /// The media types declared in the source manifest (part name → media type).
    static func readManifestMediaTypes(_ zip: ZipReader) -> [String: String] {
        guard let bytes = try? readPart(zip, "META-INF/manifest.xml"),
              let root = try? TemplatePackage.loadXml(bytes) else { return [:] }
        var result: [String: String] = [:]
        for entry in root.elements(manifest, "file-entry") {
            let path = entry.attribute(manifest, "full-path")
            let mediaType = entry.attribute(manifest, "media-type")
            if let path, !path.isEmpty, let mediaType {
                result[path] = mediaType
            }
        }
        return result
    }

    // MARK: - AF12/AF13: preserved body blocks

    /// Computes the source `content.xml` block elements that may be re-emitted
    /// verbatim for a changed single-section body — top-level blocks that are
    /// still the reader's instances (reference equality) and reference no
    /// automatic/named style or link (so they stay valid when the automatic
    /// styles are regenerated). Returns nil when the mapping is not 1:1.
    static func computePreservedBody(_ document: PortableDocument) -> PreservedBody? {
        guard let sourcePackage = document.sourcePackage, !sourcePackage.isEmpty,
              let sourceSections = document.sourceSections,
              sourceSections.count == 1, document.sections.count == 1 else { return nil }

        let sourceBlocks = sourceSections[0].blocks
        let currentBlocks = document.sections[0].blocks
        guard !sourceBlocks.isEmpty, sourceBlocks.count == currentBlocks.count else { return nil }

        guard let source = try? ZipReader(sourcePackage),
              let contentBytes = try? readPart(source, "content.xml"),
              let root = try? TemplatePackage.loadXml(contentBytes),
              let body = root.firstElement(office, "body")?.firstElement(office, "text") else {
            return nil
        }
        let container = body.elements(text, "section").first ?? body
        let elements = container.elements
        let styles = readStyleInfo(root.firstElement(office, "automatic-styles"), elements)

        guard elements.count == sourceBlocks.count else { return nil }

        // The list styles the writer regenerates: one per numbering definition a list uses
        // (OF-B01). A preserved block may only reference one of them, otherwise its style
        // reference would dangle.
        let numbering = NumberingLookup(document.numbering)
        var listStyles = Set<String>()
        for list in document.sections.flatMap({ ListScan.collect($0.blocks) }) {
            guard let definition = try? numbering.definition(list) else { return nil }
            listStyles.insert(definition.name)
        }

        var result: [ObjectIdentifier: XmlElement] = [:]
        for index in 0..<sourceBlocks.count {
            if currentBlocks[index] === sourceBlocks[index],
               isSelfContained(elements[index], styles.names, listStyles) {
                result[ObjectIdentifier(currentBlocks[index])] = elements[index]
            }
        }
        guard !result.isEmpty else { return nil }

        return PreservedBody(
            blocks: result,
            paragraphStart: styles.paragraphStart, textStart: styles.textStart,
            cellStyleStart: styles.cellStyleStart, rowStyleStart: styles.rowStyleStart,
            tableStyleStart: styles.tableStyleStart, tableBreakStart: styles.tableBreakStart,
            tableNameStart: styles.tableNameStart, styleNames: styles.names,
            styleElements: styles.elements)
    }

    private struct StyleInfo {
        var names: Set<String> = []
        var elements: [XmlElement] = []
        var paragraphStart = 0
        var textStart = 0
        var cellStyleStart = 0
        var rowStyleStart = 0
        var tableStyleStart = 0
        var tableBreakStart = 0
        var tableNameStart = 0
    }

    /// Reads the source automatic paragraph (`P`)/text (`T`) styles a kept block
    /// may reference: their elements are preserved and the generated names start
    /// above the maxima.
    private static func readStyleInfo(_ automaticStyles: XmlElement?, _ elements: [XmlElement]) -> StyleInfo {
        var info = StyleInfo()
        if let automaticStyles {
            for element in automaticStyles.elements(style, "style") {
                guard let name = element.attribute(style, "name") else { continue }
                if let number = numberedName(name, "P") {
                    info.names.insert(name); info.elements.append(element)
                    info.paragraphStart = max(info.paragraphStart, number)
                } else if let number = numberedName(name, "T") {
                    info.names.insert(name); info.elements.append(element)
                    info.textStart = max(info.textStart, number)
                } else if let number = numberedName(name, "TC") {
                    info.names.insert(name); info.elements.append(element)
                    info.cellStyleStart = max(info.cellStyleStart, number)
                } else if let number = numberedName(name, "TR") {
                    info.names.insert(name); info.elements.append(element)
                    info.rowStyleStart = max(info.rowStyleStart, number)
                } else if let number = numberedName(name, "TT") {
                    info.names.insert(name); info.elements.append(element)
                    info.tableStyleStart = max(info.tableStyleStart, number)
                } else if let number = numberedName(name, "TB") {
                    info.names.insert(name); info.elements.append(element)
                    info.tableBreakStart = max(info.tableBreakStart, number)
                }
            }
        }

        // Generated table names (Table1, …) start above the source ones, so a
        // preserved table keeps its name without a duplicate.
        for element in elements {
            for tableElement in element.descendantsAndSelf()
            where tableElement.name == XmlName(namespace: table, localName: "table") {
                if let name = tableElement.attribute(table, "name"),
                   let number = numberedName(name, "Table") {
                    info.tableNameStart = max(info.tableNameStart, number)
                }
            }
        }
        return info
    }

    /// A numbered automatic name (`P1`, `Table2`, …): the prefix followed by
    /// digits only (like .NET `NumberStyles.None`).
    private static func numberedName(_ name: String, _ prefix: String) -> Int? {
        guard name.count > prefix.count, name.hasPrefix(prefix) else { return nil }
        let suffix = name[name.index(name.startIndex, offsetBy: prefix.count)...]
        guard !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(suffix)
    }

    /// Whether a source block's XML references only things that survive the
    /// rewrite: fixed/model-derived table/list/heading attributes and source
    /// automatic styles are safe; drawings and relationships are not.
    private static func isSelfContained(
        _ element: XmlElement, _ sourceStyleNames: Set<String>, _ listStyles: Set<String>
    ) -> Bool {
        let markers = element.descendantsAndSelf().filter {
            $0.name.namespace == text && ($0.name.localName == "bookmark-start" || $0.name.localName == "bookmark-end")
        }
        let starts = Set(markers.filter { $0.name.localName == "bookmark-start" }.compactMap { $0.attribute(text, "name") })
        let ends = Set(markers.filter { $0.name.localName == "bookmark-end" }.compactMap { $0.attribute(text, "name") })
        if starts != ends { return false }
        for node in element.descendantsAndSelf() {
            if node.name == XmlName(namespace: draw, localName: "frame") { return false }
            // Tracked changes are modelled (ADR-0027): the regions and their markers are written from the model.
            if node.name.namespace == text, ["change-start", "change-end", "change"].contains(node.name.localName) {
                return false
            }

            for attribute in node.attributes {
                if attribute.name.namespace == draw || attribute.name.namespace == xlink {
                    return false
                }

                if attribute.name.namespace == table {
                    let local = attribute.name.localName
                    if local == "name" && node.name == XmlName(namespace: table, localName: "table") {
                        continue
                    }
                    if local == "style-name" && node.name == XmlName(namespace: table, localName: "table")
                        && sourceStyleNames.contains(attribute.value) {
                        continue
                    }
                    if local == "style-name" && node.name == XmlName(namespace: table, localName: "table-column")
                        && isColumnStyle(attribute.value) {
                        continue
                    }
                    if local == "style-name" && node.name == XmlName(namespace: table, localName: "table-cell")
                        && (isFixedCellStyle(attribute.value) || sourceStyleNames.contains(attribute.value)) {
                        continue
                    }
                    if local == "style-name" && node.name == XmlName(namespace: table, localName: "table-row")
                        && sourceStyleNames.contains(attribute.value) {
                        continue
                    }
                    if (local == "number-columns-spanned" || local == "number-rows-spanned")
                        && node.name == XmlName(namespace: table, localName: "table-cell") {
                        continue
                    }
                    return false
                }

                if attribute.name.namespace != text { continue }
                let local = attribute.name.localName

                // A plain heading is safe: the writer always emits Heading1..6.
                if node.name == XmlName(namespace: text, localName: "h") && local == "outline-level" {
                    continue
                }
                // List styles the writer regenerates; the start value is model data.
                if local == "style-name" && node.name == XmlName(namespace: text, localName: "list")
                    && listStyles.contains(attribute.value) {
                    continue
                }
                if local == "start-value" && node.name == XmlName(namespace: text, localName: "list-item") {
                    continue
                }
                // Automatic paragraph/text styles are preserved with the source names.
                if local == "style-name"
                    && (node.name == XmlName(namespace: text, localName: "p")
                        || node.name == XmlName(namespace: text, localName: "span")
                        || node.name == XmlName(namespace: text, localName: "h"))
                    && (sourceStyleNames.contains(attribute.value)
                        || (node.name == XmlName(namespace: text, localName: "h")
                            && isHeadingStyle(attribute.value))) {
                    continue
                }
                return false
            }
        }
        return true
    }

    private static func isHeadingStyle(_ name: String) -> Bool {
        ["Heading1", "Heading2", "Heading3", "Heading4", "Heading5", "Heading6"].contains(name)
    }

    private static func isColumnStyle(_ name: String) -> Bool {
        name.hasPrefix("co") && name.hasSuffix("cm")
    }

    private static func isFixedCellStyle(_ name: String) -> Bool {
        ["Cell", "CellR", "CellU", "CellRU"].contains(name)
    }

    // MARK: - AF13: styles/settings adoption

    /// Whether the source styles part may be adopted: the model adds no named
    /// styles, the defaults are unchanged and the section layout/bands are
    /// unchanged (they are written into styles.xml).
    static func sourceStylesPreserved(_ document: PortableDocument) -> Bool {
        document.styles.isEmpty
            && document.defaults == DocumentDefaults.default
            && sectionsLayoutUnchanged(document)
    }

    private static func sectionsLayoutUnchanged(_ document: PortableDocument) -> Bool {
        guard let source = document.sourceSections, source.count == document.sections.count else {
            return false
        }
        for index in 0..<source.count {
            let before = source[index]
            let after = document.sections[index]
            if before.pageSize != after.pageSize
                || before.margins != after.margins
                || before.orientation != after.orientation
                || before.textColumns != after.textColumns
                || before.pageNumberStart != after.pageNumberStart
                || before.lineNumbering != after.lineNumbering
                || before.pageBorders != after.pageBorders
                || before.startType != after.startType
                || !headerFooterEqual(before.header, after.header)
                || !headerFooterEqual(before.footer, after.footer)
                || !headerFooterEqual(before.firstHeader, after.firstHeader)
                || !headerFooterEqual(before.firstFooter, after.firstFooter)
                || !headerFooterEqual(before.evenHeader, after.evenHeader)
                || !headerFooterEqual(before.evenFooter, after.evenFooter) {
                return false
            }
        }
        return true
    }

    private static func headerFooterEqual(_ lhs: HeaderFooter?, _ rhs: HeaderFooter?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (lhs?, rhs?): return lhs === rhs
        default: return false
        }
    }

    /// Writes a source part verbatim if the source is an ODT and contains it.
    static func tryPreserveSourcePart(
        _ package: OdtPackageWriter, _ document: PortableDocument, _ partName: String,
        autoHyphenation: Bool = false
    ) throws -> Bool {
        guard let sourcePackage = document.sourcePackage, !sourcePackage.isEmpty,
              let source = try? ZipReader(sourcePackage),
              source.contains("content.xml"),
              let entry = source.allEntries.first(where: { $0.name == partName }) else {
            return false
        }

        let mediaTypes = readManifestMediaTypes(source)
        let mediaType = mediaTypes[partName].flatMap { $0.isEmpty ? nil : $0 } ?? OdtNamespaces.xmlContentType
        var data = try TemplatePackage.readEntry(source, entry)
        if autoHyphenation && partName == "styles.xml" {
            let styles = TemplateXmlElement.from(try TemplatePackage.loadXml(data))
            OdtStylesWriter.ensureHyphenation(styles)
            data = try styles.serialized()
        }
        try package.addBinaryPart(partName, mediaType: mediaType, content: data)
        return true
    }

    /// Carries over source package parts the builder does not generate (unknown
    /// custom parts, …) byte-identically and lists them in the regenerated
    /// manifest. Pictures and embedded objects travel only while source XML that
    /// is written again (`sourceXml`, and the adopted `styles.xml`) points to them;
    /// macros and the signature never do (ADR-0036).
    static func preserveSourceParts(
        _ package: OdtPackageWriter, _ document: PortableDocument, sourceXml: [XmlElement], stylesFromSource: Bool,
        _ handler: UnsupportedFeatureHandler
    ) throws {
        guard let sourcePackage = document.sourcePackage, !sourcePackage.isEmpty,
              let source = try? ZipReader(sourcePackage),
              source.contains("content.xml") else { return }

        let mediaTypes = readManifestMediaTypes(source)
        var xml = sourceXml
        if stylesFromSource, let entry = source.allEntries.first(where: { $0.name == "styles.xml" }),
           let styles = try? TemplatePackage.loadXml(try TemplatePackage.readEntry(source, entry)) {
            xml.append(styles)
        }
        var referenced = Set<String>()
        for element in xml {
            for node in element.descendantsAndSelf() {
                if let href = node.attribute(xlink, "href") { referenced.insert(packagePart(href)) }
            }
        }

        var signatureReported = false
        var macrosReported = false
        for entry in source.allEntries {
            let name = entry.name
            if name.isEmpty || name.hasSuffix("/")
                || name == "mimetype" || name == "META-INF/manifest.xml"
                || package.hasPart(name) {
                continue
            }
            // A signature does not cover the changed document.
            if OdtPreservedPackageWriter.isSignature(name) {
                if !signatureReported {
                    try handler.report("ODT: the signature of the source document is removed; it does not cover the changed document.")
                    signatureReported = true
                }
                continue
            }
            // Macros are never carried into a changed document unasked (as in DOCX, ADR-0028).
            if OdtPreservedPackageWriter.isMacro(name) {
                if !macrosReported {
                    try handler.report("ODT: the macros of the source document are removed.")
                    macrosReported = true
                }
                continue
            }
            // Pictures and embedded objects come from the model; a source copy nothing points to any
            // more would keep removed content in the package.
            if isModelPart(name), !referenced.contains(where: { name == $0 || name.hasPrefix($0 + "/") }) { continue }
            let mediaType = mediaTypes[name].flatMap { $0.isEmpty ? nil : $0 } ?? "application/octet-stream"
            try package.addBinaryPart(
                name, mediaType: mediaType, content: try TemplatePackage.readEntry(source, entry))
        }
    }

    /// Pictures, object replacement images and embedded objects ("Object 1/content.xml").
    private static func isModelPart(_ name: String) -> Bool {
        name.hasPrefix("Pictures/") || name.hasPrefix("ObjectReplacements/") || name.hasPrefix("Object ")
    }

    /// The package path of a local link ("./Object 1" → "Object 1", "Pictures/a%20b.png" → "Pictures/a b.png").
    private static func packagePart(_ href: String) -> String {
        var path = Substring(href.removingPercentEncoding ?? href)
        if path.hasPrefix("./") { path = path.dropFirst(2) }
        while path.hasSuffix("/") { path = path.dropLast() }
        return String(path)
    }
}
