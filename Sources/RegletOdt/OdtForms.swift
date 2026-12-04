import Foundation
import RegletCore
import RegletXml

/// `FormField` as ODF form controls (ADR-0024): the controls live in one `form:form` in `office:forms`, a
/// `draw:control` in a paragraph places each one. Text, text area, check box, list box (drop-down) and radio
/// button map directly; the buttons of a radio group share the control name.
enum OdtForms {
    static let formNamespace = "urn:oasis:names:tc:opendocument:xmlns:form:1.0"
    private static let form = formNamespace
    private static let draw = OdtNamespaces.draw
    private static let svg = OdtNamespaces.svg
    private static let text = OdtNamespaces.text

    /// The form fields of the body in document order (also in tables, lists and text boxes), with their control ids.
    static func collect(_ document: PortableDocument) -> [(field: FormField, id: String)] {
        var result: [(FormField, String)] = []
        for section in document.sections { collect(section.blocks, &result) }
        return result
    }

    static func ids(_ document: PortableDocument) -> [ObjectIdentifier: String] {
        Dictionary(uniqueKeysWithValues: collect(document).map { (ObjectIdentifier($0.field), $0.id) })
    }

    private static func collect(_ blocks: [Block], _ result: inout [(FormField, String)]) {
        for block in blocks {
            switch block {
            case let field as FormField:
                result.append((field, "control\(result.count + 1)"))
            case let table as TableBlock:
                for cell in table.rows.flatMap(\.cells) { collect(cell.blocks, &result) }
            case let list as ListBlock:
                for item in list.items { collect(item.blocks, &result) }
            case let shape as DrawingShape:
                if let content = shape.content { collect(content, &result) }
            case let diagram as ShapeGroup:
                collect(OdtDiagrams.shapes(diagram).flatMap { $0.shape.content ?? [] }, &result)
            default:
                break
            }
        }
    }

    static func hasFormField(_ blocks: [Block]) -> Bool {
        blocks.contains { block in
            if block is FormField { return true }
            if let table = block as? TableBlock {
                return table.rows.contains { $0.cells.contains { hasFormField($0.blocks) } }
            }
            return false
        }
    }

    /// Writes `office:forms` with every control; nothing when there is none.
    static func writeForms(_ writer: XmlWriter, _ controls: [(field: FormField, id: String)], _ xmlBehavior: InvalidXmlCharacterBehavior) throws {
        if controls.isEmpty { return }
        writer.startElement("office", "forms", OdtNamespaces.office)
        writer.attribute("form", "automatic-focus", form, "false")
        writer.attribute("form", "apply-design-mode", form, "false")
        writer.startElement("form", "form", form)
        writer.attribute("form", "name", form, "Form")
        for (field, id) in controls { try writeControl(writer, field, id, xmlBehavior) }
        writer.endElement()
        writer.endElement()
    }

    private static func writeControl(_ writer: XmlWriter, _ field: FormField, _ id: String, _ xmlBehavior: InvalidXmlCharacterBehavior) throws {
        func clean(_ value: String) throws -> String { try XmlText.clean(value, xmlBehavior) }
        let element: String
        switch field.kind {
        case .text: element = field.multiline ? "textarea" : "text"
        case .checkBox: element = "checkbox"
        case .dropDown: element = "listbox"
        case .radioButton: element = "radio"
        }
        writer.startElement("form", element, form)
        writer.attribute("form", "name", form, try clean(field.name))
        // No form:control-implementation: LibreOffice drops every control that carries it (checked 2026-11-17).
        writer.attribute("xml", "id", "http://www.w3.org/XML/1998/namespace", id)
        writer.attribute("form", "id", form, id)
        if let toolTip = field.toolTip, !toolTip.isEmpty {
            writer.attribute("form", "title", form, try clean(toolTip))
        }
        if field.readOnly { writer.attribute("form", "readonly", form, "true") }

        switch field.kind {
        case .text:
            if let max = field.maxLength { writer.attribute("form", "max-length", form, String(max)) }
            if field.multiline {
                // LibreOffice reads form:textarea as a single-line field unless the control says MultiLine, and then
                // exports it to PDF without the multi-line flag (checked 2026-12-03).
                writer.startElement("form", "properties", form)
                writer.startElement("form", "property", form)
                writer.attribute("form", "property-name", form, "MultiLine")
                writer.attribute("office", "value-type", OdtNamespaces.office, "boolean")
                writer.attribute("office", "boolean-value", OdtNamespaces.office, "true")
                writer.endElement()
                writer.endElement()
                for line in try clean(field.value ?? "").components(separatedBy: "\n") {
                    writer.element("text", "p", text, line.hasSuffix("\r") ? String(line.dropLast()) : line)
                }
            } else if let value = field.value, !value.isEmpty {
                writer.attribute("form", "current-value", form, try clean(value))
                writer.attribute("form", "value", form, try clean(value))
            }
        case .checkBox:
            writer.attribute("form", "current-state", form, field.isChecked ? "checked" : "unchecked")
            writer.attribute("form", "value", form, "on")
        case .dropDown:
            writer.attribute("form", "dropdown", form, "true")
            for option in field.options! {
                writer.startElement("form", "option", form)
                writer.attribute("form", "value", form, try clean(option))
                writer.attribute("form", "label", form, try clean(option))
                if option == field.value { writer.attribute("form", "current-selected", form, "true") }
                writer.endElement()
            }
        case .radioButton:
            writer.attribute("form", "value", form, try clean(field.exportValue ?? ""))
            writer.attribute("form", "current-selected", form, field.isChecked ? "true" : "false")
        }
        writer.endElement()
    }

    /// The paragraph that places the control.
    static func writePlacement(_ writer: XmlWriter, _ field: FormField, _ id: String, paragraphStyle: String?) {
        writer.startElement("text", "p", text)
        if let paragraphStyle { writer.attribute("text", "style-name", text, paragraphStyle) }
        writer.startElement("draw", "control", draw)
        writer.attribute("text", "anchor-type", text, "as-char")
        writer.attribute("svg", "width", svg, OdtFormat.centimeters(field.width))
        writer.attribute("svg", "height", svg, OdtFormat.centimeters(field.height))
        writer.attribute("draw", "control", draw, id)
        writer.endElement()
        writer.endElement()
    }

    /// A control as a member of a group (a positioned area, ADR-0051), placed by its offset in the group.
    static func writeGroupMember(_ writer: XmlWriter, _ id: String, x: Length, y: Length, width: Length, height: Length) {
        writer.startElement("draw", "control", draw)
        writer.attribute("svg", "width", svg, OdtFormat.centimeters(width))
        writer.attribute("svg", "height", svg, OdtFormat.centimeters(height))
        writer.attribute("svg", "x", svg, OdtFormat.centimeters(x))
        writer.attribute("svg", "y", svg, OdtFormat.centimeters(y))
        writer.attribute("draw", "control", draw, id)
        writer.endElement()
    }

    /// The controls of `office:forms` by their id (`form:id` or `xml:id`).
    static func readControls(_ content: XmlElement) -> [String: XmlElement] {
        var controls: [String: XmlElement] = [:]
        for forms in content.descendants(OdtNamespaces.office, "forms") {
            for formElement in forms.elements(form, "form") {
                for control in formElement.elements {
                    if let id = control.attribute(form, "id") ?? control.attribute("http://www.w3.org/XML/1998/namespace", "id") {
                        controls[id] = control
                    }
                }
            }
        }
        return controls
    }

    /// Maps the control a `draw:control` refers to; nil for a control kind the model does not have
    /// (button, password, formatted field ...) or data that cannot form a field.
    static func toField(_ placement: XmlElement, _ controls: [String: XmlElement]) -> FormField? {
        guard let id = placement.attribute(draw, "control"), let control = controls[id] else { return nil }
        var name = control.attribute(form, "name") ?? ""
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { name = id }
        name = name.replacingOccurrences(of: ".", with: "_")
        let width = parse(placement.attribute(svg, "width"))
        let height = parse(placement.attribute(svg, "height"))
        let readOnly = control.attribute(form, "readonly") == "true"
        let toolTip = control.attribute(form, "title")
        var maxLength: Int?
        if let value = control.attribute(form, "max-length"), let max = Int(value), max > 0, value.allSatisfy(\.isNumber) { maxLength = max }
        do {
            switch control.name.localName {
            case "text":
                let value = control.attribute(form, "current-value") ?? control.attribute(form, "value")
                return try FormField(
                    .text, name: name, width: width, height: height, value: (value ?? "").isEmpty ? nil : value,
                    // LibreOffice saves a multi-line text as form:text with the MultiLine property (or line breaks in the value).
                    multiline: value?.contains("\n") == true || control.elements(form, "properties").flatMap { $0.elements(form, "property") }
                        .contains { $0.attribute(form, "property-name") == "MultiLine" && $0.attribute(OdtNamespaces.office, "boolean-value") == "true" },
                    maxLength: maxLength, readOnly: readOnly, toolTip: toolTip)
            case "textarea":
                let value = control.elements(text, "p").map(\.allText).joined(separator: "\n")
                return try FormField(
                    .text, name: name, width: width, height: height, value: value.isEmpty ? nil : value,
                    multiline: true, maxLength: maxLength, readOnly: readOnly, toolTip: toolTip)
            case "checkbox":
                return try FormField(
                    .checkBox, name: name, width: width, height: height,
                    isChecked: control.attribute(form, "current-state") == "checked", readOnly: readOnly, toolTip: toolTip)
            case "radio":
                return try FormField(
                    .radioButton, name: name, width: width, height: height,
                    isChecked: control.attribute(form, "current-selected") == "true",
                    exportValue: control.attribute(form, "value") ?? "on", readOnly: readOnly, toolTip: toolTip)
            case "listbox", "combobox":
                let optionElements = control.elements(form, "option")
                let options = optionElements
                    .map { $0.attribute(form, "label") ?? $0.attribute(form, "value") ?? $0.allText }
                    .filter { !$0.isEmpty }
                let selected = optionElements.first { $0.attribute(form, "current-selected") == "true" }
                let value = selected == nil
                    ? control.attribute(form, "current-value")
                    : (selected!.attribute(form, "label") ?? selected!.attribute(form, "value"))
                if options.isEmpty { return nil }
                return try FormField(
                    .dropDown, name: name, width: width, height: height, options: options,
                    value: value.flatMap { options.contains($0) ? $0 : nil }, readOnly: readOnly, toolTip: toolTip)
            default:
                return nil
            }
        } catch {
            return nil
        }
    }

    // Lengths of draw:control: centimeters, millimeters, inches or points; anything else keeps the default size.
    private static func parse(_ text: String?) -> Length? {
        guard let text, !text.isEmpty else { return nil }
        for (suffix, factor) in [("cm", 72 / 2.54), ("mm", 72 / 25.4), ("in", 72.0), ("pt", 1.0)] where text.hasSuffix(suffix) {
            if let value = Double(text.dropLast(suffix.count)), value > 0 { return try? Length(points: value * factor) }
        }
        return nil
    }
}
