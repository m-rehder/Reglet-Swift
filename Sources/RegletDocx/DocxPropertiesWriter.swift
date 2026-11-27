import RegletCore

/// Writes the `docProps/core.xml`, `docProps/app.xml` and
/// `docProps/custom.xml` parts.
enum DocxPropertiesWriter {
    static func writeCoreProperties(
        _ writer: XmlWriter, _ metadata: DocumentMetadata,
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        writer.startElement("cp", "coreProperties", DocxConstants.corePropertiesNamespace)

        try writeElementIfPresent(
            writer, "dc", "title", DocxConstants.dublinCoreNamespace, metadata.title, xmlBehavior)
        try writeElementIfPresent(
            writer, "dc", "creator", DocxConstants.dublinCoreNamespace, metadata.author, xmlBehavior)
        try writeElementIfPresent(
            writer, "dc", "subject", DocxConstants.dublinCoreNamespace, metadata.subject, xmlBehavior)

        if let keywords = metadata.keywords, !keywords.isEmpty {
            writer.element(
                "cp", "keywords", DocxConstants.corePropertiesNamespace,
                try XmlText.clean(keywords.joined(separator: ", "), xmlBehavior))
        }

        try writeElementIfPresent(
            writer, "dc", "language", DocxConstants.dublinCoreNamespace, metadata.language, xmlBehavior)

        if let created = metadata.created {
            let value = DocxDates.utcTimestamp(created)
            writeTimestamp(writer, "created", value)
            writeTimestamp(writer, "modified", value)
        }

        writer.endElement()
    }

    private static func writeTimestamp(_ writer: XmlWriter, _ localName: String, _ value: String) {
        writer.startElement("dcterms", localName, DocxConstants.dublinCoreTermsNamespace)
        writer.attribute(
            "xsi", "type", DocxConstants.xmlSchemaInstanceNamespace, "dcterms:W3CDTF")
        writer.writeString(value)
        writer.endElement()
    }

    static func writeAppProperties(_ writer: XmlWriter) {
        writer.startElement("", "Properties", DocxConstants.extendedPropertiesNamespace)
        writer.element("", "Application", DocxConstants.extendedPropertiesNamespace, "Reglet")
        writer.endElement()
    }

    static func writeCustomProperties(
        _ writer: XmlWriter,
        _ properties: [String: String],
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        writer.startElement("", "Properties", DocxConstants.customPropertiesNamespace)
        writer.namespaceDeclaration("vt", DocxConstants.variantTypesNamespace)

        var pid = 2
        for (name, value) in properties.sorted(by: { DocxOrdinal.less($0.key, $1.key) }) {
            writer.startElement("", "property", "")
            writer.attribute("", "fmtid", "", "{D5CDD505-2E9C-101B-9397-08002B2CF9AE}")
            writer.attribute("", "pid", "", String(pid))
            writer.attribute("", "name", "", name)
            writer.element("vt", "lpwstr", DocxConstants.variantTypesNamespace, try XmlText.clean(value, xmlBehavior))
            writer.endElement()
            pid += 1
        }

        writer.endElement()
    }

    private static func writeElementIfPresent(
        _ writer: XmlWriter, _ prefix: String, _ localName: String, _ namespace: String,
        _ value: String?, _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        guard let value, !value.isEmpty else { return }
        writer.element(prefix, localName, namespace, try XmlText.clean(value, xmlBehavior))
    }
}

/// Ordinal (UTF-16 code unit) string comparison, matching .NET's
/// `StringComparer.Ordinal`.
enum DocxOrdinal {
    static func less(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf16)
        let right = Array(rhs.utf16)
        let count = min(left.count, right.count)
        for index in 0..<count where left[index] != right[index] {
            return left[index] < right[index]
        }
        return left.count < right.count
    }
}
