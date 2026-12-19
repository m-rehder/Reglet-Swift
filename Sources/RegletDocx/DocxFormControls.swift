import Foundation
import RegletCore
import RegletXml

/// `FormField` as a content control (`w:sdt`, ADR-0024): text, drop-down list and check box. Word has no
/// radio button control, so a radio button is written as a check box whose tag says
/// `pd-radio:name=value`; reading restores it.
enum DocxFormControls {
    static let word2010Namespace = DocxConstants.word2010Namespace

    private static let radioTag = "pd-radio:"
    private static let wml = DocxConstants.wordprocessingML

    /// Writes the control as a paragraph that holds it; reports what Word cannot keep.
    static func write(_ writer: XmlWriter, _ field: FormField, _ context: DocxWriteContext) throws {
        func clean(_ text: String) throws -> String { try XmlText.clean(text, context.xmlBehavior) }
        if field.required || field.maxLength != nil {
            try context.handler.report("DOCX: 'Required' and 'MaxLength' of the form field '\(field.name)' are not written (a content control has neither).")
        }

        let radio = field.kind == .radioButton
        if radio {
            try context.handler.report("DOCX: the radio button '\(field.name)' is written as a check box; Word has no radio button control, the group is restored when reading.")
        }

        let checkBox = radio || field.kind == .checkBox
        var text = checkBox ? (field.isChecked ? "☒" : "☐") : field.value ?? ""
        let placeholder = !checkBox && text.isEmpty
        if placeholder { text = field.placeholder ?? field.toolTip ?? field.name }

        func empty(_ name: String, _ attributes: [(String, String)] = []) {
            writer.startElement("w", name, wml)
            for (key, value) in attributes { writer.attribute("w", key, wml, value) }
            writer.endElement()
        }

        writer.startElement("w", "p", wml)
        writer.startElement("w", "sdt", wml)
        writer.startElement("w", "sdtPr", wml)
        if let toolTip = field.toolTip, !toolTip.isEmpty {
            empty("alias", [("val", try clean(toolTip))])
        }
        empty("tag", [("val", try clean(radio ? "\(radioTag)\(field.name)=\(field.exportValue ?? "")" : field.name))])
        empty("id", [("val", String(try context.takeSdtId()))])
        if field.readOnly { empty("lock", [("val", "sdtContentLocked")]) }
        if placeholder { empty("showingPlcHdr") }

        switch field.kind {
        case .text:
            empty("text", field.multiline ? [("multiLine", "1")] : [])
        case .dropDown:
            writer.startElement("w", "dropDownList", wml)
            for option in field.options! {
                empty("listItem", [("displayText", try clean(option)), ("value", try clean(option))])
            }
            writer.endElement()
        default:
            writer.startElement("w14", "checkbox", word2010Namespace)
            writeState(writer, "checked", field.isChecked ? "1" : "0", nil)
            writeState(writer, "checkedState", "2612", "MS Gothic")
            writeState(writer, "uncheckedState", "2610", "MS Gothic")
            writer.endElement()
        }

        writer.endElement()  // sdtPr
        writer.startElement("w", "sdtContent", wml)
        writer.startElement("w", "r", wml)
        if checkBox || placeholder || field.fontSize != nil {
            writer.startElement("w", "rPr", wml)
            if checkBox {
                writer.startElement("w", "rFonts", wml)
                for attribute in ["ascii", "eastAsia", "hAnsi"] { writer.attribute("w", attribute, wml, "MS Gothic") }
                writer.endElement()
            }
            if placeholder { empty("color", [("val", "808080")]) }
            if let size = field.fontSize {
                empty("sz", [("val", String(DocxXml.halfPoints(size)))])
            }
            writer.endElement()
        }

        // Several lines of a multi-line text are separate lines of the run.
        let lines = try clean(text).components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            if index > 0 { empty("br") }
            writer.startElement("w", "t", wml)
            writer.attribute("xml", "space", "", "preserve")
            writer.writeString(line.hasSuffix("\r") ? String(line.dropLast()) : line)
            writer.endElement()
        }

        writer.endElement()  // r
        writer.endElement()  // sdtContent
        writer.endElement()  // sdt
        writer.endElement()  // p
    }

    private static func writeState(_ writer: XmlWriter, _ name: String, _ value: String, _ font: String?) {
        writer.startElement("w14", name, word2010Namespace)
        writer.attribute("w14", "val", word2010Namespace, value)
        if let font { writer.attribute("w14", "font", word2010Namespace, font) }
        writer.endElement()
    }

    /// Reads a content control that is a text, drop-down or check box control as a form field; nil for
    /// any other control (its content is then read as text) or when its data cannot form a field.
    static func tryRead(_ sdt: XmlElement) -> FormField? {
        guard let properties = sdt.firstElement(wml, "sdtPr") else { return nil }
        // A temporary control showing its placeholder is a placeholder in the text (LibreOffice writes its placeholder
        // fields so): it is read as its text, as the ODT reader reads text:placeholder, not as an empty form field.
        if properties.firstElement(wml, "temporary") != nil && properties.firstElement(wml, "showingPlcHdr") != nil { return nil }
        let content = sdt.firstElement(wml, "sdtContent")
        let tag = properties.firstElement(wml, "tag")?.attribute(wml, "val")
        let id = properties.firstElement(wml, "id")?.attribute(wml, "val")
        let alias = properties.firstElement(wml, "alias")?.attribute(wml, "val")
        let showingPlaceholder = properties.firstElement(wml, "showingPlcHdr") != nil
        let shown = showingPlaceholder ? nil : textOf(content)
        let name = fieldName(tag, alias, id)
        // The placeholder Word shows; Reglet's own stand-in (the tooltip or the name) is not one.
        let placeholderText = showingPlaceholder ? textOf(content) : nil
        let placeholder = placeholderText.flatMap {
            $0.allSatisfy(\.isWhitespace) || $0 == alias || $0 == name ? nil : $0
        }
        let lock = properties.firstElement(wml, "lock")?.attribute(wml, "val")
        let readOnly = lock == "sdtContentLocked" || lock == "contentLocked"
        let size = content?.descendants(wml, "sz").map { parseHalfPoints($0.attribute(wml, "val")) }.first { $0 > 0 }
        let fontSize = size.flatMap { try? Length(points: $0) }
        let w14 = word2010Namespace
        do {
            if let checkbox = properties.firstElement(w14, "checkbox") {
                let value = checkbox.firstElement(w14, "checked")?.attribute(w14, "val")
                let isChecked = value == "1" || value == "true" || value == "on"
                if let tag, tag.hasPrefix(radioTag) {
                    let rest = String(tag.dropFirst(radioTag.count))
                    if let cut = rest.lastIndex(of: "="), cut != rest.startIndex {
                        return try FormField(
                            .radioButton, name: safe(String(rest[..<cut])) ?? name,
                            isChecked: isChecked, exportValue: String(rest[rest.index(after: cut)...]),
                            readOnly: readOnly, toolTip: alias)
                    }
                }
                return try FormField(.checkBox, name: name, isChecked: isChecked, readOnly: readOnly, toolTip: alias)
            }

            if let text = properties.firstElement(wml, "text") {
                let multiline = text.attribute(wml, "multiLine")
                return try FormField(
                    .text, name: name, value: (shown ?? "").isEmpty ? nil : shown,
                    multiline: multiline == "1" || multiline == "true" || multiline == "on",
                    readOnly: readOnly, fontSize: fontSize, toolTip: alias, placeholder: placeholder)
            }

            if let list = properties.firstElement(wml, "dropDownList") ?? properties.firstElement(wml, "comboBox") {
                let options = list.elements(wml, "listItem")
                    .compactMap { $0.attribute(wml, "displayText") ?? $0.attribute(wml, "value") }
                    .filter { !$0.isEmpty }
                if options.isEmpty { return nil }
                return try FormField(
                    .dropDown, name: name, options: options,
                    value: shown.flatMap { options.contains($0) ? $0 : nil },
                    readOnly: readOnly, fontSize: fontSize, toolTip: alias, placeholder: placeholder)
            }
        } catch {
            return nil
        }
        return nil
    }

    private static func safe(_ name: String?) -> String? {
        guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return name.replacingOccurrences(of: ".", with: "_")
    }

    // A control without a tag still needs a name: the alias, then the id of the control.
    private static func fieldName(_ tag: String?, _ alias: String?, _ id: String?) -> String {
        safe(tag) ?? safe(alias) ?? "field" + (id ?? "0")
    }

    private static func parseHalfPoints(_ value: String?) -> Double {
        guard let value, let half = Double(value) else { return 0 }
        return half / 2
    }

    private static func textOf(_ content: XmlElement?) -> String? {
        guard let content else { return nil }
        var result = ""
        func walk(_ element: XmlElement) {
            for (index, child) in element.children.enumerated() {
                guard case let .element(node) = child else { continue }
                if node.name.namespace == wml && node.name.localName == "t" {
                    result += node.allText
                } else if node.name.namespace == wml && node.name.localName == "br" {
                    result += "\n"
                } else if node.name.namespace == wml && node.name.localName == "p" {
                    if index > 0 { result += "\n" }
                    walk(node)
                } else {
                    walk(node)
                }
            }
        }
        walk(content)
        return result
    }
}
