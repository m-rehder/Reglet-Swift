import Foundation
import RegletCore

/// Formatting key for deduplicated automatic text styles. Every value is tri-state: nil inherits,
/// an explicit off switches off what the paragraph or character style sets (ADR-0010).
struct OdtTextStyleKey: Hashable {
    let bold: Bool?
    let italic: Bool?
    let underlineStyle: TextUnderlineStyle?
    let underlineColorHex: String?
    let strikethrough: TextStrikethrough?
    let baseline: TextBaseline?
    let positionPercent: Double?
    let allCaps: Bool?
    let smallCaps: Bool?
    let effects: TextEffects?
    let backgroundHex: String?
    let kerning: Bool?
    let characterSpacingPoints: Double?
    let horizontalScaling: Double?
    let fontFamily: String?
    let eastAsianFontFamily: String?
    let fontSizePoints: Double?
    let colorHex: String?
    let hidden: Bool?
    let border: String?
    /// The named character style the automatic style is based on.
    let styleName: String?
}

/// Collects and deduplicates the automatic text styles of a document.
enum OdtAutomaticStyles {
    static func collect(_ document: PortableDocument, nameStart: Int = 0) -> [OdtTextStyleKey: String] {
        collect(
            document.sections.flatMap { $0.blocks }, prefix: "T", nameStart: nameStart,
            characterStyles: document.characterStyles, defaultFontSize: document.defaults.fontSize.points)
    }

    /// Collects the text styles of the blocks; names are `prefix` plus a counter. A run is keyed
    /// by what it states next to its paragraph style (ADR-0010).
    static func collect(
        _ blocks: [Block], prefix: String, nameStart: Int = 0,
        characterStyles: [CharacterStyle] = [], defaultFontSize: Double = 11.0
    ) -> [OdtTextStyleKey: String] {
        var styles: [OdtTextStyleKey: String] = [:]

        for (run, style, baseFormat) in enumerateTextRuns(blocks) {
            let plain = run.characterStyleName == nil && !(style.map(RunFormat.hasFormatting) ?? false)
            let resolved = plain ? run : RunFormatResolver.resolve(
                run, paragraphStyle: style,
                characterStyle: RunFormatResolver.find(characterStyles, run.characterStyleName))
            let effective = plain ? run
                : RunFormat.of(resolved).difference(baseFormat).toRun(run.text, characterStyleName: run.characterStyleName)
            // ODF states the baseline shift as a percentage of the font size, which the run may
            // inherit from its paragraph style or the document defaults.
            guard let key = keyOf(effective, effectiveFontSize: resolved.fontSize?.points ?? defaultFontSize)
            else { continue }
            if styles[key] == nil {
                styles[key] = "\(prefix)\(nameStart + styles.count + 1)"
            }
        }

        return styles
    }

    static func keyOf(_ run: TextRun, effectiveFontSize: Double? = nil) -> OdtTextStyleKey? {
        let underline: TextUnderlineStyle? = run.underlineStyle
            ?? run.underline.map { $0 ? .single : TextUnderlineStyle.none }

        if run.bold == nil && run.italic == nil && underline == nil
            && run.strikethrough == nil && run.baseline == nil
            && run.position == nil && run.allCaps == nil && run.smallCaps == nil && run.effects == nil
            && run.background == nil && run.highlight == nil && run.kerning == nil
            && run.characterSpacing == nil && run.horizontalScaling == nil
            && run.underlineColor == nil && run.hidden == nil && run.border == nil
            && run.fontFamily == nil && run.eastAsianFontFamily == nil && run.fontSize == nil && run.color == nil
            && run.characterStyleName == nil {
            return nil
        }

        return OdtTextStyleKey(
            bold: run.bold,
            italic: run.italic,
            underlineStyle: underline,
            underlineColorHex: run.underlineColor?.description,
            strikethrough: run.strikethrough,
            baseline: run.baseline,
            // ODT specifies the baseline shift in percent of the font size; the
            // model stores it absolutely.
            positionPercent: run.position.map {
                $0.points / (run.fontSize?.points ?? effectiveFontSize ?? 11.0) * 100.0
            },
            allCaps: run.allCaps,
            smallCaps: run.smallCaps,
            effects: run.effects,
            backgroundHex: (run.highlight ?? run.background)?.description,
            kerning: run.kerning == nil ? nil : true,
            characterSpacingPoints: run.characterSpacing?.points,
            horizontalScaling: run.horizontalScaling,
            fontFamily: run.fontFamily,
            eastAsianFontFamily: run.eastAsianFontFamily,
            fontSizePoints: run.fontSize?.points,
            colorHex: run.color?.description,
            hidden: run.hidden,
            border: borderText(run.border),
            styleName: run.characterStyleName
        )
    }

    static func borderText(_ border: ParagraphBorder?) -> String? {
        guard let border, border.style != .none else { return nil }
        return OdtFormat.points(border.width.points) + " "
            + borderStyleValue(border.style) + " " + border.color.description
    }

    static func borderStyleValue(_ style: BorderStyle) -> String {
        switch style {
        case .double: return "double"
        case .dotted: return "dotted"
        case .dashed: return "dashed"
        default: return "solid"
        }
    }

    /// The runs with the paragraph style they inherit and the run formatting of that style. As in
    /// .NET, a heading's runs are keyed without a base.
    private static func enumerateTextRuns(
        _ blocks: [Block]
    ) -> [(run: TextRun, style: ParagraphStyle?, base: RunFormat)] {
        var runs: [(run: TextRun, style: ParagraphStyle?, base: RunFormat)] = []
        for block in blocks {
            switch block {
            case let paragraph as Paragraph:
                let base = RunFormat.hasFormatting(paragraph.style) ? RunFormat.of(paragraph.style) : .empty
                for case let run as TextRun in paragraph.inlines {
                    runs.append((run, paragraph.style, base))
                }
            case let heading as Heading:
                for case let run as TextRun in heading.inlines {
                    runs.append((run, heading.style, .empty))
                }
            case let list as ListBlock:
                for item in list.items {
                    runs.append(contentsOf: enumerateTextRuns(item.blocks))
                }
            case let shape as DrawingShape:
                runs.append(contentsOf: enumerateTextRuns(shape.content ?? []))
            case let toc as TableOfContents:
                runs.append(contentsOf: enumerateTextRuns(toc.entries ?? []))
            case let diagram as ShapeGroup:
                runs.append(contentsOf: enumerateTextRuns(OdtDiagrams.shapes(diagram).flatMap { $0.shape.content ?? [] }))
            case let table as TableBlock:
                for row in table.rows {
                    for cell in row.cells {
                        runs.append(contentsOf: enumerateTextRuns(cell.blocks))
                    }
                }
            default:
                break
            }
        }
        return runs
    }
}
