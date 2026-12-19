import Foundation

/// The kind of a `FormField` (ADR-0024).
public enum FormFieldKind: Int, Sendable {
    /// A text entry (single line, or several lines with `FormField.multiline`).
    case text
    /// A box that is checked or not.
    case checkBox
    /// A choice of one entry from `FormField.options`.
    case dropDown
    /// One button of a group of radio buttons; the buttons of a group share the name.
    case radioButton
}

/// A fillable form field (ADR-0024), placed in the text flow like a shape and also allowed in table
/// cells. PDF writes an AcroForm widget, DOCX a content control, ODT a form control.
public final class FormField: Block {
    public let kind: FormFieldKind
    /// The field name.
    public let name: String
    public let width: Length
    public let height: Length
    /// The entries of a drop-down; nil for another kind.
    public let options: [String]?
    /// The text of a text field or the selected entry of a drop-down (one of `options`).
    public let value: String?
    /// Whether a check box or radio button is checked.
    public let isChecked: Bool
    /// The value the group takes when this radio button is chosen (required for a radio button; the
    /// values of one group differ). Ignored by the other kinds.
    public let exportValue: String?
    /// Whether a text field takes several lines.
    public let multiline: Bool
    /// The most characters a text field takes; nil for no limit.
    public let maxLength: Int?
    /// Whether the user may change the field.
    public let readOnly: Bool
    /// Whether the field must be filled in before the form is submitted.
    public let required: Bool
    /// The font size of the text; 10 pt when nil.
    public let fontSize: Length?
    /// The name a screen reader or tooltip shows (the PDF entry `TU`).
    public let toolTip: String?
    /// The text a text or choice field shows while it is empty, such as Word's "[Phone]" or "Click here to enter text."
    /// (DOCX `w:showingPlcHdr`, the HTML `placeholder`, drawn grey in the PDF). It is not a value. ODT and RTF form fields
    /// have none. Nil for none.
    public let placeholder: String?

    /// Creates a form field.
    /// - Parameters:
    ///   - name: The field name; unique in the document (radio buttons of one group share it). It
    ///     must not be empty or contain a period.
    ///   - width: 150 pt for text and drop-down, 12 pt for a check box or radio button when nil.
    ///   - height: 20 pt for text and drop-down, 12 pt for a check box or radio button when nil.
    ///   - options: The entries of a drop-down (at least one, no empty entry); nil for another kind.
    /// - Throws: `RegletError.invalidArgument` if the name is empty or has a period, options are
    ///   missing for a drop-down or given for another kind, an entry is empty, a size is not
    ///   positive, the value is not one of the options or `maxLength` is below 1.
    public init(
        _ kind: FormFieldKind, name: String, width: Length? = nil, height: Length? = nil, options: [String]? = nil,
        value: String? = nil, isChecked: Bool = false, exportValue: String? = nil, multiline: Bool = false,
        maxLength: Int? = nil, readOnly: Bool = false, required: Bool = false, fontSize: Length? = nil,
        toolTip: String? = nil, placeholder: String? = nil
    ) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("A field name must not be empty.")
        }
        guard !name.contains(".") else {
            throw RegletError.invalidArgument("A field name must not contain a period.")
        }
        let small = kind == .checkBox || kind == .radioButton
        let width = try width ?? Length(points: small ? 12 : 150)
        let height = try height ?? Length(points: small ? 12 : 20)
        guard width.points > 0, height.points > 0 else {
            throw RegletError.invalidArgument("A form field needs a positive size.")
        }
        guard (options != nil) == (kind == .dropDown) else {
            throw RegletError.invalidArgument("Only a drop-down has options, and a drop-down needs them.")
        }
        if let options, options.isEmpty || options.contains(where: { $0.isEmpty }) {
            throw RegletError.invalidArgument("A drop-down needs at least one entry and no entry may be empty.")
        }
        if let value, let options, !options.contains(value) {
            throw RegletError.invalidArgument("The value must be one of the options.")
        }
        if let maxLength, maxLength < 1 {
            throw RegletError.invalidArgument("MaxLength must be at least 1.")
        }
        self.kind = kind
        self.name = name
        self.width = width
        self.height = height
        self.options = options
        self.value = value
        self.isChecked = isChecked
        self.exportValue = exportValue
        self.multiline = multiline
        self.maxLength = maxLength
        self.readOnly = readOnly
        self.required = required
        self.fontSize = fontSize
        self.toolTip = toolTip
        self.placeholder = placeholder
        super.init()
    }
}
