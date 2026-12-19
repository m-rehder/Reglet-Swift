import Foundation
import RegletCore

/// Builds the RTF text of a document. The body is written first, so the font, colour, list and author tables of the
/// header hold what the body used. Paragraphs and runs state their formatting in full after `\pard\plain`: an RTF reader
/// does not take it from the style sheet, which names the styles only (with their formatting for Word's list).
final class RtfBuilder {
    private struct Marker {
        let list: Int
        let level: Int
        let text: String
        let spec: NumberingLevel
    }

    private static let firstNamedStyle = 7
    private static let emptyBand = HeaderFooter(blocks: [])
    private static let hex = Array("0123456789ABCDEF".utf8)

    private let document: PortableDocument
    private let limits: ResourceLimits
    private let handler: UnsupportedFeatureHandler
    private let isCancelled: () -> Bool

    private var out = ""
    private var fonts: [String] = []
    private var fontIndex: [String: Int] = [:]
    private var colors: [Color] = []
    private var colorIndex: [Color: Int] = [:]
    private var authors = ["Unknown"]
    private var styleIndex: [String: Int] = [:]
    private var characterStyleIndex: [String: Int] = [:]
    private var lists: [NumberingDefinition] = []
    private var listIndex: [String: Int] = [:]
    private let counters = ListCounters()
    private let numbering: NumberingLookup
    private let spacing = ParagraphSpacing()
    private var reported = Set<String>()
    private let bookmarkRanges: Set<String>
    private let comments: CommentScan.Info
    private let revisions: RevisionScan.Info
    private var bodyMarks = Set<ObjectIdentifier>()
    private var openComments: [Int: Comment] = [:]
    private var openRevisions: [TrackedChange] = []
    private let applyDefaults: Bool
    private let evenAndOdd: Bool
    private var headerSeen = false
    private var footerSeen = false

    // Two tables in a row would join in RTF: the second one gets an empty paragraph before it, as Word does.
    private var afterTable = false

    private var tableDepth = 0
    private var listLevel = 0
    private var inBody = true
    private var pendingBreak: String?
    // Text boxes wait for the next paragraph, which anchors them as in Word.
    private var pendingShapes: [(shape: DrawingShape, area: PositionedArea?)] = []

    // Where the last paragraph's \par ends, so a cell's last paragraph can end with \cell instead.
    private var lastParagraphEnd = -1

    init(_ document: PortableDocument, limits: ResourceLimits, handler: UnsupportedFeatureHandler, isCancelled: @escaping () -> Bool) {
        self.document = document
        self.limits = limits
        self.handler = handler
        self.isCancelled = isCancelled
        numbering = NumberingLookup(document.numbering)
        bookmarkRanges = BookmarkScan.collect(document).rangeNames
        comments = CommentScan.collect(document)
        revisions = RevisionScan.collect(document)
        applyDefaults = document.sourcePackage == nil
        evenAndOdd = document.sections.contains { $0.evenHeader != nil || $0.evenFooter != nil }
    }

    func build() throws -> String {
        for comment in comments.body { bodyMarks.insert(ObjectIdentifier(comment)) }
        for change in revisions.body { bodyMarks.insert(ObjectIdentifier(change)) }
        fontIndex[document.defaults.fontFamily] = 0
        fonts.append(document.defaults.fontFamily)
        for level in HeadingLevel.allCases {
            styleIndex[Heading.styleName(for: level)] = level.rawValue
        }
        for style in document.styles {
            if let name = style.styleName, !name.isEmpty, styleIndex[name] == nil {
                styleIndex[name] = Self.firstNamedStyle + styleIndex.count - 6
            }
        }

        // Character styles are numbered after the paragraph styles (one number space in RTF).
        let nextStyle = styleIndex.values.max()! + 1
        for style in document.characterStyles where characterStyleIndex[style.name] == nil {
            characterStyleIndex[style.name] = nextStyle + characterStyleIndex.count
        }

        let body = try self.body()
        let styles = try styleSheet()
        let listTables = listTable()

        var rtf = "{\\rtf1\\ansi\\ansicpg1252\\deff0\\uc1\n"
        rtf.reserveCapacity(body.utf8.count + 4096)
        rtf += "{\\fonttbl"
        for (i, font) in fonts.enumerated() {
            rtf += "{\\f\(i)\\fnil\\fcharset0 \(Self.name(font));}"
        }
        rtf += "}\n{\\colortbl;"
        for color in colors {
            rtf += "\\red\(color.red)\\green\(color.green)\\blue\(color.blue);"
        }
        // The default character formatting, so a reader knows the size the runs are written against.
        let defaultSize = max(1, Int((document.defaults.fontSize.points * 2).rounded(.toNearestOrEven)))
        rtf += "}\n{\\*\\defchp\\f0\\fs\(defaultSize)}\n"
        rtf += styles + listTables
        if authors.count > 1 {
            rtf += "{\\*\\revtbl"
            for author in authors { rtf += "{\(Self.name(author));}" }
            rtf += "}\n"
        }

        rtf += info()
        let first = document.sections[0]
        let (width, height) = Self.pageDimensions(first)
        rtf += "\\paperw\(width)\\paperh\(height)"
            + "\\margl\(Self.twips(first.margins.left))\\margr\(Self.twips(first.margins.right))"
            + "\\margt\(Self.twips(first.margins.top))\\margb\(Self.twips(first.margins.bottom))"
            + "\\deftab720\\widowctrl\\ftnbj\\aenddoc\\fet2"
        if !document.defaults.addParagraphSpacing {
            // The gap between two paragraphs is the larger of their spaces, as Word lays out a DOCX without
            // w:doNotUseHTMLParagraphAutoSpacing (and writes this word for it); without it Word adds them up.
            rtf += "\\htmautsp"
        }
        // The tab after a list number goes to the item's hanging indent, as Word lays out a DOCX (and writes this word
        // for it); without it Word takes the next tab stop, a right-aligned one at the end of a contents line included.
        rtf += "\\noindnmbrts"
        if evenAndOdd { rtf += "\\facingp" }
        if let language = language() { rtf += "\\deflang\(language)" }
        rtf += "\n" + body + "}\n"
        return rtf
    }

    // MARK: - header tables

    private func info() -> String {
        let metadata = document.metadata
        var info = "{\\info"
        func add(_ keyword: String, _ value: String?) {
            if let value, !value.isEmpty { info += "{\\\(keyword) \(Self.escape(value))}" }
        }
        add("title", metadata.title)
        add("subject", metadata.subject)
        add("author", metadata.author)
        add("keywords", metadata.keywords.flatMap { $0.isEmpty ? nil : $0.joined(separator: ", ") })
        if let created = metadata.created {
            let parts = Self.utc.dateComponents([.year, .month, .day, .hour, .minute], from: created)
            info += "{\\creatim\\yr\(parts.year!)\\mo\(parts.month!)\\dy\(parts.day!)\\hr\(parts.hour!)\\min\(parts.minute!)}"
        }
        info += "}\n"

        // Sorted by name: a dictionary has no order of its own.
        if let properties = metadata.customProperties, !properties.isEmpty {
            info += "{\\*\\userprops"
            for (name, value) in properties.sorted(by: { $0.key < $1.key }) {
                info += "{\\propname \(Self.escape(name))}\\proptype30{\\staticval \(Self.escape(value))}"
            }
            info += "}\n"
        }
        for (name, value) in (metadata.variables ?? [:]).sorted(by: { $0.key < $1.key }) {
            info += "{\\*\\docvar {\(Self.escape(name))}{\(Self.escape(value))}}\n"
        }
        return info
    }

    private func language() -> Int? {
        guard let language = document.metadata.language, !language.isEmpty else { return nil }
        #if canImport(Darwin)
        // Apple's table takes "de_DE" for the tag "de-DE"; 0 is a language Windows has no number for.
        let lcid = Int(NSLocale.windowsLocaleCode(fromLocaleIdentifier: language.replacingOccurrences(of: "-", with: "_")))
        return lcid == 0 || lcid == 4096 || lcid == 127 ? nil : lcid
        #else
        // shortcut: without Apple's table of Windows language numbers the document language is not written; add a table
        // of our own when \deflang is needed on Linux.
        return nil
        #endif
    }

    private func styleSheet() throws -> String {
        var sheet = "{\\stylesheet{\\s0\\snext0 Normal;}\n"
        for level in HeadingLevel.allCases {
            let name = Heading.styleName(for: level)
            let style = Self.headingStyle(document.styles.first { $0.styleName == name } ?? .default, level)
            sheet += "{\\s\(level.rawValue)\\outlinelevel\(level.rawValue - 1)"
            paragraphProperties(&sheet, style, compact: false)
            runProperties(&sheet, RunFormatResolver.resolve(TextRun(text: ""), paragraphStyle: style, characterStyle: nil))
            sheet += "\\sbasedon0\\snext0 heading \(level.rawValue);}\n"
        }
        for style in document.styles {
            guard let name = style.styleName, !name.isEmpty, let index = styleIndex[name], index >= Self.firstNamedStyle else { continue }
            sheet += "{\\s\(index)"
            paragraphProperties(&sheet, style, compact: false)
            runProperties(&sheet, RunFormatResolver.resolve(TextRun(text: ""), paragraphStyle: style, characterStyle: nil))
            sheet += "\\sbasedon0\\snext0 \(Self.name(name));}\n"
        }
        // In the order of the document's character styles (.NET's dictionary keeps the order they were added in).
        var written = Set<String>()
        for style in document.characterStyles where written.insert(style.name).inserted {
            guard let number = characterStyleIndex[style.name] else { continue }
            sheet += "{\\*\\cs\(number)\\additive" + characterStyleProperties(style) + " " + Self.name(style.name) + ";}\n"
        }
        return sheet + "}\n"
    }

    private func listTable() -> String {
        if lists.isEmpty { return "" }
        var table = "{\\*\\listtable"
        for (index, definition) in lists.enumerated() {
            table += "\n{\\list\\listtemplateid\(index + 1)"
            for level in 0..<NumberingDefinition.maxLevels {
                let spec = definition.levels[level]
                let bullet = spec.kind == .bullet
                let format: Int
                if bullet {
                    format = 23
                } else {
                    switch spec.format {
                    case .upperRoman: format = 1
                    case .lowerRoman: format = 2
                    case .upperLetter: format = 3
                    case .lowerLetter: format = 4
                    case .decimalZero: format = 22
                    default: format = 0
                    }
                }
                table += "{\\listlevel\\levelnfc\(format)\\levelnfcn\(format)\\leveljc0\\leveljcn0\\levelfollow\(Self.follow(spec.suffix))"
                    + "\\levelstartat\(bullet ? 1 : spec.start)"
                if !bullet && spec.legalNumbering { table += "\\levellegal1" }
                table += bullet
                    ? "{\\leveltext\\'01" + Self.escape(spec.label ?? Self.bulletText(level)) + ";}{\\levelnumbers;}"
                    : Self.levelText(spec.label ?? ListNumbers.defaultPattern(level))
                if spec.numberBold { table += "\\b" }
                if let color = spec.numberColor { table += "\\cf\(colorIndex(color))" }
                table += "\\fi\(Self.twips(points: ListIndents.firstLine(spec)))\\li\(Self.twips(points: ListIndents.left(spec, level)))}"
            }
            table += "\\listid\(index + 1)}"
        }
        table += "}\n{\\*\\listoverridetable"
        for index in lists.indices {
            table += "{\\listoverride\\listid\(index + 1)\\listoverridecount0\\ls\(index + 1)}"
        }
        return table + "}\n"
    }

    /// RTF's \levelfollow: 0 a tab, 1 a space, 2 nothing.
    private static func follow(_ suffix: ListSuffix) -> Int {
        switch suffix {
        case .space: return 1
        case .nothing: return 2
        default: return 0
        }
    }

    // MARK: - body

    private func body() throws -> String {
        for (index, section) in document.sections.enumerated() {
            if index > 0 {
                try flushBreak()
                out += "\\sect\n"
            }
            try sectionProperties(section)
            try blocks(section.blocks, Self.available(section))
        }
        try flushBreak()
        return out
    }

    private func sectionProperties(_ section: Section) throws {
        let (width, height) = Self.pageDimensions(section)
        out += "\\sectd"
        switch section.startType {
        case .continuous: out += "\\sbknone"
        case .oddPage: out += "\\sbkodd"
        case .evenPage: out += "\\sbkeven"
        default: out += "\\sbkpage"
        }
        out += "\\pgwsxn\(width)\\pghsxn\(height)"
            + "\\marglsxn\(Self.twips(section.margins.left))\\margrsxn\(Self.twips(section.margins.right))"
            + "\\margtsxn\(Self.twips(section.margins.top))\\margbsxn\(Self.twips(section.margins.bottom))"
            + "\\headery\(Self.twips(section.headerDistance ?? Typography.headerFooterDistance))"
            + "\\footery\(Self.twips(section.footerDistance ?? Typography.headerFooterDistance))"
        if section.orientation == .landscape { out += "\\lndscpsxn" }
        if let start = section.pageNumberStart { out += "\\pgnrestart\\pgnstarts\(start)" }
        switch section.pageNumberFormat {
        case .lowerRoman?: out += "\\pgnlcrm"
        case .upperRoman?: out += "\\pgnucrm"
        case .lowerLetter?: out += "\\pgnlcltr"
        case .upperLetter?: out += "\\pgnucltr"
        default: break
        }
        if let columns = section.textColumns, columns > 1 { out += "\\cols\(columns)" }
        if let numbering = section.lineNumbering {
            out += "\\linemod\(numbering.countBy)\\linex\(Self.twips(numbering.distance))\\linestarts\(numbering.start)"
            switch numbering.restart {
            case .continuous: out += "\\linecont"
            case .newSection: out += "\\linerestart"
            default: out += "\\lineppage"
            }
        }
        if section.firstHeader != nil || section.firstFooter != nil { out += "\\titlepg" }
        if section.pageBorders != nil { try report("page borders") }
        out += "\n"

        // A section without a band inherits the previous section's, so it gets an empty one once an earlier section had
        // one; and even pages are a setting of the whole document, so a section without even bands repeats its default.
        let even = evenAndOdd
        let available = Self.available(section)
        let header = section.header ?? (headerSeen ? Self.emptyBand : nil)
        let footer = section.footer ?? (footerSeen ? Self.emptyBand : nil)
        headerSeen = headerSeen || section.header != nil
        footerSeen = footerSeen || section.footer != nil
        try band(even ? "headerr" : "header", header, available)
        try band(even ? "footerr" : "footer", footer, available)
        try band("headerl", even ? section.evenHeader ?? header : nil, available)
        try band("footerl", even ? section.evenFooter ?? footer : nil, available)
        try band("headerf", section.firstHeader, available)
        try band("footerf", section.firstFooter, available)
    }

    private func band(_ keyword: String, _ band: HeaderFooter?, _ available: Double) throws {
        guard let band else { return }
        out += "{\\\(keyword)\n"
        let outer = inBody
        inBody = false
        let scope = spacing.enterCompact()
        try withExtendedLifetime(scope) { try blocks(band.blocks, available) }
        try flushBreak()
        inBody = outer
        out += "}\n"
    }

    private static func available(_ section: Section) -> Double {
        max(1, Double(pageDimensions(section).width - twips(section.margins.left) - twips(section.margins.right)) / 20)
    }

    private static func pageDimensions(_ section: Section) -> (width: Int, height: Int) {
        let landscape = section.orientation == .landscape
        let width = landscape ? section.pageSize.height : section.pageSize.width
        let height = landscape ? section.pageSize.width : section.pageSize.height
        return (twips(width), twips(height))
    }

    private func blocks(_ list: [Block], _ available: Double) throws {
        if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
        ReaderGuard.ensureStack()
        for block in list { try self.block(block, available) }
    }

    private func block(_ block: Block, _ available: Double) throws {
        switch block {
        case let paragraph as Paragraph:
            try self.paragraph(effectiveStyle(of: paragraph), paragraph.inlines, compact: spacing.isCompact(paragraph), nil)
        case let heading as Heading:
            try paragraph(Self.headingStyle(heading.style, heading.level), heading.inlines, compact: false, nil,
                          outline: heading.level.rawValue - 1)
        case let list as ListBlock:
            try self.list(list, available)
        case let table as TableBlock:
            try flushBreak()
            if afterTable { try paragraph(Self.tight(.default), [], compact: true, nil) }
            try self.table(table, available)
            afterTable = true
        case let image as ImageBlock:
            try paragraph(.default, [InlineImage(image)], compact: spacing.isCompact(Self.probe), nil)
        case let contents as TableOfContents:
            if let title = contents.title, !title.isEmpty {
                var style = ParagraphStyle.default
                style.bold = true
                style.fontSize = Typography.headingSize(.level1)
                try paragraph(style, [TextRun(text: title)], compact: false, nil)
            }
            let tocCode = "TOC \\o \"1-\(contents.maxLevel)\" \\h \\z \\u"
            if let entries = contents.entries, !entries.isEmpty {
                // The entries the source showed are the field's result, as Word writes it: the field opens in the
                // first entry and closes after the last.
                for (index, entry) in entries.enumerated() {
                    try paragraph(effectiveStyle(of: entry), entry.inlines, compact: spacing.isCompact(entry), nil,
                                  before: index == 0 ? "{\\field{\\*\\fldinst " + Self.escape(tocCode) + "}{\\fldrslt " : nil,
                                  after: index == entries.count - 1 ? "}}" : nil)
                }
                break
            }
            try paragraph(.default, [try Field(instruction: tocCode, result: "")], compact: false, nil)
            try notice("a table of contents is written as a field without entries; Word fills it when the fields are updated.")
        case let shape as DrawingShape where !(shape.content ?? []).isEmpty:
            if shape.kind != .textBox { try notice("a shape with text is written as a text box.") }
            pendingShapes.append((shape, nil))
        case let area as PositionedArea:
            // RTF has no groups: each text box of the area floats on its own at its place in the area.
            try notice("a positioned area is written as separate text boxes.")
            for item in area.items {
                if !(item.content ?? []).isEmpty {
                    pendingShapes.append((item, area))
                } else {
                    try report("a shape without text in a positioned area")
                }
            }
        case let field as FormField where (field.kind == .text || field.kind == .dropDown) && !(field.value ?? "").isEmpty:
            // RTF form fields are not written: the value a text or choice field shows stays as text, as in plain text.
            try notice("a text or choice form field is written as the text of its value.")
            try paragraph(.default, [TextRun(text: field.value!)], compact: spacing.isCompact(Self.probe), nil)
        case is PageBreak:
            try flushBreak()
            pendingBreak = "\\page"
        case is ColumnBreak:
            try flushBreak()
            pendingBreak = "\\column"
        default:
            try report(String(describing: type(of: block)))
        }
    }

    // A paragraph of no list, to ask the spacing whether a block outside a paragraph is compact (in a table or band).
    private static let probe = Paragraph(inlines: [])

    private static func tight(_ style: ParagraphStyle) -> ParagraphStyle {
        var result = style
        result.spaceAfter = .zero
        return result
    }

    /// A break the model holds as a block is written at the start of the next paragraph, as Word does.
    private func flushBreak() throws {
        if pendingBreak != nil || !pendingShapes.isEmpty { try paragraph(Self.tight(.default), [], compact: true, nil) }
    }

    private func effectiveStyle(of paragraph: Paragraph) -> ParagraphStyle {
        let resolved = ParagraphStyleResolver.tryResolve(
            paragraph.style, sourceBase: paragraph.sourceStyleBase, styles: document.styles, sourceStyles: document.sourceStyles)
        if resolved.inheritedBase != nil { return resolved.effective }
        return applyDefaults || paragraph.style.styleName == nil
            ? ParagraphStyleResolver.applyDefaults(paragraph.style, document.defaults.paragraphStyle)
            : paragraph.style
    }

    private static func headingStyle(_ style: ParagraphStyle, _ level: HeadingLevel) -> ParagraphStyle {
        var result = style
        result.bold = style.bold ?? true
        result.fontSize = style.fontSize ?? Typography.headingSize(level)
        result.spaceBefore = style.spaceBefore ?? Typography.headingSpaceBefore
        result.spaceAfter = style.spaceAfter ?? Typography.headingSpaceAfter
        result.keepWithNext = style.keepWithNext ?? true
        return result
    }

    /// A paragraph; `marker` holds the list (table index, level) and marker text of a list item's first paragraph.
    private func paragraph(_ style: ParagraphStyle, _ inlines: [Inline], compact: Bool, _ marker: Marker?, outline: Int? = nil,
                           before: String? = nil, after: String? = nil) throws {
        afterTable = false
        let start = out.utf8.count
        out += "\\pard\\plain"
        if tableDepth > 0 {
            out += "\\intbl"
            if tableDepth > 1 { out += "\\itap\(tableDepth)" }
        }
        if let name = style.styleName, !name.isEmpty, let index = styleIndex[name] { out += "\\s\(index)" }
        if let outline { out += "\\outlinelevel\(outline)" }
        paragraphProperties(&out, style, compact: compact)
        if let marker {
            // A list paragraph states even a zero indent, as Word does: without it a reader may take the level's.
            if (style.leftIndent?.points ?? 0) == 0 { out += "\\li0" }
            if (style.firstLineIndent?.points ?? 0) == 0 { out += "\\fi0" }
            out += "\\ls\(marker.list)\\ilvl\(marker.level)"
        }

        // The paragraph mark takes the paragraph's run formatting under its own font (its size sets the height of an
        // empty line); a list's number has the mark's formatting, as in Word.
        let mark = RunFormatResolver.resolve(
            try TextRun(text: "", bold: style.markBold, fontFamily: style.markFontFamily, fontSize: style.markFontSize),
            paragraphStyle: style, characterStyle: nil)
        runProperties(&out, mark)
        out += " "
        let properties = String(out.utf8.dropFirst(start))!
        if let marker {
            // The marker as text for readers without list tables; RTF readers that know them skip \listtext.
            out += "{\\listtext\\pard\\plain"
            runProperties(&out, try TextRun(
                text: "", bold: marker.spec.numberBold || mark.bold == true, fontFamily: mark.fontFamily,
                fontSize: mark.fontSize, color: marker.spec.numberColor ?? mark.color))
            out += " " + Self.escape(marker.text)
            switch marker.spec.suffix {
            case .space: out += " "
            case .nothing: break
            default: out += "\\tab"
            }
            out += "}"
        }
        if let pending = pendingBreak {
            out += pending + " "
            pendingBreak = nil
        }
        if !pendingShapes.isEmpty {
            let shapes = pendingShapes
            pendingShapes.removeAll()
            for (shape, area) in shapes { try self.shape(shape, area) }
        }
        // (before and after: the start and end of a field whose result runs over several paragraphs)
        if let before { out += before }
        try self.inlines(inlines, style)
        if let after {
            // The field's group began in an earlier paragraph: closing it restores that paragraph's formatting, so
            // this one's is stated again before its mark, as Word writes it.
            out += after + properties
        }

        // A tracked change without an end ends with its paragraph.
        openRevisions.removeAll { !revisions.endedIds.contains($0.id) }
        out += "\\par\n"
        lastParagraphEnd = out.utf8.count
    }

    private func paragraphProperties(_ output: inout String, _ style: ParagraphStyle, compact: Bool) {
        switch style.alignment ?? .left {
        case .center: output += "\\qc"
        case .right: output += "\\qr"
        case .justify: output += "\\qj"
        default: output += "\\ql"
        }
        if style.rightToLeft == true { output += "\\rtlpar" }
        Self.twip(&output, "\\li", style.leftIndent)
        Self.twip(&output, "\\ri", style.rightIndent)
        Self.twip(&output, "\\fi", style.firstLineIndent)
        Self.twip(&output, "\\sb", style.spaceBefore)
        output += "\\sa\(Self.twips(points: ParagraphSpacing.spaceAfter(style, compact: compact)))"
        if let lineSpacing = style.lineSpacing {
            switch lineSpacing.rule {
            case .multiple: output += "\\sl\(Int((lineSpacing.factor * 240).rounded(.toNearestOrEven)))\\slmult1"
            case .atLeast: output += "\\sl\(Self.twips(lineSpacing.height))\\slmult0"
            case .exactly: output += "\\sl-\(Self.twips(lineSpacing.height))\\slmult0"
            }
        }
        if style.keepWithNext == true { output += "\\keepn" }
        if style.keepTogether == true { output += "\\keep" }
        if style.pageBreakBefore == true { output += "\\pagebb" }
        if let widows = style.widowControl { output += widows ? "\\widctlpar" : "\\nowidctlpar" }
        for tab in style.tabStops ?? [] {
            switch tab.alignment {
            case .center: output += "\\tqc"
            case .right: output += "\\tqr"
            case .decimal: output += "\\tqdec"
            default: break
            }
            switch tab.leader {
            case .dot: output += "\\tldot"
            case .hyphen: output += "\\tlhyph"
            case .underscore: output += "\\tlul"
            default: break
            }
            output += "\\tx\(Self.twips(tab.position))"
        }
        if let borders = style.borders {
            border(&output, "\\brdrt", borders.top)
            border(&output, "\\brdrl", borders.left)
            border(&output, "\\brdrb", borders.bottom)
            border(&output, "\\brdrr", borders.right)
        }
        if let background = style.background { output += "\\cbpat\(colorIndex(background))" }
    }

    private func border(_ output: inout String, _ side: String, _ border: ParagraphBorder?) {
        guard let border, border.style != .none else { return }
        output += side
        switch border.style {
        case .double: output += "\\brdrdb"
        case .dotted: output += "\\brdrdot"
        case .dashed: output += "\\brdrdash"
        default: output += "\\brdrs"
        }
        // RTF limits a border to 75 twips (3.75 pt).
        output += "\\brdrw\(min(max(Self.twips(border.width), 1), 75))\\brdrcf\(colorIndex(border.color))"
    }

    /// The formatting a character style sets (font and size only when it sets them).
    private func characterStyleProperties(_ style: CharacterStyle) -> String {
        var text = ""
        runProperties(&text, RunFormatResolver.resolve(TextRun(text: ""), paragraphStyle: nil, characterStyle: style))
        // runProperties begins with \fN\fsN: a style that sets neither leaves them to the run.
        let units = Array(text.utf8)
        var fontEnd = 0
        while !(units[fontEnd] == 0x5C && units[fontEnd + 1] == 0x66 && units[fontEnd + 2] == 0x73) { fontEnd += 1 }
        var sizeEnd = fontEnd + 3
        while sizeEnd < units.count, units[sizeEnd] >= 0x30, units[sizeEnd] <= 0x39 { sizeEnd += 1 }
        func part(_ range: Range<Int>) -> String { String(decoding: units[range], as: UTF8.self) }
        return (RunFormatResolver.fontName(style.fontFamily) == nil ? "" : part(0..<fontEnd))
            + (style.fontSize == nil ? "" : part(fontEnd..<sizeEnd))
            + part(sizeEnd..<units.count)
    }

    private func runProperties(_ output: inout String, _ run: TextRun) {
        output += "\\f\(fontIndex(run.fontFamily ?? document.defaults.fontFamily))"
        output += "\\fs\(max(1, Int(((run.fontSize ?? document.defaults.fontSize).points * 2).rounded(.toNearestOrEven))))"
        let color = run.color ?? document.defaults.textColor
        if color != .black { output += "\\cf\(colorIndex(color))" }
        if run.bold == true { output += "\\b" }
        if run.italic == true { output += "\\i" }
        switch run.underlineStyle {
        case .single?: output += "\\ul"
        case .double?: output += "\\uldb"
        case .dotted?: output += "\\uld"
        case .dashed?: output += "\\uldash"
        case .wave?: output += "\\ulwave"
        default: break
        }
        if let underlineColor = run.underlineColor, let underline = run.underlineStyle, underline != .none {
            output += "\\ulc\(colorIndex(underlineColor))"
        }
        switch run.strikethrough {
        case .single?: output += "\\strike"
        case .double?: output += "\\striked1"
        default: break
        }
        switch run.baseline {
        case .superscript?: output += "\\super"
        case .subscript?: output += "\\sub"
        default: break
        }
        if run.allCaps == true { output += "\\caps" }
        if run.smallCaps == true { output += "\\scaps" }
        if run.hidden == true { output += "\\v" }
        if let effects = run.effects {
            if effects.contains(.outline) { output += "\\outl" }
            if effects.contains(.shadow) { output += "\\shad" }
            if effects.contains(.emboss) { output += "\\embo" }
            if effects.contains(.engrave) { output += "\\impr" }
        }
        if let background = run.background { output += "\\chcbpat\(colorIndex(background))" }
        if let highlight = run.highlight { output += "\\highlight\(colorIndex(highlight))" }
        if let spacing = run.characterSpacing { output += "\\expndtw\(Self.twips(spacing))" }
        if let scaling = run.horizontalScaling { output += "\\charscalex\(Int(scaling.rounded(.toNearestOrEven)))" }
        if let position = run.position, position.points != 0 {
            output += (position.points > 0 ? "\\up" : "\\dn") + "\(Int((abs(position.points) * 2).rounded(.toNearestOrEven)))"
        }
        if let kerning = run.kerning { output += "\\kerning\(Int((kerning.points * 2).rounded(.toNearestOrEven)))" }
        if let border = run.border {
            output += "\\chbrdr"
            self.border(&output, "", border)
        }
    }

    // MARK: - inline content

    private func inlines(_ list: [Inline], _ style: ParagraphStyle) throws {
        for inline in list {
            switch inline {
            case let run as TextRun:
                try self.run(run, style)
            case let link as Hyperlink:
                let target = link.target
                if !ReaderGuard.isAllowedLinkTarget(target) {
                    try report("a link with a disallowed target (kept as text)")
                    try inlines(link.inlines, style)
                    break
                }
                let instruction = target.hasPrefix("#")
                    ? "HYPERLINK \\l \"" + Self.fieldText(String(target.dropFirst())) + "\""
                    : "HYPERLINK \"" + Self.fieldText(target) + "\""
                // A link to a bookmark carries an empty data field, as Word writes it: without one, Word rebuilds
                // the field while it reads the file, and a page reference inside it (a table of contents entry)
                // is calculated before there are pages and shows 1.
                out += "{\\field{\\*\\fldinst \(Self.escape(instruction))" + (target.hasPrefix("#") ? "{\\*\\datafield }" : "")
                    + "}{\\fldrslt "
                try inlines(link.inlines, style)
                out += "}}"
            case let bookmark as Bookmark:
                out += "{\\*\\bkmkstart \(Self.escape(bookmark.name))}"
                if !bookmarkRanges.contains(bookmark.name) { out += "{\\*\\bkmkend \(Self.escape(bookmark.name))}" }
            case let end as BookmarkEnd:
                out += "{\\*\\bkmkend \(Self.escape(end.name))}"
            case let image as InlineImage:
                try picture(image.image)
            case let note as Footnote:
                try self.note(note, style)
            case is PageNumberField:
                try field("PAGE", "1", style)
            case is PageCountField:
                try field("NUMPAGES", "1", style)
            case let date as DateField:
                try field(DatePicture.instruction(date), DatePicture.format(date.value ?? Date(), date.format), style)
            case let property as DocPropertyField:
                try field("DOCPROPERTY " + Self.fieldArgument(property.name), document.metadata.customProperties?[property.name], style)
            case let variable as DocVariableField:
                try field("DOCVARIABLE " + Self.fieldArgument(variable.name), document.metadata.variables?[variable.name], style)
            case let pageRef as PageRefField:
                try field("PAGEREF " + Self.fieldArgument(pageRef.bookmarkName) + " \\h", pageRef.result ?? "1", style)
            case let field as Field:
                try self.field(field.instruction.trimmingCharacters(in: .whitespacesAndNewlines), field.result, style)
            case let entry as IndexEntry:
                let text = entry.subText.map { entry.text + ":" + $0 } ?? entry.text
                out += "{\\field{\\*\\fldinst \(Self.escape("XE " + Self.fieldArgument(text, always: true)))}{\\fldrslt }}"
            case is AlignmentTab:
                try notice("an alignment tab is written as a tab.")
                out += "\\tab "
            case let comment as Comment:
                try commentStart(comment, style)
            case let end as CommentEnd:
                if let open = openComments.removeValue(forKey: end.id) { try annotation(open, style) }
            case let change as TrackedChange:
                if inBody, bodyMarks.contains(ObjectIdentifier(change)) {
                    openRevisions.append(change)
                } else {
                    try report("a tracked change outside the body text")
                }
            case let end as TrackedChangeEnd:
                openRevisions.removeAll { $0.id == end.id }
            default:
                try report(String(describing: type(of: inline)))
            }
        }
    }

    private func run(_ raw: TextRun, _ style: ParagraphStyle) throws {
        if raw.text.isEmpty { return }
        let run = RunFormatResolver.resolve(
            raw, paragraphStyle: style, characterStyle: RunFormatResolver.find(document.characterStyles, raw.characterStyleName))
        // \plain: a run states its own formatting and inherits nothing switched on at the paragraph mark. Its
        // character style is named as well (Word, for one, does not show the Hyperlink style of a table of
        // contents entry, but does show the same formatting given directly).
        out += "{\\plain"
        if let characterStyle = raw.characterStyleName, let number = characterStyleIndex[characterStyle] {
            out += "\\cs\(number)"
        }
        runProperties(&out, run)
        revision()
        out += " " + Self.escape(run.text) + "}"
    }

    /// The run belongs to the innermost open tracked change: inserted or deleted text by its author.
    private func revision() {
        guard let change = openRevisions.last else { return }
        let deletion = change.kind == .deletion
        out += deletion ? "\\deleted" : "\\revised"
        var author = authors.firstIndex(of: change.author) ?? -1
        if author < 0 {
            author = authors.count
            authors.append(change.author)
        }
        out += (deletion ? "\\revauthdel" : "\\revauth") + "\(author)"
        if let date = change.date { out += (deletion ? "\\revdttmdel" : "\\revdttm") + "\(Self.dttm(date))" }
    }

    private func field(_ instruction: String, _ result: String?, _ style: ParagraphStyle) throws {
        out += "{\\field{\\*\\fldinst \(Self.escape(instruction))}{\\fldrslt "
        if let result, !result.isEmpty { try run(TextRun(text: result), style) }
        out += "}}"
    }

    /// A link target inside the quotes of a field: a backslash is the field's escape character, so it is doubled.
    private static func fieldText(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "%22")
    }

    /// A field argument; a name with spaces or quotes is quoted to stay one argument.
    private static func fieldArgument(_ name: String, always: Bool = false) -> String {
        always || name.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "\\" })
            ? "\"" + name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
            : name
    }

    private func note(_ note: Footnote, _ style: ParagraphStyle) throws {
        let mark = RunFormatResolver.resolve(TextRun(text: ""), paragraphStyle: style, characterStyle: nil)
        out += "{"
        runProperties(&out, mark)
        out += "\\super\\chftn}{\\footnote"
        if note.kind == .endnote { out += "\\ftnalt" }
        out += "\n"

        // A note's paragraphs are not in the table or list around its reference.
        let (depth, outer, last) = (tableDepth, inBody, lastParagraphEnd)
        (tableDepth, inBody) = (0, false)
        pendingBreak = nil
        let scope = spacing.enterCompact()
        try withExtendedLifetime(scope) {
            var marked = false
            for block in note.blocks {
                if !marked, let paragraph = block as? Paragraph {
                    // The note's own number starts its first paragraph.
                    try noteParagraph(effectiveStyle(of: paragraph), paragraph.inlines)
                    marked = true
                } else {
                    try self.block(block, Self.available(document.sections[0]))
                }
            }
            if !marked { try noteParagraph(.default, []) }
        }
        // A break left at the end of the note has no paragraph after it in the note; it must not move into the text.
        (tableDepth, inBody, lastParagraphEnd, pendingBreak) = (depth, outer, last, nil)
        if !pendingShapes.isEmpty {
            try report("a text box at the end of a note")
            pendingShapes.removeAll()
        }
        out += "}"
    }

    // ---- text boxes ----

    /// A text box as Word writes it: a shape group with its position, wrap, fill and outline, and its blocks in \shptxt.
    /// The RTF reader reads it back as a floating text box.
    private func shape(_ shape: DrawingShape, _ area: PositionedArea?) throws {
        // An item of a positioned area is placed in the area, and the area by its own anchors and wrap.
        let left = Self.twips(shape.offsetX ?? .zero) + (area.map { Self.twips($0.offsetX ?? .zero) } ?? 0)
        let top = Self.twips(shape.offsetY ?? .zero) + (area.map { Self.twips($0.offsetY ?? .zero) } ?? 0)
        let horizontal = area?.horizontalRelativeTo ?? shape.horizontalRelativeTo
        let vertical = area?.verticalRelativeTo ?? shape.verticalRelativeTo
        let shapeWrap = area.map { $0.wrap == .none ? .topAndBottom : $0.wrap } ?? shape.wrap
        out += "{\\shp{\\*\\shpinst\\shpleft\(left)\\shptop\(top)"
        out += "\\shpright\(left + Self.twips(shape.width))\\shpbottom\(top + Self.twips(shape.height))"
        switch horizontal {
        case .page: out += "\\shpbxpage"
        case .margin: out += "\\shpbxmargin"
        default: out += "\\shpbxcolumn"
        }
        switch vertical {
        case .page: out += "\\shpbypage"
        case .margin: out += "\\shpbymargin"
        default: out += "\\shpbypara"
        }
        let wrap: Int
        switch shapeWrap {
        case .topAndBottom: wrap = 1
        case .through: wrap = 4
        case .behind, .inFront: wrap = 3
        default: wrap = 2
        }
        out += "\\shpwr\(wrap)\\shpfblwtxt\(shapeWrap == .behind ? 1 : 0)"
        let aligned = area.map { $0.horizontalAlignment != nil || $0.verticalAlignment != nil }
            ?? (shape.horizontalAlignment != nil || shape.verticalAlignment != nil)
        if aligned {
            try notice("the alignment of a text box is written as its offset.")
        }

        // Colours are 0x00BBGGRR.
        func bgr(_ color: Color) -> Int { Int(color.red) | (Int(color.green) << 8) | (Int(color.blue) << 16) }
        func property(_ name: String, _ value: Int) { out += "{\\sp{\\sn \(name)}{\\sv \(value)}}" }
        property("shapeType", 202)
        property("fFilled", shape.fill == nil ? 0 : 1)
        if let fill = shape.fill { property("fillColor", bgr(fill)) }
        property("fLine", shape.outline == nil ? 0 : 1)
        if let outline = shape.outline {
            property("lineColor", bgr(outline))
            property("lineWidth", Int((shape.outlineWidth.points * 12700).rounded(.toNearestOrEven)))
        }
        if let insets = shape.textInsets {
            for (name, inset) in [("dxTextLeft", insets.left), ("dyTextTop", insets.top), ("dxTextRight", insets.right), ("dyTextBottom", insets.bottom)] {
                property(name, Int((inset.points * 12700).rounded(.toNearestOrEven)))
            }
        }
        if shape.growsWithText { property("fFitShapeToText", 1) }
        out += "{\\shptxt "

        // The box's paragraphs are not in the table or list around its anchor; a list in it starts at the top level.
        let (depth, outer, last, pending, level) = (tableDepth, inBody, lastParagraphEnd, pendingBreak, listLevel)
        (tableDepth, pendingBreak, listLevel) = (0, nil, 0)
        try blocks(shape.content ?? [], shape.width.points)
        try flushBreak()
        (tableDepth, inBody, lastParagraphEnd, pendingBreak, listLevel) = (depth, outer, last, pending, level)
        out += "}}}"
    }

    private func noteParagraph(_ style: ParagraphStyle, _ inlines: [Inline]) throws {
        let mark = RunFormatResolver.resolve(TextRun(text: ""), paragraphStyle: style, characterStyle: nil)
        out += "\\pard\\plain"
        paragraphProperties(&out, style, compact: true)
        out += "{"
        runProperties(&out, mark)
        out += "\\super\\chftn}{"
        runProperties(&out, mark)
        out += " }"
        try self.inlines(inlines, style)
        out += "\\par\n"
    }

    private func commentStart(_ comment: Comment, _ style: ParagraphStyle) throws {
        guard inBody, bodyMarks.contains(ObjectIdentifier(comment)) else {
            try report("a comment outside the body text")
            return
        }
        out += "{\\*\\atrfstart \(comment.id)}"
        if comments.endedIds.contains(comment.id) {
            openComments[comment.id] = comment
        } else {
            try annotation(comment, style)
        }
    }

    /// The end of a commented range and the annotation with its replies, each one in its own group.
    private func annotation(_ comment: Comment, _ style: ParagraphStyle) throws {
        out += "{\\*\\atrfend \(comment.id)}"
        let mark = RunFormatResolver.resolve(TextRun(text: ""), paragraphStyle: style, characterStyle: nil)
        for each in [comment] + comment.replies {
            out += "{\\*\\atnid \(Self.escape(each.initials ?? Self.initials(each.author)))}"
            out += "{\\*\\atnauthor \(Self.escape(each.author))}"
            out += "{"
            runProperties(&out, mark)
            out += "\\chatn}{\\*\\annotation"
            if each === comment { out += "{\\*\\atnref \(comment.id)}" }
            if let date = each.date { out += "{\\*\\atndate \(Self.dttm(date))}" }
            for text in each.paragraphs { out += "\\pard\\plain{\\chatn}" + Self.escape(text) + "\\par" }
            out += "}"
        }
        if !comment.replies.isEmpty || comment.resolved {
            try notice("comment replies are written as comments of their own, a resolved state is not kept.")
        }
    }

    private static func initials(_ author: String) -> String {
        String(author.split(separator: " ", omittingEmptySubsequences: true).compactMap(\.first))
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// The packed date and time of Word's binary format (DTTM), which RTF uses for revisions and comments.
    private static func dttm(_ value: Date) -> Int64 {
        let parts = utc.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: value)
        return Int64(parts.minute!) | (Int64(parts.hour!) << 6) | (Int64(parts.day!) << 11) | (Int64(parts.month!) << 16)
            | (Int64(parts.year! - 1900) << 20) | (Int64(parts.weekday! - 1) << 29)
    }

    // MARK: - pictures

    private func picture(_ original: ImageBlock) throws {
        try ImageGuard.check(original, limits: limits)
        var image = original
        if image.mediaType == .svg {
            guard let fallback = image.rasterFallback else {
                try report("an SVG image without a raster fallback")
                return
            }
            image = fallback
        }
        if image.wrap != .none { try notice("a floating image is written in line.") }
        if image.crop != nil { try report("image cropping") }

        let (width, height) = try ImageLayout.resolve(image)
        let pixels = try ImageMetadataReader.read(data: image.data, mediaType: image.mediaType)
        out += "{\\pict" + (image.mediaType == .jpeg ? "\\jpegblip" : "\\pngblip")
            + "\\picw\(pixels.pixelWidth)\\pich\(pixels.pixelHeight)"
            + "\\picwgoal\(Self.twips(width))\\pichgoal\(Self.twips(height))\n"
        var line: [UInt8] = []
        line.reserveCapacity(129)
        var offset = 0
        while offset < image.data.count {
            line.removeAll(keepingCapacity: true)
            for byte in image.data[offset..<min(offset + 64, image.data.count)] {
                line.append(Self.hex[Int(byte >> 4)])
                line.append(Self.hex[Int(byte & 15)])
            }
            line.append(10)
            out += String(decoding: line, as: UTF8.self)
            offset += 64
        }
        out += "}"
    }

    // MARK: - lists

    private func list(_ list: ListBlock, _ available: Double) throws {
        let definition = try numbering.definition(list)
        let index: Int
        if let existing = listIndex[definition.name] {
            index = existing
        } else {
            lists.append(definition)
            index = lists.count
            listIndex[definition.name] = index
        }
        let level = max(list.nestingLevel, listLevel + 1)
        let ilvl = min(max(level - 1, 0), NumberingDefinition.maxLevels - 1)
        let spec = definition.levels[ilvl]
        let parent = listLevel
        listLevel = level
        let scope = spacing.enterList(list)
        try withExtendedLifetime(scope) {
            for item in list.items {
                var marked = false
                for block in item.blocks {
                    if !marked, let paragraph = block as? Paragraph {
                        let marker = Marker(list: index, level: ilvl, text: counters.next(definition, ilvl, bullet: Self.bulletText(ilvl)), spec: spec)
                        try self.paragraph(try Self.listStyle(effectiveStyle(of: paragraph), spec, ilvl, hanging: true), paragraph.inlines,
                                           compact: spacing.isCompact(paragraph), marker)
                        marked = true
                    } else if !marked, let heading = block as? Heading {
                        let marker = Marker(list: index, level: ilvl, text: counters.next(definition, ilvl, bullet: Self.bulletText(ilvl)), spec: spec)
                        try self.paragraph(try Self.listStyle(Self.headingStyle(heading.style, heading.level), spec, ilvl, hanging: true), heading.inlines,
                                           compact: false, marker, outline: heading.level.rawValue - 1)
                        marked = true
                    } else if let continuation = block as? Paragraph {
                        // Further paragraphs of the item line up with its text.
                        try paragraph(try Self.listStyle(effectiveStyle(of: continuation), spec, ilvl, hanging: false), continuation.inlines,
                                      compact: spacing.isCompact(continuation), nil)
                    } else {
                        try self.block(block, available)
                    }
                }
                // An item that only holds nested lists (as Word writes deeper ODT levels) has no number of its own, as in
                // DOCX and PDF: an empty numbered paragraph would count and shift the later numbers.
                if !marked && !(!item.blocks.isEmpty && item.blocks.allSatisfy({ $0 is ListBlock })) {
                    let marker = Marker(list: index, level: ilvl, text: counters.next(definition, ilvl, bullet: Self.bulletText(ilvl)), spec: spec)
                    try paragraph(try Self.listStyle(.default, spec, ilvl, hanging: true), [], compact: true, marker)
                }
            }
        }
        listLevel = parent
    }

    /// The indents of an item's paragraph at its level (`ListIndents`): the numbered one takes the level's first-line
    /// indent unless it has its own; further paragraphs line up with the item's text.
    private static func listStyle(_ style: ParagraphStyle, _ spec: NumberingLevel, _ level: Int, hanging: Bool) throws -> ParagraphStyle {
        var result = style
        result.leftIndent = try Length(points: ListIndents.itemLeft(spec, level, style))
        if hanging { result.firstLineIndent = try Length(points: ListIndents.itemFirstLine(spec, style)) }
        return result
    }

    /// A numbered level's \leveltext and \levelnumbers: the pattern's %1 to %9 become the characters 0 to 8, and
    /// \levelnumbers gives where each stands (the length character being 0).
    private static func levelText(_ pattern: String) -> String {
        // UTF-16 units, as .NET indexes the string.
        let units = Array(pattern.utf16)
        var text = ""
        var numbers = ""
        var length = 0
        var literal: [UInt16] = []
        func flush() {
            // Escaped together, so a surrogate pair stays one character.
            text += escape(String(decoding: literal, as: UTF16.self))
            literal.removeAll()
        }
        var index = 0
        while index < units.count && length < 255 {
            let unit = units[index]
            length += 1
            if unit == 0x25, index + 1 < units.count, units[index + 1] >= 0x31, units[index + 1] <= 0x39 {
                index += 1
                flush()
                text += "\\'" + String(format: "%02x", Int(units[index] - 0x31))
                numbers += "\\'" + String(format: "%02x", length)
            } else {
                literal.append(unit)
            }
            index += 1
        }
        flush()
        return "{\\leveltext\\'" + String(format: "%02x", length) + text + ";}{\\levelnumbers" + numbers + ";}"
    }

    private static func bulletText(_ level: Int) -> String {
        switch level % 3 {
        case 0: return "\u{2022}"
        case 1: return "\u{25E6}"
        default: return "\u{25AA}"
        }
    }

    // MARK: - tables

    private func table(_ table: TableBlock, _ available: Double) throws {
        let columns = TableLayout.logicalColumns(table)
        if columns == 0 { return }
        if let radius = table.cornerRadius, radius.points > 0 { try report("rounded table corners") }

        let left = table.leftIndent?.points ?? 0
        let widths = try TableLayout.resolveColumnWidthsWithPercent(table, columnCount: columns, availablePoints: max(1, available - left))
        var edges = [Int](repeating: 0, count: columns + 1)
        edges[0] = Self.twips(points: left)
        for column in 0..<columns {
            edges[column + 1] = edges[column] + max(1, Self.twips(points: widths[column]))
        }
        var remaining = [Int](repeating: 0, count: columns)
        var coveredSpans = [Int](repeating: 0, count: columns)

        // A list in a cell starts at the top level again, as in DOCX.
        let outerListLevel = listLevel
        listLevel = 0
        tableDepth += 1
        let scope = spacing.enterCompact()
        try withExtendedLifetime(scope) {
            for row in table.rows {
                if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
                try self.row(table, row, edges, &remaining, &coveredSpans)
            }
        }
        tableDepth -= 1
        listLevel = outerListLevel
    }

    private func row(_ table: TableBlock, _ row: TableRow, _ edges: [Int], _ remaining: inout [Int], _ coveredSpans: inout [Int]) throws {
        let columns = edges.count - 1
        var definition = "\\trowd"
        let (horizontal, vertical) = TableLayout.cellPadding(table, nil)
        definition += "\\trgaph\(Self.twips(horizontal))\\trleft\(edges[0])"
            + "\\trpaddl\(Self.twips(horizontal))\\trpaddr\(Self.twips(horizontal))"
            + "\\trpaddt\(Self.twips(vertical))\\trpaddb\(Self.twips(vertical))"
            + "\\trpaddfl3\\trpaddfr3\\trpaddft3\\trpaddfb3"
        if row.isHeader { definition += "\\trhdr" }
        if row.keepTogether { definition += "\\trkeep" }
        if let height = row.height {
            definition += "\\trrh\(row.heightRule == .exactly ? -Self.twips(height) : Self.twips(height))"
        }
        if table.autoFit { definition += "\\trautofit1" }

        // The cells in grid order: a cell of the row, or the continuation of a cell above that spans rows.
        var cells: [(cell: TableCell?, width: Double)] = []
        var cellIndex = 0
        var column = 0
        while column < columns {
            if remaining[column] > 0 {
                let covered = min(max(coveredSpans[column], 1), columns - column)
                for offset in 0..<covered { remaining[column + offset] = max(0, remaining[column + offset] - 1) }
                cellDefinition(&definition, table, nil, restart: false, continuation: true)
                definition += "\\cellx\(edges[column + covered])"
                cells.append((nil, 0))
                column += covered
                continue
            }
            if cellIndex >= row.cells.count {
                // A short row is filled with empty cells, as the other writers do.
                cellDefinition(&definition, table, nil, restart: false, continuation: false)
                definition += "\\cellx\(edges[column + 1])"
                cells.append((TableCell(""), Double(edges[column + 1] - edges[column]) / 20))
                column += 1
                continue
            }
            let cell = row.cells[cellIndex]
            cellIndex += 1
            let span = min(cell.columnSpan, max(1, columns - column))
            if cell.rowSpan > 1 {
                coveredSpans[column] = span
                for offset in 0..<span { remaining[column + offset] = cell.rowSpan - 1 }
            }
            cellDefinition(&definition, table, cell, restart: cell.rowSpan > 1, continuation: false)
            definition += "\\cellx\(edges[column + span])"
            cells.append((cell, Double(edges[column + span] - edges[column]) / 20))
            column += span
        }

        if tableDepth == 1 { out += definition + "\n" }
        for (cell, width) in cells {
            if let cell {
                // A nested table fits the cell inside its padding.
                let inner = max(1, width - 2 * TableLayout.cellPadding(table, cell).horizontal.points)
                for block in cell.blocks {
                    if let paragraph = block as? Paragraph {
                        try self.block(Paragraph(inlines: paragraph.inlines, style: TableLayout.cellParagraphStyle(effectiveStyle(of: paragraph), cell: cell)), inner)
                    } else {
                        try self.block(block, inner)
                    }
                }
            }
            try endCell()
        }
        if tableDepth == 1 {
            out += "\\row\n"
        } else {
            out += "{\\*\\nesttableprops" + definition + "\\nestrow}{\\nonesttables\\par}\n"
        }
    }

    /// Ends a cell: its last paragraph ends with the cell mark, or an empty paragraph does after a nested table.
    private func endCell() throws {
        try flushBreak()
        let mark = tableDepth > 1 ? "\\nestcell" : "\\cell"
        let paragraphEnd = "\\par\n"
        if lastParagraphEnd == out.utf8.count, out.hasSuffix(paragraphEnd) {
            out.removeLast(paragraphEnd.count)
            out += mark + "\n"
        } else {
            out += "\\pard\\plain\\intbl"
            if tableDepth > 1 { out += "\\itap\(tableDepth)" }
            out += mark + "\n"
        }
        lastParagraphEnd = -1
        afterTable = false
    }

    private func cellDefinition(_ definition: inout String, _ table: TableBlock, _ cell: TableCell?, restart: Bool, continuation: Bool) {
        if restart {
            definition += "\\clvmgf"
        } else if continuation {
            definition += "\\clvmrg"
        }
        if let cell {
            switch cell.verticalAlignment {
            case .center: definition += "\\clvertalc"
            case .bottom: definition += "\\clvertalb"
            default: definition += "\\clvertalt"
            }
        }
        let grid = table.border ?? table.style?.border
            ?? (try? ParagraphBorder(style: .single, width: Typography.tableBorderWidth, color: .black))
        let borders = cell?.borders
        border(&definition, "\\clbrdrt", borders?.top ?? grid)
        border(&definition, "\\clbrdrl", borders?.left ?? grid)
        border(&definition, "\\clbrdrb", borders?.bottom ?? grid)
        border(&definition, "\\clbrdrr", borders?.right ?? grid)
        if let background = cell?.background { definition += "\\clcbpat\(colorIndex(background))" }
        if let cell, cell.padding != nil || cell.paddingHorizontal != nil || cell.paddingVertical != nil {
            // Word reads \clpadl as the top and \clpadt as the left padding (and so does every reader that follows it).
            let (horizontal, vertical) = TableLayout.cellPadding(table, cell)
            definition += "\\clpadt\(Self.twips(horizontal))\\clpadft3\\clpadr\(Self.twips(horizontal))\\clpadfr3"
                + "\\clpadl\(Self.twips(vertical))\\clpadfl3\\clpadb\(Self.twips(vertical))\\clpadfb3"
        }
    }

    // MARK: - shared

    private func fontIndex(_ family: String) -> Int {
        if let index = fontIndex[family] { return index }
        let index = fonts.count
        fontIndex[family] = index
        fonts.append(family)
        return index
    }

    private func colorIndex(_ color: Color) -> Int {
        if let index = colorIndex[color] { return index }
        colors.append(color)
        colorIndex[color] = colors.count
        return colors.count
    }

    private static func twip(_ output: inout String, _ keyword: String, _ length: Length?) {
        if let length, length.points != 0 { output += keyword + "\(twips(length))" }
    }

    private static func twips(_ length: Length) -> Int { twips(points: length.points) }

    private static func twips(points: Double) -> Int {
        let value = (points * 20).rounded(.toNearestOrEven)
        return Int(min(max(value.isNaN ? 0 : value, -31680), 31680))
    }

    private func report(_ what: String) throws {
        if reported.insert(what).inserted { try handler.report("RTF: \(what) is not written.") }
    }

    private func notice(_ text: String) throws { try handler.reportOnce("RTF: " + text) }

    /// A name in a font, style or author table, where a semicolon would end the entry.
    private static func name(_ name: String) -> String { escape(name.replacingOccurrences(of: ";", with: ",")) }

    /// Text as RTF: the control characters escaped, tabs and line breaks as control words, everything outside ASCII as
    /// a UTF-16 unit in `\u` with `?` for readers without Unicode.
    static func escape(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.utf8.count + 16)
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            let unit = units[i]
            switch unit {
            case 0x5C, 0x7B, 0x7D: output += "\\" + String(UnicodeScalar(UInt8(unit)))
            case 0x09: output += "\\tab "
            case 0x0D where i + 1 < units.count && units[i + 1] == 0x0A: break
            case 0x0A, 0x0D, 0x2028: output += "\\line "
            case 0xA0: output += "\\~"
            case 0xAD: output += "\\-"
            case 0x2011: output += "\\_"
            case ..<0x20: break
            case ..<0x80: output.unicodeScalars.append(UnicodeScalar(UInt8(unit)))
            default: output += "\\u\(Int16(bitPattern: unit))?"
            }
            i += 1
        }
        return output
    }
}
