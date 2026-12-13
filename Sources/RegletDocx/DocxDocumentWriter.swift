import Foundation
import RegletCore

/// Writes a `PortableDocument` as DOCX according to ECMA-376 (an OPC package
/// with WordprocessingML). Uses only the standard library and Foundation.
public enum DocxDocumentWriter {
    /// Produces the package bytes together with the write result.
    ///
    /// - Throws: `RegletError` if the document exceeds a limit, a feature
    ///   is unsupported in `.fail` mode, the write was cancelled, or the package
    ///   cannot be built.
    public static func run(
        _ document: PortableDocument,
        options: DocxWriteOptions = .default,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteOutput {
        if isCancelled() {
            throw RegletError.write("The write operation was cancelled.")
        }

        // Flat OPC holds the parts as XML that a reader serializes again: neither encryption nor a signature over the
        // part bytes survives that.
        if options.flatOpc, options.encryption != nil || options.signature != nil {
            throw RegletError.validation("A Flat OPC file cannot be encrypted or signed; write a DOCX package for that.")
        }

        let handler = UnsupportedFeatureHandler(options.unsupportedContent)
        let progress = options.progress
        let timed = try WriterOutput.timed(collectMetrics: options.collectMetrics) { () throws -> [UInt8] in
            if let template = options.template {
                return try DocxTemplateWriter.build(
                    document, template, options, handler, isCancelled: isCancelled)
            }
            if let source = document.sourcePackage, !source.isEmpty, isDocxPackage(source) {
                if SourcePreservation.isPristine(document), sameMacroProject(source, document),
                   !options.requiresSettingsPatch {
                    // AF07 (open+save): the original package is the most faithful
                    // output — byte-identical, all modelled and unmodelled content
                    // preserved.
                    return source
                }
                // A settings option needs a settings part to patch; without one the package is
                // rebuilt so the option is not lost silently.
                if SourcePreservation.isBodyUnchanged(document),
                   document.metadata.macroProject == nil
                    || ((try? ZipReader(source))?.contains(DocxConstants.vbaProjectPart) ?? false),
                   !options.requiresSettingsPatch
                    || ((try? ZipReader(source))?.contains(DocxConstants.settingsPart) ?? false) {
                    // AF07 (body unchanged): only metadata/settings changed. Adopt
                    // the original package and patch those parts, so unmodelled
                    // body content survives.
                    return try DocxPreservedPackageWriter.build(
                        document, source, options, handler, isCancelled: isCancelled)
                }
                // AF09: the body is regenerated from the model. Content the reader
                // could not model is lost, which must not happen silently.
                if document.sourceHasUnmodelledContent {
                    try handler.report(
                        "DOCX: the source document contains content the reader does not model"
                            + (document.unmodelledContentDetails.map { ": " + $0 }
                                ?? " (for example comments, text boxes, tracked changes or embedded objects).")
                            + " It is not preserved when the document is changed; write the "
                            + "unmodified document to keep it.")
                }
            }
            return try DocxPackageBuilder.build(
                document, options, handler, progress: progress, isCancelled: isCancelled)
        }

        // OF-E02: the signature covers the finished package.
        var package = timed.value
        if let signature = options.signature { package = try DocxSignatureWriter.sign(package, signature) }

        // OF-E01: the signed package goes into the encrypted container.
        if let encryption = options.encryption { package = try DocxAgileEncryption.encrypt(package, encryption) }
        if options.flatOpc { package = try DocxFlatOpc.fromPackage(package) }

        let result = WriterOutput.result(
            warnings: handler.collectedWarnings, pages: nil, bytes: package.count,
            duration: timed.duration, collectMetrics: options.collectMetrics)
        return WriteOutput(data: package, result: result)
    }

    /// Writes the document as DOCX into `output` (which is not closed) and
    /// returns the collected warnings.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        to output: inout [UInt8],
        options: DocxWriteOptions = .default,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        let produced = try run(document, options: options, isCancelled: isCancelled)
        output.append(contentsOf: produced.data)
        return produced.result
    }

    /// Writes the document as DOCX to a file.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        toFile path: String,
        options: DocxWriteOptions = .default,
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

    /// Whether the model carries the same VBA project as the source (both none counts), ADR-0028.
    private static func sameMacroProject(_ source: [UInt8], _ document: PortableDocument) -> Bool {
        guard let zip = try? ZipReader(source) else { return false }
        guard let entry = zip.allEntries.first(where: { $0.name == DocxConstants.vbaProjectPart }),
              let project = document.metadata.macroProject else {
            return !zip.contains(DocxConstants.vbaProjectPart) && document.metadata.macroProject == nil
        }
        return (try? ReaderGuard.readBoundedBytes(zip, entry, limit: ReaderGuard.maxDecodedBytes)) == project.data
    }

    private static func isDocxPackage(_ source: [UInt8]) -> Bool {
        (try? ZipReader(source))?.contains(DocxConstants.documentPart) ?? false
    }
}
