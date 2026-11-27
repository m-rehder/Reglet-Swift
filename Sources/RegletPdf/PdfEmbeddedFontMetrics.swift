import RegletFonts

/// Metrics of an embedded TrueType font: widths from hmtx, vertical metrics from hhea. An East Asian font
/// (`TrueTypeFont.isEastAsian`) takes Word's single line instead: 1.3 times its Windows ascent and descent (OS/2
/// `usWinAscent` + `usWinDescent`), the extra room half above and half below the text. Measured in Word for Windows
/// with 13 Chinese, Japanese and Korean fonts, from SimSun (1.30 em) to Meiryo (1.95 em).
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

    /// The share of the Windows height Word adds above and below the text of an East Asian font.
    private static let eastAsianExtra = 0.15

    private var eastAsianLine: Bool { font.isEastAsian && font.winAscent + font.winDescent > 0 }

    private var windows: Double { Double(font.winAscent + font.winDescent) }

    /// Ascender from hhea (in em); baseline as in Word and LibreOffice.
    var ascentEm: Double {
        eastAsianLine
            ? (Double(font.winAscent) + Self.eastAsianExtra * windows) / Double(font.unitsPerEm)
            : Double(font.ascender) / Double(font.unitsPerEm)
    }

    /// Descender from hhea (in em, positive).
    var descentEm: Double {
        eastAsianLine
            ? (Double(font.winDescent) + Self.eastAsianExtra * windows) / Double(font.unitsPerEm)
            : -Double(font.descender) / Double(font.unitsPerEm)
    }

    /// Line height from hhea: ascender + descender + line gap (in em).
    var lineHeightEm: Double {
        eastAsianLine
            ? (1 + 2 * Self.eastAsianExtra) * windows / Double(font.unitsPerEm)
            : Double(font.ascender - font.descender + font.lineGap) / Double(font.unitsPerEm)
    }
}
