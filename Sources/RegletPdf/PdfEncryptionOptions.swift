import Foundation

/// Permissions of an encrypted PDF (ISO 32000-1, 7.6.3.2, the bits of the `/P`
/// entry). They are a declaration to the reader; a reader may ignore them.
public struct PdfPermissions: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// No permission (the document may only be opened).
    public static let none = PdfPermissions([])

    /// Printing (bit 3).
    public static let print = PdfPermissions(rawValue: 1 << 2)

    /// Changing the contents (bit 4).
    public static let modifyContents = PdfPermissions(rawValue: 1 << 3)

    /// Copying text and graphics (bit 5).
    public static let copy = PdfPermissions(rawValue: 1 << 4)

    /// Annotations and form fields (bit 6).
    public static let annotate = PdfPermissions(rawValue: 1 << 5)

    /// Filling in form fields (bit 9).
    public static let fillForms = PdfPermissions(rawValue: 1 << 8)

    /// Extraction for accessibility (bit 10).
    public static let extractForAccessibility = PdfPermissions(rawValue: 1 << 9)

    /// Assembling the document (bit 11).
    public static let assemble = PdfPermissions(rawValue: 1 << 10)

    /// High-quality printing (bit 12).
    public static let printHighQuality = PdfPermissions(rawValue: 1 << 11)

    /// All permissions (default).
    public static let all: PdfPermissions = [
        .print, .modifyContents, .copy, .annotate,
        .fillForms, .extractForAccessibility, .assemble, .printHighQuality,
    ]
}

/// PDF encryption (phase AD, AD02): the standard security handler with revision 6
/// and AES-256-CBC (`/CFM /AESV3`, ISO 32000-2, 7.6). The document is encrypted
/// with `userPassword`; `ownerPassword` may additionally be used to open and
/// administrate it.
///
/// Because the file key and every string and stream use random values, the output
/// is intentionally not deterministic. Encryption and PDF/A are mutually
/// exclusive (PDF/A requires unencrypted files).
public struct PdfEncryptionOptions: Hashable, Sendable {
    /// User password; may be empty (the file can then be opened without a password).
    public var userPassword: String

    /// Owner password. If it is nil or empty, the user password is used.
    public var ownerPassword: String?

    /// Permissions for readers that honour them. Default: `PdfPermissions.all`.
    public var permissions: PdfPermissions

    public init(
        userPassword: String = "",
        ownerPassword: String? = nil,
        permissions: PdfPermissions = .all
    ) {
        self.userPassword = userPassword
        self.ownerPassword = ownerPassword
        self.permissions = permissions
    }
}

/// Desired PDF/A conformance (phase R).
public enum PdfAConformance: Hashable, Sendable {
    /// No PDF/A (standard PDF 1.7).
    case none
    /// PDF/A-2b (ISO 19005-2, Basic).
    case pdfA2b
    /// PDF/A-3b (ISO 19005-3, basic, allows attachments).
    case pdfA3b
}
