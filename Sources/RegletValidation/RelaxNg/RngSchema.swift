import RegletXml

/// A RELAX NG schema in XML syntax, simplified into `RngPattern`s: grammar, start, define and ref
/// (non-element definitions are expanded where they are referenced, elements are shared so definitions can
/// recurse through them), element, attribute, group, interleave, choice, optional, zeroOrMore, oneOrMore,
/// mixed, list, empty, text, notAllowed, value, data with param and except, and the name classes name,
/// anyName, nsName and choice, with `ns` and `datatypeLibrary` inherited. shortcut: include, externalRef,
/// parentRef, nested grammars and combine are not supported (the ODF schemas use none of them); loading
/// fails with `ValidatorSchemaError` for them.
final class RngSchema {
    private static let rng = "http://relaxng.org/ns/structure/1.0"

    let patterns = RngPatterns()
    private(set) var start: RngPattern!
    /// The namespaces the schema names elements or attributes in; markup in other namespaces is foreign.
    private(set) var namespaces: Set<String> = []
    /// Namespace URI → prefix of the grammar's declarations, for messages.
    private(set) var prefixes: [String: String] = [:]

    private var defines: [String: XmlElement] = [:]
    private var elements: [ObjectIdentifier: RngPattern] = [:]
    private var pending: [(node: XmlElement, pattern: RngPattern)] = []
    private var expanding: Set<String> = []
    /// The inherited `ns` and `datatypeLibrary` of every schema element.
    private var inherited: [ObjectIdentifier: (ns: String, library: String)] = [:]

    init(_ grammar: XmlElement) throws {
        guard grammar.name.namespace == Self.rng, grammar.name.localName == "grammar" else {
            throw ValidatorSchemaError("The schema root is not rng:grammar.")
        }
        func inherit(_ node: XmlElement, _ ns: String, _ library: String) {
            let ns = node.attribute("", "ns") ?? ns, library = node.attribute("", "datatypeLibrary") ?? library
            inherited[ObjectIdentifier(node)] = (ns, library)
            for child in node.elements { inherit(child, ns, library) }
        }
        inherit(grammar, "", "")
        for define in grammar.elements(Self.rng, "define") {
            guard define.attribute("", "combine") == nil else { throw ValidatorSchemaError("rng:define with combine is not supported.") }
            if let name = define.attribute("", "name") { defines[name] = define }
        }
        for declaration in grammar.declarations where !declaration.prefix.isEmpty && prefixes[declaration.uri] == nil {
            prefixes[declaration.uri] = declaration.prefix
        }
        guard let startElement = grammar.firstElement(Self.rng, "start") else { throw ValidatorSchemaError("The grammar has no rng:start.") }
        start = try group(startElement.elements)
        // Fill element contents breadth-first: an element's content may reach further elements.
        var index = 0
        while index < pending.count {
            let (node, pattern) = pending[index]
            index += 1
            let children = node.elements
            pattern.content = try group(node.attribute("", "name") == nil ? Array(children.dropFirst()) : children)
        }
        namespaces = Set(pending.flatMap { $0.pattern.name.names.map(\.namespace) })
        func attributeNamespaces(_ node: XmlElement) throws {
            if node.name.namespace == Self.rng, node.name.localName == "attribute", let name = node.attribute("", "name"), name.contains(":") {
                namespaces.insert(try resolveName(node, name, isAttribute: true).namespace)
            }
            try node.elements.forEach(attributeNamespaces)
        }
        try attributeNamespaces(grammar)
    }

    func describe(_ name: QualifiedName) -> String {
        if name.namespace.isEmpty { return name.local }
        if let prefix = prefixes[name.namespace] { return prefix + ":" + name.local }
        return "{" + name.namespace + "}" + name.local
    }

    private func group(_ children: [XmlElement]) throws -> RngPattern {
        try children.reduce(patterns.empty) { patterns.group($0, try convert($1)) }
    }

    private func choice(_ children: [XmlElement]) throws -> RngPattern {
        var result: RngPattern?
        for child in children {
            let pattern = try convert(child)
            result = result.map { patterns.choice($0, pattern) } ?? pattern
        }
        return result ?? patterns.notAllowed
    }

    private func interleave(_ children: [XmlElement]) throws -> RngPattern {
        try children.reduce(patterns.empty) { patterns.interleave($0, try convert($1)) }
    }

    private func convert(_ node: XmlElement) throws -> RngPattern {
        // Annotations in other namespaces carry no meaning.
        guard node.name.namespace == Self.rng else { return patterns.empty }
        switch node.name.localName {
        case "element":
            if let element = elements[ObjectIdentifier(node)] { return element }
            let element = patterns.element(try nameClass(node, isAttribute: false))
            elements[ObjectIdentifier(node)] = element
            pending.append((node, element))
            return element
        case "attribute":
            let content = Array(node.elements.dropFirst(node.attribute("", "name") == nil ? 1 : 0))
            return patterns.attribute(try nameClass(node, isAttribute: true), content.isEmpty ? patterns.text : try group(content))
        case "group": return try group(node.elements)
        case "interleave": return try interleave(node.elements)
        case "choice": return try choice(node.elements)
        case "optional": return patterns.choice(try group(node.elements), patterns.empty)
        case "zeroOrMore": return patterns.choice(patterns.oneOrMore(try group(node.elements)), patterns.empty)
        case "oneOrMore": return patterns.oneOrMore(try group(node.elements))
        case "mixed": return patterns.interleave(try group(node.elements), patterns.text)
        case "list": return patterns.list(try group(node.elements))
        case "empty": return patterns.empty
        case "text": return patterns.text
        case "notAllowed": return patterns.notAllowed
        case "ref":
            let name = node.attribute("", "name") ?? ""
            guard let define = defines[name] else { throw ValidatorSchemaError("rng:ref to the undefined '\(name)'.") }
            guard expanding.insert(name).inserted else {
                throw ValidatorSchemaError("The definition '\(name)' refers to itself outside an element.")
            }
            defer { expanding.remove(name) }
            return try group(define.elements)
        case "value":
            return patterns.value(try datatype(node, defaultToken: true), node.allText)
        case "data":
            let except = node.firstElement(Self.rng, "except")
            return patterns.data(try datatype(node, defaultToken: false), try except.map { try choice($0.elements) })
        default:
            throw ValidatorSchemaError("rng:\(node.name.localName) is not supported.")
        }
    }

    private func datatype(_ node: XmlElement, defaultToken: Bool) throws -> Datatype {
        if defaultToken && node.attribute("", "type") == nil { return try Datatype.create("", "token", []) }
        let library = inherited[ObjectIdentifier(node)]?.library ?? ""
        let parameters = node.elements(Self.rng, "param").map { (name: $0.attribute("", "name") ?? "", value: $0.allText) }
        return try Datatype.create(library, node.attribute("", "type") ?? "token", parameters)
    }

    private func nameClass(_ node: XmlElement, isAttribute: Bool) throws -> NameClass {
        if let name = node.attribute("", "name") { return .single(try resolveName(node, name, isAttribute: isAttribute)) }
        guard let first = node.elements.first else { throw ValidatorSchemaError("An element or attribute has no name.") }
        return try nameClassFrom(first, isAttribute: isAttribute)
    }

    private func nameClassFrom(_ node: XmlElement, isAttribute: Bool) throws -> NameClass {
        let except = try node.firstElement(Self.rng, "except").map { try choices($0.elements, isAttribute: isAttribute) }
        switch node.name.localName {
        case "name":
            return .single(try resolveName(node, node.allText.trimmingCharacters(in: .whitespacesAndNewlines), isAttribute: isAttribute))
        case "anyName": return .any(except: except)
        case "nsName": return .namespace(inherited[ObjectIdentifier(node)]?.ns ?? "", except: except)
        case "choice": return try choices(node.elements, isAttribute: isAttribute)
        default: throw ValidatorSchemaError("The name class rng:\(node.name.localName) is not supported.")
        }
    }

    private func choices(_ nodes: [XmlElement], isAttribute: Bool) throws -> NameClass {
        let classes = try nodes.map { try nameClassFrom($0, isAttribute: isAttribute) }
        guard var result = classes.first else { throw ValidatorSchemaError("An empty name class choice.") }
        for next in classes.dropFirst() { result = .choice(result, next) }
        return result
    }

    /// A prefixed name takes its prefix's namespace; an unprefixed one the inherited ns (attributes: none,
    /// unless the node says).
    private func resolveName(_ node: XmlElement, _ name: String, isAttribute: Bool) throws -> QualifiedName {
        if let colon = name.firstIndex(of: ":"), colon > name.startIndex {
            let prefix = String(name[..<colon])
            // The xml prefix is bound by definition and never declared.
            guard let uri = prefix == "xml" ? "http://www.w3.org/XML/1998/namespace" : node.namespaces[prefix] else {
                throw ValidatorSchemaError("The prefix of '\(name)' is not declared.")
            }
            return QualifiedName(namespace: uri, local: String(name[name.index(after: colon)...]))
        }
        let ns = isAttribute ? node.attribute("", "ns") ?? "" : inherited[ObjectIdentifier(node)]?.ns ?? ""
        return QualifiedName(namespace: ns, local: name)
    }
}

import Foundation
