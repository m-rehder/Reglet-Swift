import Foundation
import RegletCore
import RegletXml

/// Reads "Strict Open XML" (ISO/IEC 29500 strict, Word's own file type) as the transitional package it corresponds to:
/// the same parts with the transitional namespaces and relationship types, and lengths and percentages with a unit
/// ("36pt", "50%") as the plain numbers transitional files hold. The result is also the preserved source, so a
/// rewritten document is transitional throughout.
enum DocxStrict {
    private static let prefix = "http://purl.oclc.org/ooxml/"
    static let wordNamespace = prefix + "wordprocessingml/main"

    /// The package with every XML part in its transitional form; other parts are copied.
    static func toTransitional(_ zip: ZipReader) throws -> [UInt8] {
        let output = ZipWriter()
        let marker = Data(prefix.utf8)
        var remaining = ReaderGuard.maxDecodedBytes
        for entry in zip.allEntries where !entry.name.hasSuffix("/") {
            let data = try ReaderGuard.readBoundedBytes(zip, entry, limit: remaining)
            remaining -= data.count
            let strict = Data(data).range(of: marker) != nil && DocxFlatOpc.isXml(data)
            try output.add(entry.name, strict ? convert(try XmlPullParser.parse(data), isRoot: true).serialized() : data)
        }
        return output.finalize()
    }

    private static func convert(_ element: XmlElement, isRoot: Bool = false) -> TemplateXmlElement {
        let elementName = name(element.name)
        let result = TemplateXmlElement(name: elementName, attributes: element.attributes
            .filter { !(isRoot && $0.name.localName == "conformance") }
            .map { attribute in
                let attributeName = name(attribute.name)
                return XmlAttribute(name: attributeName, value: value(elementName, attributeName, attribute.value))
            })
        result.declarations = element.declarations.map {
            XmlNamespaceDeclaration(prefix: $0.prefix, uri: uri($0.uri), position: $0.position)
        }
        for child in element.children {
            switch child {
            case let .element(inner): result.appendChild(convert(inner))
            case let .text(text): result.appendChild(TemplateXmlText(text))
            }
        }
        return result
    }

    private static func name(_ name: XmlName) -> XmlName {
        XmlName(namespace: uri(name.namespace), localName: name.localName, prefix: name.prefix)
    }

    /// The transitional form of a strict namespace or relationship type: the year after the first segment, and two names
    /// with a hyphen.
    private static func uri(_ uri: String) -> String {
        guard uri.hasPrefix(prefix) else { return uri }
        let tail = uri.dropFirst(prefix.count)
        guard let slash = tail.firstIndex(of: "/"), slash > tail.startIndex else { return uri }
        let rest = tail[slash...]
            .replacingOccurrences(of: "extendedProperties", with: "extended-properties")
            .replacingOccurrences(of: "customProperties", with: "custom-properties")
        return "http://schemas.openxmlformats.org/" + tail[..<slash] + "/2006" + rest
    }

    private static func value(_ element: XmlName, _ attribute: XmlName, _ value: String) -> String {
        if value.hasPrefix(prefix) { return uri(value) }
        // Only these vocabularies state measures; a number format of a chart ("0%") or a custom part stays as it is.
        let word = element.namespace == DocxConstants.wordprocessingML && attribute.namespace == DocxConstants.wordprocessingML
        let drawing = element.namespace.hasPrefix("http://schemas.openxmlformats.org/drawingml/2006/")
        let chart = element.namespace == DocxCharts.chartNamespace
        guard word || drawing, !(chart && attribute.localName != "val"), let (number, unit) = measure(value) else { return value }

        let result: Double
        if unit == "%" {
            // Table widths count fiftieths of a percent, drawings thousandths; text scale, zoom and charts whole percents.
            result = number * (word ? (attribute.localName == "w" ? 50 : 1) : chart ? 1 : 1000)
        } else {
            let points: Double
            switch unit {
            case "mm": points = number * 72 / 25.4
            case "cm": points = number * 72 / 2.54
            case "in": points = number * 72
            case "pc", "pi": points = number * 12
            default: points = number
            }
            result = points * (drawing ? 12700 : ["sz", "szCs", "kern", "position"].contains(element.localName) ? 2 : 20)
        }
        return String(Int64(saturating: result.rounded(.toNearestOrEven)))
    }

    /// A number (at most nine digits before and after the point) directly followed by its unit.
    private static func measure(_ value: String) -> (Double, String)? {
        guard let unit = ["%", "mm", "cm", "in", "pt", "pc", "pi"].first(where: { value.hasSuffix($0) }) else { return nil }
        let number = value.dropLast(unit.count)
        let parts = (number.hasPrefix("-") ? number.dropFirst() : number).split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count),
              parts.allSatisfy({ (1...9).contains($0.utf8.count) && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let parsed = Double(number) else { return nil }
        return (parsed, unit)
    }
}
