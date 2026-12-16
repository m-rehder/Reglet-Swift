/// Common base type for all block elements of a section: paragraph, heading,
/// list, table, image and page break.
public class Block {
    init() {}
}

/// A manual page break.
public final class PageBreak: Block {
    public override init() {}
}

/// A paragraph with inline content and paragraph style.
public final class Paragraph: Block {
    /// The inline content of the paragraph.
    public let inlines: [Inline]
    /// Paragraph style.
    public let style: ParagraphStyle
    /// The formatting the paragraph inherited from its named style when it was read, without its
    /// direct formatting (ADR-0011); nil for a built paragraph.
    package let sourceStyleBase: ParagraphStyle?

    /// Creates a paragraph with exactly one inline element.
    public init(_ inline: Inline) {
        self.inlines = [inline]
        self.style = .default
        self.sourceStyleBase = nil
    }

    /// Creates a paragraph with several inline elements.
    public init(inlines: [Inline]) {
        self.inlines = inlines
        self.style = .default
        self.sourceStyleBase = nil
    }

    /// Creates a paragraph with exactly one inline element and style.
    public convenience init(_ inline: Inline, style: ParagraphStyle) {
        self.init(inlines: [inline], style: style)
    }

    /// Creates a paragraph with inline content and style.
    public init(inlines: [Inline], style: ParagraphStyle) {
        self.inlines = inlines
        self.style = style
        self.sourceStyleBase = nil
    }

    /// Creates a read paragraph that remembers the formatting of its named style.
    package init(inlines: [Inline], style: ParagraphStyle, sourceStyleBase: ParagraphStyle?) {
        self.inlines = inlines
        self.style = style
        self.sourceStyleBase = sourceStyleBase
    }
}

/// A heading of level 1 to 6. Internally it is mapped to a paragraph style
/// (`Heading1` to `Heading6`).
public final class Heading: Block {
    /// The heading level.
    public let level: HeadingLevel
    /// The inline content of the heading.
    public let inlines: [Inline]
    /// Paragraph style; by default `Heading1` to `Heading6`.
    public let style: ParagraphStyle

    /// Creates a heading with exactly one inline element.
    public convenience init(_ level: HeadingLevel, _ inline: Inline) {
        self.init(level, inlines: [inline])
    }

    /// Creates a heading with several inline elements.
    public init(_ level: HeadingLevel, inlines: [Inline]) {
        self.level = level
        self.inlines = inlines
        self.style = .default.with(styleName: Heading.styleName(for: level))
    }

    /// Creates a heading with inline content and style.
    public init(_ level: HeadingLevel, inlines: [Inline], style: ParagraphStyle) {
        self.level = level
        self.inlines = inlines
        self.style = style
    }

    /// Returns the internal paragraph style name for a level.
    public static func styleName(for level: HeadingLevel) -> String {
        "Heading\(level.rawValue)"
    }
}

/// An ordered or unordered list that uses a numbering definition of the document.
public final class ListBlock: Block {
    /// Maximum supported nesting depth.
    public static let maxNestingLevel = NumberingDefinition.maxLevels

    /// Name of the numbering definition the list uses (`PortableDocument.numbering`); later
    /// lists with the same name continue.
    public let numberingName: String
    /// The entries of the list.
    public let items: [ListItem]
    /// Minimum nesting depth (1 = top level). A list in a list item sits in DOCX and PDF at
    /// least one level deeper than the surrounding list; ODT represents the level solely via
    /// the nesting. The depth selects the level of the numbering definition.
    public let nestingLevel: Int

    /// Creates a list.
    /// - Throws: `RegletError.validation` if the numbering name is not a valid NCName,
    ///   `RegletError.invalidArgument` if the nesting depth is invalid.
    public init(numberingName: String, items: [ListItem], nestingLevel: Int = 1) throws {
        guard NumberingDefinition.isNcName(numberingName) else {
            throw RegletError.validation("The numbering name must be a valid NCName.")
        }
        guard (1...ListBlock.maxNestingLevel).contains(nestingLevel) else {
            throw RegletError.invalidArgument(
                "Nesting depth must be between 1 and \(ListBlock.maxNestingLevel).")
        }
        self.numberingName = numberingName
        self.items = items
        self.nestingLevel = nestingLevel
    }
}

/// An item of a list. The indents of its paragraphs are relative to the list level's: a paragraph's
/// `ParagraphStyle.leftIndent` adds to the level's `NumberingLevel.leftIndent`, and the first paragraph's
/// `ParagraphStyle.firstLineIndent`, where set, replaces the level's `NumberingLevel.firstLineIndent`. The DOCX, RTF,
/// ODT and PDF writers all lay an item out so (up to 1.15 the DOCX writer took a numbered paragraph's own left indent
/// as the whole indent).
public final class ListItem {
    /// The blocks of the item.
    public let blocks: [Block]

    /// Creates a list item with exactly one block.
    public init(_ block: Block) {
        self.blocks = [block]
    }

    /// Creates a list item with several blocks.
    public init(blocks: [Block]) {
        self.blocks = blocks
    }
}