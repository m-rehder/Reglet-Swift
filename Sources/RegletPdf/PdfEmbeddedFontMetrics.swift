import RegletFonts

/// Metrics of an embedded TrueType font (widths from hmtx, vertical metrics from hhea).
final class PdfEmbeddedFontMetrics: PdfFontMetrics {
    private let font: TrueTypeFont
    private let scale: Double

    init(_ font: TrueTypeFont) {
        self.font = font
        scale = 1000.0 / Double(font.unitsPerEm)
    }

    func width(_ codePoint: Int) -> Double {
        Double(font.advanceWidth(font.glyphId(codePoint))) * scale
    }

    /// Ascender from hhea (in em); baseline as in Word and LibreOffice.
    var ascentEm: Double { Double(font.ascender) / Double(font.unitsPerEm) }

    /// Descender from hhea (in em, positive).
    var descentEm: Double { -Double(font.descender) / Double(font.unitsPerEm) }

    /// Line height from hhea: ascender + descender + line gap (in em).
    var lineHeightEm: Double {
        Double(font.ascender - font.descender + font.lineGap) / Double(font.unitsPerEm)
    }
}
