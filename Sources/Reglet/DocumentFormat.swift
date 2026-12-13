/// Output format of a document.
import Foundation
import RegletCore

public enum DocumentFormat: Hashable, Sendable, CaseIterable {
    /// WordprocessingML according to ECMA-376 (`.docx`).
    case docx
    /// OpenDocument Text according to ODF 1.3 (`.odt`).
    case odt
    /// Portable Document Format according to ISO 32000-1 (`.pdf`).
    case pdf
    /// HTML, a subset (`.html`, `.htm`, ADR-0032).
    case html
    /// Markdown: CommonMark with the GitHub tables, strikethrough, task list and autolink extensions (`.md`, ADR-0053).
    case markdown
    /// Plain text, a line per paragraph (`.txt`, ADR-0053).
    case text
    /// Flat OPC: a DOCX package as one XML file, Word's "Word XML Document" (`.xml`, ADR-0053).
    case flatOpc
    /// Rich Text Format 1.9 (`.rtf`, ADR-0053), read and written.
    case rtf
    /// Word 97–2003 binary documents (`.doc`, ADR-0053 phase 9), read only.
    case doc
}

/// Shared format detection from a file extension for readers and writers.
enum DocumentFormatExtensions {
    /// Determines the format from a file extension (normalized, case-insensitive).
    /// - Throws: `RegletError.invalidArgument` if `path` is empty;
    ///   `RegletError.unsupported` if the extension is missing or unknown.
    static func fromPath(_ path: String) throws -> DocumentFormat {
        guard !path.isEmpty else {
            throw RegletError.invalidArgument("The path must not be empty.")
        }

        let extensionName = (path as NSString).pathExtension.lowercased()
        guard !extensionName.isEmpty else {
            throw RegletError.unsupported(
                "The file has no extension. Allowed are .docx, .odt, .pdf, .html, .md, .txt, .xml, .rtf and .doc (read only).")
        }

        switch extensionName {
        case "docx": return .docx
        case "odt": return .odt
        case "pdf": return .pdf
        case "html", "htm": return .html
        case "md", "markdown": return .markdown
        case "txt": return .text
        case "xml": return .flatOpc
        case "rtf": return .rtf
        case "doc": return .doc
        default:
            throw RegletError.unsupported(
                "Unknown file extension '.\(extensionName)'. Allowed are .docx, .odt, .pdf, .html, .md, .txt, .xml, .rtf and .doc (read only).")
        }
    }
}
