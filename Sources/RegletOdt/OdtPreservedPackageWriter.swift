import RegletCore

/// AF12 (body-unchanged): writes an ODT read from a package whose sections were
/// not touched by adopting the original package and patching only `meta.xml`
/// (the metadata). Everything else — `content.xml`, styles, automatic styles,
/// pictures, unmodelled parts — is copied byte-identically.
enum OdtPreservedPackageWriter {
    static func build(
        _ document: PortableDocument,
        _ source: [UInt8],
        _ options: OdtWriteOptions,
        _ handler: UnsupportedFeatureHandler,
        isCancelled: () -> Bool
    ) throws -> [UInt8] {
        if isCancelled() {
            throw RegletError.write("The write operation was cancelled.")
        }

        let zip = try ZipReader(source)
        let archive = ZipWriter()

        // ODF package rule: mimetype MUST be the first entry and uncompressed.
        _ = try archive.add(
            "mimetype", Array(OdtNamespaces.mimeType.utf8), store: true)

        // The signature does not cover the changed meta.xml; macros never travel into a changed document unasked.
        let dropped = Set(zip.allEntries.map(\.name).filter { isSignature($0) || isMacro($0) })
        if dropped.contains(where: isSignature) {
            try handler.report("ODT: the signature of the source document is removed; it does not cover the changed document.")
        }
        if dropped.contains(where: isMacro) {
            try handler.report("ODT: the macros of the source document are removed.")
        }

        for entry in zip.allEntries {
            if isCancelled() {
                throw RegletError.write("The write operation was cancelled.")
            }
            let name = entry.name
            if name.hasSuffix("/") || name.isEmpty || name == "mimetype" || dropped.contains(name) { continue }

            let bytes: [UInt8]
            if name == "META-INF/manifest.xml", !dropped.isEmpty {
                bytes = try stripManifest(try TemplatePackage.readEntry(zip, entry), dropped)
            } else if name == "meta.xml" {
                let xml = XmlWriter()
                try OdtMetaWriter.writeMeta(
                    xml, document.metadata, options.invalidXmlCharacters)
                bytes = try xml.bytes()
            } else {
                bytes = try TemplatePackage.readEntry(zip, entry)
            }

            try archive.add(name, bytes)
        }

        return archive.finalize()
    }

    static func isSignature(_ name: String) -> Bool {
        name == OdtSignatureWriter.signaturePartName || name == "META-INF/macrosignatures.xml"
    }

    static func isMacro(_ name: String) -> Bool { name.hasPrefix("Basic/") || name.hasPrefix("Scripts/") }

    /// The manifest without the entries of the dropped parts (and of the macro folders).
    private static func stripManifest(_ data: [UInt8], _ dropped: Set<String>) throws -> [UInt8] {
        let manifest = try TemplatePackage.loadXml(data)
        for entry in manifest.elements(OdtNamespaces.manifest, "file-entry") {
            if let path = entry.attribute(OdtNamespaces.manifest, "full-path"), dropped.contains(path) || isMacro(path) {
                manifest.removeChild(entry)
            }
        }
        return try TemplatePackage.saveXml(manifest)
    }
}
