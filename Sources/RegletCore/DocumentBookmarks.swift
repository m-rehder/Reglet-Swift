/// Edits a document at a bookmark: replaces the content of a bookmark range or inserts blocks after
/// the block that holds the bookmark. The model is immutable, so each call returns a new document.
/// The body, list items and table cells are searched; headers, footers and notes are not.
public enum DocumentBookmarks {
    /// Replaces what lies between a `Bookmark` and its `BookmarkEnd` with `content`; a bookmark
    /// without an end gets the content right after it.
    /// - Throws: `invalidArgument` if no paragraph or heading holds the bookmark; `validation` if
    ///   the range ends in another paragraph.
    public static func replaceContent(
        in document: PortableDocument, bookmark name: String, with content: [Inline]
    ) throws -> PortableDocument {
        try requireName(name)
        let isRange = BookmarkScan.collect(document).rangeNames.contains(name)
        var found = false
        let result = try ModelRewriter.rewrite(document, includeBands: false) { inlines in
            guard let start = inlines.firstIndex(where: { ($0 as? Bookmark)?.name == name }) else { return inlines }
            found = true
            let end = inlines[(start + 1)...].firstIndex { ($0 as? BookmarkEnd)?.name == name }
            if end == nil && isRange {
                throw RegletError.validation(
                    "The bookmark '\(name)' ends in another paragraph or in a hyperlink; its content cannot be replaced.")
            }
            return Array(inlines[...start]) + content + Array(inlines[(end ?? start + 1)...])
        }
        guard found else { throw missing(name) }
        return result
    }

    /// Inserts `blocks` right after the block that holds the bookmark.
    /// - Throws: `invalidArgument` if no block holds the bookmark.
    public static func insertBlocks(
        _ blocks: [Block], after name: String, in document: PortableDocument
    ) throws -> PortableDocument {
        try requireName(name)
        var found = false
        let result = try ModelRewriter.rewrite(document, includeBands: false, blockList: { list in
            guard let index = list.firstIndex(where: { block in
                let inlines = (block as? Paragraph)?.inlines ?? (block as? Heading)?.inlines ?? []
                return inlines.contains { ($0 as? Bookmark)?.name == name }
            }) else { return list }
            found = true
            return Array(list[...index]) + blocks + Array(list[(index + 1)...])
        }, { $0 })
        guard found else { throw missing(name) }
        return result
    }

    private static func requireName(_ name: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The bookmark name must not be empty.")
        }
    }

    private static func missing(_ name: String) -> RegletError {
        .invalidArgument("No block holds the bookmark '\(name)'.")
    }
}
