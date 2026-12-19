import Foundation
import RegletCore
import RegletFonts

/// The kind of a field of an existing PDF form (ADR-0052).
public enum PdfFormFieldKind: Sendable, Equatable {
    /// A text field (`/FT /Tx`).
    case text
    /// A check box (`/FT /Btn`).
    case checkBox
    /// A group of radio buttons that share one value.
    case radioButton
    /// A drop-down list, editable or not.
    case comboBox
    /// A list box.
    case listBox
    /// A push button; it has no value.
    case pushButton
    /// A signature field; it is not filled here.
    case signature
}

/// An entry of a choice field or a state of a check box or radio group: what it shows and what it stores.
public struct PdfFormOption: Sendable, Equatable {
    /// The text the field shows.
    public let text: String
    /// The value the field stores (the same as the text when the form gives no other).
    public let exportValue: String

    public init(text: String, exportValue: String) {
        self.text = text
        self.exportValue = exportValue
    }
}

/// A field of an existing PDF form (ADR-0052).
public struct PdfFormField: Sendable, Equatable {
    /// The fully qualified name: the partial names from the top joined by periods.
    public let name: String
    /// The kind.
    public let kind: PdfFormFieldKind
    /// The value: the text of a text or choice field, the name of the state of a check box (`Off` when off) or of the
    /// chosen radio button; nil when the field has none. Several selections of a list box are joined by commas.
    public let value: String?
    /// The entries of a choice field, the on states of a check box or the buttons of a radio group.
    public let options: [PdfFormOption]
    /// Whether the user may not change the field.
    public let readOnly: Bool
    /// Whether the form requires a value.
    public let required: Bool
    /// Whether a text field takes several lines.
    public let multiline: Bool
    /// The most characters of a text field; nil for no limit.
    public let maxLength: Int?
    /// The 1-based page of the field's first widget; nil when it has none on a page.
    public let page: Int?
}

/// The fields of an existing PDF form and what the reader noticed (an XFA form, scripts).
public struct PdfFormReadResult: Sendable {
    /// The terminal fields in the order of the field tree.
    public let fields: [PdfFormField]
    /// What a program filling the form should know.
    public let warnings: [ReadWarning]
}

/// How `PdfForm.fill` draws the values (ADR-0052).
public struct PdfFormFillOptions: Sendable {
    /// Fonts to embed for values Helvetica cannot show (Greek, Cyrillic, Chinese…): the first font of the collection
    /// (its default, then its families) that has every character of a value draws it, embedded as a subset. Nil: such
    /// values are reported and not filled.
    public var fonts: FontCollection?
    /// A family of `fonts` that draws every value, also those Helvetica could show; nil to draw values Helvetica can
    /// show in Helvetica.
    public var fontFamily: String?
    /// The password of an encrypted form (user or owner); nil tries the empty password, as forms often have only an
    /// owner password. The update is encrypted with the form's own key and method.
    public var password: String?

    public init(fonts: FontCollection? = nil, fontFamily: String? = nil, password: String? = nil) {
        self.fonts = fonts
        self.fontFamily = fontFamily
        self.password = password
    }
}

/// Reads, fills and flattens the AcroForm fields of an existing PDF (ADR-0052). Filling and flattening append an
/// incremental update, so the original bytes, and a signature over them, stay as they are.
public enum PdfForm {
    /// Lists the fields of the form.
    /// - Throws: `RegletError` when the file is not a readable PDF.
    public static func read(_ source: [UInt8], options: PdfReadOptions = .default) throws -> PdfFormReadResult {
        // A malformed file is a validation error, as with the other PDF readers.
        try ReaderGuard.run("PDF") {
            let file = try PdfFile.load(source, password: options.password)
            var warnings: [String] = []
            let tree = try PdfAcroFormTree.load(file, &warnings)
            return PdfFormReadResult(fields: try tree.fields.map { try $0.describe(file, tree) }, warnings: warnings.map(ReadWarning.init))
        }
    }

    /// Fills fields by their fully qualified names and writes the form with the values and their appearances.
    /// - Parameters:
    ///   - values: the text of a text field, an option (text or export value) of a choice field, `true`/`false` (or an
    ///     on state) of a check box, the export value of a radio button.
    ///   - options: Fonts to embed for values outside WinAnsi and the password of an encrypted form.
    /// - Returns: What could not be filled.
    /// - Throws: `RegletError` when the file is not a readable PDF, has no form, or is encrypted and the password is wrong.
    @discardableResult
    public static func fill(
        _ source: [UInt8], to destination: inout [UInt8], values: [String: String], options: PdfFormFillOptions = PdfFormFillOptions()
    ) throws -> WriteResult {
        var warnings: [String] = []
        destination = try ReaderGuard.run("PDF") { try PdfFormEditor.fill(source, values, options, &warnings) }
        return WriteResult(warnings: warnings.map(WriteWarning.init))
    }

    /// Draws fields into the page content and removes them from the form, so the values cannot be changed any more.
    /// - Parameters:
    ///   - names: The fully qualified names of the fields to flatten; nil for every field.
    ///   - options: Fonts for the values of fields that have no appearance of their own (the form leaves them to the
    ///     viewer) and are drawn here, and the password of an encrypted form.
    /// - Returns: What could not be flattened.
    /// - Throws: `RegletError` when the file is not a readable PDF, has no form, or is encrypted and the password is wrong.
    @discardableResult
    public static func flatten(
        _ source: [UInt8], to destination: inout [UInt8], names: [String]? = nil, options: PdfFormFillOptions = PdfFormFillOptions()
    ) throws -> WriteResult {
        var warnings: [String] = []
        destination = try ReaderGuard.run("PDF") { try PdfFormEditor.flatten(source, names.map(Set.init), options, &warnings) }
        return WriteResult(warnings: warnings.map(WriteWarning.init))
    }
}

/// The terminal fields of `/AcroForm /Fields` with their inherited entries and widgets (ADR-0052).
final class PdfAcroFormTree {
    private static let maxDepth = 32

    struct Widget {
        let number: Int?
        let dictionary: PdfDictionary
    }

    final class Field {
        let name: String
        let number: Int?
        let dictionary: PdfDictionary
        let top: Int
        let type: String?
        let flags: Int64
        let value: PdfValue?
        let options: [PdfValue]?
        let appearance: String?
        let alignment: Int
        let maxLength: Int64?
        var widgets: [Widget] = []

        init(name: String, number: Int?, dictionary: PdfDictionary, top: Int, inherited: Inherited) {
            self.name = name
            self.number = number
            self.dictionary = dictionary
            self.top = top
            type = inherited.type
            flags = inherited.flags
            value = inherited.value
            options = inherited.options
            appearance = inherited.appearance
            alignment = inherited.alignment
            maxLength = inherited.maxLength
        }

        var kind: PdfFormFieldKind {
            switch type {
            case "Btn" where flags & (1 << 16) != 0: return .pushButton
            case "Btn" where flags & (1 << 15) != 0: return .radioButton
            case "Btn": return .checkBox
            case "Ch" where flags & (1 << 17) != 0: return .comboBox
            case "Ch": return .listBox
            case "Sig": return .signature
            default: return .text
            }
        }

        var multiline: Bool { type == "Tx" && flags & (1 << 12) != 0 }
        var editable: Bool { type == "Ch" && flags & (1 << 18) != 0 }

        /// The entries of a choice field: a string, or an array of export value and text.
        func choiceOptions(_ file: PdfFile) throws -> [PdfFormOption] {
            var result: [PdfFormOption] = []
            for item in try file.array(options.map { .array($0) }) ?? [] {
                if case let .string(bytes) = try file.resolve(item) {
                    let decoded = PdfTextString.decode(bytes)
                    result.append(PdfFormOption(text: decoded, exportValue: decoded))
                } else if let pair = try file.array(item), pair.count >= 2,
                          case let .string(export) = try file.resolve(pair[0]), case let .string(shown) = try file.resolve(pair[1]) {
                    result.append(PdfFormOption(text: PdfTextString.decode(shown), exportValue: PdfTextString.decode(export)))
                }
            }
            return result
        }

        /// The on state of a widget: the name of its normal appearance other than `Off`.
        static func onState(_ file: PdfFile, _ widget: Widget) throws -> String? {
            guard let normal = try file.dictionary(try file.dictionary(widget.dictionary["AP"])?["N"]) else { return nil }
            return normal.entries.keys.sorted().first { $0 != "Off" }
        }

        func describe(_ file: PdfFile, _ tree: PdfAcroFormTree) throws -> PdfFormField {
            let text: String?
            switch try file.resolve(value) {
            case let .string(bytes): text = PdfTextString.decode(bytes)
            case let .name(name): text = name
            case let .array(items):
                text = try items.compactMap { item -> String? in
                    if case let .string(bytes) = try file.resolve(item) { return PdfTextString.decode(bytes) }
                    return nil
                }.joined(separator: ", ")
            default: text = nil
            }
            var choices: [PdfFormOption] = []
            switch kind {
            case .comboBox, .listBox: choices = try choiceOptions(file)
            case .checkBox, .radioButton:
                var seen = Set<String>()
                for widget in widgets {
                    if let state = try Field.onState(file, widget), seen.insert(state).inserted {
                        choices.append(PdfFormOption(text: state, exportValue: state))
                    }
                }
            default: break
            }
            let page = widgets.lazy.compactMap { $0.number.flatMap { tree.pageOf[$0] } }.first
            return PdfFormField(
                name: name, kind: kind, value: text, options: choices, readOnly: flags & 1 != 0, required: flags & 2 != 0,
                multiline: multiline, maxLength: type == "Tx" ? maxLength.map { Int(min($0, Int64(Int.max))) } : nil, page: page)
        }
    }

    struct Inherited {
        var type: String?
        var flags: Int64
        var value: PdfValue?
        var options: [PdfValue]?
        var appearance: String?
        var alignment: Int
        var maxLength: Int64?
    }

    private let file: PdfFile
    private var visited = Set<Int>()
    fileprivate var pageOf: [Int: Int] = [:]
    /// The parent object of each node of the field tree that is an object of its own (nil at the top).
    var parents: [Int: Int?] = [:]
    var fields: [Field] = []
    var acroForm: PdfDictionary?
    var pages: [PdfPageOperations.PageEntry] = []

    private init(_ file: PdfFile) { self.file = file }

    static func load(_ file: PdfFile, _ warnings: inout [String]) throws -> PdfAcroFormTree {
        let tree = PdfAcroFormTree(file)
        tree.pages = try PdfPageOperations.collectPages(file)
        for (index, page) in tree.pages.enumerated() {
            for annotation in try tree.annotations(page.page) {
                if case let .reference(number) = annotation, tree.pageOf[number] == nil { tree.pageOf[number] = index + 1 }
            }
        }
        let catalog = try file.dictionary(file.trailer["Root"])
        tree.acroForm = try file.dictionary(catalog?["AcroForm"])
        guard let form = tree.acroForm else { return tree }
        let tops = try file.array(form["Fields"]) ?? []
        // The form's own /DA and /Q are the defaults of every field (ISO 32000-1, 12.7.3.3).
        var formAppearance: String?
        if case let .string(da) = try file.resolve(form["DA"]) { formAppearance = String(decoding: da.map { UInt16($0) }, as: UTF16.self) }
        let formAlignment = Int(try file.integer(form["Q"]) ?? 0)
        for (top, value) in tops.enumerated() {
            try tree.visit(value, nil, nil, Inherited(type: nil, flags: 0, value: nil, options: nil, appearance: formAppearance, alignment: formAlignment, maxLength: nil), 0, top)
        }
        if form["XFA"] != nil {
            warnings.append("PDF: the form also has an XFA form; viewers that know XFA show its data, not the AcroForm fields.")
        }
        if try form["CO"] != nil || tree.fields.contains(where: { try file.dictionary($0.dictionary["AA"])?["C"] != nil }) {
            warnings.append("PDF: the form calculates fields with JavaScript; Reglet does not run it, so computed fields keep their value.")
        }
        return tree
    }

    /// The annotations of a page object.
    func annotations(_ page: Int) throws -> [PdfValue] {
        try file.array(try file.dictionary(try file.getObject(page))?["Annots"]) ?? []
    }

    private func visit(_ value: PdfValue, _ parent: String?, _ parentNumber: Int?, _ outer: Inherited, _ depth: Int, _ top: Int) throws {
        var number: Int?
        if case let .reference(reference) = value { number = reference }
        if depth > Self.maxDepth { return }
        if let number, !visited.insert(number).inserted { return }
        guard let dictionary = try file.dictionary(value) else { return }
        if let number { parents[number] = .some(parentNumber) }
        var inherited = outer
        if let type = try file.name(dictionary["FT"]) { inherited.type = type }
        if let flags = try file.integer(dictionary["Ff"]) { inherited.flags = flags }
        if let value = dictionary["V"] { inherited.value = value }
        if let options = try file.array(dictionary["Opt"]) { inherited.options = options }
        if case let .string(bytes) = try file.resolve(dictionary["DA"]) {
            inherited.appearance = String(decoding: bytes.map { UInt16($0) }, as: UTF16.self)
        }
        if let alignment = try file.integer(dictionary["Q"]) { inherited.alignment = Int(alignment) }
        if let maxLength = try file.integer(dictionary["MaxLen"]) { inherited.maxLength = maxLength }
        var partial: String?
        if case let .string(bytes) = try file.resolve(dictionary["T"]) { partial = PdfTextString.decode(bytes) }
        let name: String
        if let partial { name = parent.map { $0 + "." + partial } ?? partial } else { name = parent ?? "" }
        let kids = try file.array(dictionary["Kids"]) ?? []
        if try kids.contains(where: { try file.dictionary($0)?["T"] != nil }) {
            for kid in kids { try visit(kid, name, number, inherited, depth + 1, top) }
            return
        }
        let field = Field(name: name, number: number, dictionary: dictionary, top: top, inherited: inherited)
        if kids.isEmpty {
            field.widgets.append(Widget(number: number, dictionary: dictionary))
        } else {
            // A widget listed twice is one widget: each gets an appearance of its own when the field is filled.
            var listed = Set<Int>()
            for kid in kids {
                var kidNumber: Int?
                if case let .reference(reference) = kid { kidNumber = reference }
                if let repeated = kidNumber, !listed.insert(repeated).inserted { continue }
                guard let widget = try file.dictionary(kid) else { continue }
                field.widgets.append(Widget(number: kidNumber, dictionary: widget))
            }
        }
        fields.append(field)
    }
}

/// Fills and flattens the fields of an existing PDF as an incremental update (ADR-0052).
final class PdfFormEditor {
    private static let fontResource = "Helv"
    private static let helvetica = PdfStandardFontMetrics("Helvetica")

    private let file: PdfFile
    private let update: PdfIncrementalUpdate
    private let tree: PdfAcroFormTree
    private var warnings: [String]
    private var changes: [Int: [String: PdfValue?]] = [:]
    private var font: Int?
    private var inlineForm: [String: PdfValue]?
    /// The bounding boxes of the appearances this update writes (they are not in the file yet).
    private var ownForms: [Int: [Double]] = [:]
    private let options: PdfFormFillOptions
    /// The fonts embedded for values outside WinAnsi, written with their used glyphs at the end.
    private var embedded: [ObjectIdentifier: PdfEmbeddedFont] = [:]
    private var embeddedOrder: [PdfEmbeddedFont] = []
    private var restricted = Set<ObjectIdentifier>()

    private let original: [UInt8]
    private let flattening: Bool

    private init(_ bytes: [UInt8], _ warnings: [String], _ options: PdfFormFillOptions, flatten: Bool) throws {
        self.options = options
        original = bytes
        flattening = flatten
        file = try PdfFile.load(bytes, password: options.password)
        // An encrypted file opened with the user password keeps its permissions (/P, ISO 32000-1 table 22): filling needs
        // bit 6 (annotations and forms) or 9 (fill forms), flattening bit 4 (change the contents). The owner may do all.
        // Opening the security handler here also makes a wrong password fail before anything is written.
        if file.isEncrypted, let user = try file.encryptor(), !user.owner {
            let allowed = flatten ? user.permissions & (1 << 3) != 0 : user.permissions & ((1 << 5) | (1 << 8)) != 0
            if !allowed {
                throw RegletError.validation(flatten
                    ? "PDF: the form does not allow changing its contents (its permissions); open it with the owner password to flatten it."
                    : "PDF: the form does not allow filling its fields (its permissions); open it with the owner password to fill it.")
            }
        }
        var collected = warnings
        tree = try PdfAcroFormTree.load(file, &collected)
        self.warnings = collected
        guard tree.acroForm != nil else {
            throw RegletError.validation("PDF: the file has no form (no /AcroForm in the catalog).")
        }
        update = try PdfIncrementalUpdate(file, bytes)
    }

    static func fill(_ bytes: [UInt8], _ values: [String: String], _ options: PdfFormFillOptions, _ warnings: inout [String]) throws -> [UInt8] {
        let editor = try PdfFormEditor(bytes, warnings, options, flatten: false)
        if let family = options.fontFamily, !(options.fonts?.contains(family) ?? false) {
            editor.warnings.append("PDF: the font family \"\(family)\" is not in the fonts of the options; values are drawn without it.")
        }
        // Fields of one name are one field to the form's user (ISO 32000-1, 12.7.3.2): each gets the value.
        let fields = Dictionary(grouping: editor.tree.fields, by: \.name)
        for name in values.keys.sorted() {
            guard let group = fields[name] else {
                editor.warnings.append("PDF: no field is named \"\(name)\"; its value is not filled.")
                continue
            }
            for field in group { try editor.fillField(field, values[name]!) }
        }
        editor.dropXfa()
        let result = try editor.complete()
        warnings = editor.warnings
        return result
    }

    static func flatten(_ bytes: [UInt8], _ names: Set<String>?, _ options: PdfFormFillOptions, _ warnings: inout [String]) throws -> [UInt8] {
        let editor = try PdfFormEditor(bytes, warnings, options, flatten: true)
        // A signature stays: flattening it would remove the signature from the file. Named, it is reported and kept.
        let chosen = editor.tree.fields.filter { (names?.contains($0.name) ?? true) && $0.kind != .signature }
        for signature in editor.tree.fields where signature.kind == .signature && names?.contains(signature.name) == true {
            editor.warnings.append("PDF: the field \"\(signature.name)\" is a signature; it is not flattened, so the signature stays.")
        }
        for name in (names ?? []).sorted() where !editor.tree.fields.contains(where: { $0.name == name }) {
            editor.warnings.append("PDF: no field is named \"\(name)\"; nothing is flattened for it.")
        }
        try editor.flattenFields(chosen)
        let result = try editor.complete()
        warnings = editor.warnings
        return result
    }

    // MARK: Filling

    private func fillField(_ field: PdfAcroFormTree.Field, _ given: String) throws {
        switch field.kind {
        case .pushButton, .signature:
            warnings.append("PDF: the field \"\(field.name)\" is a \(field.kind == .signature ? "signature" : "push button"); it takes no value.")
            return
        case .checkBox:
            try fillCheckBox(field, given)
            return
        case .radioButton:
            try fillRadio(field, given)
            return
        case .listBox:
            try fillList(field, given)
            return
        default:
            break
        }
        var value = given
        var shown = given
        if field.kind == .comboBox {
            let options = try field.choiceOptions(file)
            let match = options.first { $0.exportValue == given } ?? options.first { $0.text == given }
            if match == nil && !field.editable {
                warnings.append("PDF: \"\(given)\" is not an option of the field \"\(field.name)\"; it is not filled.")
                return
            }
            value = match?.exportValue ?? given
            shown = match?.text ?? given
        }
        if field.kind == .text, let max = field.maxLength, value.utf16.count > max {
            warnings.append("PDF: the value of the field \"\(field.name)\" is longer than its \(max) characters; it is not filled.")
            return
        }
        let face = try faceFor(shown, field.name)
        if face == nil && !PdfWinAnsi.canEncode(shown) {
            warnings.append("PDF: the value of the field \"\(field.name)\" has characters Helvetica (WinAnsi) cannot show and no font of the options has them all; it is not filled.")
            return
        }
        guard revisable(field) else { return }
        change(field.number!, "V", .string(PdfTextString.encode(value)))
        if field.flags & (1 << 25) != 0 {
            // A rich text field: its rich value would show the old text in viewers that read it; the plain value wins.
            change(field.number!, "RV", nil)
        }
        for widget in field.widgets {
            let appearance = try writeTextAppearance(field, widget, shown, face)
            change(widget.number!, "AP", .dictionary(PdfDictionary(["N": .reference(appearance)])))
        }
    }

    /// A list box: one entry, or with the multiple-selection flag several separated by line breaks; the value is the
    /// export value (an array for several), `/I` the indexes, and the appearance shows all entries with the chosen ones
    /// highlighted.
    private func fillList(_ field: PdfAcroFormTree.Field, _ value: String) throws {
        let options = try field.choiceOptions(file)
        let multiple = field.flags & (1 << 21) != 0
        var wanted: [String] = []
        for entry in value.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = String(entry).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if !trimmed.isEmpty && !wanted.contains(trimmed) { wanted.append(trimmed) }
        }
        if wanted.count > 1 && !multiple {
            warnings.append("PDF: the list box \"\(field.name)\" takes one entry; it is not filled.")
            return
        }
        var chosen: [Int] = []
        for entry in wanted {
            guard let index = options.firstIndex(where: { $0.exportValue == entry }) ?? options.firstIndex(where: { $0.text == entry }) else {
                warnings.append("PDF: \"\(entry)\" is not an option of the field \"\(field.name)\"; it is not filled.")
                return
            }
            chosen.append(index)
        }
        chosen.sort()
        let texts = options.map(\.text).joined(separator: "\n")
        let face = try faceFor(texts, field.name)
        if face == nil && !PdfWinAnsi.canEncode(texts) {
            warnings.append("PDF: the entries of the list box \"\(field.name)\" have characters Helvetica (WinAnsi) cannot show and no font of the options has them all; it is not filled.")
            return
        }
        guard revisable(field) else { return }
        func text(_ index: Int) -> PdfValue { .string(PdfTextString.encode(options[index].exportValue)) }
        change(field.number!, "V", chosen.isEmpty ? nil : chosen.count == 1 ? text(chosen[0]) : .array(chosen.map(text)))
        change(field.number!, "I", chosen.isEmpty ? nil : .array(chosen.map { .integer(Int64($0)) }))
        let selected = Set(chosen.map { options[$0].text })
        for widget in field.widgets {
            let appearance = try writeTextAppearance(field, widget, "", face, selected)
            change(widget.number!, "AP", .dictionary(PdfDictionary(["N": .reference(appearance)])))
        }
    }

    private func fillCheckBox(_ field: PdfAcroFormTree.Field, _ value: String) throws {
        let states = try field.widgets.compactMap { try PdfAcroFormTree.Field.onState(file, $0) }
        let lowered = value.trimmingCharacters(in: .whitespaces).lowercased()
        // A state of the box first: boxes with the states "0" and "1" exist, and "1" then means that state.
        let on = states.first { $0 == value } ?? (["true", "1", "yes", "on", "x"].contains(lowered) ? states.first : nil)
        if on == nil && !["false", "0", "no", "off", ""].contains(lowered) {
            warnings.append("PDF: \"\(value)\" is no state of the check box \"\(field.name)\" (true, false or \(states.joined(separator: ", "))); it is not filled.")
            return
        }
        try setButtons(field, on)
    }

    private func fillRadio(_ field: PdfAcroFormTree.Field, _ value: String) throws {
        // With /Opt the states are numbers and the options their export values.
        let options = try field.choiceOptions(file)
        let states = try field.widgets.map { try PdfAcroFormTree.Field.onState(file, $0) }
        var on = states.compactMap { $0 }.first { $0 == value }
        if on == nil, let index = options.firstIndex(where: { $0.exportValue == value }), index < states.count { on = states[index] }
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if on == nil && !trimmed.isEmpty && trimmed.lowercased() != "off" {
            warnings.append("PDF: \"\(value)\" is no button of the radio group \"\(field.name)\" (\(states.compactMap { $0 }.joined(separator: ", "))); it is not filled.")
            return
        }
        try setButtons(field, on)
    }

    /// Sets the field's value to a state and each widget to that state when it has it, else to Off.
    private func setButtons(_ field: PdfAcroFormTree.Field, _ on: String?) throws {
        guard revisable(field) else { return }
        change(field.number!, "V", .name(on ?? "Off"))
        for widget in field.widgets {
            let state = try PdfAcroFormTree.Field.onState(file, widget)
            change(widget.number!, "AS", .name(on != nil && state == on ? on! : "Off"))
        }
    }

    /// Whether the field and its widgets are objects of their own, which an update can revise.
    private func revisable(_ field: PdfAcroFormTree.Field) -> Bool {
        if field.number != nil && field.widgets.allSatisfy({ $0.number != nil }) { return true }
        warnings.append("PDF: the field \"\(field.name)\" or one of its widgets is not an object of its own and cannot be revised; it is not filled.")
        return false
    }

    /// A normal appearance for a text or choice value: Helvetica in the size and colour of `/DA` (a size of 0 fits the
    /// height), aligned by `/Q`, background and border of `/MK`, one line in the middle or several lines from the top.
    /// The font that draws a value: the family of the options when one is set (and has all characters), else none
    /// (Helvetica) for a value WinAnsi can show, else the first embeddable font of the options that has them all.
    private func faceFor(_ text: String, _ field: String) throws -> FontFace? {
        guard let fonts = options.fonts else { return nil }
        if let family = options.fontFamily, fonts.contains(family) {
            if let chosen = try covering(fonts.faces(family), text) { return chosen }
            warnings.append("PDF: the font family \"\(family)\" lacks characters of the value of the field \"\(field)\"; it is drawn in another font.")
        }
        if PdfWinAnsi.canEncode(text) { return nil }
        var candidates: [FontFace] = []
        if let match = fonts.match(nil, bold: false, italic: false) { candidates.append(match.face) }
        for family in fonts.familyNames.sorted() { candidates.append(contentsOf: fonts.faces(family)) }
        return try covering(candidates, text)
    }

    /// The first embeddable face that has every character of the text (line breaks aside).
    private func covering(_ candidates: [FontFace], _ text: String) throws -> FontFace? {
        var seen = Set<ObjectIdentifier>()
        for face in candidates where seen.insert(ObjectIdentifier(face)).inserted {
            if face.embedding == .restricted {
                if restricted.insert(ObjectIdentifier(face)).inserted {
                    warnings.append("PDF: the font '\(face.postScriptName)' does not permit embedding according to its license (OS/2 fsType) and is not used.")
                }
                continue
            }
            let font = try face.font
            if text.unicodeScalars.allSatisfy({ $0 == "\n" || $0 == "\r" || font.glyphId(Int($0.value)) != 0 }) { return face }
        }
        return nil
    }

    /// The embedded font for a face; its objects are reserved now and written with the used glyphs at the end.
    private func embeddedFont(_ face: FontFace) throws -> PdfEmbeddedFont {
        if let existing = embedded[ObjectIdentifier(face)] { return existing }
        let font = try face.font
        let layout = try OpenTypeLayout.tryCreate(font)
        let created = PdfEmbeddedFont(
            face: face, font: font, layout: layout, shaper: TextShaper(font, layout, kerning: true, ligatures: true),
            fontFileObject: update.reserve(), descriptorObject: update.reserve(), cidFontObject: update.reserve(),
            type0Object: update.reserve(), toUnicodeObject: update.reserve(), resourceName: "RgltF\(embedded.count)")
        embedded[ObjectIdentifier(face)] = created
        embeddedOrder.append(created)
        return created
    }

    /// The glyphs of a line in an embedded font: shaped (ligatures, kerning, right-to-left order), else by the cmap.
    private static func shape(_ font: PdfEmbeddedFont, _ line: String) -> [ShapedGlyph] {
        if let shaped = font.shaper?.shape(line) { return shaped }
        let scale = 1000.0 / Double(font.font.unitsPerEm)
        return line.unicodeScalars.enumerated().map { index, scalar in
            let glyph = font.font.glyphId(Int(scalar.value))
            return ShapedGlyph(glyphId: glyph, advance: Double(font.font.advanceWidth(glyph)) * scale, kern: 0, offsetX: 0, offsetY: 0, cluster: index)
        }
    }

    /// - Parameters:
    ///   - text: The value as shown.
    ///   - face: The embedded font that draws it; nil for Helvetica.
    ///   - selected: The chosen entries of a list box, which is drawn with all its entries; nil for other fields.
    private func writeTextAppearance(
        _ field: PdfAcroFormTree.Field, _ widget: PdfAcroFormTree.Widget, _ text: String, _ face: FontFace? = nil,
        _ selected: Set<String>? = nil
    ) throws -> Int {
        let rect = try self.rect(widget.dictionary)
        let width = max(1, rect[2] - rect[0])
        let height = max(1, rect[3] - rect[1])
        if let rotation = try file.number(try file.dictionary(widget.dictionary["MK"])?["R"]), rotation.truncatingRemainder(dividingBy: 360) != 0 {
            warnings.append("PDF: a widget of the field \"\(field.name)\" is rotated; its value is drawn unrotated.")
        }
        var (size, color) = Self.parseAppearance(field.appearance)
        if size <= 0 { size = field.multiline ? 10 : min(max((height - 4) / 1.15, 4), 12) }

        let look = try file.dictionary(widget.dictionary["MK"])
        let strokeColor = try self.color(look?["BC"], stroke: true)
        let border = strokeColor == nil ? 0 : max(0, try file.number(try file.dictionary(widget.dictionary["BS"])?["W"]) ?? 1)
        var content = ""
        if let fill = try self.color(look?["BG"], stroke: false) {
            content += "q \(fill) 0 0 \(Self.n(width)) \(Self.n(height)) re f Q\n"
        }
        if border > 0, let strokeColor {
            content += "q \(strokeColor) \(Self.n(border)) w \(Self.n(border / 2)) \(Self.n(border / 2)) \(Self.n(max(0, width - border))) \(Self.n(max(0, height - border))) re S Q\n"
        }
        let inset = 1 + border
        let font = try face.map { try embeddedFont($0) }
        let line = size * 1.15

        // A list box shows its entries from the top, the chosen ones on a highlight (as viewers draw it).
        let entries = field.kind == .listBox ? try field.choiceOptions(file).map(\.text) : nil
        if let entries, let selected {
            for (row, entry) in entries.enumerated() where selected.contains(entry) {
                let top = height - inset - Double(row) * line
                content += "q 0.6 0.75 0.85 rg \(Self.n(inset)) \(Self.n(top - line)) \(Self.n(max(0, width - 2 * inset))) \(Self.n(line)) re f Q\n"
            }
        }

        content += "/Tx BMC\nq\n"
        let resource = font?.resourceName ?? Self.fontResource
        let measure: (String) -> Double = font.map { font in { line in Self.shape(font, line).reduce(0) { $0 + $1.advance + $1.kern } * size / 1000 } }
            ?? { line in Self.textWidth(line, size) }
        content += "\(Self.n(inset)) \(Self.n(inset)) \(Self.n(max(0, width - 2 * inset))) \(Self.n(max(0, height - 2 * inset))) re W n\nBT\n/\(resource) \(Self.n(size)) Tf\n\(color)\n"
        func show(_ piece: String, _ x: Double, _ y: Double) {
            content += "1 0 0 1 \(Self.n(x)) \(Self.n(y)) Tm\n"
            if let font {
                let glyphs = Self.shape(font, piece)
                font.recordShaped(piece, glyphs)
                content += String(decoding: PdfContentWriter().showShapedGlyphs(glyphs).data, as: UTF8.self)
            } else {
                content += Self.literal(piece) + " Tj\n"
            }
        }

        // A password field shows a star for each character, never the value.
        let single = field.flags & (1 << 13) != 0 && field.type == "Tx"
            ? String(repeating: "*", count: text.unicodeScalars.count)
            : text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        let middle = (height - size) / 2 + size * 0.22
        if field.flags & (1 << 24) != 0, let cells = field.maxLength, cells > 0, !field.multiline, entries == nil {
            // A comb field: each character in the middle of its own cell of the width divided by the maximum length.
            let cell = max(0, width - 2 * inset) / Double(cells)
            for (index, scalar) in single.unicodeScalars.enumerated() {
                let piece = String(scalar)
                show(piece, inset + Double(index) * cell + (cell - measure(piece)) / 2, middle)
            }
        } else {
            let lines = entries ?? (field.multiline ? Self.wrap(text, width - 2 * (inset + 1), measure) : [single])
            var y = entries != nil || field.multiline ? height - inset - 1 - size * 0.905 : middle
            for piece in lines {
                let lineWidth = measure(piece)
                let x: Double
                switch field.alignment {
                case 1: x = (width - lineWidth) / 2
                case 2: x = width - inset - 1 - lineWidth
                default: x = inset + 1
                }
                show(piece, x, y)
                y -= line
            }
        }
        content += "ET\nQ\nEMC\n"
        let form = update.reserve()
        ownForms[form] = [0, 0, width, height]
        update.writeStreamObject(form, content.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) },
            extraDictionary: "/Type /XObject /Subtype /Form /BBox [0 0 \(Self.n(width)) \(Self.n(height))] /Resources << /Font << /\(resource) \(font?.type0Object ?? fontObject()) 0 R >> >>")
        return form
    }

    /// A colour of /MK (1 gray, 3 RGB or 4 CMYK numbers) as a fill or stroke operator; nil for none.
    private func color(_ value: PdfValue?, stroke: Bool) throws -> String? {
        let numbers = try (file.array(value) ?? []).map { try file.number($0) ?? 0 }
        let text = numbers.map { Self.n(min(max($0, 0), 1)) }.joined(separator: " ")
        switch numbers.count {
        case 1: return text + (stroke ? " G" : " g")
        case 3: return text + (stroke ? " RG" : " rg")
        case 4: return text + (stroke ? " K" : " k")
        default: return nil
        }
    }

    private func fontObject() -> Int {
        if let font { return font }
        let number = update.reserve()
        update.writeObject(number) { tokens in
            tokens.writeDictionary { dictionary in
                dictionary.writeName("Type"); dictionary.writeName("Font")
                dictionary.writeName("Subtype"); dictionary.writeName("Type1")
                dictionary.writeName("BaseFont"); dictionary.writeName("Helvetica")
                dictionary.writeName("Encoding"); dictionary.writeName("WinAnsiEncoding")
            }
        }
        font = number
        return number
    }

    /// The font size and the colour operator of a default appearance such as `/Helv 0 Tf 0 g`.
    static func parseAppearance(_ appearance: String?) -> (size: Double, color: String) {
        let tokens = (appearance ?? "").split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" || $0 == "\t" }).map(String.init)
        var size = 0.0
        var color = "0 g"
        func number(_ at: Int) -> Double? {
            guard at >= 0, let value = Double(tokens[at]), value.isFinite else { return nil }
            return value
        }
        for index in tokens.indices {
            switch tokens[index] {
            case "Tf": if let value = number(index - 1) { size = min(max(value, 0), 300) }
            case "g": if let gray = number(index - 1) { color = "\(n(gray)) g" }
            case "rg":
                if index >= 3, let r = number(index - 3), let g = number(index - 2), let b = number(index - 1) { color = "\(n(r)) \(n(g)) \(n(b)) rg" }
            case "k":
                if index >= 4, let c = number(index - 4), let m = number(index - 3), let y = number(index - 2), let k = number(index - 1) {
                    color = "\(n(c)) \(n(m)) \(n(y)) \(n(k)) k"
                }
            default: break
            }
        }
        return (size, color)
    }

    private static func textWidth(_ text: String, _ size: Double) -> Double {
        text.unicodeScalars.reduce(0) { $0 + helvetica.width(Int($1.value)) } * size / 1000
    }

    /// Lines of at most `width`: the paragraphs of the text broken at spaces (a long word stays whole).
    private static func wrap(_ text: String, _ width: Double, _ measure: (String) -> Double) -> [String] {
        var lines: [String] = []
        let space = measure(" ")
        for paragraph in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            // The width of the line is kept, not measured again for each word: a long line in a wide field stays linear.
            var line = ""
            var lineWidth = 0.0
            for word in paragraph.split(separator: " ", omittingEmptySubsequences: false) {
                let wordWidth = measure(String(word))
                if !line.isEmpty && lineWidth + space + wordWidth > width {
                    lines.append(line)
                    line = String(word)
                    lineWidth = wordWidth
                } else {
                    if !line.isEmpty {
                        line += " "
                        lineWidth += space
                    }
                    line += word
                    lineWidth += wordWidth
                }
            }
            lines.append(line)
        }
        return lines
    }

    private static func literal(_ text: String) -> String {
        var result = "("
        for value in PdfWinAnsi.encode(text) {
            switch value {
            case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "\\"): result += "\\" + String(UnicodeScalar(value))
            case 0..<32, 127...255: result += "\\" + String(String(value, radix: 8).leftPadding(to: 3))
            default: result += String(UnicodeScalar(value))
            }
        }
        return result + ")"
    }

    private static func n(_ value: Double) -> String {
        var text = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
        while text.contains(".") && (text.hasSuffix("0") || text.hasSuffix(".")) { text.removeLast() }
        return text == "-0" ? "0" : text
    }

    /// The widget's rectangle, normalised so the first corner is the lower left one.
    private func rect(_ widget: PdfDictionary) throws -> [Double] {
        let values = try (file.array(widget["Rect"]) ?? []).map { try file.number($0) ?? 0 }
        guard values.count == 4 else { return [0, 0, 0, 0] }
        return [min(values[0], values[2]), min(values[1], values[3]), max(values[0], values[2]), max(values[1], values[3])]
    }

    // MARK: Flattening

    private func flattenFields(_ fields: [PdfAcroFormTree.Field]) throws {
        var widgets: [Int: (field: PdfAcroFormTree.Field, widget: PdfAcroFormTree.Widget)] = [:]
        for field in fields {
            for widget in field.widgets {
                if let number = widget.number {
                    widgets[number] = (field, widget)
                } else {
                    warnings.append("PDF: a widget of the field \"\(field.name)\" is not an object of its own; it stays a field.")
                }
            }
        }
        for page in tree.pages {
            let annotations = try tree.annotations(page.page)
            var ours = Set<Int>()
            // A widget listed twice on the page is drawn once.
            let numbers = annotations.compactMap { annotation -> Int? in
                if case let .reference(number) = annotation, widgets[number] != nil, ours.insert(number).inserted { return number }
                return nil
            }
            if ours.isEmpty { continue }
            // The names of the drawn forms are new on the page: a page flattened before already has some.
            let pageDictionary = try file.dictionary(try file.getObject(page.page))
            let taken = Set(try file.dictionary(try file.dictionary(pageDictionary?["Resources"] ?? page.inherited["Resources"])?["XObject"])?.entries.keys ?? [:].keys)
            var next = 0
            var drawing = "Q\n"
            var forms: [(String, PdfValue)] = []
            for number in numbers {
                let (field, widget) = widgets[number]!
                if let form = try appearance(field, widget) {
                    var name: String
                    repeat {
                        name = "RgltFlat\(next)"
                        next += 1
                    } while taken.contains(name)
                    forms.append((name, .reference(form)))
                    drawing += "q\n" + (try placement(form, widget)) + " cm\n/\(name) Do\nQ\n"
                }
            }
            let kept = annotations.filter { annotation in
                if case let .reference(number) = annotation { return !ours.contains(number) }
                return true
            }
            try rewritePage(page, kept, drawing, forms)
        }
        try removeFromTree(fields)
    }

    /// Removes the flattened fields from the field tree: from the kids of their parents, and a parent left without kids
    /// from its own parent in turn, up to `/Fields`; the whole form goes when no field is left.
    private func removeFromTree(_ fields: [PdfAcroFormTree.Field]) throws {
        var removed = Set<Int>()
        for field in fields {
            if let number = field.number {
                removed.insert(number)
            } else {
                warnings.append("PDF: the field \"\(field.name)\" is not an object of its own; it stays in the form without its widgets.")
            }
        }
        var kids: [Int: [PdfValue]] = [:]
        var queue = Array(removed).sorted()
        while !queue.isEmpty {
            let node = queue.removeFirst()
            guard let entry = tree.parents[node], let parent = entry, !removed.contains(parent) else { continue }
            var left = try kids[parent] ?? (file.array(try file.dictionary(try file.getObject(parent))?["Kids"]) ?? [])
            left.removeAll { kid in
                if case let .reference(number) = kid { return removed.contains(number) }
                return false
            }
            if left.isEmpty {
                removed.insert(parent)
                kids[parent] = nil
                queue.append(parent)
            } else {
                kids[parent] = left
            }
        }
        for (parent, left) in kids where !removed.contains(parent) { change(parent, "Kids", .array(left)) }
        let tops = (try file.array(tree.acroForm!["Fields"]) ?? []).filter { top in
            if case let .reference(number) = top { return !removed.contains(number) }
            return true
        }
        guard case let .reference(root)? = file.trailer["Root"] else { return }
        if tops.isEmpty {
            change(root, "AcroForm", nil)
            if tree.acroForm!["XFA"] != nil { warnings.append("PDF: the XFA form is removed with the AcroForm.") }
            return
        }
        try changeForm("Fields", .array(tops))
        dropXfa()
    }

    /// The normal appearance to draw: the stream of the widget's state for a button, the stream for any other field; a
    /// text or choice field without one (or in a form that asks viewers to make them) gets one from its value. Nil for a
    /// hidden widget or one without an appearance.
    private func appearance(_ field: PdfAcroFormTree.Field, _ widget: PdfAcroFormTree.Widget) throws -> Int? {
        let flags = try file.integer(widget.dictionary["F"]) ?? 0
        if flags & (2 | 32) != 0 { return nil } // hidden or not shown
        let normal = try file.dictionary(widget.dictionary["AP"])?["N"]
        var needAppearances = false
        if case .boolean(true) = try file.resolve(tree.acroForm!["NeedAppearances"]) { needAppearances = true }
        if field.kind == .listBox && (normal == nil || needAppearances) {
            // A list box draws all its entries with the chosen ones (its value, one or an array) highlighted.
            var values: [String] = []
            switch try file.resolve(field.value) {
            case let .string(one): values = [PdfTextString.decode(one)]
            case let .array(many):
                values = try many.compactMap { item -> String? in
                    if case let .string(bytes) = try file.resolve(item) { return PdfTextString.decode(bytes) }
                    return nil
                }
            default: break
            }
            let options = try field.choiceOptions(file)
            let selected = Set(options.filter { values.contains($0.exportValue) }.map(\.text))
            let texts = options.map(\.text).joined(separator: "\n")
            let listFace = try faceFor(texts, field.name)
            if listFace != nil || PdfWinAnsi.canEncode(texts) {
                return try writeTextAppearance(field, widget, "", listFace, selected)
            }
        }
        if [.text, .comboBox, .listBox].contains(field.kind), normal == nil || needAppearances,
           case let .string(bytes) = try file.resolve(field.value) {
            var text = PdfTextString.decode(bytes)
            if let option = try field.choiceOptions(file).first(where: { $0.exportValue == text }) { text = option.text }
            let face = try faceFor(text, field.name)
            if face != nil || PdfWinAnsi.canEncode(text) { return try writeTextAppearance(field, widget, text, face) }
            warnings.append("PDF: the value of the field \"\(field.name)\" has characters Helvetica cannot show and no font of the options has them all; its own appearance is drawn.")
        }
        if case let .reference(stream)? = normal, try file.getStream(.reference(stream)) != nil { return stream }
        if let states = try file.dictionary(normal) {
            let state = try file.name(widget.dictionary["AS"]) ?? "Off"
            if case let .reference(chosen)? = states[state], try file.getStream(.reference(chosen)) != nil { return chosen }
        }
        return nil
    }

    /// The matrix that places a form XObject in the widget's rectangle (ISO 32000-1, 12.5.5): its bounding box,
    /// transformed by its own matrix, is scaled and moved onto the rectangle.
    private func placement(_ form: Int, _ widget: PdfAcroFormTree.Widget) throws -> String {
        var box: [Double] = [0, 0, 1, 1]
        var matrix: [Double] = [1, 0, 0, 1, 0, 0]
        if let own = ownForms[form] {
            box = own
        } else if let stream = try file.getStream(.reference(form)) {
            let b = try (file.array(stream.dictionary["BBox"]) ?? []).map { try file.number($0) ?? 0 }
            if b.count == 4 { box = b }
            let m = try (file.array(stream.dictionary["Matrix"]) ?? []).map { try file.number($0) ?? 0 }
            if m.count == 6 { matrix = m }
        }
        let corners = [(box[0], box[1]), (box[2], box[1]), (box[0], box[3]), (box[2], box[3])].map { point in
            (matrix[0] * point.0 + matrix[2] * point.1 + matrix[4], matrix[1] * point.0 + matrix[3] * point.1 + matrix[5])
        }
        let left = corners.map(\.0).min()!, right = corners.map(\.0).max()!
        let bottom = corners.map(\.1).min()!, top = corners.map(\.1).max()!
        let rect = try self.rect(widget.dictionary)
        let scaleX = right - left > 1e-9 ? (rect[2] - rect[0]) / (right - left) : 1
        let scaleY = top - bottom > 1e-9 ? (rect[3] - rect[1]) / (top - bottom) : 1
        return "\(Self.n6(scaleX)) 0 0 \(Self.n6(scaleY)) \(Self.n(rect[0] - left * scaleX)) \(Self.n(rect[1] - bottom * scaleY))"
    }

    private static func n6(_ value: Double) -> String {
        var text = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
        while text.contains(".") && (text.hasSuffix("0") || text.hasSuffix(".")) { text.removeLast() }
        return text
    }

    /// A new revision of a page: its content wrapped in q…Q with the drawing after it, the forms among its XObjects
    /// (its resources written into the page, also when inherited), the widgets left out of its annotations.
    private func rewritePage(_ page: PdfPageOperations.PageEntry, _ annotations: [PdfValue], _ drawing: String, _ forms: [(String, PdfValue)]) throws {
        let dictionary = try file.dictionary(try file.getObject(page.page))!
        let open = update.reserve()
        update.writeStreamObject(open, Array("q\n".utf8))
        let close = update.reserve()
        update.writeStreamObject(close, Array(drawing.utf8))
        var contents: [PdfValue] = [.reference(open)]
        if case let .reference(single)? = dictionary["Contents"], try file.getStream(.reference(single)) != nil {
            contents.append(.reference(single))
        } else if let array = try file.array(dictionary["Contents"]) {
            contents.append(contentsOf: array)
        }
        contents.append(.reference(close))
        var entries = try file.dictionary(dictionary["Resources"] ?? page.inherited["Resources"])?.entries ?? [:]
        var xobjects = try file.dictionary(entries["XObject"])?.entries ?? [:]
        for (name, form) in forms { xobjects[name] = form }
        entries["XObject"] = .dictionary(PdfDictionary(xobjects))
        change(page.page, "Contents", .array(contents))
        change(page.page, "Resources", .dictionary(PdfDictionary(entries)))
        change(page.page, "Annots", annotations.isEmpty ? nil : .array(annotations))
    }

    // MARK: The update

    /// The XFA form would win over the filled fields in viewers that know it: it is removed and reported.
    private func dropXfa() {
        guard tree.acroForm!["XFA"] != nil else { return }
        try? changeForm("XFA", nil)
        warnings.append("PDF: the XFA form is removed, so viewers show the AcroForm fields.")
    }

    /// A change of the AcroForm: in its own object, or in the catalog when it stands there directly.
    private func changeForm(_ key: String, _ value: PdfValue?) throws {
        let catalog = try file.dictionary(file.trailer["Root"])!
        if case let .reference(form)? = catalog["AcroForm"] {
            change(form, key, value)
            return
        }
        // A form in the catalog itself: its entries collect the changes and the catalog gets the whole form anew.
        var entries = inlineForm ?? tree.acroForm!.entries
        entries[key] = value
        inlineForm = entries
        guard case let .reference(root)? = file.trailer["Root"] else { return }
        change(root, "AcroForm", .dictionary(PdfDictionary(entries)))
    }

    private func change(_ number: Int, _ key: String, _ value: PdfValue?) {
        changes[number, default: [:]][key] = .some(value)
    }

    private func complete() throws -> [UInt8] {
        // Nothing to change (no value filled, nothing flattened): the file as it is, without an empty revision.
        if changes.isEmpty && embeddedOrder.isEmpty { return original }
        // The signed bytes stay, but the update changes what the signature covered: said here, not found in a viewer.
        let catalog = try file.dictionary(file.trailer["Root"])
        if try file.dictionary(catalog?["Perms"])?["DocMDP"] != nil
            || tree.fields.contains(where: { $0.kind == .signature && $0.value != nil }) {
            warnings.append(flattening
                ? "PDF: the file is signed or certified; flattening changes its pages, so viewers will report the signature as broken."
                : "PDF: the file is signed or certified; the filled values are changes after the signature, which viewers report and a certification or a field lock may forbid.")
        }
        for font in embeddedOrder { try PdfTrueTypeFontManager.write(update, font) }
        // The update writes revisions with generation 0 and refers to objects as generation 0, as Reglet parses them; a
        // form whose objects have another generation may then be read differently by strict readers.
        if let other = changes.keys.sorted().first(where: { file.generationOf($0) != 0 }) {
            warnings.append("PDF: object \(other) of the form has generation \(file.generationOf(other)); the update writes generation 0, which strict readers may not match.")
        }
        for number in changes.keys.sorted() {
            guard let original = try file.dictionary(try file.getObject(number)) else {
                throw RegletError.validation("PDF: object \(number) is not a dictionary.")
            }
            var entries = original.entries
            for (key, value) in changes[number]! { entries[key] = value }
            update.writeObject(number) { PdfPageOperations.writeValue($0, .dictionary(PdfDictionary(entries))) }
        }
        return try update.complete()
    }
}

private extension String {
    func leftPadding(to length: Int) -> String { count >= length ? self : String(repeating: "0", count: length - count) + self }
}
