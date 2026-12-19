import Foundation
import RegletCore

/// Writes the form fields of a document as AcroForm widgets (ADR-0024): one widget annotation with an
/// appearance stream per field, a parent field for each group of radio buttons.
final class PdfFormWriter {
    private static let padding = 2.0

    private final class RadioGroup {
        let object: Int
        var kids: [Int] = []
        var values: [String] = []
        var selected: String?
        init(_ object: Int) { self.object = object }
    }

    private let file: PdfFileWriter
    private let fonts: PdfFontCatalog
    private let resourcesObject: Int
    private let handler: UnsupportedFeatureHandler
    private var names = Set<String>()
    private var groups: [String: RadioGroup] = [:]
    private var groupOrder: [String] = []

    /// The top-level fields for `/Fields` of the AcroForm (radio groups are added by `complete()`).
    private(set) var fields: [Int] = []
    /// Whether the file is PDF/A: the default appearance then names an embedded font.
    let pdfA: Bool

    init(_ file: PdfFileWriter, _ fonts: PdfFontCatalog, _ resourcesObject: Int, _ handler: UnsupportedFeatureHandler, pdfA: Bool) {
        self.file = file
        self.fonts = fonts
        self.resourcesObject = resourcesObject
        self.handler = handler
        self.pdfA = pdfA
    }

    /// The font the default appearance (`DA`) and the default resources (`DR`) of the AcroForm name: the
    /// embedded font of the document in PDF/A, otherwise Helvetica (`Helv`), which a viewer that edits a
    /// value always has.
    var defaultFontResource: String { pdfA ? fonts.getFont(nil, false, false).resourceName : "Helv" }

    /// Whether any widget was written.
    var hasFields: Bool { !fields.isEmpty || !groups.isEmpty }

    private func number(_ value: Double, _ digits: Int) -> String {
        var text = String(format: "%.\(digits)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text == "-0" ? "0" : text
    }

    /// Writes the widget of a field placed at the rectangle (bottom left corner x/y) and returns its
    /// annotation object, or nil when the field is skipped (and reported).
    /// A field of a header or footer: its parent field object and its widgets, one per page.
    private final class BandField {
        let field: FormField
        let object: Int
        var kids: [Int] = []

        init(_ field: FormField, _ object: Int) {
            self.field = field
            self.object = object
        }
    }

    private var bandFields: [ObjectIdentifier: BandField] = [:]
    private var bandOrder: [BandField] = []
    private var bandSeen = Set<ObjectIdentifier>()
    private var bandNames: [String: BandField] = [:]

    func writeWidget(
        _ field: FormField, _ x: Double, _ y: Double, _ width: Double, _ height: Double, _ pageObject: Int,
        structParent: Int? = nil, inBand: Bool = false
    ) throws -> Int? {
        // A field of a header or footer is drawn on every page: the same field again is one more widget of it.
        let again = inBand && !bandSeen.insert(ObjectIdentifier(field)).inserted
        var band: BandField?
        if field.kind == .radioButton {
            guard let exportValue = field.exportValue, !exportValue.isEmpty else {
                try handler.report("PDF: the radio button '\(field.name)' has no export value and is skipped.")
                return nil
            }
            if names.contains(field.name) && groups[field.name] == nil { return try duplicate(field) }
        } else if inBand {
            if let existing = bandFields[ObjectIdentifier(field)] {
                band = existing
            } else if let named = bandNames[field.name], named.field.kind == field.kind {
                // A field of the same name and kind in another header (a first page's own) is the same field: one more widget.
                bandFields[ObjectIdentifier(field)] = named
                band = named
            } else {
                if !names.insert(field.name).inserted { return try duplicate(field) }
                let created = BandField(field, file.reserveObject())
                bandFields[ObjectIdentifier(field)] = created
                bandNames[field.name] = created
                bandOrder.append(created)
                fields.append(created.object)
                band = created
            }
        } else if !names.insert(field.name).inserted {
            return try duplicate(field)
        }

        let widget = file.reserveObject()
        var group: RadioGroup?
        if field.kind == .radioButton {
            let exportValue = field.exportValue!
            if let existing = groups[field.name] {
                group = existing
            } else {
                names.insert(field.name)
                let created = RadioGroup(file.reserveObject())
                groups[field.name] = created
                groupOrder.append(field.name)
                group = created
            }
            if group!.values.contains(exportValue) && !again {
                try handler.report("PDF: the radio button value '\(exportValue)' of '\(field.name)' is used twice; the second button is skipped.")
                return nil
            }
            if !again { group!.values.append(exportValue) }
            group!.kids.append(widget)
            if field.isChecked && group!.selected == nil { group!.selected = exportValue }
        } else if let band {
            band.kids.append(widget)
        } else {
            fields.append(widget)
        }

        let onName = field.kind == .radioButton ? field.exportValue! : "Yes"
        let appearances = writeAppearances(field, width, height)
        let fontSize = field.fontSize?.points ?? 10
        let selected = field.kind == .radioButton ? field.isChecked && group!.selected == field.exportValue : field.isChecked
        file.writeObject(widget) { tokens in
            tokens.writeDictionary { dictionary in
                dictionary.writeName("Type"); dictionary.writeName("Annot")
                dictionary.writeName("Subtype"); dictionary.writeName("Widget")
                dictionary.writeName("Rect")
                dictionary.writeArray { rect in
                    rect.writeNumber(x); rect.writeNumber(y)
                    rect.writeNumber(x + width); rect.writeNumber(y + height)
                }
                dictionary.writeName("P"); dictionary.writeReference(pageObject)
                if let structParent {
                    // Its Form element in the structure tree (PDF/UA).
                    dictionary.writeName("StructParent"); dictionary.writeInteger(Int64(structParent))
                }

                // Print flag: the widget belongs to the printed output (required for PDF/A).
                dictionary.writeName("F"); dictionary.writeInteger(4)
                if let parent = group?.object ?? band?.object {
                    dictionary.writeName("Parent"); dictionary.writeReference(parent)
                } else {
                    self.writeFieldEntries(dictionary, field, fontSize, onName)
                }

                if field.kind == .checkBox || field.kind == .radioButton {
                    dictionary.writeName("AS")
                    dictionary.writeName(selected ? onName : "Off")
                }

                dictionary.writeName("MK")
                dictionary.writeDictionary { mk in
                    mk.writeName("BC")
                    mk.writeArray { color in color.writeInteger(0); color.writeInteger(0); color.writeInteger(0) }
                    mk.writeName("BG")
                    mk.writeArray { color in color.writeInteger(1); color.writeInteger(1); color.writeInteger(1) }
                }
                dictionary.writeName("AP")
                dictionary.writeDictionary { ap in
                    ap.writeName("N")
                    if let single = appearances.single {
                        ap.writeReference(single)
                    } else {
                        ap.writeDictionary { states in
                            states.writeName(onName); states.writeReference(appearances.on)
                            states.writeName("Off"); states.writeReference(appearances.off)
                        }
                    }
                }
            }
        }
        return widget
    }

    /// Writes the parent fields of the radio groups and of the fields of headers and footers; call once after the last page.
    func complete() {
        for band in bandOrder {
            let field = band.field
            file.writeObject(band.object) { tokens in
                tokens.writeDictionary { dictionary in
                    self.writeFieldEntries(dictionary, field, field.fontSize?.points ?? 10, "Yes")
                    dictionary.writeName("Kids")
                    dictionary.writeArray { kids in
                        for kid in band.kids { kids.writeReference(kid) }
                    }
                }
            }
        }
        bandFields.removeAll()
        bandOrder.removeAll()
        for name in groupOrder {
            let group = groups[name]!
            file.writeObject(group.object) { tokens in
                tokens.writeDictionary { dictionary in
                    dictionary.writeName("FT"); dictionary.writeName("Btn")
                    dictionary.writeName("Ff")

                    // Radio (bit 16) and NoToggleToOff (bit 15).
                    dictionary.writeInteger(32768 + 16384)
                    dictionary.writeName("T"); dictionary.writeLiteralString(name)
                    dictionary.writeName("V"); dictionary.writeName(group.selected ?? "Off")
                    dictionary.writeName("Kids")
                    dictionary.writeArray { kids in
                        for kid in group.kids { kids.writeReference(kid) }
                    }
                }
            }
            fields.append(group.object)
        }
        groups.removeAll()
        groupOrder.removeAll()
    }

    private func duplicate(_ field: FormField) throws -> Int? {
        try handler.report("PDF: the field name '\(field.name)' is used twice; the second field is skipped.")
        return nil
    }

    private func writeFieldEntries(_ dictionary: PdfTokenWriter, _ field: FormField, _ fontSize: Double, _ onName: String) {
        dictionary.writeName("FT")
        switch field.kind {
        case .text: dictionary.writeName("Tx")
        case .dropDown: dictionary.writeName("Ch")
        default: dictionary.writeName("Btn")
        }
        dictionary.writeName("T"); dictionary.writeLiteralString(field.name)
        if let toolTip = field.toolTip, !toolTip.isEmpty {
            dictionary.writeName("TU"); dictionary.writeLiteralString(toolTip)
        }

        // Read-only (bit 1), required (bit 2); multiline (bit 13), combo (bit 18).
        let flags = (field.readOnly ? 1 : 0) | (field.required ? 2 : 0)
            | (field.kind == .text && field.multiline ? 1 << 12 : 0)
            | (field.kind == .dropDown ? 1 << 17 : 0)
        if flags != 0 {
            dictionary.writeName("Ff"); dictionary.writeInteger(Int64(flags))
        }

        switch field.kind {
        case .text:
            if let value = field.value, !value.isEmpty {
                dictionary.writeName("V"); dictionary.writeLiteralString(value)
            }
            if let max = field.maxLength {
                dictionary.writeName("MaxLen"); dictionary.writeInteger(Int64(max))
            }
        case .dropDown:
            dictionary.writeName("Opt")
            dictionary.writeArray { options in
                for option in field.options! { options.writeLiteralString(option) }
            }
            if let value = field.value {
                dictionary.writeName("V"); dictionary.writeLiteralString(value)
            }
        default:
            dictionary.writeName("V"); dictionary.writeName(field.isChecked ? onName : "Off")
        }

        if field.kind == .text || field.kind == .dropDown {
            dictionary.writeName("DA")
            dictionary.writeLiteralString("0 g /\(defaultFontResource) \(number(fontSize, 2)) Tf")
        }
    }

    private func writeAppearances(_ field: FormField, _ width: Double, _ height: Double) -> (single: Int?, on: Int, off: Int) {
        switch field.kind {
        case .checkBox, .radioButton:
            return (nil, writeForm(button(field, width, height, on: true), width, height), writeForm(button(field, width, height, on: false), width, height))
        default:
            return (writeForm(textAppearance(field, width, height), width, height), 0, 0)
        }
    }

    private func button(_ field: FormField, _ width: Double, _ height: Double, on: Bool) -> [UInt8] {
        let content = PdfContentWriter()
        content.fillRectangle(0, 0, width, height, .white)
        let black = Color.black
        if field.kind == .radioButton {
            let (cx, cy, r) = (width / 2, height / 2, min(width, height) / 2 - 0.5)
            Self.circle(content, cx, cy, r)
            content.saveState().setStrokeColor(black).setLineWidth(1).stroke().restoreState()
            if on {
                content.saveState().setFillColor(black)
                Self.circle(content, cx, cy, r * 0.5)
                content.fill().restoreState()
            }
        } else {
            content.strokeRectangle(0.5, 0.5, max(0, width - 1), max(0, height - 1), black, 1)
            if on {
                content.saveState().setStrokeColor(black).setLineWidth(max(1, min(width, height) / 8))
                content.moveTo(width * 0.22, height * 0.5).lineTo(width * 0.42, height * 0.25).lineTo(width * 0.78, height * 0.75).stroke().restoreState()
            }
        }
        return content.data
    }

    static func circle(_ content: PdfContentWriter, _ cx: Double, _ cy: Double, _ r: Double) {
        let k = r * 0.5522847498
        content.moveTo(cx + r, cy)
        content.curveTo(cx + r, cy + k, cx + k, cy + r, cx, cy + r)
        content.curveTo(cx - k, cy + r, cx - r, cy + k, cx - r, cy)
        content.curveTo(cx - r, cy - k, cx - k, cy - r, cx, cy - r)
        content.curveTo(cx + k, cy - r, cx + r, cy - k, cx + r, cy)
        content.closePath()
    }

    private func textAppearance(_ field: FormField, _ width: Double, _ height: Double) -> [UInt8] {
        let content = PdfContentWriter()
        content.fillRectangle(0, 0, width, height, .white)
        content.strokeRectangle(0.5, 0.5, max(0, width - 1), max(0, height - 1), .black, 1)
        let fontSize = field.fontSize?.points ?? 10
        let font = fonts.getFont(nil, false, false)
        var text = field.value ?? ""
        if !text.isEmpty && !font.canEncode(text) {
            try? handler.report("PDF: the value of the field '\(field.name)' has characters the font cannot show; the field is drawn empty.")
            text = ""
        }
        // An empty field shows its placeholder in grey, as Word prints it; the value stays empty.
        var color = Color.black
        if text.isEmpty, let placeholder = field.placeholder, !placeholder.isEmpty, font.canEncode(placeholder) {
            (text, color) = (placeholder, Color(r: 128, g: 128, b: 128))
        }

        content.saveState().rectangle(1, 1, max(0, width - 2), max(0, height - 2)).clip().endPath()
        let line = font.metrics.lineHeightEm * fontSize

        // One line sits in the middle of the box, several lines start at the top.
        let top = field.kind == .text && field.multiline
            ? height - Self.padding - font.metrics.ascentEm * fontSize
            : (height - fontSize) / 2 + fontSize * 0.2
        var y = top
        for var part in text.components(separatedBy: "\n") {
            if part.hasSuffix("\r") { part.removeLast() }
            PdfPageRenderer.writeLineTo(content, font, part, fontSize, color, Self.padding + 1, y)
            y -= line
        }

        content.restoreState()
        if field.kind == .dropDown {
            // The arrow of a combo box.
            let side = min(height - 6, 8)
            let ax = width - side - 4
            let ay = (height - side / 2) / 2
            content.saveState().setFillColor(.black).moveTo(ax, ay + side / 2).lineTo(ax + side, ay + side / 2).lineTo(ax + side / 2, ay).closePath().fill().restoreState()
        }
        return content.data
    }

    private func writeForm(_ content: [UInt8], _ width: Double, _ height: Double) -> Int {
        let form = file.reserveObject()
        file.writeStreamObject(
            form, content,
            "/Type /XObject /Subtype /Form /BBox [0 0 \(number(width, 3)) \(number(height, 3))] /Resources \(resourcesObject) 0 R")
        return form
    }
}
