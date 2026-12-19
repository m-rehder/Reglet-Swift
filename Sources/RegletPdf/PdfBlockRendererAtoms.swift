import Foundation
import RegletCore

/// A single text piece with its resolved font, size and formatting.
struct TextAtom {
    var text: String
    var font: PdfFontHandle
    var fontSize: Double
    var color: Color
    var isHardBreak = false
    var alignment: TextAlignment = .left
    var rightToLeft = false
    var bidiLevels: [UInt8]?
    var underlineStyle: TextUnderlineStyle = .none
    var underlineColor: Color?
    var strikethrough: TextStrikethrough = .none
    var baselineShift: Double = 0
    var background: Color?
    var characterSpacing: Double = 0
    var horizontalScaling: Double = 100
    var border: ParagraphBorder?
    var isTab = false
    var hyperlink: String?
    /// A break opportunity (U+00AD): no width and invisible, unless the line ends here.
    var isSoftHyphen = false
    var note: (number: Int, text: String)?
    /// A comment (ADR-0026): a zero-width mark at the anchor, no text.
    var comment: Comment?
    /// A bookmark, index mark or caption anchor: a zero-width target at its place in the line, no text.
    var bookmark: String?
    /// A zero-width mark (comment or bookmark) that takes no room and waits for the next word.
    var isMark: Bool { comment != nil || bookmark != nil }
    /// An inline image (`InlineImage`): drawn on the baseline at its size instead of text.
    var image: InlineImageBox?
    /// A part of a word split after its hyphen for wrapping: it joins the part before when both share a line.
    var joinsPrevious = false
    /// Room without text (Word's spacing between East Asian text and Latin letters or digits); it breaks like a space.
    var gap = 0.0
}

/// An image in a line, drawn on the baseline at its size: a raster image's handle, or an SVG's drawing.
struct InlineImageBox {
    let handle: PdfImageHandle?
    let width, height: Double
    let crop: ImageCrop?
    let altText: String?
    var vector: SvgDrawing? = nil
}

extension PdfBlockRenderer {
    // MARK: - Atoms

    func buildAtoms(
        _ inlines: [Inline], _ headingSize: Double?, _ paragraphStyle: ParagraphStyle? = nil
    ) throws -> [TextAtom] {
        var atoms: [TextAtom] = []

        for inline in inlines.flatMap({ ($0 as? TextRun).map { splitByFont($0, headingSize, paragraphStyle) } ?? [$0] }) {
            if let hyperlink = inline as? Hyperlink {
                for var atom in try buildAtoms(hyperlink.inlines, headingSize, paragraphStyle) {
                    atom.hyperlink = hyperlink.target
                    atoms.append(atom)
                }
                continue
            }

            if let comment = inline as? Comment {
                atoms.append(TextAtom(
                    text: "", font: page.fontCatalog.getFont(nil, false, false),
                    fontSize: headingSize ?? defaults.fontSize.points, color: defaults.textColor, comment: comment))
                continue
            }

            // A bookmark, an index mark and a caption are targets where they stand in the line (as .NET).
            if let anchor = (inline as? Bookmark)?.name ?? listAnchor(inline) {
                atoms.append(TextAtom(
                    text: "", font: page.fontCatalog.getFont(nil, false, false),
                    fontSize: headingSize ?? defaults.fontSize.points, color: defaults.textColor, bookmark: anchor))
                if inline is Bookmark || inline is IndexEntry { continue }
            }

            if inline is PageNumberField {
                atoms.append(fieldAtom(page.displayPageNumberText, headingSize, paragraphStyle))
                continue
            }

            if inline is PageCountField {
                if let total = page.totalPages {
                    atoms.append(fieldAtom(String(total), headingSize, paragraphStyle))
                } else {
                    try handler.report("PDF: the total page count (NUMPAGES) is not resolved.")
                }
                continue
            }

            if inline is AlignmentTab {
                // Left in a table cell or a text box (see AlignmentTabs): a plain tab there.
                atoms.append(TextAtom(
                    text: "", font: page.fontCatalog.getFont(nil, headingSize != nil, false),
                    fontSize: headingSize ?? defaults.fontSize.points, color: defaults.textColor, isTab: true))
                continue
            }

            if let dateField = inline as? DateField {
                atoms.append(fieldAtom(DatePicture.format(dateField.value ?? Date(), dateField.format), headingSize, paragraphStyle))
                continue
            }

            if let field = inline as? Field {
                let context = fields.context.forPage(page.displayPageNumber, page.totalPages)
                if let result = field.result ?? FieldEvaluator.evaluate(field, context: context) {
                    atoms.append(fieldAtom(result, headingSize, paragraphStyle))
                } else if ReferenceScan.refTarget(field.instruction) == nil {
                    // OF-C03: a REF field whose bookmark is missing is reported once by the document (ReferenceScan), not
                    // per occurrence.
                    try handler.report("PDF: the field '\(field.instruction)' has no result and is not drawn.")
                }
                continue
            }

            if inline is PageRefField || inline is DocPropertyField || inline is DocVariableField {
                if let value = try resolveField(inline) {
                    atoms.append(fieldAtom(value, headingSize, paragraphStyle))
                }
                continue
            }

            if let footnote = inline as? Footnote, band {
                try handler.report("PDF: notes in a header or footer are not rendered.")
                _ = footnote
                continue
            }

            if let footnote = inline as? Footnote {
                let isEndnote = footnote.kind == .endnote
                let number: Int
                if isEndnote {
                    endnoteNumber += 1
                    number = endnoteNumber
                } else {
                    footnoteNumber += 1
                    number = footnoteNumber
                }
                if isEndnote {
                    endnotes.append((number, plainText(footnote.blocks)))
                } else {
                    noteBookmarks[number] = Self.noteBookmarkNames(footnote.blocks)
                }

                let base = headingSize ?? defaults.fontSize.points
                atoms.append(TextAtom(
                    text: String(number), font: page.fontCatalog.getFont(nil, false, false),
                    fontSize: base * 0.7, color: defaults.textColor, baselineShift: base * 0.33,
                    note: isEndnote ? nil : (number, plainText(footnote.blocks))))
                continue
            }

            if let picture = inline as? InlineImage {
                // An inline SVG (also an EMF or WMF read as one) is drawn as vectors; its raster fallback stands in when it cannot be.
                if picture.image.mediaType == .svg, let vector = try vectorDrawing(picture.image) {
                    let size = try ImageLayout.resolve(picture.image)
                    if size.width.points > 0, size.height.points > 0 {
                        let fit = min(1, min(page.width / size.width.points, page.height * 0.9 / size.height.points))
                        let format = plainRunFormat(nil, headingSize, paragraphStyle)
                        atoms.append(TextAtom(
                            text: "\u{FFFC}", font: format.font, fontSize: format.size, color: format.color,
                            image: InlineImageBox(handle: nil, width: size.width.points * fit, height: size.height.points * fit,
                                                  crop: picture.image.crop, altText: picture.image.altText, vector: vector)))
                        continue
                    }
                }
                guard let image = picture.image.mediaType == .svg ? picture.image.rasterFallback : picture.image else {
                    try handler.report("PDF: an inline SVG image that cannot be drawn and has no raster fallback is left out.")
                    continue
                }
                // As a block image does, a picture larger than the page is scaled down to fit.
                let handle = try images.getImage(image)
                let fit = min(1, min(page.width / handle.width, page.height * 0.9 / handle.height))
                let format = plainRunFormat(nil, headingSize, paragraphStyle)
                atoms.append(TextAtom(
                    text: "\u{FFFC}", font: format.font, fontSize: format.size, color: format.color,
                    image: InlineImageBox(handle: handle, width: handle.width * fit, height: handle.height * fit,
                                          crop: image.crop, altText: picture.image.altText)))
                continue
            }

            guard let rawRun = inline as? TextRun else { continue }
            // ADR-0010: the paragraph style provides the base, the character style overrides it
            // and the formatting of the run wins.
            let run = RunFormatResolver.resolve(
                rawRun, paragraphStyle: paragraphStyle,
                characterStyle: RunFormatResolver.find(characterStyles, rawRun.characterStyleName))
            if run.hidden == true { continue }

            var font = page.fontCatalog.getFont(run.fontFamily, (run.bold ?? false) || headingSize != nil, (run.italic ?? false))
            let size = run.fontSize?.points ?? headingSize ?? defaults.fontSize.points
            // Word's w:kern: kerning only from the threshold size on.
            if let threshold = run.kerning, size < threshold.points { font = font.withoutKerning() }
            let color = run.color ?? defaults.textColor

            let renderedText = run.text.replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
            if !font.canEncode(renderedText) {
                try handler.report(
                    font.isEmbedded
                        ? "PDF: the embedded font does not contain all required glyphs."
                        : "PDF: characters outside WinAnsi are replaced with '?'.")
            }

            let underlineStyle = run.underlineStyle ?? TextUnderlineStyle.none
            let baselineShift = run.position?.points
                ?? ((run.baseline ?? .normal) == .superscript ? size * Self.superscriptShiftFactor
                    : (run.baseline ?? .normal) == .subscript ? -size * Self.subscriptShiftFactor : 0)
            let background = run.highlight ?? run.background
            let characterSpacing = run.characterSpacing?.points ?? 0
            let horizontalScaling = run.horizontalScaling ?? 100

            func addText(_ text: String) {
                // BJ01: the hyphenation patterns insert the soft hyphens (the break opportunities).
                let text = hyphenation?.applyToText(text) ?? text
                let parts = text.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                for (partIndex, part) in parts.enumerated() {
                    let words = part.split(separator: "\u{00AD}", omittingEmptySubsequences: false).map(String.init)
                    for (wordIndex, word) in words.enumerated() {
                        for (segment, sizeFactor) in Self.transformCaps(word, (run.allCaps ?? false), (run.smallCaps ?? false)) {
                            if segment.isEmpty { continue }
                            atoms.append(TextAtom(
                                text: segment, font: font, fontSize: size * sizeFactor, color: color,
                                underlineStyle: underlineStyle, underlineColor: run.underlineColor,
                                strikethrough: (run.strikethrough ?? .none), baselineShift: baselineShift,
                                background: background, characterSpacing: characterSpacing,
                                horizontalScaling: horizontalScaling, border: run.border))
                        }
                        if wordIndex < words.count - 1 {
                            atoms.append(TextAtom(text: "", font: font, fontSize: size, color: color, isSoftHyphen: true))
                        }
                    }
                    if partIndex < parts.count - 1 {
                        atoms.append(TextAtom(text: "", font: font, fontSize: size, color: color, isTab: true))
                    }
                }
            }

            var start = run.text.startIndex
            var index = run.text.startIndex
            while index < run.text.endIndex {
                let character = run.text[index]
                // "\r\n" is one Character in Swift.
                if !["\r", "\n", "\r\n", "\u{2028}", "\u{2029}"].contains(character) {
                    index = run.text.index(after: index)
                    continue
                }
                if index > start { addText(String(run.text[start..<index])) }
                atoms.append(TextAtom(text: "", font: font, fontSize: size, color: color, isHardBreak: true))
                index = run.text.index(after: index)
                start = index
            }
            if start < run.text.endIndex { addText(String(run.text[start...])) }
        }

        return Self.spaceEastAsianText(atoms, paragraphStyle)
    }

    /// Word's room between East Asian text and Latin letters (`w:autoSpaceDE`) or digits (`w:autoSpaceDN`): a quarter
    /// of the East Asian text's size, measured in Word as 2.28 pt at 9 pt (2.25 pt on its 1/600 inch grid). It is an
    /// atom of its own without text, so it neither draws nor copies, and a line may break there.
    static func spaceEastAsianText(_ atoms: [TextAtom], _ style: ParagraphStyle?) -> [TextAtom] {
        let latin = style?.eastAsianLatinSpacing != false
        let digits = style?.eastAsianDigitSpacing != false
        guard latin || digits else { return atoms }
        func spaced(_ left: UInt32, _ right: UInt32) -> Bool {
            switch (spacingKind(left), spacingKind(right)) {
            case (.eastAsian, .latin), (.latin, .eastAsian): return latin
            case (.eastAsian, .digit), (.digit, .eastAsian): return digits
            default: return false
            }
        }
        func isText(_ atom: TextAtom) -> Bool {
            !atom.text.isEmpty && atom.image == nil && !atom.isTab && !atom.isHardBreak && !atom.isSoftHyphen
                && atom.note == nil && !atom.isMark
        }
        var result: [TextAtom] = []
        result.reserveCapacity(atoms.count)
        func add(_ atom: TextAtom) {
            if let previous = result.last, isText(previous), isText(atom),
               let left = previous.text.unicodeScalars.last?.value, let right = atom.text.unicodeScalars.first?.value,
               spaced(left, right) {
                var gap = atom
                gap.text = ""
                gap.gap = 0.25 * (spacingKind(right) == .eastAsian ? atom.fontSize : previous.fontSize)
                gap.hyperlink = nil
                gap.joinsPrevious = false
                result.append(gap)
            }
            result.append(atom)
        }
        for atom in atoms {
            guard isText(atom) else { add(atom); continue }
            // Within one atom (the same font for both scripts) the text is cut where the room goes.
            let scalars = Array(atom.text.unicodeScalars)
            var start = 0
            for index in 1..<max(1, scalars.count) where spaced(scalars[index - 1].value, scalars[index].value) {
                var part = atom
                part.text = String(String.UnicodeScalarView(scalars[start..<index]))
                add(part)
                start = index
            }
            var rest = atom
            if start > 0 { rest.text = String(String.UnicodeScalarView(scalars[start...])) }
            add(rest)
        }
        return result
    }

    enum SpacingClass { case other, eastAsian, latin, digit }

    /// The class of a character for East Asian spacing: CJK punctuation and full-width forms get no room.
    static func spacingKind(_ codePoint: UInt32) -> SpacingClass {
        let punctuation = (0x3000...0x303F).contains(codePoint) || (0xFE30...0xFE4F).contains(codePoint) || (0xFF00...0xFFEF).contains(codePoint)
        if isEastAsian(codePoint) && !punctuation { return .eastAsian }
        if (0x30...0x39).contains(codePoint) { return .digit }
        if !isEastAsian(codePoint), let scalar = Unicode.Scalar(codePoint) {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return .latin
            default: break
            }
        }
        return .other
    }

    /// A field result, formatted like a text run of its paragraph (bold in headings).
    func fieldAtom(_ text: String, _ headingSize: Double?, _ paragraphStyle: ParagraphStyle?) -> TextAtom {
        let format = plainRunFormat(nil, headingSize, paragraphStyle)
        return TextAtom(text: text, font: format.font, fontSize: format.size, color: format.color)
    }

    /// The font, size and colour of `raw` (or of a run without formatting of its own) in a paragraph:
    /// fields, and the line of an empty paragraph, take them as a text run does.
    func plainRunFormat(
        _ raw: TextRun?, _ headingSize: Double?, _ paragraphStyle: ParagraphStyle?
    ) -> (font: PdfFontHandle, size: Double, color: Color) {
        let run = RunFormatResolver.resolve(
            raw ?? TextRun(text: ""), paragraphStyle: paragraphStyle,
            characterStyle: raw.flatMap { RunFormatResolver.find(characterStyles, $0.characterStyleName) })
        return (page.fontCatalog.getFont(run.fontFamily, run.bold == true || headingSize != nil, run.italic == true),
                run.fontSize?.points ?? headingSize ?? defaults.fontSize.points,
                run.color ?? defaults.textColor)
    }

    /// The font and size of the paragraph mark: its own, else the paragraph's, else the document's.
    func markFormat(_ headingSize: Double?, _ paragraphStyle: ParagraphStyle?) -> (font: PdfFontHandle, size: Double) {
        // A blank family name is no font: the mark then falls back to the paragraph's.
        let mark = (try? TextRun(text: "", fontFamily: paragraphStyle?.markFontFamily, fontSize: paragraphStyle?.markFontSize))
            ?? (try? TextRun(text: "", fontSize: paragraphStyle?.markFontSize)) ?? TextRun(text: "")
        let format = plainRunFormat(mark, headingSize, paragraphStyle)
        return (format.font, format.size)
    }

    /// Height above the baseline: the ascender, or for an image its height and the font's line gap above it.
    static func atomAscent(_ atom: TextAtom) -> Double {
        let metrics = atom.font.metrics
        guard let image = atom.image else { return metrics.ascentEm * atom.fontSize }
        return image.height + (metrics.lineHeightEm - metrics.ascentEm - metrics.descentEm) * atom.fontSize
    }

    /// The line height an atom needs: line gap, image and descent for an image (as MigraDoc and Word).
    static func atomLineHeight(_ atom: TextAtom) -> Double {
        let metrics = atom.font.metrics
        guard let image = atom.image else { return metrics.lineHeightEm * atom.fontSize }
        return image.height + (metrics.lineHeightEm - metrics.ascentEm) * atom.fontSize
    }

    /// The atoms that take room in a line: a comment is a zero-width mark, and an empty run has no size either (Word
    /// sizes such a line by its paragraph mark).
    static func measured(_ atoms: [TextAtom]) -> [TextAtom] {
        atoms.filter { !$0.isMark && (!$0.text.isEmpty || $0.image != nil || $0.isHardBreak || $0.isTab) }
    }

    /// The result of a page reference, document property or document variable
    /// field; nil (and a report) when it cannot be resolved.
    func resolveField(_ field: Inline) throws -> String? {
        if let pageRef = field as? PageRefField {
            if let page = fields.bookmarkPage(pageRef.bookmarkName) { return String(page) }
            if !fields.hasBookmarkPages {
                return "0"
            }
            try handler.report(fields.isBandBookmark(pageRef.bookmarkName)
                ? "PDF: the page reference to the bookmark '\(pageRef.bookmarkName)' is not resolved (the bookmark is in a header or a footer)."
                : "PDF: the page reference to the bookmark '\(pageRef.bookmarkName)' is not resolved (bookmark not found).")
            return nil
        }
        if let property = field as? DocPropertyField {
            if let value = fields.documentProperty(property.name) { return value }
            try handler.report(
                "PDF: the document property '\(property.name)' is not set and is not rendered.")
            return nil
        }
        if let variable = field as? DocVariableField {
            if let value = fields.documentVariable(variable.name) { return value }
            try handler.report(
                "PDF: the document variable '\(variable.name)' is not set and is not rendered.")
            return nil
        }
        return nil
    }

    /// Applies casing: `allCaps` uppercases everything, `smallCaps` renders
    /// lowercase letters as reduced uppercase letters.
    static func transformCaps(_ text: String, _ allCaps: Bool, _ smallCaps: Bool) -> [(String, Double)] {
        if allCaps { return [(text.uppercased(), 1.0)] }
        if !smallCaps { return [(text, 1.0)] }

        var result: [(String, Double)] = []
        var builder = ""
        var previousIsLower = false
        var hasPrevious = false
        for character in text {
            let isLower = character.isLowercase
            if hasPrevious, isLower != previousIsLower {
                result.append((builder, previousIsLower ? Self.smallCapsSizeFactor : 1.0))
                builder = ""
            }
            previousIsLower = isLower
            hasPrevious = true
            builder += isLower ? String(character).uppercased() : String(character)
        }
        if !builder.isEmpty {
            result.append((builder, previousIsLower ? Self.smallCapsSizeFactor : 1.0))
        }
        return result
    }

    // MARK: - Wrapping

    /// Wraps atoms into lines; the first line may have its own width (first-line indent, wide list
    /// marker). Tabs count from the start edge: `tabOffset` (and `firstTabOffset` for the first line)
    /// is where the line starts relative to it.
    func wrapAtoms(
        _ atoms: [TextAtom], _ maxWidth: Double, _ tabStops: [TabStop]?,
        firstLineWidth: Double? = nil, tabOffset: Double = 0, firstTabOffset: Double = 0,
        widthForLine: (([[TextAtom]]) -> Double)? = nil
    ) -> [[TextAtom]] {
        var lines: [[TextAtom]] = []
        var current: [TextAtom] = []
        var width = 0.0
        var softWrapped = false
        // A comment mark waits for the next word and lands on the line that word is placed on.
        var pendingMarks: [TextAtom] = []

        for atom in atoms {
            if atom.isMark {
                pendingMarks.append(atom)
                continue
            }
            if atom.isHardBreak {
                current.append(contentsOf: pendingMarks)
                pendingMarks.removeAll()
                lines.append(current)
                current = []
                width = 0
                softWrapped = false
                continue
            }
            if atom.isSoftHyphen {
                current.append(atom)
                continue
            }

            // As .NET splits a word too wide for its line: one piece at a time, each to the width of the line at that
            // moment, and a piece that wraps goes whole onto the next line (it is not split again).
            var pending: [(atom: TextAtom, split: WordSplit)] = (atom.isTab || atom.gap > 0 ? [(atom, .done)] : splitAtSpaces(atom).map { ($0, .whole) }).reversed()
            while let (part, split) = pending.popLast() {
                var lineMax = widthForLine?(lines) ?? (lines.isEmpty ? firstLineWidth ?? maxWidth : maxWidth)
                if split != .done {
                    let (piece, rest) = splitFirst(part, current.isEmpty ? lineMax : maxWidth, wholeFirst: split == .whole)
                    if let rest { pending.append((rest, .rest)) }
                    pending.append((piece, .done))
                    continue
                }
                let segment = part
                let isSpace = !segment.isTab && (segment.gap > 0 || Self.isWhiteSpace(segment.text))
                let segmentWidth = segment.isTab
                    ? tabAdvance(tabStops, (lines.isEmpty ? firstTabOffset : tabOffset) + width, segment.fontSize) : measureAtom(segment)
                // BJ01: a break at a soft hyphen of the last word is preferred: the word is split and
                // the hyphen is drawn. The last soft hyphen may leave no room for the hyphen itself,
                // then the one before it is tried (a word is never split without a hyphen).
                if !current.isEmpty, width + segmentWidth > lineMax, !isSpace {
                    for hyphenIndex in Self.softHyphensOfLastWord(current) {
                        var hyphen = current[hyphenIndex]
                        hyphen.text = "-"
                        hyphen.isSoftHyphen = false
                        let tail = Array(current[(hyphenIndex + 1)...])
                        let tailWidth = tail.reduce(0) { $0 + measureAtom($1) }
                        if width - tailWidth + measureAtom(hyphen) > lineMax { continue }
                        lines.append(Array(current[..<hyphenIndex]) + [hyphen])
                        current = tail
                        width = tailWidth
                        softWrapped = true
                        lineMax = widthForLine?(lines) ?? maxWidth
                        break
                    }
                }
                if !current.isEmpty, width + segmentWidth > lineMax {
                    while let last = current.last, !last.isTab, !last.isSoftHyphen, last.gap > 0 || Self.isWhiteSpace(last.text) {
                        current.removeLast()
                    }
                    lines.append(current)
                    current = []
                    width = 0
                    softWrapped = true
                    pending.append((segment, .done))
                    continue
                }
                if isSpace, softWrapped, current.isEmpty { continue }
                if !isSpace || segment.isTab {
                    current.append(contentsOf: pendingMarks)
                    pendingMarks.removeAll()
                }
                current.append(segment)
                width += segmentWidth
            }
        }
        current.append(contentsOf: pendingMarks)
        // Plans the margins of the last line as .NET does (there it can be a word placed right after a wrap; here an
        // empty line after a hard break).
        _ = widthForLine?(lines)
        lines.append(current)
        return lines.map(Self.joinHyphenParts)
    }

    /// The parts of a word split at its hyphens for wrapping (`isBreakAfterHyphen`) are one piece of text again where
    /// they share a line: "2026-09-25" stays one text run in the page.
    static func joinHyphenParts(_ line: [TextAtom]) -> [TextAtom] {
        var joined: [TextAtom] = []
        joined.reserveCapacity(line.count)
        for atom in line {
            if atom.joinsPrevious, let previous = joined.last, previous.text.last == "-" || previous.text.last == "\u{2010}" {
                joined[joined.count - 1].text = previous.text + atom.text
            } else {
                joined.append(atom)
            }
        }
        return joined
    }

    /// The indexes of the soft hyphens in the last word of the line, the last one first (a space or tab ends the word).
    static func softHyphensOfLastWord(_ atoms: [TextAtom]) -> [Int] {
        var result: [Int] = []
        for index in atoms.indices.reversed() {
            if atoms[index].isSoftHyphen { result.append(index) }
            else if atoms[index].isTab || isWhiteSpace(atoms[index].text) { break }
        }
        return result
    }

    /// The width a tab occupies while wrapping.
    func tabAdvance(_ tabStops: [TabStop]?, _ x: Double, _ fontSize: Double) -> Double {
        let (stopX, _, alignment) = nextTab(tabStops, 0, x, fontSize * Self.minTabGapEm)
        return alignment == .left ? max(stopX - x, 0) : fontSize
    }

    static func isWhiteSpace(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy(isBreakingSpace)
    }

    /// White space a line may break at; the no-break spaces keep their neighbours together.
    static func isBreakingSpace(_ character: Character) -> Bool {
        character.isWhitespace && character != "\u{00A0}" && character != "\u{2007}" && character != "\u{202F}"
    }

    /// A line may break before `index` after a hyphen inside a word, as Word does: "UP-|Kombination", and unlike
    /// UAX #14 also before a digit or a slash: "9170-|2", "Staub-|/Putzschutz". Never after a hyphen that starts a word
    /// ("-5"), in "--", or before a space or a mark that cannot start a line ("Staub-, Putz").
    static func isBreakAfterHyphen(_ characters: [Character], _ index: Int) -> Bool {
        index >= 2 && !isBreakingSpace(characters[index])
            && !"-\u{2010},.;:!?)]}\"'»›%\u{00AD}".contains(characters[index])
            && (characters[index - 1] == "\u{2010}"
                || (characters[index - 1] == "-" && (characters[index - 2].isLetter || characters[index - 2].isNumber)))
    }

    /// A run in parts by the font that draws them, as Word does: an East Asian character, the ideographic space U+3000
    /// included, takes the run's East Asian font (`TextRun.eastAsianFontFamily`, then
    /// `DocumentDefaults.eastAsianFontFamily`); a character the chosen font does not have, a space too, takes the first
    /// of the run's font, its East Asian font and the fallback fonts (`FontCollection.fallbackFamilies`) that has it. A
    /// run that one font draws stays as it is.
    func splitByFont(_ raw: TextRun, _ headingSize: Double?, _ paragraphStyle: ParagraphStyle?) -> [Inline] {
        let eastAsian = raw.eastAsianFontFamily ?? defaults.eastAsianFontFamily
        let fallbacks = page.fontCatalog.fallbackFamilies
        if (eastAsian == nil && fallbacks.isEmpty) || raw.text.isEmpty { return [raw] }
        let run = RunFormatResolver.resolve(
            raw, paragraphStyle: paragraphStyle, characterStyle: RunFormatResolver.find(characterStyles, raw.characterStyleName))
        let bold = run.bold == true || headingSize != nil
        let italic = run.italic == true
        var fonts: [String: PdfFontHandle] = [:]
        func font(_ family: String?) -> PdfFontHandle {
            if let known = fonts[family ?? ""] { return known }
            let handle = page.fontCatalog.getFont(family, bold, italic)
            fonts[family ?? ""] = handle
            return handle
        }
        let candidates: [String?] = [run.fontFamily, eastAsian] + fallbacks.map { Optional($0) }
        // Each part's text and family; own marks the run's own family, which the part then keeps as the run names it.
        var parts: [(text: String, family: String?, own: Bool)] = []
        for scalar in raw.text.unicodeScalars {
            let text = String(scalar)
            var choice: (family: String?, own: Bool)
            let previous = parts.last.map { ($0.family, $0.own) } ?? (run.fontFamily, true)
            // A space stays with the font before it, if that font has it; an East Asian space (U+3000) is East Asian
            // text, as in Word, and any other space the font lacks is looked for like any other character.
            if scalar.properties.generalCategory == .control
                || (scalar.properties.isWhitespace && !Self.isEastAsian(scalar.value) && font(previous.0).canEncode(text)) {
                choice = previous
            } else {
                let preferred = Self.isEastAsian(scalar.value) && eastAsian != nil ? eastAsian : run.fontFamily
                let family = font(preferred).canEncode(text)
                    ? preferred
                    : candidates.first { font($0).isEmbedded && font($0).canEncode(text) } ?? preferred
                choice = (family, family == run.fontFamily)
            }
            if let last = parts.last, last.family == choice.family, last.own == choice.own {
                parts[parts.count - 1].text += text
            } else {
                parts.append((text, choice.family, choice.own))
            }
        }
        if parts.count == 1, parts[0].own { return [raw] }
        return parts.map { raw.with(text: $0.text, fontFamily: $0.own ? raw.fontFamily : $0.family) }
    }

    /// Whether a character belongs to an East Asian script: Han, kana, Hangul, Bopomofo, CJK punctuation and
    /// full-width forms.
    static func isEastAsian(_ codePoint: UInt32) -> Bool {
        switch codePoint {
        case 0x1100...0x11FF, 0x2E80...0x2FFF, 0x3000...0x4DBF, 0x4E00...0x9FFF, 0xA960...0xA97F, 0xAC00...0xD7FF,
             0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x3FFFF: return true
        default: return false
        }
    }

    func splitAtSpaces(_ atom: TextAtom) -> [TextAtom] {
        let characters = Array(atom.text)
        if characters.isEmpty { return [] }
        var result: [TextAtom] = []
        var start = 0
        var joins = atom.joinsPrevious
        for index in 1..<characters.count {
            let hyphen = Self.isBreakAfterHyphen(characters, index)
            if Self.isBreakingSpace(characters[index]) != Self.isBreakingSpace(characters[start]) || hyphen {
                var piece = atom
                piece.text = String(characters[start..<index])
                piece.joinsPrevious = joins
                result.append(piece)
                start = index
                joins = hyphen
            }
        }
        if start < characters.count {
            var piece = atom
            piece.text = String(characters[start...])
            piece.joinsPrevious = joins
            result.append(piece)
        }
        return result
    }

    /// How far a word is split: not yet (it may fit whole), its rest after a first piece, or a piece to place as it is.
    enum WordSplit { case whole, rest, done }

    /// The first piece of a word that fits `maxWidth` (at least one character) and what is left of it, as .NET's lazy
    /// `SplitToFit`: only the whole word is measured as one (`wholeFirst`), the rest character by character.
    func splitFirst(_ atom: TextAtom, _ maxWidth: Double, wholeFirst: Bool) -> (piece: TextAtom, rest: TextAtom?) {
        if atom.note != nil || (wholeFirst && measureAtom(atom) <= maxWidth) { return (atom, nil) }
        let scalars = Array(atom.text.unicodeScalars)
        var count = 0
        var width = 0.0
        while count < scalars.count {
            let scalarWidth = atom.font.measure(String(scalars[count]), atom.fontSize) * (atom.horizontalScaling / 100.0)
            let spacing = count > 0 ? atom.characterSpacing : 0
            if count > 0, width + spacing + scalarWidth > maxWidth { break }
            width += spacing + scalarWidth
            count += 1
        }
        var piece = atom
        piece.text = String(String.UnicodeScalarView(scalars[..<count]))
        guard count < scalars.count else { return (piece, nil) }
        var rest = atom
        rest.text = String(String.UnicodeScalarView(scalars[count...]))
        return (piece, rest)
    }

    /// The next tab stop after `x`; a stop closer than `minGap` is skipped.
    func nextTab(
        _ tabStops: [TabStop]?, _ lineStart: Double, _ x: Double, _ minGap: Double = 0
    ) -> (x: Double, leader: TabStopLeader, alignment: TabStopAlignment) {
        let defaultInterval = 36.0
        let from = x + max(0.01, minGap)
        if let tabStops {
            for stop in tabStops.sorted(by: { $0.position.points < $1.position.points }) {
                let absolute = lineStart + stop.position.points
                if absolute > from { return (absolute, stop.leader, stop.alignment) }
            }
        }
        let result = lineStart + (floor((from - lineStart) / defaultInterval) + 1) * defaultInterval
        return (result, .none, .left)
    }

    func measureAtom(_ atom: TextAtom) -> Double {
        if atom.gap > 0 { return atom.gap }
        if atom.isTab { return 0 }
        if let image = atom.image { return image.width }
        var width = atom.font.measure(atom.text, atom.fontSize) * (atom.horizontalScaling / 100.0)
        if abs(atom.characterSpacing) > 1e-9, !atom.text.isEmpty {
            let glyphs = atom.text.unicodeScalars.count
            if glyphs > 1 { width += atom.characterSpacing * Double(glyphs - 1) }
        }
        return width
    }

    /// The width of the text after a tab, up to its last decimal separator for a decimal tab.
    func trailingWidth(_ atoms: [TextAtom], _ tabIndex: Int, toDecimal: Bool = false) -> Double {
        var width = 0.0
        var beforeSeparator: Double?
        var index = tabIndex + 1
        while index < atoms.count {
            if atoms[index].isTab { break }
            // shortcut: both separators count, whichever comes last; take the language when a text after the number needs it.
            if toDecimal, let separator = atoms[index].text.lastIndex(where: { $0 == "." || $0 == "," }) {
                var head = atoms[index]
                head.text = String(head.text[..<separator])
                beforeSeparator = width + measureAtom(head)
            }
            width += measureAtom(atoms[index])
            index += 1
        }
        return beforeSeparator ?? width
    }

    /// The width a line takes for its alignment: as in Word, the spaces at its end hang over the edge, so "Date: " right
    /// aligned ends with the colon at the edge.
    func lineWidth(_ line: [TextAtom]) -> Double {
        line[..<Self.textEnd(line)].reduce(0) { $0 + measureAtom($1) }
    }

    /// What each word gap of a justified line widens by so that it ends at `end`. As in Word, only the gaps after the line's
    /// last tab widen, from where that tab leads; text after a right, centre or decimal tab keeps its place.
    func justification(_ line: [TextAtom], _ start: Double, _ end: Double, _ tabStops: [TabStop]?, _ tabOrigin: Double) -> Double {
        var x = start
        let lastTab = Self.lastTab(line)
        if lastTab >= 0 {
            for atom in line[...lastTab] {
                guard atom.isTab else {
                    x += measureAtom(atom)
                    continue
                }
                let (stopX, _, alignment) = nextTab(tabStops, tabOrigin, x, atom.fontSize * Self.minTabGapEm)
                if alignment != .left { return 0 }
                x = max(x, stopX)
            }
        }
        var gaps = 0
        for atom in line[(lastTab + 1)..<Self.textEnd(line)] {
            x += measureAtom(atom)
            if Self.isWhiteSpace(atom.text) { gaps += 1 }
        }
        return gaps > 0 ? max(0, end - x) / Double(gaps) : 0
    }

    /// The index of the last tab of a line before its trailing spaces, -1 without one.
    static func lastTab(_ line: [TextAtom]) -> Int {
        line[..<textEnd(line)].lastIndex { $0.isTab } ?? -1
    }

    /// The index after the last atom of a line that is not a trailing space.
    static func textEnd(_ line: [TextAtom]) -> Int {
        var end = line.count
        while end > 0, !line[end - 1].isTab, line[end - 1].image == nil, line[end - 1].note == nil,
              line[end - 1].text.allSatisfy(isBreakingSpace) {
            end -= 1
        }
        return end
    }

    // MARK: - Writing atoms

    static func visualOrder(_ atoms: [TextAtom], rightToLeft: Bool) -> [TextAtom] {
        let points = atoms.map { $0.text.unicodeScalars.map { Int($0.value) } }
        var starts = [Int]()
        var count = 0
        for part in points { starts.append(count); count += part.count }
        let resolved = BidiAlgorithm.resolve(points.flatMap { $0 }, paragraphLevel: rightToLeft ? 1 : 0)
        var levels = [UInt8]()
        for index in atoms.indices {
            levels.append(points[index].isEmpty ? (levels.last ?? (rightToLeft ? 1 : 0)) : resolved.levels[starts[index]])
        }
        if !rightToLeft && levels.allSatisfy({ $0 == 0 }) { return atoms }
        var result = [TextAtom]()
        var start = 0
        for index in 0...atoms.count where index == atoms.count || atoms[index].isTab {
            let order = BidiAlgorithm.reorderVisual(Array(levels[start..<index]))
            for offset in (rightToLeft ? Array(order.reversed()) : order) {
                let source = start + offset
                var atom = atoms[source]
                if !points[source].isEmpty {
                    atom.bidiLevels = Array(resolved.levels[starts[source]..<(starts[source] + points[source].count)])
                }
                result.append(atom)
            }
            if index < atoms.count { result.append(atoms[index]) }
            start = index + 1
        }
        return result
    }

    static func visualText(_ text: String, rightToLeft: Bool) -> String {
        let points = text.unicodeScalars.map { Int($0.value) }
        let levels = BidiAlgorithm.resolve(points, paragraphLevel: rightToLeft ? 1 : 0).levels
        return String(String.UnicodeScalarView(BidiAlgorithm.reorderVisual(levels).compactMap { index in
            Unicode.Scalar((levels[index] & 1) == 1 ? BidiData.mirror(points[index]) ?? points[index] : points[index])
        }))
    }

    static func mixedDirectionText(_ atoms: [TextAtom]) -> String? {
        var text = ""
        var rtl = false
        var latin = false
        for atom in atoms where !atom.isTab && !atom.isSoftHyphen {
            text += atom.text
            for scalar in atom.text.unicodeScalars {
                switch BidiData.bidiClass(Int(scalar.value)) {
                case .r, .al: rtl = true
                case .l: latin = true
                default: break
                }
            }
        }
        return rtl && latin ? text : nil
    }

    func writeAtoms(
        _ atoms: [TextAtom], _ x: Double, _ baseline: Double, _ justifyExtra: Double = 0,
        _ tabStops: [TabStop]? = nil, mirrorAxis: Double? = nil, tabOrigin: Double? = nil
    ) throws {
        var x = x
        let actualText = Self.mixedDirectionText(atoms)
        if let actualText { page.beginActualText(actualText) }
        let atoms = Self.visualOrder(atoms, rightToLeft: mirrorAxis != nil)
        // Only the gaps after the last tab widen (see justification).
        let justifyFrom = justifyExtra > 0 ? Self.lastTab(atoms) : -1
        func mirrored(_ left: Double, _ width: Double) -> Double {
            mirrorAxis.map { $0 - left - width } ?? left
        }
        let lineStart = tabOrigin ?? x
        var underlineStart = 0.0
        var underlineEnd = 0.0
        var underlineThickness = 0.0
        var underlinePosition = 0.0
        var underlineColor = Color.black
        var underlineStyle = TextUnderlineStyle.none
        var inUnderline = false

        var strikeStart = 0.0
        var strikeEnd = 0.0
        var strikeThickness = 0.0
        var strikePosition = 0.0
        var strikeColor = Color.black
        var strikeStyle = TextUnderlineStyle.none
        var inStrike = false

        for (atomIndex, atom) in atoms.enumerated() {
            if let comment = atom.comment {
                // A band repeats on every page and a repeated table header repeats its rows: no note there.
                if page.writeComments, !band, !repeatingTableHeader {
                    page.addComment(comment, baseline + atom.font.metrics.ascentEm * atom.fontSize)
                }
                continue
            }
            if let bookmark = atom.bookmark {
                // A band is drawn on every page; a band-only bookmark points at the first page. A name that also exists in
                // the body is recorded there, not from the band. A repeated table header repeats its rows: not recorded there.
                if !repeatingTableHeader, !band || (fields.isBandBookmark(bookmark) && !outline.containsBookmark(bookmark)) {
                    outline.addBookmark(bookmark, page.currentPageObject, baseline + atom.font.metrics.ascentEm * atom.fontSize)
                    fields.recordBookmark(bookmark, page.displayPageNumber)
                }
                continue
            }
            if atom.isTab {
                let (stopX, leader, alignment) = nextTab(
                    tabStops, lineStart, x, atom.fontSize * Self.minTabGapEm)
                let textX: Double
                switch alignment {
                case .right: textX = stopX - trailingWidth(atoms, atomIndex)
                case .decimal: textX = stopX - trailingWidth(atoms, atomIndex, toDecimal: true)
                case .center: textX = stopX - trailingWidth(atoms, atomIndex) / 2
                default: textX = stopX
                }
                let leaderEnd = min(stopX, textX) - (alignment == .left ? 0 : 2)
                if leader != .none, leaderEnd > x + 2 {
                    let leaderStyle: TextUnderlineStyle
                    switch leader {
                    case .hyphen: leaderStyle = .dashed
                    case .underscore: leaderStyle = .single
                    default: leaderStyle = .dotted
                    }
                    page.drawLine(mirrored(x + 2, 0), baseline, mirrored(leaderEnd, 0), baseline, .black, 0.5, leaderStyle)
                }
                x = max(x, textX)
                continue
            }

            if atom.gap > 0 {
                x += atom.gap
                continue
            }

            if let image = atom.image {
                flushUnderline()
                flushStrike()
                let left = mirrored(x, image.width)
                if let alt = image.altText, !alt.isEmpty { page.beginMarkedContentWithAlt(alt) }
                if let crop = image.crop, !crop.isEmpty {
                    let scaledWidth = image.width / (1 - crop.left - crop.right)
                    let scaledHeight = image.height / (1 - crop.top - crop.bottom)
                    page.beginClip(left, baseline, image.width, image.height)
                    draw(image, scaledWidth, scaledHeight, left - crop.left * scaledWidth, baseline - crop.bottom * scaledHeight)
                    page.endClip()
                } else {
                    draw(image, image.width, image.height, left, baseline)
                }
                if let alt = image.altText, !alt.isEmpty { page.endMarkedContent() }
                if let target = atom.hyperlink {
                    page.addLinkAnnotation(target, left, left + image.width, baseline, image.height / 0.8)
                }
                x += image.width
                continue
            }

            let width = measureAtom(atom)
            let atomBaseline = baseline + atom.baselineShift

            if let background = atom.background, !atom.text.isEmpty {
                let ascent = atom.font.metrics.ascentEm * atom.fontSize
                let lineBox = atom.font.metrics.lineHeightEm * atom.fontSize
                page.fillRectangle(mirrored(x, width), atomBaseline + ascent - lineBox, width, lineBox, background)
            }

            if let border = atom.border, !atom.text.isEmpty, border.style != .none {
                let borderAscent = atom.font.metrics.ascentEm * atom.fontSize
                let borderBox = atom.font.metrics.lineHeightEm * atom.fontSize
                page.strokeRectangle(mirrored(x, width), atomBaseline + borderAscent - borderBox, width, borderBox, border.width.points, border.color)
            }

            if atom.underlineStyle != .none, !atom.text.isEmpty {
                let thickness = atom.fontSize * Self.underlineThicknessFactor
                let position = atomBaseline - atom.fontSize * Self.underlinePositionFactor
                let color = atom.underlineColor ?? atom.color
                if inUnderline, abs(thickness - underlineThickness) < 1e-9,
                   abs(position - underlinePosition) < 1e-9,
                   underlineColor == color, underlineStyle == atom.underlineStyle {
                    underlineEnd = x + width
                } else {
                    flushUnderline()
                    underlineStart = x
                    underlineEnd = x + width
                    underlineThickness = thickness
                    underlinePosition = position
                    underlineColor = color
                    underlineStyle = atom.underlineStyle
                    inUnderline = true
                }
            } else {
                flushUnderline()
            }

            if atom.strikethrough != .none, !atom.text.isEmpty {
                let style: TextUnderlineStyle = atom.strikethrough == .double ? .double : .single
                let thickness = atom.fontSize * Self.underlineThicknessFactor
                let position = atomBaseline + atom.fontSize * Self.strikethroughPositionFactor
                if inStrike, abs(thickness - strikeThickness) < 1e-9,
                   abs(position - strikePosition) < 1e-9,
                   strikeColor == atom.color, strikeStyle == style {
                    strikeEnd = x + width
                } else {
                    flushStrike()
                    strikeStart = x
                    strikeEnd = x + width
                    strikeThickness = thickness
                    strikePosition = position
                    strikeColor = atom.color
                    strikeStyle = style
                    inStrike = true
                }
            } else {
                flushStrike()
            }

            if let linkTarget = atom.hyperlink, !atom.text.isEmpty {
                page.addLinkAnnotation(linkTarget, mirrored(x, width), mirrored(x, width) + width, atomBaseline, atom.fontSize)
            }

            page.writeLine(
                atom.font, atom.text, atom.fontSize, atom.color, mirrored(x, width), atomBaseline,
                atom.characterSpacing, atom.horizontalScaling, atom.bidiLevels)
            x += width
            if justifyExtra > 0, Self.isWhiteSpace(atom.text), atomIndex > justifyFrom { x += justifyExtra }
        }

        flushUnderline()
        flushStrike()
        if actualText != nil { page.endMarkedContent() }

        func flushUnderline() {
            guard inUnderline else { return }
            let start = mirrored(underlineStart, underlineEnd - underlineStart)
            page.drawRule(underlineColor, start, start + underlineEnd - underlineStart, underlinePosition, underlineThickness, underlineStyle)
            inUnderline = false
        }

        func draw(_ image: InlineImageBox, _ width: Double, _ height: Double, _ x: Double, _ y: Double) {
            if let drawing = image.vector {
                page.drawVector(drawing, width, height, x, y)
            } else if let handle = image.handle {
                page.drawImage(handle.resourceName, width, height, x, y)
            }
        }

        func flushStrike() {
            guard inStrike else { return }
            let start = mirrored(strikeStart, strikeEnd - strikeStart)
            page.drawRule(strikeColor, start, start + strikeEnd - strikeStart, strikePosition, strikeThickness, strikeStyle)
            inStrike = false
        }
    }
}
