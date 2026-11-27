import Foundation

/// Accepts and rejects tracked changes (ADR-0027). The model is immutable, so every call returns a new
/// document; the markers of the changes touched are gone, the content they marked is kept or removed.
/// Only the text of the body is changed (the writers write tracked changes there only). A paragraph
/// left empty by a deletion across paragraphs is not merged with its neighbour.
public enum DocumentRevisions {
    /// Accepts every tracked change: insertions stay, deleted text is removed.
    public static func acceptAll(_ document: PortableDocument) throws -> PortableDocument {
        try apply(document, accept: true, ids: nil, restyle: nil)
    }

    /// Rejects every tracked change: insertions are removed, deleted text stays.
    public static func rejectAll(_ document: PortableDocument) throws -> PortableDocument {
        try apply(document, accept: false, ids: nil, restyle: nil)
    }

    /// Accepts the tracked change with this id; the document is returned unchanged if there is none.
    public static func accept(_ document: PortableDocument, id: Int) throws -> PortableDocument {
        try apply(document, accept: true, ids: [id], restyle: nil)
    }

    /// Rejects the tracked change with this id; the document is returned unchanged if there is none.
    public static func reject(_ document: PortableDocument, id: Int) throws -> PortableDocument {
        try apply(document, accept: false, ids: [id], restyle: nil)
    }

    /// Marks every tracked change in the text of the body: `restyle` gets each run inside a change together
    /// with the innermost change that covers it; the markers are removed (the markup mode of the PDF).
    package static func markup(
        _ document: PortableDocument, _ restyle: @escaping (TextRun, TrackedChange) throws -> TextRun
    ) throws -> PortableDocument {
        try apply(document, accept: true, ids: nil, restyle: restyle)
    }

    private static func apply(
        _ document: PortableDocument, accept: Bool, ids: Set<Int>?,
        restyle: ((TextRun, TrackedChange) throws -> TextRun)?
    ) throws -> PortableDocument {
        // Open ranges of selected changes whose content is removed, and whose content stays.
        var removing = Set<Int>()
        var keeping = Set<Int>()
        // Markers inside removed content: their counterpart is dropped too.
        var droppedChanges = Set<Int>()
        var droppedComments = Set<Int>()
        // Markup mode: the open changes, innermost last.
        var marking: [TrackedChange] = []

        func inlines(_ items: [Inline]) throws -> [Inline] {
            var result: [Inline] = []
            for item in items {
                if let start = item as? TrackedChange {
                    if restyle != nil {
                        marking.append(start)
                    } else if ids == nil || ids!.contains(start.id) {
                        // Accepting a deletion or rejecting an insertion removes the content.
                        if (start.kind == .deletion) == accept { removing.insert(start.id) } else { keeping.insert(start.id) }
                    } else if !removing.isEmpty {
                        droppedChanges.insert(start.id)
                    } else {
                        result.append(item)
                    }
                } else if let end = item as? TrackedChangeEnd {
                    if restyle != nil {
                        marking.removeAll { $0.id == end.id }
                    } else if removing.remove(end.id) != nil || keeping.remove(end.id) != nil {
                        // marker of a selected change
                    } else if droppedChanges.remove(end.id) != nil {
                        // marker inside removed content
                    } else {
                        result.append(item)
                    }
                } else if let comment = item as? Comment, !removing.isEmpty {
                    droppedComments.insert(comment.id)
                } else if let end = item as? CommentEnd, droppedComments.remove(end.id) != nil {
                    // end of a comment that went with the removed content
                } else if !removing.isEmpty {
                    // removed content
                } else if let link = item as? Hyperlink {
                    let inner = try inlines(link.inlines)
                    result.append(inner.count == link.inlines.count && zip(inner, link.inlines).allSatisfy { $0 === $1 }
                        ? link : try Hyperlink(target: link.target, inlines: inner))
                } else if let run = item as? TextRun, let restyle, let change = marking.last {
                    result.append(try restyle(run, change))
                } else {
                    result.append(item)
                }
            }
            return result
        }

        // The body only: a band is neither read nor written with tracked changes.
        return try ModelRewriter.rewrite(document, includeBands: false) { try inlines($0) }
    }
}
