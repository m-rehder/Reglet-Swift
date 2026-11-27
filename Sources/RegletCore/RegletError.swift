/// Errors thrown by Reglet. Mirrors the individual .NET exception types
/// (Argument*, Image, DocumentValidation, UnsupportedFeature, DocumentWrite, Font)
/// in a single Swift error type.
public enum RegletError: Error, Equatable, CustomStringConvertible, Sendable {
    /// Invalid argument (maps to ArgumentNullException/ArgumentOutOfRangeException/ArgumentException).
    case invalidArgument(String)
    /// The image data is not a valid PNG/JPEG or violates a constraint.
    case image(String)
    /// The document violates a configured resource limit.
    case validation(String)
    /// A feature is not supported by the target format (behavior: fail).
    case unsupported(String)
    /// Writing failed (I/O level).
    case write(String)
    /// A font could not be loaded or embedded.
    case font(String)
    /// Text contains characters XML 1.0 does not allow (behavior: fail).
    case invalidXmlCharacter(String)
    /// A worksheet formula cannot be calculated (see `WorksheetCell.evaluate()`).
    case formula(String)

    public var description: String {
        switch self {
        case let .invalidArgument(message), let .image(message), let .validation(message),
            let .unsupported(message), let .write(message), let .font(message),
            let .invalidXmlCharacter(message), let .formula(message):
            return "Reglet: \(message)"
        }
    }
}