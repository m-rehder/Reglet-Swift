import Foundation
import RegletCore
import RegletDocx
import RegletOdt

/// Mail merge (AB): binds a template with data rows and writes one document per
/// row.
public enum MailMerge {
    /// Binds each row (AB01/AB03) and writes one document per row into
    /// `directory`. Only DOCX and ODT templates are supported (PDF uses page
    /// templates). The files are named `merge-001.docx` and so on.
    ///
    /// - Returns: the paths of the written documents, in row order.
    /// - Throws: `RegletError.unsupported` if the format is not DOCX/ODT;
    ///   `RegletError.invalidArgument` if `directory` is empty.
    @discardableResult
    public static func merge(
        template: DocumentTemplate,
        rows: [[String: String?]],
        directory: String,
        format: DocumentFormat,
        isCancelled: () -> Bool = { false }
    ) throws -> [String] {
        guard !directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegletError.invalidArgument("The directory must not be empty.")
        }

        let fileExtension: String
        switch format {
        case .docx: fileExtension = "docx"
        case .odt: fileExtension = "odt"
        case .pdf, .html, .markdown, .text, .flatOpc, .rtf, .doc:
            throw RegletError.unsupported(
                "Mail merge is only supported for DOCX and ODT templates.")
        }

        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true)

        var paths: [String] = []
        var index = 0
        for row in rows {
            if isCancelled() {
                throw RegletError.write("The write operation was cancelled.")
            }
            index += 1
            let bound = try template.bind(row)
            // The template supplies all content; the model only carries metadata.
            let document = try PortableDocument(
                DocumentMetadata(), sections: [try Section(blocks: [])])
            let path = (directory as NSString)
                .appendingPathComponent(String(format: "merge-%03d.%@", index, fileExtension))

            switch format {
            case .docx:
                var options = DocxWriteOptions()
                options.template = bound
                _ = try DocumentWriter.write(document, toFile: path, options: options)
            default:
                var options = OdtWriteOptions()
                options.template = bound
                _ = try DocumentWriter.write(document, toFile: path, options: options)
            }
            paths.append(path)
        }
        return paths
    }
}
