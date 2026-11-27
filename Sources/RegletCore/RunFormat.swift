/// Run formatting as one value, shared by text runs, character styles and the run formatting of
/// a paragraph style (port of the internal .NET `RunFormat`). Every value is tri-state.
package struct RunFormat: Hashable {
    package static let empty = RunFormat()

    package var bold: Bool?
    package var italic: Bool?
    package var underline: Bool?
    package var underlineStyle: TextUnderlineStyle?
    package var underlineColor: Color?
    package var strikethrough: TextStrikethrough?
    package var baseline: TextBaseline?
    package var allCaps: Bool?
    package var smallCaps: Bool?
    package var effects: TextEffects?
    package var hidden: Bool?
    package var color: Color?
    package var background: Color?
    package var highlight: Color?
    package var fontFamily: String?
    package var eastAsianFontFamily: String?
    package var fontSize: Length?
    package var border: ParagraphBorder?
    package var kerning: Length?
    package var characterSpacing: Length?
    package var horizontalScaling: Double?
    package var position: Length?

    package init() {}

    package static func of(_ run: TextRun) -> RunFormat {
        var f = RunFormat()
        f.bold = run.bold; f.italic = run.italic; f.underline = run.underline
        f.underlineStyle = run.underlineStyle; f.underlineColor = run.underlineColor
        f.strikethrough = run.strikethrough; f.baseline = run.baseline
        f.allCaps = run.allCaps; f.smallCaps = run.smallCaps; f.effects = run.effects; f.hidden = run.hidden
        f.color = run.color; f.background = run.background; f.highlight = run.highlight
        f.fontFamily = run.fontFamily; f.eastAsianFontFamily = run.eastAsianFontFamily; f.fontSize = run.fontSize; f.border = run.border
        f.kerning = run.kerning; f.characterSpacing = run.characterSpacing
        f.horizontalScaling = run.horizontalScaling; f.position = run.position
        return f
    }

    package static func of(_ style: CharacterStyle) -> RunFormat {
        var f = RunFormat()
        f.bold = style.bold; f.italic = style.italic; f.underline = style.underline
        f.underlineStyle = style.underlineStyle; f.underlineColor = style.underlineColor
        f.strikethrough = style.strikethrough; f.baseline = style.baseline
        f.allCaps = style.allCaps; f.smallCaps = style.smallCaps; f.effects = style.effects; f.hidden = style.hidden
        f.color = style.color; f.background = style.background; f.highlight = style.highlight
        f.fontFamily = RunFormatResolver.fontName(style.fontFamily); f.fontSize = RunFormatResolver.fontSize(style.fontSize); f.border = style.border
        f.kerning = RunFormatResolver.kerning(style.kerning); f.characterSpacing = style.characterSpacing
        f.horizontalScaling = RunFormatResolver.scaling(style.horizontalScaling); f.position = style.position
        return f
    }

    package static func of(_ style: ParagraphStyle) -> RunFormat {
        var f = RunFormat()
        f.bold = style.bold; f.italic = style.italic; f.underline = style.underline
        f.underlineStyle = style.underlineStyle; f.underlineColor = style.underlineColor
        f.strikethrough = style.strikethrough; f.baseline = style.baseline
        f.allCaps = style.allCaps; f.smallCaps = style.smallCaps; f.effects = style.effects; f.hidden = style.hidden
        f.color = style.textColor; f.background = style.textBackground; f.highlight = style.highlight
        f.fontFamily = RunFormatResolver.fontName(style.fontFamily); f.fontSize = RunFormatResolver.fontSize(style.fontSize); f.border = style.textBorder
        f.kerning = RunFormatResolver.kerning(style.kerning); f.characterSpacing = style.characterSpacing
        f.horizontalScaling = RunFormatResolver.scaling(style.horizontalScaling); f.position = style.position
        return f
    }

    /// The formatting that has to be stated on top of `inherited` to get this one: a value the base
    /// already provides is not repeated; a toggle of the base that does not apply is switched off.
    package func difference(_ inherited: RunFormat) -> RunFormat {
        func toggle(_ value: Bool?, _ inherited: Bool?) -> Bool? {
            value == true ? (inherited == true ? nil : true) : (inherited == true ? false : nil)
        }
        func enumToggle<T: Equatable>(_ value: T?, _ inherited: T?, off: T) -> T? {
            let own = value.flatMap { $0 == off ? nil : $0 }
            let parent = inherited.flatMap { $0 == off ? nil : $0 }
            return own == parent ? nil : own
        }
        func own<T: Equatable>(_ value: T?, _ inherited: T?) -> T? {
            value == nil || value == inherited ? nil : value
        }
        var d = RunFormat()
        d.bold = toggle(bold, inherited.bold)
        d.italic = toggle(italic, inherited.italic)
        d.allCaps = toggle(allCaps, inherited.allCaps)
        d.smallCaps = toggle(smallCaps, inherited.smallCaps)
        d.effects = effects == inherited.effects ? nil : effects
        d.hidden = toggle(hidden, inherited.hidden)
        let mine = effectiveUnderline
        let theirs = inherited.effectiveUnderline
        d.underlineStyle = mine != nil && mine != TextUnderlineStyle.none
            ? mine
            : (theirs != nil && theirs != TextUnderlineStyle.none ? TextUnderlineStyle.none : nil)
        d.underline = nil
        d.strikethrough = enumToggle(strikethrough, inherited.strikethrough, off: TextStrikethrough.none)
        d.baseline = enumToggle(baseline, inherited.baseline, off: .normal)
        d.underlineColor = own(underlineColor, inherited.underlineColor)
        d.color = own(color, inherited.color)
        d.background = own(background, inherited.background)
        d.highlight = own(highlight, inherited.highlight)
        d.fontFamily = own(fontFamily, inherited.fontFamily)
        d.eastAsianFontFamily = own(eastAsianFontFamily, inherited.eastAsianFontFamily)
        d.fontSize = own(fontSize, inherited.fontSize)
        d.border = own(border, inherited.border)
        d.kerning = own(kerning, inherited.kerning)
        d.characterSpacing = own(characterSpacing, inherited.characterSpacing)
        d.horizontalScaling = own(horizontalScaling, inherited.horizontalScaling)
        d.position = own(position, inherited.position)
        return d
    }

    package static func hasFormatting(_ style: ParagraphStyle) -> Bool { !of(style).isEmpty }

    package static func hasFormatting(_ run: TextRun) -> Bool { !of(run).isEmpty }

    /// A text run with this formatting. The values come from valid models, so the checks of the
    /// initializer cannot fail.
    package func toRun(_ text: String, characterStyleName: String? = nil) -> TextRun {
        try! TextRun(
            text: text, bold: bold, italic: italic, underline: underline,
            underlineStyle: underlineStyle, underlineColor: underlineColor,
            strikethrough: strikethrough, baseline: baseline, allCaps: allCaps,
            smallCaps: smallCaps, effects: effects, background: background, highlight: highlight,
            kerning: kerning, characterSpacing: characterSpacing,
            horizontalScaling: horizontalScaling, position: position, fontFamily: fontFamily,
            eastAsianFontFamily: eastAsianFontFamily, fontSize: fontSize, hidden: hidden, border: border, color: color,
            characterStyleName: characterStyleName)
    }

    /// The paragraph style with this run formatting (every run property is replaced).
    package func applyTo(_ style: ParagraphStyle) -> ParagraphStyle {
        var s = style
        s.bold = bold; s.italic = italic; s.underline = underline
        s.underlineStyle = underlineStyle; s.underlineColor = underlineColor
        s.strikethrough = strikethrough; s.baseline = baseline
        s.allCaps = allCaps; s.smallCaps = smallCaps; s.effects = effects; s.hidden = hidden
        s.textColor = color; s.textBackground = background; s.highlight = highlight
        s.fontFamily = fontFamily; s.fontSize = fontSize; s.textBorder = border
        s.kerning = kerning; s.characterSpacing = characterSpacing
        s.horizontalScaling = horizontalScaling; s.position = position
        return s
    }

    /// The underline style, with the `underline` shorthand as single or none.
    package var effectiveUnderline: TextUnderlineStyle? {
        if let underlineStyle { return underlineStyle }
        switch underline {
        case true?: return .single
        case false?: return TextUnderlineStyle.none
        case nil: return nil
        }
    }

    package var isEmpty: Bool { self == .empty }
}
