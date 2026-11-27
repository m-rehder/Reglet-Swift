/// A hyperlink with target and visible text. The target is a URL (http,
/// https, mailto or a file path).
public final class Hyperlink: Inline {
    /// The target (URL or path).
    public let target: String
    /// The visible content of the hyperlink.
    public let inlines: [Inline]

    /// Creates a hyperlink with plain text.
    /// - Throws: `RegletError.invalidArgument` if the target is empty or a script (`javascript:`,
    ///   `vbscript:`, `data:`).
    public convenience init(target: String, text: String) throws {
        try self.init(target: target, inlines: [TextRun(text: text)])
    }

    /// Creates a hyperlink with several inline elements.
    /// - Throws: `RegletError.invalidArgument` if the target is empty or a script (`javascript:`,
    ///   `vbscript:`, `data:`).
    public init(target: String, inlines: [Inline]) throws {
        guard !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The hyperlink target must not be empty.")
        }
        guard !ReaderGuard.isScriptLinkTarget(target) else {
            throw RegletError.invalidArgument("A link target must not be a script (javascript:, vbscript:, data:).")
        }
        self.target = target
        self.inlines = inlines
    }
}

/// A named target (bookmark) at a position in the text. DOCX and ODT write a
/// zero-width bookmark; PDF records a named destination.
public final class Bookmark: Inline {
    /// The bookmark name (unique within the document).
    public let name: String

    /// Creates a bookmark.
    /// - Throws: `RegletError.invalidArgument` if the name is empty.
    public init(name: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The bookmark name must not be empty.")
        }
        self.name = name
    }
}

/// The end of a named bookmark range.
public final class BookmarkEnd: Inline {
    public let name: String

    public init(name: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The bookmark name must not be empty.")
        }
        self.name = name
    }
}

/// Kind of a note.
public enum NoteKind: CaseIterable, Sendable {
    /// Footnote at the bottom of the page.
    case footnote
    /// Endnote at the end of the document.
    case endnote
}

/// A footnote or endnote reference in the text. The writers place the
/// reference marker and the note content (for example at the bottom of the
/// page).
public final class Footnote: Inline {
    /// Footnote or endnote (default: footnote).
    public let kind: NoteKind
    /// The blocks of the note content.
    public let blocks: [Block]
    /// The note id in the source package when the note was read from DOCX. The writer keeps it
    /// when it is unique, so a preserved block that references the note stays valid.
    package var sourceId: Int?

    /// Creates a footnote with exactly one block.
    public init(_ block: Block) {
        self.kind = .footnote
        self.blocks = [block]
    }

    /// Creates a footnote with several blocks.
    public init(blocks: [Block], kind: NoteKind = .footnote) {
        self.kind = kind
        self.blocks = blocks
    }
}

/// An image in the line of a paragraph (Word's `wp:inline`): it stands on the baseline like a large
/// character and follows the paragraph's alignment. The line is as high as the font's line gap, the
/// image and the font's descent. Size, crop and alternative text come from `image`; its wrap and
/// float settings do not apply.
public final class InlineImage: Inline {
    /// The image: bytes, size, crop and alternative text.
    public let image: ImageBlock

    /// Creates an inline image from an image.
    public init(_ image: ImageBlock) {
        self.image = image
    }

    /// Creates an inline image from bytes and media type, with an optional size (nil keeps the image's own).
    public convenience init(_ data: [UInt8], mediaType: ImageMediaType, width: Length? = nil, height: Length? = nil) throws {
        self.init(try ImageBlock(data, mediaType: mediaType, width: width, height: height))
    }

    /// The images in a run of inlines, also inside hyperlinks.
    package static func images(in inlines: [Inline]) -> [ImageBlock] {
        inlines.flatMap { inline -> [ImageBlock] in
            if let picture = inline as? InlineImage { return [picture.image] }
            if let link = inline as? Hyperlink { return images(in: link.inlines) }
            return []
        }
    }
}
