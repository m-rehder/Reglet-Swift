import RegletCore

/// Internal ODT package writer. Encapsulates ZIP order, compression and entry
/// names. ODF requires `mimetype` to be the first entry and uncompressed.
final class OdtPackageWriter {
    private struct Part {
        let partName: String
        let mediaType: String
        var size = 0
        var encryption: OdtEncryptionInfo?
    }

    private let archive = ZipWriter()
    private var parts: [Part] = []
    private var finalized = false
    private let encryption: OdtEncryptionOptions?
    /// The behavior for characters XML 1.0 forbids in the XML parts (nil: they are rejected).
    private let invalidCharacters: InvalidXmlCharacterBehavior?

    init(encryption: OdtEncryptionOptions? = nil, invalidCharacters: InvalidXmlCharacterBehavior? = nil) throws {
        self.encryption = encryption
        self.invalidCharacters = invalidCharacters
        // ODF package rule: mimetype MUST be the first entry and uncompressed.
        _ = try archive.add(
            "mimetype", Array(OdtNamespaces.mimeType.utf8), store: true)
    }

    /// Whether a part has already been written by the builder.
    func hasPart(_ partName: String) -> Bool {
        parts.contains { $0.partName == partName }
    }

    /// Writes an XML part (media type `text/xml`).
    func addXmlPart(_ partName: String, _ write: (XmlWriter) throws -> Void) throws {
        try PackagePath.validate(partName)
        let writer = XmlWriter(invalidCharacters: invalidCharacters)
        try write(writer)
        try addPart(partName, OdtNamespaces.xmlContentType, try writer.bytes())
    }

    /// Writes a binary part (e.g. an image) with a media type.
    func addBinaryPart(_ partName: String, mediaType: String, content: [UInt8]) throws {
        try PackagePath.validate(partName)
        try addPart(partName, mediaType, content)
    }

    /// Lists a sub-document directory (e.g. an embedded chart) in the manifest; the zip needs no entry for it.
    func addDirectoryEntry(_ directory: String, _ mediaType: String) throws {
        try PackagePath.validate(directory)
        parts.append(Part(partName: directory + "/", mediaType: mediaType))
    }

    /// The manifest and the mimetype entry stay plain; every other part is encrypted when requested
    /// (ODF 1.3 part 2, 3.4).
    private func addPart(_ partName: String, _ mediaType: String, _ content: [UInt8]) throws {
        guard let encryption, partName != "META-INF/manifest.xml" else {
            try archive.add(partName, content)
            parts.append(Part(partName: partName, mediaType: mediaType, size: content.count))
            return
        }
        let encrypted = try OdtEncryption.encrypt(content, encryption)
        try archive.add(partName, encrypted.cipher, store: true)
        parts.append(Part(partName: partName, mediaType: mediaType, size: encrypted.plainSize, encryption: encrypted.info))
    }

    /// Writes the manifest and finalizes the ZIP container, returning the bytes.
    func finalize() throws -> [UInt8] {
        precondition(!finalized, "OdtPackageWriter.finalize() called twice.")
        finalized = true
        try writeManifest()
        return archive.finalize()
    }

    private func writeManifest() throws {
        // The manifest is appended to `parts` only after its body was written,
        // so it does not list itself.
        try addXmlPart("META-INF/manifest.xml") { writer in
            writer.startElement("manifest", "manifest", OdtNamespaces.manifest)
            writer.attribute("manifest", "version", OdtNamespaces.manifest, "1.3")

            writeFileEntry(writer, fullPath: "/", mediaType: OdtNamespaces.mimeType, version: "1.3")
            for part in parts {
                writeFileEntry(writer, fullPath: part.partName, mediaType: part.mediaType, version: nil, part: part)
            }

            writer.endElement()
        }
    }

    private func writeFileEntry(
        _ writer: XmlWriter, fullPath: String, mediaType: String, version: String?, part: Part? = nil
    ) {
        writer.startElement("manifest", "file-entry", OdtNamespaces.manifest)
        writer.attribute("manifest", "full-path", OdtNamespaces.manifest, fullPath)
        if let version {
            writer.attribute("manifest", "version", OdtNamespaces.manifest, version)
        }
        writer.attribute("manifest", "media-type", OdtNamespaces.manifest, mediaType)
        if let info = part?.encryption, let part {
            let ns = OdtNamespaces.manifest
            writer.attribute("manifest", "size", ns, String(part.size))
            writer.startElement("manifest", "encryption-data", ns)
            writer.attribute("manifest", "checksum", ns, info.checksum)
            writer.attribute("manifest", "checksum-type", ns, info.checksumType)
            writer.startElement("manifest", "algorithm", ns)
            writer.attribute("manifest", "algorithm-name", ns, info.algorithm)
            writer.attribute("manifest", "initialisation-vector", ns, info.iv)
            writer.endElement()
            writer.startElement("manifest", "key-derivation", ns)
            writer.attribute("manifest", "key-derivation-name", ns, info.keyDerivation)
            writer.attribute("manifest", "key-size", ns, String(info.keySize))
            writer.attribute("manifest", "iteration-count", ns, String(info.iterations))
            writer.attribute("manifest", "salt", ns, info.salt)
            writer.endElement()
            writer.startElement("manifest", "start-key-generation", ns)
            writer.attribute("manifest", "start-key-generation-name", ns, info.startKeyGeneration)
            writer.attribute("manifest", "key-size", ns, String(info.startKeySize))
            writer.endElement()
            writer.endElement()
        }
        writer.endElement()
    }
}
