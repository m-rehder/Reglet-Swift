import Foundation
import RegletCore

/// Writes `meta.xml` with document metadata.
enum OdtMetaWriter {
    static func write(
        _ package: OdtPackageWriter,
        _ document: PortableDocument,
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        try package.addXmlPart("meta.xml") { writer in
            try writeMeta(writer, document.metadata, xmlBehavior)
        }
    }

    /// Writes the `office:document-meta` element for the given metadata; shared
    /// with the preserved-package path (AF12), which patches only `meta.xml`.
    static func writeMeta(
        _ writer: XmlWriter,
        _ metadata: DocumentMetadata,
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        writer.startElement("office", "document-meta", OdtNamespaces.office)
        writer.attribute("office", "version", OdtNamespaces.office, "1.3")
        writer.startElement("office", "meta", OdtNamespaces.office)

        try writeElementIfPresent(writer, "dc", "title", OdtNamespaces.dublinCore, metadata.title, xmlBehavior)
        try writeElementIfPresent(writer, "dc", "creator", OdtNamespaces.dublinCore, metadata.author, xmlBehavior)
        // text:initial-creator (AUTHOR) shows meta:initial-creator, not dc:creator.
        try writeElementIfPresent(writer, "meta", "initial-creator", OdtNamespaces.meta, metadata.author, xmlBehavior)
        try writeElementIfPresent(writer, "dc", "subject", OdtNamespaces.dublinCore, metadata.subject, xmlBehavior)

        if let keywords = metadata.keywords, !keywords.isEmpty {
            for keyword in keywords {
                writer.element(
                    "meta", "keyword", OdtNamespaces.meta,
                    try XmlText.clean(keyword, xmlBehavior))
            }
        }

        try writeElementIfPresent(writer, "dc", "language", OdtNamespaces.dublinCore, metadata.language, xmlBehavior)

        if let created = metadata.created {
            writer.element(
                "meta", "creation-date", OdtNamespaces.meta,
                OdtContentWriter.utcTimestamp(created))
        }

        writer.element("meta", "generator", OdtNamespaces.meta, "Reglet")

        if let customProperties = metadata.customProperties, !customProperties.isEmpty {
            for (name, value) in customProperties.sorted(by: { OdtFormat.ordinalLess($0.key, $1.key) }) {
                writer.startElement("meta", "user-defined", OdtNamespaces.meta)
                writer.attribute("meta", "name", OdtNamespaces.meta, name)
                writer.attribute("meta", "value-type", OdtNamespaces.meta, "string")
                writer.writeString(try XmlText.clean(value, xmlBehavior))
                writer.endElement()
            }
        }

        writer.endElement()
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
