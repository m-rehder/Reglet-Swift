/// A warning that arose when reading (unmappable content element).
public struct ReadWarning: Hashable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

/// Result of a read operation: content model plus collected warnings.
public struct ReadResult: @unchecked Sendable {
    /// The read content model.
    public let document: PortableDocument
    /// Immutable snapshot of the warnings.
    public let warnings: [ReadWarning]

    /// Creates a read result from the model and a snapshot of the warnings.
    public init(document: PortableDocument, warnings: [ReadWarning]) {
        self.document = document
        self.warnings = warnings
    }

    /// True if at least one warning arose when reading.
    public var hasWarnings: Bool { !warnings.isEmpty }

    /// Result without warnings.
    public static func create(_ document: PortableDocument) -> ReadResult {
        ReadResult(document: document, warnings: [])
    }
}
