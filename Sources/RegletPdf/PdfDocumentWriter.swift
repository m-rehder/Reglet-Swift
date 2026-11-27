import Foundation
import RegletCore

/// Writes a `PortableDocument` as PDF 1.7 (ISO 32000-1) with its own syntax
/// writer. Uses only the standard library and Foundation.
public enum PdfDocumentWriter {
    /// Produces the PDF bytes together with the write result.
    ///
    /// - Throws: `RegletError` if the document exceeds a limit, a feature
    ///   is unsupported in `.fail` mode, the write was cancelled, or the output
    ///   cannot be built.
    public static func run(
        _ document: PortableDocument,
        options: PdfWriteOptions = .default,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteOutput {
        if isCancelled() {
            throw RegletError.write("The write operation was cancelled.")
        }
        let document = try PdfRevisions.apply(
            try AlignmentTabs.expand(document), options.revisions, options.limits)

        let handler = UnsupportedFeatureHandler(options.unsupportedContent)
        let progress = options.progress
        let timed = try WriterOutput.timed(collectMetrics: options.collectMetrics) { () throws -> ([UInt8], Int) in
            var effective = options
            effective.progress = progress
            let file = PdfFileWriter()
            let pages = try PdfDocumentBuilder.build(
                document, file, effective, handler, isCancelled: isCancelled)
            return (file.data, pages)
        }

        let result = WriterOutput.result(
            warnings: handler.collectedWarnings, pages: timed.value.1, bytes: timed.value.0.count,
            duration: timed.duration, collectMetrics: options.collectMetrics)
        return WriteOutput(data: timed.value.0, result: result)
    }

    /// Writes the document as PDF into `output` (which is not closed) and
    /// returns the collected warnings.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        to output: inout [UInt8],
        options: PdfWriteOptions = .default,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        let produced = try run(document, options: options, isCancelled: isCancelled)
        output.append(contentsOf: produced.data)
        return produced.result
    }

    /// Writes the document as PDF to a file.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        toFile path: String,
        options: PdfWriteOptions = .default,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        let produced = try run(document, options: options, isCancelled: isCancelled)
        do {
            try Data(produced.data).write(to: URL(fileURLWithPath: path))
        } catch {
            throw RegletError.write("Could not write '\(path)': \(error)")
        }
        return produced.result
    }
}
