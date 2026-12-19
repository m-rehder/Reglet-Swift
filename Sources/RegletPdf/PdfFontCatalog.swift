import RegletCore
import RegletFonts

/// Resolves fonts: caller-provided TrueType fonts are embedded (matching style
/// from the `FontCollection`, missing attributes synthetic), otherwise the default
/// fonts with WinAnsi are used.
final class PdfFontCatalog {
    private let standardFonts: PdfStandardFontManager
    private let embeddedFonts: PdfTrueTypeFontManager?
    private let embeddedSources: FontCollection?
    private let requireEmbeddedFonts: Bool
    private let requireGlyphs: Bool
    private let defaultFamily: String?
    private var handles: [String: PdfFontHandle] = [:]
    /// PDF/A forbids the standard 14 fonts. A request without an embedded font is
    /// remembered here and rethrown by the builder once the layout is done.
    private var pendingError: Error?
    private let restrictedFonts: FontCollection?
    private let handler: UnsupportedFeatureHandler?
    // Each font once, by the face itself (several restricted fonts may share an empty PostScript name).
    private var reportedRestricted: Set<ObjectIdentifier> = []

    // Each family and style is looked up once; the catalog is asked for every run of text.
    private var checkedRestricted: Set<String> = []

    init(
        _ standardFonts: PdfStandardFontManager,
        embeddedFonts: PdfTrueTypeFontManager?,
        embeddedSources: FontCollection?,
        requireEmbeddedFonts: Bool = false,
        defaultFamily: String?,
        restrictedFonts: FontCollection? = nil,
        handler: UnsupportedFeatureHandler? = nil,
        requireGlyphs: Bool = false
    ) {
        self.requireGlyphs = requireGlyphs || requireEmbeddedFonts
        self.restrictedFonts = restrictedFonts
        self.handler = handler
        self.standardFonts = standardFonts
        self.embeddedFonts = embeddedFonts
        self.embeddedSources = embeddedSources
        self.requireEmbeddedFonts = requireEmbeddedFonts
        self.defaultFamily = defaultFamily
    }

    /// The fallback families of the embedded fonts (`FontCollection.fallbackFamilies`).
    var fallbackFamilies: [String] { embeddedFonts != nil ? embeddedSources?.fallbackFamilies ?? [] : [] }

    func getFont(_ family: String?, _ bold: Bool, _ italic: Bool) -> PdfFontHandle {
        reportRestricted(family, bold, italic)
        if let embeddedFonts, let embeddedSources {
            // Without its own family, the default font is searched under the key ""
            // (e.g. for a document default installed as the empty family).
            var lookup = (family == nil || family!.isEmpty) ? "" : family!

            // Text without its own family uses the document's default family
            // (DocumentDefaults.FontFamily) if no font was registered under the empty key.
            if lookup.isEmpty, !embeddedSources.contains(lookup),
               let defaultFamily, !defaultFamily.isEmpty {
                lookup = defaultFamily
            }

            if let match = embeddedSources.match(lookup, bold: bold, italic: italic) {
                // N11: the matching style (variant file) is embedded; only attributes
                // for which no file is present are reproduced synthetically.
                let embeddedKey = "embedded:" + lookup.uppercased() + ":"
                    + (bold ? "b" : "-") + (italic ? "i" : "-")
                if let existing = handles[embeddedKey] { return existing }

                let embedded = embeddedFonts.getFont(lookup, match.face)
                let handle = PdfFontHandle(
                    resourceName: { embedded.resourceName },
                    metrics: PdfEmbeddedFontMetrics(embedded.font),
                    isEmbedded: true,
                    encode: { text in Self.encodeGlyphs(embedded, text) },
                    // An installed font whose file is gone has no glyphs: `finish()` throws that error, not the missing glyphs.
                    canEncode: { text in embedded.font.rawData.isEmpty || Self.canEncodeGlyphs(embedded.font, text) },
                    syntheticBold: match.syntheticBold,
                    syntheticItalic: match.syntheticItalic,
                    shaper: embedded.shaper,
                    recordShaped: { text, glyphs in embedded.recordShaped(text, glyphs) },
                    missingGlyph: requireGlyphs ? { [weak self] in self?.reportMissingGlyph() } : nil)
                handles[embeddedKey] = handle
                return handle
            }
        }

        if requireEmbeddedFonts {
            // PDF/A forbids the standard 14 fonts. Remember the error (thrown by
            // `finish()`) so that every call site stays non-throwing.
            if pendingError == nil {
                pendingError = RegletError.unsupported(
                    "PDF/A: text without an embedded font is not supported; provide the font "
                        + "family in PdfWriteOptions.fonts or PdfWriteOptions.fontCollection "
                        + "(empty key for the default font).")
            }
        }

        let baseFont = PdfStandardFonts.resolve(
            (family == nil || family!.isEmpty) ? defaultFamily : family, bold, italic)
        let standardKey = "standard:" + baseFont
        if let existing = handles[standardKey] { return existing }

        let handle = PdfFontHandle(
            resourceName: { [standardFonts] in standardFonts.getFont(baseFont) }, metrics: PdfStandardFontMetrics(baseFont),
            isEmbedded: false, encode: { PdfWinAnsi.encode($0) },
            canEncode: { PdfWinAnsi.canEncode($0) })
        handles[standardKey] = handle
        return handle
    }

    /// Remembers the missing glyph (thrown by `finish()`): the renderer draws text without throwing.
    private func reportMissingGlyph() {
        if pendingError == nil {
            pendingError = RegletError.unsupported(
                "PDF/A and PDF/UA: the embedded font has no glyph for a character of the text, and PDF/A and PDF/UA "
                    + "forbid drawing the replacement glyph; embed a font that contains it.")
        }
    }

    /// Reports a font whose license forbids embedding once, when text asks for its family and gets another font
    /// because of it; a restricted font the document never asks for is not reported.
    private func reportRestricted(_ family: String?, _ bold: Bool, _ italic: Bool) {
        guard let restrictedFonts, let handler else { return }
        var lookup = (family == nil || family!.isEmpty) ? "" : family!
        if lookup.isEmpty, !restrictedFonts.contains(lookup), let defaultFamily, !defaultFamily.isEmpty {
            lookup = defaultFamily
        }
        guard checkedRestricted.insert(lookup.uppercased() + (bold ? ":b" : ":-") + (italic ? "i" : "-")).inserted else { return }

        // Reported when the family has no embeddable font at all (its text falls back), or when the requested style
        // exists only as a restricted font (an embeddable style of the family is drawn instead).
        guard let restricted = restrictedFonts.match(lookup, bold: bold, italic: italic) else { return }
        let embeddable = embeddedSources?.match(lookup, bold: bold, italic: italic)
        let exact = { (match: FontMatch) in !match.syntheticBold && !match.syntheticItalic }
        guard embeddable == nil || (exact(restricted) && !exact(embeddable!)) else { return }
        guard reportedRestricted.insert(ObjectIdentifier(restricted.face)).inserted else { return }
        let name = restricted.face.postScriptName.isEmpty ? "\(restricted.face.familyName) \(restricted.face.styleName)" : restricted.face.postScriptName
        do {
            try handler.report(
                "PDF: the font '\(name)' does not permit embedding according to its license (OS/2 fsType) and is not used.")
        } catch {
            // With unsupportedContent = fail; thrown by `finish()` so that every call site stays non-throwing.
            if pendingError == nil { pendingError = error }
        }
    }

    /// Throws an error remembered while resolving fonts (PDF/A without an
    /// embedded font). Safe to call multiple times.
    func finish() throws {
        if let pendingError { throw pendingError }
    }

    private static func encodeGlyphs(_ embedded: PdfEmbeddedFont, _ text: String) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.count * 2)
        for scalar in text.unicodeScalars {
            let glyph = embedded.font.glyphId(Int(scalar.value))
            embedded.record(glyph, String(scalar))
            bytes.append(UInt8(glyph >> 8))
            bytes.append(UInt8(glyph & 0xFF))
        }
        return bytes
    }

    private static func canEncodeGlyphs(_ font: TrueTypeFont, _ text: String) -> Bool {
        for scalar in text.unicodeScalars where font.glyphId(Int(scalar.value)) == 0 {
            return false
        }
        return true
    }
}
