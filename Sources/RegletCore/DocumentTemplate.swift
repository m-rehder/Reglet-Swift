import Foundation
/// A template for DOCX and ODT: an existing file whose named placeholders
/// `{{Name}}` are bound with format-neutral content when writing. The writers
/// adopt the template unchanged and patch a copy, so that styles and layout
/// are preserved.
///
/// The template is the immutable byte snapshot of an existing file; it is not
/// read into the document model. Placeholder names are compared ordinally and
/// thus case-sensitively.
public final class DocumentTemplate: @unchecked Sendable {
    /// Opening identifier of a placeholder (`{{`).
    public static let openingDelimiter = "{{"
    /// Closing identifier of a placeholder (`}}`).
    public static let closingDelimiter = "}}"

    /// The template bytes as a defensive copy.
    public let data: [UInt8]
    /// The template bytes without a copy for the writers. The bytes remain
    /// immutable.
    package let rawData: [UInt8]
    /// The name of the placeholder that receives the document's blocks; nil
    /// means the blocks are appended at the end of the template content.
    public let bodyPlaceholder: String?
    /// The bound placeholders (name → content).
    public let placeholders: [String: TemplateContent]
    /// The conditions of the `{{If Name}}` regions.
    public let conditions: [String: Bool]
    /// The row repetitions: placeholder → data rows.
    public let repeats: [String: [[String: String?]]]
    /// The declared types of the placeholders.
    public let placeholderTypes: [String: TemplatePlaceholderType]
    /// The region repetitions with flat data rows (`{{Repeat:Name}}` … `{{EndRepeat}}`).
    public let regionRepeats: [String: [[String: String?]]]
    /// The region repetitions with nested regions.
    public let nestedRegionRepeats: [String: [TemplateRegionRow]]

    private init(
        data: [UInt8],
        placeholders: [String: TemplateContent],
        bodyPlaceholder: String?,
        conditions: [String: Bool],
        repeats: [String: [[String: String?]]],
        types: [String: TemplatePlaceholderType] = [:],
        regions: [String: [[String: String?]]] = [:],
        nestedRegions: [String: [TemplateRegionRow]] = [:]
    ) {
        self.data = data
        self.rawData = data
        self.placeholders = placeholders
        self.bodyPlaceholder = bodyPlaceholder
        self.conditions = conditions
        self.repeats = repeats
        self.placeholderTypes = types
        self.regionRepeats = regions
        self.nestedRegionRepeats = nestedRegions
    }

    private func copy(
        placeholders: [String: TemplateContent]? = nil,
        bodyPlaceholder: String?? = nil,
        conditions: [String: Bool]? = nil,
        repeats: [String: [[String: String?]]]? = nil,
        types: [String: TemplatePlaceholderType]? = nil,
        regions: [String: [[String: String?]]]? = nil,
        nestedRegions: [String: [TemplateRegionRow]]? = nil
    ) -> DocumentTemplate {
        DocumentTemplate(
            data: rawData, placeholders: placeholders ?? self.placeholders,
            bodyPlaceholder: bodyPlaceholder ?? self.bodyPlaceholder,
            conditions: conditions ?? self.conditions, repeats: repeats ?? self.repeats,
            types: types ?? placeholderTypes, regions: regions ?? regionRepeats,
            nestedRegions: nestedRegions ?? nestedRegionRepeats)
    }

    /// Creates a template from the bytes of an existing DOCX or ODT file.
    /// - Throws: `RegletError.invalidArgument` if the bytes are empty.
    public static func fromBytes(_ data: [UInt8]) throws -> DocumentTemplate {
        guard !data.isEmpty else {
            throw RegletError.invalidArgument("Template data must not be empty.")
        }
        return DocumentTemplate(
            data: data, placeholders: [:], bodyPlaceholder: nil,
            conditions: [:], repeats: [:])
    }

    /// Declares the type of a placeholder; a bound value (and the values of the repeated rows) must
    /// match it.
    public func declare(_ name: String, _ type: TemplatePlaceholderType) throws -> DocumentTemplate {
        let name = try Self.validateName(name)
        if name == bodyPlaceholder {
            throw RegletError.invalidArgument("A body placeholder cannot have a declared type.")
        }
        if let content = placeholders[name] { try Self.validateContent(name, type, content) }
        let single = [name: type]
        try Self.validateRows(Array(repeats.values.joined()) + Array(regionRepeats.values.joined()), single)
        try Self.validateNestedRows(Array(nestedRegionRepeats.values.joined()), single)
        var types = placeholderTypes
        types[name] = type
        return copy(types: types)
    }

    /// Sets the condition of an `{{If Name}}…{{EndIf}}` region. A region whose
    /// condition is false (or absent) is removed when writing.
    public func condition(_ name: String, _ value: Bool) throws -> DocumentTemplate {
        var conditions = self.conditions
        conditions[try Self.validateName(name)] = value
        return copy(conditions: conditions)
    }

    /// Repeats the table row that contains `name` once per data row.
    public func repeatRows(_ name: String, _ rows: [[String: String?]]) throws -> DocumentTemplate {
        try Self.validateRows(rows, placeholderTypes)
        var repeats = self.repeats
        repeats[try Self.validateName(name)] = rows
        return copy(repeats: repeats)
    }

    /// Repeats the region between `{{Repeat:Name}}` and `{{EndRepeat}}` once per data row.
    public func repeatRegion(_ name: String, _ rows: [[String: String?]]) throws -> DocumentTemplate {
        let name = try Self.validateName(name)
        try Self.validateRows(rows, placeholderTypes)
        var regions = regionRepeats
        regions[name] = rows
        var nested = nestedRegionRepeats
        nested[name] = nil
        return copy(regions: regions, nestedRegions: nested)
    }

    /// Repeats a region whose rows carry nested regions.
    public func repeatNestedRegion(_ name: String, _ rows: [TemplateRegionRow]) throws -> DocumentTemplate {
        let name = try Self.validateName(name)
        try Self.validateNestedRows(rows, placeholderTypes)
        var nested = nestedRegionRepeats
        nested[name] = rows
        var regions = regionRepeats
        regions[name] = nil
        return copy(regions: regions, nestedRegions: nested)
    }

    /// All region data as rows (flat regions are converted).
    package func regionData() -> [String: [TemplateRegionRow]] {
        var result = nestedRegionRepeats
        for (name, rows) in regionRepeats {
            result[name] = rows.compactMap { try? TemplateRegionRow($0) }
        }
        return result
    }

    /// Checks the values of the repeated rows against the declared types.
    package func validateTypes() throws {
        try Self.validateRows(Array(repeats.values.joined()) + Array(regionRepeats.values.joined()), placeholderTypes)
        try Self.validateNestedRows(Array(nestedRegionRepeats.values.joined()), placeholderTypes)
    }

    private static func validateNestedRows(
        _ rows: [TemplateRegionRow], _ types: [String: TemplatePlaceholderType]
    ) throws {
        if types.isEmpty { return }
        for row in rows {
            try validateRows([row.values], types)
            try validateNestedRows(Array(row.regions.values.joined()), types)
        }
    }

    private static func validateRows(
        _ rows: [[String: String?]], _ types: [String: TemplatePlaceholderType]
    ) throws {
        if types.isEmpty { return }
        for row in rows {
            for (name, type) in types {
                if let entry = row[name], let value = entry {
                    try validateContent(name, type, TemplateContent.fromInline(TextRun(text: value)))
                }
            }
        }
    }

    private static func validateContent(
        _ name: String, _ type: TemplatePlaceholderType, _ content: TemplateContent
    ) throws {
        var text: String?
        if content.kind == .inline, content.inlines.allSatisfy({ $0 is TextRun }) {
            text = content.inlines.map { ($0 as! TextRun).text }.joined()
        }
        let valid: Bool
        switch type {
        case .text: valid = text != nil
        case .date:
            valid = (text.map(isIsoDate) ?? false)
                || (content.inlines.count == 1 && (content.inlines[0] as? DateField)?.value != nil)
        case .number:
            valid = text.map(isNumber) ?? false
        case .image:
            valid = content.blocks.count == 1 && content.blocks[0] is ImageBlock
        case .field:
            let inline = content.inlines.count == 1 ? content.inlines[0] : nil
            valid = inline is Field || inline is DateField || inline is PageNumberField
                || inline is PageCountField || inline is PageRefField || inline is DocPropertyField
                || inline is DocVariableField
        }
        if !valid {
            throw RegletError.invalidArgument("Placeholder '\(name)' requires a \(type) value.")
        }
    }

    private static func isIsoDate(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) }) else { return false }
        var components = DateComponents()
        components.year = year; components.month = month; components.day = day
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: components) else { return false }
        return calendar.dateComponents([.year, .month, .day], from: date) == components
    }

    private static func isNumber(_ text: String) -> Bool {
        // Leading sign, decimal point and exponent; no thousands separators or surrounding blanks.
        guard !text.isEmpty, text.first != " ", text.last != " ", !text.contains(","),
              text.allSatisfy({ $0.isASCII }) else { return false }
        return Double(text) != nil && !text.lowercased().contains("n") && !text.lowercased().contains("x")
    }

    /// Binds a placeholder to empty block content, removing its paragraph.
    public func bindEmpty(_ name: String) throws -> DocumentTemplate {
        try bind(name, TemplateContent.fromBlocks([]))
    }

    /// Sets which placeholder receives the document's blocks.
    public func body(_ placeholderName: String) throws -> DocumentTemplate {
        let name = try Self.validateName(placeholderName)
        if placeholderTypes[name] != nil {
            throw RegletError.invalidArgument("A typed placeholder cannot receive the document body.")
        }
        return copy(bodyPlaceholder: .some(name))
    }

    /// Binds a placeholder to content; an already bound name is replaced.
    public func bind(_ name: String, _ content: TemplateContent) throws -> DocumentTemplate {
        let name = try Self.validateName(name)
        if let type = placeholderTypes[name] { try Self.validateContent(name, type, content) }
        var placeholders = self.placeholders
        placeholders[name] = content
        return copy(placeholders: placeholders)
    }

    /// Binds a placeholder to exactly one inline element.
    public func bind(_ name: String, _ inline: Inline) throws -> DocumentTemplate {
        try bind(name, TemplateContent.fromInline(inline))
    }

    /// Binds a placeholder to inline content.
    public func bind(_ name: String, inlines: [Inline]) throws -> DocumentTemplate {
        try bind(name, TemplateContent.fromInlines(inlines))
    }

    /// Binds a placeholder to exactly one block element.
    public func bind(_ name: String, _ block: Block) throws -> DocumentTemplate {
        try bind(name, TemplateContent.fromBlock(block))
    }

    /// Binds a placeholder to block content.
    public func bind(_ name: String, blocks: [Block]) throws -> DocumentTemplate {
        try bind(name, TemplateContent.fromBlocks(blocks))
    }

    /// Binds a placeholder to plain text.
    public func bindText(_ name: String, _ text: String) throws -> DocumentTemplate {
        try bind(name, TextRun(text: text) as Inline)
    }

    /// Binds all placeholders named in `values` to their text value (mail
    /// merge). A name with a null value is skipped.
    public func bind(_ values: [String: String?]) throws -> DocumentTemplate {
        var placeholders = self.placeholders
        for (name, value) in values {
            guard let value else { continue }
            let content = TemplateContent.fromInline(TextRun(text: value))
            if let type = placeholderTypes[name] { try Self.validateContent(name, type, content) }
            placeholders[try Self.validateName(name)] = content
        }
        return copy(placeholders: placeholders)
    }

    /// Forms the identifier of a placeholder, e.g. `{{Title}}`.
    public static func marker(_ name: String) throws -> String {
        openingDelimiter + (try validateName(name)) + closingDelimiter
    }

    private static func validateName(_ name: String) throws -> String {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The placeholder name must not be empty.")
        }
        guard !name.contains("{"), !name.contains("}") else {
            throw RegletError.invalidArgument(
                "A placeholder name must not contain curly braces.")
        }
        return name
    }
}
