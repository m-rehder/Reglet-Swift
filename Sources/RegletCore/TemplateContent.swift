/// Kind of content that is bound to a template placeholder. The kind decides
/// whether the placeholder is replaced within the surrounding paragraph
/// (inline) or receives its own area (block).
public enum TemplateContentKind: CaseIterable, Sendable {
    /// Inline content such as text or a page number field; the surrounding
    /// paragraph remains.
    case inline
    /// Block content such as paragraphs, headings, lists, tables, images or
    /// page breaks.
    case block
}

/// Format-neutral content that is bound to a template placeholder when
/// writing. Content is either `inline` (within a paragraph) or `block` (its
/// own paragraph area); the respective other collection is empty.
public struct TemplateContent: @unchecked Sendable {
    /// The kind of content.
    public let kind: TemplateContentKind
    /// The inline content for `.inline`, otherwise empty.
    public let inlines: [Inline]
    /// The block content for `.block`, otherwise empty.
    public let blocks: [Block]

    private init(kind: TemplateContentKind, inlines: [Inline], blocks: [Block]) {
        self.kind = kind
        self.inlines = inlines
        self.blocks = blocks
    }

    /// Creates inline content from exactly one element.
    public static func fromInline(_ inline: Inline) -> TemplateContent {
        TemplateContent(kind: .inline, inlines: [inline], blocks: [])
    }

    /// Creates inline content from several elements (also empty).
    public static func fromInlines(_ inlines: [Inline]) -> TemplateContent {
        TemplateContent(kind: .inline, inlines: inlines, blocks: [])
    }

    /// Creates block content from exactly one element.
    public static func fromBlock(_ block: Block) -> TemplateContent {
        TemplateContent(kind: .block, inlines: [], blocks: [block])
    }

    /// Creates block content from several elements (also empty).
    public static func fromBlocks(_ blocks: [Block]) -> TemplateContent {
        TemplateContent(kind: .block, inlines: [], blocks: blocks)
    }
}
