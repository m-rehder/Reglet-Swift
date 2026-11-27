import RegletXml

/// A small mutable XML tree for the template binders. The readers' `XmlElement`
/// DOM is immutable and has no parent links; the template writers, by contrast,
/// adopt a parsed package part, mutate it in place (replace a paragraph, insert
/// runs after a text node, merge property elements) and serialize it again. This
/// mirrors the subset of `System.Xml.Linq` (`XElement`/`XText`) the .NET binders
/// use.
package class TemplateXmlNode {
    /// The owning element; weak, so the tree does not retain its parents.
    package weak var parent: TemplateXmlElement?
    /// Set on a repeat region the expander left unchanged; such nodes are not bound again.
    package var isUnexpandedRegion = false

    init(parent: TemplateXmlElement?) {
        self.parent = parent
    }

    /// Detaches the node from its parent, if any.
    package func removeFromParent() {
        guard let owner = parent, let index = owner.indexOf(self) else { return }
        owner.removeChild(at: index)
        self.parent = nil
    }

    /// Inserts `node` directly before this node.
    package func addBeforeSelf(_ node: TemplateXmlNode) {
        guard let owner = parent, let index = owner.indexOf(self) else { return }
        owner.insertChild(node, at: index)
    }

    /// Inserts `node` directly after this node.
    package func addAfterSelf(_ node: TemplateXmlNode) {
        guard let owner = parent, let index = owner.indexOf(self) else { return }
        owner.insertChild(node, at: index + 1)
    }

    /// Replaces this node with the given nodes.
    package func replaceWith(_ nodes: [TemplateXmlNode]) {
        guard let owner = parent, let index = owner.indexOf(self) else { return }
        owner.replaceChild(at: index, with: nodes)
        self.parent = nil
    }
}

/// A mutable element node.
package final class TemplateXmlElement: TemplateXmlNode {
    package let name: XmlName
    package var attributes: [XmlAttribute]
    /// The namespace declarations of the source element, written back in their place.
    package var declarations: [XmlNamespaceDeclaration] = []
    package private(set) var children: [TemplateXmlNode] = []

    package init(
        name: XmlName, attributes: [XmlAttribute] = [], parent: TemplateXmlElement? = nil
    ) {
        self.name = name
        self.attributes = attributes
        super.init(parent: parent)
    }

    /// The concatenated text of all descendant text nodes (`XElement.Value`).
    package var value: String {
        get {
            var result = ""
            collectValue(into: &result)
            return result
        }
        set {
            // Replaces all children with a single text node (as `XElement.Value = x`).
            replaceAllChildren(newValue.isEmpty ? [] : [TemplateXmlText(newValue)])
        }
    }

    private func collectValue(into result: inout String) {
        for child in children {
            if let text = child as? TemplateXmlText {
                result += text.value
            } else if let element = child as? TemplateXmlElement {
                element.collectValue(into: &result)
            }
        }
    }

    package func attribute(_ namespace: String, _ localName: String) -> String? {
        attributes.first { $0.name.namespace == namespace && $0.name.localName == localName }?.value
    }

    package func setAttribute(_ name: XmlName, _ value: String) {
        if let index = attributes.firstIndex(where: { $0.name == name }) {
            attributes[index] = XmlAttribute(name: attributes[index].name, value: value)
        } else {
            attributes.append(XmlAttribute(name: name, value: value))
        }
    }

    package func setAttribute(_ namespace: String, _ localName: String, _ value: String) {
        setAttribute(XmlName(namespace: namespace, localName: localName), value)
    }

    package func removeAttribute(_ namespace: String, _ localName: String) {
        attributes.removeAll { $0.name.namespace == namespace && $0.name.localName == localName }
    }

    // MARK: - Children

    package func appendChild(_ node: TemplateXmlNode) {
        node.removeFromParent()
        node.parent = self
        children.append(node)
    }

    package func insertChild(_ node: TemplateXmlNode, at index: Int) {
        node.removeFromParent()
        node.parent = self
        children.insert(node, at: max(0, min(index, children.count)))
    }

    package func removeChild(at index: Int) {
        guard children.indices.contains(index) else { return }
        children[index].parent = nil
        children.remove(at: index)
    }

    package func replaceChild(at index: Int, with nodes: [TemplateXmlNode]) {
        guard children.indices.contains(index) else { return }
        children[index].parent = nil
        children.remove(at: index)
        for (offset, node) in nodes.enumerated() {
            node.removeFromParent()
            node.parent = self
            children.insert(node, at: index + offset)
        }
    }

    package func indexOf(_ node: TemplateXmlNode) -> Int? {
        children.firstIndex { $0 === node }
    }

    /// Replaces all children with the given nodes (they are detached first).
    package func replaceAllChildren(_ nodes: [TemplateXmlNode]) {
        for child in children { child.parent = nil }
        children = []
        for node in nodes {
            node.removeFromParent()
            node.parent = self
            children.append(node)
        }
    }

    /// A deep, independent copy of this element.
    package func clone() -> TemplateXmlElement {
        let copy = TemplateXmlElement(name: name, attributes: attributes)
        copy.declarations = declarations
        for child in children {
            if let text = child as? TemplateXmlText {
                copy.appendChild(TemplateXmlText(text.value))
            } else if let element = child as? TemplateXmlElement {
                copy.appendChild(element.clone())
            }
        }
        return copy
    }

    // MARK: - Traversal

    /// All descendant elements (depth-first), in document order.
    package func descendants() -> [TemplateXmlElement] {
        var result: [TemplateXmlElement] = []
        for child in children {
            if let element = child as? TemplateXmlElement {
                result.append(element)
                result.append(contentsOf: element.descendants())
            }
        }
        return result
    }

    /// This element and all its descendants (depth-first), in document order.
    package func descendantsAndSelf() -> [TemplateXmlElement] {
        [self] + descendants()
    }

    /// All descendant elements with the given resolved name, in document order.
    package func descendants(_ namespace: String, _ localName: String) -> [TemplateXmlElement] {
        descendants().filter { $0.name.namespace == namespace && $0.name.localName == localName }
    }

    /// The direct child elements with the given resolved name.
    package func elements(_ namespace: String, _ localName: String) -> [TemplateXmlElement] {
        children.compactMap { child in
            guard let element = child as? TemplateXmlElement,
                  element.name.namespace == namespace, element.name.localName == localName else {
                return nil
            }
            return element
        }
    }

    /// The first direct child element with the given name.
    package func element(_ namespace: String, _ localName: String) -> TemplateXmlElement? {
        elements(namespace, localName).first
    }

    /// All descendant text nodes (XText), in document order, including text
    /// nested in spans/runs.
    package func descendantTexts() -> [TemplateXmlText] {
        var result: [TemplateXmlText] = []
        for child in children {
            if let text = child as? TemplateXmlText {
                result.append(text)
            } else if let element = child as? TemplateXmlElement {
                result.append(contentsOf: element.descendantTexts())
            }
        }
        return result
    }

    // MARK: - Conversion from the reader DOM

    /// Builds a mutable tree from a parsed `XmlElement`.
    package static func from(_ element: XmlElement) -> TemplateXmlElement {
        let node = TemplateXmlElement(name: element.name, attributes: element.attributes)
        node.declarations = element.declarations
        for child in element.children {
            switch child {
            case let .element(childElement):
                node.appendChild(TemplateXmlElement.from(childElement))
            case let .text(value):
                node.appendChild(TemplateXmlText(value))
            }
        }
        return node
    }

    /// Builds a mutable tree from the top-level nodes of a fragment.
    package static func from(_ nodes: [XmlNode]) -> [TemplateXmlNode] {
        nodes.map { node in
            switch node {
            case let .element(element): return TemplateXmlElement.from(element)
            case let .text(value): return TemplateXmlText(value)
            }
        }
    }

    /// Serializes this element to UTF-8 bytes (with the XML declaration), like
    /// `TemplatePackage.saveXml`.
    package func serialized() throws -> [UInt8] {
        let writer = XmlWriter()
        TemplateXmlSerializer.write(self, writer)
        return try writer.bytes()
    }

    /// Serializes this element without the XML declaration (fragment).
    package func serializedWithoutDeclaration() throws -> [UInt8] {
        let writer = XmlWriter(includeDeclaration: false)
        TemplateXmlSerializer.write(self, writer)
        return try writer.bytes()
    }
}

/// A mutable text node.
package final class TemplateXmlText: TemplateXmlNode {
    package var value: String

    package init(_ value: String, parent: TemplateXmlElement? = nil) {
        self.value = value
        super.init(parent: parent)
    }
}

/// Streams a `TemplateXmlElement` tree into an `XmlWriter`.
///
/// Nodes and attributes the writers construct programmatically may carry a
/// namespace but no prefix. An unprefixed attribute cannot be in a namespace
/// (XML Namespaces), and an unprefixed element with a non-`xml` namespace would
/// be re-bound to the default namespace of the enclosing root — so a canonical
/// prefix is supplied for the well-known namespaces. A prefixed name keeps its
/// prefix.
package enum TemplateXmlSerializer {
    /// Well-known prefixes of the OOXML/ODF namespaces, used when a synthesized
    /// node has none.
    private static let canonicalPrefixes: [String: String] = [
        "http://www.w3.org/XML/1998/namespace": "xml",
        "http://schemas.openxmlformats.org/wordprocessingml/2006/main": "w",
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships": "r",
        "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing": "wp",
        "http://schemas.openxmlformats.org/drawingml/2006/main": "a",
        "http://schemas.openxmlformats.org/drawingml/2006/picture": "pic",
        "http://schemas.openxmlformats.org/package/2006/relationships": "",
        "http://schemas.openxmlformats.org/package/2006/content-types": "",
        "urn:oasis:names:tc:opendocument:xmlns:office:1.0": "office",
        "urn:oasis:names:tc:opendocument:xmlns:text:1.0": "text",
        "urn:oasis:names:tc:opendocument:xmlns:table:1.0": "table",
        "urn:oasis:names:tc:opendocument:xmlns:style:1.0": "style",
        "urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0": "fo",
        "urn:oasis:names:tc:opendocument:xmlns:drawing:1.0": "draw",
        "urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0": "svg",
        "http://www.w3.org/1999/xlink": "xlink",
        "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0": "manifest",
        "urn:oasis:names:tc:opendocument:xmlns:meta:1.0": "meta",
        "http://purl.org/dc/elements/1.1/": "dc",
    ]

    static func prefix(_ name: XmlName) -> String {
        if !name.prefix.isEmpty { return name.prefix }
        return canonicalPrefixes[name.namespace] ?? ""
    }

    package static func write(_ element: TemplateXmlElement, _ writer: XmlWriter) {
        writer.startElement(prefix(element.name), element.name.localName, element.name.namespace)
        writer.attributes(element.attributes, declarations: element.declarations, prefix: prefix)
        for child in element.children {
            if let text = child as? TemplateXmlText {
                writer.writeString(text.value)
            } else if let childElement = child as? TemplateXmlElement {
                write(childElement, writer)
            }
        }
        writer.endElement()
    }
}
