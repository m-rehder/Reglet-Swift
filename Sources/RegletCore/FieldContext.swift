import Foundation

/// Values used to calculate fields. Named values are matched without regard to case.
public final class FieldContext {
    private final class Sequences { var values: [String: Int32] = [:] }
    private let sequences: Sequences

    public var properties: [String: String] = [:]
    public var variables: [String: String] = [:]
    public var mergeValues: [String: String] = [:]
    public var bookmarks: [String: String] = [:]
    public var pageNumber: Int?
    public var totalPages: Int?
    public var sectionPages: Int?
    public var created: Date?
    public var saved: Date?
    public var printed: Date?
    public var now: Date?

    public init() { sequences = Sequences() }

    private init(copying source: FieldContext, pageNumber: Int?, totalPages: Int?) {
        sequences = source.sequences
        properties = source.properties
        variables = source.variables
        mergeValues = source.mergeValues
        bookmarks = source.bookmarks
        self.pageNumber = pageNumber ?? source.pageNumber
        self.totalPages = totalPages ?? source.totalPages
        sectionPages = source.sectionPages
        created = source.created
        saved = source.saved
        printed = source.printed
        now = source.now
    }

    /// An independent empty context.
    public static var empty: FieldContext { FieldContext() }

    /// A document property by name, ignoring case like the reference's dictionary.
    package func property(_ name: String) -> String? { Self.lookup(properties, name) }

    /// A document variable by name, ignoring case like the reference's dictionary.
    package func variable(_ name: String) -> String? { Self.lookup(variables, name) }

    private static func lookup(_ values: [String: String], _ name: String) -> String? {
        values[name] ?? values.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    public func forPage(_ pageNumber: Int?, _ totalPages: Int?) -> FieldContext {
        FieldContext(copying: self, pageNumber: pageNumber, totalPages: totalPages)
    }

    public func nextSequenceValue(_ name: String) -> Int32 {
        let key = name.lowercased()
        let value = sequences.values[key] ?? 0
        let next = value == Int32.max ? value : value + 1
        sequences.values[key] = next
        return next
    }

    public func peekSequenceValue(_ name: String) -> Int32 { sequences.values[name.lowercased()] ?? 0 }

    @discardableResult public func resetSequenceValue(_ name: String, _ value: Int32) -> Int32 {
        sequences.values[name.lowercased()] = value
        return value
    }

    public static func create(properties: [String: String] = [:], variables: [String: String] = [:],
                              mergeValues: [String: String] = [:], bookmarks: [String: String] = [:]) -> FieldContext {
        let context = FieldContext()
        context.properties = properties
        context.variables = variables
        context.mergeValues = mergeValues
        context.bookmarks = bookmarks
        return context
    }

    public static func fromMetadata(_ metadata: DocumentMetadata) -> FieldContext {
        let context = FieldContext()
        if let title = metadata.title { context.properties["Title"] = title }
        if let subject = metadata.subject { context.properties["Subject"] = subject }
        if let author = metadata.author { context.properties["Author"] = author }
        if let keywords = metadata.keywords, !keywords.isEmpty { context.properties["Keywords"] = keywords.joined(separator: ", ") }
        if let created = metadata.created {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyy-MM-dd"
            context.properties["CreateTime"] = formatter.string(from: created)
        }
        for (key, value) in metadata.customProperties ?? [:] {
            if let existing = context.properties.keys.first(where: { $0.caseInsensitiveCompare(key) == .orderedSame }) {
                context.properties.removeValue(forKey: existing)
            }
            context.properties[key] = value
        }
        context.variables = metadata.variables ?? [:]
        context.created = metadata.created
        return context
    }
}
