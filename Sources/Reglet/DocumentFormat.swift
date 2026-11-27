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
                "The file has no extension. Allowed are .docx, .odt, .pdf and .html.")
        }

        switch extensionName {
        case "docx": return .docx
        case "odt": return .odt
        case "pdf": return .pdf
        case "html", "htm": return .html
        default:
            throw RegletError.unsupported(
                "Unknown file extension '.\(extensionName)'. Allowed are .docx, .odt, .pdf and .html.")
        }
    }
}
