import RegletCore
import RegletXml

/// AF07 (body-unchanged): writes a document read from a DOCX whose sections were
/// not touched by adopting the original package and patching only the parts
/// that may legitimately change (metadata in `docProps/core.xml`, managed
/// elements in `word/settings.xml`). Everything else — `word/document.xml`,
/// styles, numbering, relationships, media and unmodelled parts — is copied
/// byte-identically, so unmodelled body content survives.
enum DocxPreservedPackageWriter {
    static func build(
        _ document: PortableDocument,
        _ source: [UInt8],
        _ options: DocxWriteOptions,
        _ handler: UnsupportedFeatureHandler,
        isCancelled: () -> Bool
    ) throws -> [UInt8] {
        if isCancelled() {
            throw RegletError.write("The write operation was cancelled.")
        }

        let evenAndOddHeaders = document.sections.contains {
            $0.evenHeader != nil || $0.evenFooter != nil
        }

        let zip = try ZipReader(source)
        let writer = ZipWriter()
        // A signature does not cover the changed metadata.
        let signed = zip.allEntries.contains { isSignature($0.name) }
        if signed {
            try handler.report("DOCX: the signature of the source document is removed; it does not cover the changed document.")
        }

        for entry in zip.allEntries {
            if isCancelled() {
                throw RegletError.write("The write operation was cancelled.")
            }
            let name = entry.name
            // (Word's [trash] folder holds the leftovers of deleted parts, which may hold removed content.)
            if name.hasSuffix("/") || name.isEmpty || isSignature(name) || name.lowercased().hasPrefix("[trash]/") { continue }
            // ADR-0028: the VBA project travels only when the model carries it.
            let dropMacro = document.metadata.macroProject == nil
            if dropMacro, name.lowercased() == DocxConstants.vbaProjectPart.lowercased() { continue }

            let bytes: [UInt8]
            switch name {
            case DocxConstants.vbaProjectPart:
                bytes = document.metadata.macroProject?.data ?? []
            case "[Content_Types].xml" where dropMacro || signed:
                bytes = try stripTypes(zip, entry, dropMacro: dropMacro)
            case "_rels/.rels" where signed:
                bytes = try stripRelationships(zip, entry, DocxSignatureWriter.originRelationship)
            case "word/_rels/document.xml.rels" where dropMacro:
                bytes = try stripRelationships(zip, entry, DocxConstants.vbaProjectRelationship)
            case DocxConstants.corePropertiesPart:
                let xml = XmlWriter()
                try DocxPropertiesWriter.writeCoreProperties(
                    xml, document.metadata, options.invalidXmlCharacters)
                bytes = try xml.bytes()
            case DocxConstants.settingsPart:
                bytes = try writeSettings(zip, entry, evenAndOddHeaders, options, document)
            default:
                bytes = try TemplatePackage.readEntry(zip, entry)
            }

            try writer.add(name, bytes)
        }

        return writer.finalize()
    }

    private static func isSignature(_ name: String) -> Bool { name.lowercased().hasPrefix(DocxSignatureWriter.folder) }

    /// The content types without the signature parts and, when the macros are dropped, without the VBA
    /// project (the main part is a plain document again).
    private static func stripTypes(_ zip: ZipReader, _ entry: ZipEntry, dropMacro: Bool) throws -> [UInt8] {
        let original = try TemplatePackage.readEntry(zip, entry)
        let types = try TemplatePackage.loadXml(original)
        for element in types.elements {
            let contentType = element.attribute("", "ContentType")
            if let part = element.attribute("", "PartName"), part.lowercased().hasPrefix("/" + DocxSignatureWriter.folder) {
                types.removeChild(element)
            } else if !dropMacro {
                continue
            } else if contentType == DocxConstants.vbaProjectContentType {
                types.removeChild(element)
            } else if contentType == DocxConstants.macroEnabledDocumentContentType {
                element.setAttribute(XmlName(namespace: "", localName: "ContentType"), DocxConstants.documentContentType)
            }
        }
        return try TemplatePackage.saveXml(types)
    }

    private static func stripRelationships(_ zip: ZipReader, _ entry: ZipEntry, _ type: String) throws -> [UInt8] {
        let relationships = try TemplatePackage.loadXml(try TemplatePackage.readEntry(zip, entry))
        for element in relationships.elements where element.attribute("", "Type") == type {
            relationships.removeChild(element)
        }
        return try TemplatePackage.saveXml(relationships)
    }

    private static func writeSettings(
        _ zip: ZipReader,
        _ entry: ZipEntry,
        _ evenAndOddHeaders: Bool,
        _ options: DocxWriteOptions,
        _ document: PortableDocument
    ) throws -> [UInt8] {
        guard let settings = try? TemplatePackage.loadXml(
            try TemplatePackage.readEntry(zip, entry)) else {
            return try TemplatePackage.readEntry(zip, entry)
        }

        try DocxPreservation.mergeSettings(
            settings, evenAndOddHeaders: evenAndOddHeaders, protection: options.protection,
            variables: document.metadata.variables, options.invalidXmlCharacters,
            autoHyphenation: options.autoHyphenation, hyphenationZone: options.hyphenationZone,
            addParagraphSpacing: document.defaults.addParagraphSpacing)
        return try TemplatePackage.saveXml(settings)
    }
}
