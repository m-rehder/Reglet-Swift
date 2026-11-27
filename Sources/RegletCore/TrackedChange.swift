import Foundation

/// What a tracked change did to the text between its markers (ADR-0027).
public enum TrackedChangeKind: CaseIterable, Sendable {
    /// The text was inserted.
    case insertion
    /// The text was deleted; it is still in the document until the change is accepted.
    case deletion
}

/// The start of a tracked change (ADR-0027). The inlines up to the ``TrackedChangeEnd`` with the same ``id``
/// were inserted or deleted by ``author``; the range may run across paragraphs.
public final class TrackedChange: Inline {
    /// The id that ties the start to its ``TrackedChangeEnd``; unique among the tracked changes of the document.
    public let id: Int
    /// Whether the text was inserted or deleted.
    public let kind: TrackedChangeKind
    /// The author's name.
    public let author: String
    /// When the change was made (default: unknown).
    public let date: Date?

    /// Creates the start of a tracked change.
    /// - Throws: `RegletError.invalidArgument` if the id is negative or the author is empty.
    public init(id: Int, kind: TrackedChangeKind, author: String, date: Date? = nil) throws {
        guard id >= 0 else { throw RegletError.invalidArgument("The tracked change id must not be negative.") }
        guard !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The author of a tracked change must not be empty.")
        }
        self.id = id
        self.kind = kind
        self.author = author
        self.date = date
    }
}

/// The end of a tracked change; the ``TrackedChange`` with the same id marks the start (ADR-0027).
public final class TrackedChangeEnd: Inline {
    /// The id of the change that starts the range.
    public let id: Int

    /// Creates the end of a tracked change.
    /// - Throws: `RegletError.invalidArgument` if the id is negative.
    public init(id: Int) throws {
        guard id >= 0 else { throw RegletError.invalidArgument("The tracked change id must not be negative.") }
        self.id = id
    }
}
