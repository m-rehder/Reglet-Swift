import RegletCore

/// Options for the RTF writer (ADR-0053).
public struct RtfWriteOptions {
    /// The default options.
    public static let `default` = RtfWriteOptions()

    /// The shared writer options (limits, warnings behavior, metrics, progress).
    public var options: WriteOptions

    public init(options: WriteOptions = WriteOptions()) {
        self.options = options
    }
}

/// Writes a `PortableDocument` as RTF 1.9 (ADR-0053 phase 4): sections with page size, margins, columns, headers and
/// footers; paragraphs and headings with their formatting and named styles; lists through the list table; tables with
/// merged and nested cells; PNG and JPEG pictures; links, bookmarks, fields, footnotes and endnotes, comments and
/// tracked changes. Text outside the ANSI range is written as `\u` escapes.
public enum RtfDocumentWriter {
    /// Produces the RTF bytes together with the write result.
    public static func run(
        _ document: PortableDocument,
        options: RtfWriteOptions = .default,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteOutput {
        if isCancelled() { throw RegletError.write("The write operation was cancelled.") }
        try DocumentLimits.enforce(document, limits: options.options.limits)
        let handler = UnsupportedFeatureHandler(options.options.unsupportedContent)
        let timed = try WriterOutput.timed(collectMetrics: options.options.collectMetrics) { () throws -> [UInt8] in
            try TableScan.reportEmptyTables(document, handler, "RTF")
            let rtf = try RtfBuilder(document, limits: options.options.limits, handler: handler, isCancelled: isCancelled).build()

            // Every character is ASCII: the rest is escaped.
            return Array(rtf.utf8)
        }
        let result = WriterOutput.result(
            warnings: handler.collectedWarnings, pages: nil, bytes: timed.value.count,
            duration: timed.duration, collectMetrics: options.options.collectMetrics)
        return WriteOutput(data: timed.value, result: result)
    }

    /// Writes the document as RTF into `output` and returns the collected warnings.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        to output: inout [UInt8],
        options: RtfWriteOptions = .default,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        let produced = try run(document, options: options, isCancelled: isCancelled)
        output.append(contentsOf: produced.data)
        return produced.result
    }
}
