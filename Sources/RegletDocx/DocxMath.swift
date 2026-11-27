import Foundation
import RegletCore
import RegletXml

/// An `Equation` as Office Math (OMML, ADR-0031): `m:oMathPara` with one `m:oMath`. Mirrors the .NET `DocxMath`.
enum DocxMath {
    static let mathNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/math"
    private static let m = mathNamespace

    static func write(_ writer: XmlWriter, _ equation: Equation, leadingEmptyRun: Bool = false) throws {
        writer.startElement("w", "p", DocxConstants.wordprocessingML)
        if leadingEmptyRun {
            writer.startElement("w", "r", DocxConstants.wordprocessingML)
            writer.startElement("w", "t", DocxConstants.wordprocessingML)
            writer.endElement()
            writer.endElement()
        }
        writer.startElement("m", "oMathPara", m)
        writer.startElement("m", "oMathParaPr", m)
        writer.startElement("m", "jc", m)
        let alignment: String
        switch equation.alignment {
        case .left?: alignment = "left"
        case .right?: alignment = "right"
        default: alignment = "center"
        }
        writer.attribute("m", "val", m, alignment)
        writer.endElement()
        writer.endElement()
        writer.startElement("m", "oMath", m)
        try writeNode(writer, equation.root)
        writer.endElement()
        writer.endElement()
        writer.endElement()
    }

    private static func start(_ writer: XmlWriter, _ name: String) { writer.startElement("m", name, m) }

    private static func val(_ writer: XmlWriter, _ name: String, _ value: String) {
        start(writer, name)
        writer.attribute("m", "val", m, value)
        writer.endElement()
    }

    private static func argument(_ writer: XmlWriter, _ name: String, _ node: MathNode?) throws {
        start(writer, name)
        if let node { try writeNode(writer, node) }
        writer.endElement()
    }

    private static func writeNode(_ writer: XmlWriter, _ node: MathNode) throws {
        switch node {
        case let text as MathText:
            start(writer, "r")
            start(writer, "rPr")
            val(writer, "sty", text.style == .italic ? "i" : "p")
            writer.endElement()
            start(writer, "t")
            writer.attribute("xml", "space", "", "preserve")
            writer.writeString(try XmlText.clean(text.text, .replace))
            writer.endElement()
            writer.endElement()
        case let row as MathRow:
            for item in row.items { try writeNode(writer, item) }
        case let fraction as MathFraction:
            start(writer, "f")
            try argument(writer, "num", fraction.numerator)
            try argument(writer, "den", fraction.denominator)
            writer.endElement()
        case let script as MathScript:
            let name = script.superscript != nil && script.subscriptNode != nil ? "sSubSup" : script.superscript != nil ? "sSup" : "sSub"
            start(writer, name)
            try argument(writer, "e", script.base)
            if let sub = script.subscriptNode { try argument(writer, "sub", sub) }
            if let sup = script.superscript { try argument(writer, "sup", sup) }
            writer.endElement()
        case let radical as MathRadical:
            start(writer, "rad")
            start(writer, "radPr")
            if radical.degree == nil { val(writer, "degHide", "1") }
            writer.endElement()
            try argument(writer, "deg", radical.degree)
            try argument(writer, "e", radical.radicand)
            writer.endElement()
        case let nary as MathNary:
            start(writer, "nary")
            start(writer, "naryPr")
            val(writer, "chr", String(nary.op))
            val(writer, "limLoc", nary.limitsAbove ? "undOvr" : "subSup")
            if nary.lower == nil { val(writer, "subHide", "1") }
            if nary.upper == nil { val(writer, "supHide", "1") }
            writer.endElement()
            try argument(writer, "sub", nary.lower)
            try argument(writer, "sup", nary.upper)
            try argument(writer, "e", nary.body)
            writer.endElement()
        case let delimiter as MathDelimiter:
            start(writer, "d")
            start(writer, "dPr")
            val(writer, "begChr", delimiter.open.map(String.init) ?? "")
            val(writer, "sepChr", ",")
            val(writer, "endChr", delimiter.close.map(String.init) ?? "")
            writer.endElement()
            for item in delimiter.items { try argument(writer, "e", item) }
            writer.endElement()
        default:
            break
        }
    }

    /// Reads an `m:oMathPara` or `m:oMath`; nil when it holds nothing readable.
    static func read(_ element: XmlElement, warn: @escaping (String) -> Void) throws -> Equation? {
        let math = element.name.localName == "oMath" ? element : element.firstElement(m, "oMath")
        guard let math else { return nil }
        let alignment = element.firstElement(m, "oMathParaPr")?.firstElement(m, "jc")?.attribute(m, "val")
        let reader = Reader(warn: warn)
        let root: MathNode
        do {
            root = try reader.content(math)
        } catch RegletError.invalidArgument {
            // Too large for the model: this formula is left out, the rest of the document stays readable.
            warn("DOCX: a formula has more than \(MathNode.maxNodes) nodes or \(MathNode.maxDepth) levels and is not mapped.")
            return nil
        }
        return Equation(root, alignment: alignment == "left" ? .left : alignment == "right" ? .right : nil)
    }

    private final class Reader {
        let warn: (String) -> Void
        var count = 0

        init(warn: @escaping (String) -> Void) { self.warn = warn }

        func content(_ parent: XmlElement) throws -> MathNode {
            var items: [MathNode] = []
            for child in parent.elements {
                count += 1
                if count > MathNode.maxNodes {
                    warn("DOCX: an equation is too large and is cut off when reading.")
                    break
                }
                if let node = try node(child) { items.append(node) }
            }
            switch items.count {
            case 0: return try MathText(" ", style: .normal)
            case 1: return items[0]
            default: return try MathRow(items)
            }
        }

        private func arg(_ parent: XmlElement, _ name: String) throws -> MathNode {
            try content(parent.firstElement(m, name) ?? XmlElement(name: XmlName(namespace: m, localName: name)))
        }

        private func flag(_ properties: XmlElement?, _ name: String) -> Bool {
            guard let element = properties?.firstElement(m, name) else { return false }
            let value = element.attribute(m, "val")
            return value == nil || value == "1" || value == "true" || value == "on"
        }

        private func bracket(_ properties: XmlElement?, _ name: String, _ fallback: Character) -> Character? {
            guard let element = properties?.firstElement(m, name) else { return fallback }
            let value = element.attribute(m, "val") ?? ""
            if value.count == 1, let first = value.first, MathDelimiter.brackets.contains(first) { return first }
            return nil
        }

        private func node(_ e: XmlElement) throws -> MathNode? {
            guard e.name.namespace == m else { return nil }
            switch e.name.localName {
            case "r":
                let text = e.elements(m, "t").map(\.text).joined()
                guard !text.isEmpty else { return nil }
                let rPr = e.firstElement(m, "rPr")
                let sty = rPr?.firstElement(m, "sty")?.attribute(m, "val")
                let normal = rPr?.firstElement(m, "nor") != nil
                let style: MathTextStyle? = normal || sty == "p" || sty == "b" ? .normal : (sty == "i" || sty == "bi") ? .italic : nil
                return try MathText(text, style: style)
            case "f":
                return try MathFraction(arg(e, "num"), arg(e, "den"))
            case "sSup":
                return try MathScript(arg(e, "e"), superscript: arg(e, "sup"))
            case "sSub":
                return try MathScript(arg(e, "e"), subscript: arg(e, "sub"))
            case "sSubSup":
                return try MathScript(arg(e, "e"), superscript: arg(e, "sup"), subscript: arg(e, "sub"))
            case "rad":
                return try MathRadical(arg(e, "e"), degree: flag(e.firstElement(m, "radPr"), "degHide") ? nil : arg(e, "deg"))
            case "nary":
                let pr = e.firstElement(m, "naryPr")
                let chr = pr?.firstElement(m, "chr")?.attribute(m, "val") ?? "∫"
                var op: Character = "∫"
                if chr.count == 1, let first = chr.first, MathNary.operators.contains(first) { op = first }
                if String(op) != chr { warn("DOCX: the n-ary operator '\(chr)' is read as an integral sign.") }
                return try MathNary(
                    op, body: arg(e, "e"),
                    lower: flag(pr, "subHide") ? nil : arg(e, "sub"),
                    upper: flag(pr, "supHide") ? nil : arg(e, "sup"))
            case "d":
                let pr = e.firstElement(m, "dPr")
                let open = bracket(pr, "begChr", "(")
                let close = bracket(pr, "endChr", ")")
                if (pr?.firstElement(m, "sepChr")?.attribute(m, "val") ?? "|") != "," {
                    warn("DOCX: a separator other than a comma in brackets is read as a comma.")
                }
                var items = try e.elements(m, "e").map { try content($0) }
                if items.isEmpty { items = [try MathText(" ", style: .normal)] }
                return try MathDelimiter(open: open, close: close, items)
            case "func":
                let function = try content(e.firstElement(m, "fName") ?? XmlElement(name: XmlName(namespace: m, localName: "fName")))
                return try MathRow([function, arg(e, "e")])
            case "oMathParaPr", "ctrlPr", "rPr", "fPr", "radPr", "naryPr", "dPr":
                return nil
            default:
                warn("DOCX: the equation element 'm:\(e.name.localName)' is not mapped when reading; its text is kept.")
                let text = e.descendants(m, "t").map(\.text).joined()
                return text.isEmpty ? nil : try MathText(text, style: .normal)
            }
        }
    }
}
