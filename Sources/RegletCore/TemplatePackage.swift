import RegletXml

/// Helpers for reading and writing template packages (DOCX/ODT): read ZIP
/// entries and load XML without DTD/entities or write serial UTF-8. The
/// preservation paths (AF11–AF13) and the template writers share these, so the
/// package plumbing does not diverge per format.
package enum TemplatePackage {
    /// Reads a ZIP entry completely into a byte array, bounded by the decoder
    /// limit so a compression bomb cannot exhaust memory.
    /// - Throws: `RegletError.validation` if the entry is corrupt or too
    ///   large.
    package static func readEntry(_ reader: ZipReader, _ entry: ZipEntry) throws -> [UInt8] {
        try ReaderGuard.readBoundedBytes(reader, entry, limit: ReaderGuard.maxDecodedBytes)
    }

    /// Loads XML without DTD and entity processing (protection against XXE), as
    /// the .NET `TemplatePackage.LoadXml` does with `DtdProcessing.Prohibit`.
    /// - Throws: `RegletError.validation` if the XML is not well-formed.
    package static func loadXml(_ data: [UInt8]) throws -> XmlElement {
        do {
            return try XmlPullParser.parse(data)
        } catch let error as XmlError {
            throw RegletError.validation(
                "The XML fragment is corrupted or invalid. (\(error.message))")
        }
    }

    /// Serializes an XML element compactly with an XML declaration as UTF-8,
    /// matching .NET's `TemplatePackage.SaveXml`.
    /// - Throws: `RegletError.invalidXmlCharacter` if a character XML 1.0
    ///   forbids would be written.
    package static func saveXml(_ element: XmlElement) throws -> [UInt8] {
        let writer = XmlWriter()
        element.writeXml(writer)
        return try writer.bytes()
    }
}
