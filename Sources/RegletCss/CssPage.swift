import Foundation
import RegletCore
import RegletHtml

/// An `@page` rule (CSS Paged Media §3), as .NET `CssPageRule`: its selector, its page-context declarations and its
/// margin boxes.
struct CssPageRule {
    /// The page name it selects (lower case); nil for any page.
    var name: String?
    /// Selects the first page only.
    var first = false
    /// Selects left pages (1) or right pages (2) only; 0 for both.
    var side = 0
    /// Selects blank pages only, which this layout does not make.
    var blank = false
    /// The declarations of the page context other than size and margins, inherited by its margin boxes.
    var context = ""
    /// The declarations of its margin boxes by name (`top-center` and the others).
    var boxes: [String: String] = [:]
    /// Its `size` and `margin` declarations in order.
    var pageBox: [(String, String)] = []

    /// The specificity of §3.4: a page name over pseudo-classes, :first and :blank over :left and :right.
    var specificity: Int { (name == nil ? 0 : 100) + (first ? 10 : 0) + (blank ? 10 : 0) + (side != 0 ? 1 : 0) }

    /// Whether the rule applies to the page at `index` (0 is the first, a right page) named `pageName`.
    func matches(_ index: Int, _ pageName: String?) -> Bool {
        !blank && (name == nil || name == pageName) && (!first || index == 0) && (side == 0 || side == (index % 2 == 0 ? 2 : 1))
    }
}

/// The paper of a page and its margins in points, as .NET `CssPageBox`.
struct CssPageBox: Equatable {
    var width: Double
    var height: Double
    var top: Double
    var right: Double
    var bottom: Double
    var left: Double

    var areaWidth: Double { width - left - right }
    var areaHeight: Double { height - top - bottom }
}

/// The paper and margins of the options, and the `@page` rules in document order, as .NET `CssPageSetup`.
final class CssPageSetup {
    let rules: [CssPageRule]
    private let initial: CssPageBox
    private struct Key: Hashable { let first: Bool, right: Bool, name: String? }
    private var boxes: [Key: CssPageBox] = [:]

    init(_ initial: CssPageBox, _ rules: [CssPageRule]) {
        self.initial = initial
        self.rules = rules
    }

    /// The paper and margins of the page at `index` named `name`: `size` and `margin` of the rules that apply, by
    /// specificity and then in document order (§3.4); the page area keeps at least an inch in each direction.
    func box(_ index: Int, _ name: String?) -> CssPageBox {
        let key = Key(first: index == 0, right: index % 2 == 0, name: name)
        if let known = boxes[key] { return known }
        var (width, height) = (initial.width, initial.height)
        var sides = [initial.top, initial.right, initial.bottom, initial.left]
        // Margins are kept as written and resolved against the width the page ends with.
        var words: [String?] = [nil, nil, nil, nil]
        let applying = rules.enumerated().filter { !$0.element.pageBox.isEmpty && $0.element.matches(index, name) }
            .sorted { ($0.element.specificity, $0.offset) < ($1.element.specificity, $1.offset) }.map(\.element)
        for rule in applying {
            for (property, value) in rule.pageBox {
                let parts = CssValues.words(value.lowercased())
                switch property {
                case "size":
                    (width, height) = CssPage.size(parts, width, height)
                case "margin" where (1...4).contains(parts.count) && parts.allSatisfy({ CssPage.length($0, 0) != nil }):
                    switch parts.count {
                    case 1: words = [parts[0], parts[0], parts[0], parts[0]]
                    case 2: words = [parts[0], parts[1], parts[0], parts[1]]
                    case 3: words = [parts[0], parts[1], parts[2], parts[1]]
                    default: words = parts
                    }
                case "margin-top", "margin-right", "margin-bottom", "margin-left":
                    if parts.count == 1, CssPage.length(parts[0], 0) != nil {
                        words[["margin-top": 0, "margin-right": 1, "margin-bottom": 2][property] ?? 3] = parts[0]
                    }
                default:
                    break
                }
            }
        }

        width = min(max(width, 72), 14_400)
        height = min(max(height, 72), 14_400)
        for i in 0..<4 {
            if let word = words[i] { sides[i] = CssPage.length(word, width)! }
        }
        if sides[1] + sides[3] > width - 72 {
            sides[1] = (width - 72) / 2
            sides[3] = sides[1]
        }
        if sides[0] + sides[2] > height - 72 {
            sides[0] = (height - 72) / 2
            sides[2] = sides[0]
        }
        let box = CssPageBox(width: width, height: height, top: sides[0], right: sides[1], bottom: sides[2], left: sides[3])
        boxes[key] = box
        return box
    }
}

/// The page box (CSS Paged Media), as .NET `CssPage`: the `@page` rules of the document's style sheets for print with
/// their selectors, `size` and `margin` (steps 10a and 11c) and margin boxes (step 10e).
enum CssPage {

    /// The names of the sixteen margin boxes (§5.2).
    static let marginBoxes: [String] = [
        "top-left-corner", "top-left", "top-center", "top-right", "top-right-corner",
        "bottom-left-corner", "bottom-left", "bottom-center", "bottom-right", "bottom-right-corner",
        "left-top", "left-middle", "left-bottom", "right-top", "right-middle", "right-bottom",
    ]

    /// Whether a word is a CSS identifier that can name a page.
    static func isName(_ word: String) -> Bool {
        let units = Array(word.utf16)
        guard (1...256).contains(units.count), !["auto", "inherit", "initial", "unset"].contains(word) else { return false }
        func letter(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
        guard letter(units[0]) || units[0] == 95 || units[0] == 45 else { return false }
        return units.allSatisfy { letter($0) || ($0 >= 48 && $0 <= 57) || $0 == 95 || $0 == 45 }
    }

    /// The declarations in order, each property once with its last value (as .NET `HtmlStyles.Declarations`).
    static func declarations(_ body: String) -> [(String, String)] {
        var result: [(String, String)] = []
        var index: [String: Int] = [:]
        for (property, value) in HtmlStylesheet.orderedDeclarations(body) {
            if let at = index[property] {
                result[at].1 = value
            } else {
                index[property] = result.count
                result.append((property, value))
            }
        }
        return result
    }

    /// The `@page` rules, the paper and margins of the pages coming from them and from `size` and `margins`.
    static func read(_ root: HtmlNode, _ size: PageSize, _ margins: PageMargins, _ warn: (String) -> Void) -> CssPageSetup {
        var rules: [CssPageRule] = []
        for (selectors, body, boxes) in self.rules(root, warn) {
            let declarations = self.declarations(body)
            // Margin boxes inherit from the page context; its other properties (border, padding, width) belong to the page box.
            let context = body.split(separator: ";", omittingEmptySubsequences: false).filter { (part: Substring) -> Bool in
                guard let colon = part.firstIndex(of: ":"), colon > part.startIndex else { return false }
                return CssCascade.isInherited(CssValues.trim(String(part[..<colon])).lowercased())
            }.map(String.init).joined(separator: ";")
            if declarations.contains(where: { $0.0.hasPrefix("background") }) {
                warn("HTML to PDF: the background of @page is not drawn.")
            }
            let pageBox = declarations.filter { $0.0 == "size" || $0.0.hasPrefix("margin") }
            for selector in selectors {
                var rule = selector
                rule.context = context
                rule.boxes = boxes
                rule.pageBox = pageBox
                rules.append(rule)
            }
        }
        let initial = CssPageBox(width: size.width.points, height: size.height.points, top: margins.top.points,
                                 right: margins.right.points, bottom: margins.bottom.points, left: margins.left.points)
        return CssPageSetup(initial, rules)
    }

    static func length(_ word: String, _ reference: Double) -> Double? {
        guard let length = CssValues.length(word, 12, 12), !length.isAuto, !length.isNone, length.value >= 0 else { return nil }
        return length.resolve(reference)
    }

    static func size(_ words: [String], _ width: Double, _ height: Double) -> (Double, Double) {
        var words = words
        var (width, height) = (width, height)
        let landscape = remove(&words, "landscape")
        let portrait = remove(&words, "portrait")
        if words.count == 1 && words[0] != "auto" {
            let millimeters: (Double, Double)?
            switch words[0] {
            case "a3": millimeters = (297, 420)
            case "a4": millimeters = (210, 297)
            case "a5": millimeters = (148, 210)
            case "b4": millimeters = (250, 353)
            case "b5": millimeters = (176, 250)
            case "letter": millimeters = (8.5 * 25.4, 11 * 25.4)
            case "legal": millimeters = (8.5 * 25.4, 14 * 25.4)
            case "ledger": millimeters = (11 * 25.4, 17 * 25.4)
            default: millimeters = nil
            }
            if let (w, h) = millimeters {
                (width, height) = (w * 72 / 25.4, h * 72 / 25.4)
            } else if let side = length(words[0], 0), side > 0 {
                (width, height) = (side, side)
            }
        } else if words.count == 2, let first = length(words[0], 0), let second = length(words[1], 0), first > 0, second > 0 {
            (width, height) = (first, second)
        }
        if (landscape && width < height) || (portrait && width > height) { (width, height) = (height, width) }
        return (width, height)
    }

    /// Removes the first occurrence, as .NET `List.Remove`.
    private static func remove(_ words: inout [String], _ word: String) -> Bool {
        guard let index = words.firstIndex(of: word) else { return false }
        words.remove(at: index)
        return true
    }

    /// The `@page` rules in document order: their selectors, their declarations and the declarations of their margin boxes.
    private static func rules(_ root: HtmlNode, _ warn: (String) -> Void) -> [(selectors: [CssPageRule], body: String, boxes: [String: String])] {
        var css = ""
        var stack = [root]
        while let node = stack.popLast() {
            if node.name == "style" {
                let media = node.attribute("media")?.lowercased()
                if media == nil || media!.contains("print") || media!.contains("all") { css += node.textContent() + "\n" }
                continue
            }
            for child in node.children.reversed() where !child.isText { stack.append(child) }
        }

        let text = Array(screenOnlyRemoved(Array(HtmlStylesheet.stripComments(css).utf16)))
        var rules: [(selectors: [CssPageRule], body: String, boxes: [String: String])] = []
        var index = 0
        let page = Array("@page".utf16)
        while let at = find(text, page, from: index) {
            guard let open = text[at...].firstIndex(of: 123) else { break }
            let selectorText = CssValues.trim(string(text, at + 5, open)).lowercased()
            let close = Self.close(text, open)
            var selectors: [CssPageRule] = []
            for part in selectorText.isEmpty ? [""] : selectorText.split(separator: ",", omittingEmptySubsequences: false).map(String.init) {
                if let selector = selector(CssValues.trim(part)) {
                    selectors.append(selector)
                } else {
                    warn("HTML to PDF: @page \(CssValues.trim(part)) is not a page selector and is left out.")
                }
            }

            let body = Array(text[(open + 1)..<min(close, text.count)])
            var boxes: [String: String] = [:]
            var declarations: [UInt16] = []
            var i = 0
            while i < body.count {
                guard let at = body[i...].firstIndex(of: 64), let boxOpen = body[at...].firstIndex(of: 123) else {
                    declarations += body[i...]
                    break
                }
                declarations += body[i..<at]
                if let semicolon = body[at...].firstIndex(of: 59), semicolon < boxOpen {
                    // An at-rule without a block ends at its semicolon (CSS error recovery).
                    warn("HTML to PDF: \(CssValues.trim(string(body, at, semicolon))) inside @page is not a margin box and is left out.")
                    i = semicolon + 1
                    continue
                }
                let name = CssValues.trim(string(body, at + 1, boxOpen)).lowercased()
                let boxClose = Self.close(body, boxOpen)
                if marginBoxes.contains(name) {
                    boxes[name, default: ""] += string(body, boxOpen + 1, min(boxClose, body.count)) + ";"
                } else {
                    warn("HTML to PDF: @\(name) inside @page is not a margin box and is left out.")
                }
                i = boxClose + 1
            }
            if !selectors.isEmpty { rules.append((selectors, String(decoding: declarations, as: UTF16.self), boxes)) }
            index = close
        }
        return rules
    }

    /// A page selector (§3.2): an optional name, then `:first`, `:left`, `:right` or `:blank`; nil if it is none.
    private static func selector(_ text: String) -> CssPageRule? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { CssValues.trim(String($0)) }
        let name = parts[0]
        if !name.isEmpty && !isName(name) { return nil }
        var (first, side, blank) = (false, 0, false)
        for pseudo in parts.dropFirst() {
            switch pseudo {
            case "first": first = true
            case "left": side = side == 2 ? -1 : 1
            case "right": side = side == 1 ? -1 : 2
            case "blank": blank = true
            default: return nil
            }
        }
        // :left:right selects no page.
        return CssPageRule(name: name.isEmpty ? nil : name, first: first, side: side, blank: blank || side < 0)
    }

    private static func string(_ text: [UInt16], _ from: Int, _ to: Int) -> String { String(decoding: text[from..<to], as: UTF16.self) }

    /// The index of `word` (ASCII, case ignored) in `text` from `start`.
    private static func find(_ text: [UInt16], _ word: [UInt16], from start: Int) -> Int? {
        guard word.count <= text.count, start <= text.count - word.count else { return nil }
        for i in start...(text.count - word.count) {
            var match = true
            for (k, unit) in word.enumerated() {
                let c = text[i + k]
                if (c >= 65 && c <= 90 ? c + 32 : c) != unit {
                    match = false
                    break
                }
            }
            if match { return i }
        }
        return nil
    }

    /// The style sheet without its `@media` blocks for other media than print and all.
    private static func screenOnlyRemoved(_ css: [UInt16]) -> [UInt16] {
        var result: [UInt16] = []
        var i = 0
        let media = Array("@media".utf16)
        while i < css.count {
            guard let at = find(css, media, from: i), let open = css[at...].firstIndex(of: 123) else {
                result += css[i...]
                break
            }
            let query = string(css, at + 6, open).lowercased()
            let keep = query.contains("print") || query.contains("all")
            result += css[i..<(keep ? open + 1 : at)]
            i = keep ? open + 1 : close(css, open) + 1
        }
        return result
    }

    private static func close(_ text: [UInt16], _ open: Int) -> Int {
        var depth = 0
        for i in open..<text.count {
            depth += text[i] == 123 ? 1 : text[i] == 125 ? -1 : 0
            if depth == 0 { return i }
        }
        return text.count
    }
}
