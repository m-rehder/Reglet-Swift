import Foundation
import RegletCore
import RegletXml

/// Reading of formatting from DOCX (port of the style parts of the .NET `DocxDocumentReader`):
/// document defaults, named paragraph and character styles resolved over `w:basedOn`, and the
/// tri-state paragraph and run properties (ADR-0010 to ADR-0018). An absent element is "not set";
/// a present element with an explicit off stays `false`/`.none`.
enum DocxStyleReading {
    private static let w = DocxConstants.wordprocessingML

    /// The style ids that the writer generates itself and that are therefore not read.
    static let builtInStyleIds: Set<String> = [
        "Normal",
        "Heading1", "Heading2", "Heading3", "Heading4", "Heading5", "Heading6",
        "FootnoteText", "EndnoteText",
        "FootnoteReference", "EndnoteReference",
    ]

    // MARK: - Document defaults

    static func readDocumentDefaults(_ styles: XmlElement?) throws -> DocumentDefaults {
        var defaults = DocumentDefaults.default
        if let rPr = styles?.firstElement(w, "docDefaults")?.firstElement(w, "rPrDefault")?.firstElement(w, "rPr") {
            let run = try readTextRun("", rPr)
            defaults = try DocumentDefaults(
                fontFamily: run.fontFamily ?? defaults.fontFamily,
                fontSize: run.fontSize ?? defaults.fontSize,
                textColor: run.color ?? defaults.textColor,
                paragraphStyle: defaults.paragraphStyle,
                eastAsianFontFamily: run.eastAsianFontFamily)
        }
        if let pPr = readParagraphDefaults(styles) {
            defaults = try DocumentDefaults(
                fontFamily: defaults.fontFamily, fontSize: defaults.fontSize,
                textColor: defaults.textColor, paragraphStyle: try readParagraphStyle(pPr),
                eastAsianFontFamily: defaults.eastAsianFontFamily)
        }
        return defaults
    }

    /// `w:pPrDefault/w:pPr` without the values the writer states as its own defaults (6 pt after,
    /// single line spacing), so they do not count as document formatting.
    static func readParagraphDefaults(_ styles: XmlElement?) -> XmlElement? {
        guard let source = styles?.firstElement(w, "docDefaults")?.firstElement(w, "pPrDefault")?.firstElement(w, "pPr") else {
            return nil
        }
        let pPr = source.copy()
        if let spacing = pPr.firstElement(w, "spacing") {
            if let after = tryPoints(spacing.attribute(w, "after")),
               abs(after - Typography.paragraphSpaceAfter.points) < 1e-9 {
                spacing.removeAttribute(w, "after")
            }
            let rule = spacing.attribute(w, "lineRule")
            if rule == nil || rule == "auto", let line = parseFloat(spacing.attribute(w, "line")), abs(line - 240) < 1e-9 {
                spacing.removeAttribute(w, "line")
                spacing.removeAttribute(w, "lineRule")
            }
            if spacing.attributes.isEmpty {
                pPr.removeChild(spacing)
            }
        }
        return pPr.elements.isEmpty ? nil : pPr
    }

    // MARK: - Named styles

    struct StyleLink {
        let basedOn: String?
        let paragraph: XmlElement?
        let run: XmlElement?
    }

    static func readStyleLinks(_ styles: XmlElement?, _ type: String) -> [String: StyleLink] {
        var result: [String: StyleLink] = [:]
        guard let styles else { return result }
        for style in styles.descendants(w, "style") {
            guard style.attribute(w, "type") == type,
                  let id = style.attribute(w, "styleId"), !id.isEmpty else { continue }
            result[id] = StyleLink(
                basedOn: style.firstElement(w, "basedOn")?.attribute(w, "val"),
                paragraph: style.firstElement(w, "pPr"),
                run: style.firstElement(w, "rPr"))
        }
        return result
    }

    /// Every style's format element merged over its `w:basedOn` chain.
    static func resolveStyleFormats(
        _ links: [String: StyleLink], _ format: (StyleLink) -> XmlElement?
    ) -> [String: XmlElement?] {
        StyleChain.resolveAll(
            Array(links.keys),
            parent: { links[$0]?.basedOn },
            has: { links[$0] != nil },
            base: XmlElement?.none
        ) { parent, id in
            guard let own = links[id].flatMap(format) else { return parent }
            // A copy, because a style is the base of several others.
            guard let parent else { return own.copy() }
            let merged = parent.copy()
            override(merged, own)
            return merged
        }
    }

    /// Lays `own` over `target`: attributes replace, child elements merge recursively.
    static func override(_ target: XmlElement, _ own: XmlElement) {
        for attribute in own.attributes {
            target.setAttribute(attribute.name, attribute.value)
            dropOppositeIndent(target, attribute.name)
        }
        for element in own.elements {
            // Tab stops are a set with clear entries, not a property tree; merge them so an
            // empty w:tabs can remove the inherited set (ADR-0018).
            if element.name.namespace == w && element.name.localName == "tabs" {
                mergeTabStops(target, element)
                continue
            }
            let existing = target.elements.first { $0.name == element.name }
            if let existing, !hasRepeatedNames(existing), !hasRepeatedNames(element) {
                override(existing, element)
            } else {
                if let existing { target.removeChild(existing) }
                target.appendChild(element.copy())
            }
        }
    }

    private static func mergeTabStops(_ target: XmlElement, _ own: XmlElement) {
        let current = target.firstElement(w, "tabs")
        if own.elements.isEmpty {
            if let current { target.removeChild(current) }
            target.appendChild(own.copy())
            return
        }
        guard let current else {
            target.appendChild(own.copy())
            return
        }
        for tab in own.elements(w, "tab") {
            let position = tab.attribute(w, "pos")
            for match in current.elements(w, "tab") where match.attribute(w, "pos") == position {
                current.removeChild(match)
            }
            if tab.attribute(w, "val") != "clear" {
                current.appendChild(tab.copy())
            }
        }
    }

    private static func dropOppositeIndent(_ target: XmlElement, _ attribute: XmlName) {
        guard attribute.namespace == w else { return }
        let opposite: String?
        switch attribute.localName {
        case "firstLine": opposite = "hanging"
        case "hanging": opposite = "firstLine"
        case "left": opposite = "start"
        case "start": opposite = "left"
        case "right": opposite = "end"
        case "end": opposite = "right"
        default: opposite = nil
        }
        if let opposite { target.removeAttribute(w, opposite) }
    }

    private static func hasRepeatedNames(_ element: XmlElement) -> Bool {
        let names = element.elements.map(\.name)
        return Set(names).count != names.count
    }

    /// The named paragraph styles of the document (AC01) with their run formatting.
    static func readNamedStyles(
        _ styles: XmlElement?, _ formats: [String: XmlElement?], _ runFormats: [String: XmlElement?]
    ) throws -> [ParagraphStyle] {
        guard let styles else { return [] }
        var result: [ParagraphStyle] = []
        for style in styles.descendants(w, "style") {
            guard style.attribute(w, "type") == "paragraph",
                  let id = style.attribute(w, "styleId"), !builtInStyleIds.contains(id) else { continue }
            var paragraph = try readParagraphStyle(formats[id] ?? nil)
            if let rPr = runFormats[id] ?? nil {
                paragraph = RunFormat.of(try readTextRun("", rPr)).applyTo(paragraph)
            }
            let link = style.firstElement(w, "link")?.attribute(w, "val")
            paragraph = paragraph.copy {
                $0.styleName = id
                $0.linkedStyleName = (link?.isEmpty ?? true) ? nil : link
            }
            result.append(paragraph)
        }
        return result
    }

    /// The named character styles of the document (AI01).
    static func readCharacterStyles(
        _ styles: XmlElement?, _ formats: [String: XmlElement?]
    ) throws -> [CharacterStyle] {
        guard let styles else { return [] }
        var result: [CharacterStyle] = []
        for style in styles.descendants(w, "style") {
            guard style.attribute(w, "type") == "character",
                  let id = style.attribute(w, "styleId"), !builtInStyleIds.contains(id),
                  let rPr = formats[id] ?? nil else { continue }
            let run = try readTextRun("", rPr)
            let link = style.firstElement(w, "link")?.attribute(w, "val")
            result.append(try CharacterStyle(
                name: id, linkedStyleName: (link?.isEmpty ?? true) ? nil : link,
                bold: run.bold, italic: run.italic, underline: run.underline,
                underlineStyle: run.underlineStyle, underlineColor: run.underlineColor,
                strikethrough: run.strikethrough, baseline: run.baseline,
                allCaps: run.allCaps, smallCaps: run.smallCaps, effects: run.effects, hidden: run.hidden,
                color: run.color, background: run.background, highlight: run.highlight, fontFamily: run.fontFamily,
                fontSize: run.fontSize, border: run.border, kerning: run.kerning,
                characterSpacing: run.characterSpacing, horizontalScaling: run.horizontalScaling,
                position: run.position))
        }
        return result
    }

    /// The formats with the document paragraph defaults underneath.
    static func withParagraphDefaults(
        _ defaults: XmlElement?, _ formats: [String: XmlElement?]
    ) -> [String: XmlElement?] {
        guard let defaults else { return formats }
        var result: [String: XmlElement?] = [:]
        for (id, format) in formats {
            guard let format else {
                result[id] = defaults
                continue
            }
            let merged = defaults.copy()
            override(merged, format)
            result[id] = merged
        }
        return result
    }

    /// The paragraph properties that count for a paragraph: defaults, then its style, then its own.
    static func effectiveParagraphProperties(
        _ pPr: XmlElement?, _ inherited: XmlElement?
    ) -> XmlElement? {
        guard let inherited, let pPr else { return inherited ?? pPr }
        let merged = inherited.copy()
        override(merged, pPr)
        return merged
    }

    // MARK: - Run formatting

    static func readTextRun(_ text: String, _ rPr: XmlElement?) throws -> TextRun {
        let u = rPr?.firstElement(w, "u")
        let underlineStyle: TextUnderlineStyle?
        switch u?.attribute(w, "val") {
        case "double": underlineStyle = .double
        case "dotted": underlineStyle = .dotted
        case "dash": underlineStyle = .dashed
        case "wave": underlineStyle = .wave
        default: underlineStyle = nil
        }
        var characterSpacing: Length?
        if let spacing = tryPoints(rPr?.firstElement(w, "spacing")?.attribute(w, "val")), spacing.isFinite {
            characterSpacing = try Length(points: spacing)
        }
        var horizontalScaling: Double?
        if let value = rPr?.firstElement(w, "w")?.attribute(w, "val"),
           let scaling = parseInteger(value), scaling.isFinite, scaling > 0 {
            horizontalScaling = scaling
        }
        var color: Color?
        if let value = rPr?.firstElement(w, "color")?.attribute(w, "val"),
           value.count == 6, value.allSatisfy({ $0.isASCII && $0.isHexDigit }) {
            color = try? Color(hex: value)
        }
        var fontSize: Length?
        if let value = rPr?.firstElement(w, "sz")?.attribute(w, "val"),
           let halfPoints = parseInteger(value), halfPoints > 0 {
            fontSize = try Length(points: halfPoints / 2.0)
        }
        var fontFamily: String?
        if let ascii = rPr?.firstElement(w, "rFonts")?.attribute(w, "ascii"),
           !ascii.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fontFamily = ascii
        }
        var eastAsianFontFamily: String?
        if let eastAsia = rPr?.firstElement(w, "rFonts")?.attribute(w, "eastAsia"),
           !eastAsia.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            eastAsianFontFamily = eastAsia
        }
        return try TextRun(
            text: text.replacingOccurrences(of: "\u{0B}", with: "\t"),
            bold: rPr?.firstElement(w, "b").map(isOn),
            italic: rPr?.firstElement(w, "i").map(isOn),
            underline: u.map { ($0.attribute(w, "val") ?? "single") != "none" },
            underlineStyle: underlineStyle,
            underlineColor: readHexColor(u?.attribute(w, "color")),
            strikethrough: strikethroughOf(rPr),
            baseline: baselineOf(rPr),
            allCaps: rPr?.firstElement(w, "caps").map(isOn),
            smallCaps: rPr?.firstElement(w, "smallCaps").map(isOn),
            effects: effectsOf(rPr),
            background: readHexColor(rPr?.firstElement(w, "shd")?.attribute(w, "fill")),
            highlight: DocxHighlight.color(named: rPr?.firstElement(w, "highlight")?.attribute(w, "val")),
            kerning: try halfPointLength(rPr?.firstElement(w, "kern")?.attribute(w, "val"), nonnegative: true),
            characterSpacing: characterSpacing,
            horizontalScaling: horizontalScaling,
            position: try halfPointLength(rPr?.firstElement(w, "position")?.attribute(w, "val"), nonnegative: false),
            fontFamily: fontFamily,
            eastAsianFontFamily: eastAsianFontFamily,
            fontSize: fontSize,
            hidden: rPr?.firstElement(w, "vanish").map(isOn),
            border: try readBorder(rPr?.firstElement(w, "bdr")),
            color: color,
            characterStyleName: rPr?.firstElement(w, "rStyle")?.attribute(w, "val"))
    }

    private static func readHexColor(_ value: String?) -> Color? {
        guard let value, value.count == 6, value.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return try? Color(hex: value)
    }

    private static func halfPointLength(_ value: String?, nonnegative: Bool) throws -> Length? {
        guard let value, let halfPoints = parseInteger(value), !nonnegative || halfPoints >= 0 else { return nil }
        return try Length(points: halfPoints / 2.0)
    }

    private static func strikethroughOf(_ rPr: XmlElement?) -> TextStrikethrough? {
        if let strike = rPr?.firstElement(w, "strike") {
            return isOn(strike) ? .single : TextStrikethrough.none
        }
        if let doubleStrike = rPr?.firstElement(w, "dstrike") {
            return isOn(doubleStrike) ? .double : TextStrikethrough.none
        }
        return nil
    }

    private static func baselineOf(_ rPr: XmlElement?) -> TextBaseline? {
        switch rPr?.firstElement(w, "vertAlign")?.attribute(w, "val") {
        case "superscript": return .superscript
        case "subscript": return .subscript
        case nil: return nil
        default: return .normal
        }
    }

    /// A toggle property (`w:b`, `w:i`, …) is on unless its `w:val` says otherwise: Word writes
    /// `<w:b w:val="0"/>` to switch off bold inherited from a style.
    /// The text effects of a run: nil when none of the four properties is present.
    static func effectsOf(_ rPr: XmlElement?) -> TextEffects? {
        var found = false
        var effects: TextEffects = []
        for (name, flag) in [("outline", TextEffects.outline), ("shadow", .shadow), ("emboss", .emboss), ("imprint", .engrave)] {
            if let element = rPr?.firstElement(w, name) {
                found = true
                if isOn(element) { effects.insert(flag) }
            }
        }
        return found ? effects : nil
    }

    static func isOn(_ element: XmlElement) -> Bool {
        !["0", "false", "off", "none"].contains(element.attribute(w, "val") ?? "")
    }

    // MARK: - Paragraph formatting

    static func readParagraphStyle(_ pPr: XmlElement?) throws -> ParagraphStyle {
        guard let pPr else { return .default }
        var style = ParagraphStyle.default

        // Break control and the writing direction: a present element with an explicit off
        // stays false; an absent element inherits.
        if let element = pPr.firstElement(w, "keepNext") { style = style.copy { $0.keepWithNext = isOn(element) } }
        if let element = pPr.firstElement(w, "keepLines") { style = style.copy { $0.keepTogether = isOn(element) } }
        if let element = pPr.firstElement(w, "pageBreakBefore") { style = style.copy { $0.pageBreakBefore = isOn(element) } }
        // Word takes a missing w:widowControl as on; the model keeps only an explicit off (or on below an off).
        if let element = pPr.firstElement(w, "widowControl") { style = style.copy { $0.widowControl = isOn(element) } }
        if let element = pPr.firstElement(w, "autoSpaceDE") { style = style.copy { $0.eastAsianLatinSpacing = isOn(element) } }
        if let element = pPr.firstElement(w, "autoSpaceDN") { style = style.copy { $0.eastAsianDigitSpacing = isOn(element) } }
        if let element = pPr.firstElement(w, "bidi") { style = style.copy { $0.rightToLeft = isOn(element) } }
        if let borders = try readParagraphBorders(pPr.firstElement(w, "pBdr")) { style = style.copy { $0.borders = borders } }
        if let shading = readShading(pPr.firstElement(w, "shd")) { style = style.copy { $0.background = shading } }
        if let tabStops = try readTabStops(pPr.firstElement(w, "tabs")) { style = style.copy { $0.tabStops = tabStops } }

        if let jc = pPr.firstElement(w, "jc")?.attribute(w, "val") {
            let alignment: TextAlignment
            switch jc {
            case "center": alignment = .center
            case "right", "end": alignment = .right
            case "both": alignment = .justify
            default: alignment = .left
            }
            style = style.copy { $0.alignment = alignment }
        }

        // The paragraph mark: its font and size (they set the height of an empty paragraph) and its weight (a list's
        // number has it) are modelled.
        if let markProperties = pPr.firstElement(w, "rPr") {
            let mark = try readTextRun("", markProperties)
            if mark.fontFamily != nil || mark.fontSize != nil || mark.bold != nil {
                style = style.copy {
                    $0.markFontFamily = mark.fontFamily
                    $0.markFontSize = mark.fontSize
                    $0.markBold = mark.bold
                }
            }
        }

        if let spacing = pPr.firstElement(w, "spacing") {
            // Word accepts negative spacing; the model does not, so it is clamped to 0.
            if let before = tryPoints(spacing.attribute(w, "before")) {
                style = try style.with(spaceBefore: Length(points: max(0, before)))
            }
            if let after = tryPoints(spacing.attribute(w, "after")) {
                style = try style.with(spaceAfter: Length(points: max(0, after)))
            }
            // "auto" is a multiple of 240 twips, the other rules a height; 0 is automatic in Word.
            if let line = parseFloat(spacing.attribute(w, "line")), line > 0 {
                let lineSpacing: LineSpacing
                switch spacing.attribute(w, "lineRule") {
                case "atLeast": lineSpacing = try .atLeast(Length(points: line / 20.0))
                case "exact": lineSpacing = try .exactly(Length(points: line / 20.0))
                default: lineSpacing = try .multiple(line / 240.0)
                }
                style = style.with(lineSpacing: lineSpacing)
            }
        }

        if let ind = pPr.firstElement(w, "ind") {
            if let left = tryPoints(ind.attribute(w, "left") ?? ind.attribute(w, "start")) {
                style = style.with(leftIndent: try Length(points: left))
            }
            if let right = tryPoints(ind.attribute(w, "right") ?? ind.attribute(w, "end")) {
                style = style.with(rightIndent: try Length(points: right))
            }
            if let firstLine = tryPoints(ind.attribute(w, "firstLine")) {
                style = style.with(firstLineIndent: try Length(points: firstLine))
            } else if let hanging = tryPoints(ind.attribute(w, "hanging")) {
                style = style.with(firstLineIndent: try Length(points: -hanging))
            }
        }
        return style
    }

    /// A present `w:pBdr` is an explicit border state; all sides nil/none mean "no borders"
    /// (`ParagraphBorders.none`) and must not inherit the borders of the style (ADR-0016).
    private static func readParagraphBorders(_ pBdr: XmlElement?) throws -> ParagraphBorders? {
        guard let pBdr else { return nil }
        return ParagraphBorders(
            top: try readBorder(pBdr.firstElement(w, "top")),
            right: try readBorder(pBdr.firstElement(w, "right")),
            bottom: try readBorder(pBdr.firstElement(w, "bottom")),
            left: try readBorder(pBdr.firstElement(w, "left")))
    }

    static func readBorder(_ element: XmlElement?) throws -> ParagraphBorder? {
        guard let element else { return nil }
        let value = element.attribute(w, "val")
        if value == "none" || value == "nil" { return nil }
        let style: BorderStyle
        switch value {
        case "double": style = .double
        case "dotted": style = .dotted
        case "dashed": style = .dashed
        default: style = .single
        }
        var width: Length?
        if let size = element.attribute(w, "sz"), let eighths = parseInteger(size), eighths > 0 {
            width = try Length(points: eighths / 8.0)
        }
        return try ParagraphBorder(style: style, width: width, color: parseHexColor(element.attribute(w, "color")))
    }

    static func readShading(_ shd: XmlElement?) -> Color? {
        guard let fill = shd?.attribute(w, "fill"), !fill.isEmpty, fill != "auto" else { return nil }
        return parseHexColor(fill)
    }

    private static func readTabStops(_ tabs: XmlElement?) throws -> [TabStop]? {
        guard let tabs else { return nil }
        var stops: [TabStop] = []
        for tab in tabs.elements(w, "tab") {
            // A clear entry removes an inherited stop; it is not a stop of the model (ADR-0018).
            let value = tab.attribute(w, "val")
            if value == "clear" { continue }
            // OOXML allows a stop left of the margin; the model does not.
            guard let position = tryPoints(tab.attribute(w, "pos")), position >= 0 else { continue }
            let alignment: TabStopAlignment
            switch value {
            case "right", "end": alignment = .right
            case "center": alignment = .center
            case "decimal": alignment = .decimal
            default: alignment = .left
            }
            let leader: TabStopLeader
            switch tab.attribute(w, "leader") {
            case "dot": leader = .dot
            case "hyphen": leader = .hyphen
            case "underscore": leader = .underscore
            default: leader = .none
            }
            stops.append(try TabStop(position: Length(points: position), alignment: alignment, leader: leader))
        }
        return stops
    }

    static func parseHexColor(_ value: String?) -> Color? {
        guard let value, !value.isEmpty, value != "auto", value.count == 6 else { return nil }
        return try? Color(hex: value)
    }

    // MARK: - Numbers

    /// Twips (1/20 pt) to points; nil on an invalid value.
    static func tryPoints(_ value: String?) -> Double? {
        guard let value, let twips = parseInteger(value) else { return nil }
        return twips / 20.0
    }

    /// Parses an integer the way .NET's `double.TryParse(..., NumberStyles.Integer)` does:
    /// optional surrounding whitespace, an optional sign and digits only. (Swift's `Double(_:)`
    /// would also accept exponents and "inf"/"nan".)
    static func parseInteger(_ value: String) -> Double? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var body = Substring(trimmed)
        var negative = false
        if let first = body.first, first == "+" || first == "-" {
            negative = first == "-"
            body = body.dropFirst()
        }
        guard !body.isEmpty, body.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        guard let magnitude = Double(body), magnitude.isFinite else { return nil }
        return negative ? -magnitude : magnitude
    }

    /// `double.TryParse(..., NumberStyles.Float)`: a finite decimal number, exponent allowed.
    static func parseFloat(_ value: String?) -> Double? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              trimmed.allSatisfy({ $0.isASCII && ($0.isNumber || "+-.eE".contains($0)) }),
              let number = Double(trimmed), number.isFinite else { return nil }
        return number
    }
}
