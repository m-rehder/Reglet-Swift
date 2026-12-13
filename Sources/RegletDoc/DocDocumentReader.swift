import RegletCore
import RegletRtf

/// Reads Word 97–2003 binary documents (`.doc`, MS-DOC) into a `PortableDocument` (ADR-0053 phase 9): text with its
/// character and paragraph formatting, styles and headings, lists, tables with merged and nested cells, pictures, links
/// and other fields with their result, bookmarks, footnotes and endnotes, comments, tracked changes, headers, footers and
/// sections, and the document properties. The file is translated into the RTF Word would write for it and read as RTF.
/// Encrypted documents and Word 6.0/95 files are refused; what the model cannot hold is reported.
public enum DocDocumentReader {
    /// Reads the DOC bytes.
    public static func read(_ input: [UInt8], isCancelled: @escaping () -> Bool = { false }) throws -> ReadResult {
        if isCancelled() { throw RegletError.write("The read operation was cancelled.") }
        let (rtf, warnings) = try ReaderGuard.run("DOC") { () throws -> ([UInt8], [String]) in
            guard CompoundFile.isCompoundFile(input) else {
                throw RegletError.validation("DOC: the file is not a Word 97–2003 document (no compound file).")
            }
            return try DocRtf.translate(try DocFile.load(input), isCancelled)
        }
        let read = try RtfDocumentReader.read(rtf, isCancelled: isCancelled)
        var messages = warnings
        for warning in read.warnings {
            let message = warning.message.hasPrefix("RTF: ") ? "DOC: " + String(warning.message.dropFirst(5)) : warning.message
            if !messages.contains(message) { messages.append(message) }
        }
        return ReadResult(document: read.document, warnings: messages.map(ReadWarning.init))
    }
}
