/// The VBA project of a macro-enabled document (DOCX `word/vbaProject.bin`), carried as opaque bytes
/// (ADR-0028). The library never runs, parses or changes it. Only DOCX stores it; ODT and PDF ignore it.
public struct MacroProject: Hashable, Sendable {
    /// The bytes of the project.
    public let data: [UInt8]

    /// - Throws: `RegletError.invalidArgument` if `data` is empty.
    public init(data: [UInt8]) throws {
        guard !data.isEmpty else { throw RegletError.invalidArgument("The macro project must not be empty.") }
        self.data = data
    }
}
