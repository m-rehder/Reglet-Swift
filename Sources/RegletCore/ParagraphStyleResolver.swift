/// Resolves the paragraph formatting of a paragraph that was read from a source package (port of
/// the internal .NET `ParagraphStyleResolver`, ADR-0011). The readers keep the resolved style on
/// the paragraph and store the formatting that came from the referenced named style separately.
/// When the named style is edited after reading, every property that still carries the inherited
/// value follows the style, while direct formatting of the paragraph wins. The writers compare the
/// resolved style with its base and state only the direct formatting.
package enum ParagraphStyleResolver {
    /// One property of `ParagraphStyle`, type-erased so the rules below run over all of them.
    private struct Property {
        /// Copies `current` into `result` when the paragraph still inherits the source value and
        /// the named style changed.
        let follow: (_ result: inout ParagraphStyle, _ paragraph: ParagraphStyle,
                     _ sourceBase: ParagraphStyle, _ source: ParagraphStyle, _ current: ParagraphStyle) -> Void
        /// Sets the value of `from` when `result` does not set it.
        let fill: (_ result: inout ParagraphStyle, _ from: ParagraphStyle) -> Void
        let same: (ParagraphStyle, ParagraphStyle) -> Bool
        let isNil: (ParagraphStyle) -> Bool

        init<T: Equatable>(_ key: WritableKeyPath<ParagraphStyle, T?>) {
            follow = { result, paragraph, sourceBase, source, current in
                if paragraph[keyPath: key] == sourceBase[keyPath: key],
                   current[keyPath: key] != source[keyPath: key] {
                    result[keyPath: key] = current[keyPath: key]
                }
            }
            fill = { result, from in
                if result[keyPath: key] == nil { result[keyPath: key] = from[keyPath: key] }
            }
            same = { $0[keyPath: key] == $1[keyPath: key] }
            isNil = { $0[keyPath: key] == nil }
        }
    }

    /// The layout properties in the order of the .NET reference.
    private static let layout: [Property] = [
        Property(\.alignment), Property(\.spaceBefore), Property(\.spaceAfter),
        Property(\.leftIndent), Property(\.rightIndent), Property(\.firstLineIndent),
        Property(\.lineSpacing), Property(\.borders), Property(\.background),
        Property(\.keepWithNext), Property(\.keepTogether), Property(\.pageBreakBefore), Property(\.widowControl),
        Property(\.eastAsianLatinSpacing), Property(\.eastAsianDigitSpacing),
        Property(\.tabStops), Property(\.rightToLeft),
    ]

    /// The tri-state layout properties: unset means "inherits", so the effective value is the
    /// current inherited one (line spacing and background are not part of this, as in .NET).
    private static let inheriting: [Property] = [
        Property(\.alignment), Property(\.spaceBefore), Property(\.spaceAfter),
        Property(\.borders), Property(\.rightToLeft), Property(\.tabStops),
        Property(\.leftIndent), Property(\.rightIndent), Property(\.firstLineIndent),
        Property(\.keepWithNext), Property(\.keepTogether), Property(\.pageBreakBefore), Property(\.widowControl),
        Property(\.eastAsianLatinSpacing), Property(\.eastAsianDigitSpacing),
    ]

    private static let run: [Property] = [
        Property(\.bold), Property(\.italic), Property(\.underline), Property(\.underlineStyle),
        Property(\.underlineColor), Property(\.strikethrough), Property(\.baseline),
        Property(\.allCaps), Property(\.smallCaps), Property(\.effects), Property(\.hidden), Property(\.textColor),
        Property(\.textBackground), Property(\.highlight), Property(\.fontFamily),
        Property(\.fontSize), Property(\.textBorder), Property(\.kerning),
        Property(\.characterSpacing), Property(\.horizontalScaling), Property(\.position),
        Property(\.markFontFamily), Property(\.markFontSize), Property(\.markBold),
    ]

    /// The effective paragraph style after a possible edit of the named style. `inheritedBase` is
    /// what the paragraph inherits now (nil without a resolvable reference); the writers state a
    /// property only when the effective style differs from it.
    package static func tryResolve(
        _ paragraph: ParagraphStyle,
        sourceBase: ParagraphStyle?,
        styles: [ParagraphStyle]?,
        sourceStyles: [ParagraphStyle]?
    ) -> (effective: ParagraphStyle, inheritedBase: ParagraphStyle?) {
        guard let sourceBase,
              let name = paragraph.styleName, !name.isEmpty,
              let current = styles?.first(where: { $0.styleName == name }),
              let source = sourceStyles?.first(where: { $0.styleName == name })
        else {
            return (paragraph, nil)
        }

        let inheritedBase = apply(sourceBase, sourceBase, source, current)
        var effective = apply(paragraph, sourceBase, source, current)
        for property in inheriting where property.isNil(paragraph) {
            property.fill(&effective, inheritedBase)
        }
        return (effective, inheritedBase)
    }

    /// Whether the paragraph carries direct formatting beyond its named style.
    package static func hasDirectFormatting(_ style: ParagraphStyle, _ inheritedBase: ParagraphStyle) -> Bool {
        !(layout + run).allSatisfy { $0.same(style, inheritedBase) }
    }

    /// Applies the document paragraph defaults to a style built from the model: a layout property
    /// that is not set takes the configured document default. The readers already resolve the
    /// source defaults into the paragraph style, so this is only for a document built from the model.
    package static func applyDefaults(_ style: ParagraphStyle, _ defaults: ParagraphStyle) -> ParagraphStyle {
        if defaults == .default { return style }
        var result = style
        for property in layout { property.fill(&result, defaults) }
        return result
    }

    /// Applies the difference between the old and the edited style definition to `paragraph`. A
    /// property that differs from `sourceBase` is direct formatting and stays.
    private static func apply(
        _ paragraph: ParagraphStyle, _ sourceBase: ParagraphStyle,
        _ source: ParagraphStyle, _ current: ParagraphStyle
    ) -> ParagraphStyle {
        var result = paragraph
        for property in layout + run {
            property.follow(&result, paragraph, sourceBase, source, current)
        }
        return result
    }
}
