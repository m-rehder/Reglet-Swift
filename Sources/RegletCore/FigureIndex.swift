import Foundation

/// A list of the captions of one label, for example "Figure" or "Table" (a table of figures). A
/// caption is a paragraph with a `SEQ` field of the label (`Field`, for example
/// `SEQ Figure \* ARABIC`); its text is the entry. DOCX writes a `TOC \c` field and ODT an
/// illustration or table index, so the application fills in the page numbers; PDF renders the
/// entries with page numbers and links.
public final class TableOfFigures: Block {
    /// Optional title above the entries.
    public let title: String?
    /// The label of the captions that are listed (default "Figure").
    public let label: String

    /// Creates a table of figures.
    /// - Throws: `RegletError.invalidArgument` if the label is empty or contains a quotation
    ///   mark, a backslash or a control character.
    public init(title: String? = nil, label: String = "Figure") throws {
        guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The label must not be empty.")
        }
        if label.contains(where: { $0 == "\"" || $0 == "\\" || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }) {
            throw RegletError.invalidArgument("The label must not contain a quotation mark, a backslash or a control character.")
        }
        self.title = title
        self.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// An alphabetical index of the `IndexEntry` marks of the document. DOCX writes an `INDEX` field
/// and ODT an alphabetical index, so the application fills in the page numbers; PDF renders the
/// sorted entries with page numbers and links.
public final class AlphabeticalIndex: Block {
    /// Optional title above the entries.
    public let title: String?

    public init(title: String? = nil) {
        self.title = title
    }
}

/// A zero-width mark for an entry of the `AlphabeticalIndex` at this position of the text. DOCX
/// writes an `XE` field, ODT an alphabetical index mark; PDF records the page.
public final class IndexEntry: Inline {
    /// The entry; the main entry when `subText` is set.
    public let text: String
    /// The entry below the main entry, or nil.
    public let subText: String?

    /// Creates an index entry, optionally below a main entry.
    /// - Throws: `RegletError.invalidArgument` if a text is empty or contains a control character.
    public init(text: String, subText: String? = nil) throws {
        try IndexEntry.check(text)
        if let subText { try IndexEntry.check(subText) }
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.subText = subText?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func check(_ value: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("An index entry must not be empty.")
        }
        if value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            throw RegletError.invalidArgument("An index entry must not contain a control character.")
        }
    }
}

/// Finds the captions of a `TableOfFigures` and the marks of an `AlphabeticalIndex`.
package enum FigureIndexScan {
    /// A caption paragraph: its label, its text and the paragraph itself.
    package struct Caption {
        package let label: String
        package let text: String
        package let paragraph: Paragraph
        package let sequence: Field
    }

    /// An index entry: the text and the optional sub text.
    package struct Entry: Hashable {
        package let text: String
        package let subText: String?

        package init(text: String, subText: String?) {
            self.text = text
            self.subText = subText
        }
    }

    /// The label of the first `SEQ` field of a paragraph, or nil for another paragraph.
    package static func labelOf(_ paragraph: Paragraph) -> String? { sequenceOf(paragraph)?.label }

    /// The first `SEQ` field of a paragraph with its label, or nil.
    package static func sequenceOf(_ paragraph: Paragraph) -> (field: Field, label: String)? {
        for case let field as Field in paragraph.inlines {
            let parts = field.instruction.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if parts.count >= 2, parts[0].caseInsensitiveCompare("SEQ") == .orderedSame, !parts[1].hasPrefix("\\") {
                return (field, parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
            }
        }
        return nil
    }

    /// The text of a caption: the runs and the results of its fields.
    package static func captionText(_ paragraph: Paragraph) -> String {
        var text = ""
        append(&text, paragraph.inlines)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The captions of one label in document order, also inside lists and table cells.
    package static func captions(_ document: PortableDocument, label: String) -> [Caption] {
        captions(document.sections.map(\.blocks), label: label)
    }

    /// The captions of one label in several block groups.
    package static func captions(_ groups: [[Block]], label: String) -> [Caption] {
        var result: [Caption] = []
        for blocks in groups {
            walk(blocks, paragraph: { paragraph in
                if let found = sequenceOf(paragraph), found.label.caseInsensitiveCompare(label) == .orderedSame {
                    let text = captionText(paragraph)
                    if !text.isEmpty {
                        result.append(Caption(label: found.label, text: text, paragraph: paragraph, sequence: found.field))
                    }
                }
            })
        }
        return result
    }

    /// The distinct index entries (main entry and sub entry) in index order.
    package static func entries(_ document: PortableDocument) -> [Entry] {
        entries(document.sections.map(\.blocks))
    }

    /// The distinct index entries of several block groups in index order.
    package static func entries(_ groups: [[Block]]) -> [Entry] {
        var found = Set<Entry>()
        for blocks in groups {
            walk(blocks, paragraph: { collect($0.inlines, &found) }, heading: { collect($0.inlines, &found) })
        }
        return found.sorted { left, right in
            let keys = [(sortKey(left.text), sortKey(right.text)),
                        (left.subText.map(sortKey) ?? "", right.subText.map(sortKey) ?? ""),
                        (left.text, right.text), (left.subText ?? "", right.subText ?? "")]
            for (a, b) in keys where a != b { return ordinalLess(a, b) }
            return (left.subText == nil) && right.subText != nil
        }
    }

    /// The labels of all captions in the blocks.
    package static func captionLabels(_ blocks: [Block]) -> [String] {
        var labels: [String] = []
        walk(blocks, paragraph: { if let label = labelOf($0) { labels.append(label) } })
        return labels
    }

    /// All index marks of the body in document order (a repeated entry appears each time).
    package static func marks(_ document: PortableDocument) -> [IndexEntry] {
        var marks: [IndexEntry] = []
        func gather(_ inlines: [Inline]) {
            for inline in inlines {
                if let entry = inline as? IndexEntry { marks.append(entry) }
                else if let link = inline as? Hyperlink { gather(link.inlines) }
            }
        }
        for section in document.sections {
            walk(section.blocks, paragraph: { gather($0.inlines) }, heading: { gather($0.inlines) })
        }
        return marks
    }

    /// Whether the document has a block that needs the scan (a table of figures or an index).
    package static func hasListBlock(_ document: PortableDocument) -> Bool {
        var found = false
        for section in document.sections {
            walkBlocks(section.blocks) { found = found || $0 is TableOfFigures || $0 is AlphabeticalIndex }
        }
        return found
    }

    /// The sort key of an entry: without accents and case, so "Ärger" sorts with "A".
    package static func sortKey(_ text: String) -> String {
        var key = String.UnicodeScalarView()
        for scalar in text.decomposedStringWithCanonicalMapping.unicodeScalars
        where scalar.properties.generalCategory != .nonspacingMark {
            // Like char.ToUpperInvariant: a single character maps to a single character.
            let upper = scalar.properties.uppercaseMapping.unicodeScalars
            key.append(upper.count == 1 ? upper.first! : scalar)
        }
        return String(key)
    }

    /// The letter under which an entry is listed ("#" for a digit or a symbol).
    package static func groupOf(_ text: String) -> String {
        let key = sortKey(text)
        if let first = key.first, first.isLetter { return String(first) }
        return "#"
    }

    /// Ordinal comparison of UTF-16 code units, like .NET `StringComparer.Ordinal`.
    package static func ordinalLess(_ a: String, _ b: String) -> Bool {
        a.utf16.lexicographicallyPrecedes(b.utf16)
    }

    private static func collect(_ inlines: [Inline], _ entries: inout Set<Entry>) {
        for inline in inlines {
            if let entry = inline as? IndexEntry { entries.insert(Entry(text: entry.text, subText: entry.subText)) }
            else if let link = inline as? Hyperlink { collect(link.inlines, &entries) }
        }
    }

    private static func append(_ text: inout String, _ inlines: [Inline]) {
        for inline in inlines {
            switch inline {
            case let run as TextRun where run.hidden != true: text += run.text
            case let field as Field: text += field.result ?? ""
            case let link as Hyperlink: append(&text, link.inlines)
            default: break
            }
        }
    }

    private static func walk(_ blocks: [Block], paragraph: (Paragraph) -> Void, heading: ((Heading) -> Void)? = nil) {
        walkBlocks(blocks) { block in
            if let item = block as? Paragraph { paragraph(item) }
            else if let title = block as? Heading { heading?(title) }
        }
    }

    private static func walkBlocks(_ blocks: [Block], _ visit: (Block) -> Void) {
        for block in blocks {
            visit(block)
            if let list = block as? ListBlock {
                for item in list.items { walkBlocks(item.blocks, visit) }
            } else if let table = block as? TableBlock {
                for row in table.rows { for cell in row.cells { walkBlocks(cell.blocks, visit) } }
            }
        }
    }
}
