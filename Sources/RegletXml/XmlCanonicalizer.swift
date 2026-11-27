/// Canonical XML 1.0 (C14N, without comments) of an element and its subtree, for XML signatures
/// (XMLDSig). The element is the apex of the node set: it renders every namespace in scope, a
/// descendant only the declarations that change. Attributes are sorted by namespace URI and local
/// name. Comments and processing instructions are not kept by the parser and are not rendered.
package enum XmlCanonicalizer {
    private static let xmlNamespace = "http://www.w3.org/XML/1998/namespace"

    package static func canonicalize(_ element: XmlElement) -> [UInt8] {
        var output = ""
        append(&output, element, [:])
        return Array(output.utf8)
    }

    private static func append(_ output: inout String, _ element: XmlElement, _ parentRendered: [String: String]) {
        var rendered = parentRendered
        output += "<" + element.name.qualifiedName

        // Namespace declarations first, the default namespace before the prefixes in byte order.
        let declarations = element.namespaces
            .filter { !($0.key == "xml" && $0.value == xmlNamespace) }
            .sorted { Array($0.key.utf8).lexicographicallyPrecedes(Array($1.key.utf8)) }
        for (prefix, uri) in declarations where rendered[prefix] != uri {
            // An empty default namespace is only rendered when an ancestor rendered a non-empty one.
            if prefix.isEmpty, uri.isEmpty, rendered[""] == nil { continue }
            rendered[prefix] = uri
            output += prefix.isEmpty ? " xmlns=\"" : " xmlns:\(prefix)=\""
            output += escapeAttribute(uri) + "\""
        }

        let attributes = element.attributes.sorted { left, right in
            if left.name.namespace != right.name.namespace {
                return Array(left.name.namespace.utf8).lexicographicallyPrecedes(Array(right.name.namespace.utf8))
            }
            return Array(left.name.localName.utf8).lexicographicallyPrecedes(Array(right.name.localName.utf8))
        }
        for attribute in attributes {
            output += " " + attribute.name.qualifiedName + "=\"" + escapeAttribute(attribute.value) + "\""
        }
        output += ">"
        for child in element.children {
            switch child {
            case let .element(inner): append(&output, inner, rendered)
            case let .text(value): output += escapeText(value)
            }
        }
        output += "</" + element.name.qualifiedName + ">"
    }

    private static func escapeAttribute(_ value: String) -> String {
        var result = ""
        for character in value.unicodeScalars {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case "\"": result += "&quot;"
            case "\t": result += "&#x9;"
            case "\n": result += "&#xA;"
            case "\r": result += "&#xD;"
            default: result.unicodeScalars.append(character)
            }
        }
        return result
    }

    private static func escapeText(_ value: String) -> String {
        var result = ""
        for character in value.unicodeScalars {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\r": result += "&#xD;"
            default: result.unicodeScalars.append(character)
            }
        }
        return result
    }
}
