import RegletCore
import RegletXml

enum OdtFields {
    struct Attribute { let prefix: String; let namespace: String; let name: String; let value: String }
    struct Mapping { let name: String; let attributes: [Attribute]; var sequence: String? = nil }
    /// The REF switches ODF expresses as a reference format: the paragraph number in relative context (\r), without
    /// its superior levels (\n), in full context (\w), and above/below (\p).
    private static let referenceFormats: [(option: String, format: String)] = [
        ("\\r", "number"), ("\\n", "number-no-superior"), ("\\w", "number-all-superior"), ("\\p", "direction"),
    ]
    private static func text(_ name: String, _ value: String) -> Attribute {
        Attribute(prefix: "text", namespace: OdtNamespaces.text, name: name, value: value)
    }
    /// The document information element for a built-in property name (DOCPROPERTY), or nil.
    static func infoElement(_ propertyName: String) -> String? {
        switch propertyName.uppercased() {
        case "TITLE": return "title"
        case "SUBJECT": return "subject"
        case "AUTHOR": return "initial-creator"
        case "KEYWORDS": return "keywords"
        default: return nil
        }
    }

    static func map(_ instruction: String) -> Mapping? {
        var tokens = instruction.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        var i = tokens.count - 1
        while i > 0 {
            if tokens[i - 1] == "\\*" && tokens[i].uppercased() == "MERGEFORMAT" {
                tokens.removeSubrange((i - 1)...i)
                i -= 1
            }
            i -= 1
        }
        guard let command = tokens.first?.uppercased() else { return nil }
        let names = ["TITLE": "title", "SUBJECT": "subject", "AUTHOR": "initial-creator", "KEYWORDS": "keywords", "FILENAME": "file-name", "PAGE": "page-number", "NUMPAGES": "page-count"]
        if tokens.count == 1, let name = names[command] {
            // LibreOffice shows meta:initial-creator only with a creation date; fixed keeps the written text.
            let attrs = command == "PAGE" ? [text("select-page", "current")]
                : command == "FILENAME" ? [text("display", "name-and-extension")]
                : command == "AUTHOR" ? [text("fixed", "true")] : []
            return Mapping(name: name, attributes: attrs)
        }
        if command == "REF", tokens.count >= 2 {
            // At most one switch that names what is shown (the paragraph number, above/below); \h is the link.
            let shown = tokens.dropFirst(2).filter { $0 != "\\h" }
            let referenceFormat = shown.isEmpty ? "text"
                : shown.count == 1 ? referenceFormats.first(where: { $0.option == shown.first })?.format : nil
            if let referenceFormat {
                return Mapping(name: "bookmark-ref", attributes: [text("reference-format", referenceFormat), text("ref-name", tokens[1])])
            }
        }
        if command == "SEQ", tokens.count >= 2, let first = tokens[1].first, first.isLetter,
           tokens[1].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
            let format: String
            if tokens.count == 2 { format = "1" }
            else if tokens.count == 4 && tokens[2] == "\\*" {
                switch tokens[3] {
                case "ARABIC": format = "1"
                case "ROMAN": format = "I"
                case "roman": format = "i"
                case "ALPHABETIC": format = "A"
                case "alphabetic": format = "a"
                default: return nil
                }
            } else { return nil }
            let name = tokens[1]
            return Mapping(name: "sequence", attributes: [text("name", name), text("formula", "ooow:" + name + "+1"), Attribute(prefix: "style", namespace: OdtNamespaces.style, name: "num-format", value: format)], sequence: name)
        }
        return nil
    }
    static func instruction(_ element: XmlElement) -> String? {
        guard element.name.namespace == OdtNamespaces.text else { return nil }
        switch element.name.localName {
        case "sequence":
            guard let name = element.attribute(OdtNamespaces.text, "name"), !name.isEmpty else { return nil }
            let format = ["I": "ROMAN", "i": "roman", "A": "ALPHABETIC", "a": "alphabetic"][element.attribute(OdtNamespaces.style, "num-format") ?? ""] ?? "ARABIC"
            return "SEQ \(name) \\* \(format)"
        case "bookmark-ref":
            guard let name = element.attribute(OdtNamespaces.text, "ref-name"), !name.isEmpty else { return nil }
            let format = element.attribute(OdtNamespaces.text, "reference-format")
            if format == "text" { return "REF \(name) \\h" }
            // (the page format is a PageRefField; chapter, caption and value have no Word switch)
            return referenceFormats.first(where: { $0.format == format }).map { "REF \(name) \($0.option) \\h" }
        case "title": return "TITLE"
        case "subject": return "SUBJECT"
        case "initial-creator": return "AUTHOR"
        case "keywords": return "KEYWORDS"
        case "file-name": return "FILENAME"
        default: return nil
        }
    }
}
