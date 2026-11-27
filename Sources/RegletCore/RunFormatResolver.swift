/// Resolves the effective run formatting (ADR-0010 of the .NET reference): the run itself, then
/// its character style, then the run formatting of the paragraph style. The result has every
/// toggle and enumeration set.
package enum RunFormatResolver {
    /// The character style with the given name, or nil.
    package static func find(_ styles: [CharacterStyle], _ name: String?) -> CharacterStyle? {
        guard let name, !name.isEmpty else { return nil }
        return styles.first { $0.name == name }
    }

    /// A style's font name as a run takes it: styles accept any text, a run no blank name, so a blank
    /// one (from a foreign file) means "not set".
    package static func fontName(_ name: String?) -> String? {
        guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return name
    }

    /// Style values a run would reject (styles do not check them) mean "not set"; otherwise building
    /// the run below would trap.
    package static func fontSize(_ size: Length?) -> Length? { size.flatMap { $0.points > 0 ? $0 : nil } }
    package static func kerning(_ kerning: Length?) -> Length? { kerning.flatMap { $0.points >= 0 ? $0 : nil } }
    package static func scaling(_ scale: Double?) -> Double? { scale.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }

    /// The run with the inherited formatting applied.
    package static func resolve(
        _ run: TextRun, paragraphStyle: ParagraphStyle?, characterStyle: CharacterStyle?
    ) -> TextRun {
        let p = paragraphStyle
        let c = characterStyle
        let underline = Self.underline(run.underlineStyle, run.underline)
            ?? Self.underline(c?.underlineStyle, c?.underline)
            ?? Self.underline(p?.underlineStyle, p?.underline)
            ?? TextUnderlineStyle.none
        // The values come from valid models, so the checks of the initializer cannot fail.
        return try! TextRun(
            text: run.text,
            bold: run.bold ?? c?.bold ?? p?.bold ?? false,
            italic: run.italic ?? c?.italic ?? p?.italic ?? false,
            underline: underline != .none,
            underlineStyle: underline,
            underlineColor: run.underlineColor ?? c?.underlineColor ?? p?.underlineColor,
            strikethrough: run.strikethrough ?? c?.strikethrough ?? p?.strikethrough ?? TextStrikethrough.none,
            baseline: run.baseline ?? c?.baseline ?? p?.baseline ?? .normal,
            allCaps: run.allCaps ?? c?.allCaps ?? p?.allCaps ?? false,
            smallCaps: run.smallCaps ?? c?.smallCaps ?? p?.smallCaps ?? false,
            effects: run.effects ?? c?.effects ?? p?.effects,
            background: run.background ?? c?.background ?? p?.textBackground,
            highlight: run.highlight ?? c?.highlight ?? p?.highlight,
            kerning: run.kerning ?? kerning(c?.kerning) ?? kerning(p?.kerning),
            characterSpacing: run.characterSpacing ?? c?.characterSpacing ?? p?.characterSpacing,
            horizontalScaling: run.horizontalScaling ?? scaling(c?.horizontalScaling) ?? scaling(p?.horizontalScaling),
            position: run.position ?? c?.position ?? p?.position,
            fontFamily: run.fontFamily ?? fontName(c?.fontFamily) ?? fontName(p?.fontFamily),
            eastAsianFontFamily: run.eastAsianFontFamily,
            fontSize: run.fontSize ?? fontSize(c?.fontSize) ?? fontSize(p?.fontSize),
            hidden: run.hidden ?? c?.hidden ?? p?.hidden ?? false,
            border: run.border ?? c?.border ?? p?.textBorder,
            color: run.color ?? c?.color ?? p?.textColor,
            characterStyleName: run.characterStyleName)
    }

    private static func underline(_ style: TextUnderlineStyle?, _ shorthand: Bool?) -> TextUnderlineStyle? {
        if let style { return style }
        switch shorthand {
        case true?: return .single
        case false?: return TextUnderlineStyle.none
        case nil: return nil
        }
    }
}
