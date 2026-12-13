import Foundation
import RegletCore

/// The rules of the document's `<style>` elements (ADR-0049): each element gets the declarations of the rules that
/// match it, in the order of the cascade, ahead of its own `style` attribute, so the rest of the reader sees one `style`
/// as before. Selectors: type, `*`, `.class`, `#id`, compounds of them and the descendant and child combinators; rules
/// for print and all media, not screen-only ones.
package enum HtmlStylesheet {
    private struct Compound {
        let tag: String?
        let classes: [String]
        let id: String?
    }

    /// A selector from right to left: the element's compound first; `child` tells how it joins the next one.
    private struct Selector {
        let parts: [Compound]
        let child: [Bool]
        let specificity: Int
    }

    private struct Rule {
        let selector: Selector
        let order: Int
        let declarations: [(String, String)]
    }

    /// The most rule parts times elements the reader matches; a larger stylesheet on a larger document is left out.
    private static let maxWork = 20_000_000
    /// The most declarations copied into the elements' styles (each match counts at least one); a rule with many
    /// declarations matching many elements would otherwise fill the memory.
    private static let maxCopies = 2_000_000
    /// The most compounds in one selector; @media blocks nested deeper than `maxNesting` are left out.
    private static let maxParts = 32
    private static let maxNesting = 8

    package static func apply(_ root: HtmlNode, warn: (String) -> Void, isCancelled: () -> Bool = { false }) throws {
        var css = ""
        collect(root, &css)
        if css.isEmpty { return }

        var rules: [Rule] = []
        parse(Array(stripComments(css).utf16), &rules, warn, 0)
        if rules.isEmpty { return }

        var elements: [HtmlNode] = []
        var stack: [HtmlNode] = [root]
        while let node = stack.popLast() {
            stack.append(contentsOf: node.children)
            if !node.isText && node.parent != nil {
                node.index = elements.count
                elements.append(node)
            }
        }

        // A compound costs one test and one more for each of its classes.
        if rules.reduce(0, { $0 + $1.selector.parts.reduce(0) { $0 + 1 + $1.classes.count } }) * elements.count > maxWork {
            warn("HTML: the stylesheet is too large for a document of this size; it is left out.")
            return
        }

        // The class words of each element once: split per rule, a long class attribute cost rules × its length.
        let classes = elements.map { element -> Set<String> in
            guard let value = element.attribute("class") else { return [] }
            return Set(value.split(whereSeparator: { $0.isWhitespace }).map(String.init))
        }

        // Rule by rule (so in their order), each with its own memo of the ancestor searches.
        var matched = [[Rule]?](repeating: nil, count: elements.count)
        var copies = 0
        for rule in rules {
            if isCancelled() { throw RegletError.write("The read operation was cancelled.") }
            let matcher = Matcher(rule.selector, elements.count, classes)
            for element in elements where matcher.matches(0, element) {
                // Stop as soon as the copies pass the limit, before the lists of matches grow any further.
                copies += max(1, rule.declarations.count)
                if copies > maxCopies {
                    warn("HTML: the stylesheet is too large for a document of this size; it is left out.")
                    return
                }
                if matched[element.index] == nil { matched[element.index] = [] }
                matched[element.index]!.append(rule)
            }
        }

        for element in elements {
            guard let list = matched[element.index] else { continue }
            // As .NET: a repeated name moves to the end, so the later of a shorthand and its part wins in the CSS layout.
            var merged = OrderedDeclarations()
            func put(_ name: String, _ value: String) { merged.move(name, value) }
            // A stable sort by specificity keeps the order of rules of equal specificity.
            let sorted = list.enumerated().sorted { ($0.element.selector.specificity, $0.offset) < ($1.element.selector.specificity, $1.offset) }
            for (_, rule) in sorted { for (name, value) in rule.declarations { put(name, value) } }
            for (name, value) in orderedDeclarations(element.attribute("style")) { put(name, value) }
            element.attributes["style"] = merged.ordered.map { $0.0 + ":" + $0.1 }.joined(separator: ";")
        }
    }

    private static func collect(_ node: HtmlNode, _ css: inout String) {
        for child in node.children {
            if child.name == "style" {
                if forPrint(child.attribute("media")) { css += child.textContent() + "\n" }
            } else if !child.isText {
                collect(child, &css)
            }
        }
    }

    /// A media list that applies to print: none, or one naming print or all (a bare feature query counts as all).
    private static func forPrint(_ media: String?) -> Bool {
        guard let media, !HtmlStyles.trim(media).isEmpty else { return true }
        return media.split(separator: ",", omittingEmptySubsequences: false).contains { query in
            let words = HtmlStyles.trim(String(query)).lowercased().split(separator: " ").map(String.init)
            if words.isEmpty { return true }
            if words[0] == "print" || words[0] == "all" || words[0].hasPrefix("(") { return true }
            return words.count >= 2 && words[0] == "only" && (words[1] == "print" || words[1] == "all")
        }
    }

    package static func stripComments(_ css: String) -> String {
        let units = Array(css.utf16)
        var out: [UInt16] = []
        out.reserveCapacity(units.count)
        var i = 0
        while i < units.count {
            if units[i] == 47 && i + 1 < units.count && units[i + 1] == 42 { // /*
                var end = i + 2
                while end + 1 < units.count && !(units[end] == 42 && units[end + 1] == 47) { end += 1 }
                i = end + 1 < units.count ? end + 2 : units.count
                out.append(32)
                continue
            }
            out.append(units[i])
            i += 1
        }
        return String(decoding: out, as: UTF16.self)
    }

    private static func string(_ u: [UInt16], _ from: Int, _ to: Int) -> String {
        String(decoding: u[from..<to], as: UTF16.self)
    }

    private static func parse(_ css: [UInt16], _ rules: inout [Rule], _ warn: (String) -> Void, _ nesting: Int) {
        var i = 0
        var open = -1
        while i < css.count {
            // The brace found for an at-rule without a block is kept: searched again for each of them, a long run of
            // "@a;" was quadratic.
            if open < i {
                guard let next = css[i...].firstIndex(of: 123) else { return } // {
                open = next
            }
            // A stray ";" between rules is skipped, as browsers do. Trimmed on the units: a string per step cost much per rule.
            var from = i
            while from < open && (HtmlChars.isWhiteSpace(css[from]) || css[from] == 59) { from += 1 }
            // Only up to the brace: searching to the end for every rule made a long sheet without ";" quadratic.
            if from < open && css[from] == 64, let semicolon = css[from..<open].firstIndex(of: 59) { // @ … ;
                i = semicolon + 1 // @import, @charset: nothing to read
                continue
            }
            var to = open
            while to > from && HtmlChars.isWhiteSpace(css[to - 1]) { to -= 1 }
            let prelude = string(css, from, to)

            let close = blockEnd(css, open)
            let body = css[(open + 1)..<close]
            i = close + 1
            if prelude.lowercased().hasPrefix("@media") {
                if forPrint(String(prelude.dropFirst(6))) && nesting < maxNesting { parse(Array(body), &rules, warn, nesting + 1) }
            } else if prelude.hasPrefix("@") {
                // @page, @font-face, @keyframes: not rules for elements.
            } else {
                let declarations = body.isEmpty ? [] : orderedDeclarations(String(decoding: body, as: UTF16.self))
                    .map { ($0.0, importantLess($0.1)) }
                    .filter { !$0.1.isEmpty }
                // A rule that declares nothing changes nothing; its selectors are not even parsed.
                if declarations.isEmpty { continue }
                for text in prelude.split(separator: ",", omittingEmptySubsequences: false).map(String.init) {
                    if let selector = parseSelector(text) {
                        rules.append(Rule(selector: selector, order: rules.count, declarations: declarations))
                    } else if !HtmlStyles.trim(text).isEmpty {
                        warn("HTML: CSS selectors with attributes, pseudo-classes, sibling combinators or more than 32 parts are not supported; their rules are left out.")
                    }
                }
            }
        }
    }

    /// Declarations by name in the order of their first appearance; a repeated name takes the later value in place (only
    /// which value wins matters to the reader). The index keeps this linear: removing the earlier entry was quadratic for
    /// a rule with many declarations.
    private struct OrderedDeclarations {
        private(set) var items: [(String, String)] = []
        private var positions: [String: Int] = [:]

        // Entries moved to the end leave a gap here, so moving stays linear.
        private var removed = Set<Int>()

        mutating func set(_ name: String, _ value: String) {
            if let position = positions[name] {
                items[position].1 = value
            } else {
                positions[name] = items.count
                items.append((name, value))
            }
        }

        /// The value under its name at the end, the earlier entry dropped.
        mutating func move(_ name: String, _ value: String) {
            if let position = positions[name] { removed.insert(position) }
            positions[name] = items.count
            items.append((name, value))
        }

        var ordered: [(String, String)] {
            removed.isEmpty ? items : items.enumerated().filter { !removed.contains($0.offset) }.map(\.element)
        }
    }

    /// The declarations of a style, the later of a repeated name winning (as `HtmlStyles.declarations`).
    package static func orderedDeclarations(_ style: String?) -> [(String, String)] {
        var result = OrderedDeclarations()
        guard let style else { return [] }
        for part in style.split(separator: ";", omittingEmptySubsequences: false) {
            let p = String(part)
            if let colon = p.firstIndex(of: ":"), colon != p.startIndex {
                result.set(HtmlStyles.trim(String(p[..<colon])).lowercased(), HtmlStyles.trim(String(p[p.index(after: colon)...])))
            }
        }
        return result.ordered
    }

    /// The index of the brace that closes the block opened at `open`, or the end of the text.
    private static func blockEnd(_ css: [UInt16], _ open: Int) -> Int {
        var depth = 0
        var i = open
        while i < css.count {
            if css[i] == 123 { depth += 1 } else if css[i] == 125 { depth -= 1; if depth == 0 { return i } }
            i += 1
        }
        return css.count
    }

    // shortcut: !important is read as a normal declaration, so an inline style still wins; real !important ordering when a
    // document relies on it.
    private static func importantLess(_ value: String) -> String {
        if let bang = value.firstIndex(of: "!"), HtmlStyles.trim(String(value[value.index(after: bang)...])).lowercased() == "important" {
            return HtmlStyles.trim(String(value[..<bang]))
        }
        return HtmlStyles.trim(value)
    }

    private static func parseSelector(_ text: String) -> Selector? {
        var tokens: [String] = []
        var token = ""
        for character in text {
            if character.isWhitespace || character == ">" {
                if !token.isEmpty { tokens.append(token); token = "" }
                if character == ">" { tokens.append(">") }
            } else {
                token.append(character)
            }
        }
        if !token.isEmpty { tokens.append(token) }
        if tokens.isEmpty { return nil }
        var parts: [Compound] = []
        var child: [Bool] = []
        var specificity = 0
        var nextIsChild = false
        for token in tokens {
            if token == ">" {
                if parts.isEmpty || nextIsChild { return nil }
                nextIsChild = true
                continue
            }
            guard let compound = parseCompound(token) else { return nil }
            if !parts.isEmpty { child.append(nextIsChild) }
            nextIsChild = false
            parts.append(compound)
            specificity += (compound.id == nil ? 0 : 100) + compound.classes.count * 10 + (compound.tag == nil ? 0 : 1)
        }
        if nextIsChild || parts.count > maxParts { return nil }
        return Selector(parts: parts.reversed(), child: child.reversed(), specificity: specificity)
    }

    private static func parseCompound(_ token: String) -> Compound? {
        let u = Array(token.utf16)
        func nameEnd(_ from: Int) -> Int {
            var i = from
            while i < u.count && (HtmlChars.isLetterOrDigit(u[i]) || u[i] == 45 || u[i] == 95) { i += 1 }
            return i
        }
        var tag: String?
        var id: String?
        var classes: [String] = []
        var i = 0
        if u[0] == 42 { // *
            i = 1
        } else if HtmlChars.isLetter(u[0]) {
            i = nameEnd(0)
            tag = string(u, 0, i).lowercased()
        }
        while i < u.count {
            let kind = u[i]
            let end = nameEnd(i + 1)
            if !(kind == 46 || kind == 35) || end == i + 1 { return nil } // . or #
            if kind == 46 { classes.append(string(u, i + 1, end)) } else { id = string(u, i + 1, end) }
            i = end
        }
        return Compound(tag: tag, classes: classes, id: id)
    }

    private static func matches(_ compound: Compound, _ element: HtmlNode, _ classes: Set<String>) -> Bool {
        if let tag = compound.tag, tag != element.name { return false }
        if let id = compound.id, id != element.attribute("id") { return false }
        return compound.classes.allSatisfy(classes.contains)
    }

    /// Matches one selector against elements. Whether some ancestor of an element matches the selector from a part on is
    /// remembered per part and element, so a selector such as `z * * * *` on a deep tree costs parts × elements, not
    /// every combination of ancestors.
    private final class Matcher {
        private let selector: Selector
        private let count: Int
        private var known: [Bool]
        private var found: [Bool]
        private let classes: [Set<String>]

        init(_ selector: Selector, _ count: Int, _ classes: [Set<String>]) {
            self.selector = selector
            self.count = count
            self.classes = classes
            known = [Bool](repeating: false, count: selector.parts.count * count)
            found = known
        }

        func matches(_ index: Int, _ element: HtmlNode) -> Bool {
            if !HtmlStylesheet.matches(selector.parts[index], element, classes[element.index]) { return false }
            if index == selector.parts.count - 1 { return true }
            guard let parent = element.parent, parent.parent != nil else { return false }
            return selector.child[index] ? matches(index + 1, parent) : inAncestors(index + 1, parent)
        }

        /// Whether `element` or one of its ancestors matches the selector from `index` on.
        private func inAncestors(_ index: Int, _ element: HtmlNode) -> Bool {
            var path: [HtmlNode] = []
            var result = false
            var node: HtmlNode? = element
            while let current = node, current.parent != nil {
                let slot = index * count + current.index
                if known[slot] {
                    result = found[slot]
                    break
                }
                path.append(current)
                if matches(index, current) {
                    result = true
                    break
                }
                node = current.parent
            }
            for visited in path {
                known[index * count + visited.index] = true
                found[index * count + visited.index] = result
            }
            return result
        }
    }
}
