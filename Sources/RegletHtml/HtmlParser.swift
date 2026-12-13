import Foundation
import RegletCore

/// A node of the tree the tolerant HTML parser builds: an element (`name` set) or a text.
package final class HtmlNode {
    package let name: String?
    package var text: String
    package var attributes: [String: String] = [:]
    /// The attribute names in the order of the source (for writing XHTML).
    var attributeOrder: [String] = []
    package var children: [HtmlNode] = []
    package weak var parent: HtmlNode?
    /// The element's place in document order, set while the style sheet is applied (ADR-0049).
    var index = 0

    package init(name: String? = nil, text: String = "") {
        self.name = name
        self.text = text
    }

    package var isText: Bool { name == nil }

    package func attribute(_ key: String) -> String? { attributes[key] }

    package func append(_ child: HtmlNode) {
        child.parent = self
        children.append(child)
    }

    package func textContent() -> String {
        var result = ""
        var stack: [HtmlNode] = [self]
        while let node = stack.popLast() {
            if node.isText {
                result += node.text
            } else if node === self || node.name != "style" { // a stylesheet is no text of its parent
                for child in node.children.reversed() { stack.append(child) }
            }
        }
        return result
    }
}

/// UTF-16 character classes, as .NET's `char` methods see them.
enum HtmlChars {
    static func isLetter(_ u: UInt16) -> Bool {
        if u < 128 { return (u >= 65 && u <= 90) || (u >= 97 && u <= 122) }
        guard let scalar = Unicode.Scalar(u) else { return false }
        return Character(scalar).isLetter
    }

    static func isLetterOrDigit(_ u: UInt16) -> Bool {
        if u < 128 { return isLetter(u) || (u >= 48 && u <= 57) }
        guard let scalar = Unicode.Scalar(u) else { return false }
        return Character(scalar).isLetter || Character(scalar).isNumber
    }

    static func isWhiteSpace(_ u: UInt16) -> Bool {
        if u < 128 { return u == 32 || (u >= 9 && u <= 13) }
        if u == 0x85 || u == 0xA0 { return true }
        guard let scalar = Unicode.Scalar(u) else { return false }
        return Character(scalar).isWhitespace
    }
}

/// A tolerant HTML tokenizer and tree builder (ADR-0032): implied end tags for the elements that
/// have them, void elements, raw text elements, character references. It builds the tree without
/// recursion and never reads anything from outside the string.
package enum HtmlParser {
    /// The deepest nesting of the tree; deeper elements are attached to the deepest one.
    static let maxDepth = 256

    static let void: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
    ]
    private static let rawText: Set<String> = ["script", "style", "textarea", "title"]
    private static let closesParagraph: Set<String> = [
        "p", "div", "ul", "ol", "dl", "table", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "blockquote", "hr", "form", "fieldset",
        "section", "article", "aside", "header", "footer", "nav", "main", "figure", "address", "center", "details",
    ]
    private static let paragraphBoundary: Set<String> = [
        "td", "th", "table", "li", "body", "html", "blockquote", "div", "section", "article", "aside", "header", "footer", "nav",
        "main", "figure", "center", "details", "form", "fieldset", "dd", "dt", "caption",
    ]

    private static func str(_ chars: [UInt16], _ from: Int, _ to: Int) -> String {
        String(decoding: chars[from..<to], as: UTF16.self)
    }

    private static func indexOf(_ chars: [UInt16], _ unit: UInt16, from: Int) -> Int {
        var i = from
        while i < chars.count { if chars[i] == unit { return i }; i += 1 }
        return -1
    }

    private static func startsWith(_ chars: [UInt16], at index: Int, _ pattern: String) -> Bool {
        let p = Array(pattern.utf16)
        guard index + p.count <= chars.count else { return false }
        for k in 0..<p.count where chars[index + k] != p[k] { return false }
        return true
    }

    private static func indexOf(_ chars: [UInt16], _ pattern: String, from: Int, ignoreCase: Bool) -> Int {
        let p = Array(pattern.utf16)
        func fold(_ u: UInt16) -> UInt16 { ignoreCase && u >= 65 && u <= 90 ? u + 32 : u }
        var i = from
        while i + p.count <= chars.count {
            var match = true
            for k in 0..<p.count where fold(chars[i + k]) != fold(p[k]) { match = false; break }
            if match { return i }
            i += 1
        }
        return -1
    }

    package static func parse(_ html: String, maxNodes: Int = 5_000_000) throws -> HtmlNode {
        let chars = Array(html.utf16)
        let root = HtmlNode(name: "#root")
        var open: [HtmlNode] = [root]
        var nodes = 0
        var i = 0
        var text: [UInt16] = []

        func flushText() {
            if text.isEmpty { return }
            open[open.count - 1].append(HtmlNode(text: decodeReferences(String(decoding: text, as: UTF16.self))))
            text.removeAll(keepingCapacity: true)
        }

        while i < chars.count {
            nodes += 1
            if nodes > maxNodes {
                throw RegletError.validation("The HTML document has too many elements.")
            }

            let c = chars[i]
            if c != 60 { // '<'
                var next = indexOf(chars, 60, from: i)
                if next < 0 { next = chars.count }
                text.append(contentsOf: chars[i..<next])
                i = next
                continue
            }

            if startsWith(chars, at: i, "<!--") {
                let end = indexOf(chars, "-->", from: i + 4, ignoreCase: false)
                i = end < 0 ? chars.count : end + 3
                continue
            }

            if i + 1 < chars.count && (chars[i + 1] == 33 || chars[i + 1] == 63) { // '!' '?'
                let end = indexOf(chars, 62, from: i)
                i = end < 0 ? chars.count : end + 1
                continue
            }

            if i + 1 < chars.count && chars[i + 1] == 47 { // '/'
                var j = i + 2
                let nameStart = j
                while j < chars.count && (HtmlChars.isLetterOrDigit(chars[j]) || chars[j] == 45 || chars[j] == 58) { j += 1 }
                if j == nameStart {
                    text.append(60)
                    i += 1
                    continue
                }

                let name = str(chars, nameStart, j).lowercased()
                let close = indexOf(chars, 62, from: j)
                i = close < 0 ? chars.count : close + 1
                flushText()
                var k = open.count - 1
                while k > 0 {
                    if open[k].name == name {
                        open.removeSubrange(k...)
                        break
                    }
                    k -= 1
                }
                continue
            }

            if i + 1 >= chars.count || !HtmlChars.isLetter(chars[i + 1]) {
                text.append(60)
                i += 1
                continue
            }

            // A start tag.
            flushText()
            var p = i + 1
            let start = p
            while p < chars.count && (HtmlChars.isLetterOrDigit(chars[p]) || chars[p] == 45 || chars[p] == 58) { p += 1 }
            let tag = str(chars, start, p).lowercased()
            var attributes: [String: String] = [:]
            var attributeOrder: [String] = []
            var selfClosing = false
            while p < chars.count && chars[p] != 62 {
                if HtmlChars.isWhiteSpace(chars[p]) {
                    p += 1
                    continue
                }

                if chars[p] == 47 {
                    selfClosing = true
                    p += 1
                    continue
                }

                selfClosing = false
                let attributeStart = p
                while p < chars.count && !HtmlChars.isWhiteSpace(chars[p]) && chars[p] != 61 && chars[p] != 62 && chars[p] != 47 { p += 1 }
                let attributeName = str(chars, attributeStart, p).lowercased()
                while p < chars.count && HtmlChars.isWhiteSpace(chars[p]) { p += 1 }

                var value = ""
                if p < chars.count && chars[p] == 61 {
                    p += 1
                    while p < chars.count && HtmlChars.isWhiteSpace(chars[p]) { p += 1 }
                    if p < chars.count && (chars[p] == 34 || chars[p] == 39) {
                        let quote = chars[p]
                        p += 1
                        var valueEnd = indexOf(chars, quote, from: p)
                        if valueEnd < 0 { valueEnd = chars.count }
                        value = str(chars, p, valueEnd)
                        p = min(chars.count, valueEnd + 1)
                    } else {
                        let valueStart = p
                        while p < chars.count && !HtmlChars.isWhiteSpace(chars[p]) && chars[p] != 62 { p += 1 }
                        value = str(chars, valueStart, p)
                    }
                }

                if !attributeName.isEmpty && attributes[attributeName] == nil {
                    attributes[attributeName] = decodeReferences(value)
                    attributeOrder.append(attributeName)
                }
            }

            i = p < chars.count ? p + 1 : chars.count

            implyEndTags(&open, tag)
            let element = HtmlNode(name: tag)
            element.attributes = attributes
            element.attributeOrder = attributeOrder
            open[open.count - 1].append(element)
            if rawText.contains(tag) && !selfClosing {
                let closeTag = indexOf(chars, "</" + tag, from: i, ignoreCase: true)
                let contentEnd = closeTag < 0 ? chars.count : closeTag
                if tag == "title" || tag == "textarea" {
                    element.append(HtmlNode(text: decodeReferences(str(chars, i, contentEnd))))
                } else if tag == "style" {
                    element.append(HtmlNode(text: str(chars, i, contentEnd)))
                }

                let after = closeTag < 0 ? -1 : indexOf(chars, 62, from: closeTag)
                i = after < 0 ? chars.count : after + 1
                continue
            }

            if !void.contains(tag) && !selfClosing && open.count < maxDepth {
                open.append(element)
            }
        }

        flushText()
        return root
    }

    private static func find(_ open: [HtmlNode], match: (String) -> Bool, stop: (String) -> Bool) -> Int {
        var k = open.count - 1
        while k > 0 {
            let name = open[k].name!
            if match(name) { return k }
            if stop(name) { return -1 }
            k -= 1
        }
        return -1
    }

    private static func implyEndTags(_ open: inout [HtmlNode], _ tag: String) {
        func closeTo(_ index: Int) {
            if index > 0 { open.removeSubrange(index...) }
        }

        if closesParagraph.contains(tag) {
            closeTo(find(open, match: { $0 == "p" }, stop: { paragraphBoundary.contains($0) }))
        }

        switch tag {
        case "li":
            closeTo(find(open, match: { $0 == "li" }, stop: { $0 == "ul" || $0 == "ol" || $0 == "table" }))
        case "dt", "dd":
            closeTo(find(open, match: { $0 == "dt" || $0 == "dd" }, stop: { $0 == "dl" }))
        case "td", "th":
            closeTo(find(open, match: { $0 == "td" || $0 == "th" }, stop: { $0 == "tr" || $0 == "table" }))
        case "tr":
            closeTo(find(open, match: { $0 == "tr" }, stop: { $0 == "table" || $0 == "thead" || $0 == "tbody" || $0 == "tfoot" }))
        case "thead", "tbody", "tfoot":
            closeTo(find(open, match: { $0 == "thead" || $0 == "tbody" || $0 == "tfoot" }, stop: { $0 == "table" }))
        case "option":
            closeTo(find(open, match: { $0 == "option" }, stop: { $0 == "select" }))
        default:
            break
        }
    }

    private static let latin1: [String] = [
        "nbsp", "iexcl", "cent", "pound", "curren", "yen", "brvbar", "sect", "uml", "copy", "ordf", "laquo", "not", "shy", "reg", "macr",
        "deg", "plusmn", "sup2", "sup3", "acute", "micro", "para", "middot", "cedil", "sup1", "ordm", "raquo", "frac14", "frac12", "frac34", "iquest",
        "Agrave", "Aacute", "Acirc", "Atilde", "Auml", "Aring", "AElig", "Ccedil", "Egrave", "Eacute", "Ecirc", "Euml", "Igrave", "Iacute", "Icirc", "Iuml",
        "ETH", "Ntilde", "Ograve", "Oacute", "Ocirc", "Otilde", "Ouml", "times", "Oslash", "Ugrave", "Uacute", "Ucirc", "Uuml", "Yacute", "THORN", "szlig",
        "agrave", "aacute", "acirc", "atilde", "auml", "aring", "aelig", "ccedil", "egrave", "eacute", "ecirc", "euml", "igrave", "iacute", "icirc", "iuml",
        "eth", "ntilde", "ograve", "oacute", "ocirc", "otilde", "ouml", "divide", "oslash", "ugrave", "uacute", "ucirc", "uuml", "yacute", "thorn", "yuml",
    ]

    private static let named: [String: String] = {
        var map: [String: String] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
            "ndash": "\u{2013}", "mdash": "\u{2014}", "lsquo": "\u{2018}", "rsquo": "\u{2019}", "sbquo": "\u{201A}",
            "ldquo": "\u{201C}", "rdquo": "\u{201D}", "bdquo": "\u{201E}", "dagger": "\u{2020}", "Dagger": "\u{2021}",
            "bull": "\u{2022}", "hellip": "\u{2026}", "permil": "\u{2030}", "lsaquo": "\u{2039}", "rsaquo": "\u{203A}",
            "euro": "\u{20AC}", "trade": "\u{2122}", "larr": "\u{2190}", "uarr": "\u{2191}", "rarr": "\u{2192}", "darr": "\u{2193}",
            "harr": "\u{2194}", "minus": "\u{2212}", "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}",
            "zwnj": "\u{200C}", "zwj": "\u{200D}", "infin": "\u{221E}", "ne": "\u{2260}", "le": "\u{2264}", "ge": "\u{2265}",
            "asymp": "\u{2248}", "sum": "\u{2211}", "radic": "\u{221A}", "alpha": "\u{03B1}", "beta": "\u{03B2}", "gamma": "\u{03B3}",
            "delta": "\u{03B4}", "mu": "\u{03BC}", "pi": "\u{03C0}", "sigma": "\u{03C3}", "omega": "\u{03C9}", "Omega": "\u{03A9}",
        ]
        for (k, name) in latin1.enumerated() {
            map[name] = String(UnicodeScalar(UInt32(160 + k))!)
        }
        return map
    }()

    /// Replaces character references (numeric and the named ones above); an unknown one stays as written.
    static func decodeReferences(_ string: String) -> String {
        let text = Array(string.utf16)
        if !text.contains(38) { return string }
        var builder: [UInt16] = []
        builder.reserveCapacity(text.count)
        var i = 0
        while i < text.count {
            if text[i] != 38 {
                builder.append(text[i])
                i += 1
                continue
            }

            let end = indexOf(text, 59, from: i + 1)
            if end < 0 || end - i > 32 {
                builder.append(38)
                i += 1
                continue
            }

            let body = Array(text[(i + 1)..<end])
            var replacement: String?
            if body.count > 1 && body[0] == 35 { // '#'
                let hex = body[1] == 120 || body[1] == 88
                let digits = Array(hex ? body[2...] : body[1...])
                if let code = parseCode(digits, hex: hex), code > 0, code <= 0x10FFFF, !(code >= 0xD800 && code <= 0xDFFF),
                   let scalar = Unicode.Scalar(UInt32(code)) {
                    replacement = String(scalar)
                }
            } else if let value = named[String(decoding: body, as: UTF16.self)] {
                replacement = value
            }

            guard let replacement else {
                builder.append(38)
                i += 1
                continue
            }

            builder.append(contentsOf: Array(replacement.utf16))
            i = end + 1
        }

        return String(decoding: builder, as: UTF16.self)
    }

    /// `int.TryParse` with digits only (decimal) or hex digits; nil when empty, malformed or too large.
    private static func parseCode(_ digits: [UInt16], hex: Bool) -> Int? {
        var d = digits
        if hex { // NumberStyles.HexNumber allows surrounding white space
            while let f = d.first, HtmlChars.isWhiteSpace(f) { d.removeFirst() }
            while let l = d.last, HtmlChars.isWhiteSpace(l) { d.removeLast() }
        }
        if d.isEmpty { return nil }
        var value = 0
        for u in d {
            var digit: Int
            switch u {
            case 48...57: digit = Int(u) - 48
            case 97...102 where hex: digit = Int(u) - 87
            case 65...70 where hex: digit = Int(u) - 55
            default: return nil
            }
            let (m, o1) = value.multipliedReportingOverflow(by: hex ? 16 : 10)
            let (a, o2) = m.addingReportingOverflow(digit)
            if o1 || o2 || a > Int(Int32.max) { return nil }
            value = a
            digit = 0
        }
        return value
    }
}
