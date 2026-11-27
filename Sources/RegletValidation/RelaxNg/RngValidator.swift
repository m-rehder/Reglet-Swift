import RegletXml

/// A schema in derivative patterns: a RELAX NG schema, or XML Schemas translated into patterns.
protocol RngGrammar: AnyObject {
    var patterns: RngPatterns { get }
    var start: RngPattern! { get }
    func describe(_ name: QualifiedName) -> String
}

extension RngSchema: RngGrammar {}

/// Validates an element tree against an `RngGrammar` with James Clark's derivative algorithm. Each element
/// that does not fit gets one finding; validation then goes on with its parent as if the element had fitted,
/// so one fault does not cascade. Not thread-safe: the schema's pattern factory grows while validating
/// (callers lock).
final class RngValidator {
    private let schema: RngGrammar
    private let p: RngPatterns
    private let report: (XmlElement, String) throws -> Void
    private struct OpenKey: Hashable {
        let id: Int
        let name: QualifiedName
    }
    private var open: [OpenKey: RngPattern] = [:]
    private var close: [Int: RngPattern] = [:]
    private var end: [Int: RngPattern] = [:]

    init(_ schema: RngGrammar, report: @escaping (XmlElement, String) throws -> Void) {
        self.schema = schema
        p = RngPatterns(parent: schema.patterns)
        self.report = report
    }

    /// - Throws: `RngPatterns.BudgetExceeded` when the part needs more derived patterns than one check may make.
    func validate(_ root: XmlElement) throws {
        _ = try element(schema.start, root)
        if p.exceeded { throw RngPatterns.BudgetExceeded() }
    }

    private func element(_ state: RngPattern, _ element: XmlElement) throws -> RngPattern {
        if p.exceeded { throw RngPatterns.BudgetExceeded() }
        let name = QualifiedName(namespace: element.name.namespace, local: element.name.localName)
        let opened = startTagOpen(state, name)
        if opened.isNotAllowed {
            try fault(element, "The element \(schema.describe(name)) is not allowed here\(expected(state)).")
            return state
        }
        var current = opened
        var attributeFault = false
        for attribute in element.attributes {
            let attributeName = QualifiedName(namespace: attribute.name.namespace, local: attribute.name.localName)
            let next = attributeDeriv(current, attributeName, attribute.value)
            if next.isNotAllowed {
                try fault(element, allowsName(current, attributeName)
                    ? "The value '\(shorten(attribute.value))' of \(schema.describe(attributeName)) on \(schema.describe(name)) is not valid."
                    : "The attribute \(schema.describe(attributeName)) is not allowed on \(schema.describe(name)).")
                attributeFault = true
                continue
            }
            current = next
        }
        let closed = startTagClose(current)
        if closed.isNotAllowed {
            // A required attribute whose value was just reported is not reported again as missing.
            if !attributeFault {
                try fault(element, "\(schema.describe(name)) lacks a required attribute\(list(requiredAttributes(current))).")
            }
            return continuation(opened)
        }
        current = closed
        let children = element.children
        if children.allSatisfy({ $0.element == nil }) {
            // Only text (or nothing): whitespace may also stand for no content.
            let text = children.compactMap { node -> String? in if case let .text(value) = node { return value }; return nil }.joined()
            let derived = textDeriv(current, text)
            current = isWhitespace(text) ? p.choice(current, derived) : derived
            if current.isNotAllowed {
                try fault(element, "The text '\(shorten(text))' is not valid in \(schema.describe(name)).")
                return continuation(closed)
            }
        } else {
            for child in children {
                switch child {
                case .element(let childElement):
                    current = try self.element(current, childElement)
                case .text(let text) where !isWhitespace(text):
                    let derived = textDeriv(current, text)
                    if derived.isNotAllowed {
                        try fault(element, "Text is not allowed in \(schema.describe(name)): '\(shorten(text))'.")
                        continue
                    }
                    current = derived
                default:
                    break
                }
            }
        }
        let ended = endTag(current)
        if ended.isNotAllowed {
            try fault(element, "\(schema.describe(name)) is incomplete\(expected(current)).")
            return continuation(current)
        }
        return ended
    }

    /// Reports a finding, unless the budget ran out: then the NotAllowed behind it is no fault of the part.
    private func fault(_ element: XmlElement, _ message: String) throws {
        if p.exceeded { throw RngPatterns.BudgetExceeded() }
        try report(element, message)
    }

    private func startTagOpen(_ pattern: RngPattern, _ name: QualifiedName) -> RngPattern {
        let key = OpenKey(id: pattern.id, name: name)
        if let cached = open[key] { return cached }
        let result: RngPattern
        switch pattern.kind {
        case .choice: result = p.choice(startTagOpen(pattern.first, name), startTagOpen(pattern.second, name))
        case .element: result = pattern.name.contains(name) ? p.after(pattern.content, p.empty) : p.notAllowed
        case .interleave:
            result = p.choice(
                applyAfter({ self.p.interleave($0, pattern.second) }, startTagOpen(pattern.first, name)),
                applyAfter({ self.p.interleave(pattern.first, $0) }, startTagOpen(pattern.second, name)))
        case .oneOrMore:
            result = applyAfter({ self.p.group($0, self.p.choice(pattern, self.p.empty)) }, startTagOpen(pattern.content, name))
        case .group:
            let first = applyAfter({ self.p.group($0, pattern.second) }, startTagOpen(pattern.first, name))
            result = pattern.first.nullable ? p.choice(first, startTagOpen(pattern.second, name)) : first
        case .after: result = applyAfter({ self.p.after($0, pattern.second) }, startTagOpen(pattern.first, name))
        default: result = p.notAllowed
        }
        open[key] = result
        return result
    }

    private func applyAfter(_ f: (RngPattern) -> RngPattern, _ pattern: RngPattern) -> RngPattern {
        switch pattern.kind {
        case .after: return p.after(pattern.first, f(pattern.second))
        case .choice: return p.choice(applyAfter(f, pattern.first), applyAfter(f, pattern.second))
        default: return p.notAllowed
        }
    }

    private func attributeDeriv(_ pattern: RngPattern, _ name: QualifiedName, _ value: String) -> RngPattern {
        switch pattern.kind {
        case .after: return p.after(attributeDeriv(pattern.first, name, value), pattern.second)
        case .choice: return p.choice(attributeDeriv(pattern.first, name, value), attributeDeriv(pattern.second, name, value))
        case .group:
            return p.choice(
                p.group(attributeDeriv(pattern.first, name, value), pattern.second),
                p.group(pattern.first, attributeDeriv(pattern.second, name, value)))
        case .interleave:
            return p.choice(
                p.interleave(attributeDeriv(pattern.first, name, value), pattern.second),
                p.interleave(pattern.first, attributeDeriv(pattern.second, name, value)))
        case .oneOrMore: return p.group(attributeDeriv(pattern.content, name, value), p.choice(pattern, p.empty))
        case .attribute: return pattern.name.contains(name) && valueMatch(pattern.content, value) ? p.empty : p.notAllowed
        default: return p.notAllowed
        }
    }

    private func valueMatch(_ pattern: RngPattern, _ value: String) -> Bool {
        (pattern.nullable && isWhitespace(value)) || textDeriv(pattern, value).nullable
    }

    private func startTagClose(_ pattern: RngPattern) -> RngPattern {
        if let cached = close[pattern.id] { return cached }
        let result: RngPattern
        switch pattern.kind {
        case .after: result = p.after(startTagClose(pattern.first), pattern.second)
        case .choice: result = p.choice(startTagClose(pattern.first), startTagClose(pattern.second))
        case .group: result = p.group(startTagClose(pattern.first), startTagClose(pattern.second))
        case .interleave: result = p.interleave(startTagClose(pattern.first), startTagClose(pattern.second))
        case .oneOrMore: result = p.oneOrMore(startTagClose(pattern.content))
        case .attribute: result = p.notAllowed
        default: result = pattern
        }
        close[pattern.id] = result
        return result
    }

    private func textDeriv(_ pattern: RngPattern, _ text: String) -> RngPattern {
        switch pattern.kind {
        case .choice: return p.choice(textDeriv(pattern.first, text), textDeriv(pattern.second, text))
        case .interleave:
            return p.choice(
                p.interleave(textDeriv(pattern.first, text), pattern.second),
                p.interleave(pattern.first, textDeriv(pattern.second, text)))
        case .group:
            let first = p.group(textDeriv(pattern.first, text), pattern.second)
            return pattern.first.nullable ? p.choice(first, textDeriv(pattern.second, text)) : first
        case .after: return p.after(textDeriv(pattern.first, text), pattern.second)
        case .oneOrMore: return p.group(textDeriv(pattern.content, text), p.choice(pattern, p.empty))
        case .text: return pattern
        case .value: return pattern.datatype.equal(pattern.literal, text) ? p.empty : p.notAllowed
        case .data:
            let excluded = pattern.except.map { textDeriv($0, text).nullable } ?? false
            return pattern.datatype.allows(text) && !excluded ? p.empty : p.notAllowed
        case .list: return listDeriv(pattern.content, text).nullable ? p.empty : p.notAllowed
        default: return p.notAllowed
        }
    }

    private func listDeriv(_ pattern: RngPattern, _ text: String) -> RngPattern {
        var current = pattern
        for token in text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) {
            current = textDeriv(current, String(token))
            if current.isNotAllowed { break }
        }
        return current
    }

    private func endTag(_ pattern: RngPattern) -> RngPattern {
        if let cached = end[pattern.id] { return cached }
        let result: RngPattern
        switch pattern.kind {
        case .choice: result = p.choice(endTag(pattern.first), endTag(pattern.second))
        case .after: result = pattern.first.nullable ? pattern.second : p.notAllowed
        default: result = p.notAllowed
        }
        end[pattern.id] = result
        return result
    }

    /// Where the parent goes on after an element that failed: the second parts of the open element's states.
    private func continuation(_ pattern: RngPattern) -> RngPattern {
        switch pattern.kind {
        case .after: return pattern.second
        case .choice: return p.choice(continuation(pattern.first), continuation(pattern.second))
        default: return p.notAllowed
        }
    }

    private func expected(_ state: RngPattern) -> String {
        var names: Set<String> = []
        var seen: Set<Int> = []
        firsts(state, &names, &seen)
        guard !names.isEmpty else { return "" }
        let sorted = names.sorted()
        return "; expected " + sorted.prefix(12).joined(separator: ", ") + (sorted.count > 12 ? ", …" : "")
    }

    private func firsts(_ pattern: RngPattern, _ names: inout Set<String>, _ seen: inout Set<Int>) {
        guard seen.insert(pattern.id).inserted, names.count <= 12 else { return }
        switch pattern.kind {
        case .after: firsts(pattern.first, &names, &seen)
        case .choice, .interleave:
            firsts(pattern.first, &names, &seen)
            firsts(pattern.second, &names, &seen)
        case .group:
            firsts(pattern.first, &names, &seen)
            if pattern.first.nullable { firsts(pattern.second, &names, &seen) }
        case .oneOrMore: firsts(pattern.content, &names, &seen)
        case .element: pattern.name.names.forEach { names.insert(schema.describe($0)) }
        case .text, .data, .value, .list: names.insert("text")
        default: break
        }
    }

    private func requiredAttributes(_ pattern: RngPattern) -> [String] {
        var found: Set<String> = []
        var seen: Set<Int> = []
        func collect(_ pattern: RngPattern) {
            guard seen.insert(pattern.id).inserted, !pattern.nullable else { return }
            switch pattern.kind {
            case .after: collect(pattern.first)
            case .choice, .group, .interleave:
                collect(pattern.first)
                collect(pattern.second)
            case .oneOrMore: collect(pattern.content)
            case .attribute: pattern.name.names.forEach { found.insert(schema.describe($0)) }
            default: break
            }
        }
        collect(pattern)
        return found.sorted()
    }

    private func allowsName(_ pattern: RngPattern, _ name: QualifiedName) -> Bool {
        switch pattern.kind {
        case .after: return allowsName(pattern.first, name)
        case .choice, .group, .interleave: return allowsName(pattern.first, name) || allowsName(pattern.second, name)
        case .oneOrMore: return allowsName(pattern.content, name)
        case .attribute: return pattern.name.contains(name)
        default: return false
        }
    }

    private func list(_ names: [String]) -> String { names.isEmpty ? "" : " (" + names.prefix(8).joined(separator: ", ") + ")" }
    private func isWhitespace(_ text: String) -> Bool { text.unicodeScalars.allSatisfy { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" } }
    private func shorten(_ text: String) -> String { text.count > 60 ? String(text.prefix(60)) + "…" : text }
}
