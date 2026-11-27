import RegletCore
import RegletXml

/// Binds the `{{Name}}` placeholders in the loaded `content.xml` of an ODT
/// template. Inline content replaces the placeholder text within its paragraph,
/// block content replaces the whole paragraph. The paragraph style at the
/// placeholder is applied to inserted paragraphs without their own style;
/// inserting within a `text:span` preserves its text style.
final class OdtTemplateBinder {
    private static let office = OdtNamespaces.office
    private static let text = OdtNamespaces.text
    private static let table = OdtNamespaces.table
    private static let style = OdtNamespaces.style

    private static let fragmentNamespaces: [(prefix: String, uri: String)] = [
        ("office", OdtNamespaces.office),
        ("text", OdtNamespaces.text),
        ("table", OdtNamespaces.table),
        ("style", OdtNamespaces.style),
        ("fo", OdtNamespaces.fo),
        ("draw", OdtNamespaces.draw),
        ("svg", OdtNamespaces.svg),
        ("xlink", OdtNamespaces.xlink),
    ]

    private static let draw = OdtNamespaces.draw
    private static let xlink = OdtNamespaces.xlink
    private static let xmlNamespace = "http://www.w3.org/XML/1998/namespace"

    private let textStyles: [OdtTextStyleKey: String]
    private let paragraphStyles: OdtParagraphStyles
    private let images: [ObjectIdentifier: OdtImageResource]
    private let availableWidth: Double
    private let xmlBehavior: InvalidXmlCharacterBehavior
    private let renameMap: [String: String]
    private let conditions: [String: Bool]
    private let repeats: [String: [[String: String?]]]
    private let regions: [String: [TemplateRegionRow]]
    private let handler: UnsupportedFeatureHandler
    private let limits: ResourceLimits
    private let literalValues = TemplateLiteralValues()
    private let budget: TemplateTextBudget
    private var reported = Set<String>()
    private var pendingError: Error?
    private var tableNames: Set<String>
    private var bookmarkNames = Set<String>()
    private var duplicateBookmarkNames = Set<String>()
    private var bookmarkSuffixes: [String: Int] = [:]
    private var noteIdSet = Set<String>()
    private var drawIdSet: Set<String>
    private var changeIdSet = Set<String>()
    private let content: TemplateXmlElement
    private let state: OdtBlockState
    private var noteIds: Int
    private var drawIds = 0
    private var changeIds = 0

    init(
        _ content: TemplateXmlElement,
        _ textStyles: [OdtTextStyleKey: String],
        _ paragraphStyles: OdtParagraphStyles,
        _ images: [ObjectIdentifier: OdtImageResource],
        _ availableWidth: Double,
        _ xmlBehavior: InvalidXmlCharacterBehavior,
        _ renameMap: [String: String],
        _ conditions: [String: Bool],
        _ repeats: [String: [[String: String?]]],
        _ regions: [String: [TemplateRegionRow]],
        _ handler: UnsupportedFeatureHandler,
        _ numbering: [NumberingDefinition],
        _ limits: ResourceLimits
    ) {
        self.state = OdtBlockState(tableIndexStart: 0, numbering: numbering)
        self.content = content
        self.textStyles = textStyles
        self.paragraphStyles = paragraphStyles
        self.images = images
        self.availableWidth = availableWidth
        self.xmlBehavior = xmlBehavior
        self.renameMap = renameMap
        self.conditions = conditions
        self.repeats = repeats
        self.regions = regions
        self.handler = handler
        self.limits = limits
        self.budget = TemplateTextBudget(limit: limits.maxTemplateCharacters)
        self.tableNames = Set(
            content.descendants(Self.table, "table").compactMap { $0.attribute(Self.table, "name") })
        self.changeIdSet = Set(content.descendants(Self.text, "changed-region").compactMap { $0.attribute(Self.text, "id") })
        self.drawIdSet = Set(content.descendants().compactMap { $0.attribute(Self.xmlNamespace, "id") })
        for bookmark in content.descendants() where bookmark.name.namespace == Self.text
            && (bookmark.name.localName == "bookmark" || bookmark.name.localName == "bookmark-start") {
            if let name = bookmark.attribute(Self.text, "name"), !bookmarkNames.insert(name).inserted {
                duplicateBookmarkNames.insert(name)
            }
        }
        // A copied note gets a new text:id above the ids the template already uses (OF-D03).
        let notes = content.descendants(Self.text, "note")
        for note in notes { if let id = note.attribute(Self.text, "id") { noteIdSet.insert(id) } }
        self.noteIds = notes.count + 1
    }

    /// Replaces all bound placeholders; returns the names actually replaced.
    func bind(
        _ content: TemplateXmlElement, _ bindings: [String: TemplateContent]
    ) throws -> Set<String> {
        try bind(body: try Self.body(content), bindings)
    }

    func bind(body: TemplateXmlElement, _ bindings: [String: TemplateContent]) throws -> Set<String> {
        var found = Set<String>()
        Self.joinSplitPlaceholders(body)
        if !regions.isEmpty {
            try TemplateRegionExpander(
                regions, bindings,
                candidate: Self.isRegionElement, tableCell: { $0.name == Self.name("table", "table-cell") },
                textNodes: Self.regionText, cloneTextNodes: { $0.descendantTexts() },
                unsafeToClone: { [unowned self] in unsafeToClone($0, marker: $1) },
                prepareAdditionalClone: { [unowned self] in prepareAdditionalClone($0) },
                protect: { [unowned self] in protectValue($0) },
                restoredLength: { [unowned self] in literalValues.restoredLength($0) },
                report: { [unowned self] in report($0) }, limits: limits,
                budget: budget).expand(body)
        }
        try throwPending()
        try expandRepeats(body)
        try throwPending()
        expandBlockConditions(body)
        let emptyTables = body.descendants(Self.table, "table").filter { $0.descendants(Self.table, "table-row").isEmpty }
        if !emptyTables.isEmpty {
            TemplateBlockConditions.remove(emptyTables)
            report("ODT: a table without rows after binding is removed.")
        }

        let paragraphs = body.descendants().filter {
            ($0.name == Self.name("text", "p") || $0.name == Self.name("text", "h"))
                && !TemplateRegionExpander.isProtected($0)
        }
        for paragraph in paragraphs {
            try bindParagraph(paragraph, bindings, &found)
            try throwPending()
        }

        for text in body.descendantTexts() {
            let restored = literalValues.restore(text.value)
            if restored != text.value {
                // A value may hold line breaks, tabs and runs of spaces, which plain text cannot carry.
                let nodes = try XmlFragment.write(
                    { try OdtContentWriter.writeText($0, restored, self.xmlBehavior) },
                    namespaces: Self.fragmentNamespaces)
                text.replaceWith(TemplateXmlElement.from(nodes))
            }
        }
        try throwPending()
        return found
    }

    private static func name(_ prefix: String, _ local: String) -> XmlName {
        let namespace: String
        switch prefix {
        case "table": namespace = OdtNamespaces.table
        case "draw": namespace = OdtNamespaces.draw
        case "office": namespace = OdtNamespaces.office
        default: namespace = OdtNamespaces.text
        }
        return XmlName(namespace: namespace, localName: local, prefix: prefix)
    }

    private func throwPending() throws {
        if let error = pendingError {
            pendingError = nil
            throw error
        }
    }

    private func protectValue(_ value: String) -> String {
        do {
            return literalValues.protect(try XmlText.clean(value, xmlBehavior))
        } catch {
            pendingError = pendingError ?? error
            return ""
        }
    }

    private static func isRegionElement(_ element: TemplateXmlElement) -> Bool {
        element.name == name("text", "p") || element.name == name("text", "h")
            || element.name == name("table", "table-row")
    }

    private static func regionText(_ element: TemplateXmlElement) -> [TemplateXmlText] {
        guard element.name == name("table", "table-row") else { return element.descendantTexts() }
        return element.descendantTexts().filter { text in
            var ancestor = text.parent
            while let current = ancestor, current.name != name("table", "table-row") { ancestor = current.parent }
            return ancestor === element
        }
    }

    // MARK: - Clone safety

    private func unsafeToClone(_ element: TemplateXmlElement, marker: Bool) -> Bool {
        element.descendantsAndSelf().contains { unsafeNode($0, marker: marker) }
    }

    private func unsafeNode(_ node: TemplateXmlElement, marker: Bool) -> Bool {
        let namespace = node.name.namespace
        let local = node.name.localName
        if node.attribute(Self.xmlNamespace, "id") != nil && namespace != Self.draw { return true }
        if namespace == Self.draw && !Self.isSafeDrawingNode(node) { return true }
        if namespace == Self.text && local == "section" { return true }
        if namespace == Self.office && local == "annotation" { return true }
        if namespace == Self.text && local == "bookmark" {
            let name = node.attribute(Self.text, "name") ?? ""
            if marker || name.isEmpty || duplicateBookmarkNames.contains(name) { return true }
        }
        return namespace == Self.text
            && ["bookmark-start", "bookmark-end", "reference-mark", "reference-mark-start", "reference-mark-end"].contains(local)
    }

    private static func isSafeDrawingNode(_ node: TemplateXmlElement) -> Bool {
        if node.name.localName == "image" {
            return node.attribute(xlink, "href") != nil && !node.children.contains { $0 is TemplateXmlElement }
        }
        guard node.name.localName == "frame" else { return true }
        return node.elements(draw, "image").count <= 1
    }

    private func prepareAdditionalClone(_ clone: TemplateXmlElement) {
        var renamed: [String: String] = [:]
        for bookmark in clone.descendantsAndSelf() where bookmark.name == Self.name("text", "bookmark") {
            let oldName = bookmark.attribute(Self.text, "name") ?? ""
            var number = bookmarkSuffixes[oldName] ?? 2
            var name: String
            repeat {
                name = oldName + "_" + String(number)
                number += 1
            } while !bookmarkNames.insert(name).inserted
            bookmarkSuffixes[oldName] = number
            bookmark.setAttribute(Self.text, "name", name)
            renamed[oldName] = name
        }
        for reference in clone.descendantsAndSelf() {
            let isLink = reference.name == Self.name("text", "a")
            let namespace = isLink ? Self.xlink : Self.text
            let local = isLink ? "href" : "ref-name"
            guard isLink || reference.name == Self.name("text", "bookmark-ref"),
                  let value = reference.attribute(namespace, local) else { continue }
            if isLink && !value.hasPrefix("#") { continue }
            let target = isLink ? String(value.dropFirst()) : value
            if let name = renamed[target] { reference.setAttribute(namespace, local, isLink ? "#" + name : name) }
        }

        var renamedDrawIds: [String: String] = [:]
        for element in clone.descendantsAndSelf() where element.name.namespace == Self.draw {
            element.removeAttribute(Self.draw, "name")
            element.removeAttribute(Self.draw, "id")
            if let id = element.attribute(Self.xmlNamespace, "id") {
                var name: String
                repeat {
                    name = "draw" + String(drawIds)
                    drawIds += 1
                } while !drawIdSet.insert(name).inserted
                renamedDrawIds[id] = name
                element.setAttribute(Self.xmlNamespace, "id", name)
            }
        }
        if !renamedDrawIds.isEmpty {
            for reference in clone.descendantsAndSelf() {
                for local in ["copy-of", "caption-id"] {
                    if let value = reference.attribute(Self.draw, local), let renamedId = renamedDrawIds[value] {
                        reference.setAttribute(Self.draw, local, renamedId)
                    }
                }
            }
        }

        // OF-D03: a tracked-change range gets a fresh region in the document's tracked changes.
        var changedIds: [String: String] = [:]
        for marker in clone.descendants() where marker.name.namespace == Self.text
            && ["change-start", "change-end", "change"].contains(marker.name.localName) {
            guard let oldId = marker.attribute(Self.text, "change-id") else { continue }
            var newId = changedIds[oldId]
            if newId == nil {
                guard let region = content.descendants(Self.text, "changed-region")
                    .first(where: { $0.attribute(Self.text, "id") == oldId }) else {
                    report("ODT: the changed region '\(oldId)' in a repeated region is missing; the marker remains shared.")
                    continue
                }
                var candidate: String
                repeat {
                    candidate = "ct" + String(changeIds)
                    changeIds += 1
                } while !changeIdSet.insert(candidate).inserted
                let regionClone = region.clone()
                regionClone.setAttribute(Self.text, "id", candidate)
                guard appendChangedRegion(regionClone) else { continue }
                changedIds[oldId] = candidate
                newId = candidate
            }
            marker.setAttribute(Self.text, "change-id", newId!)
        }

        // OF-D03: a table copies with a unique name, an inline note with a unique text:id.
        ensureUniqueTableNames([clone])
        for note in clone.descendantsAndSelf() where note.name == Self.name("text", "note") {
            let prefix = note.attribute(Self.text, "note-class") == "endnote" ? "end" : "ftn"
            var id: String
            repeat {
                id = prefix + String(noteIds)
                noteIds += 1
            } while !noteIdSet.insert(id).inserted
            note.setAttribute(Self.text, "id", id)
        }
    }

    /// Appends a copied changed region to the document's tracked changes.
    private func appendChangedRegion(_ region: TemplateXmlElement) -> Bool {
        guard let textBody = content.descendants(Self.office, "text").first else {
            report("ODT: a tracked-change region in a band cannot be duplicated.")
            return false
        }
        let tracked: TemplateXmlElement
        if let existing = textBody.element(Self.text, "tracked-changes") {
            tracked = existing
        } else {
            tracked = TemplateXmlElement(name: XmlName(namespace: Self.text, localName: "tracked-changes", prefix: "text"))
            textBody.appendChild(tracked)
        }
        tracked.appendChild(region)
        return true
    }

    /// Joins placeholders that were split over several spans.
    private static func joinSplitPlaceholders(_ body: TemplateXmlElement) {
        for paragraph in body.descendants() where
            paragraph.name == XmlName(namespace: text, localName: "p")
            || paragraph.name == XmlName(namespace: text, localName: "h") {
            let nodes = paragraph.descendantTexts()
            guard nodes.count >= 2 else { continue }

            var values = nodes.map { $0.value }
            guard TemplatePlaceholders.joinSplitPlaceholders(&values) else { continue }
            for index in 0..<nodes.count { nodes[index].value = values[index] }
        }
    }

    /// Repeats the table row containing a row-repeat placeholder (AB03).
    private func expandRepeats(_ body: TemplateXmlElement) throws {
        for placeholder in repeats.keys.sorted() {
            let rows = repeats[placeholder]!
            let marker = try DocumentTemplate.marker(placeholder)
            for row in body.descendants(Self.table, "table-row") {
                if TemplateRegionExpander.containsProtected(row) { continue }
                let own = Self.regionText(row).contains { $0.value.contains(marker) }
                guard own else { continue }

                if rows.count > 1 && row.descendantsAndSelf().contains(where: { unsafeNodeInRow($0) }) {
                    report("ODT: repeated row '\(placeholder)' contains content that cannot safely be duplicated; it is left unchanged.")
                    TemplateRegionExpander.protect(row)
                    continue
                }

                let clones = try rows.map { try cloneRow(row, marker, $0) }
                for clone in clones.dropFirst() {
                    ensureUniqueTableNames([clone])
                    prepareAdditionalClone(clone)
                }
                row.replaceWith(clones)
            }
        }
    }

    /// A row may hold nested tables (renamed on copy); everything else follows `unsafeNode`.
    private func unsafeNodeInRow(_ node: TemplateXmlElement) -> Bool { unsafeNode(node, marker: false) }

    private func cloneRow(
        _ row: TemplateXmlElement, _ marker: String, _ data: [String: String?]
    ) throws -> TemplateXmlElement {
        try budget.charge(TemplateTextBudget.sizeOf(row))
        let clone = row.clone()
        for text in clone.descendantTexts() {
            let before = literalValues.restoredLength(text.value)
            text.value = TemplatePlaceholders.replaceFields(text.value, marker, data) { [unowned self] in protectValue($0) }
            try throwPending()
            try budget.charge(max(0, literalValues.restoredLength(text.value) - before))
        }
        return clone
    }

    /// Appends blocks at the end of the last section of the body.
    func append(_ content: TemplateXmlElement, _ blocks: [Block]) throws {
        guard !blocks.isEmpty else { return }
        let body = try Self.body(content)
        let generated = try generateBlocks(blocks)
        guard !generated.isEmpty else { return }

        if let section = body.elements(Self.text, "section").last {
            for element in generated { section.appendChild(element) }
            return
        }
        for element in generated { body.appendChild(element) }
    }

    private static func body(_ content: TemplateXmlElement) throws -> TemplateXmlElement {
        guard let body = content.element(office, "body")?.element(office, "text") else {
            throw RegletError.validation("The ODT template contains no body (office:text).")
        }
        return body
    }

    private func bindParagraph(
        _ paragraph: TemplateXmlElement,
        _ bindings: [String: TemplateContent],
        _ found: inout Set<String>
    ) throws {
        let textNodes = paragraph.descendantTexts()
        guard !textNodes.isEmpty else { return }

        let cuts = TemplateTextCuts(textNodes.map { $0.value })
        var tails: [(index: Int, text: String)] = []
        let text = textNodes.map { $0.value }.joined()
        reportUnsetConditions(text)
        let resolved = TemplatePlaceholders.resolve(text, conditions: conditions)
        guard !resolved.deletions.isEmpty || !resolved.placeholders.isEmpty else { return }

        if resolved.deletions.isEmpty, resolved.placeholders.count == 1 {
            let match = resolved.placeholders[0]
            let characters = Array(text)
            let before = String(characters[..<match.start])
            let after = String(characters[match.end...])
            if before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let content = bindings[match.name], content.kind == .block {
                try replaceParagraph(paragraph, content.blocks)
                found.insert(match.name)
                return
            }
        }

        var operations: [(start: Int, end: Int, name: String?)] = []
        for deletion in resolved.deletions { operations.append((deletion.start, deletion.end, nil)) }
        for match in resolved.placeholders { operations.append((match.start, match.end, match.name)) }
        operations.sort { $0.start > $1.start }

        for operation in operations {
            guard let name = operation.name else {
                try replaceInline(textNodes, cuts, &tails, operation.start, operation.end, [])
                continue
            }
            guard let content = bindings[name] else {
                report("ODT: placeholder '{{\(name)}}' is unbound and remains.")
                continue
            }
            if content.kind == .block {
                report("ODT: placeholder '{{\(name)}}' shares a paragraph with other text; block content is omitted.")
                continue
            }
            try replaceInline(textNodes, cuts, &tails, operation.start, operation.end, content.inlines)
            found.insert(name)
        }

        cuts.apply { index, value in textNodes[index].value = value }
        for tail in tails { textNodes[tail.index].value = tail.text }
    }

    private func replaceParagraph(_ paragraph: TemplateXmlElement, _ blocks: [Block]) throws {
        let baseStyle = paragraph.attribute(Self.text, "style-name")
        let generated = try generateBlocks(blocks)

        if let baseStyle {
            for element in generated {
                if (element.name == Self.name("text", "p") || element.name == Self.name("text", "h")),
                   element.attribute(Self.text, "style-name") == nil {
                    element.setAttribute(Self.text, "style-name", baseStyle)
                }
            }
        }

        guard let parent = paragraph.parent else {
            throw RegletError.validation("ODT: placeholder paragraph without a parent element.")
        }

        if parent.name == Self.name("text", "list-item"),
           generated.contains(where: { $0.name == Self.name("table", "table") }) {
            replaceInListItem(paragraph, parent, generated)
            return
        }

        for element in generated {
            element.removeFromParent()
            paragraph.addBeforeSelf(element)
        }

        if parent.name == Self.name("table", "table-cell"), generated.last?.name != Self.name("text", "p") {
            paragraph.addBeforeSelf(TemplateXmlElement(name: XmlName(namespace: Self.text, localName: "p", prefix: "text")))
        }

        paragraph.removeFromParent()
    }

    /// ODF has no table in a list item (LibreOffice drops it), so the list ends before the table
    /// and continues after it.
    private func replaceInListItem(
        _ paragraph: TemplateXmlElement, _ item: TemplateXmlElement, _ generated: [TemplateXmlElement]
    ) {
        guard let list = item.parent else { return }
        let firstTable = generated.firstIndex { $0.name == Self.name("table", "table") } ?? generated.count
        for element in generated[..<firstTable] {
            element.removeFromParent()
            paragraph.addBeforeSelf(element)
        }

        let rest = Array(generated[firstTable...])
        for element in rest { element.removeFromParent() }

        var outer = list
        while let up = outer.parent?.parent, outer.parent?.name == Self.name("text", "list-item"),
              up.name == Self.name("text", "list") { outer = up }
        if outer !== list {
            // shortcut: from a nested list the content moves behind the whole list; split each level if that order matters.
            report("ODT: a table in a nested list item is moved behind the list.")
            paragraph.removeFromParent()
            var anchor: TemplateXmlNode = outer
            for element in rest {
                anchor.addAfterSelf(element)
                anchor = element
            }
            return
        }

        let tail = TemplateXmlElement(
            name: list.name, attributes: list.attributes.filter {
                !($0.name.namespace == Self.xmlNamespace && $0.name.localName == "id")
            })
        tail.setAttribute(Self.text, "continue-numbering", "true")
        let siblings = item.parent?.children ?? []
        let itemIndex = siblings.firstIndex { $0 === item } ?? siblings.count
        let paragraphIndex = item.indexOf(paragraph) ?? item.children.count
        let remainder = Array(item.children[(paragraphIndex + 1)...])
        if !remainder.isEmpty {
            for node in remainder { node.removeFromParent() }
            let rest = TemplateXmlElement(name: XmlName(namespace: Self.text, localName: "list-item", prefix: "text"))
            for node in remainder { rest.appendChild(node) }
            tail.appendChild(rest)
        }

        let following = Array(siblings[(itemIndex + 1)...])
        for node in following {
            node.removeFromParent()
            tail.appendChild(node)
        }
        paragraph.removeFromParent()
        if !item.children.contains(where: { $0 is TemplateXmlElement }) { item.removeFromParent() }

        if tail.children.contains(where: { $0 is TemplateXmlElement }) { list.addAfterSelf(tail) }
        for element in rest.reversed() { list.addAfterSelf(element) }
        if !list.children.contains(where: { $0 is TemplateXmlElement }) { list.removeFromParent() }
    }

    /// Generated notes and bookmarks must not take an id or name the template already uses.
    private func makeNamesUnique(_ fragment: [TemplateXmlNode]) {
        let elements = fragment.compactMap { $0 as? TemplateXmlElement }.flatMap { $0.descendantsAndSelf() }
        for note in elements where note.name == Self.name("text", "note") {
            if let current = note.attribute(Self.text, "id"), !noteIdSet.insert(current).inserted {
                let prefix = note.attribute(Self.text, "note-class") == "endnote" ? "end" : "ftn"
                var id: String
                repeat {
                    id = prefix + String(noteIds)
                    noteIds += 1
                } while !noteIdSet.insert(id).inserted
                note.setAttribute(Self.text, "id", id)
            }
        }

        var renamed: [String: String] = [:]
        for bookmark in elements where bookmark.name == Self.name("text", "bookmark")
            || bookmark.name == Self.name("text", "bookmark-start") {
            guard let oldName = bookmark.attribute(Self.text, "name"), !bookmarkNames.insert(oldName).inserted else { continue }
            var number = bookmarkSuffixes[oldName] ?? 2
            var name: String
            repeat {
                name = oldName + "_" + String(number)
                number += 1
            } while !bookmarkNames.insert(name).inserted
            bookmarkSuffixes[oldName] = number
            renamed[oldName] = name
            bookmark.setAttribute(Self.text, "name", name)
            report("ODT: the bookmark '\(oldName)' already exists in the template; the inserted one is named '\(name)'.")
        }

        guard !renamed.isEmpty else { return }
        for reference in elements {
            let namespace: String
            let local: String
            switch reference.name {
            case Self.name("text", "bookmark-end"): (namespace, local) = (Self.text, "name")
            case Self.name("text", "bookmark-ref"): (namespace, local) = (Self.text, "ref-name")
            case Self.name("text", "a"): (namespace, local) = (Self.xlink, "href")
            default: continue
            }
            guard let value = reference.attribute(namespace, local) else { continue }
            let isLink = reference.name == Self.name("text", "a") && value.hasPrefix("#")
            if let name = renamed[isLink ? String(value.dropFirst()) : value] {
                reference.setAttribute(namespace, local, isLink ? "#" + name : name)
            }
        }
    }

    private func replaceInline(
        _ textNodes: [TemplateXmlText], _ cuts: TemplateTextCuts, _ tails: inout [(index: Int, text: String)],
        _ start: Int, _ end: Int, _ inlines: [Inline]
    ) throws {
        let (first, last, suffix) = cuts.cut(start, end)

        var insertAfter: TemplateXmlNode = textNodes[first]
        for node in try generateInlines(inlines) {
            node.removeFromParent()
            insertAfter.addAfterSelf(node)
            insertAfter = node
        }
        if first != last {
            // The last node carries the remainder; nodes in between become empty.
            tails.append((last, suffix))
        } else if !suffix.isEmpty {
            insertAfter.addAfterSelf(TemplateXmlText(suffix))
        }
    }

    private func generateBlocks(_ blocks: [Block]) throws -> [TemplateXmlElement] {
        let nodes = try XmlFragment.write(
            { writer in
                try OdtContentWriter.writeTemplateBlocks(
                    writer, blocks, self.textStyles, self.paragraphStyles, self.images,
                    self.availableWidth, self.xmlBehavior, self.state)
            }, namespaces: Self.fragmentNamespaces)
        let fragment = TemplateXmlElement.from(nodes).compactMap { $0 as? TemplateXmlElement }
        try budget.charge(fragment.reduce(0) { $0 + TemplateTextBudget.sizeOf($1) })
        applyRenames(fragment)
        ensureUniqueTableNames(fragment)
        makeNamesUnique(fragment)
        return fragment
    }

    private func generateInlines(_ inlines: [Inline]) throws -> [TemplateXmlNode] {
        let nodes = try XmlFragment.write(
            { writer in
                try OdtContentWriter.writeInlines(
                    writer, inlines, self.textStyles, self.xmlBehavior, self.paragraphStyles)
            }, namespaces: Self.fragmentNamespaces)
        let fragment = TemplateXmlElement.from(nodes)
        var size = 0
        for node in fragment {
            if let element = node as? TemplateXmlElement { size += TemplateTextBudget.sizeOf(element) }
            else if let text = node as? TemplateXmlText { size += text.value.count }
        }
        try budget.charge(size)
        applyRenames(fragment.compactMap { $0 as? TemplateXmlElement })
        makeNamesUnique(fragment)
        return fragment
    }

    private func applyRenames(_ elements: [TemplateXmlElement]) {
        guard !renameMap.isEmpty else { return }
        for element in elements {
            for node in element.descendantsAndSelf() {
                for index in node.attributes.indices
                where node.attributes[index].name.localName == "style-name" {
                    if let mapped = renameMap[node.attributes[index].value] {
                        node.attributes[index] = XmlAttribute(
                            name: node.attributes[index].name, value: mapped)
                    }
                }
            }
        }
    }

    private func ensureUniqueTableNames(_ elements: [TemplateXmlElement]) {
        for table in elements.flatMap({ $0.descendantsAndSelf() })
        where table.name.namespace == Self.table && table.name.localName == "table" {
            guard let name = table.attribute(Self.table, "name") else { continue }
            if tableNames.insert(name).inserted { continue }
            var index = 2
            while true {
                let candidate = name + String(index)
                if tableNames.insert(candidate).inserted {
                    table.setAttribute(Self.table, "name", candidate)
                    break
                }
                index += 1
            }
        }
    }

    // MARK: - Block conditions

    private func expandBlockConditions(_ container: TemplateXmlElement) {
        _ = TemplateBlockConditions.apply(
            container.children.compactMap { $0 as? TemplateXmlElement },
            textOf: Self.textOf,
            isMarker: { $0.name == Self.name("text", "p") || $0.name == Self.name("text", "h") },
            visit: { [unowned self] element, text in
                if element.name == Self.name("text", "section") {
                    expandBlockConditions(element)
                } else if element.name == Self.name("table", "table") {
                    expandBlockConditionsInTable(element)
                } else if element.name == Self.name("text", "list") {
                    expandBlockConditionsInList(element)
                    return element.elements(Self.text, "list-item").isEmpty
                } else if (element.name == Self.name("text", "p") || element.name == Self.name("text", "h")),
                          text == "{{EndIf}}" {
                    report("ODT: {{EndIf}} without a matching {{If}} is ignored.")
                }
                return false
            },
            unclosed: { [unowned self] in reportUnclosedCondition($0) },
            keep: { [unowned self] in conditionValue($0) })
    }

    private func expandBlockConditionsInTable(_ table: TemplateXmlElement) {
        // Rows of nested tables are handled through their cell.
        let rows = table.descendants(Self.table, "table-row").filter { row in
            var ancestor = row.parent
            while let current = ancestor, current.name != Self.name("table", "table") { ancestor = current.parent }
            return ancestor === table
        }
        _ = TemplateBlockConditions.apply(
            rows,
            textOf: Self.textOf,
            isMarker: { _ in true },
            visit: { [unowned self] row, _ in
                for cell in row.elements(Self.table, "table-cell") { expandBlockConditions(cell) }
                return false
            },
            unclosed: { [unowned self] in reportUnclosedCondition($0) },
            keep: { [unowned self] in conditionValue($0) })
    }

    private func expandBlockConditionsInList(_ list: TemplateXmlElement) {
        let matched = TemplateBlockConditions.apply(
            list.elements(Self.text, "list-item"),
            textOf: Self.textOf,
            isMarker: { _ in true },
            visit: { [unowned self] item, _ in
                expandBlockConditions(item)
                return false
            },
            unclosed: { [unowned self] in reportUnclosedCondition($0) },
            keep: { [unowned self] in conditionValue($0) },
            consumeMarker: { item in
                Self.removeMarkerParagraph(item)
                return !item.children.contains { $0 is TemplateXmlElement }
            })
        if matched {
            TemplateBlockConditions.remove(list.elements(Self.text, "list-item").filter {
                !$0.children.contains { $0 is TemplateXmlElement }
            })
        }
    }

    private static func removeMarkerParagraph(_ item: TemplateXmlElement) {
        for paragraph in item.elements(text, "p") + item.elements(text, "h") {
            let value = paragraph.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if value == "{{EndIf}}" || TemplatePlaceholders.tryIfMarker(value) != nil {
                paragraph.removeFromParent()
            }
        }
    }

    private func reportUnclosedCondition(_ condition: String) {
        report("ODT: condition '{{If:\(condition)}}' is not closed; the marker is ignored.")
    }

    private func conditionValue(_ condition: String) -> Bool {
        if let value = conditions[condition] { return value }
        if reported.insert("condition:" + condition).inserted {
            report("ODT: condition '{{If:\(condition)}}' is not set; false is used.")
        }
        return false
    }

    private static func textOf(_ element: TemplateXmlElement) -> String {
        element.descendantsAndSelf()
            .filter { $0.name == name("text", "p") || $0.name == name("text", "h") }
            .map { $0.descendantTexts().map(\.value).joined() }.joined()
    }

    private func reportUnsetConditions(_ text: String) {
        for (_, _, name) in TemplatePlaceholders.find(text) {
            guard name.hasPrefix("If:") || name.hasPrefix("If ") else { continue }
            let condition = String(name.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !condition.isEmpty, conditions[condition] == nil, reported.insert("condition:" + condition).inserted {
                report("ODT: condition '{{If:\(condition)}}' is not set; false is used.")
            }
        }
    }

    private func report(_ message: String) {
        guard reported.insert(message).inserted else { return }
        do { try handler.report(message) } catch { pendingError = pendingError ?? error }
    }
}
