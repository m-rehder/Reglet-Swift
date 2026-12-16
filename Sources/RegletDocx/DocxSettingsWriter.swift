import RegletCore

/// Writes `word/settings.xml`: editing protection, even/odd headers flag,
/// compatibility mode and document variables.
enum DocxSettingsWriter {
    static func writeSettings(
        _ writer: XmlWriter,
        evenAndOddHeaders: Bool,
        protection: DocxProtection,
        variables: [String: String]?,
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        autoHyphenation: Bool = false,
        hyphenationZone: Length? = nil,
        embedFonts: Bool = false,
        addParagraphSpacing: Bool = false
    ) throws {
        writer.startElement("w", "settings", DocxConstants.wordprocessingML)

        if embedFonts {
            // In CT_Settings w:embedTrueTypeFonts comes before w:documentProtection.
            writer.startElement("w", "embedTrueTypeFonts", DocxConstants.wordprocessingML)
            writer.endElement()
        }

        if protection != .none {
            writer.startElement("w", "documentProtection", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "edit", protectionValue(protection))
            DocxXml.wAttribute(writer, "enforcement", "1")
            writer.endElement()
        }

        // BJ01: the automatic hyphenation of Word. In CT_Settings the elements come before
        // w:evenAndOddHeaders.
        if autoHyphenation {
            writer.startElement("w", "autoHyphenation", DocxConstants.wordprocessingML)
            writer.endElement()
            writer.startElement("w", "hyphenationZone", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "val", String(DocxXml.twips(hyphenationZone?.points ?? 18) /* 0.25 inch, the Word default */))
            writer.endElement()
        }

        if evenAndOddHeaders {
            writer.startElement("w", "evenAndOddHeaders", DocxConstants.wordprocessingML)
            writer.endElement()
        }

        writer.startElement("w", "compat", DocxConstants.wordprocessingML)
        if addParagraphSpacing {
            // The spaces between paragraphs add up; without this Word uses the larger of the two.
            writer.startElement("w", "doNotUseHTMLParagraphAutoSpacing", DocxConstants.wordprocessingML)
            writer.endElement()
        }
        writer.startElement("w", "compatSetting", DocxConstants.wordprocessingML)
        DocxXml.wAttribute(writer, "name", "compatibilityMode")
        DocxXml.wAttribute(writer, "uri", DocxConstants.wordCompatibilityUri)
        DocxXml.wAttribute(writer, "val", DocxConstants.compatibilityMode)
        writer.endElement()
        writer.endElement()

        // Document variables (DOCVARIABLE) follow w:compat in CT_Settings.
        try writeDocumentVariables(writer, variables, xmlBehavior)

        writer.endElement()
    }

    private static func writeDocumentVariables(
        _ writer: XmlWriter, _ variables: [String: String]?,
        _ xmlBehavior: InvalidXmlCharacterBehavior
    ) throws {
        guard let variables, !variables.isEmpty else { return }
        writer.startElement("w", "docVars", DocxConstants.wordprocessingML)
        for (name, value) in variables.sorted(by: { DocxOrdinal.less($0.key, $1.key) }) {
            writer.startElement("w", "docVar", DocxConstants.wordprocessingML)
            DocxXml.wAttribute(writer, "name", try XmlText.clean(name, xmlBehavior))
            DocxXml.wAttribute(writer, "val", try XmlText.clean(value, xmlBehavior))
            writer.endElement()
        }
        writer.endElement()
    }

    static func protectionValue(_ protection: DocxProtection) -> String {
        switch protection {
        case .comments: return "comments"
        case .trackedChanges: return "trackedChanges"
        case .forms: return "forms"
        default: return "readOnly"
        }
    }
}
