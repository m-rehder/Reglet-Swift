import Foundation
import RegletCore

/// Checks a document file for what Word, Excel, LibreOffice or a PDF reader would reject or offer to repair
/// (ADR-0044). The format is recognised from the content: DOCX, XLSX and other Office Open XML packages
/// (package structure and the ECMA-376 Transitional schemas, with markup compatibility as Office 2019
/// understands it), ODF packages (mimetype, manifest, well-formed XML) and PDF (header, cross-references,
/// trailer and catalog).
public enum DocumentValidator {
    /// The most findings one report collects.
    public static let maxIssues = 1000

    /// Validates the bytes of a file.
    /// - Throws: `RegletError.validation` when the input exceeds the reader limits or the operation is cancelled.
    public static func validate(_ data: [UInt8], isCancelled: @escaping () -> Bool = { false }) throws -> ValidationReport {
        guard data.count <= ReaderGuard.maxDecodedBytes else {
            throw RegletError.validation("The document exceeds the limit of \(ReaderGuard.maxDecodedBytes) bytes.")
        }
        let issues = IssueList()
        var format: String
        do {
            if data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) {
                try issues.warning("[package]", nil,
                                   "The file is an encrypted Office document (compound file); its content cannot be validated without decrypting it.")
                format = "OOXML"
            } else if data.starts(with: Array("PK".utf8)) {
                format = try validatePackage(data, issues, isCancelled)
            } else if PdfValidator.looksLikePdf(data) {
                format = try PdfValidator.validate(data, issues, isCancelled)
            } else {
                try issues.error("[package]", nil, "The file is neither a ZIP package nor a PDF.")
                format = "unknown"
            }
        } catch is IssueList.Full {
            format = issues.format ?? "unknown"
        } catch is Cancelled {
            throw RegletError.validation("The validation was cancelled.")
        } catch {
            // A validator answers with a report: whatever stops a check is a finding, not a crash of the caller.
            format = issues.format ?? "unknown"
            issues.tryError("[file]", nil, "The check stopped: \(PackageXml.message(error))")
        }
        return ValidationReport(format: issues.format ?? format, issues: issues.items, truncated: issues.truncated)
    }

    private static func validatePackage(_ data: [UInt8], _ issues: IssueList, _ isCancelled: () -> Bool) throws -> String {
        let zip: ZipReader
        do {
            zip = try ZipReader(data)
        } catch {
            try issues.error("[package]", nil, "The ZIP container cannot be read: \(PackageXml.message(error))")
            return "ZIP"
        }
        if zip.contains("[Content_Types].xml") { return try OoxmlValidator.validate(zip, issues, isCancelled) }
        if zip.contains("mimetype") || zip.contains("META-INF/manifest.xml") { return try OdfValidator.validate(data, zip, issues, isCancelled) }
        try issues.error("[package]", nil,
                         "The ZIP container is neither an Office Open XML package ([Content_Types].xml) nor an ODF package (mimetype).")
        return "ZIP"
    }

    /// The cancellation of a validation (thrown on, not reported).
    struct Cancelled: Error {}

    static func checkCancelled(_ isCancelled: () -> Bool) throws {
        if isCancelled() { throw Cancelled() }
    }
}
