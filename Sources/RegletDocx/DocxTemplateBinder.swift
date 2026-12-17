import RegletCore
import RegletXml

/// Binds the `{{Name}}` placeholders in the loaded `word/document.xml` of a DOCX
/// template. Inline content replaces the placeholder text within its paragraph,
/// block content replaces the whole paragraph. Paragraph and run styles at the
/// placeholder are adopted as a basis for the inserted content so that the
/// template's styles are preserved.
///
/// Like the .NET binder, this works on `w:t` elements (not raw text nodes):
/// `w:t.Value` concatenates its content and a replacement rewrites it.
final class DocxTemplateBinder {
    private static let w = DocxConstants.wordprocessingML
    private static let xmlNamespace = "http://www.w3.org/XML/1998/namespace"

    /// Order of the child elements in `w:pPr` (CT_PPr) for merging.
    private static let paragraphPropertyOrder = [
        "pStyle", "keepNext", "keepLines", "pageBreakBefore", "framePr", "widowControl", "numPr",
        "suppressLineNumbers", "pBdr", "shd", "tabs", "suppressAutoHyphens", "kinsoku", "wordWrap",
        "overflowPunct", "topLinePunct", "autoSpaceDE", "autoSpaceDN", "bidi", "adjustRightInd",
        "snapToGrid", "spacing", "ind", "contextualSpacing", "mirrorIndents", "suppressOverlap",
        "jc", "textDirection", "textAlignment", "textboxTightWrap", "outlineLvl", "divId", "cnfStyle",
        "rPr", "sectPr", "pPrChange",
    ]

    /// Order of the child elements in `w:rPr` (CT_RPr) for merging.
    private static let runPropertyOrder = [
        "rStyle", "rFonts", "b", "bCs", "i", "iCs", "caps", "smallCaps", "strike", "dstrike", "outline",
        "shadow", "emboss", "imprint", "noProof", "snapToGrid", "vanish", "webHidden", "color", "spacing",
        "w", "kern", "position", "sz", "szCs", "highlight", "u", "effect", "bdr", "shd", "fitText",
        "vertAlign", "rtl", "cs", "em", "lang", "eastAsianLayout", "specVanish", "oMath",
    ]

    private static let fragmentNamespaces: [(prefix: String, uri: String)] = [
        ("w", DocxConstants.wordprocessingML),
        ("r", DocxConstants.relationships),
        ("wp", DocxConstants.drawingWordprocessingNamespace),
        ("a", DocxConstants.drawingMainNamespace),
        ("pic", DocxConstants.drawingPictureNamespace),
    ]


    /// Word formatting switches that only protect the result's formatting.
    private static let mergeFieldNoOps: Set<String> = ["MERGEFORMAT", "CHARFORMAT"]
    /// Word formatting switches that change the case of the result.
    private static let mergeFieldCasing: Set<String> = ["UPPER", "LOWER", "CAPS", "FIRSTCAP"]

    private static let wName = { (local: String) in XmlName(namespace: w, localName: local, prefix: "w") }
    private static let xmlSpace = XmlName(namespace: xmlNamespace, localName: "space", prefix: "xml")

    private let context: DocxWriteContext
    private let contentWidth: Int64
    private let handler: UnsupportedFeatureHandler
    private let conditions: [String: Bool]
    private let repeats: [String: [[String: String?]]]
    private let regions: [String: [TemplateRegionRow]]
    private let limits: ResourceLimits
    private let language: String?
    private let budget: TemplateTextBudget
    private let literalValues = TemplateLiteralValues()
    private var reported = Set<String>()
    private var bookmarkNames = Set<String>()
    private var duplicateBookmarkNames = Set<String>()
    private var bookmarkSuffixes: [String: Int] = [:]
    private var pendingError: Error?

    private let safeFootnoteIds: Set<Int>
    private let safeEndnoteIds: Set<Int>
    private let safeCommentIds: Set<Int>

    /// Notes that an additional clone needs: endnote flag, source id and new id.
    private(set) var noteClones: [(endnote: Bool, sourceId: Int, newId: Int)] = []
    /// Comments that an additional clone needs: source id and new id.
    private(set) var commentClones: [(sourceId: Int, newId: Int)] = []

    init(
        _ context: DocxWriteContext,
        _ contentWidth: Int64,
        _ handler: UnsupportedFeatureHandler,
        _ conditions: [String: Bool],
        _ repeats: [String: [[String: String?]]],
        regions: [String: [TemplateRegionRow]] = [:],
        limits: ResourceLimits = .default,
        safeFootnoteIds: Set<Int> = [],
        safeEndnoteIds: Set<Int> = [],
        safeCommentIds: Set<Int> = [],
        language: String? = nil
    ) {
        self.context = context
        self.contentWidth = contentWidth
        self.handler = handler
        self.conditions = conditions
        self.repeats = repeats
        self.regions = regions
        self.limits = limits
        self.language = language
        self.budget = TemplateTextBudget(limit: limits.maxTemplateCharacters)
        self.safeFootnoteIds = safeFootnoteIds
        self.safeEndnoteIds = safeEndnoteIds
        self.safeCommentIds = safeCommentIds
    }

    /// Replaces all bound placeholders; returns the names actually replaced.
    func bind(
        _ document: TemplateXmlElement, _ bindings: [String: TemplateContent]
    ) throws -> Set<String> {
        try bind(body: try Self.body(document), bindings)
    }

    func bind(body: TemplateXmlElement, _ bindings: [String: TemplateContent]) throws -> Set<String> {
        for bookmark in body.descendants(Self.w, "bookmarkStart") {
            if let name = bookmark.attribute(Self.w, "name"),
               !bookmarkNames.insert(name.lowercased()).inserted {
                duplicateBookmarkNames.insert(name.lowercased())
            }
        }
        var found = Set<String>()
        Self.joinSplitPlaceholders(body)
        convertNativeRegions(body)
        if !regions.isEmpty {
            try TemplateRegionExpander(
                regions, bindings,
                candidate: Self.isRegionElement, tableCell: { $0.name == Self.wName("tc") },
                textNodes: Self.regionText, cloneTextNodes: Self.allRegionText,
                unsafeToClone: { [unowned self] in unsafeToClone($0, marker: $1) },
                prepareAdditionalClone: { [unowned self] in prepareAdditionalClone($0) },
                protect: { [unowned self] in protectValue($0) },
                restoredLength: { [unowned self] in literalValues.restoredLength($0) },
                report: { [unowned self] in report($0) }, limits: limits,
                unsafeRegion: { [unowned self] in !bookmarksPaired($0) },
                budget: budget).expand(body)
        }
        try throwPending()
        try expandRepeats(body)
        try throwPending()
        expandBlockConditions(body)
        removeEmptyTablesAndCloseCells(body)

        // Snapshot: inserted blocks are not bound again.
        for paragraph in body.descendants(Self.w, "p") where !TemplateRegionExpander.isProtected(paragraph) {
            let original = Set(paragraph.descendantsAndSelf().map(ObjectIdentifier.init))
            try bindParagraph(paragraph, bindings, &found)
            if paragraph.parent != nil {
                try bindMergeFields(paragraph, bindings, &found, original)
            }
        }

        for text in body.descendants(Self.w, "t") {
            let restored = literalValues.restore(text.value)
            if restored != text.value {
                // A value may hold line breaks and tabs, which w:t cannot carry.
                let nodes = try XmlFragment.write(
                    { try DocxContentWriter.writeText($0, restored, self.context.xmlBehavior) },
                    namespaces: Self.fragmentNamespaces)
                text.replaceWith(TemplateXmlElement.from(nodes))
            }
        }
        try throwPending()
        return found
    }

    private func throwPending() throws {
        if let error = pendingError {
            pendingError = nil
            throw error
        }
    }

    private func protectValue(_ value: String) -> String {
        do {
            return literalValues.protect(try XmlText.clean(value, context.xmlBehavior))
        } catch {
            pendingError = pendingError ?? error
            return ""
        }
    }

    // MARK: - Native Word regions

    /// Converts native Word mail-merge region markers (`MERGEFIELD TableStart:Name` and `TableEnd:Name`)
    /// into the standalone `{{Repeat:Name}}`/`{{EndRepeat}}` markers the region expander understands.
    private func convertNativeRegions(_ body: TemplateXmlElement) {
        guard !regions.isEmpty else { return }
        let fields = nativeFields(body)
        var starts: [String: Int] = [:]
        var ends: [String: Int] = [:]
        for field in fields {
            if field.start { starts[field.name, default: 0] += 1 } else { ends[field.name, default: 0] += 1 }
        }
        for field in fields {
            if !hasRegionData(field.name) {
                report("DOCX: the native Word region '\(field.name)' has no data; it is left unchanged.")
            } else if starts[field.name, default: 0] != ends[field.name, default: 0] {
                report("DOCX: the native Word region '\(field.name)' has no matching TableStart or TableEnd; it is left unchanged.")
            } else {
                convertNativeRegion(field.paragraph, field.name, field.start, field.runs)
            }
        }
    }

    private struct NativeField {
        let name: String
        let start: Bool
        let paragraph: TemplateXmlElement
        let runs: [TemplateXmlElement]
    }

    private func nativeFields(_ body: TemplateXmlElement) -> [NativeField] {
        var result: [NativeField] = []
        for field in body.descendants(Self.w, "fldSimple") {
            guard let (name, start) = Self.tryNativeRegion(field.attribute(Self.w, "instr")),
                  let parent = field.parent else { continue }
            if parent.name != Self.wName("p") {
                report("DOCX: the native Word region '\(name)' is not inside a paragraph; it is left unchanged.")
                continue
            }
            result.append(NativeField(name: name, start: start, paragraph: parent, runs: [field]))
        }

        for paragraph in body.descendants(Self.w, "p") {
            let elements = paragraph.children.compactMap { $0 as? TemplateXmlElement }
            var index = 0
            while index < elements.count {
                guard Self.isFieldMarker(elements[index], "begin") else { index += 1; continue }
                var instruction = ""
                var separated = false
                var end = index + 1
                while end < elements.count {
                    let run = elements[end]
                    if Self.isFieldMarker(run, "end") { break }
                    if Self.isFieldMarker(run, "separate") && !separated {
                        separated = true
                        end += 1
                        continue
                    }
                    let allowed = separated ? "t" : "instrText"
                    let rElement = run.name == Self.wName("r")
                    let onlyAllowed = run.children.compactMap { $0 as? TemplateXmlElement }
                        .allSatisfy { $0.name.localName == "rPr" || $0.name == Self.wName(allowed) }
                    if !rElement || !onlyAllowed { break }
                    if !separated {
                        for text in run.elements(Self.w, "instrText") { instruction += text.value }
                    }
                    end += 1
                }
                if end < elements.count, Self.isFieldMarker(elements[end], "end"),
                   let (name, start) = Self.tryNativeRegion(instruction) {
                    result.append(NativeField(
                        name: name, start: start, paragraph: paragraph,
                        runs: Array(elements[index...end])))
                }
                index = end + 1
            }
        }
        return result
    }

    private func convertNativeRegion(
        _ paragraph: TemplateXmlElement, _ name: String, _ start: Bool, _ fieldRuns: [TemplateXmlElement]
    ) {
        let marker = start ? "{{Repeat:\(name)}}" : "{{EndRepeat}}"
        var row: TemplateXmlElement? = paragraph.parent
        while let current = row, current.name != Self.wName("tr") { row = current.parent }
        if let row {
            for run in fieldRuns { run.removeFromParent() }
            if start { row.addBeforeSelf(Self.createMarkerRow(marker)) } else { row.addAfterSelf(Self.createMarkerRow(marker)) }
            return
        }

        let remaining = Self.remainingText(paragraph, fieldRuns)
        if !remaining.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            report("DOCX: the native Word region '\(name)' shares its paragraph with other text; it is left unchanged.")
            return
        }
        for run in fieldRuns { run.removeFromParent() }
        let properties = paragraph.element(Self.w, "pPr")
        paragraph.replaceAllChildren([])
        if let properties { paragraph.appendChild(properties) }
        let run = TemplateXmlElement(name: Self.wName("r"))
        let text = TemplateXmlElement(name: Self.wName("t"))
        text.appendChild(TemplateXmlText(marker))
        run.appendChild(text)
        paragraph.appendChild(run)
    }

    private static func remainingText(_ paragraph: TemplateXmlElement, _ fieldRuns: [TemplateXmlElement]) -> String {
        var excluded = Set<ObjectIdentifier>()
        for element in fieldRuns {
            for text in element.descendantsAndSelf() where text.name == wName("t") { excluded.insert(ObjectIdentifier(text)) }
        }
        return paragraph.descendants(w, "t").filter { !excluded.contains(ObjectIdentifier($0)) }
            .map(\.value).joined()
    }

    private static func createMarkerRow(_ marker: String) -> TemplateXmlElement {
        let row = TemplateXmlElement(name: wName("tr"))
        let cell = TemplateXmlElement(name: wName("tc"))
        let paragraph = TemplateXmlElement(name: wName("p"))
        let run = TemplateXmlElement(name: wName("r"))
        let text = TemplateXmlElement(name: wName("t"))
        text.appendChild(TemplateXmlText(marker))
        run.appendChild(text)
        paragraph.appendChild(run)
        cell.appendChild(paragraph)
        row.appendChild(cell)
        return row
    }

    /// `MERGEFIELD TableStart:Name` / `TableEnd:Name` (the name may be quoted).
    private static func tryNativeRegion(_ instruction: String?) -> (name: String, start: Bool)? {
        guard let instruction else { return nil }
        var scanner = MergeFieldScanner(instruction)
        scanner.skipWhitespace()
        guard scanner.keyword("MERGEFIELD"), scanner.skipWhitespace() > 0 else { return nil }
        let start: Bool
        if scanner.keyword("TableStart") { start = true } else if scanner.keyword("TableEnd") { start = false } else { return nil }
        scanner.skipWhitespace()
        guard scanner.character(":") else { return nil }
        scanner.skipWhitespace()
        let name: String?
        if scanner.peek == "\"" {
            name = scanner.quoted(allowEmpty: false)
        } else {
            name = scanner.bare(stopAtQuote: false)
        }
        guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (name.trimmingCharacters(in: .whitespacesAndNewlines), start)
    }

    private func hasRegionData(_ name: String) -> Bool {
        func contains(_ groups: [String: [TemplateRegionRow]]) -> Bool {
            for (key, rows) in groups {
                if key == name { return true }
                for row in rows where contains(row.regions) { return true }
            }
            return false
        }
        return contains(regions)
    }

    // MARK: - Merge fields

    private func bindMergeFields(
        _ paragraph: TemplateXmlElement, _ bindings: [String: TemplateContent],
        _ found: inout Set<String>, _ original: Set<ObjectIdentifier>
    ) throws {
        for field in paragraph.descendants(Self.w, "fldSimple") {
            guard original.contains(ObjectIdentifier(field)) else { continue }
            var ancestor = field.parent
            var deleted = false
            while let current = ancestor {
                if current.name == Self.wName("del") || current.name == Self.wName("moveFrom") { deleted = true }
                ancestor = current.parent
            }
            if deleted { continue }
            let instruction = field.attribute(Self.w, "instr")
            if field.descendants().contains(where: { $0.name == Self.wName("fldSimple") || $0.name == Self.wName("fldChar") }) {
                if instruction?.range(of: "MERGEFIELD", options: .caseInsensitive) != nil {
                    if let nested = Self.mergeFieldName(instruction) {
                        report("DOCX: the MERGEFIELD '\(nested)' contains another field and remains unchanged.")
                    } else {
                        report("DOCX: a MERGEFIELD that contains another field remains unchanged.")
                    }
                }
                continue
            }
            guard let (name, content) = tryMergeField(instruction, bindings) else { continue }
            let baseProperties = field.descendants(Self.w, "r").first?.element(Self.w, "rPr")
            field.replaceWith(try generateInlines(content.inlines, baseRunProperties: baseProperties))
            found.insert(name)
        }

        let elements = paragraph.children.compactMap { $0 as? TemplateXmlElement }
        var i = 0
        while i < elements.count {
            defer { i += 1 }
            let begin = elements[i]
            guard original.contains(ObjectIdentifier(begin)), Self.isFieldMarker(begin, "begin") else { continue }
            var instruction = ""
            var resultProperties: TemplateXmlElement?
            var separated = false
            var depth = 0
            var end = i + 1
            while end < elements.count {
                let run = elements[end]
                if !original.contains(ObjectIdentifier(run)) { break }
                if Self.isFieldMarker(run, "begin") { depth += 1; end += 1; continue }
                if Self.isFieldMarker(run, "end") {
                    if depth == 0 { break }
                    depth -= 1; end += 1; continue
                }
                if depth > 0 { end += 1; continue }
                if Self.isFieldMarker(run, "separate") && !separated { separated = true; end += 1; continue }
                let allowed = separated ? "t" : "instrText"
                let onlyAllowed = run.children.compactMap { $0 as? TemplateXmlElement }
                    .allSatisfy { $0.name.localName == "rPr" || $0.name == Self.wName(allowed) }
                if run.name != Self.wName("r") || !onlyAllowed { break }
                if separated {
                    if resultProperties == nil { resultProperties = run.element(Self.w, "rPr") }
                } else {
                    for text in run.elements(Self.w, "instrText") { instruction += text.value }
                }
                end += 1
            }
            guard end < elements.count, original.contains(ObjectIdentifier(elements[end])),
                  Self.isFieldMarker(elements[end], "end") else { continue }
            if let (name, content) = tryMergeField(instruction, bindings) {
                for node in try generateInlines(content.inlines, baseRunProperties: resultProperties) {
                    begin.addBeforeSelf(node)
                }
                for index in i...end { elements[index].removeFromParent() }
                found.insert(name)
                i = end
            }
            // A field that was not bound stays; a nested MERGEFIELD is visited by a later iteration.
        }

        let remainingInstruction = paragraph.descendants(Self.w, "instrText")
            .filter { original.contains(ObjectIdentifier($0)) }.map(\.value).joined()
        if remainingInstruction.range(of: "MERGEFIELD", options: .caseInsensitive) != nil {
            if let remaining = Self.mergeFieldName(remainingInstruction) {
                report("DOCX: the MERGEFIELD '\(remaining)' remains unchanged because it is unbound or unsupported.")
            } else {
                report("DOCX: an unbound or unsupported MERGEFIELD remains unchanged.")
            }
        }
    }

    private static func isFieldMarker(_ run: TemplateXmlElement, _ type: String) -> Bool {
        run.name == wName("r")
            && run.children.compactMap({ $0 as? TemplateXmlElement }).filter({ $0.name.localName != "rPr" }).count == 1
            && run.element(w, "fldChar")?.attribute(w, "fldCharType") == type
    }

    private func tryMergeField(
        _ instruction: String?, _ bindings: [String: TemplateContent]
    ) -> (name: String, content: TemplateContent)? {
        guard let instruction,
              instruction.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("MERGEFIELD") else {
            return nil
        }
        guard let parsed = MergeFieldScanner.parse(instruction) else {
            if let malformed = Self.mergeFieldName(instruction) {
                report("DOCX: the MERGEFIELD '\(malformed)' is malformed or uses an unsupported switch and remains unchanged.")
            } else {
                report("DOCX: a MERGEFIELD instruction is malformed or uses an unsupported switch and remains unchanged.")
            }
            return nil
        }
        var name = parsed.name
        let matches = bindings.filter { $0.key.caseInsensitiveCompare(parsed.name) == .orderedSame }
        guard matches.count == 1, let match = matches.first, match.value.kind == .inline else {
            report("DOCX: MERGEFIELD '\(name)' has no unique inline binding and remains unchanged.")
            return nil
        }
        name = match.key
        var content = match.value
        let formats = parsed.formats.map { $0.uppercased() }
        let casing = formats.filter { Self.mergeFieldCasing.contains($0) }
        let numbers = parsed.numbers
        let hasAffix = parsed.before != nil || parsed.after != nil
        let allText = content.inlines.allSatisfy { $0 is TextRun }
        if formats.contains(where: { !Self.mergeFieldNoOps.contains($0) && !Self.mergeFieldCasing.contains($0) })
            || casing.count > 1
            || parsed.beforeCount > 1 || parsed.afterCount > 1
            || numbers.count > 1
            || (hasAffix && (!casing.isEmpty || !numbers.isEmpty))
            || (!casing.isEmpty && !numbers.isEmpty)
            || ((hasAffix || !casing.isEmpty || !numbers.isEmpty) && !allText) {
            report("DOCX: MERGEFIELD '\(name)' has unsupported formatting (\(Self.unsupportedMergeFieldFormatting(parsed, content))) and remains unchanged.")
            return nil
        }
        if numbers.count == 1 {
            let text = content.inlines.compactMap { ($0 as? TextRun)?.text }.joined()
            guard let formatted = DocxMergeNumber.tryFormat(text, numbers[0], language) else {
                report("DOCX: MERGEFIELD '\(name)' has a numeric picture '\(numbers[0])' that cannot be applied; it remains unchanged.")
                return nil
            }
            let baseRun = content.inlines.compactMap { $0 as? TextRun }.first
            content = TemplateContent.fromInline(baseRun.map {
                RunFormat.of($0).toRun(formatted, characterStyleName: $0.characterStyleName)
            } ?? TextRun(text: formatted))
        }
        if let first = casing.first {
            content = TemplateContent.fromInlines(content.inlines.map { inline in
                let run = inline as! TextRun
                let text: String
                switch first {
                case "UPPER": text = run.text.uppercased()
                case "CAPS": text = FieldCasing.caps(run.text)
                case "LOWER": text = run.text.lowercased()
                case "FIRSTCAP": text = FieldCasing.firstCap(run.text)
                default: text = run.text
                }
                return RunFormat.of(run).toRun(text, characterStyleName: run.characterStyleName)
            })
        }
        if hasAffix, content.inlines.contains(where: { !(($0 as? TextRun)?.text.isEmpty ?? true) }) {
            var inlines: [Inline] = []
            if let before = parsed.before { inlines.append(TextRun(text: before)) }
            inlines.append(contentsOf: content.inlines)
            if let after = parsed.after { inlines.append(TextRun(text: after)) }
            content = TemplateContent.fromInlines(inlines)
        }
        return (name, content)
    }

    private static func mergeFieldName(_ instruction: String?) -> String? {
        guard let instruction else { return nil }
        var text = Substring(instruction.drop(while: { $0.isWhitespace }))
        let keyword = "MERGEFIELD"
        guard text.uppercased().hasPrefix(keyword) else { return nil }
        text = text.dropFirst(keyword.count).drop(while: { $0.isWhitespace })
        guard let first = text.first else { return nil }
        if first == "\"" {
            let rest = text.dropFirst()
            guard let closing = rest.firstIndex(of: "\""), closing > rest.startIndex else { return nil }
            return String(rest[rest.startIndex..<closing])
        }
        let name = text.prefix { !$0.isWhitespace && $0 != "\\" }
        return name.isEmpty ? nil : String(name)
    }

    private static func unsupportedMergeFieldFormatting(_ match: MergeFieldScanner.Parsed, _ content: TemplateContent) -> String {
        var reasons: [String] = []
        let switches = match.formats.map { $0.uppercased() }
        var unsupported: [String] = []
        for value in switches where !mergeFieldNoOps.contains(value) && !mergeFieldCasing.contains(value) && !unsupported.contains(value) {
            unsupported.append(value)
        }
        if !unsupported.isEmpty {
            reasons.append("unsupported switch " + unsupported.map { "\\* " + $0 }.joined(separator: ", "))
        }
        let casing = switches.filter { mergeFieldCasing.contains($0) }
        if casing.count > 1 { reasons.append("conflicting casing switches") }
        let numbers = match.numbers.count
        if numbers > 1 { reasons.append("repeated \\# picture") }
        let hasAffix = match.before != nil || match.after != nil
        if match.beforeCount > 1 || match.afterCount > 1 { reasons.append("repeated \\b/\\f text") }
        if hasAffix && (!casing.isEmpty || numbers > 0) { reasons.append("\\b/\\f combined with a casing or numeric switch") }
        if !casing.isEmpty && numbers > 0 { reasons.append("a casing switch combined with a numeric picture") }
        if (hasAffix || !casing.isEmpty || numbers > 0) && !content.inlines.allSatisfy({ $0 is TextRun }) {
            reasons.append("a switch combined with formatted or non-text content")
        }
        return reasons.isEmpty ? "an unsupported combination" : reasons.joined(separator: "; ")
    }

    // MARK: - Region helpers

    private static func isRegionElement(_ element: TemplateXmlElement) -> Bool {
        element.name == wName("p") || element.name == wName("tr")
    }

    private static func regionText(_ element: TemplateXmlElement) -> [TemplateXmlText] {
        element.descendants(w, "t").filter { text in
            if element.name != wName("tr") { return true }
            var ancestor = text.parent
            while let current = ancestor, current.name != wName("tr") { ancestor = current.parent }
            return ancestor === element
        }.flatMap { $0.children.compactMap { $0 as? TemplateXmlText } }
    }

    private static func allRegionText(_ element: TemplateXmlElement) -> [TemplateXmlText] {
        element.descendants(w, "t").flatMap { $0.children.compactMap { $0 as? TemplateXmlText } }
    }

    private func unsafeToClone(_ element: TemplateXmlElement, marker: Bool) -> Bool {
        if !Self.fieldsComplete(element) { return true }
        let unsafeNames: Set<String> = ["sectPr", "pict", "object", "altChunk", "customXml", "subDoc"]
        return element.descendantsAndSelf().contains { node in
            (node.name == Self.wName("sdt") && node.element(Self.w, "sdtPr")?.element(Self.w, "dataBinding") != nil)
                || (node.name.namespace == Self.w && unsafeNames.contains(node.name.localName))
                || node.attribute(Self.xmlNamespace, "id") != nil
                || ((node.name == Self.wName("bookmarkStart") || node.name == Self.wName("bookmarkEnd")) && marker)
        }
    }

    private func bookmarksPaired(_ elements: [TemplateXmlElement]) -> Bool {
        var starts: [String: String] = [:]
        var ends = Set<String>()
        for element in elements {
            for node in element.descendantsAndSelf() {
                if node.name == Self.wName("bookmarkStart") {
                    guard let id = node.attribute(Self.w, "id"),
                          let name = node.attribute(Self.w, "name"), !name.isEmpty,
                          !duplicateBookmarkNames.contains(name.lowercased()),
                          starts[id] == nil else { return false }
                    starts[id] = name
                } else if node.name == Self.wName("bookmarkEnd") {
                    guard let id = node.attribute(Self.w, "id"), ends.insert(id).inserted else { return false }
                }
            }
        }
        return starts.count == ends.count && starts.keys.allSatisfy(ends.contains)
    }

    private static func fieldsComplete(_ element: TemplateXmlElement) -> Bool {
        var depth = 0
        for marker in element.descendantsAndSelf() where marker.name == wName("fldChar") {
            switch marker.attribute(w, "fldCharType") {
            case "begin": depth += 1
            case "end": depth -= 1
            default: break
            }
            if depth < 0 { return false }
        }
        return depth == 0
    }

    private func prepareAdditionalClone(_ clone: TemplateXmlElement) {
        do { try prepareClone(clone) } catch { pendingError = pendingError ?? error }
    }

    private func prepareClone(_ clone: TemplateXmlElement) throws {
        let word2010 = "http://schemas.microsoft.com/office/word/2010/wordml"
        for paragraph in clone.descendantsAndSelf() where paragraph.name == Self.wName("p") {
            paragraph.removeAttribute(word2010, "paraId")
            paragraph.removeAttribute(word2010, "textId")
        }
        var renamed: [String: String] = [:]
        for start in clone.descendantsAndSelf() where start.name == Self.wName("bookmarkStart") {
            guard let oldId = start.attribute(Self.w, "id"), let oldName = start.attribute(Self.w, "name") else { continue }
            let newName = try uniqueBookmarkName(oldName)
            let id = String(try context.takeBookmarkId())
            if let end = clone.descendants(Self.w, "bookmarkEnd").first(where: { $0.attribute(Self.w, "id") == oldId }) {
                end.setAttribute(Self.w, "id", id)
            }
            start.setAttribute(Self.w, "id", id)
            start.setAttribute(Self.w, "name", newName)
            renamed[oldName.lowercased()] = newName
        }
        for link in clone.descendantsAndSelf() where link.name == Self.wName("hyperlink") {
            if let anchor = link.attribute(Self.w, "anchor"), let name = renamed[anchor.lowercased()] {
                link.setAttribute(Self.w, "anchor", name)
            }
        }
        for node in clone.descendantsAndSelf()
        where (node.name.namespace == DocxConstants.drawingWordprocessingNamespace && node.name.localName == "docPr") || node.name.localName == "cNvPr" {
            node.setAttribute("", "id", String(context.takeDrawingId()))
        }
        for control in clone.descendantsAndSelf() where control.name == Self.wName("sdt") {
            if let id = control.element(Self.w, "sdtPr")?.element(Self.w, "id") {
                id.setAttribute(Self.w, "val", String(try context.takeSdtId()))
            }
        }
        for revision in clone.descendantsAndSelf() where revision.name.namespace == Self.w
            && (["ins", "del", "moveFrom", "moveTo"].contains(revision.name.localName) || revision.name.localName.hasSuffix("Change")) {
            if revision.attribute(Self.w, "id") != nil {
                revision.setAttribute(Self.w, "id", String(try context.takeRevisionId()))
            }
        }
        for reference in clone.descendantsAndSelf()
        where reference.name == Self.wName("footnoteReference") || reference.name == Self.wName("endnoteReference") {
            let endnote = reference.name == Self.wName("endnoteReference")
            guard let id = reference.attribute(Self.w, "id"), let sourceId = Int(id) else { continue }
            if !(endnote ? safeEndnoteIds : safeFootnoteIds).contains(sourceId) {
                report("DOCX: the note '\(sourceId)' in a repeated region contains content that cannot be duplicated; the reference remains shared.")
                continue
            }
            let newId = endnote ? try context.takeEndnoteId() : try context.takeFootnoteId()
            reference.setAttribute(Self.w, "id", String(newId))
            noteClones.append((endnote, sourceId, newId))
        }

        var commentIds: [Int: Int] = [:]
        for node in clone.descendants() where node.name == Self.wName("commentReference")
            || node.name == Self.wName("commentRangeStart") || node.name == Self.wName("commentRangeEnd") {
            guard let id = node.attribute(Self.w, "id"), let sourceId = Int(id) else { continue }
            if !safeCommentIds.contains(sourceId) {
                report("DOCX: the comment '\(sourceId)' in a repeated region cannot be duplicated; it remains shared.")
                continue
            }
            let newId: Int
            if let existing = commentIds[sourceId] {
                newId = existing
            } else {
                newId = try context.takeCommentId()
                commentIds[sourceId] = newId
                commentClones.append((sourceId, newId))
            }
            node.setAttribute(Self.w, "id", String(newId))
        }
    }

    private func uniqueBookmarkName(_ original: String) throws -> String {
        var number = bookmarkSuffixes[original.lowercased()] ?? 2
        while number < Int.max {
            let suffix = "_" + String(number)
            number += 1
            let characters = Array(original)
            let length = min(characters.count, 40 - suffix.count)
            let candidate = String(characters[..<max(0, length)]) + suffix
            if length > 0, bookmarkNames.insert(candidate.lowercased()).inserted {
                bookmarkSuffixes[original.lowercased()] = number
                return candidate
            }
        }
        throw RegletError.validation("DOCX: no bookmark name is available.")
    }

    // MARK: - Placeholders

    private static func joinSplitPlaceholders(_ body: TemplateXmlElement) {
        for paragraph in body.descendants(w, "p") {
            let nodes = paragraph.descendants(w, "t")
            guard nodes.count >= 2 else { continue }

            var values = nodes.map { $0.value }
            guard TemplatePlaceholders.joinSplitPlaceholders(&values) else { continue }

            for index in 0..<nodes.count where nodes[index].value != values[index] {
                nodes[index].value = values[index]
                nodes[index].setAttribute(xmlSpace, "preserve")
            }
        }
    }

    /// Repeats the table row containing a row-repeat placeholder (AB03).
    private func expandRepeats(_ body: TemplateXmlElement) throws {
        for placeholder in repeats.keys.sorted() {
            let rows = repeats[placeholder]!
            let marker = try DocumentTemplate.marker(placeholder)
            for row in body.descendants(Self.w, "tr") {
                if TemplateRegionExpander.containsProtected(row) { continue }
                let own = row.descendants(Self.w, "t").contains { text in
                    var ancestor = text.parent
                    while let current = ancestor, current.name != Self.wName("tr") { ancestor = current.parent }
                    return ancestor === row && text.value.contains(marker)
                }
                guard own else { continue }

                if rows.count > 1 && (unsafeToClone(row, marker: false) || !bookmarksPaired([row])) {
                    report("DOCX: repeated row '\(placeholder)' contains content that cannot safely be duplicated; it is left unchanged.")
                    TemplateRegionExpander.protect(row)
                    continue
                }

                let clones = try rows.map { try cloneRow(row, marker, $0) }
                for clone in clones.dropFirst() { try prepareClone(clone) }
                row.replaceWith(clones)
            }
        }
    }

    private func cloneRow(
        _ row: TemplateXmlElement, _ marker: String, _ data: [String: String?]
    ) throws -> TemplateXmlElement {
        try budget.charge(TemplateTextBudget.sizeOf(row))
        let clone = row.clone()
        for text in clone.descendants(Self.w, "t") {
            let before = literalValues.restoredLength(text.value)
            text.value = TemplatePlaceholders.replaceFields(text.value, marker, data) { [unowned self] in protectValue($0) }
            try throwPending()
            try budget.charge(max(0, literalValues.restoredLength(text.value) - before))
            text.setAttribute(Self.xmlSpace, "preserve")
        }
        return clone
    }

    /// Appends blocks at the end of the body (before the closing `w:sectPr`).
    func append(_ document: TemplateXmlElement, _ blocks: [Block]) throws {
        guard !blocks.isEmpty else { return }
        let body = try Self.body(document)
        let generated = try generateBlocks(blocks, baseParagraphProperties: nil, baseRunProperties: nil)
        guard !generated.isEmpty else { return }

        if let sectionProperties = body.elements(Self.w, "sectPr").last {
            for element in generated {
                sectionProperties.addBeforeSelf(element)
            }
        } else {
            for element in generated { body.appendChild(element) }
        }
    }

    private static func body(_ document: TemplateXmlElement) throws -> TemplateXmlElement {
        guard let body = document.element(w, "body") else {
            throw RegletError.validation("The DOCX template contains no w:body.")
        }
        return body
    }

    /// Binds the placeholders of a paragraph.
    private func bindParagraph(
        _ paragraph: TemplateXmlElement,
        _ bindings: [String: TemplateContent],
        _ found: inout Set<String>
    ) throws {
        let textNodes = paragraph.descendants(Self.w, "t")
        guard !textNodes.isEmpty else { return }

        let cuts = TemplateTextCuts(textNodes.map { $0.value })
        let text = textNodes.map { $0.value }.joined()
        reportUnsetConditions(text)
        let resolved = TemplatePlaceholders.resolve(text, conditions: conditions)
        guard !resolved.deletions.isEmpty || !resolved.placeholders.isEmpty else { return }

        // whole-paragraph placeholder: exactly one placeholder and otherwise only whitespace.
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

        // Inline and conditional deletions from right to left so offsets stay valid.
        var operations: [(start: Int, end: Int, name: String?)] = []
        for deletion in resolved.deletions { operations.append((deletion.start, deletion.end, nil)) }
        for match in resolved.placeholders { operations.append((match.start, match.end, match.name)) }
        operations.sort { $0.start > $1.start }

        for operation in operations {
            guard let name = operation.name else {
                try replaceInline(textNodes, cuts, operation.start, operation.end, [])
                continue
            }
            guard let content = bindings[name] else {
                report("DOCX: placeholder '{{\(name)}}' is unbound and remains.")
                continue
            }
            if content.kind == .block {
                report("DOCX: placeholder '{{\(name)}}' shares a paragraph with other text; block content is omitted.")
                continue
            }
            try replaceInline(textNodes, cuts, operation.start, operation.end, content.inlines)
            found.insert(name)
        }

        cuts.apply { index, value in
            textNodes[index].value = value
            if Self.needsSpacePreservation(value) {
                textNodes[index].setAttribute(Self.xmlSpace, "preserve") // a cut can leave a space at the end
            }
        }
    }

    private func replaceParagraph(_ paragraph: TemplateXmlElement, _ blocks: [Block]) throws {
        let paragraphProperties = paragraph.element(Self.w, "pPr")
        let runProperties = paragraph.descendants(Self.w, "r").first?.element(Self.w, "rPr")
        let generated = try generateBlocks(
            blocks, baseParagraphProperties: paragraphProperties, baseRunProperties: runProperties)

        // A paragraph with a section break (pPr/sectPr) is preserved; content goes before it.
        if paragraphProperties?.element(Self.w, "sectPr") != nil {
            for element in generated {
                element.removeFromParent()
                paragraph.addBeforeSelf(element)
            }
            for textNode in paragraph.descendants(Self.w, "t") { textNode.value = "" }
            report("DOCX: a section break in the template paragraph is preserved; the content is placed before it.")
            return
        }

        guard let parent = paragraph.parent else {
            throw RegletError.validation("DOCX: placeholder paragraph without a parent element.")
        }

        for element in generated {
            element.removeFromParent()
            paragraph.addBeforeSelf(element)
        }

        // A table cell must end with a paragraph.
        if parent.name == Self.wName("tc"), generated.last?.name != Self.wName("p") {
            paragraph.addBeforeSelf(TemplateXmlElement(name: Self.wName("p")))
        }

        paragraph.removeFromParent()
    }

    private func replaceInline(
        _ textNodes: [TemplateXmlElement],
        _ cuts: TemplateTextCuts,
        _ start: Int,
        _ end: Int,
        _ inlines: [Inline]
    ) throws {
        let (first, _, suffix) = cuts.cut(start, end)
        let anchorRun = textNodes[first].parent
        let baseRunProperties = anchorRun?.element(Self.w, "rPr")

        var insertAfter: TemplateXmlNode = anchorRun ?? textNodes[first]
        for run in try generateInlines(inlines, baseRunProperties: baseRunProperties) {
            run.removeFromParent()
            insertAfter.addAfterSelf(run)
            insertAfter = run
        }

        if !suffix.isEmpty {
            insertAfter.addAfterSelf(Self.createTextRun(baseRunProperties, suffix))
        }
    }

    private func generateInlines(
        _ inlines: [Inline], baseRunProperties: TemplateXmlElement?
    ) throws -> [TemplateXmlNode] {
        let nodes = try XmlFragment.write(
            { writer in
                for inline in inlines {
                    try DocxContentWriter.writeInline(writer, inline, self.context)
                }
            }, namespaces: Self.fragmentNamespaces)
        let fragment = TemplateXmlElement.from(nodes).compactMap { $0 as? TemplateXmlElement }
        try budget.charge(fragment.reduce(0) { $0 + TemplateTextBudget.sizeOf($1) })

        for run in fragment where run.name == Self.wName("r") {
            Self.mergeProperties(run, baseRunProperties, Self.runPropertyOrder, "rPr", addFirst: true)
        }
        return fragment
    }

    private func generateBlocks(
        _ blocks: [Block],
        baseParagraphProperties: TemplateXmlElement?,
        baseRunProperties: TemplateXmlElement?
    ) throws -> [TemplateXmlElement] {
        let nodes = try XmlFragment.write(
            { writer in
                for block in blocks {
                    try DocxContentWriter.writeBlock(
                        writer, block, availableWidth: self.contentWidth, self.context)
                }
            }, namespaces: Self.fragmentNamespaces)
        let fragment = TemplateXmlElement.from(nodes).compactMap { $0 as? TemplateXmlElement }
        try budget.charge(fragment.reduce(0) { $0 + TemplateTextBudget.sizeOf($1) })

        for element in fragment where element.name == Self.wName("p") {
            Self.mergeProperties(element, baseParagraphProperties, Self.paragraphPropertyOrder, "pPr", addFirst: true)
            if let baseRunProperties {
                for run in element.elements(Self.w, "r") {
                    Self.mergeProperties(run, baseRunProperties, Self.runPropertyOrder, "rPr", addFirst: true)
                }
            }
            // table cells do not inherit the template's paragraph style; only the border remains.
        }
        return fragment
    }

    // MARK: - Conditions

    private func expandBlockConditions(_ container: TemplateXmlElement) {
        _ = TemplateBlockConditions.apply(
            container.children.compactMap { $0 as? TemplateXmlElement },
            textOf: Self.textOf,
            isMarker: { $0.name == Self.wName("p") },
            visit: { [unowned self] element, text in
                if element.name == Self.wName("tbl") {
                    expandBlockConditionsInTable(element)
                } else if element.name == Self.wName("p"), text == "{{EndIf}}" {
                    report("DOCX: {{EndIf}} without a matching {{If}} is ignored.")
                }
                return false
            },
            unclosed: { [unowned self] in reportUnclosedCondition($0) },
            keep: { [unowned self] in conditionValue($0) },
            mustStay: { [unowned self] in keepSectionBreak($0) })
    }

    private func expandBlockConditionsInTable(_ table: TemplateXmlElement) {
        _ = TemplateBlockConditions.apply(
            table.elements(Self.w, "tr"),
            textOf: Self.textOf,
            isMarker: { _ in true },
            visit: { [unowned self] row, _ in
                for cell in row.elements(Self.w, "tc") { expandBlockConditions(cell) }
                return false
            },
            unclosed: { [unowned self] in reportUnclosedCondition($0) },
            keep: { [unowned self] in conditionValue($0) })
    }

    private func keepSectionBreak(_ element: TemplateXmlElement) -> Bool {
        guard element.element(Self.w, "pPr")?.element(Self.w, "sectPr") != nil else { return false }
        for node in element.children {
            if let item = node as? TemplateXmlElement, item.name == Self.wName("pPr") { continue }
            node.removeFromParent()
        }
        report("DOCX: a section break inside a removed condition is kept.")
        return true
    }

    private func removeEmptyTablesAndCloseCells(_ body: TemplateXmlElement) {
        let empty = body.descendants(Self.w, "tbl").filter { $0.descendants(Self.w, "tr").isEmpty }
        if !empty.isEmpty {
            TemplateBlockConditions.remove(empty)
            report("DOCX: a table without rows after binding is removed.")
        }

        for cell in body.descendants(Self.w, "tc") {
            let last = cell.children.compactMap { $0 as? TemplateXmlElement }.last?.name
            if last != Self.wName("p") && last != Self.wName("sdt") {
                cell.appendChild(TemplateXmlElement(name: Self.wName("p")))
            }
        }
    }

    private func reportUnclosedCondition(_ condition: String) {
        report("DOCX: condition '{{If:\(condition)}}' is not closed; the marker is ignored.")
    }

    private func conditionValue(_ condition: String) -> Bool {
        if let value = conditions[condition] { return value }
        if reported.insert("condition:" + condition).inserted {
            report("DOCX: condition '{{If:\(condition)}}' is not set; false is used.")
        }
        return false
    }

    private static func textOf(_ element: TemplateXmlElement) -> String {
        element.descendants(w, "t").map(\.value).joined()
    }

    private func reportUnsetConditions(_ text: String) {
        for (_, _, name) in TemplatePlaceholders.find(text) {
            guard name.hasPrefix("If:") || name.hasPrefix("If ") else { continue }
            let condition = String(name.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !condition.isEmpty, conditions[condition] == nil, reported.insert("condition:" + condition).inserted {
                report("DOCX: condition '{{If:\(condition)}}' is not set; false is used.")
            }
        }
    }

    private static func createTextRun(
        _ baseRunProperties: TemplateXmlElement?, _ text: String
    ) -> TemplateXmlElement {
        let run = TemplateXmlElement(name: XmlName(namespace: w, localName: "r", prefix: "w"))
        if let baseRunProperties {
            run.appendChild(baseRunProperties.clone())
        }
        let textElement = TemplateXmlElement(name: XmlName(namespace: w, localName: "t", prefix: "w"))
        textElement.appendChild(TemplateXmlText(text))
        if needsSpacePreservation(text) {
            textElement.setAttribute(
                XmlName(namespace: xmlNamespace, localName: "space", prefix: "xml"), "preserve")
        }
        run.appendChild(textElement)
        return run
    }

    private static func needsSpacePreservation(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        if text.first?.isWhitespace == true || text.last?.isWhitespace == true { return true }
        return text.contains { $0 == "\t" || $0 == "\n" || $0 == "\r" }
    }

    /// Merges a property group (`pPr`/`rPr`): the base supplies missing
    /// properties, the generated content wins, and the schema order holds.
    private static func mergeProperties(
        _ element: TemplateXmlElement,
        _ baseProperties: TemplateXmlElement?,
        _ order: [String],
        _ containerName: String,
        addFirst: Bool
    ) {
        guard let baseProperties else { return }

        let container: TemplateXmlElement
        if let existing = element.element(w, containerName) {
            container = existing
        } else {
            container = TemplateXmlElement(name: XmlName(namespace: w, localName: containerName, prefix: "w"))
            if addFirst {
                element.insertChild(container, at: 0)
            } else {
                element.appendChild(container)
            }
        }

        for property in baseProperties.children {
            guard let propertyElement = property as? TemplateXmlElement else { continue }
            if !container.elements(propertyElement.name.namespace, propertyElement.name.localName).isEmpty {
                continue
            }
            container.appendChild(propertyElement.clone())
        }

        // A stable sort (like .NET's OrderBy) keeps the relative order of
        // properties that are equal by schema rank (unknown elements).
        let ordered = container.children.enumerated().sorted { lhs, rhs in
            let left = orderOf(order, (lhs.element as? TemplateXmlElement)?.name.localName ?? "")
            let right = orderOf(order, (rhs.element as? TemplateXmlElement)?.name.localName ?? "")
            return left == right ? lhs.offset < rhs.offset : left < right
        }.map { $0.element }
        container.replaceAllChildren(ordered)
    }

    private static func orderOf(_ order: [String], _ localName: String) -> Int {
        order.firstIndex(of: localName) ?? Int.max
    }

    private func report(_ message: String) {
        guard reported.insert(message).inserted else { return }
        do { try handler.report(message) } catch { pendingError = pendingError ?? error }
    }
}

/// Reads a `MERGEFIELD` instruction: `MERGEFIELD name` followed by the switches `\* format`,
/// `\b text`, `\f text`, `\# picture` and the flags `\v`, `\h`.
struct MergeFieldScanner {
    struct Parsed {
        var name = ""
        var formats: [String] = []
        var beforeValues: [String] = []
        var afterValues: [String] = []
        var numbers: [String] = []
        /// The text of the last `\b` / `\f` switch.
        var before: String? { beforeValues.last }
        var after: String? { afterValues.last }
        var beforeCount: Int { beforeValues.count }
        var afterCount: Int { afterValues.count }
    }

    private let characters: [Character]
    private var position = 0

    init(_ text: String) { characters = Array(text) }

    var peek: Character? { position < characters.count ? characters[position] : nil }

    @discardableResult
    mutating func skipWhitespace() -> Int {
        let start = position
        while let character = peek, character.isWhitespace { position += 1 }
        return position - start
    }

    mutating func keyword(_ word: String) -> Bool {
        let letters = Array(word)
        guard position + letters.count <= characters.count,
              String(characters[position..<(position + letters.count)]).caseInsensitiveCompare(word) == .orderedSame else { return false }
        position += letters.count
        return true
    }

    mutating func character(_ expected: Character) -> Bool {
        guard peek == expected else { return false }
        position += 1
        return true
    }

    /// `"..."` without a quote inside.
    mutating func quoted(allowEmpty: Bool) -> String? {
        guard peek == "\"" else { return nil }
        guard let close = characters[(position + 1)...].firstIndex(of: "\"") else { return nil }
        let value = String(characters[(position + 1)..<close])
        if value.isEmpty && !allowEmpty { return nil }
        position = close + 1
        return value
    }

    mutating func bare(stopAtQuote: Bool) -> String? {
        let start = position
        while let character = peek, !character.isWhitespace, character != "\\", !(stopAtQuote && character == "\"") {
            position += 1
        }
        return position > start ? String(characters[start..<position]) : nil
    }

    private mutating func value() -> String? {
        skipWhitespace()
        if peek == "\"" { return quoted(allowEmpty: true) }
        return bare(stopAtQuote: true)
    }

    static func parse(_ instruction: String) -> Parsed? {
        var scanner = MergeFieldScanner(instruction)
        var parsed = Parsed()
        scanner.skipWhitespace()
        guard scanner.keyword("MERGEFIELD"), scanner.skipWhitespace() > 0 else { return nil }
        if scanner.peek == "\"" {
            guard let name = scanner.quoted(allowEmpty: false) else { return nil }
            parsed.name = name
        } else {
            guard let name = scanner.bare(stopAtQuote: false) else { return nil }
            parsed.name = name
        }
        while true {
            let spaces = scanner.skipWhitespace()
            if scanner.peek == nil { return parsed }
            guard spaces > 0, scanner.character("\\"), let switchCharacter = scanner.peek else { return nil }
            scanner.position += 1
            switch switchCharacter {
            case "*":
                guard scanner.skipWhitespace() > 0 else { return nil }
                var letters = ""
                while let character = scanner.peek, character.isASCII, character.isLetter {
                    letters.append(character)
                    scanner.position += 1
                }
                guard !letters.isEmpty else { return nil }
                parsed.formats.append(letters)
            case "b", "B":
                guard let value = scanner.value() else { return nil }
                parsed.beforeValues.append(value)
            case "f", "F":
                guard let value = scanner.value() else { return nil }
                parsed.afterValues.append(value)
            case "#":
                guard let value = scanner.value() else { return nil }
                parsed.numbers.append(value)
            case "v", "V", "h", "H":
                break
            default:
                return nil
            }
        }
    }
}
