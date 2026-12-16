/// Horizontal alignment of a paragraph.
public enum TextAlignment: CaseIterable, Sendable {
    /// Left-aligned (default).
    case left
    /// Centered.
    case center
    /// Right-aligned.
    case right
    /// Justified.
    case justify
}

/// Vertical position of a text run (superscript or subscript).
public enum TextBaseline: CaseIterable, Sendable {
    /// Normal baseline.
    case normal
    /// Superscript.
    case superscript
    /// Subscript.
    case `subscript`
}

/// Strikethrough of a text run.
public enum TextStrikethrough: CaseIterable, Sendable {
    /// No strikethrough.
    case none
    /// Single strikethrough.
    case single
    /// Double strikethrough.
    case double
}

/// Underline style of a text run.
public enum TextUnderlineStyle: CaseIterable, Sendable {
    /// No underline.
    case none
    /// Single solid line.
    case single
    /// Double line.
    case double
    /// Dotted line.
    case dotted
    /// Dashed line.
    case dashed
    /// Wavy line.
    case wave
}

/// Kind of a list.
public enum ListKind: CaseIterable, Sendable {
    /// Bullet list (unordered).
    case bullet
    /// Numbered list (ordered).
    case number
}

/// Number format of a numbered list.
public enum ListNumberFormat: CaseIterable, Sendable {
    /// Arabic numerals: 1, 2, 3.
    case decimal
    /// Lowercase Roman numerals: i, ii, iii.
    case lowerRoman
    /// Uppercase Roman numerals: I, II, III.
    case upperRoman
    /// Lowercase letters: a, b, c.
    case lowerLetter
    /// Uppercase letters: A, B, C.
    case upperLetter
    /// Arabic numerals, below 10 with a leading zero: 01, 02, 10 (Word's decimalZero, ODT's "01, 02, 03, ...").
    case decimalZero
}

/// Orientation of a page.
public enum PageOrientation: CaseIterable, Sendable {
    /// Portrait.
    case portrait
    /// Landscape.
    case landscape
}

/// Level of a heading (1 to 6).
public enum HeadingLevel: Int, CaseIterable, Sendable {
    /// Heading 1.
    case level1 = 1
    /// Heading 2.
    case level2 = 2
    /// Heading 3.
    case level3 = 3
    /// Heading 4.
    case level4 = 4
    /// Heading 5.
    case level5 = 5
    /// Heading 6.
    case level6 = 6
}

/// Line spacing rule of a paragraph.
public enum LineSpacingRule: CaseIterable, Sendable {
    /// Multiple of a single line (e.g. 1.5).
    case multiple
    /// Minimum height of a row.
    case atLeast
    /// Fixed line height.
    case exactly
}

/// Rule for the row height of a table.
public enum TableRowHeightRule: CaseIterable, Sendable {
    /// Height from the content (default).
    case auto
    /// Minimum height.
    case atLeast
    /// Fixed height.
    case exactly
}

/// Vertical alignment of the content of a table cell.
public enum TableCellVerticalAlignment: CaseIterable, Sendable {
    /// Top.
    case top
    /// Centered.
    case center
    /// Bottom.
    case bottom
}

/// Line style of a paragraph or frame border.
public enum BorderStyle: CaseIterable, Sendable {
    /// No border.
    case none
    /// Solid line.
    case single
    /// Double line.
    case double
    /// Dotted line.
    case dotted
    /// Dashed line.
    case dashed
}

/// Alignment of a tab stop.
public enum TabStopAlignment: CaseIterable, Sendable {
    /// Text begins at the tab stop.
    case left
    /// Text is centered on the tab stop.
    case center
    /// Text ends at the tab stop.
    case right
    /// Decimal separator is placed at the tab stop.
    case decimal
}

/// Leader before a tab stop.
public enum TabStopLeader: CaseIterable, Sendable {
    /// No leader.
    case none
    /// Dots.
    case dot
    /// Hyphens.
    case hyphen
    /// Underline.
    case underscore
}

/// Scaling mode of an image.
public enum ImageScaleMode: CaseIterable, Sendable {
    /// Original size from pixels and resolution.
    case original
    /// Scale to the available width (preserving the aspect ratio).
    case fitWidth
    /// Fit into the available area (preserving the aspect ratio).
    case contain
}

/// Supported media type of an image.
public enum ImageMediaType: CaseIterable, Sendable {
    /// Portable Network Graphics.
    case png
    /// JPEG.
    case jpeg
    /// Scalable Vector Graphics (supported by ODT; DOCX and PDF report it).
    case svg
}

/// Wrapping of the text around a floating image.
public enum ImageWrap: CaseIterable, Sendable {
    /// Inline (as character); the image is part of the text line.
    case none
    /// Floating; the text wraps on both sides of the image.
    case square
    /// Floating; the text stops above and continues below the image.
    case topAndBottom
    /// Floating; text wraps around the visible image contour.
    case through
    /// Floating behind the text without moving it.
    case behind
    /// Floating in front of the text without moving it.
    case inFront
}

/// Behavior for unsupported features.
public enum UnsupportedContentBehavior: CaseIterable, Sendable {
    /// Collect a warning and omit the feature (default).
    case warn
    /// Throw an error.
    case fail
}

/// Behavior for characters that XML 1.0 does not allow (DOCX/ODT).
public enum InvalidXmlCharacterBehavior: CaseIterable, Sendable {
    /// Replace invalid characters with U+FFFD (default).
    case replace
    /// Throw an error.
    case fail
}
