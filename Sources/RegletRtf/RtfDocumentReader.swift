import RegletCore

/// Reads RTF into a `PortableDocument` (ADR-0053 phase 5): paragraphs and headings with their character and paragraph
/// formatting, lists (list table and the older `\pn` lists), tables with merged and nested cells, PNG and JPEG
/// pictures, links, bookmarks, fields with their result, footnotes and endnotes, comments, tracked changes, headers and
/// footers, sections and document properties. What the model cannot hold is reported as a warning.
public enum RtfDocumentReader {
    /// Reads the RTF bytes.
    public static func read(_ input: [UInt8], isCancelled: @escaping () -> Bool = { false }) throws -> ReadResult {
        if isCancelled() { throw RegletError.write("The read operation was cancelled.") }
        do {
            return try ReaderGuard.run("RTF") { try RtfReader.read(input, isCancelled) }
        } catch RegletError.invalidArgument {
            // .NET maps an ArgumentException of the model (a value it refuses) to a corrupted file.
            throw RegletError.validation("RTF: the file is corrupted or invalid.")
        }
    }
}
