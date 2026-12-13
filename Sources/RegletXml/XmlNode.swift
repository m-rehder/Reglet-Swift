// RegletXml: a small, dependency-free, namespace-aware XML parser.

/// Errors raised for malformed XML. The readers map these to
/// `RegletError.validation`; the parser itself does not depend on Core.
public struct XmlError: Error, Equatable, CustomStringConvertible, Sendable {
    /// Human-readable description of the problem.
    public let message: String
    /// Byte offset (UTF-8) into the input where the problem was detected.
    public let offset: Int

    public init(_ message: String, offset: Int) {
        self.message = message
        self.offset = offset
    }

    public var description: String {
        "XML error at byte \(offset): \(message)"
    }
}

/// A namespace-qualified name. The prefix is kept for diagnostics; equality is
/// based on the resolved namespace URI and the local name.
public struct XmlName: Sendable {
    /// The namespace URI; empty for an unprefixed name in the default namespace
    /// or a name with no namespace.
    public let namespace: String
    /// The local name (without prefix).
    public let localName: String
    /// The prefix as written; empty if none.
    public let prefix: String

    public init(namespace: String, localName: String, prefix: String = "") {
        self.namespace = namespace
        self.localName = localName
        self.prefix = prefix
    }

    /// The name as written (`prefix:local` or `local`).
    public var qualifiedName: String {
        prefix.isEmpty ? localName : "\(prefix):\(localName)"
    }
}

extension XmlName: Hashable {
    /// Namespace and local name identify a name; the prefix is incidental.
    public static func == (lhs: XmlName, rhs: XmlName) -> Bool {
        lhs.namespace == rhs.namespace && lhs.localName == rhs.localName
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(namespace)
        hasher.combine(localName)
    }
}

/// An attribute with a resolved namespace.
public struct XmlAttribute: Equatable, Sendable {
    public let name: XmlName
    public let value: String

    public init(name: XmlName, value: String) {
        self.name = name
        self.value = value
    }
}

/// A namespace declaration written on an element (`xmlns:prefix="uri"`; the empty prefix is the
/// default namespace). `position` is the number of attributes before it, so it can be written back in
/// its place: a declaration only `mc:Ignorable` names would otherwise be lost on a round trip.
public struct XmlNamespaceDeclaration: Equatable, Sendable {
    public let prefix: String
    public let uri: String
    public let position: Int

    public init(prefix: String, uri: String, position: Int) {
        self.prefix = prefix
        self.uri = uri
        self.position = position
    }
}

/// A parsed element with children, attributes and text content. This is the
/// in-memory shape the readers consume; the pull parser builds it streaming.
public final class XmlElement {
    public let name: XmlName
    public package(set) var attributes: [XmlAttribute]
    /// Child nodes in document order (elements and text).
    public package(set) var children: [XmlNode]
    /// The byte offset (UTF-8) of the start tag's `<` in the parsed input; 0 for a built element.
    public package(set) var sourceOffset = 0
    /// The byte offset just past the element's end tag (or `/>`) in the parsed input; 0 for a built element.
    public package(set) var sourceEnd = 0
    /// Namespace declarations that were in scope on this element
    /// (prefix → URI, where the empty prefix is the default namespace).
    public let namespaces: [String: String]
    /// The namespace declarations written on this element itself, in document order.
    public internal(set) var declarations: [XmlNamespaceDeclaration] = []

    /// Creates an empty element (used by the writers to build merge nodes).
    public init(
        name: XmlName,
        attributes: [XmlAttribute] = [],
        namespaces: [String: String] = [:]
    ) {
        self.name = name
        self.attributes = attributes
        self.namespaces = namespaces
        self.children = []
    }

    /// The concatenated text of all direct text children.
    public var text: String {
        var result = ""
        for child in children {
            if case let .text(value) = child { result += value }
        }
        return result
    }

    /// All descendant text, concatenated.
    public var allText: String {
        var result = ""
        collectText(into: &result)
        return result
    }

    private func collectText(into result: inout String) {
        for child in children {
            switch child {
            case let .text(value): result += value
            case let .element(element): element.collectText(into: &result)
            }
        }
    }

    /// The value of the attribute with the given resolved name, or nil.
    public func attribute(_ namespace: String, _ localName: String) -> String? {
        attributes.first { $0.name.namespace == namespace && $0.name.localName == localName }?.value
    }

    /// Child elements with the given resolved name, in document order.
    public func elements(_ namespace: String, _ localName: String) -> [XmlElement] {
        children.compactMap { child in
            guard case let .element(element) = child,
                  element.name.namespace == namespace,
                  element.name.localName == localName else { return nil }
            return element
        }
    }

    /// All child elements, in document order.
    public var elements: [XmlElement] {
        children.compactMap { child in
            if case let .element(element) = child { return element }
            return nil
        }
    }

    /// The first child element with the given resolved name.
    public func firstElement(_ namespace: String, _ localName: String) -> XmlElement? {
        elements(namespace, localName).first
    }

    /// All descendant elements (depth-first), in document order.
    public func descendants() -> [XmlElement] {
        var result: [XmlElement] = []
        for child in children {
            if case let .element(element) = child {
                result.append(element)
                result.append(contentsOf: element.descendants())
            }
        }
        return result
    }

    /// This element and all its descendants (depth-first), in document order.
    /// The counterpart of `XElement.DescendantsAndSelf`.
    public func descendantsAndSelf() -> [XmlElement] {
        [self] + descendants()
    }

    /// All descendant elements with the given resolved name, in document order.
    public func descendants(_ namespace: String, _ localName: String) -> [XmlElement] {
        descendants().filter { $0.name.namespace == namespace && $0.name.localName == localName }
    }

    // MARK: - Mutation

    /// Appends an element as the last child.
    public func appendChild(_ element: XmlElement) {
        children.append(.element(element))
    }

    /// Inserts an element before the child at `index` (clamped to the bounds).
    public func insertChild(_ element: XmlElement, at index: Int) {
        children.insert(.element(element), at: max(0, min(index, children.count)))
    }

    /// Sets or replaces an attribute. The `XmlName` carries namespace and
    /// prefix, so callers pass a fully qualified name (e.g. `w:id`).
    public func setAttribute(_ name: XmlName, _ value: String) {
        if let index = attributes.firstIndex(where: { $0.name == name }) {
            attributes[index] = XmlAttribute(name: attributes[index].name, value: value)
        } else {
            attributes.append(XmlAttribute(name: name, value: value))
        }
    }

    /// Removes the attribute with the given resolved name, if present.
    public func removeAttribute(_ namespace: String, _ localName: String) {
        attributes.removeAll { $0.name.namespace == namespace && $0.name.localName == localName }
    }

    /// A deep copy (the counterpart of `new XElement(element)`).
    public func copy() -> XmlElement {
        let result = XmlElement(name: name, attributes: attributes, namespaces: namespaces)
        result.children = children.map { child in
            switch child {
            case let .element(element): return .element(element.copy())
            case .text: return child
            }
        }
        return result
    }

    /// Removes the given child element (by identity), if present.
    @discardableResult
    public func removeChild(_ element: XmlElement) -> Bool {
        guard let index = children.firstIndex(where: {
            if case let .element(candidate) = $0 { return candidate === element }
            return false
        }) else { return false }
        children.remove(at: index)
        return true
    }
}

/// A child node: either an element or a text value.
public enum XmlNode {
    case element(XmlElement)
    case text(String)

    public var element: XmlElement? {
        if case let .element(element) = self { return element }
        return nil
    }
}
