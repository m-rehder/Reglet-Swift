import RegletXml

/// Creates an XML fragment via an `XmlWriter` and reads it back as nodes. The
/// generated elements carry the WordprocessingML or ODF namespaces; the callers
/// then merge surrounding properties into the parsed nodes. Port of the .NET
/// `XmlFragment.Write`.
package enum XmlFragment {
    /// Writes the fragment and returns the topmost nodes (texts and elements).
    /// The passed namespace prefixes are declared on the wrapper root element.
    /// - Throws: `RegletError.validation` if the written fragment is not
    ///   well-formed when read back (a programming error in the writer).
    package static func write(
        _ write: (XmlWriter) throws -> Void,
        namespaces: [(prefix: String, uri: String)] = []
    ) throws -> [XmlNode] {
        let writer = XmlWriter(includeDeclaration: false)
        try write(writer)
        // `bytes()` validates the XML 1.0 character set, so a fragment with a
        // forbidden character fails instead of producing a broken wrapper.
        let body = String(decoding: try writer.bytes(), as: UTF8.self)
        if body.isEmpty {
            return []
        }

        var wrapper = "<root"
        for (prefix, uri) in namespaces {
            wrapper += " xmlns:\(prefix)=\"\(uri)\""
        }
        wrapper += ">" + body + "</root>"
        return try TemplatePackage.loadXml(Array(wrapper.utf8)).children
    }
}
