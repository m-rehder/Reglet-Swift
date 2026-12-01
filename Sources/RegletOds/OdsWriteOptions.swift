import RegletCore

/// Options for the ODS writer.
public struct OdsWriteOptions {
    /// Default options.
    public static let `default` = OdsWriteOptions()

    /// The shared writer options (unsupported content, invalid XML characters, limits).
    public var options: WriteOptions

    public init(options: WriteOptions = WriteOptions()) {
        self.options = options
    }
}
