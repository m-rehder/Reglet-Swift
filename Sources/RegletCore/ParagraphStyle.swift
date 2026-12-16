/// Style attributes of a paragraph.
///
/// The paragraph properties and the run formatting are tri-state (ADR-0010 to ADR-0018 of the
/// .NET reference): `nil` means "not set" and inherits from the document defaults and the named
/// style; a value, including `false`, `.none` or `.normal`, is set explicitly.
public struct ParagraphStyle: Hashable, Sendable {
    /// Default style without special attributes.
    public static let `default` = ParagraphStyle()

    /// Optional name of the paragraph style (e.g. `Heading1`).
    public package(set) var styleName: String?
    /// Name of the character style linked to this paragraph style (`w:link`); nil without a link.
    public package(set) var linkedStyleName: String?
    /// Horizontal alignment; nil inherits (left at the root).
    public package(set) var alignment: TextAlignment?
    /// Space before the paragraph; nil inherits (zero at the root).
    public package(set) var spaceBefore: Length?
    /// Space after the paragraph; nil inherits (zero at the root).
    public package(set) var spaceAfter: Length?
    /// Left indent; nil inherits (zero at the root).
    public package(set) var leftIndent: Length?
    /// Right indent; nil inherits (zero at the root).
    public package(set) var rightIndent: Length?
    /// First-line indent (negative: hanging); nil inherits (zero at the root).
    public package(set) var firstLineIndent: Length?
    /// Line spacing; nil means single.
    public package(set) var lineSpacing: LineSpacing?
    /// Paragraph borders; nil inherits, `ParagraphBorders.none` clears inherited borders.
    public package(set) var borders: ParagraphBorders?
    /// Paragraph background color.
    public package(set) var background: Color?
    /// Keep with the next paragraph; nil inherits, false is an explicit off.
    public package(set) var keepWithNext: Bool?
    /// Keep the lines of the paragraph together; nil inherits, false is an explicit off.
    public package(set) var keepTogether: Bool?
    /// Start the paragraph on a new page; nil inherits, false is an explicit off.
    public package(set) var pageBreakBefore: Bool?
    /// Widow and orphan control: a paragraph split across pages keeps at least two lines on each, in the text and in a
    /// table row (the row moves whole when its paragraph may not split there). nil means on, as in Word, where a missing
    /// `w:widowControl` is on; false splits a paragraph exactly where the room ends. DOCX writes it as `w:widowControl`,
    /// ODT as `fo:widows`/`fo:orphans`.
    public package(set) var widowControl: Bool?
    /// Room between East Asian text (Han, kana, Hangul) and Latin letters, as Word's `w:autoSpaceDE`: a quarter of the
    /// font size, as in "パーツ No.". nil means on, as in Word; false sets the text without it.
    public package(set) var eastAsianLatinSpacing: Bool?
    /// Room between East Asian text and digits, as Word's `w:autoSpaceDN` ("1 個"); nil means on, as in Word; false sets
    /// the text without it.
    public package(set) var eastAsianDigitSpacing: Bool?
    /// Tab stops; nil inherits, an empty list clears inherited stops.
    public package(set) var tabStops: [TabStop]?
    /// Right-to-left paragraph direction; nil inherits, false is an explicit left-to-right.
    public package(set) var rightToLeft: Bool?

    // Run formatting of the style (ADR-0010): what a run in this paragraph inherits. A character
    // style and the formatting of the run itself take precedence.

    /// Bold.
    public package(set) var bold: Bool?
    /// Italic.
    public package(set) var italic: Bool?
    /// Single underline shorthand.
    public package(set) var underline: Bool?
    /// Underline style.
    public package(set) var underlineStyle: TextUnderlineStyle?
    /// Underline color.
    public package(set) var underlineColor: Color?
    /// Strikethrough.
    public package(set) var strikethrough: TextStrikethrough?
    /// Superscript or subscript.
    public package(set) var baseline: TextBaseline?
    /// All caps.
    public package(set) var allCaps: Bool?
    /// Small caps.
    public package(set) var smallCaps: Bool?
    /// Text effects (outline, shadow, relief).
    public package(set) var effects: TextEffects?
    /// Hidden text.
    public package(set) var hidden: Bool?
    /// Text color.
    public package(set) var textColor: Color?
    /// Text background (shading).
    public package(set) var textBackground: Color?
    /// Highlight color.
    public package(set) var highlight: Color?
    /// Font family.
    public package(set) var fontFamily: String?
    /// Font size.
    public package(set) var fontSize: Length?
    /// Character border.
    public package(set) var textBorder: ParagraphBorder?
    /// Kerning threshold.
    public package(set) var kerning: Length?
    /// Character spacing.
    public package(set) var characterSpacing: Length?
    /// Horizontal scaling (1 = 100 %).
    public package(set) var horizontalScaling: Double?
    /// Raised or lowered position.
    public package(set) var position: Length?
    /// Font family of the paragraph mark (Word's `w:pPr/w:rPr`); nil means `fontFamily`, else the document
    /// default. The mark sets the height of a paragraph without visible text and counts towards its last line.
    /// DOCX and PDF honour it; ODT has no paragraph mark.
    public package(set) var markFontFamily: String?
    /// Font size of the paragraph mark; nil means `fontSize`, else the document default. See `markFontFamily`.
    public package(set) var markFontSize: Length?
    /// Whether the paragraph mark is bold (Word's `w:pPr/w:rPr/w:b`); nil means `bold` (the paragraph's, else its
    /// style's). A list's number has the mark's formatting, as in Word: DOCX, RTF and PDF honour it; ODT has no
    /// paragraph mark.
    public package(set) var markBold: Bool?

    public init() {}

    /// Creates a paragraph style. Every value left out is "not set".
    /// - Throws: `RegletError.invalidArgument` if a spacing is negative.
    public init(
        styleName: String? = nil,
        alignment: TextAlignment? = nil,
        spaceBefore: Length? = nil,
        spaceAfter: Length? = nil,
        leftIndent: Length? = nil,
        rightIndent: Length? = nil,
        firstLineIndent: Length? = nil,
        lineSpacing: LineSpacing? = nil,
        borders: ParagraphBorders? = nil,
        background: Color? = nil,
        keepWithNext: Bool? = nil,
        keepTogether: Bool? = nil,
        pageBreakBefore: Bool? = nil,
        widowControl: Bool? = nil,
        eastAsianLatinSpacing: Bool? = nil,
        eastAsianDigitSpacing: Bool? = nil,
        tabStops: [TabStop]? = nil,
        rightToLeft: Bool? = nil,
        linkedStyleName: String? = nil,
        bold: Bool? = nil,
        italic: Bool? = nil,
        underline: Bool? = nil,
        underlineStyle: TextUnderlineStyle? = nil,
        underlineColor: Color? = nil,
        strikethrough: TextStrikethrough? = nil,
        baseline: TextBaseline? = nil,
        allCaps: Bool? = nil,
        smallCaps: Bool? = nil,
        effects: TextEffects? = nil,
        hidden: Bool? = nil,
        textColor: Color? = nil,
        textBackground: Color? = nil,
        highlight: Color? = nil,
        fontFamily: String? = nil,
        fontSize: Length? = nil,
        textBorder: ParagraphBorder? = nil,
        kerning: Length? = nil,
        characterSpacing: Length? = nil,
        horizontalScaling: Double? = nil,
        position: Length? = nil,
        markFontFamily: String? = nil,
        markFontSize: Length? = nil,
        markBold: Bool? = nil
    ) throws {
        try Self.checkSpacing(spaceBefore)
        try Self.checkSpacing(spaceAfter)
        try Self.checkMarkSize(markFontSize)
        self.styleName = styleName
        self.alignment = alignment
        self.spaceBefore = spaceBefore
        self.spaceAfter = spaceAfter
        self.leftIndent = leftIndent
        self.rightIndent = rightIndent
        self.firstLineIndent = firstLineIndent
        self.lineSpacing = lineSpacing
        self.borders = borders
        self.background = background
        self.keepWithNext = keepWithNext
        self.keepTogether = keepTogether
        self.pageBreakBefore = pageBreakBefore
        self.widowControl = widowControl
        self.eastAsianLatinSpacing = eastAsianLatinSpacing
        self.eastAsianDigitSpacing = eastAsianDigitSpacing
        self.tabStops = tabStops
        self.rightToLeft = rightToLeft
        self.linkedStyleName = linkedStyleName
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.underlineStyle = underlineStyle
        self.underlineColor = underlineColor
        self.strikethrough = strikethrough
        self.baseline = baseline
        self.allCaps = allCaps
        self.smallCaps = smallCaps
        self.effects = effects
        self.hidden = hidden
        self.textColor = textColor
        self.textBackground = textBackground
        self.highlight = highlight
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.textBorder = textBorder
        self.kerning = kerning
        self.characterSpacing = characterSpacing
        self.horizontalScaling = horizontalScaling
        self.position = position
        self.markFontFamily = markFontFamily
        self.markFontSize = markFontSize
        self.markBold = markBold
    }

    private static func checkMarkSize(_ value: Length?) throws {
        if let value, !(value.points > 0 && value.points.isFinite) {
            throw RegletError.invalidArgument("The mark font size must be positive.")
        }
    }

    private static func checkSpacing(_ value: Length?) throws {
        if let value, value.points < 0 {
            throw RegletError.invalidArgument("Paragraph spacing must not be negative.")
        }
    }

    /// A copy with changes (the C# `with` expression). Spacing is not validated here; the
    /// public `with(spaceBefore:)`/`with(spaceAfter:)` do.
    package func copy(_ change: (inout ParagraphStyle) -> Void) -> ParagraphStyle {
        var result = self
        change(&result)
        return result
    }

    // MARK: - Copy-with functions

    public func with(styleName: String?) -> ParagraphStyle { copy { $0.styleName = styleName } }

    public func with(alignment: TextAlignment?) -> ParagraphStyle { copy { $0.alignment = alignment } }

    public func with(spaceBefore: Length?) throws -> ParagraphStyle {
        try Self.checkSpacing(spaceBefore)
        return copy { $0.spaceBefore = spaceBefore }
    }

    public func with(spaceAfter: Length?) throws -> ParagraphStyle {
        try Self.checkSpacing(spaceAfter)
        return copy { $0.spaceAfter = spaceAfter }
    }

    public func with(leftIndent: Length?) -> ParagraphStyle { copy { $0.leftIndent = leftIndent } }

    public func with(rightIndent: Length?) -> ParagraphStyle { copy { $0.rightIndent = rightIndent } }

    public func with(firstLineIndent: Length?) -> ParagraphStyle { copy { $0.firstLineIndent = firstLineIndent } }

    public func with(markFontFamily: String?) -> ParagraphStyle { copy { $0.markFontFamily = markFontFamily } }

    /// - Throws: `RegletError.invalidArgument` when the size is not positive.
    public func with(markFontSize: Length?) throws -> ParagraphStyle {
        try Self.checkMarkSize(markFontSize)
        return copy { $0.markFontSize = markFontSize }
    }

    public func with(markBold: Bool?) -> ParagraphStyle { copy { $0.markBold = markBold } }

    package func with(lineSpacing: LineSpacing?) -> ParagraphStyle { copy { $0.lineSpacing = lineSpacing } }

    package func with(background: Color?) -> ParagraphStyle { copy { $0.background = background } }

    package func with(rightToLeft: Bool?) -> ParagraphStyle { copy { $0.rightToLeft = rightToLeft } }

    package func with(pageBreakBefore: Bool?) -> ParagraphStyle { copy { $0.pageBreakBefore = pageBreakBefore } }
}
