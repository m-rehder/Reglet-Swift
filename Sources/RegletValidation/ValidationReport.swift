/// How serious a validation finding is.
public enum ValidationSeverity: String, Sendable {
    /// The file opens, but something may be lost or need a newer program (for example Office 2010 or later).
    case warning = "Warning"
    /// A program may refuse the file or offer to repair it.
    case error = "Error"
}

/// One finding of the `DocumentValidator`.
public struct ValidationIssue: Hashable, Sendable, CustomStringConvertible {
    public let severity: ValidationSeverity
    /// Where it is: a package part (`word/document.xml`), `[package]`, or a PDF object.
    public let part: String
    /// The line in the part, when it is XML and known.
    public let line: Int?
    /// What is wrong.
    public let message: String

    public init(_ severity: ValidationSeverity, part: String, line: Int? = nil, message: String) {
        self.severity = severity
        self.part = part
        self.line = line
        self.message = message
    }

    /// The finding as one line, such as `Error word/document.xml:12: …`.
    public var description: String { "\(severity.rawValue) \(part)\(line.map { ":\($0)" } ?? ""): \(message)" }
}

/// The result of a validation (ADR-0044).
public struct ValidationReport: Sendable {
    /// The detected format: DOCX, XLSX, PPTX, OOXML, ODT, ODS, ODP, ODG, ODF, PDF, ZIP or unknown.
    public let format: String
    /// The findings, in the order they were found.
    public let issues: [ValidationIssue]
    /// Whether the validator stopped collecting at its limit (more findings exist).
    public let truncated: Bool

    public init(format: String, issues: [ValidationIssue], truncated: Bool = false) {
        self.format = format
        self.issues = issues
        self.truncated = truncated
    }

    /// Whether there is no error (warnings allowed).
    public var isValid: Bool { !issues.contains { $0.severity == .error } }
    /// The errors only.
    public var errors: [ValidationIssue] { issues.filter { $0.severity == .error } }
}

/// Collects findings up to `DocumentValidator.maxIssues`, then stops the validation.
final class IssueList {
    struct Full: Error {}

    private(set) var items: [ValidationIssue] = []
    private(set) var truncated = false
    /// The format, once known (kept when the list fills up before the validator returns).
    var format: String?

    func error(_ part: String, _ line: Int?, _ message: String) throws { try add(ValidationIssue(.error, part: part, line: line, message: message)) }
    func warning(_ part: String, _ line: Int?, _ message: String) throws { try add(ValidationIssue(.warning, part: part, line: line, message: message)) }

    /// Adds an error unless the list is full (for the last finding of a stopped check).
    func tryError(_ part: String, _ line: Int?, _ message: String) { try? error(part, line, message) }

    private func add(_ issue: ValidationIssue) throws {
        guard items.count < DocumentValidator.maxIssues else {
            truncated = true
            throw Full()
        }
        items.append(issue)
    }
}
