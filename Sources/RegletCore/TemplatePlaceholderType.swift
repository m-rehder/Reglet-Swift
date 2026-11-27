/// The type of a template placeholder (`DocumentTemplate.declare`). A typed placeholder only accepts
/// content of that type.
public enum TemplatePlaceholderType: CaseIterable, Sendable {
    /// Plain text.
    case text
    /// A date as text in the form `yyyy-MM-dd`, or a date field.
    case date
    /// A number as text with `.` as the decimal separator.
    case number
    /// A single image block.
    case image
    /// A single field (page number, document property and so on).
    case field
}
