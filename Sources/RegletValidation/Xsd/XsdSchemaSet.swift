import Foundation
import RegletXml

/// XML Schemas translated into the derivative patterns of the RELAX NG validator (the decision of §35: an
/// own XSD validator instead of .NET's System.Xml.Schema). It covers what the ECMA-376 schemas use:
/// global and local elements and attributes (with `elementFormDefault`, `attributeFormDefault` and
/// `form`), complex types with sequence, choice, all, group references, `minOccurs`/`maxOccurs`, mixed
/// content, simple content, complex-content extension and restriction, attribute groups, `xsd:any`; simple
/// types by restriction (facets and enumerations), list and union over the XML Schema datatypes; the
/// built-in attributes of the XML namespace. Every global element may be a part's root.
/// shortcut: `xsd:any` accepts any well-formed content whatever its `processContents`, and a `maxOccurs`
/// more than 64 above `minOccurs` counts as unbounded; identity constraints, substitution groups and
/// `anyAttribute` are not supported (the ECMA schemas use none of them).
final class XsdSchemaSet: RngGrammar {
    static let xsd = "http://www.w3.org/2001/XMLSchema"
    static let xmlNamespace = "http://www.w3.org/XML/1998/namespace"

    let patterns = RngPatterns()
    private(set) var start: RngPattern!
    /// The target namespaces of the schemas.
    private(set) var namespaces: Set<String> = []
    private var prefixes: [String: String] = [:]

    /// One schema document's settings, carried to every declaration in it.
    private struct Context {
        let targetNamespace: String
        let qualifiedElements: Bool
        let qualifiedAttributes: Bool
    }

    private struct Declaration {
        let node: XmlElement
        let context: Context
    }

    private enum Kind: Hashable { case element, complexType, simpleType, group, attributeGroup, attribute }
    private struct GlobalKey: Hashable {
        let kind: Kind
        let name: QualifiedName
    }

    /// A complex type split into its parts, so extension and restriction can combine them.
    private struct ComplexParts {
        var particle: RngPattern
        var attributes: [(name: QualifiedName, pattern: RngPattern)]
        var mixed: Bool
        /// The text of a type with simple content.
        var simple: RngPattern?
    }

    private var globals: [GlobalKey: Declaration] = [:]
    private var globalElements: [QualifiedName: RngPattern] = [:]
    private var complexTypes: [QualifiedName: ComplexParts] = [:]
    private var simpleTypes: [QualifiedName: XsdSimpleType] = [:]
    private var groups: [QualifiedName: RngPattern] = [:]
    private var attributeGroups: [QualifiedName: [(name: QualifiedName, pattern: RngPattern)]] = [:]
    private var resolving: Set<GlobalKey> = []
    private var pending: [(node: XmlElement, context: Context, pattern: RngPattern)] = []
    private var anonymous = 0
    private lazy var anyElement: RngPattern = {
        let element = patterns.element(.any(except: nil))
        element.content = anyContent(element)
        return element
    }()

    init(_ documents: [XmlElement]) throws {
        for root in documents {
            guard root.name.namespace == Self.xsd, root.name.localName == "schema" else {
                throw ValidatorSchemaError("A schema root is not xsd:schema.")
            }
            let context = Context(
                targetNamespace: root.attribute("", "targetNamespace") ?? "",
                qualifiedElements: root.attribute("", "elementFormDefault") == "qualified",
                qualifiedAttributes: root.attribute("", "attributeFormDefault") == "qualified")
            namespaces.insert(context.targetNamespace)
            for declaration in root.declarations where !declaration.prefix.isEmpty && prefixes[declaration.uri] == nil {
                prefixes[declaration.uri] = declaration.prefix
            }
            for child in root.elements where child.name.namespace == Self.xsd {
                let kind: Kind
                switch child.name.localName {
                case "element": kind = .element
                case "complexType": kind = .complexType
                case "simpleType": kind = .simpleType
                case "group": kind = .group
                case "attributeGroup": kind = .attributeGroup
                case "attribute": kind = .attribute
                default: continue
                }
                guard let name = child.attribute("", "name") else { continue }
                let key = GlobalKey(kind: kind, name: QualifiedName(namespace: context.targetNamespace, local: name))
                if globals[key] == nil { globals[key] = Declaration(node: child, context: context) }
            }
        }
        prefixes[Self.xmlNamespace] = "xml"
        // Built here, so the frozen set is only read by the validators that share it.
        _ = anyElement
        let roots = try globals.keys.filter { $0.kind == .element }.sorted { ($0.name.namespace, $0.name.local) < ($1.name.namespace, $1.name.local) }
            .map { try globalElement($0.name) }
        start = roots.reduce(patterns.notAllowed) { patterns.choice($0, $1) }
        // Fill element contents breadth-first: an element's content may reach further elements.
        var index = 0
        while index < pending.count {
            let (node, context, pattern) = pending[index]
            index += 1
            pattern.content = try elementContent(node, context)
        }
    }

    func describe(_ name: QualifiedName) -> String {
        if name.namespace.isEmpty { return name.local }
        if let prefix = prefixes[name.namespace] { return prefix + ":" + name.local }
        return "{" + name.namespace + "}" + name.local
    }

    // MARK: - Names

    private func qname(_ node: XmlElement, _ text: String) throws -> QualifiedName {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let colon = trimmed.firstIndex(of: ":") {
            let prefix = String(trimmed[..<colon])
            guard let uri = prefix == "xml" ? Self.xmlNamespace : node.namespaces[prefix] else {
                throw ValidatorSchemaError("The prefix of '\(trimmed)' is not declared.")
            }
            return QualifiedName(namespace: uri, local: String(trimmed[trimmed.index(after: colon)...]))
        }
        return QualifiedName(namespace: node.namespaces[""] ?? "", local: trimmed)
    }

    private func children(_ node: XmlElement) -> [XmlElement] {
        node.elements.filter { $0.name.namespace == Self.xsd && $0.name.localName != "annotation" }
    }

    private func declaration(_ kind: Kind, _ name: QualifiedName) throws -> Declaration {
        guard let declaration = globals[GlobalKey(kind: kind, name: name)] else {
            throw ValidatorSchemaError("The schema refers to the undeclared \(kind) \(describe(name)).")
        }
        return declaration
    }

    // MARK: - Elements

    private func globalElement(_ name: QualifiedName) throws -> RngPattern {
        if let element = globalElements[name] { return element }
        let declaration = try declaration(.element, name)
        let element = patterns.element(.single(name))
        globalElements[name] = element
        pending.append((declaration.node, declaration.context, element))
        return element
    }

    private func localElement(_ node: XmlElement, _ context: Context) throws -> RngPattern {
        if let ref = node.attribute("", "ref") { return try globalElement(try qname(node, ref)) }
        guard let local = node.attribute("", "name") else { throw ValidatorSchemaError("A local element has neither name nor ref.") }
        let qualified = node.attribute("", "form").map { $0 == "qualified" } ?? context.qualifiedElements
        let element = patterns.element(.single(QualifiedName(namespace: qualified ? context.targetNamespace : "", local: local)))
        pending.append((node, context, element))
        return element
    }

    /// The content of an element declaration: its named or inline type, or any content.
    private func elementContent(_ node: XmlElement, _ context: Context) throws -> RngPattern {
        if let type = node.attribute("", "type") { return try typeContent(try qname(node, type)) }
        for child in children(node) {
            switch child.localName {
            case "complexType": return combine(try complexParts(child, context))
            case "simpleType": return data(try simpleType(child, context))
            default: continue
            }
        }
        return anyContent(anyElement)
    }

    private func typeContent(_ name: QualifiedName) throws -> RngPattern {
        if name.namespace == Self.xsd {
            return name.local == "anyType" ? anyContent(anyElement) : data(try XsdSimpleType.builtIn(name.local))
        }
        if globals[GlobalKey(kind: .complexType, name: name)] != nil { return combine(try globalComplex(name)) }
        return data(try globalSimple(name))
    }

    /// Attributes, then the content (mixed with text when the type says so).
    private func combine(_ parts: ComplexParts) -> RngPattern {
        let attributes = parts.attributes.reduce(patterns.empty) { patterns.group($0, $1.pattern) }
        let content = parts.simple ?? (parts.mixed ? patterns.interleave(parts.particle, patterns.text) : parts.particle)
        return patterns.group(attributes, content)
    }

    /// Any well-formed content: attributes, text and elements of any name.
    private func anyContent(_ element: RngPattern) -> RngPattern {
        let item = patterns.choice(patterns.attribute(.any(except: nil), patterns.text), element)
        return patterns.interleave(patterns.choice(patterns.oneOrMore(item), patterns.empty), patterns.text)
    }

    // MARK: - Complex types

    private func globalComplex(_ name: QualifiedName) throws -> ComplexParts {
        if let parts = complexTypes[name] { return parts }
        let key = GlobalKey(kind: .complexType, name: name)
        guard resolving.insert(key).inserted else { throw ValidatorSchemaError("The type \(describe(name)) derives from itself.") }
        defer { resolving.remove(key) }
        let declaration = try declaration(.complexType, name)
        let parts = try complexParts(declaration.node, declaration.context)
        complexTypes[name] = parts
        return parts
    }

    private func complexParts(_ node: XmlElement, _ context: Context) throws -> ComplexParts {
        var parts = ComplexParts(particle: patterns.empty, attributes: [], mixed: node.attribute("", "mixed") == "true", simple: nil)
        for child in children(node) {
            switch child.localName {
            case "simpleContent", "complexContent":
                let mixed = child.attribute("", "mixed").map { $0 == "true" } ?? parts.mixed
                guard let derivation = children(child).first, let base = derivation.attribute("", "base") else {
                    throw ValidatorSchemaError("A \(child.localName) has no derivation with a base.")
                }
                let baseName = try qname(derivation, base)
                var baseParts: ComplexParts
                if baseName.namespace == Self.xsd && baseName.local == "anyType" {
                    baseParts = ComplexParts(particle: patterns.empty, attributes: [], mixed: false, simple: nil)
                } else if globals[GlobalKey(kind: .complexType, name: baseName)] != nil {
                    baseParts = try globalComplex(baseName)
                } else {
                    let simple = baseName.namespace == Self.xsd ? try XsdSimpleType.builtIn(baseName.local) : try globalSimple(baseName)
                    baseParts = ComplexParts(particle: patterns.empty, attributes: [], mixed: false, simple: data(simple))
                }
                let own = try particleAndAttributes(children(derivation), context)
                if derivation.localName == "extension" {
                    parts.particle = patterns.group(baseParts.particle, own.particle)
                } else {
                    parts.particle = child.localName == "simpleContent" ? baseParts.particle : own.particle
                }
                parts.attributes = merge(baseParts.attributes, own.attributes)
                parts.simple = baseParts.simple
                parts.mixed = mixed || baseParts.mixed && derivation.localName == "extension"
            case "sequence", "choice", "all", "group", "attribute", "attributeGroup":
                continue
            default:
                throw ValidatorSchemaError("xsd:\(child.localName) in a complex type is not supported.")
            }
        }
        if !children(node).contains(where: { $0.localName == "simpleContent" || $0.localName == "complexContent" }) {
            let own = try particleAndAttributes(children(node), context)
            parts.particle = own.particle
            parts.attributes = own.attributes
        }
        return parts
    }

    /// Later attributes replace earlier ones of the same name (restriction and extension).
    private func merge(_ base: [(name: QualifiedName, pattern: RngPattern)], _ own: [(name: QualifiedName, pattern: RngPattern)])
        -> [(name: QualifiedName, pattern: RngPattern)] {
        base.filter { item in !own.contains { $0.name == item.name } } + own
    }

    private func particleAndAttributes(_ nodes: [XmlElement], _ context: Context) throws
        -> (particle: RngPattern, attributes: [(name: QualifiedName, pattern: RngPattern)]) {
        var particle = patterns.empty
        var attributes: [(name: QualifiedName, pattern: RngPattern)] = []
        for node in nodes {
            switch node.localName {
            case "sequence", "choice", "all", "group", "element", "any": particle = patterns.group(particle, try self.particle(node, context))
            case "attribute": attributes.append(try attribute(node, context))
            case "attributeGroup":
                guard let ref = node.attribute("", "ref") else { continue }
                attributes = merge(attributes, try globalAttributeGroup(try qname(node, ref)))
            case "anyAttribute": throw ValidatorSchemaError("xsd:anyAttribute is not supported.")
            default: continue
            }
        }
        return (particle, attributes)
    }

    private func particle(_ node: XmlElement, _ context: Context) throws -> RngPattern {
        let pattern: RngPattern
        switch node.localName {
        case "sequence":
            pattern = try children(node).reduce(patterns.empty) { patterns.group($0, try particle($1, context)) }
        case "choice":
            pattern = try children(node).map { try particle($0, context) }.reduce(nil) { (result: RngPattern?, next) in
                result.map { patterns.choice($0, next) } ?? next
            } ?? patterns.notAllowed
        case "all":
            pattern = try children(node).reduce(patterns.empty) { patterns.interleave($0, try particle($1, context)) }
        case "group":
            guard let ref = node.attribute("", "ref") else { throw ValidatorSchemaError("A group particle has no ref.") }
            pattern = try globalGroup(try qname(node, ref))
        case "element":
            pattern = try localElement(node, context)
        case "any":
            pattern = anyOf(node.attribute("", "namespace") ?? "##any", context)
        default:
            throw ValidatorSchemaError("xsd:\(node.localName) as a particle is not supported.")
        }
        return occurs(pattern, node)
    }

    private func occurs(_ pattern: RngPattern, _ node: XmlElement) -> RngPattern {
        let minimum = node.attribute("", "minOccurs").flatMap { Int($0) } ?? 1
        let maximumText = node.attribute("", "maxOccurs") ?? "1"
        let maximum = maximumText == "unbounded" ? nil : Int(maximumText).flatMap { $0 - minimum > 64 ? nil : $0 }
        var result = patterns.empty
        for _ in 0..<min(minimum, 64) { result = patterns.group(result, pattern) }
        if let maximum {
            var tail = patterns.empty
            if maximum > minimum {
                for _ in minimum..<maximum { tail = patterns.choice(patterns.group(pattern, tail), patterns.empty) }
            }
            return patterns.group(result, tail)
        }
        return patterns.group(result, patterns.choice(patterns.oneOrMore(pattern), patterns.empty))
    }

    /// `xsd:any`: an element of the allowed namespaces with any content.
    private func anyOf(_ namespaceList: String, _ context: Context) -> RngPattern {
        let name: NameClass
        switch namespaceList.trimmingCharacters(in: .whitespaces) {
        case "##any": return anyElement
        case "##other": name = .any(except: .choice(.namespace(context.targetNamespace, except: nil), .namespace("", except: nil)))
        case "##local": name = .namespace("", except: nil)
        case "##targetNamespace": name = .namespace(context.targetNamespace, except: nil)
        case let list:
            let uris = list.split(separator: " ").map { $0 == "##targetNamespace" ? context.targetNamespace : $0 == "##local" ? "" : String($0) }
            name = uris.dropFirst().reduce(NameClass.namespace(uris.first ?? "", except: nil)) { .choice($0, .namespace($1, except: nil)) }
        }
        let element = patterns.element(name)
        element.content = anyContent(anyElement)
        return element
    }

    private func globalGroup(_ name: QualifiedName) throws -> RngPattern {
        if let group = groups[name] { return group }
        let key = GlobalKey(kind: .group, name: name)
        guard resolving.insert(key).inserted else { throw ValidatorSchemaError("The group \(describe(name)) contains itself.") }
        defer { resolving.remove(key) }
        let declaration = try declaration(.group, name)
        let group = try children(declaration.node).reduce(patterns.empty) { patterns.group($0, try particle($1, declaration.context)) }
        groups[name] = group
        return group
    }

    // MARK: - Attributes

    private func attribute(_ node: XmlElement, _ context: Context) throws -> (name: QualifiedName, pattern: RngPattern) {
        let name: QualifiedName
        var typed: RngPattern
        if let ref = node.attribute("", "ref") {
            name = try qname(node, ref)
            if name.namespace == Self.xmlNamespace {
                typed = data(try XsdSimpleType.xmlAttribute(name.local))
            } else {
                let declaration = try declaration(.attribute, name)
                typed = try attributeType(declaration.node, declaration.context)
            }
        } else {
            guard let local = node.attribute("", "name") else { throw ValidatorSchemaError("A local attribute has neither name nor ref.") }
            let qualified = node.attribute("", "form").map { $0 == "qualified" } ?? context.qualifiedAttributes
            name = QualifiedName(namespace: qualified ? context.targetNamespace : "", local: local)
            typed = try attributeType(node, context)
        }
        let pattern = patterns.attribute(.single(name), typed)
        switch node.attribute("", "use") {
        case "required": return (name, pattern)
        case "prohibited": return (name, patterns.empty)
        default: return (name, patterns.choice(pattern, patterns.empty))
        }
    }

    private func attributeType(_ node: XmlElement, _ context: Context) throws -> RngPattern {
        if let type = node.attribute("", "type") {
            let name = try qname(node, type)
            return data(name.namespace == Self.xsd ? try XsdSimpleType.builtIn(name.local) : try globalSimple(name))
        }
        if let inline = children(node).first(where: { $0.localName == "simpleType" }) { return data(try simpleType(inline, context)) }
        return patterns.text
    }

    private func globalAttributeGroup(_ name: QualifiedName) throws -> [(name: QualifiedName, pattern: RngPattern)] {
        if let group = attributeGroups[name] { return group }
        let key = GlobalKey(kind: .attributeGroup, name: name)
        guard resolving.insert(key).inserted else { throw ValidatorSchemaError("The attribute group \(describe(name)) contains itself.") }
        defer { resolving.remove(key) }
        let declaration = try declaration(.attributeGroup, name)
        let group = try particleAndAttributes(children(declaration.node), declaration.context).attributes
        attributeGroups[name] = group
        return group
    }

    // MARK: - Simple types

    private func data(_ type: XsdSimpleType) -> RngPattern {
        patterns.data(Datatype(key: "xsd|\(ObjectIdentifier(type).hashValue)", check: type.allows), nil)
    }

    private func globalSimple(_ name: QualifiedName) throws -> XsdSimpleType {
        if name.namespace == Self.xsd { return try XsdSimpleType.builtIn(name.local) }
        if let type = simpleTypes[name] { return type }
        let key = GlobalKey(kind: .simpleType, name: name)
        guard resolving.insert(key).inserted else { throw ValidatorSchemaError("The simple type \(describe(name)) derives from itself.") }
        defer { resolving.remove(key) }
        let declaration = try declaration(.simpleType, name)
        let type = try simpleType(declaration.node, declaration.context)
        simpleTypes[name] = type
        return type
    }

    private func simpleType(_ node: XmlElement, _ context: Context) throws -> XsdSimpleType {
        guard let definition = children(node).first else { throw ValidatorSchemaError("A simple type has no definition.") }
        func referenced(_ attribute: String) throws -> XsdSimpleType? {
            try definition.attribute("", attribute).map { try globalSimple(try qname(definition, $0)) }
        }
        let inline = try children(definition).filter { $0.localName == "simpleType" }.map { try simpleType($0, context) }
        switch definition.localName {
        case "restriction":
            guard let base = try referenced("base") ?? inline.first else { throw ValidatorSchemaError("A restriction has no base.") }
            let facets = children(definition).filter { $0.localName != "simpleType" }.map { (name: $0.localName, value: $0.attribute("", "value") ?? "") }
            return try XsdSimpleType(restricting: base, facets: facets)
        case "list":
            guard let item = try referenced("itemType") ?? inline.first else { throw ValidatorSchemaError("A list has no item type.") }
            return XsdSimpleType(listOf: item)
        case "union":
            let members = try (definition.attribute("", "memberTypes") ?? "").split(separator: " ").map {
                try globalSimple(try qname(definition, String($0)))
            } + inline
            return XsdSimpleType(unionOf: members)
        default:
            throw ValidatorSchemaError("xsd:\(definition.localName) in a simple type is not supported.")
        }
    }
}

private extension XmlElement {
    var localName: String { name.localName }
}

/// An XML Schema simple type: a built-in datatype, a restriction with facets and enumerations, a list or a
/// union.
final class XsdSimpleType {
    private enum Variety {
        case builtIn(Datatype)
        case restriction(base: XsdSimpleType, facets: Datatype?, enumerations: [String])
        case list(XsdSimpleType)
        case union([XsdSimpleType])
    }

    private let variety: Variety
    /// The built-in type at the bottom of a restriction chain (for facets and enumeration equality).
    let primitive: String

    private init(_ variety: Variety, primitive: String) {
        self.variety = variety
        self.primitive = primitive
    }

    private static let lock = NSLock()
    private static var builtIns: [String: XsdSimpleType] = [:]

    static func builtIn(_ name: String) throws -> XsdSimpleType {
        lock.lock()
        defer { lock.unlock() }
        if let type = builtIns[name] { return type }
        let type = XsdSimpleType(.builtIn(try Datatype.create(Datatype.xsdLibrary, name, [])), primitive: name)
        builtIns[name] = type
        return type
    }

    /// The attributes of the XML namespace, which XML Schema knows without a schema.
    static func xmlAttribute(_ name: String) throws -> XsdSimpleType {
        switch name {
        case "space": return try XsdSimpleType(restricting: try builtIn("NCName"), facets: [("enumeration", "default"), ("enumeration", "preserve")])
        case "lang": return try builtIn("language")
        case "base": return try builtIn("anyURI")
        case "id": return try builtIn("ID")
        default: throw ValidatorSchemaError("xml:\(name) is not an attribute of the XML namespace.")
        }
    }

    convenience init(restricting base: XsdSimpleType, facets: [(name: String, value: String)]) throws {
        let enumerations = facets.filter { $0.name == "enumeration" }.map(\.value)
        let checked = facets.filter { $0.name != "enumeration" && $0.name != "whiteSpace" && $0.name != "totalDigits" && $0.name != "fractionDigits" }
        let datatype = checked.isEmpty ? nil : try Datatype.create(Datatype.xsdLibrary, base.primitiveForFacets, checked)
        self.init(.restriction(base: base, facets: datatype, enumerations: enumerations), primitive: base.primitive)
    }

    convenience init(listOf item: XsdSimpleType) {
        self.init(.list(item), primitive: "string")
    }

    convenience init(unionOf members: [XsdSimpleType]) {
        self.init(.union(members), primitive: "string")
    }

    /// Facets of a list or union apply to its text as a string.
    private var primitiveForFacets: String {
        switch variety {
        case .list, .union: return "string"
        default: return primitive
        }
    }

    func allows(_ value: String) -> Bool {
        switch variety {
        case .builtIn(let datatype):
            return datatype.allows(value)
        case let .restriction(base, facets, enumerations):
            guard base.allows(value), facets?.allows(value) ?? true else { return false }
            guard !enumerations.isEmpty else { return true }
            let equality = (try? Self.builtIn(primitiveForFacets)) ?? base
            return enumerations.contains { equality.equal($0, value) }
        case .list(let item):
            return Datatype.collapse(value).split(separator: " ").allSatisfy { item.allows(String($0)) }
        case .union(let members):
            return members.contains { $0.allows(value) }
        }
    }

    private func equal(_ schemaValue: String, _ value: String) -> Bool {
        if case let .builtIn(datatype) = variety { return datatype.equal(schemaValue, value) }
        return schemaValue == value
    }
}
