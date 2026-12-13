import Foundation
import RegletCore

/// Text as UTF-16 code units, the unit the .NET reference indexes by.
typealias Utf16 = [UInt16]

enum MarkdownKind {
    case document, blockQuote, list, item, paragraph, heading, thematicBreak, codeBlock, htmlBlock, table, tableRow, tableCell
    case text, softBreak, lineBreak, emphasis, strong, strikethrough, code, htmlInline, link, image
}

enum MarkdownAlignment {
    case none, left, center, right
}

/// The list marker of a list or list item (CommonMark 5.2/5.3).
final class MarkdownListData {
    var ordered = false
    var marker: UInt16 = 0
    var start = 1
    var markerOffset = 0
    var padding = 0
    var tight = true

    func matches(_ other: MarkdownListData) -> Bool { ordered == other.ordered && marker == other.marker }
}

/// Owns every node of a tree. The nodes link each other weakly, so a deep or long tree is freed without recursion.
final class MarkdownArena {
    private(set) var nodes: [MarkdownNode] = []

    func make(_ kind: MarkdownKind) -> MarkdownNode {
        let node = MarkdownNode(kind)
        nodes.append(node)
        return node
    }

    func text(_ literal: Utf16) -> MarkdownNode {
        let node = make(.text)
        node.literal = literal
        return node
    }
}

/// A node of the Markdown syntax tree: blocks while parsing lines, inlines after.
final class MarkdownNode {
    let kind: MarkdownKind
    private(set) weak var parent: MarkdownNode?
    private(set) weak var firstChild: MarkdownNode?
    private(set) weak var lastChild: MarkdownNode?
    private(set) weak var previous: MarkdownNode?
    private(set) weak var next: MarkdownNode?
    var open = true
    var content: Utf16 = []
    var literal: Utf16 = []
    var startLine = 0
    var endLine = 0
    var level = 0
    var fenced = false
    var fenceChar: UInt16 = 0
    var fenceLength = 0
    var fenceOffset = 0
    var info: Utf16 = []
    var htmlBlockType = 0
    var listData: MarkdownListData?
    var destination: Utf16 = []
    var title: Utf16 = []
    var alignments: [MarkdownAlignment] = []
    var alignment = MarkdownAlignment.none
    var header = false
    /// A paragraph that starts a GFM task list item (decided on its source).
    var task = false
    /// Text from a backslash escape or a character reference: it is not part of an extended autolink.
    var escaped = false

    init(_ kind: MarkdownKind) { self.kind = kind }

    func appendChild(_ child: MarkdownNode) {
        child.unlink()
        child.parent = self
        if let last = lastChild {
            last.next = child
            child.previous = last
            lastChild = child
        } else {
            firstChild = child
            lastChild = child
        }
    }

    func insertAfter(_ sibling: MarkdownNode) {
        sibling.unlink()
        sibling.next = next
        next?.previous = sibling
        sibling.previous = self
        next = sibling
        sibling.parent = parent
        if sibling.next == nil { parent?.lastChild = sibling }
    }

    func unlink() {
        if let previous { previous.next = next } else { parent?.firstChild = next }
        if let next { next.previous = previous } else { parent?.lastChild = previous }
        parent = nil
        next = nil
        previous = nil
    }
}

/// Character classes and shared scanners (CommonMark 0.31.2).
enum MarkdownSyntax {
    static func u(_ text: String) -> Utf16 { Array(text.utf16) }
    static func s(_ units: Utf16) -> String { String(decoding: units, as: UTF16.self) }
    static func s(_ units: ArraySlice<UInt16>) -> String { String(decoding: units, as: UTF16.self) }

    static let space: UInt16 = 32, tab: UInt16 = 9, newline: UInt16 = 10, carriageReturn: UInt16 = 13

    static func isSpaceOrTab(_ c: Int) -> Bool { c == 32 || c == 9 }

    /// ASCII punctuation, the characters a backslash escapes.
    static func isEscapable(_ c: UInt16) -> Bool {
        (c >= 33 && c <= 47) || (c >= 58 && c <= 64) || (c >= 91 && c <= 96) || (c >= 123 && c <= 126)
    }

    static func isAsciiLetter(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
    static func isAsciiDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
    static func isAsciiLetterOrDigit(_ c: UInt16) -> Bool { isAsciiLetter(c) || isAsciiDigit(c) }

    /// The scalar at a UTF-16 index (a pair when the index is on either half of one).
    private static func scalar(_ text: Utf16, _ index: Int) -> Unicode.Scalar? {
        let c = text[index]
        if UTF16.isLeadSurrogate(c), index + 1 < text.count, UTF16.isTrailSurrogate(text[index + 1]) {
            return Unicode.Scalar(0x10000 + ((UInt32(c) - 0xD800) << 10) + (UInt32(text[index + 1]) - 0xDC00))
        }
        if UTF16.isTrailSurrogate(c), index > 0, UTF16.isLeadSurrogate(text[index - 1]) {
            return Unicode.Scalar(0x10000 + ((UInt32(text[index - 1]) - 0xD800) << 10) + (UInt32(c) - 0xDC00))
        }
        return Unicode.Scalar(c)
    }

    /// Unicode punctuation as CommonMark 0.31 defines it: the P and S categories.
    static func isPunctuation(_ text: Utf16, _ index: Int) -> Bool {
        guard index >= 0, index < text.count, let scalar = scalar(text, index) else { return false }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
             .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }

    /// Unicode whitespace: the Zs category, tab, line feed, form feed, carriage return; outside the text counts too.
    static func isWhitespace(_ text: Utf16, _ index: Int) -> Bool {
        guard index >= 0, index < text.count else { return true }
        let c = text[index]
        if c == 9 || c == 10 || c == 12 || c == 13 { return true }
        guard let scalar = Unicode.Scalar(c) else { return false }
        return scalar.properties.generalCategory == .spaceSeparator
    }

    /// `char.IsWhiteSpace` for a code unit.
    static func isCharWhitespace(_ c: UInt16) -> Bool {
        if c == 32 || (c >= 9 && c <= 13) || c == 0x85 || c == 0xA0 { return true }
        guard let scalar = Unicode.Scalar(c) else { return false }
        return scalar.properties.isWhitespace
    }

    static func trim(_ text: ArraySlice<UInt16>, _ set: Set<UInt16>) -> ArraySlice<UInt16> {
        var start = text.startIndex, end = text.endIndex
        while start < end, set.contains(text[start]) { start += 1 }
        while end > start, set.contains(text[end - 1]) { end -= 1 }
        return text[start..<end]
    }

    static let spaceTabNewline: Set<UInt16> = [32, 9, 10]
    static let spaceTab: Set<UInt16> = [32, 9]

    /// The index of `needle` in `text` from `start`, ASCII case-insensitively when asked.
    static func find(_ needle: Utf16, in text: Utf16, from start: Int, ignoreCase: Bool = false) -> Int? {
        guard !needle.isEmpty, needle.count <= text.count else { return nil }
        var i = start
        while i + needle.count <= text.count {
            var match = true
            for k in 0..<needle.count {
                var a = text[i + k], b = needle[k]
                if ignoreCase {
                    if a >= 65 && a <= 90 { a += 32 }
                    if b >= 65 && b <= 90 { b += 32 }
                }
                if a != b { match = false; break }
            }
            if match { return i }
            i += 1
        }
        return nil
    }

    static func startsWith(_ text: Utf16, _ at: Int, _ prefix: String, ignoreCase: Bool = false) -> Bool {
        let p = u(prefix)
        guard at >= 0, text.count - at >= p.count else { return false }
        for k in 0..<p.count {
            var a = text[at + k], b = p[k]
            if ignoreCase {
                if a >= 65 && a <= 90 { a += 32 }
                if b >= 65 && b <= 90 { b += 32 }
            }
            if a != b { return false }
        }
        return true
    }

    // MARK: - Raw HTML (CommonMark 6.6)

    private static func isWs(_ c: UInt16) -> Bool { isCharWhitespace(c) }

    private static func tagName(_ s: Utf16, _ p: Int) -> Int? {
        guard p < s.count, isAsciiLetter(s[p]) else { return nil }
        var q = p + 1
        while q < s.count, isAsciiLetterOrDigit(s[q]) || s[q] == 45 { q += 1 }
        return q
    }

    private static func attributeName(_ s: Utf16, _ p: Int) -> Int? {
        guard p < s.count, isAsciiLetter(s[p]) || s[p] == 95 || s[p] == 58 else { return nil }
        var q = p + 1
        while q < s.count, isAsciiLetterOrDigit(s[q]) || s[q] == 58 || s[q] == 46 || s[q] == 95 || s[q] == 45 { q += 1 }
        return q
    }

    private static func attributeValue(_ s: Utf16, _ p: Int) -> Int? {
        guard p < s.count else { return nil }
        let c = s[p]
        if c == 34 || c == 39 {
            var q = p + 1
            while q < s.count, s[q] != c { q += 1 }
            return q < s.count ? q + 1 : nil
        }
        var q = p
        while q < s.count {
            let d = s[q]
            if d == 34 || d == 39 || d == 61 || d == 60 || d == 62 || d == 96 || d <= 32 { break }
            q += 1
        }
        return q > p ? q : nil
    }

    private static func skipWs(_ s: Utf16, _ p: Int) -> Int {
        var q = p
        while q < s.count, isWs(s[q]) { q += 1 }
        return q
    }

    /// The end of an open tag at `p`, or nil.
    static func openTag(_ s: Utf16, _ p: Int) -> Int? {
        guard p < s.count, s[p] == 60, var q = tagName(s, p + 1) else { return nil }
        while true {
            let afterWs = skipWs(s, q)
            guard afterWs > q, let nameEnd = attributeName(s, afterWs) else { break }
            q = nameEnd
            let beforeEquals = skipWs(s, q)
            if beforeEquals < s.count, s[beforeEquals] == 61 {
                guard let valueEnd = attributeValue(s, skipWs(s, beforeEquals + 1)) else { return nil }
                q = valueEnd
            }
        }
        q = skipWs(s, q)
        if q < s.count, s[q] == 47 { q += 1 }
        return q < s.count && s[q] == 62 ? q + 1 : nil
    }

    /// The end of a closing tag at `p`, or nil.
    static func closeTag(_ s: Utf16, _ p: Int) -> Int? {
        guard p + 1 < s.count, s[p] == 60, s[p + 1] == 47, let nameEnd = tagName(s, p + 2) else { return nil }
        let q = skipWs(s, nameEnd)
        return q < s.count && s[q] == 62 ? q + 1 : nil
    }

    /// Remembers where a terminator occurs next (or that it does not), so each one is searched for once and a run of
    /// openers stays linear; positions only grow within a paragraph.
    final class TerminatorMemo {
        var missingFrom: [String: Int] = [:]
        var foundAt: [String: Int] = [:]

        func find(_ terminator: String, in s: Utf16, from start: Int) -> Int? {
            if let from = missingFrom[terminator], start >= from { return nil }
            if let index = foundAt[terminator], index >= start { return index }
            if let index = MarkdownSyntax.find(MarkdownSyntax.u(terminator), in: s, from: start) {
                foundAt[terminator] = index
                return index
            }
            missingFrom[terminator] = min(missingFrom[terminator] ?? Int.max, start)
            return nil
        }
    }

    /// The end of any raw HTML construct at `p` (open or closing tag, comment, processing instruction, declaration,
    /// CDATA), or nil.
    static func htmlTag(_ s: Utf16, _ p: Int, _ memo: TerminatorMemo) -> Int? {
        guard p < s.count, s[p] == 60 else { return nil }
        if let end = openTag(s, p) ?? closeTag(s, p) { return end }
        if startsWith(s, p, "<!-->") { return p + 5 }
        if startsWith(s, p, "<!--->") { return p + 6 }
        if startsWith(s, p, "<!--") { return memo.find("-->", in: s, from: p + 4).map { $0 + 3 } }
        if startsWith(s, p, "<?") { return memo.find("?>", in: s, from: p + 2).map { $0 + 2 } }
        if startsWith(s, p, "<![CDATA[") { return memo.find("]]>", in: s, from: p + 9).map { $0 + 3 } }
        if p + 2 < s.count, s[p + 1] == 33, isAsciiLetter(s[p + 2]) {
            var q = p + 2
            while q < s.count, isAsciiLetter(s[q]) { q += 1 }
            return memo.find(">", in: s, from: q).map { $0 + 1 }
        }
        return nil
    }

    // MARK: - Character references

    /// The length of a character reference at `p` (`&name;`, `&#123;`, `&#x1F;`), or nil.
    static func entityLength(_ s: Utf16, _ p: Int) -> Int? {
        guard p < s.count, s[p] == 38 else { return nil }
        var q = p + 1
        if q < s.count, s[q] == 35 {
            q += 1
            let hex = q < s.count && (s[q] == 120 || s[q] == 88)
            if hex { q += 1 }
            let start = q
            while q < s.count, hex ? isHex(s[q]) : isAsciiDigit(s[q]) { q += 1 }
            let digits = q - start
            guard digits >= 1, digits <= (hex ? 6 : 7), q < s.count, s[q] == 59 else { return nil }
            return q + 1 - p
        }
        guard q < s.count, isAsciiLetter(s[q]) else { return nil }
        let start = q
        q += 1
        while q < s.count, isAsciiLetterOrDigit(s[q]) { q += 1 }
        let length = q - start
        guard length >= 2, length <= 32, q < s.count, s[q] == 59 else { return nil }
        return q + 1 - p
    }

    static func isHex(_ c: UInt16) -> Bool { isAsciiDigit(c) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102) }

    /// A character reference as its character; a name HTML 4 does not know stays as written (as `WebUtility.HtmlDecode`).
    static func decodeEntity(_ entity: ArraySlice<UInt16>) -> Utf16 {
        let e = Array(entity)
        if e.count > 3, e[1] == 35 {
            let hex = e[2] == 120 || e[2] == 88
            let digits = s(e[(hex ? 3 : 2)..<(e.count - 1)])
            let code = Int(digits, radix: hex ? 16 : 10) ?? 0
            if code == 0 || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF) { return [0xFFFD] }
            return u(String(Unicode.Scalar(UInt32(code))!))
        }
        if let value = htmlEntities[s(e[1..<(e.count - 1)])] { return u(String(Unicode.Scalar(value)!)) }
        return e
    }

    /// The named character references of HTML 4 (the set `WebUtility.HtmlDecode` knows) and `apos`.
    static let htmlEntities: [String: UInt32] = {
        var map: [String: UInt32] = [
            "quot": 34, "amp": 38, "apos": 39, "lt": 60, "gt": 62, "OElig": 338, "oelig": 339, "Scaron": 352, "scaron": 353,
            "Yuml": 376, "circ": 710, "tilde": 732, "ensp": 8194, "emsp": 8195, "thinsp": 8201, "zwnj": 8204, "zwj": 8205,
            "lrm": 8206, "rlm": 8207, "ndash": 8211, "mdash": 8212, "lsquo": 8216, "rsquo": 8217, "sbquo": 8218, "ldquo": 8220,
            "rdquo": 8221, "bdquo": 8222, "dagger": 8224, "Dagger": 8225, "permil": 8240, "lsaquo": 8249, "rsaquo": 8250,
            "euro": 8364, "fnof": 402, "thetasym": 977, "upsih": 978, "piv": 982, "bull": 8226, "hellip": 8230, "prime": 8242,
            "Prime": 8243, "oline": 8254, "frasl": 8260, "weierp": 8472, "image": 8465, "real": 8476, "trade": 8482,
            "alefsym": 8501, "larr": 8592, "uarr": 8593, "rarr": 8594, "darr": 8595, "harr": 8596, "crarr": 8629,
            "lArr": 8656, "uArr": 8657, "rArr": 8658, "dArr": 8659, "hArr": 8660, "forall": 8704, "part": 8706, "exist": 8707,
            "empty": 8709, "nabla": 8711, "isin": 8712, "notin": 8713, "ni": 8715, "prod": 8719, "sum": 8721, "minus": 8722,
            "lowast": 8727, "radic": 8730, "prop": 8733, "infin": 8734, "ang": 8736, "and": 8743, "or": 8744, "cap": 8745,
            "cup": 8746, "int": 8747, "there4": 8756, "sim": 8764, "cong": 8773, "asymp": 8776, "ne": 8800, "equiv": 8801,
            "le": 8804, "ge": 8805, "sub": 8834, "sup": 8835, "nsub": 8836, "sube": 8838, "supe": 8839, "oplus": 8853,
            "otimes": 8855, "perp": 8869, "sdot": 8901, "lceil": 8968, "rceil": 8969, "lfloor": 8970, "rfloor": 8971,
            "lang": 9001, "rang": 9002, "loz": 9674, "spades": 9824, "clubs": 9827, "hearts": 9829, "diams": 9830,
        ]
        let latin1 = [
            "nbsp", "iexcl", "cent", "pound", "curren", "yen", "brvbar", "sect", "uml", "copy", "ordf", "laquo", "not", "shy",
            "reg", "macr", "deg", "plusmn", "sup2", "sup3", "acute", "micro", "para", "middot", "cedil", "sup1", "ordm", "raquo",
            "frac14", "frac12", "frac34", "iquest", "Agrave", "Aacute", "Acirc", "Atilde", "Auml", "Aring", "AElig", "Ccedil",
            "Egrave", "Eacute", "Ecirc", "Euml", "Igrave", "Iacute", "Icirc", "Iuml", "ETH", "Ntilde", "Ograve", "Oacute",
            "Ocirc", "Otilde", "Ouml", "times", "Oslash", "Ugrave", "Uacute", "Ucirc", "Uuml", "Yacute", "THORN", "szlig",
            "agrave", "aacute", "acirc", "atilde", "auml", "aring", "aelig", "ccedil", "egrave", "eacute", "ecirc", "euml",
            "igrave", "iacute", "icirc", "iuml", "eth", "ntilde", "ograve", "oacute", "ocirc", "otilde", "ouml", "divide",
            "oslash", "ugrave", "uacute", "ucirc", "uuml", "yacute", "thorn", "yuml",
        ]
        for (k, name) in latin1.enumerated() { map[name] = UInt32(160 + k) }
        let greekUpper = ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta", "Theta", "Iota", "Kappa", "Lambda", "Mu",
                          "Nu", "Xi", "Omicron", "Pi", "Rho"]
        for (k, name) in greekUpper.enumerated() { map[name] = UInt32(913 + k) }
        for (k, name) in ["Sigma", "Tau", "Upsilon", "Phi", "Chi", "Psi", "Omega"].enumerated() { map[name] = UInt32(931 + k) }
        let greekLower = ["alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta", "theta", "iota", "kappa", "lambda", "mu",
                          "nu", "xi", "omicron", "pi", "rho", "sigmaf", "sigma", "tau", "upsilon", "phi", "chi", "psi", "omega"]
        for (k, name) in greekLower.enumerated() { map[name] = UInt32(945 + k) }
        return map
    }()
}
