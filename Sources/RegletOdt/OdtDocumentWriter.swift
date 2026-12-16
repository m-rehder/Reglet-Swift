import Foundation
import RegletCore

/// Writes a `PortableDocument` as ODT according to ODF 1.3 (a ZIP package with
/// ODF XML). Uses only the standard library and Foundation.
public enum OdtDocumentWriter {
    /// Produces the package bytes together with the write result.
    ///
    /// - Throws: `RegletError` if the document exceeds a limit, a feature
    ///   is unsupported in `.fail` mode, the write was cancelled, or the package
    ///   cannot be built.
    public static func run(
        _ document: PortableDocument,
        options: OdtWriteOptions = .default,
        isCancelled: () -> Bool = { false }
    ) throws -> WriteOutput {
        if isCancelled() {
            throw RegletError.write("The write operation was cancelled.")
        }
        // Checked before the walks below, which recurse as deep as the document nests.
        try DocumentLimits.enforce(document, limits: options.limits)
        // ODF's paragraph indent replaces the list level's: the list paragraphs' own indents are stated whole.
        let document = try ListIndents.whole(AlignmentTabs.expand(document))

        let handler = UnsupportedFeatureHandler(options.unsupportedContent)
        let progress = options.progress
        let timed = try WriterOutput.timed(collectMetrics: options.collectMetrics) { () throws -> [UInt8] in
            if let template = options.template {
                if options.encryption != nil {
                    throw RegletError.unsupported("ODT templates and encryption cannot be combined.")
                }
                return try OdtTemplateWriter.build(
                    document, template, options, handler, isCancelled: isCancelled)
            }
            if options.encryption == nil, !options.autoHyphenation, let source = document.sourcePackage, !source.isEmpty, isOdtPackage(source) {
                if SourcePreservation.isPristine(document) {
                    // AF11 (open+save): the original package is the most faithful
                    // output — byte-identical, all modelled and unmodelled content
                    // preserved.
                    return source
                }
                if SourcePreservation.isBodyUnchanged(document) {
                    // AF12 (body unchanged): only the metadata changed. Adopt the
                    // original package and patch meta.xml, so content.xml, styles
                    // and unmodelled parts survive.
                    return try OdtPreservedPackageWriter.build(
                        document, source, options, handler, isCancelled: isCancelled)
                }
                // The body is regenerated from the model: content the reader could not model is lost.
                if document.sourceHasUnmodelledContent {
                    try handler.report(
                        "ODT: the source document contains content the reader does not model"
                            + (document.unmodelledContentDetails.map { ": " + $0 } ?? ".")
                            + " It is not preserved when the document is changed; write the "
                            + "unmodified document to keep it.")
                }
            }
            return try OdtDiagrams.use(document) {
                try OdtPackageBuilder.build(
                    document, options, handler, progress: progress, isCancelled: isCancelled)
            }
        }

        // OF-E02: the signature covers the finished package.
        var package = timed.value
        if let signature = options.signature { package = try OdtSignatureWriter.sign(package, signature) }

        let result = WriterOutput.result(
            warnings: handler.collectedWarnings, pages: nil, bytes: package.count,
            duration: timed.duration, collectMetrics: options.collectMetrics)
        return WriteOutput(data: package, result: result)
    }

    /// Writes the document as ODT into `output` (which is not closed) and
    /// returns the collected warnings.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        to output: inout [UInt8],
        options: OdtWriteOptions = .default,
        isCancelled: () -> Bool = { false }
    ) throws -> WriteResult {
        let produced = try run(document, options: options, isCancelled: isCancelled)
        output.append(contentsOf: produced.data)
        return produced.result
    }

    /// Writes the document as ODT to a file.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        toFile path: String,
        options: OdtWriteOptions = .default,
        isCancelled: () -> Bool = { false }
    ) throws -> WriteResult {
        let produced = try run(document, options: options, isCancelled: isCancelled)
        do {
            try Data(produced.data).write(to: URL(fileURLWithPath: path))
        } catch {
            throw RegletError.write("Could not write '\(path)': \(error)")
        }
        return produced.result
    }

    private static func isOdtPackage(_ source: [UInt8]) -> Bool {
        (try? ZipReader(source))?.contains("content.xml") ?? false
    }
}
