/// What an `AlignmentTab` is measured from.
public enum AlignmentTabRelativeTo: CaseIterable, Sendable {
    /// The page margins: right is the right margin, center the middle of the text area.
    case margin
    /// The paragraph indents: right is the right indent, center the middle between the indents.
    case indent
}

/// An alignment tab (`w:ptab`): the text after it is aligned left, centered or right in the text
/// area, whatever the tab stops of the paragraph are. DOCX writes and reads it as it is. ODT and PDF
/// have no such tab; they write a normal tab and a tab stop at the position it stands for. That works
/// for paragraphs in the body, in headers, footers and lists; in a table cell or a text box it is a
/// plain tab.
public final class AlignmentTab: Inline {
    /// Where the text after the tab sits.
    public let alignment: TabStopAlignment
    /// The leader before the text.
    public let leader: TabStopLeader
    /// What the position is measured from.
    public let relativeTo: AlignmentTabRelativeTo

    /// Creates an alignment tab.
    /// - Throws: `RegletError.invalidArgument` if the alignment is not left, center or right.
    public init(
        alignment: TabStopAlignment,
        leader: TabStopLeader = .none,
        relativeTo: AlignmentTabRelativeTo = .margin
    ) throws {
        guard alignment != .decimal else {
            throw RegletError.invalidArgument("An alignment tab is left, center or right.")
        }
        self.alignment = alignment
        self.leader = leader
        self.relativeTo = relativeTo
    }
}
