import RegletCore

/// Writes `settings.xml` with only interoperable, required settings.
enum OdtSettingsWriter {
    static func write(_ package: OdtPackageWriter, _ document: PortableDocument) throws {
        _ = document
        try package.addXmlPart("settings.xml") { writer in
            writer.startElement("office", "document-settings", OdtNamespaces.office)
            writer.attribute("office", "version", OdtNamespaces.office, "1.3")
            writer.startElement("office", "settings", OdtNamespaces.office)

            writer.startElement("config", "config-item-set", OdtNamespaces.config)
            writer.attribute("config", "name", OdtNamespaces.config, "ooo:view-settings")
            writeConfigItem(writer, "ViewAreaTop", "long", "0")
            writeConfigItem(writer, "ViewAreaLeft", "long", "0")
            writeConfigItem(writer, "ZoomValue", "int", "100")
            writer.endElement()

            writer.endElement()
            writer.endElement()
        }
    }

    private static func writeConfigItem(
        _ writer: XmlWriter, _ name: String, _ type: String, _ value: String
    ) {
        writer.startElement("config", "config-item", OdtNamespaces.config)
        writer.attribute("config", "name", OdtNamespaces.config, name)
        writer.attribute("config", "type", OdtNamespaces.config, type)
        writer.writeString(value)
        writer.endElement()
    }
}
