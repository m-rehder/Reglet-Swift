/// Options for reading PDF files (phase AD).
public struct PdfReadOptions: Sendable {
    /// Default options (empty password).
    public static let `default` = PdfReadOptions()

    /// User or owner password of an encrypted PDF. If it is missing, the empty
    /// password is tried; an encrypted PDF with a different password then raises
    /// `RegletError.validation`.
    public var password: String?

    /// Recovers headings, lists, tables, repeated headers/footers and indented paragraphs from the
    /// text positions (ADR-0033). Default false: paragraphs of joined lines only.
    public var recoverStructure: Bool

    /// With `recoverStructure`: turns display formulas (fractions, roots, scripts, sums, integrals) into `Equation`
    /// blocks (ADR-0034). A guess from positions and rules; default false.
    public var recoverFormulas: Bool

    public init(password: String? = nil, recoverStructure: Bool = false, recoverFormulas: Bool = false) {
        self.password = password
        self.recoverStructure = recoverStructure
        self.recoverFormulas = recoverFormulas
    }
}
