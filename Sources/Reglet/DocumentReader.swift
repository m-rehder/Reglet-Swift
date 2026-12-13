import Foundation
import RegletCore
import RegletDoc
import RegletDocx
import RegletHtml
import RegletMarkdown
import RegletOdt
import RegletPdf
import RegletRtf

/// Entry point of the library: reads a DOCX, DOC, ODT, PDF, HTML, Markdown, RTF or text file into an immutable
/// `PortableDocument` content model. The format is derived from the file
/// extension, or given explicitly for bytes. Layout is not preserved (reader
/// subset, see the feature matrix).
public enum DocumentReader {
    /// Reads a file into the content model; the format is derived from the
    /// extension.
    public static func read(
        _ path: String, isCancelled: @escaping () -> Bool = { false }
    ) throws -> ReadResult {
        let format = try DocumentFormatExtensions.fromPath(path)
        let bytes: [UInt8]
        do {
            bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
        } catch {
            throw RegletError.write("The file '\(path)' could not be read.")
        }
        return try dispatch(bytes, format, isCancelled: isCancelled)
    }

    /// Reads bytes in the specified format into the content model.
    public static func read(
        _ input: [UInt8], format: DocumentFormat,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> ReadResult {
        try dispatch(input, format, isCancelled: isCancelled)
    }

    /// Determines the source format from a file extension (normalized).
    /// - Throws: `RegletError.unsupported` if the extension is missing or unknown.
    public static func formatFromPath(_ path: String) throws -> DocumentFormat {
        try DocumentFormatExtensions.fromPath(path)
    }

    /// Extracts the text of each page of a PDF (layout is not reconstructed).
    public static func readPdfPages(
        _ input: [UInt8], isCancelled: @escaping () -> Bool = { false }
    ) throws -> [String] {
        try PdfDocumentReader.readPageTexts(input, isCancelled: isCancelled)
    }

    /// Extracts the text of each page of a PDF and opens an encrypted file with
    /// `password`.
    public static func readPdfPages(
        _ input: [UInt8], password: String?,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> [String] {
        var options = PdfReadOptions()
        options.password = password
        return try PdfDocumentReader.readPageTexts(
            input, options: options, isCancelled: isCancelled)
    }

    private static func dispatch(
        _ input: [UInt8], _ format: DocumentFormat,
        isCancelled: @escaping () -> Bool
    ) throws -> ReadResult {
        switch format {
        case .docx, .flatOpc:
            return try DocxDocumentReader.read(input, isCancelled: isCancelled)
        case .odt:
            return try OdtDocumentReader.read(input, isCancelled: isCancelled)
        case .pdf:
            return try PdfDocumentReader.read(input, isCancelled: isCancelled)
        case .html:
            return try HtmlDocumentReader.read(input, isCancelled: isCancelled)
        case .markdown:
            return try MarkdownDocumentReader.read(input, isCancelled: isCancelled)
        case .text:
            return try TextDocumentReader.read(input, isCancelled: isCancelled)
        case .rtf:
            return try RtfDocumentReader.read(input, isCancelled: isCancelled)
        case .doc:
            return try DocDocumentReader.read(input, isCancelled: isCancelled)
        }
    }
}
