import Foundation
import RegletCore
import RegletPdf

enum CssAtomKind {
    case word, space, image, anchor, bullet
    /// A forced line break (`br`), which may clear floats.
    case lineBreak
    /// A float met in the text: it takes no room on the line and is placed by the block layout.
    case float
    /// An inline-block, placed on the line like a picture.
    case inlineBlock
    /// A box with `position: absolute` or `fixed`: no room on the line; the line gives its static position.
    case outOfFlow
}

/// The smallest piece of a line: a word, a space, an image, an anchor, an inside list bullet, a break, a float or an inline-block.
final class CssAtom {
    /// The `string-set` assignment of an anchor atom (its text is then the string's name).
    var set: CssStringSet?
    let kind: CssAtomKind
    let style: CssStyle
    let span: CssSpan?
    let text: String
    let font: CssFont?
    let width: Double
    /// For measuring only: the narrowest width of a float or inline-block.
    let minWidth: Double
    /// Height above the baseline the atom takes in the line (with half the leading and its shift).
    let top: Double
    /// Depth below the baseline the atom takes in the line.
    let bottom: Double
    /// A space that collapses with others and hangs at the end of a line.
    let collapsible: Bool
    /// A line may break after this atom.
    let breakAfter: Bool
    let image: CssImage?
    let imageHeight: Double
    /// The box of a float or an inline-block.
    let box: CssBlock?
    /// The width of the line an inline-block was sized on (its percentages resolve against it).
    let containing: Double
    /// Set when the line is placed: the left edge, and the extra width of a justified space.
    var x = 0.0
    var extra = 0.0
    /// The structure element its text or picture is tagged with (nil for an artifact), and its place among the element's kids.
    var tag: PdfTag?
    var key: Int64 = 0

    init(
        _ kind: CssAtomKind, _ style: CssStyle, span: CssSpan? = nil, text: String = "", font: CssFont? = nil, width: Double = 0,
        minWidth: Double = 0, top: Double = 0, bottom: Double = 0, collapsible: Bool = false, breakAfter: Bool = false,
        image: CssImage? = nil, imageHeight: Double = 0, box: CssBlock? = nil, containing: Double = 0
    ) {
        self.kind = kind
        self.style = style
        self.span = span
        self.text = text
        self.font = font
        self.width = width
        self.minWidth = minWidth
        self.top = top
        self.bottom = bottom
        self.collapsible = collapsible
        self.breakAfter = breakAfter
        self.image = image
        self.imageHeight = imageHeight
        self.box = box
        self.containing = containing
    }
}

/// A line box: its atoms, its height above and below the baseline, and where it starts.
final class CssLine {
    var atoms: [CssAtom] = []
    /// Floats met after the line's first content: placed below the line.
    var floats: [CssAtom] = []
    var top = 0.0
    var bottom = 0.0
    var height: Double { top + bottom }
    /// Offset of the first atom from the content edge (indent and alignment).
    var left = 0.0
    var forced = false
    /// The `clear` of the forced break that ends the line.
    var clear = "none"
    /// Holds more than anchors.
    var hasContent = false
}

/// Breaks the inline content of a block into lines (CSS 2.1 §9.4.2, §10.8, §16), as .NET `CssInlineLayout`.
final class CssInlineLayout {
    private static let bulletSize = 0.35

    private let fonts: CssFonts

    /// The height of the page area being filled (set by the block layout).
    var pageHeight: () -> Double = { 0 }

    /// The outer width and height of an inline-block on a line of the given width, and its baseline below its top (set by the block layout).
    var inlineBlockSize: ((CssBlock, Double) throws -> (width: Double, height: Double, ascent: Double))?

    /// The narrowest and widest outer width of a float or inline-block (set by the block layout).
    var outerIntrinsic: ((CssBlock) throws -> (min: Double, max: Double))?

    init(_ fonts: CssFonts) {
        self.fonts = fonts
    }

    /// Whether the content holds a float, which needs the lines broken one by one beside it.
    static func hasFloats(_ block: CssBlock) -> Bool {
        (block.inlines ?? []).contains {
            switch $0 {
            case .floating, .outOfFlow: return true
            default: return false
            }
        }
    }

    /// The atoms of a block's inline content, for `next`; an inside marker opens them.
    func prepare(_ block: CssBlock, _ width: Double, _ insideMarker: CssMarker?) throws -> [CssAtom?] {
        try atoms(block.inlines ?? [], block.inlineTags, width, insideMarker, intrinsic: false)
    }

    /// The lines of a block of width `width`; an inside marker opens the first line.
    func lines(_ block: CssBlock, _ width: Double, _ insideMarker: CssMarker?, _ isCancelled: () -> Bool) throws -> [CssLine] {
        let atoms = try prepare(block, width, insideMarker)
        let indent = block.style.textIndent.resolve(width)
        var lines: [CssLine] = []
        var index = 0

        // The first line is narrower by the indent.
        while let line = next(atoms, &index, lines.isEmpty ? width - indent : width) {
            if !line.forced && !line.hasContent && !lines.isEmpty {
                // Anchors after the last content stand on the last line.
                lines[lines.count - 1].atoms += line.atoms
                continue
            }
            lines.append(line)
            if lines.count & 255 == 0 && isCancelled() { throw RegletError.write("The write operation was cancelled.") }
        }

        // A block whose content collapsed to nothing has no line box (only anchors keep one to stand at).
        if lines.count == 1 && lines[0].atoms.allSatisfy({ $0.kind == .anchor }) && !lines[0].forced {
            lines[0].top = 0
            lines[0].bottom = 0
            return lines[0].atoms.isEmpty ? [] : lines
        }
        for (i, current) in lines.enumerated() {
            place(current, block.style, width, first: i == 0, last: i == lines.count - 1)
        }
        return lines
    }

    /// The next line from `index` on, at most `limit` wide: up to the last break opportunity before an atom that does
    /// not fit, or a forced break. Nil when nothing is left. Floats met on the way go to the line's `floats`; the caller
    /// places those that come before any content first.
    func next(_ atoms: [CssAtom?], _ index: inout Int, _ limit: Double) -> CssLine? {
        let line = CssLine()
        var sources: [Int] = []
        var floatSources: [Int] = []
        var lastBreak = -1
        var lineWidth = 0.0
        while index < atoms.count {
            guard let atom = atoms[index], atom.kind != .lineBreak else {
                line.forced = true
                line.clear = atoms[index]?.style.clear ?? "none"
                index += 1
                return line
            }
            if atom.kind == .float || atom.kind == .outOfFlow {
                line.floats.append(atom)
                floatSources.append(index)
                index += 1
                continue
            }
            if atom.kind == .space && atom.collapsible && !line.hasContent {
                index += 1
                continue
            }
            if (atom.kind == .word || atom.kind == .image || atom.kind == .inlineBlock) && lastBreak >= 0 && lineWidth + atom.width > limit + 1e-6 {
                // The atoms after the last break opportunity go to the next line, with the floats met among them.
                let from = lastBreak + 1 < line.atoms.count ? sources[lastBreak + 1] : index
                line.atoms.removeSubrange((lastBreak + 1)...)
                while let last = floatSources.last, last >= from {
                    floatSources.removeLast()
                    line.floats.removeLast()
                }
                index = from
                return line
            }
            if (atom.kind == .image || atom.kind == .inlineBlock) && atom.style.wraps, let previous = line.atoms.last, previous.kind != .space {
                lastBreak = line.atoms.count - 1
            }
            line.atoms.append(atom)
            sources.append(index)
            lineWidth += atom.width
            line.hasContent = line.hasContent || atom.kind != .anchor
            if atom.breakAfter { lastBreak = line.atoms.count - 1 }
            index += 1
        }
        return line.atoms.isEmpty && line.floats.isEmpty ? nil : line
    }

    /// A line's height from its atoms and the block's strut, and its alignment in a width.
    func place(_ line: CssLine, _ style: CssStyle, _ width: Double, first: Bool, last: Bool) {
        let strut = self.strut(style)
        line.top = strut.top
        line.bottom = strut.bottom
        for atom in line.atoms where atom.kind != .anchor {
            line.top = max(line.top, atom.top)
            line.bottom = max(line.bottom, atom.bottom)
        }
        Self.align(line, style, width, first: first, last: last)
    }

    /// The narrowest width the content fits without overflowing (its widest unbreakable piece) and the width it takes
    /// without breaking a line (CSS 2.1 §17.5.2.2, min-content and max-content).
    func intrinsic(_ block: CssBlock) throws -> (min: Double, max: Double) {
        let atoms = try self.atoms(block.inlines ?? [], [], 0, nil, intrinsic: true)
        let indent = block.style.textIndent.kind == .points ? block.style.textIndent.value : 0
        var (minimum, maximum, piece, line, hanging) = (0.0, 0.0, 0.0, indent, 0.0)
        for item in atoms {
            if let atom = item, atom.kind == .float {
                // A float takes its width beside the line, and needs at least its narrowest width.
                minimum = max(minimum, atom.minWidth)
                line += atom.width
                continue
            }
            if let atom = item, atom.kind == .outOfFlow { continue }
            guard let atom = item, atom.kind != .lineBreak else {
                minimum = max(minimum, piece)
                maximum = max(maximum, line - hanging)
                (piece, line, hanging) = (0, 0, 0)
                continue
            }
            if atom.kind == .anchor { continue }
            if (atom.kind == .image || atom.kind == .inlineBlock) && atom.style.wraps && piece > 0 {
                minimum = max(minimum, piece)
                piece = 0
            }
            if atom.kind == .inlineBlock {
                // Its narrowest width is the piece; it fills the line with its widest.
                line += atom.width
                hanging = 0
                piece += atom.minWidth
                continue
            }
            line += atom.width
            hanging = atom.kind == .space && (atom.collapsible || atom.style.wraps) ? hanging + atom.width : 0
            if atom.breakAfter {
                minimum = max(minimum, piece)
                piece = 0
            } else {
                piece += atom.width
            }
        }
        return (max(minimum, piece), max(maximum, line - hanging))
    }

    /// The width of a line without its hanging spaces at the end.
    private static func contentWidth(_ atoms: [CssAtom]) -> Double {
        var end = atoms.count
        while end > 0 && atoms[end - 1].kind == .space && (atoms[end - 1].collapsible || atoms[end - 1].style.wraps) { end -= 1 }
        return atoms[..<end].reduce(0) { $0 + $1.width }
    }

    private static func align(_ line: CssLine, _ style: CssStyle, _ width: Double, first: Bool, last: Bool) {
        let indent = first ? style.textIndent.resolve(width) : 0
        let used = contentWidth(line.atoms)
        let free = width - indent - used
        switch style.textAlign {
        case .right: line.left = indent + free
        case .center: line.left = indent + free / 2
        default: line.left = indent
        }
        guard style.textAlign == .justify, !last, !line.forced, free > 0 else { return }
        guard let end = line.atoms.lastIndex(where: { $0.kind != .space }) else { return }
        let spaces = line.atoms[...end].filter { $0.kind == .space }
        for space in spaces { space.extra = free / Double(spaces.count) }
    }

    /// The strut of a block: every line is at least as high as the block's own font and line height make it.
    func strut(_ style: CssStyle) -> (top: Double, bottom: Double) { Self.extent(fonts.font(style), style, 0) }

    /// The part of a text's inline box above and below the baseline: its content area with half the leading on each side.
    private static func extent(_ font: CssFont, _ style: CssStyle, _ shift: Double) -> (top: Double, bottom: Double) {
        let ascent = font.metrics.ascentEm * style.fontSize
        let descent = font.metrics.descentEm * style.fontSize
        let halfLeading = (style.lineHeight(normalLineHeight(font)) - ascent - descent) / 2
        return (ascent + halfLeading + shift, descent + halfLeading - shift)
    }

    /// The factor of `line-height: normal`: the font file's own for an embedded font; 1.15 for a standard font, as
    /// browsers give Arial, Helvetica, Times and Courier (the document model's 1.2 is Word's).
    private static func normalLineHeight(_ font: CssFont) -> Double { font.metrics.isEmbedded ? font.metrics.lineHeightEm : 1.15 }

    /// The atoms of the inline content.
    private func atoms(_ inlines: [CssInline], _ tags: [(tag: PdfTag?, key: Int64)], _ width: Double, _ insideMarker: CssMarker?, intrinsic: Bool) throws -> [CssAtom?] {
        var atoms: [CssAtom?] = []
        if let insideMarker { atoms += marker(insideMarker).map { $0 } }

        // A collapsible space after a collapsible space (also across inline elements) or at the start of the block is dropped.
        var afterSpace = true
        for (index, inline) in inlines.enumerated() {
            let before = atoms.count
            defer {
                if index < tags.count {
                    for case let atom? in atoms[before...] where atom.kind == .word || atom.kind == .space || atom.kind == .image {
                        (atom.tag, atom.key) = tags[index]
                    }
                }
            }
            switch inline {
            case let .lineBreak(style, span):
                atoms.append(CssAtom(.lineBreak, style, span: span))
                afterSpace = true
            case let .floating(box, style, span):
                let (floatMin, floatMax) = intrinsic ? try outerIntrinsic?(box) ?? (0, 0) : (0, 0)
                atoms.append(CssAtom(.float, style, span: span, width: floatMax, minWidth: floatMin, box: box))
            case let .outOfFlow(box, style, span):
                atoms.append(CssAtom(.outOfFlow, style, span: span, box: box))
            case let .inlineBlock(box, style, span):
                if intrinsic {
                    let (blockMin, blockMax) = try outerIntrinsic?(box) ?? (0, 0)
                    atoms.append(CssAtom(.inlineBlock, style, span: span, width: blockMax, minWidth: blockMin, box: box))
                } else {
                    let (blockWidth, blockHeight, blockAscent) = try inlineBlockSize?(box, width) ?? (0, 0, 0)
                    atoms.append(CssAtom(
                        .inlineBlock, style, span: span, width: blockWidth, top: blockAscent + style.baselineShift,
                        bottom: blockHeight - blockAscent - style.baselineShift, box: box, containing: width))
                }
                afterSpace = false
            case let .anchor(name, style, span, set):
                let atom = CssAtom(.anchor, style, span: span, text: name)
                atom.set = set
                atoms.append(atom)
            case let .image(image, style, span):
                let (imageWidth, imageHeight) = CssImageSize.resolve(image, style, width, pageHeight())
                atoms.append(CssAtom(
                    .image, style, span: span, width: imageWidth, top: imageHeight + style.baselineShift,
                    bottom: -style.baselineShift, image: image, imageHeight: imageHeight))
                afterSpace = false
            case let .text(text, style, span):
                afterSpace = self.text(text, style, span, &atoms, afterSpace)
            }
        }
        return atoms
    }

    /// A letter as .NET `char.IsLetter` sees it (general category L).
    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    private func text(_ source: String, _ style: CssStyle, _ span: CssSpan?, _ atoms: inout [CssAtom?], _ afterSpace: Bool) -> Bool {
        var afterSpace = afterSpace
        let font = fonts.font(style)
        let (top, bottom) = Self.extent(font, style, style.baselineShift)
        let value = Self.transform(source.replacingOccurrences(of: "\u{AD}", with: ""), style.textTransform)
        var word = String.UnicodeScalarView()
        var spaces = ""

        func addWord(breakAfter: Bool = false) {
            if word.isEmpty { return }
            let content = String(word)
            atoms.append(CssAtom(
                .word, style, span: span, text: content, font: font,
                width: font.measure(content, style.fontSize) + style.letterSpacing * Double(content.count), top: top, bottom: bottom,
                breakAfter: breakAfter))
            word = String.UnicodeScalarView()
        }

        func addSpace(_ content: String, _ collapsible: Bool) {
            atoms.append(CssAtom(
                .space, style, span: span, text: content, font: font,
                width: font.measure(content, style.fontSize) + (style.letterSpacing + style.wordSpacing) * Double(content.utf16.count),
                top: top, bottom: bottom, collapsible: collapsible, breakAfter: style.wraps))
        }

        // Scalar by scalar, so a CR LF pair is two characters as in .NET.
        for c in value.unicodeScalars {
            let newline = c == "\n" || c == "\r" || c == "\u{0C}"
            if newline && style.preservesNewlines {
                addWord()
                if !spaces.isEmpty {
                    addSpace(spaces, false)
                    spaces = ""
                }
                if c != "\r" { atoms.append(nil) }
                afterSpace = true
                continue
            }
            if c == " " || c == "\t" || newline {
                addWord()
                if style.preservesSpaces {
                    spaces += c == "\t" ? "        " : " "
                } else if !afterSpace {
                    addSpace(" ", true)
                    afterSpace = true
                }
                continue
            }
            if !spaces.isEmpty {
                addSpace(spaces, false)
                spaces = ""
            }
            word.append(c)
            // A line may break after a hyphen that follows a letter (UAX #14 class HY and U+2010).
            if c == "-" || c == "\u{2010}", style.wraps, word.count > 1, Self.isLetter(word[word.index(word.endIndex, offsetBy: -2)]) {
                addWord(breakAfter: true)
            }
            afterSpace = false
        }
        addWord()
        if !spaces.isEmpty { addSpace(spaces, false) }
        return afterSpace
    }

    private static func transform(_ text: String, _ transform: String) -> String {
        switch transform {
        case "uppercase": return text.uppercased()
        case "lowercase": return text.lowercased()
        case "capitalize":
            var result = ""
            var previous: Character?
            for c in text {
                result += c.isLetter && (previous == nil || previous!.isWhitespace) ? c.uppercased() : String(c)
                previous = c
            }
            return result
        default: return text
        }
    }

    /// An inside marker: a bullet shape, or the marker text, followed by a space.
    private func marker(_ marker: CssMarker) -> [CssAtom] {
        let style = marker.style
        let font = fonts.font(style)
        let (top, bottom) = Self.extent(font, style, 0)
        let space = font.measure(" ", style.fontSize)
        if CssMarkers.isBullet(marker.type) {
            return [CssAtom(.bullet, style, text: marker.type, width: style.fontSize * Self.bulletSize + space, top: top, bottom: bottom)]
        }
        let text = CssMarkers.text(marker.type, marker.ordinal)
        let atoms = [
            CssAtom(.word, style, text: text, font: font, width: font.measure(text, style.fontSize), top: top, bottom: bottom),
            CssAtom(.space, style, text: " ", font: font, width: space, top: top, bottom: bottom),
        ]
        for atom in atoms { (atom.tag, atom.key) = (marker.tag, marker.tag?.key ?? 0) }
        return atoms
    }
}

/// The size of a replaced element: its CSS width and height, the intrinsic size and ratio, and the min and max sizes.
enum CssImageSize {
    static func resolve(_ image: CssImage, _ style: CssStyle, _ containingWidth: Double, _ maxHeight: Double) -> (width: Double, height: Double) {
        let width: Double? = style.width.isAuto ? nil : style.width.resolve(containingWidth)
        let height: Double? = style.height.kind == .points ? style.height.value : nil
        let ratio = image.height > 0 ? image.width / image.height : 1
        var w: Double, h: Double
        switch (width, height) {
        case let (a?, b?): (w, h) = (a, b)
        case let (a?, nil): (w, h) = (a, ratio > 0 ? a / ratio : image.height)
        case let (nil, b?): (w, h) = (b * ratio, b)
        default: (w, h) = (image.width, image.height)
        }

        let maxWidth = style.maxWidth.isNone ? Double.infinity : style.maxWidth.resolve(containingWidth)
        let minWidth = style.minWidth.resolve(containingWidth)
        if w > maxWidth {
            h = height == nil ? h * maxWidth / w : h
            w = maxWidth
        }
        if w < minWidth {
            h = height == nil && w > 0 ? h * minWidth / w : h
            w = minWidth
        }

        // shortcut: a picture taller than the page area is scaled down to it (a browser splits it over pages).
        if h > maxHeight && maxHeight > 0 {
            w *= maxHeight / h
            h = maxHeight
        }
        return (max(0, w), max(0, h))
    }
}

/// The text of list markers.
enum CssMarkers {
    static func isBullet(_ type: String) -> Bool { type == "disc" || type == "circle" || type == "square" }

    static func text(_ type: String, _ ordinal: Int) -> String {
        switch type {
        case "decimal-leading-zero": return (ordinal < 0 ? "-" : "") + (abs(ordinal) < 10 ? "0" : "") + String(abs(ordinal)) + "."
        case "lower-alpha" where ordinal > 0, "lower-latin" where ordinal > 0: return ListNumbers.format(ordinal, .lowerLetter) + "."
        case "upper-alpha" where ordinal > 0, "upper-latin" where ordinal > 0: return ListNumbers.format(ordinal, .upperLetter) + "."
        case "lower-roman": return ListNumbers.format(ordinal, .lowerRoman) + "."
        case "upper-roman": return ListNumbers.format(ordinal, .upperRoman) + "."
        case "lower-greek" where ordinal > 0: return greek(ordinal) + "."
        default: return String(ordinal) + "."
        }
    }

    private static func greek(_ number: Int) -> String {
        let letters = Array("αβγδεζηθικλμνξοπρστυφχψω")
        var number = number
        var result = ""
        while number > 0 {
            number -= 1
            result.insert(letters[number % letters.count], at: result.startIndex)
            number /= letters.count
        }
        return result
    }
}
