import RegletCore

/// A font a PDF page refers to.
public struct PdfInspectedFont: Hashable, Sendable {
    /// The PostScript name without the subset prefix (`ABCDEF+`).
    public let baseName: String
    /// The font type: TrueType, Type0, Type1, Type3.
    public let subtype: String
    /// Whether the font program is in the file (FontFile, FontFile2, FontFile3, or a Type3 font).
    public let isEmbedded: Bool
    /// Whether the name carries a subset prefix.
    public let isSubset: Bool
}

/// An image XObject drawn on a page.
public struct PdfInspectedImage: Hashable, Sendable {
    /// Width in pixels (`/Width`).
    public let pixelWidth: Int
    /// Height in pixels (`/Height`).
    public let pixelHeight: Int
}

/// What a PDF page holds.
public struct PdfInspectedPage: Hashable, Sendable {
    /// Width of the media box in points.
    public let width: Double
    /// Height of the media box in points.
    public let height: Double
    /// The fonts of the page's resource dictionary. Reglet shares one resource dictionary between
    /// pages, so its pages list all fonts of the document.
    public let fonts: [PdfInspectedFont]
    /// The distinct image XObjects the page draws, also those inside form XObjects; one drawn
    /// twice counts once.
    public let images: [PdfInspectedImage]
}

/// A read-only look at the pages, fonts and images of a PDF, for tests of written files.
public struct PdfInspection: Hashable, Sendable {
    /// The pages in document order.
    public let pages: [PdfInspectedPage]

    /// Reads a PDF.
    /// - Throws: `RegletError.validation` if the PDF is invalid or the password is wrong.
    public static func read(_ input: [UInt8], options: PdfReadOptions = .default) throws -> PdfInspection {
        try ReaderGuard.run("PDF") { PdfInspection(pages: try PdfDocumentReader.inspect(input, options.password)) }
    }
}
