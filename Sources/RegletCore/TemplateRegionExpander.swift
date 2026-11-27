import RegletXml

/// Expands `{{Repeat:Name}}` … `{{EndRepeat}}` regions in a template part: the elements between the
/// markers are cloned once per data row and the row's values replace the placeholders in the clones.
/// Regions nest; a region that is unclosed, has no data or cannot safely be duplicated stays as it is.
package final class TemplateRegionExpander {
    private let repeats: [String: [TemplateRegionRow]]
    private let bindings: [String: TemplateContent]
    private let candidate: (TemplateXmlElement) -> Bool
    private let tableCell: (TemplateXmlElement) -> Bool
    private let textNodes: (TemplateXmlElement) -> [TemplateXmlText]
    private let cloneTextNodes: (TemplateXmlElement) -> [TemplateXmlText]
    private let unsafeToClone: (TemplateXmlElement, Bool) -> Bool
    private let prepareAdditionalClone: (TemplateXmlElement) -> Void
    private let protect: (String) -> String
    private let restoredLength: (String) -> Int
    private let report: (String) -> Void
    private let limits: ResourceLimits
    private let unsafeRegion: (([TemplateXmlElement]) -> Bool)?
    private let budget: TemplateTextBudget
    private var expandedBlocks = 0
    private var expandedCells = 0
    private let knownRegionNames: Set<String>

    package init(
        _ repeats: [String: [TemplateRegionRow]],
        _ bindings: [String: TemplateContent],
        candidate: @escaping (TemplateXmlElement) -> Bool,
        tableCell: @escaping (TemplateXmlElement) -> Bool,
        textNodes: @escaping (TemplateXmlElement) -> [TemplateXmlText],
        cloneTextNodes: @escaping (TemplateXmlElement) -> [TemplateXmlText],
        unsafeToClone: @escaping (TemplateXmlElement, Bool) -> Bool,
        prepareAdditionalClone: @escaping (TemplateXmlElement) -> Void,
        protect: @escaping (String) -> String,
        restoredLength: @escaping (String) -> Int,
        report: @escaping (String) -> Void,
        limits: ResourceLimits,
        unsafeRegion: (([TemplateXmlElement]) -> Bool)? = nil,
        budget: TemplateTextBudget? = nil
    ) {
        self.repeats = repeats
        self.bindings = bindings
        self.candidate = candidate
        self.tableCell = tableCell
        self.textNodes = textNodes
        self.cloneTextNodes = cloneTextNodes
        self.unsafeToClone = unsafeToClone
        self.prepareAdditionalClone = prepareAdditionalClone
        self.protect = protect
        self.restoredLength = restoredLength
        self.report = report
        self.limits = limits
        self.unsafeRegion = unsafeRegion
        self.budget = budget ?? TemplateTextBudget(limit: limits.maxTemplateCharacters)
        var names = Set<String>()
        func add(_ groups: [String: [TemplateRegionRow]]) {
            for (name, rows) in groups {
                names.insert(name)
                for row in rows { add(row.regions) }
            }
        }
        add(repeats)
        knownRegionNames = names
    }

    package func expand(_ container: TemplateXmlElement) throws {
        try expand(container, repeats)
    }

    private func elementChildren(_ container: TemplateXmlElement) -> [TemplateXmlElement] {
        container.children.compactMap { $0 as? TemplateXmlElement }
    }

    private func expand(_ container: TemplateXmlElement, _ scope: [String: [TemplateRegionRow]]) throws {
        var position = 0
        let elements = elementChildren(container)

        // Swapped in at the end: inserting or removing a single node walks the child list.
        var replaced: [ObjectIdentifier: [TemplateXmlElement]] = [:]
        while position < elements.count {
            let element = elements[position]
            if Self.isProtected(element) {
                position += 1
                continue
            }

            guard let marker = self.marker(element), marker.hasPrefix("Repeat:") else {
                if marker(element) == nil { try expand(element, scope) }
                position += 1
                continue
            }

            let name = String(marker.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            let end = findEnd(elements, position)
            guard end >= 0, !name.isEmpty, let rows = scope[name] else {
                report("Template: repeat region '\(name)' is unclosed or has no data; it is left unchanged.")
                Self.preserve(elements, position, end < 0 ? elements.count - 1 : end)
                position = end < 0 ? elements.count : end + 1
                continue
            }

            let region = Array(elements[(position + 1)..<end])
            if unsafeToClone(element, true) || unsafeToClone(elements[end], true)
                || (rows.count > 1 && (region.contains { unsafeToClone($0, false) } || unsafeRegion?(region) == true)) {
                report("Template: repeat region '\(name)' contains content that cannot safely be duplicated; it is left unchanged.")
                Self.preserve(elements, position, end)
                position = end + 1
                continue
            }

            let blockCount = region.reduce(0) { $0 + $1.descendantsAndSelf().filter(candidate).count }
            let cellCount = region.reduce(0) { $0 + $1.descendantsAndSelf().filter(tableCell).count }
            if blockCount * rows.count > limits.maxBlocks - expandedBlocks {
                throw RegletError.validation("Repeated template regions exceed the limit of \(limits.maxBlocks) blocks.")
            }
            if cellCount * rows.count > limits.maxTableCells - expandedCells {
                throw RegletError.validation("Repeated template regions exceed the limit of \(limits.maxTableCells) table cells.")
            }
            expandedBlocks += blockCount * rows.count
            expandedCells += cellCount * rows.count
            try budget.charge(region.reduce(0) { $0 + TemplateTextBudget.sizeOf($1) } * rows.count)

            var output: [TemplateXmlElement] = []
            var rowIndex = 0
            while !region.isEmpty && rowIndex < rows.count {
                defer { rowIndex += 1 }
                let row = rows[rowIndex]
                let values = row.values
                let clones = region.map { $0.clone() }
                let wrapper = TemplateXmlElement(name: XmlName(namespace: "", localName: "region"))
                for clone in clones { wrapper.appendChild(clone) }
                if rowIndex > 0 { prepareAdditionalClone(wrapper) }

                var nested = scope
                for (childName, children) in row.regions { nested[childName] = children }

                try expand(wrapper, nested)
                for clone in elementChildren(wrapper) {
                    for text in cloneTextNodes(clone) {
                        if let parent = text.parent, Self.isProtected(parent) { continue }

                        var length = restoredLength(text.value)
                        for (startIndex, endIndex, field) in TemplatePlaceholders.find(text.value) {
                            if let entry = values[field], let value = entry {
                                length += value.count - (endIndex - startIndex)
                            }
                        }
                        if length > limits.maxTextLength {
                            throw RegletError.validation("A repeated text run exceeds the limit of \(limits.maxTextLength) characters.")
                        }
                        try budget.charge(max(0, length - restoredLength(text.value)))
                        text.value = TemplatePlaceholders.replaceFields(text.value, "", values, protect)
                    }
                    clone.removeFromParent()
                    output.append(clone)
                }
            }

            replaced[ObjectIdentifier(element)] = output
            if position + 1 <= end {
                for index in (position + 1)...end { replaced[ObjectIdentifier(elements[index])] = [] }
            }
            position = end + 1
        }

        if !replaced.isEmpty {
            var nodes: [TemplateXmlNode] = []
            for node in container.children {
                if let item = node as? TemplateXmlElement, let clones = replaced[ObjectIdentifier(item)] {
                    nodes.append(contentsOf: clones)
                } else {
                    nodes.append(node)
                }
            }
            container.replaceAllChildren(nodes)
        }
    }

    package static func isProtected(_ element: TemplateXmlElement) -> Bool {
        var node: TemplateXmlElement? = element
        while let current = node {
            if current.isUnexpandedRegion { return true }
            node = current.parent
        }
        return false
    }

    package static func containsProtected(_ element: TemplateXmlElement) -> Bool {
        isProtected(element) || element.descendants().contains { $0.isUnexpandedRegion }
    }

    package static func protect(_ element: TemplateXmlElement) { element.isUnexpandedRegion = true }

    private static func preserve(_ elements: [TemplateXmlElement], _ start: Int, _ end: Int) {
        guard start <= end else { return }
        for index in start...end { protect(elements[index]) }
    }

    private func marker(_ element: TemplateXmlElement) -> String? {
        guard candidate(element) else { return nil }
        let text = textNodes(element).map(\.value).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("{{"), text.hasSuffix("}}"), text.count >= 4 else { return nil }
        let marker = String(text.dropFirst(2).dropLast(2))
        if marker.contains("{") || marker.contains("}") { return nil }
        if marker.hasPrefix("Repeat:"), !knownRegionNames.contains(String(marker.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)),
           bindings[marker] != nil {
            return nil
        }
        return marker == "EndRepeat" || marker.hasPrefix("Repeat:") ? marker : nil
    }

    private func findEnd(_ elements: [TemplateXmlElement], _ start: Int) -> Int {
        var depth = 0
        var index = start + 1
        while index < elements.count {
            let marker = marker(elements[index])
            if marker?.hasPrefix("Repeat:") == true {
                depth += 1
            } else if marker == "EndRepeat" {
                if depth == 0 { return index }
                depth -= 1
            }
            index += 1
        }
        return -1
    }
}
