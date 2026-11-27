import Foundation
import RegletXml

/// Values bound into a template are replaced by opaque tokens while the template is processed, so a
/// value that itself contains `{{...}}` is never bound again; the tokens are restored at the end.
package final class TemplateLiteralValues {
    private let prefix = "\u{E000}" + UUID().uuidString.replacingOccurrences(of: "-", with: "") + ":"
    private var values: [String] = []

    package init() {}

    package func protect(_ value: String) -> String {
        let token = prefix + String(values.count) + "\u{E001}"
        values.append(value)
        return token
    }

    /// The length `text` has after `restore`.
    package func restoredLength(_ text: String) -> Int {
        var length = text.count
        var position = text.startIndex
        while let start = text.range(of: prefix, range: position..<text.endIndex) {
            guard let end = text.range(of: "\u{E001}", range: start.upperBound..<text.endIndex),
                  let index = Int(text[start.upperBound..<end.lowerBound]), index < values.count else { break }
            length += values[index].count - text.distance(from: start.lowerBound, to: end.upperBound)
            position = end.upperBound
        }
        return length
    }

    package func restore(_ text: String) -> String {
        guard text.range(of: prefix) != nil else { return text }
        var result = ""
        var position = text.startIndex
        while let start = text.range(of: prefix, range: position..<text.endIndex) {
            guard let end = text.range(of: "\u{E001}", range: start.upperBound..<text.endIndex),
                  let index = Int(text[start.upperBound..<end.lowerBound]), index < values.count else { break }
            result += text[position..<start.lowerBound] + values[index]
            position = end.upperBound
        }
        return result + text[position...]
    }
}

/// Counts the characters binding adds, so a template cannot grow beyond a limit.
package final class TemplateTextBudget {
    private let limit: Int
    private var used = 0

    package init(limit: Int) { self.limit = limit }

    package func charge(_ characters: Int) throws {
        used += characters
        if used > limit {
            throw RegletError.validation("The bound template exceeds the limit of \(limit) characters.")
        }
    }

    package static func sizeOf(_ element: TemplateXmlElement) -> Int {
        element.descendantsAndSelf().reduce(0) { total, item in
            total + item.name.localName.count + item.attributes.reduce(0) { $0 + $1.value.count }
                + item.children.reduce(0) { $0 + (($1 as? TemplateXmlText)?.value.count ?? 0) }
        }
    }
}

/// Cuts ranges out of a sequence of text nodes that together form one text; the texts are changed
/// only when `apply` is called.
package final class TemplateTextCuts {
    private let texts: [[Character]]
    private var offsets: [Int]
    private var kept: [Int]

    package init(_ texts: [String]) {
        self.texts = texts.map(Array.init)
        offsets = [0]
        for text in self.texts { offsets.append(offsets.last! + text.count) }
        kept = self.texts.map(\.count)
    }

    /// Cuts `start..<end`; returns the first and last node touched and the text that follows the cut
    /// in the last node.
    package func cut(_ start: Int, _ end: Int) -> (first: Int, last: Int, suffix: String) {
        let first = nodeEnding(at: start + 1)
        let last = nodeEnding(at: end)
        let skip = end - offsets[last]
        let suffix = String(texts[last][min(skip, texts[last].count)..<max(min(skip, texts[last].count), kept[last])])
        kept[first] = start - offsets[first]
        if first < last { for index in (first + 1)...last { kept[index] = 0 } }
        return (first, last, suffix)
    }

    package func apply(_ write: (Int, String) -> Void) {
        for index in kept.indices where kept[index] != texts[index].count {
            write(index, String(texts[index][..<kept[index]]))
        }
    }

    private func nodeEnding(at position: Int) -> Int {
        // The first node whose end offset reaches the position (empty texts share an offset).
        var index = 1
        while index < offsets.count - 1 && offsets[index] < position { index += 1 }
        return min(index - 1, kept.count - 1)
    }
}

/// Removes `{{If:Name}}` … `{{EndIf}}` regions that stand in blocks of their own.
package enum TemplateBlockConditions {
    /// Handles the marker blocks among `elements`; returns whether a matching pair was found.
    package static func apply(
        _ elements: [TemplateXmlElement],
        textOf: (TemplateXmlElement) -> String,
        isMarker: (TemplateXmlElement) -> Bool,
        visit: (TemplateXmlElement, String) -> Bool,
        unclosed: (String) -> Void,
        keep: (String) -> Bool,
        consumeMarker: ((TemplateXmlElement) -> Bool)? = nil,
        mustStay: ((TemplateXmlElement) -> Bool)? = nil
    ) -> Bool {
        let texts = elements.map { textOf($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        let ends = matchEnds(texts)
        var removed = Set<ObjectIdentifier>()
        var removedElements: [TemplateXmlElement] = []
        func remove(_ element: TemplateXmlElement) {
            if removed.insert(ObjectIdentifier(element)).inserted { removedElements.append(element) }
        }
        var matched = false
        var index = 0
        while index < elements.count {
            defer { index += 1 }
            let element = elements[index]
            if removed.contains(ObjectIdentifier(element)) || TemplateRegionExpander.isProtected(element) { continue }

            // A stray {{EndIf}} goes away like a paired one instead of leaving an empty paragraph.
            if isMarker(element), texts[index] == "{{EndIf}}" {
                if consumeMarker?(element) != false { remove(element) }
                continue
            }

            guard isMarker(element), let condition = TemplatePlaceholders.tryIfMarker(texts[index]) else {
                if visit(element, texts[index]) { remove(element) }
                continue
            }

            let end = ends[index]
            if end < 0 {
                // Reported, and the marker goes away like a closed one; the elements after it stay.
                unclosed(condition)
                if consumeMarker?(element) != false { remove(element) }
                continue
            }

            matched = true
            if !keep(condition) {
                for item in index...end where mustStay?(elements[item]) != true { remove(elements[item]) }
                index = end
                continue
            }

            for marker in [elements[index], elements[end]] where consumeMarker?(marker) != false {
                remove(marker)
            }
            if !removed.contains(ObjectIdentifier(element)), visit(element, "") { remove(element) }
        }

        Self.remove(removedElements)
        return matched
    }

    /// Detaches the elements from their parents.
    package static func remove(_ removed: [TemplateXmlElement]) {
        for element in removed { element.removeFromParent() }
    }

    private static func matchEnds(_ texts: [String]) -> [Int] {
        var ends = [Int](repeating: -1, count: texts.count)
        var open: [Int] = []
        for index in texts.indices {
            if TemplatePlaceholders.tryIfMarker(texts[index]) != nil {
                open.append(index)
            } else if texts[index] == "{{EndIf}}", let start = open.popLast() {
                ends[start] = index
            }
        }
        return ends
    }
}
