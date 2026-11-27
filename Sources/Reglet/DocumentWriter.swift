import Foundation
import RegletCore
import RegletDocx
import RegletHtml
import RegletOdt
import RegletPdf

/// Entry point of the library: writes a `PortableDocument` to DOCX, ODT or PDF.
/// For a path the format is derived from the extension; for bytes it is given
/// explicitly. The format-specific options of the writers are passed directly,
/// so the compiler already ensures that format and options match.
public enum DocumentWriter {
    // MARK: - Writing to bytes

    /// Writes the document with the format's default options into `output`
    /// (which is not cleared) and returns the result.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        to output: inout [UInt8],
        format: DocumentFormat,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        switch format {
        case .docx:
            return try DocxDocumentWriter.write(document, to: &output, isCancelled: isCancelled)
        case .odt:
            return try OdtDocumentWriter.write(document, to: &output, isCancelled: isCancelled)
        case .pdf:
            return try PdfDocumentWriter.write(document, to: &output, isCancelled: isCancelled)
        case .html:
            return try HtmlDocumentWriter.write(document, to: &output, isCancelled: isCancelled)
        }
    }

    /// Writes the document as DOCX with the given options.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        to output: inout [UInt8],
        format: DocumentFormat,
        options: DocxWriteOptions,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        guard format == .docx else { throw optionsMismatch(format) }
        return try DocxDocumentWriter.write(
            document, to: &output, options: options, isCancelled: isCancelled)
    }

    /// Writes the document as ODT with the given options.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        to output: inout [UInt8],
        format: DocumentFormat,
        options: OdtWriteOptions,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        guard format == .odt else { throw optionsMismatch(format) }
        return try OdtDocumentWriter.write(
            document, to: &output, options: options, isCancelled: isCancelled)
    }

    /// Writes the document as PDF with the given options.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        to output: inout [UInt8],
        format: DocumentFormat,
        options: PdfWriteOptions,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        guard format == .pdf else { throw optionsMismatch(format) }
        return try PdfDocumentWriter.write(
            document, to: &output, options: options, isCancelled: isCancelled)
    }


    /// Writes the document as HTML with the given options.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        to output: inout [UInt8],
        format: DocumentFormat,
        options: HtmlWriteOptions,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        guard format == .html else { throw optionsMismatch(format) }
        return try HtmlDocumentWriter.write(
            document, to: &output, options: options, isCancelled: isCancelled)
    }

    // MARK: - Writing to a file

    /// Writes the document to a file; the format is derived from the extension.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        toFile path: String,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        try writeAtomically(path: path) { output, format in
            try write(document, to: &output, format: format, isCancelled: isCancelled)
        }
    }

    /// Writes the document as DOCX to a file.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        toFile path: String,
        options: DocxWriteOptions,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        try writeAtomically(path: path) { output, format in
            try write(document, to: &output, format: format, options: options, isCancelled: isCancelled)
        }
    }

    /// Writes the document as ODT to a file.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        toFile path: String,
        options: OdtWriteOptions,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        try writeAtomically(path: path) { output, format in
            try write(document, to: &output, format: format, options: options, isCancelled: isCancelled)
        }
    }

    /// Writes the document as PDF to a file.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        toFile path: String,
        options: PdfWriteOptions,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        try writeAtomically(path: path) { output, format in
            try write(document, to: &output, format: format, options: options, isCancelled: isCancelled)
        }
    }

    /// Writes the document as HTML to a file.
    @discardableResult
    public static func write(
        _ document: PortableDocument,
        toFile path: String,
        options: HtmlWriteOptions,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> WriteResult {
        try writeAtomically(path: path) { output, format in
            try write(document, to: &output, format: format, options: options, isCancelled: isCancelled)
        }
    }

    /// Determines the output format from a file extension (normalized).
    /// - Throws: `RegletError.unsupported` if the extension is missing or unknown.
    public static func formatFromPath(_ path: String) throws -> DocumentFormat {
        try DocumentFormatExtensions.fromPath(path)
    }

    // MARK: - Internals

    /// Builds the whole document in memory first and then writes it atomically
    /// (temporary file + rename): a failed write (validation error,
    /// cancellation, full disk) keeps an existing file intact and never leaves
    /// a half-written document behind.
    private static func writeAtomically(
        path: String,
        produce: (_ output: inout [UInt8], _ format: DocumentFormat) throws -> WriteResult
    ) throws -> WriteResult {
        let format = try DocumentFormatExtensions.fromPath(path)
        var output: [UInt8] = []
        let result = try produce(&output, format)

        do {
            try Data(output).write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            throw RegletError.write("The file '\(path)' could not be written.")
        }

        return result
    }

    private static func optionsMismatch(_ format: DocumentFormat) -> RegletError {
        .invalidArgument("The options do not match the format \(format).")
    }
}
