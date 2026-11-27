import RegletCore

/// Editing protection of a DOCX document, stored in `settings.xml` as
/// `w:documentProtection`. This is protection without encryption; the user can
/// remove it.
public enum DocxProtection: CaseIterable, Sendable {
    /// No protection.
    case none
    /// Read-only: editing is blocked.
    case readOnly
    /// Only comments may be added.
    case comments
    /// Only tracked changes are allowed.
    case trackedChanges
    /// Only form fields may be filled.
    case forms
}
