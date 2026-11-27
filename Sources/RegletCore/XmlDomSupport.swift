import RegletXml

/// Serializes a parsed XML element back into the streaming writer. Used by the
/// writers' preservation paths to re-emit source fragments verbatim (the
/// streaming `XmlWriter` owns escaping and namespace declarations).
extension XmlElement {
    package func writeXml(_ writer: XmlWriter) {
        writer.startElement(name.prefix, name.localName, name.namespace)
        writer.attributes(attributes, declarations: declarations) { $0.prefix }
        for child in children {
            switch child {
            case let .text(value):
                writer.writeString(value)
            case let .element(element):
                element.writeXml(writer)
            }
        }
        writer.endElement()
    }
}

extension XmlWriter {
    /// Writes the attributes of the current element with its namespace declarations back in their
    /// place (like .NET's XElement): a declaration only `mc:Ignorable` names would otherwise be
    /// dropped, and the part would no longer be valid.
    package func attributes(
        _ attributes: [XmlAttribute], declarations: [XmlNamespaceDeclaration], prefix: (XmlName) -> String
    ) {
        var pending = declarations[...]
        for (index, attribute) in attributes.enumerated() {
            while let declaration = pending.first, declaration.position <= index {
                self.attribute("xmlns", declaration.prefix, "", declaration.uri)
                pending = pending.dropFirst()
            }
            self.attribute(prefix(attribute.name), attribute.name.localName, attribute.name.namespace, attribute.value)
        }
        for declaration in pending { self.attribute("xmlns", declaration.prefix, "", declaration.uri) }
    }
}
