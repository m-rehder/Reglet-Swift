/// Common base type for inline content of a paragraph or a heading.
public class Inline {
    init() {}
}

/// A text run with optional formatting.
public final class TextRun: Inline {
    /// The text content.
    public let text: String
    /// Bold.
    public let bold: Bool?
    /// Italic.
    public let italic: Bool?
    /// Single underline. Corresponds to `underlineStyle` = .single.
    public let underline: Bool?
    /// Underline style; overrides `underline` when not .none.
    public let underlineStyle: TextUnderlineStyle?
    /// Underline color; nil means the text color.
    public let underlineColor: Color?
    /// Strikethrough (single or double).
    public let strikethrough: TextStrikethrough?
    /// Vertical position (superscript or subscript).
    public let baseline: TextBaseline?
    /// Render all letters as uppercase (without altering the text).
    public let allCaps: Bool?
    /// Render lowercase letters as reduced uppercase letters.
    public let smallCaps: Bool?
    /// Text effects (outline, shadow, relief); nil means "not set", an empty set switches them off.
    public let effects: TextEffects?
    /// Background color behind the text (shading).
    public let background: Color?
    /// Text highlighter color (highlight).
    public let highlight: Color?
    /// Minimum font size from which kerning is applied; nil means no specification.
    public let kerning: Length?
    /// Additional character spacing (positive = wider, negative = tighter).
    public let characterSpacing: Length?
    /// Horizontal scaling in percent (100 = normal).
    public let horizontalScaling: Double?
    /// Baseline shift (positive = up).
    public let position: Length?
    /// Font family; nil means the document default.
    public let fontFamily: String?
    /// The font for East Asian characters (Han, kana, Hangul, CJK punctuation and full-width forms); nil means
    /// `DocumentDefaults.eastAsianFontFamily`, then `fontFamily`. DOCX writes it as `w:rFonts/@w:eastAsia`, ODT as
    /// `style:font-name-asian`; the PDF draws those characters with it.
    public let eastAsianFontFamily: String?
    /// Font size; nil means the document default.
    public let fontSize: Length?
    /// Whether the run is hidden (not displayed).
    public let hidden: Bool?
    /// Border around the run (character border); nil means none.
    public let border: ParagraphBorder?
    /// Text color; nil means the document default.
    public let color: Color?
    /// The name of the character style (see `CharacterStyle`); nil means no style. The
    /// formatting of the run itself takes precedence over the style.
    public let characterStyleName: String?

    /// Creates a text run.
    public init(text: String) {
        self.text = text
        self.bold = nil
        self.italic = nil
        self.underline = nil
        self.underlineStyle = nil
        self.underlineColor = nil
        self.strikethrough = nil
        self.baseline = nil
        self.allCaps = nil
        self.smallCaps = nil
        self.effects = nil
        self.background = nil
        self.highlight = nil
        self.kerning = nil
        self.characterSpacing = nil
        self.horizontalScaling = nil
        self.position = nil
        self.fontFamily = nil
        self.eastAsianFontFamily = nil
        self.fontSize = nil
        self.hidden = nil
        self.border = nil
        self.color = nil
        self.characterStyleName = nil
    }

    /// Creates a text run with freely choosable formatting.
    /// - Throws: `RegletError.invalidArgument` if an attribute value is invalid.
    public init(
        text: String,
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
        background: Color? = nil,
        highlight: Color? = nil,
        kerning: Length? = nil,
        characterSpacing: Length? = nil,
        horizontalScaling: Double? = nil,
        position: Length? = nil,
        fontFamily: String? = nil,
        eastAsianFontFamily: String? = nil,
        fontSize: Length? = nil,
        hidden: Bool? = nil,
        border: ParagraphBorder? = nil,
        color: Color? = nil,
        characterStyleName: String? = nil
    ) throws {
        if let kerning, kerning.points < 0 {
            throw RegletError.invalidArgument("Kerning threshold must not be negative.")
        }
        if let horizontalScaling, !horizontalScaling.isFinite || horizontalScaling <= 0 {
            throw RegletError.invalidArgument("Scale must be positive and finite.")
        }
        if let fontSize, fontSize.points <= 0 {
            throw RegletError.invalidArgument("Font size must be positive.")
        }
        if let fontFamily, fontFamily.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw RegletError.invalidArgument("Font family must not be empty.")
        }
        if let eastAsianFontFamily, eastAsianFontFamily.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw RegletError.invalidArgument("Font family must not be empty.")
        }
        self.text = text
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
        self.background = background
        self.highlight = highlight
        self.kerning = kerning
        self.characterSpacing = characterSpacing
        self.horizontalScaling = horizontalScaling
        self.position = position
        self.fontFamily = fontFamily
        self.eastAsianFontFamily = eastAsianFontFamily
        self.fontSize = fontSize
        self.hidden = hidden
        self.border = border
        self.color = color
        self.characterStyleName = characterStyleName
    }

    /// Whether the run is underlined: an underline style other than `.none`, otherwise the
    /// `underline` shorthand.
    public var isUnderlined: Bool {
        if let underlineStyle { return underlineStyle != .none }
        return underline == true
    }

    /// A copy of the run with other text and font family, all other formatting kept.
    package func with(text: String, fontFamily: String?) -> TextRun {
        try! TextRun(
            text: text, bold: bold, italic: italic, underline: underline, underlineStyle: underlineStyle,
            underlineColor: underlineColor, strikethrough: strikethrough, baseline: baseline, allCaps: allCaps,
            smallCaps: smallCaps, effects: effects, background: background, highlight: highlight, kerning: kerning,
            characterSpacing: characterSpacing, horizontalScaling: horizontalScaling, position: position,
            fontFamily: fontFamily, eastAsianFontFamily: eastAsianFontFamily, fontSize: fontSize, hidden: hidden,
            border: border, color: color, characterStyleName: characterStyleName)
    }
}