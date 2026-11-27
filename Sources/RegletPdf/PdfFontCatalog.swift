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
    private let defaultFamily: String?
    private var handles: [String: PdfFontHandle] = [:]
    /// PDF/A forbids the standard 14 fonts. A request without an embedded font is
    /// remembered here and rethrown by the builder once the layout is done.
    private var pendingError: Error?

    init(
        _ standardFonts: PdfStandardFontManager,
        embeddedFonts: PdfTrueTypeFontManager?,
        embeddedSources: FontCollection?,
        requireEmbeddedFonts: Bool = false,
        defaultFamily: String?
    ) {
        self.standardFonts = standardFonts
        self.embeddedFonts = embeddedFonts
        self.embeddedSources = embeddedSources
        self.requireEmbeddedFonts = requireEmbeddedFonts
        self.defaultFamily = defaultFamily
    }

    /// The fallback families of the embedded fonts (`FontCollection.fallbackFamilies`).
    var fallbackFamilies: [String] { embeddedFonts != nil ? embeddedSources?.fallbackFamilies ?? [] : [] }

    func getFont(_ family: String?, _ bold: Bool, _ italic: Bool) -> PdfFontHandle {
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
                    canEncode: { text in Self.canEncodeGlyphs(embedded.font, text) },
                    syntheticBold: match.syntheticBold,
                    syntheticItalic: match.syntheticItalic,
                    shaper: embedded.shaper,
                    recordShaped: { text, glyphs in embedded.recordShaped(text, glyphs) })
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
