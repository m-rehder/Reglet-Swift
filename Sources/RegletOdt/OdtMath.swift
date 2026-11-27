import Foundation
import RegletCore
import RegletXml

/// An `Equation` as an ODF formula object (ADR-0031): a frame with `draw:object` that points at the sub document
/// `Object N` holding MathML. Mirrors the .NET `OdtMath`.
enum OdtMath {
    static let formulaMediaType = "application/vnd.oasis.opendocument.formula"
    static let mathMlNamespace = "http://www.w3.org/1998/Math/MathML"
    private static let ml = mathMlNamespace
    private static let baseSize = 12.0

    /// The equations of the body in document order with their object names; numbered after charts and objects.
    static func collect(_ document: PortableDocument, firstNumber: Int) -> [(equation: Equation, name: String)] {
        document.sections.flatMap { OdtCharts.enumerate($0.blocks) as [Equation] }
            .enumerated().map { ($0.element, "Object \(firstNumber + $0.offset)") }
    }

    static func has(_ blocks: [Block]) -> Bool { !(OdtCharts.enumerate(blocks) as [Equation]).isEmpty }

    static func writeParts(_ package: OdtPackageWriter, _ equations: [(equation: Equation, name: String)]) throws {
        for (equation, name) in equations {
            try package.addDirectoryEntry(name, formulaMediaType)
            try package.addXmlPart(name + "/content.xml") { writer in
                writer.startElement("math", "math", ml)
                writer.startElement("math", "semantics", ml)
                try writeNode(writer, equation.root)
                writer.endElement()
                writer.endElement()
            }
        }
    }

    private static func cm(_ points: Double) -> String { OdtCharts.cm(Length.unchecked(points)) }

    /// The paragraph style that aligns an equation (centred unless it asks for left or right).
    static func alignmentStyle(_ alignment: TextAlignment?) -> String {
        switch alignment {
        case .left?: return "MathLeft"
        case .right?: return "MathRight"
        default: return "MathCenter"
        }
    }

    /// The alignment an equation paragraph style stands for; nil for any other style (centred).
    static func alignmentOf(_ styleName: String?) -> TextAlignment? {
        switch styleName {
        case "MathLeft"?: return .left
        case "MathRight"?: return .right
        default: return nil
        }
    }

    /// The three automatic paragraph styles of equation paragraphs.
    static func writeAlignmentStyles(_ writer: XmlWriter) {
        for (name, align) in [("MathLeft", "start"), ("MathCenter", "center"), ("MathRight", "end")] {
            writer.startElement("style", "style", OdtNamespaces.style)
            writer.attribute("style", "name", OdtNamespaces.style, name)
            writer.attribute("style", "family", OdtNamespaces.style, "paragraph")
            writer.startElement("style", "paragraph-properties", OdtNamespaces.style)
            writer.attribute("fo", "text-align", OdtNamespaces.fo, align)
            writer.endElement()
            writer.endElement()
        }
    }

    static func writePlacement(_ writer: XmlWriter, _ equation: Equation, _ objectName: String) throws {
        let box = MathLayout(measure: MathLayout.estimateWidth).layout(equation.root, baseSize)
        writer.startElement("text", "p", OdtNamespaces.text)
        writer.attribute("text", "style-name", OdtNamespaces.text, alignmentStyle(equation.alignment))
        writer.startElement("draw", "frame", OdtNamespaces.draw)
        writer.attribute("draw", "name", OdtNamespaces.draw, "Equation " + objectName.dropFirst("Object ".count))
        writer.attribute("text", "anchor-type", OdtNamespaces.text, "as-char")
        writer.attribute("svg", "width", OdtNamespaces.svg, cm(max(1, box.width)))
        writer.attribute("svg", "height", OdtNamespaces.svg, cm(max(1, box.height)))
        writer.startElement("draw", "object", OdtNamespaces.draw)
        writer.attribute("xlink", "href", OdtNamespaces.xlink, "./" + objectName)
        writer.attribute("xlink", "type", OdtNamespaces.xlink, "simple")
        writer.attribute("xlink", "show", OdtNamespaces.xlink, "embed")
        writer.attribute("xlink", "actuate", OdtNamespaces.xlink, "onLoad")
        writer.endElement()
        if let altText = equation.altText, !altText.isEmpty {
            writer.element("svg", "title", OdtNamespaces.svg, try XmlText.clean(altText, .replace))
        }
        writer.endElement()
        writer.endElement()
    }

    private static func leaf(_ writer: XmlWriter, _ name: String, _ text: String, variant: String? = nil) throws {
        writer.startElement("math", name, ml)
        if let variant { writer.attribute("", "mathvariant", "", variant) }
        writer.writeString(try XmlText.clean(text, .replace))
        writer.endElement()
    }

    private static func wrapped(_ writer: XmlWriter, _ name: String, _ children: [MathNode?]) throws {
        writer.startElement("math", name, ml)
        for case let child? in children { try writeNode(writer, child) }
        writer.endElement()
    }

    private static func isDigits(_ text: String) -> Bool { text.allSatisfy { $0.isASCII ? ($0.isNumber || $0 == ".") : $0.isNumber } }

    private static func writeNode(_ writer: XmlWriter, _ node: MathNode) throws {
        switch node {
        case let text as MathText:
            if text.style == .italic {
                try leaf(writer, "mi", text.text, variant: "italic")
            } else if text.text.unicodeScalars.allSatisfy({ $0.properties.numericType == .decimal || $0 == "." }) {
                try leaf(writer, "mn", text.text)
            } else if text.text.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }) {
                try leaf(writer, "mi", text.text, variant: "normal")
            } else {
                try leaf(writer, text.text.utf16.count == 1 ? "mo" : "mtext", text.text)
            }
        case let row as MathRow:
            try wrapped(writer, "mrow", row.items)
        case let fraction as MathFraction:
            try wrapped(writer, "mfrac", [fraction.numerator, fraction.denominator])
        case let script as MathScript:
            let name = script.superscript != nil && script.subscriptNode != nil ? "msubsup" : script.superscript != nil ? "msup" : "msub"
            try wrapped(writer, name, [script.base, script.subscriptNode, script.superscript])
        case let radical as MathRadical:
            if let degree = radical.degree {
                try wrapped(writer, "mroot", [radical.radicand, degree])
            } else {
                try wrapped(writer, "msqrt", [radical.radicand])
            }
        case let nary as MathNary:
            writer.startElement("math", "mrow", ml)
            let hasLower = nary.lower != nil, hasUpper = nary.upper != nil
            let name: String?
            if !hasLower && !hasUpper { name = nil }
            else if nary.limitsAbove { name = hasLower && hasUpper ? "munderover" : hasLower ? "munder" : "mover" }
            else { name = hasLower && hasUpper ? "msubsup" : hasLower ? "msub" : "msup" }
            if let name {
                writer.startElement("math", name, ml)
                writer.startElement("math", "mo", ml)
                writer.attribute("", "stretchy", "", "false")
                writer.writeString(String(nary.op))
                writer.endElement()
                for case let limit? in [nary.lower, nary.upper] { try writeNode(writer, limit) }
                writer.endElement()
            } else {
                try leaf(writer, "mo", String(nary.op))
            }
            try writeNode(writer, nary.body)
            writer.endElement()
        case let delimiter as MathDelimiter:
            writer.startElement("math", "mfenced", ml)
            writer.attribute("", "open", "", delimiter.open.map(String.init) ?? "")
            writer.attribute("", "close", "", delimiter.close.map(String.init) ?? "")
            writer.attribute("", "separators", "", ",")
            for item in delimiter.items { try writeNode(writer, item) }
            writer.endElement()
        default:
            break
        }
    }

    /// Reads the root of a formula part; nil when it is not MathML.
    static func read(_ root: XmlElement, altText: String?, warn: @escaping (String) -> Void) throws -> Equation? {
        guard root.name.namespace == ml, root.name.localName == "math" else { return nil }
        let holder = root.firstElement(ml, "semantics") ?? root
        let reader = Reader(warn: warn)
        let content: MathNode
        do {
            content = try reader.content(holder.elements.filter { !isAnnotation($0) })
        } catch RegletError.invalidArgument {
            // Too large for the model: this formula is left out, the rest of the document stays readable.
            warn("ODT: a formula has more than \(MathNode.maxNodes) nodes or \(MathNode.maxDepth) levels and is not mapped.")
            return nil
        }
        return Equation(content, altText: altText)
    }

    private static func isAnnotation(_ e: XmlElement) -> Bool {
        e.name.namespace == ml && (e.name.localName == "annotation" || e.name.localName == "annotation-xml")
    }

    private final class Reader {
        let warn: (String) -> Void
        var count = 0

        init(warn: @escaping (String) -> Void) { self.warn = warn }

        private func empty() throws -> MathNode { try MathText(" ", style: .normal) }

        func content(_ list: [XmlElement]) throws -> MathNode {
            var items: [MathNode] = []
            var index = 0
            while index < list.count {
                count += 1
                if count > MathNode.maxNodes {
                    warn("ODT: a formula is too large and is cut off when reading.")
                    break
                }
                let e = list[index]
                if let head = try naryHead(e) {
                    var body = try empty()
                    if index + 1 < list.count {
                        index += 1
                        body = try node(list[index]) ?? empty()
                    }
                    items.append(try MathNary(head.op, body: body, lower: head.lower, upper: head.upper))
                } else if let node = try node(e) {
                    items.append(node)
                }
                index += 1
            }
            switch items.count {
            case 0: return try empty()
            case 1: return items[0]
            default: return try MathRow(items)
            }
        }

        private func naryHead(_ e: XmlElement) throws -> (op: Character, lower: MathNode?, upper: MathNode?)? {
            let kind = e.name.localName
            guard e.name.namespace == ml, ["munderover", "munder", "mover", "msubsup", "msub", "msup"].contains(kind),
                  let first = e.elements.first, first.name.namespace == ml, first.name.localName == "mo",
                  first.allText.count == 1, let op = first.allText.first, MathNary.operators.contains(op)
            else { return nil }
            let rest = Array(e.elements.dropFirst())
            func arg(_ index: Int) throws -> MathNode? { index < rest.count ? try node(rest[index]) : nil }
            switch kind {
            case "munderover", "msubsup": return (op, try arg(0), try arg(1))
            case "munder", "msub": return (op, try arg(0), nil)
            default: return (op, nil, try arg(0))
            }
        }

        private func child(_ parent: XmlElement, _ index: Int) throws -> MathNode {
            let list = parent.elements
            return index < list.count ? try node(list[index]) ?? empty() : try empty()
        }

        private func bracket(_ value: String) -> Character? {
            value.count == 1 && MathDelimiter.brackets.contains(value.first!) ? value.first : nil
        }

        private func node(_ e: XmlElement) throws -> MathNode? {
            guard e.name.namespace == ml else { return nil }
            let name = e.name.localName
            let text = e.allText
            switch name {
            case "mi":
                let variant = e.attribute("", "mathvariant")
                guard !text.isEmpty else { return nil }
                let style: MathTextStyle = variant == "normal" ? .normal : variant == "italic" ? .italic : text.utf16.count == 1 ? .italic : .normal
                return try MathText(text, style: style)
            case "mn", "mo", "mtext":
                return text.isEmpty ? nil : try MathText(text, style: .normal)
            case "mrow", "mstyle", "mpadded":
                return try group(e)
            case "mfrac":
                return try MathFraction(child(e, 0), child(e, 1))
            case "msup":
                return try MathScript(child(e, 0), superscript: child(e, 1))
            case "msub":
                return try MathScript(child(e, 0), subscript: child(e, 1))
            case "msubsup":
                return try MathScript(child(e, 0), superscript: child(e, 2), subscript: child(e, 1))
            case "msqrt":
                return try MathRadical(content(e.elements))
            case "mroot":
                return try MathRadical(child(e, 0), degree: child(e, 1))
            case "mfenced":
                let open = bracket(e.attribute("", "open") ?? "(")
                let close = bracket(e.attribute("", "close") ?? ")")
                var items = try e.elements.map { try node($0) ?? empty() }
                if items.isEmpty { items = [try empty()] }
                return try MathDelimiter(open: open, close: close, items)
            case "semantics":
                return try content(e.elements.filter { !OdtMath.isAnnotation($0) })
            case "annotation", "annotation-xml", "mspace":
                return nil
            default:
                warn("ODT: the formula element 'math:\(name)' is not mapped when reading; its text is kept.")
                return text.isEmpty ? nil : try MathText(text, style: .normal)
            }
        }

        /// An `mrow`; one that starts and ends with matching bracket operators is a delimiter.
        private func group(_ row: XmlElement) throws -> MathNode {
            let children = row.elements
            if children.count >= 2, children[0].name.namespace == ml, children[0].name.localName == "mo",
               children[children.count - 1].name.namespace == ml, children[children.count - 1].name.localName == "mo",
               let open = bracket(children[0].allText), let close = bracket(children[children.count - 1].allText),
               "([{⌊⌈⟨|‖".contains(open), ")]}⌋⌉⟩|‖".contains(close) {
                var items: [[XmlElement]] = [[]]
                for inner in children.dropFirst().dropLast() {
                    if inner.name.namespace == ml, inner.name.localName == "mo", inner.allText == "," {
                        items.append([])
                    } else {
                        items[items.count - 1].append(inner)
                    }
                }
                return try MathDelimiter(open: open, close: close, try items.map { try content($0) })
            }
            return try content(children)
        }
    }
}
