import Foundation
/// Detects `{{Name}}` placeholders in contiguous text. The DOCX and ODT
/// binders use the same detection so that the syntax does not diverge.
package enum TemplatePlaceholders {
    /// Returns all placeholders in `text` as (start, end, name) in document
    /// order. Unclosed or empty markers are skipped.
    package static func find(_ text: String) -> [(start: Int, end: Int, name: String)] {
        var matches: [(start: Int, end: Int, name: String)] = []
        let opening = DocumentTemplate.openingDelimiter
        let closing = DocumentTemplate.closingDelimiter
        var index = text.startIndex

        while index < text.endIndex {
            guard let open = text.range(of: opening, range: index..<text.endIndex) else {
                break
            }
            let nameStart = open.upperBound
            guard let close = text.range(of: closing, range: nameStart..<text.endIndex) else {
                break
            }
            let name = String(text[nameStart..<close.lowerBound])
            if !name.isEmpty && !name.contains("{") && !name.contains("}") {
                matches.append((
                    text.distance(from: text.startIndex, to: open.lowerBound),
                    text.distance(from: text.startIndex, to: close.upperBound),
                    name))
            }
            index = close.upperBound
        }
        return matches
    }

    /// Moves every placeholder that is split over several text nodes (Word and
    /// LibreOffice split runs on spelling marks, revision ids or formatting
    /// changes) completely into the node where it starts. Text outside the
    /// placeholders stays in its node, so its formatting is preserved.
    /// Returns whether a value changed.
    package static func joinSplitPlaceholders(_ values: inout [String]) -> Bool {
        let text = values.joined()
        var offsets = [Int](repeating: 0, count: values.count)
        var total = 0
        for index in values.indices {
            offsets[index] = total
            total += values[index].count
        }

        var changed = false
        let matches = find(text)
        for match in matches.reversed() {
            let start = match.start
            let end = match.end
            let first = nodeAt(offsets, values, start)
            let last = nodeAt(offsets, values, end - 1)
            if first == last { continue }

            let tail = String(values[last].dropFirst(end - offsets[last]))
            let prefix = String(values[first].prefix(start - offsets[first]))
            let marker = String(text[text.index(text.startIndex, offsetBy: start)
                ..< text.index(text.startIndex, offsetBy: end)])
            values[first] = prefix + marker
            for index in (first + 1)..<last {
                values[index] = ""
            }
            values[last] = tail
            changed = true
        }
        return changed
    }

    private static func nodeAt(_ offsets: [Int], _ values: [String], _ position: Int) -> Int {
        for index in stride(from: values.count - 1, through: 0, by: -1) {
            if !values[index].isEmpty && offsets[index] <= position {
                return index
            }
        }
        return 0
    }

    /// Resolves `{{If Name}}…{{EndIf}}` regions and the remaining
    /// placeholders. Returns the ranges to delete and the placeholders to bind
    /// (both as offsets into `text`).
    package static func resolve(
        _ text: String,
        conditions: [String: Bool]?
    ) -> (
        deletions: [(start: Int, end: Int)],
        placeholders: [(start: Int, end: Int, name: String)]
    ) {
        let matches = find(text)
        var deletions: [(start: Int, end: Int)] = []
        var placeholders: [(start: Int, end: Int, name: String)] = []
        var stack: [(start: Int, markerEnd: Int, keep: Bool)] = []

        for match in matches {
            let name = match.name
            if name.hasPrefix("If:") || name.hasPrefix("If ") {
                let conditionName = String(name.dropFirst(3))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let keep = conditions?[conditionName] ?? false
                stack.append((match.start, match.end, keep))
                continue
            }
            if name == "EndIf" {
                if stack.isEmpty {
                    deletions.append((match.start, match.end))
                    continue
                }
                let region = stack.removeLast()
                if !region.keep {
                    if !stack.contains(where: { !$0.keep }) {
                        deletions.append((region.start, match.end))
                    }
                } else if !stack.contains(where: { !$0.keep }) {
                    deletions.append((region.start, region.markerEnd))
                    deletions.append((match.start, match.end))
                }
                continue
            }
            if !stack.contains(where: { !$0.keep }) {
                placeholders.append((match.start, match.end, name))
            }
        }

        for region in stack {
            deletions.append((region.start, region.markerEnd))
        }
        return (deletions, placeholders)
    }

    /// Replaces the bound `{{Name}}` placeholders in `text`; `rowMarker` is removed first.
    /// `protect` wraps the value (see `TemplateLiteralValues`).
    package static func replaceFields(
        _ text: String, _ rowMarker: String, _ data: [String: String?],
        _ protect: ((String) -> String)? = nil
    ) -> String {
        let text = rowMarker.isEmpty ? text : text.replacingOccurrences(of: rowMarker, with: "")
        let characters = Array(text)
        var result = ""
        var position = 0
        for (start, end, name) in find(text) {
            if let entry = data[name], let value = entry {
                result += String(characters[position..<start]) + (protect?(value) ?? value)
                position = end
            }
        }
        return result + String(characters[position...])
    }

    /// Whether `text` (trimmed) is an `{{If:Name}}`/`{{If Name}}` marker; returns the condition name.
    package static func tryIfMarker(_ text: String) -> String? {
        let characters = Array(text)
        guard characters.count >= 6, text.hasPrefix("{{If"), text.hasSuffix("}}"),
              characters[4] == ":" || characters[4] == " " else { return nil }
        let marker = String(characters[4..<(characters.count - 2)])
            .trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // "{{If:a}}text{{EndIf}}" is a whole condition in one block, not a marker.
        if marker.isEmpty || marker.contains("{") || marker.contains("}") { return nil }
        return marker
    }
}
