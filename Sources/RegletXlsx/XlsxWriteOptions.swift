import RegletCore

/// Options for the XLSX writer.
public struct XlsxWriteOptions {
    /// Default options.
    public static let `default` = XlsxWriteOptions()

    /// The shared writer options (invalid XML characters, limits).
    public var options: WriteOptions

    public init(options: WriteOptions = WriteOptions()) {
        self.options = options
    }
}
