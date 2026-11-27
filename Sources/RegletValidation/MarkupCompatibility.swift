import RegletXml

/// Applies Office's markup compatibility (ECMA-376 part 3) before schema validation, as Office 2019 reads a
/// part: `mc:AlternateContent` becomes its first choice whose namespaces are understood, else its fallback;
/// elements and attributes of Office 2010+ extension namespaces are understood and set aside unvalidated;
/// those of other namespaces listed in `mc:Ignorable` are dropped. An extension namespace used without being
/// ignorable is reported, because Office 2007 and other ECMA-only readers cannot open the part.
enum MarkupCompatibility {
    static let mc = "http://schemas.openxmlformats.org/markup-compatibility/2006"

    static func apply(_ part: LoadedXml, _ name: String, _ issues: IssueList) throws {
        let root = part.root
        var ignorable: Set<String> = []
        func collect(_ element: XmlElement) {
            if let value = element.attribute(mc, "Ignorable") {
                for prefix in value.split(separator: " ") {
                    if let uri = element.namespaces[String(prefix)] { ignorable.insert(uri) }
                }
            }
            element.elements.forEach(collect)
        }
        collect(root)

        func understood(_ uri: String) -> Bool { OoxmlSchemas.isKnown(uri) || OoxmlSchemas.isOfficeExtension(uri) }
        func choose(_ alternate: XmlElement) -> XmlElement? {
            alternate.elements(mc, "Choice").first { candidate in
                (candidate.attribute("", "Requires") ?? "").split(separator: " ").allSatisfy { prefix in
                    candidate.namespaces[String(prefix)].map(understood) ?? false
                }
            } ?? alternate.firstElement(mc, "Fallback")
        }
        func resolve(_ nodes: [XmlNode]) -> [XmlNode] {
            nodes.flatMap { node -> [XmlNode] in
                guard case let .element(element) = node else { return [node] }
                if element.name.namespace == mc && element.name.localName == "AlternateContent" {
                    return choose(element).map { resolve($0.children) } ?? []
                }
                element.children = resolve(element.children)
                return [node]
            }
        }
        root.children = resolve(root.children)

        var reported: Set<String> = []
        func report(_ uri: String, _ line: Int) throws {
            if !ignorable.contains(uri) && reported.insert(uri).inserted {
                try issues.warning(name, line,
                    "Uses the Office extension namespace \(uri) without declaring it in mc:Ignorable; Office 2007 and other ECMA-only readers cannot open the part.")
            }
        }
        func drop(_ uri: String) -> Bool {
            !uri.isEmpty && !OoxmlSchemas.isKnown(uri) && (OoxmlSchemas.isOfficeExtension(uri) || ignorable.contains(uri))
        }
        func reportDropped(_ element: XmlElement) throws {
            if OoxmlSchemas.isOfficeExtension(element.name.namespace) { try report(element.name.namespace, part.line(element)) }
            try element.elements.forEach(reportDropped)
        }
        func clean(_ element: XmlElement) throws {
            var kept: [XmlNode] = []
            for child in element.children {
                if case let .element(childElement) = child, drop(childElement.name.namespace) {
                    try reportDropped(childElement)
                    continue
                }
                kept.append(child)
            }
            element.children = kept
            var attributes: [XmlAttribute] = []
            for attribute in element.attributes {
                let uri = attribute.name.namespace
                if uri == mc || drop(uri) {
                    if OoxmlSchemas.isOfficeExtension(uri) { try report(uri, part.line(element)) }
                    continue
                }
                attributes.append(attribute)
            }
            element.attributes = attributes
            try element.elements.forEach(clean)
        }
        try clean(root)
    }
}
