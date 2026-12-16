/// A column break (switch to the next column of a multi-column section).
public final class ColumnBreak: Block {
    public override init() {}
}

/// A table of contents. The entries are the headings of the document up to
/// `maxLevel`; DOCX and ODT write a field so the application can fill in the
/// page numbers, PDF renders the entries statically.
public final class TableOfContents: Block {
    /// Optional title above the entries.
    public let title: String?
    /// Deepest heading level that appears (1–6; default 3).
    public let maxLevel: Int
    /// The entries as the source document showed them (the field's last result: entry text, page numbers, links to
    /// the headings). Nil: a writer makes the entries from the headings.
    public let entries: [Paragraph]?

    /// Creates a table of contents.
    /// - Throws: `RegletError.invalidArgument` if the level is outside 1–6.
    public init(title: String? = nil, maxLevel: Int = 3, entries: [Paragraph]? = nil) throws {
        guard (1...6).contains(maxLevel) else {
            throw RegletError.invalidArgument("Heading level must be between 1 and 6.")
        }
        self.title = title
        self.maxLevel = maxLevel
        self.entries = entries
    }
}
