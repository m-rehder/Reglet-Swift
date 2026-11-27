/// What follows the number or the bullet of a list item before the text.
public enum ListSuffix: CaseIterable, Sendable {
    /// A tab to the text indent (the default).
    case tab
    /// A single space.
    case space
    /// Nothing: the text follows the marker directly.
    case nothing
}
