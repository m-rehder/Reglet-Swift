/// A named character style (`w:style w:type="character"`, ODF `style:family="text"`). A run
/// refers to it through `TextRun.characterStyleName`; the formatting of the run itself takes
/// precedence. Every value is tri-state: nil means "not set".
public struct CharacterStyle: Hashable, Sendable {
    /// The style name (DOCX style id, ODF style name).
    public let name: String
    /// Name of the linked paragraph style (`w:link`); nil without a link.
    public let linkedStyleName: String?
    public let bold: Bool?
    public let italic: Bool?
    public let underline: Bool?
    public let underlineStyle: TextUnderlineStyle?
    public let underlineColor: Color?
    public let strikethrough: TextStrikethrough?
    public let baseline: TextBaseline?
    public let allCaps: Bool?
    public let smallCaps: Bool?
    public let effects: TextEffects?
    public let hidden: Bool?
    public let color: Color?
    public let background: Color?
    public let highlight: Color?
    public let fontFamily: String?
    public let fontSize: Length?
    public let border: ParagraphBorder?
    public let kerning: Length?
    public let characterSpacing: Length?
    public let horizontalScaling: Double?
    public let position: Length?

    /// Creates a character style.
    /// - Throws: `RegletError.invalidArgument` if the name is empty.
    public init(
        name: String,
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
        color: Color? = nil,
        background: Color? = nil,
        highlight: Color? = nil,
        fontFamily: String? = nil,
        fontSize: Length? = nil,
        border: ParagraphBorder? = nil,
        kerning: Length? = nil,
        characterSpacing: Length? = nil,
        horizontalScaling: Double? = nil,
        position: Length? = nil
    ) throws {
        guard !name.isEmpty else {
            throw RegletError.invalidArgument("A character style needs a name.")
        }
        self.name = name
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
        self.color = color
        self.background = background
        self.highlight = highlight
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.border = border
        self.kerning = kerning
        self.characterSpacing = characterSpacing
        self.horizontalScaling = horizontalScaling
        self.position = position
    }
}
