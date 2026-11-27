import Foundation
import RegletCore
import RegletXml

/// Reading of formatting from ODT (port of the style parts of the .NET `OdtDocumentReader`):
/// the default style, named character and paragraph styles resolved over
/// `style:parent-style-name`, automatic text styles and the tri-state paragraph and run
/// properties (ADR-0010 to ADR-0018).
enum OdtStyleReading {
    private static let office = OdtNamespaces.office
    private static let text = OdtNamespaces.text
    private static let style = OdtNamespaces.style
    private static let fo = OdtNamespaces.fo

    /// The style names that the writer generates itself and that are therefore not read.
    static let builtInStyleNames: Set<String> = [
        "Standard", "Heading1", "Heading2", "Heading3", "Heading4", "Heading5", "Heading6",
    ]

    // MARK: - Defaults

    private static func defaultStyle(_ styles: XmlElement?) -> XmlElement? {
        styles?.firstElement(office, "styles")?.elements(style, "default-style")
            .first { $0.attribute(style, "family") == "paragraph" }
    }

    static func readDocumentDefaults(_ styles: XmlElement?, paragraphStyle: ParagraphStyle) throws -> DocumentDefaults {
        let base = DocumentDefaults.default
        guard let tp = defaultStyle(styles)?.firstElement(style, "text-properties") else {
            return try DocumentDefaults(
                fontFamily: base.fontFamily, fontSize: base.fontSize, textColor: base.textColor,
                paragraphStyle: paragraphStyle)
        }
        let format = try readCharacterStyle("Standard", tp)
        // ODF stores the family either as a font-face name or as a CSS-style family list.
        return try DocumentDefaults(
            fontFamily: format.fontFamily ?? firstFontFamily(tp.attribute(fo, "font-family")) ?? base.fontFamily,
            fontSize: format.fontSize ?? base.fontSize,
            textColor: format.color ?? base.textColor,
            paragraphStyle: paragraphStyle,
            eastAsianFontFamily: eastAsianFont(tp))
    }

    /// The run properties of the default style other than font, size and color (those are
    /// `DocumentDefaults`).
    static func readDefaultRunProperties(_ styles: XmlElement?) -> XmlElement? {
        guard let tp = defaultStyle(styles)?.firstElement(style, "text-properties") else { return nil }
        let properties = tp.copy()
        properties.removeAttribute(style, "font-name")
        properties.removeAttribute(style, "font-name-asian")
        properties.removeAttribute(fo, "font-family")
        properties.removeAttribute(fo, "font-size")
        properties.removeAttribute(fo, "color")
        return properties.attributes.isEmpty ? nil : properties
    }

    /// The paragraph format of the default style without the writer's own 6 pt after.
    static func readDefaultParagraphFormat(_ styles: XmlElement?) throws -> ParagraphFormat {
        guard let defaultStyle = defaultStyle(styles), var format = try readParagraphFormat(defaultStyle) else {
            return .empty
        }
        // On is the model's default: only an explicit off stays.
        if format.widowControl == true { format.widowControl = nil }
        if let after = format.spaceAfter, abs(after.points - Typography.paragraphSpaceAfter.points) < 1e-9 {
            format.spaceAfter = nil
        }
        return format
    }

    private static func firstFontFamily(_ value: String?) -> String? {
        guard let value else { return nil }
        let first = value.split(separator: ",", omittingEmptySubsequences: false).first.map(String.init) ?? value
        let trimmed = first.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : trimmed
    }

    // MARK: - Character styles

    static func readNamedCharacterStyles(_ styles: XmlElement?, _ defaultFontSize: Length) throws -> [CharacterStyle] {
        guard let container = styles?.firstElement(office, "styles") else { return [] }
        var links: [String: (parent: String?, properties: XmlElement?)] = [:]
        for element in container.elements(style, "style") {
            if element.attribute(style, "family") == "text", let name = element.attribute(style, "name"), !name.isEmpty {
                links[name] = (element.attribute(style, "parent-style-name"), element.firstElement(style, "text-properties"))
            }
        }
        let resolved = resolveTextStyles(links, [])
        var result: [CharacterStyle] = []
        for element in container.elements(style, "style") {
            guard element.attribute(style, "family") == "text",
                  let name = element.attribute(style, "name"), !name.isEmpty else { continue }
            let parent = element.attribute(style, "parent-style-name").flatMap { resolved[$0]?.properties }
            result.append(try readCharacterStyle(
                name, mergeProperties(parent, element.firstElement(style, "text-properties")), defaultFontSize))
        }
        return result
    }

    static func mergeProperties(_ parent: XmlElement?, _ own: XmlElement?) -> XmlElement? {
        if parent == nil && own == nil { return nil }
        let merged = XmlElement(name: XmlName(namespace: style, localName: "text-properties", prefix: "style"))
        for attribute in parent?.attributes ?? [] { merged.setAttribute(attribute.name, attribute.value) }
        for attribute in own?.attributes ?? [] { merged.setAttribute(attribute.name, attribute.value) }
        return merged
    }

    /// An automatic or named text style: its own resolved properties and the named character style
    /// it derives from (whose formatting stays in the style definition).
    struct TextStyle {
        let properties: XmlElement?
        let namedName: String?
        var namedFontSize: Length?
    }

    static func readTextStyles(_ content: XmlElement, _ characterStyles: [CharacterStyle]) -> [String: TextStyle] {
        let named = Set(characterStyles.map(\.name))
        var links: [String: (parent: String?, properties: XmlElement?)] = [:]
        for element in content.descendants(style, "style") {
            guard element.attribute(style, "family") == "text",
                  let name = element.attribute(style, "name"), !name.isEmpty else { continue }
            // An automatic text style inherits from a named one via style:parent-style-name; files
            // of older versions of this library used style:text-style-name.
            links[name] = (
                element.attribute(style, "parent-style-name") ?? element.attribute(style, "text-style-name"),
                element.firstElement(style, "text-properties"))
        }
        var result: [String: TextStyle] = [:]
        for characterStyle in characterStyles {
            // Only the reference: the formatting lives in the style definition (as in DOCX), so a
            // later change of the style reaches the runs.
            // shortcut: a named character style cannot switch a paragraph-style toggle off; the
            // model's CharacterStyle has no "not set" state.
            result[characterStyle.name] = TextStyle(
                properties: nil, namedName: characterStyle.name, namedFontSize: characterStyle.fontSize)
        }
        let resolved = resolveTextStyles(links, named)
        for name in links.keys {
            let (properties, namedParent) = resolved[name] ?? (nil, nil)
            let namedFontSize = namedParent.flatMap { parent in characterStyles.last { $0.name == parent }?.fontSize }
            result[name] = TextStyle(properties: properties, namedName: namedParent, namedFontSize: namedFontSize)
        }
        return result
    }

    /// Every text style resolved over its parent chain; a named parent ends the chain as a reference.
    private static func resolveTextStyles(
        _ links: [String: (parent: String?, properties: XmlElement?)], _ named: Set<String>
    ) -> [String: (properties: XmlElement?, namedName: String?)] {
        StyleChain.resolveAll(
            Array(links.keys),
            parent: { links[$0]?.parent },
            has: { links[$0] != nil },
            stop: { named.contains($0) ? (properties: XmlElement?.none, namedName: Optional($0)) : nil },
            base: (properties: XmlElement?.none, namedName: String?.none)
        ) { parent, name in
            (mergeProperties(parent.properties, links[name]?.properties), parent.namedName)
        }
    }

    /// The text effects of a text-properties element; nil when it has none of the three attributes.
    private static func effectsOf(_ tp: XmlElement?) -> TextEffects? {
        let outline = attribute(tp, style, "text-outline")
        let shadow = attribute(tp, fo, "text-shadow")
        let relief = attribute(tp, style, "font-relief")
        if outline == nil && shadow == nil && relief == nil { return nil }
        var effects: TextEffects = []
        if outline == "true" { effects.insert(.outline) }
        if let shadow, shadow != "none" { effects.insert(.shadow) }
        if relief == "embossed" { effects.insert(.emboss) }
        if relief == "engraved" { effects.insert(.engrave) }
        return effects
    }

    private static func attribute(_ properties: XmlElement?, _ namespace: String, _ localName: String) -> String? {
        properties?.attribute(namespace, localName)
    }

    static func readCharacterStyle(
        _ name: String, _ tp: XmlElement?, _ inheritedFontSize: Length? = nil
    ) throws -> CharacterStyle {
        let lineThrough = attribute(tp, style, "text-line-through-style")
        let strikethrough: TextStrikethrough?
        switch lineThrough {
        case nil: strikethrough = nil
        case "double": strikethrough = .double
        case "none": strikethrough = TextStrikethrough.none
        default: strikethrough = attribute(tp, style, "text-line-through-type") == "double" ? .double : .single
        }
        let family = tp?.attribute(style, "font-name")
        var fontSize: Length?
        if let tp, let size = parseLength(tp.attribute(fo, "font-size")), size.points > 0 { fontSize = size }
        return try CharacterStyle(
            name: name,
            bold: attribute(tp, fo, "font-weight").map(isBold),
            italic: attribute(tp, fo, "font-style").map { $0 == "italic" || $0 == "oblique" },
            underline: attribute(tp, style, "text-underline-style").map { $0 != "none" },
            underlineStyle: underlineStyleOf(tp),
            underlineColor: parseColor(attribute(tp, style, "text-underline-color")),
            strikethrough: strikethrough,
            baseline: readBaseline(attribute(tp, style, "text-position")),
            allCaps: attribute(tp, fo, "text-transform").map { $0 == "uppercase" },
            smallCaps: attribute(tp, fo, "font-variant").map { $0 == "small-caps" },
            effects: effectsOf(tp),
            hidden: attribute(tp, text, "display").map { $0 == "none" },
            color: tp.flatMap { parseColor($0.attribute(fo, "color")) },
            // shortcut: ODT writes background and highlight to fo:background-color, so a highlight
            // reads back as a background; split them when the model needs the difference.
            background: tp.flatMap { parseColor($0.attribute(fo, "background-color")) },
            fontFamily: family.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 },
            fontSize: fontSize,
            border: try parseBorder(attribute(tp, fo, "border")),
            // ODF has a boolean, the model a minimum font size: "true" is kerning from every size,
            // "false" cannot switch an inherited kerning off.
            kerning: attribute(tp, style, "letter-kerning") == "true" ? .zero : nil,
            characterSpacing: readLetterSpacing(attribute(tp, fo, "letter-spacing")),
            horizontalScaling: readTextScale(attribute(tp, style, "text-scale")),
            position: try readPosition(tp, inheritedFontSize))
    }

    private static func readLetterSpacing(_ value: String?) -> Length? {
        value?.trimmingCharacters(in: .whitespaces) == "normal" ? .zero : parseLength(value)
    }

    private static func underlineStyleOf(_ properties: XmlElement?) -> TextUnderlineStyle? {
        guard let value = attribute(properties, style, "text-underline-style") else { return nil }
        if value == "none" { return TextUnderlineStyle.none }
        if attribute(properties, style, "text-underline-type") == "double" || value == "double" { return .double }
        switch value {
        case "dotted": return .dotted
        case "dash", "dashed": return .dashed
        case "wave": return .wave
        default: return nil
        }
    }

    private static func readTextScale(_ value: String?) -> Double? {
        guard let value, value.hasSuffix("%"), let scale = parseFloat(String(value.dropLast())), scale > 0 else { return nil }
        return scale
    }

    private static func readBaseline(_ value: String?) -> TextBaseline? {
        switch value?.split(separator: " ", omittingEmptySubsequences: true).first {
        case "super": return .superscript
        case "sub": return .subscript
        case "0%": return .normal
        default: return nil
        }
    }

    private static func readPosition(_ properties: XmlElement?, _ inheritedFontSize: Length?) throws -> Length? {
        guard let value = attribute(properties, style, "text-position")?
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).first.map(String.init),
              value.hasSuffix("%"), let percent = parseFloat(String(value.dropLast())) else { return nil }
        // An explicit zero switches off a shift inherited from the paragraph style.
        if percent == 0 { return .zero }
        guard let fontSize = parseLength(attribute(properties, fo, "font-size")) ?? inheritedFontSize,
              fontSize.points > 0 else { return nil }
        let points = fontSize.points * (percent / 100.0)
        return points.isFinite ? try Length(points: points) : nil
    }

    /// The character style as run formatting.
    static func runOf(_ style: CharacterStyle, _ characterStyleName: String?, eastAsianFontFamily: String? = nil) -> TextRun {
        var format = RunFormat.of(style)
        format.eastAsianFontFamily = eastAsianFontFamily
        return format.toRun("", characterStyleName: characterStyleName)
    }

    /// The font of a text style for East Asian characters (`style:font-name-asian`), if any.
    static func eastAsianFont(_ properties: XmlElement?) -> String? {
        guard let family = attribute(properties, style, "font-name-asian"),
              !family.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return family
    }

    /// The run formatting of a span: its own properties over the named style it derives from.
    static func formatOf(_ textStyle: TextStyle, _ inheritedFontSize: Length?) throws -> TextRun {
        // A numeric baseline shift is a percentage of the effective font size: the span's own
        // style may inherit it from a named character style or the paragraph.
        let fontSize = parseLength(attribute(textStyle.properties, fo, "font-size"))
            ?? textStyle.namedFontSize ?? inheritedFontSize
        return runOf(try readCharacterStyle("span", textStyle.properties, fontSize), textStyle.namedName,
                     eastAsianFontFamily: eastAsianFont(textStyle.properties))
    }

    static func format(_ text: String, _ format: TextRun) -> TextRun {
        RunFormat.of(format).toRun(text, characterStyleName: format.characterStyleName)
    }

    static func isBold(_ weight: String) -> Bool {
        if weight == "bold" { return true }
        guard let numeric = Int(weight.trimmingCharacters(in: .whitespaces)) else { return false }
        return numeric >= 600
    }

    // MARK: - Paragraph styles

    struct ParagraphStyleLink {
        let masterPage: String?
        let parent: String?
        let format: ParagraphFormat?
        let textProperties: XmlElement?
    }

    static func readParagraphStyles(_ content: XmlElement?, _ styles: XmlElement?) throws -> [String: ParagraphStyleLink] {
        var result: [String: ParagraphStyleLink] = [:]
        for root in [styles, content] {
            guard let root else { continue }
            for element in root.descendants(style, "style") {
                guard element.attribute(style, "family") == "paragraph",
                      let name = element.attribute(style, "name") else { continue }
                result[name] = ParagraphStyleLink(
                    masterPage: element.attribute(style, "master-page-name"),
                    parent: element.attribute(style, "parent-style-name"),
                    format: try readParagraphFormat(element),
                    textProperties: element.firstElement(style, "text-properties"))
            }
        }
        return result
    }

    /// The named paragraph styles of `office:styles` with their run formatting (AC01, ADR-0010).
    static func readNamedStyles(
        _ styles: XmlElement?, _ links: [String: ParagraphStyleLink], _ runFormats: [String: TextRun]
    ) throws -> [ParagraphStyle] {
        guard let container = styles?.firstElement(office, "styles") else { return [] }
        let parents = ParagraphFormatResolver(links, defaults: .empty)
        var result: [ParagraphStyle] = []
        for element in container.elements(style, "style") {
            guard element.attribute(style, "family") == "paragraph",
                  let name = element.attribute(style, "name"), !builtInStyleNames.contains(name) else { continue }
            let parent = element.attribute(style, "parent-style-name").map { parents.resolve($0) } ?? .empty
            var paragraph = try ParagraphFormat.merge(parent, try readParagraphFormat(element) ?? .empty)
                .toStyle().with(styleName: name)
            // ADR-0010: the run formatting of the style belongs to its definition.
            if let runFormat = runFormats[name] {
                paragraph = RunFormat.of(runFormat).applyTo(paragraph)
            }
            result.append(paragraph)
        }
        return result
    }

    /// The paragraph formats of all styles along their parent chain over the defaults. Each style is
    /// resolved once (StyleChain), so a crafted long chain costs linear time; a style left out (the
    /// writer's own heading style) ends the chain like a missing one.
    final class ParagraphFormatResolver {
        private let styles: [String: ParagraphStyleLink]
        private let defaults: ParagraphFormat
        private var all: [String: ParagraphFormat]?
        private var excluding: [String: [String: ParagraphFormat]] = [:]

        init(_ styles: [String: ParagraphStyleLink], defaults: ParagraphFormat) {
            self.styles = styles
            self.defaults = defaults
        }

        func resolve(_ name: String) -> ParagraphFormat {
            if all == nil { all = build(nil) }
            return all?[name] ?? defaults
        }

        func resolve(_ name: String, excluding excluded: String) -> ParagraphFormat {
            if excluding[excluded] == nil { excluding[excluded] = build(excluded) }
            return excluding[excluded]?[name] ?? defaults
        }

        private func build(_ excluded: String?) -> [String: ParagraphFormat] {
            StyleChain.resolveAll(
                Array(styles.keys),
                parent: { [styles] in styles[$0]?.parent },
                has: { [styles] in $0 != excluded && styles[$0] != nil },
                base: defaults
            ) { [styles] parent, name in ParagraphFormat.merge(parent, styles[name]?.format ?? .empty) }
        }
    }

    /// The run formatting each paragraph style gives its text, resolved over the parent chain and
    /// the default style.
    static func readParagraphRunFormats(
        _ styles: [String: ParagraphStyleLink], _ defaults: XmlElement?, _ defaultFontSize: Length
    ) throws -> [String: TextRun] {
        let properties = StyleChain.resolveAll(
            Array(styles.keys),
            parent: { styles[$0]?.parent },
            has: { styles[$0] != nil },
            base: defaults
        ) { parent, name in mergeProperties(parent, styles[name]?.textProperties) }
        var result: [String: TextRun] = [:]
        for name in styles.keys where !name.isEmpty {
            result[name] = runOf(try readCharacterStyle(name, properties[name] ?? defaults, defaultFontSize), nil,
                                 eastAsianFontFamily: eastAsianFont(properties[name] ?? defaults))
        }
        return result
    }

    // MARK: - Paragraph format

    /// Direct formatting of a paragraph style; every value is "not set" when absent.
    struct ParagraphFormat: Equatable {
        var alignment: TextAlignment?
        var leftIndent: Length?
        var rightIndent: Length?
        var firstLineIndent: Length?
        var spaceBefore: Length?
        var spaceAfter: Length?
        var lineSpacing: LineSpacing?
        var background: Color?
        var rightToLeft: Bool?
        var breakBefore: Bool?
        var keepWithNext: Bool?
        var keepTogether: Bool?
        var tabStops: [TabStop]?
        var borders: ParagraphBorders?
        var widowControl: Bool?
        var autoSpace: Bool?

        static let empty = ParagraphFormat()

        static func merge(_ parent: ParagraphFormat, _ child: ParagraphFormat) -> ParagraphFormat {
            ParagraphFormat(
                alignment: child.alignment ?? parent.alignment,
                leftIndent: child.leftIndent ?? parent.leftIndent,
                rightIndent: child.rightIndent ?? parent.rightIndent,
                firstLineIndent: child.firstLineIndent ?? parent.firstLineIndent,
                spaceBefore: child.spaceBefore ?? parent.spaceBefore,
                spaceAfter: child.spaceAfter ?? parent.spaceAfter,
                lineSpacing: child.lineSpacing ?? parent.lineSpacing,
                background: child.background ?? parent.background,
                rightToLeft: child.rightToLeft ?? parent.rightToLeft,
                breakBefore: child.breakBefore ?? parent.breakBefore,
                keepWithNext: child.keepWithNext ?? parent.keepWithNext,
                keepTogether: child.keepTogether ?? parent.keepTogether,
                tabStops: child.tabStops ?? parent.tabStops,
                borders: child.borders ?? parent.borders,
                widowControl: child.widowControl ?? parent.widowControl,
                autoSpace: child.autoSpace ?? parent.autoSpace)
        }

        func toStyle() throws -> ParagraphStyle {
            var tabs: [TabStop]?
            if let tabStops {
                // ODF counts from the paragraph indent, the model from the margin.
                let indent = leftIndent?.points ?? 0
                tabs = try tabStops.map {
                    try TabStop(position: Length(points: $0.position.points + indent), alignment: $0.alignment, leader: $0.leader)
                }
            }
            // ODF allows negative vertical margins; the model does not.
            return try ParagraphStyle(
                alignment: alignment,
                spaceBefore: try spaceBefore.map { try Length(points: max(0, $0.points)) },
                spaceAfter: try spaceAfter.map { try Length(points: max(0, $0.points)) },
                leftIndent: leftIndent, rightIndent: rightIndent, firstLineIndent: firstLineIndent,
                lineSpacing: lineSpacing, borders: borders, background: background,
                keepWithNext: keepWithNext, keepTogether: keepTogether, pageBreakBefore: breakBefore,
                widowControl: widowControl, eastAsianLatinSpacing: autoSpace, eastAsianDigitSpacing: autoSpace,
                tabStops: tabs, rightToLeft: rightToLeft)
        }
    }

    /// Widow and orphan control: on when either keeps lines, off when those stated are 0, else not stated.
    static func readWidowControl(_ properties: XmlElement) -> Bool? {
        func lines(_ name: String) -> Int? { properties.attribute(fo, name).flatMap { Int($0) } }
        let (widows, orphans) = (lines("widows"), lines("orphans"))
        if (widows ?? 0) > 0 || (orphans ?? 0) > 0 { return true }
        return widows != nil || orphans != nil ? false : nil
    }

    static func readParagraphFormat(_ element: XmlElement) throws -> ParagraphFormat? {
        guard let properties = element.firstElement(style, "paragraph-properties") else { return nil }
        func flag(_ value: String?, on: String, off: String) -> Bool? {
            value == on ? true : value == off ? false : nil
        }
        var lineSpacing = parseLineHeight(properties.attribute(fo, "line-height"))
        if lineSpacing == nil, let atLeast = parseLength(properties.attribute(style, "line-height-at-least")), atLeast.points > 0 {
            lineSpacing = try .atLeast(atLeast)
        }
        if lineSpacing == nil {
            lineSpacing = parseLineHeight(properties.attribute(style, "line-height")) // written by earlier versions
        }
        let writingMode = properties.attribute(style, "writing-mode")
        let format = ParagraphFormat(
            alignment: parseAlignment(properties.attribute(fo, "text-align")),
            leftIndent: parseLength(properties.attribute(fo, "margin-left")),
            rightIndent: parseLength(properties.attribute(fo, "margin-right")),
            firstLineIndent: parseLength(properties.attribute(fo, "text-indent")),
            spaceBefore: parseLength(properties.attribute(fo, "margin-top")),
            spaceAfter: parseLength(properties.attribute(fo, "margin-bottom")),
            lineSpacing: lineSpacing,
            background: parseColor(properties.attribute(fo, "background-color")),
            rightToLeft: writingMode == "rl-tb" ? true : (writingMode == "lr-tb" || writingMode == "lr") ? false : nil,
            breakBefore: flag(properties.attribute(fo, "break-before"), on: "page", off: "auto"),
            keepWithNext: flag(properties.attribute(fo, "keep-with-next"), on: "always", off: "auto"),
            keepTogether: flag(properties.attribute(fo, "keep-together"), on: "always", off: "auto"),
            tabStops: try readTabStops(properties.firstElement(style, "tab-stops")),
            borders: try readParagraphBorders(properties),
            widowControl: readWidowControl(properties),
            autoSpace: flag(properties.attribute(style, "text-autospace"), on: "ideograph-alpha", off: "none"))
        return format == .empty ? nil : format
    }

    /// Present border attributes are an explicit border state; all "none" values mean "no
    /// borders" (`ParagraphBorders.none`) and must not inherit the style (ADR-0016).
    private static func readParagraphBorders(_ properties: XmlElement) throws -> ParagraphBorders? {
        var present = false
        func side(_ name: String) throws -> ParagraphBorder? {
            guard let value = properties.attribute(fo, name) else { return nil }
            present = true
            return try parseBorder(value)
        }
        let top = try side("border-top")
        let right = try side("border-right")
        let bottom = try side("border-bottom")
        let left = try side("border-left")
        return present ? ParagraphBorders(top: top, right: right, bottom: bottom, left: left) : nil
    }

    private static func readTabStops(_ tabStops: XmlElement?) throws -> [TabStop]? {
        guard let tabStops else { return nil }
        var stops: [TabStop] = []
        for tab in tabStops.elements(style, "tab-stop") {
            guard let position = parseLength(tab.attribute(style, "position")), position.points >= 0 else { continue }
            let alignment: TabStopAlignment
            switch tab.attribute(style, "type") {
            case "center": alignment = .center
            case "right": alignment = .right
            case "char": alignment = .decimal
            default: alignment = .left
            }
            let leader: TabStopLeader
            switch tab.attribute(style, "leader-text") {
            case ".": leader = .dot
            case "-": leader = .hyphen
            case "_": leader = .underscore
            default: leader = .none
            }
            stops.append(try TabStop(position: position, alignment: alignment, leader: leader))
        }
        return stops
    }

    static func parseBorder(_ value: String?) throws -> ParagraphBorder? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let parts = value.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2 else { return nil }
        let width = parseLength(parts[0])?.points ?? 0.5
        guard width > 0 else { return nil }
        let borderStyle: BorderStyle
        switch parts[1].lowercased() {
        case "double": borderStyle = .double
        case "dotted": borderStyle = .dotted
        case "dashed": borderStyle = .dashed
        case "none", "hidden": return nil
        default: borderStyle = .single
        }
        return try ParagraphBorder(
            style: borderStyle, width: Length(points: width), color: parts.count > 2 ? parseColor(parts[2]) : nil)
    }

    // MARK: - Values

    static func parseAlignment(_ value: String?) -> TextAlignment? {
        switch value {
        case "center": return .center
        case "right", "end": return .right
        case "justify": return .justify
        case "left", "start": return .left
        default: return nil
        }
    }

    /// Parses an ODF length like the .NET `ParseLength`: a recognized unit always yields a value
    /// (the number is 0 when unparseable); an unrecognized or missing unit yields nil.
    static func parseLength(_ value: String?) -> Length? {
        guard let raw = value?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        func number(_ text: Substring) -> Double { parseFloat(String(text)) ?? 0 }
        if raw.hasSuffix("pt") { return try? Length(points: number(raw.dropLast(2))) }
        if raw.hasSuffix("cm") { return try? Length(centimeters: number(raw.dropLast(2))) }
        if raw.hasSuffix("mm") { return try? Length(millimeters: number(raw.dropLast(2))) }
        if raw.hasSuffix("in") { return try? Length(inches: number(raw.dropLast(2))) }
        if raw.hasSuffix("pc") { return try? Length(points: number(raw.dropLast(2)) * 12) }
        if raw.hasSuffix("px") { return try? Length(points: number(raw.dropLast(2)) * 0.75) }
        return nil
    }

    /// A percentage is a multiple, a length an exact height.
    static func parseLineHeight(_ value: String?) -> LineSpacing? {
        guard let raw = value?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if raw.hasSuffix("%") {
            guard let percent = parseFloat(String(raw.dropLast())), percent > 0 else { return nil }
            return try? .multiple(percent / 100.0)
        }
        guard let length = parseLength(raw), length.points > 0 else { return nil }
        return try? .exactly(length)
    }

    static func parseColor(_ value: String?) -> Color? {
        guard let raw = value, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              raw.lowercased() != "transparent" else { return nil }
        return try? Color(hex: raw)
    }

    /// `double.TryParse(..., NumberStyles.Float)` with a finite result.
    static func parseFloat(_ value: String) -> Double? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              trimmed.allSatisfy({ $0.isASCII && ($0.isNumber || "+-.eE".contains($0)) }),
              let number = Double(trimmed), number.isFinite else { return nil }
        return number
    }
}
