import Foundation

/// A review comment, anchored in the text. The comment starts here; a ``CommentEnd`` with the same ``id``
/// ends the commented range. Without an end the comment is a point. A reply is a comment in ``replies``;
/// it has no anchor of its own. The body is plain text (ADR-0026).
public final class Comment: Inline {
    /// The id that ties the comment to its ``CommentEnd``; unique within the document.
    public let id: Int
    /// The author's name.
    public let author: String
    /// The author's initials (default: none).
    public let initials: String?
    /// When the comment was written (default: unknown).
    public let date: Date?
    /// The paragraphs of the comment text.
    public let paragraphs: [String]
    /// Whether the comment is marked as done (resolved).
    public let resolved: Bool
    /// The replies, oldest first. A reply has no replies of its own, and the ids of all replies must differ.
    public let replies: [Comment]

    /// Creates a comment with several paragraphs of text.
    /// - Throws: `RegletError.invalidArgument` if the id is negative, the author is empty, there is no
    ///   paragraph, a reply has replies, or an id is used twice.
    public init(
        id: Int, author: String, paragraphs: [String],
        initials: String? = nil, date: Date? = nil, resolved: Bool = false, replies: [Comment] = []
    ) throws {
        guard id >= 0 else { throw RegletError.invalidArgument("The comment id must not be negative.") }
        guard !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The comment author must not be empty.")
        }
        guard !paragraphs.isEmpty else {
            throw RegletError.invalidArgument("A comment needs at least one paragraph.")
        }
        guard replies.allSatisfy({ $0.replies.isEmpty }) else {
            throw RegletError.invalidArgument("A reply cannot have replies.")
        }
        let ids = replies.map(\.id) + [id]
        guard Set(ids).count == ids.count else {
            throw RegletError.invalidArgument("Comment ids must be unique.")
        }
        self.id = id
        self.author = author
        self.paragraphs = paragraphs
        self.initials = initials
        self.date = date
        self.resolved = resolved
        self.replies = replies
    }

    /// Creates a comment with a single paragraph of text.
    public convenience init(
        id: Int, author: String, text: String,
        initials: String? = nil, date: Date? = nil, resolved: Bool = false, replies: [Comment] = []
    ) throws {
        try self.init(id: id, author: author, paragraphs: [text], initials: initials, date: date, resolved: resolved, replies: replies)
    }
}

/// The end of a commented range. A ``Comment`` marks the start; the text between the two is what the
/// comment refers to. Without an end the comment is a point in the text.
public final class CommentEnd: Inline {
    /// The id of the comment that starts the range.
    public let id: Int

    /// - Throws: `RegletError.invalidArgument` if the id is negative.
    public init(id: Int) throws {
        guard id >= 0 else { throw RegletError.invalidArgument("The comment id must not be negative.") }
        self.id = id
    }
}
