/// Text in a cell with runs of their own font, such as a bold label followed by normal text.
public struct RichText: Hashable, Sendable, CustomStringConvertible {
    /// The runs, at least one.
    public let runs: [RichTextRun]

    /// Creates rich text from runs.
    /// - Throws: `RegletError.invalidArgument` when there is no run.
    public init(_ runs: [RichTextRun]) throws {
        guard !runs.isEmpty else { throw RegletError.invalidArgument("Rich text needs at least one run.") }
        self.runs = runs
    }

    /// The plain text of all runs.
    public var description: String { runs.map(\.text).joined() }
}

/// A run of rich text.
public struct RichTextRun: Hashable, Sendable {
    public var text: String
    /// The run's font; nil keeps the cell's.
    public var font: CellFont?

    public init(_ text: String, font: CellFont? = nil) {
        self.text = text
        self.font = font
    }
}
