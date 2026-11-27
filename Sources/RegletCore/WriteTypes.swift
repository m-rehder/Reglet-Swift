import Foundation

/// Optional progress report of a write operation.
public struct WriteProgress: Hashable, Sendable {
    /// Name of the current step.
    public let step: String
    /// Number of completed items.
    public let completed: Int
    /// Total number of items.
    public let total: Int

    public init(step: String, completed: Int, total: Int) {
        self.step = step
        self.completed = completed
        self.total = total
    }
}

/// A warning that arose when writing.
public struct WriteWarning: Hashable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

/// Optional metrics of a write operation. Only filled if
/// `WriteOptions.collectMetrics` is enabled.
public struct WriteMetrics: Sendable {
    /// Duration of the write operation (build and transfer).
    public let duration: TimeInterval
    /// Page count if the format knows it (PDF). DOCX and ODT flow freely
    /// and report nil.
    public let pages: Int?
    /// Bytes written to the target.
    public let bytes: Int

    public init(duration: TimeInterval, pages: Int?, bytes: Int) {
        self.duration = duration
        self.pages = pages
        self.bytes = bytes
    }
}

/// Result of a write operation with the collected warnings.
public struct WriteResult: Sendable {
    /// Collected warnings.
    public let warnings: [WriteWarning]
    /// Metrics; nil unless `WriteOptions.collectMetrics` was enabled.
    public let metrics: WriteMetrics?

    public init(warnings: [WriteWarning], metrics: WriteMetrics? = nil) {
        self.warnings = warnings
        self.metrics = metrics
    }
}

/// Configurable limits for resource consumption and document size. Protect
/// server processes from oversized input.
public struct ResourceLimits: Hashable, Sendable {
    /// Standard limits.
    public static let `default` = ResourceLimits()

    /// Maximum byte count of an image (default: 32 MiB).
    public let maxImageBytes: Int
    /// Maximum pixel count of an image (default: 100 megapixels).
    public let maxImagePixels: Int
    /// Maximum number of blocks in the document (default: 1,000,000).
    public let maxBlocks: Int
    /// Maximum number of table cells in the document (default: 1,000,000).
    public let maxTableCells: Int
    /// Maximum text length of a text run (default: 10,000,000 characters).
    public let maxTextLength: Int
    /// Maximum nesting depth of tables, lists, notes and hyperlinks (default: 256). The writers recurse
    /// per level, and a stack overflow would end the process instead of throwing.
    public let maxNestingDepth: Int
    /// Maximum number of pages a PDF may get (default: 100,000). Pages cost layout work and output that no
    /// other limit bounds: a line taller than the page or a large header repeated on every page can make
    /// very many of them.
    public let maxPages: Int
    /// Maximum number of characters that binding a template may add in total (default: 256 MiB, the
    /// size up to which the readers accept a decompressed part).
    public let maxTemplateCharacters: Int

    public init(
        maxImageBytes: Int = 32 * 1024 * 1024,
        maxImagePixels: Int = 100_000_000,
        maxBlocks: Int = 1_000_000,
        maxTableCells: Int = 1_000_000,
        maxTextLength: Int = 10_000_000,
        maxNestingDepth: Int = 256,
        maxTemplateCharacters: Int = 256 * 1024 * 1024,
        maxPages: Int = 100_000
    ) {
        self.maxImageBytes = maxImageBytes
        self.maxImagePixels = maxImagePixels
        self.maxBlocks = maxBlocks
        self.maxTableCells = maxTableCells
        self.maxTextLength = maxTextLength
        self.maxNestingDepth = maxNestingDepth
        self.maxPages = maxPages
        self.maxTemplateCharacters = maxTemplateCharacters
    }
}

/// Base for format-specific writer options. Concrete options remain optional;
/// if none is passed, the respective writer's defaults apply.
public struct WriteOptions {
    /// Behavior for unsupported features. Default is `.warn`.
    public var unsupportedContent: UnsupportedContentBehavior
    /// Behavior for characters that XML 1.0 does not allow (DOCX/ODT).
    /// Default is `.replace`.
    public var invalidXmlCharacters: InvalidXmlCharacterBehavior
    /// Configurable resource and document limits.
    public var limits: ResourceLimits
    /// Whether `WriteResult.metrics` (duration, pages, bytes) is collected.
    /// Default is `false`.
    public var collectMetrics: Bool
    /// Whether a non-seekable target is written directly instead of building
    /// the output completely in memory beforehand. Default is `false`.
    public var streamNonSeekableOutput: Bool
    /// Optional progress receiver; the writers report the completed sections.
    public var progress: ((WriteProgress) -> Void)?

    public init(
        unsupportedContent: UnsupportedContentBehavior = .warn,
        invalidXmlCharacters: InvalidXmlCharacterBehavior = .replace,
        limits: ResourceLimits = .default,
        collectMetrics: Bool = false,
        streamNonSeekableOutput: Bool = false,
        progress: ((WriteProgress) -> Void)? = nil
    ) {
        self.unsupportedContent = unsupportedContent
        self.invalidXmlCharacters = invalidXmlCharacters
        self.limits = limits
        self.collectMetrics = collectMetrics
        self.streamNonSeekableOutput = streamNonSeekableOutput
        self.progress = progress
    }
}
