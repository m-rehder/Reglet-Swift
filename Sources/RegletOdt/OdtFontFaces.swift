import RegletCore

/// Writes `office:font-face-decls`. ODF applications resolve `style:font-name`
/// only via a matching `style:font-face` declaration; without it the font family
/// is ignored.
enum OdtFontFaces {
    static func write(
        _ writer: XmlWriter, _ families: [String], _ xmlBehavior: InvalidXmlCharacterBehavior,
        embedded: OdtEmbeddedFonts? = nil
    ) throws {
        // Deduplicate by resolved name. The input order is not deterministic
        // (it comes from dictionary keys), so a generic category wins over a
        // missing one regardless of which occurrence is seen first.
        var faces: [String: GenericFontFamily?] = [:]
        for family in families {
            let face = FontFamilies.resolve(family)
            let name = try XmlText.clean(face.name, xmlBehavior)
            guard let existing = faces[name] else {
                faces[name] = face.generic
                continue
            }
            // Prefer a generic category over none, regardless of input order.
            if existing == nil, face.generic != nil {
                faces[name] = face.generic
            }
        }
        if faces.isEmpty { return }
        let sorted = faces.map { (name: $0.key, generic: $0.value) }
            .sorted { $0.name < $1.name }

        writer.startElement("office", "font-face-decls", OdtNamespaces.office)
        for (name, generic) in sorted {
            writer.startElement("style", "font-face", OdtNamespaces.style)
            writer.attribute("style", "name", OdtNamespaces.style, name)
            writer.attribute("svg", "font-family", OdtNamespaces.svg, cssFamily(name))
            if let category = generic {
                // If the font is missing, the application falls back to a font of
                // the same category.
                let value: String
                switch category {
                case .serif: value = "roman"
                case .sansSerif: value = "swiss"
                case .monospace: value = "modern"
                }
                writer.attribute("style", "font-family-generic", OdtNamespaces.style, value)
            }
            if let paths = embedded?.paths(of: name), !paths.isEmpty {
                writer.startElement("svg", "font-face-src", OdtNamespaces.svg)
                for path in paths {
                    writer.startElement("svg", "font-face-uri", OdtNamespaces.svg)
                    writer.attribute("xlink", "href", OdtNamespaces.xlink, path)
                    writer.attribute("xlink", "type", OdtNamespaces.xlink, "simple")
                    writer.startElement("svg", "font-face-format", OdtNamespaces.svg)
                    writer.attribute("svg", "string", OdtNamespaces.svg, "truetype")
                    writer.endElement()
                    writer.endElement()
                }
                writer.endElement()
            }
            writer.endElement()
        }
        writer.endElement()
    }

    /// Name that `style:font-name` refers to in the declaration.
    static func name(_ family: String, _ xmlBehavior: InvalidXmlCharacterBehavior) throws -> String {
        try XmlText.clean(FontFamilies.resolve(family).name, xmlBehavior)
    }

    // svg:font-family follows CSS syntax: names with spaces are quoted.
    private static func cssFamily(_ family: String) -> String {
        if !family.contains(where: { $0.isWhitespace }) { return family }
        return family.contains("'") ? "\"\(family)\"" : "'\(family)'"
    }
}
