import Foundation
import RegletCore

/// The values the PDF resolves fields with: document properties and variables
/// from the metadata, and the page of every bookmark from the previous layout
/// pass (for PAGEREF). A layout pass records the bookmark pages it places into
/// `collectedBookmarkPages`.
final class PdfFieldContext {
    private let metadata: DocumentMetadata
    private let bookmarkPages: [String: Int]?
    private let bandBookmarks: Set<String>
    let context: FieldContext

    /// The anchors of the captions and index marks; nil for a header or footer.
    var lists: PdfListMarks?

    /// Bookmark pages recorded by the current pass (nil when not collecting).
    var collectedBookmarkPages: [String: Int]?

    init(
        _ metadata: DocumentMetadata, _ bookmarkPages: [String: Int]?,
        _ collectedBookmarkPages: [String: Int]?, bandBookmarks: [String] = []
    ) {
        self.bandBookmarks = Set(bandBookmarks)
        self.metadata = metadata
        self.context = FieldContext.fromMetadata(metadata)
        self.bookmarkPages = bookmarkPages
        self.collectedBookmarkPages = collectedBookmarkPages
    }

    /// Whether the bookmark of that name is only in a header or a footer. The PDF records a destination on the first page
    /// for it; the flag is only used for a page reference that still cannot be resolved.
    func isBandBookmark(_ name: String) -> Bool { bandBookmarks.contains(name) }

    /// Whether a previous pass determined the bookmark pages.
    var hasBookmarkPages: Bool { bookmarkPages != nil }

    /// Records the page of a bookmark; the first occurrence wins.
    func recordBookmark(_ name: String, _ page: Int) {
        if collectedBookmarkPages != nil, collectedBookmarkPages![name] == nil {
            collectedBookmarkPages![name] = page
        }
    }

    /// The displayed page number of a bookmark, or nil if it is unknown.
    func bookmarkPage(_ name: String) -> Int? { bookmarkPages?[name] }

    /// The value of a document property (built-in names Word uses for
    /// DOCPROPERTY, otherwise a custom property). Names are case-insensitive.
    func documentProperty(_ name: String) -> String? {
        let builtIn: String?
        switch name.uppercased() {
        case "TITLE": builtIn = metadata.title
        case "SUBJECT": builtIn = metadata.subject
        case "AUTHOR": builtIn = metadata.author
        case "KEYWORDS":
            builtIn = (metadata.keywords?.isEmpty == false) ? metadata.keywords!.joined(separator: ", ") : nil
        case "CREATETIME":
            builtIn = metadata.created.map { Self.formatDate($0) }
        default: builtIn = nil
        }
        return builtIn ?? Self.lookup(metadata.customProperties, name)
    }

    /// The value of a document variable (case-insensitive), or nil.
    func documentVariable(_ name: String) -> String? {
        Self.lookup(metadata.variables, name)
    }

    private static func lookup(_ values: [String: String]?, _ name: String) -> String? {
        guard let values else { return nil }
        if let exact = values[name] { return exact }
        for (key, value) in values where key.caseInsensitiveCompare(name) == .orderedSame {
            return value
        }
        return nil
    }

    /// Formats a date as `yyyy-MM-dd` in UTC. A `DateFormatter` is created per
    /// call because it is not thread-safe; the writers are documented as safe
    /// for parallel use. `.NET` formats a `DateTimeOffset` in its own offset;
    /// Swift's `Date` carries no offset, so UTC is the deterministic analogue.
    private static func formatDate(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
}
