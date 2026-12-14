import RegletCore

/// Provides character widths and vertical layout metrics for text measurement.
protocol PdfFontMetrics {
    /// Width of a code point in 1000ths of an em.
    func width(_ codePoint: Int) -> Double
    /// Ascender in em; determines how far the baseline lies below the line start.
    var ascentEm: Double { get }
    /// Descender below the baseline in em, as a positive value.
    var descentEm: Double { get }
    /// Line height relative to the font size.
    var lineHeightEm: Double { get }
}

/// Metrics of the PDF default fonts. For the ASCII range the AFM widths are
/// used; outside it the family-specific default applies. The ascender follows
/// the fonts substituted by Office; the line height keeps the usual
/// factor 1.2, because default fonts have no font file with layout metrics.
package final class PdfStandardFontMetrics: PdfFontMetrics {
    private let widths: [Int]
    private let fallback: Double
    let ascentEm: Double
    /// Descender in em of the same hhea tables (Arial 0.212, Times New Roman 0.216, Courier New 0.300).
    let descentEm: Double

    package func width(_ codePoint: Int) -> Double {
        (32...126).contains(codePoint) ? Double(widths[codePoint - 32]) : fallback
    }

    /// Default fonts have no font file and thus no layout metrics; the line
    /// height keeps the usual factor 1.2.
    var lineHeightEm: Double { Typography.lineHeightFactor }

    package init(_ baseFont: String) {
        if baseFont.hasPrefix("Courier") {
            widths = Self.courierWidths
            fallback = 600
            ascentEm = 0.833
            descentEm = 0.300
        } else if baseFont.hasPrefix("Times") {
            widths = baseFont.contains("Bold") ? Self.timesBoldWidths : Self.timesWidths
            fallback = 500
            ascentEm = 0.891
            descentEm = 0.216
        } else {
            widths = baseFont.contains("Bold") ? Self.helveticaBoldWidths : Self.helveticaWidths
            fallback = 556
            ascentEm = 0.905
            descentEm = 0.212
        }
    }

    private static let courierWidths = [Int](repeating: 600, count: 95)

    private static let helveticaWidths: [Int] = [
        278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278,
        556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556, 1015,
        667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611,
        278, 278, 278, 469, 556, 333,
        556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833, 556, 556, 556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500,
        334, 260, 334, 584,
    ]

    private static let helveticaBoldWidths: [Int] = [
        278, 333, 474, 556, 556, 889, 722, 238, 333, 333, 389, 584, 278, 333, 278, 278,
        556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 333, 333, 584, 584, 584, 611, 975,
        722, 722, 722, 722, 667, 611, 778, 722, 278, 556, 722, 611, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611,
        333, 278, 333, 584, 556, 333,
        556, 611, 556, 611, 556, 333, 611, 611, 278, 278, 556, 278, 889, 611, 611, 611, 611, 389, 556, 333, 611, 556, 778, 556, 556, 500,
        389, 280, 389, 584,
    ]

    private static let timesWidths: [Int] = [
        250, 333, 408, 500, 500, 833, 778, 180, 333, 333, 500, 564, 250, 333, 250, 278,
        500, 500, 500, 500, 500, 500, 500, 500, 500, 500, 278, 278, 564, 564, 564, 444, 921,
        722, 667, 667, 722, 611, 556, 722, 722, 333, 389, 722, 611, 889, 722, 722, 556, 722, 667, 556, 611, 722, 722, 944, 722, 722, 611,
        333, 278, 333, 469, 500, 333,
        444, 500, 444, 500, 444, 333, 500, 500, 278, 278, 500, 278, 778, 500, 500, 500, 500, 333, 389, 278, 500, 500, 722, 500, 500, 444,
        480, 200, 480, 541,
    ]

    private static let timesBoldWidths: [Int] = [
        250, 333, 555, 500, 500, 1000, 833, 278, 333, 333, 500, 570, 250, 333, 250, 278,
        500, 500, 500, 500, 500, 500, 500, 500, 500, 500, 333, 333, 570, 570, 570, 500, 930,
        722, 667, 722, 722, 667, 611, 778, 778, 389, 500, 778, 667, 944, 722, 778, 611, 778, 722, 556, 667, 722, 722, 1000, 722, 722, 667,
        333, 278, 333, 581, 500, 333,
        500, 556, 444, 556, 444, 333, 500, 556, 278, 333, 556, 278, 833, 556, 500, 556, 556, 444, 389, 333, 556, 500, 722, 500, 500, 444,
        394, 220, 394, 520,
    ]
}

/// Measures text widths based on the font metrics.
enum PdfTextMeasurer {
    /// Width of a text in points at the given font size.
    static func measure(_ metrics: PdfFontMetrics, _ text: String, _ fontSize: Double) -> Double {
        var units = 0.0
        for scalar in text.unicodeScalars {
            units += metrics.width(Int(scalar.value))
        }
        return units * fontSize / 1000.0
    }
}

/// Writes the font objects of the default fonts (Type1, WinAnsiEncoding) once
/// and registers them as resources.
final class PdfStandardFontManager {
    private let file: PdfFileWriter
    private let resources: PdfResourceManager

    init(_ file: PdfFileWriter, _ resources: PdfResourceManager) {
        self.file = file
        self.resources = resources
    }

    /// Whether a standard font has been drawn with (it is not embedded).
    private(set) var used = false

    /// Returns the resource name (e.g. `F1`) for a default font.
    func getFont(_ baseFont: String) -> String {
        used = true
        let key = "standardfont:" + baseFont
        let objectNumber = file.registry.getOrAdd(key) {
            let number = file.reserveObject()
            file.writeObject(number) { tokens in
                tokens.writeDictionary { font in
                    font.writeName("Type"); font.writeName("Font")
                    font.writeName("Subtype"); font.writeName("Type1")
                    font.writeName("BaseFont"); font.writeName(baseFont)
                    font.writeName("Encoding"); font.writeName("WinAnsiEncoding")
                }
            }
            return number
        }
        return resources.addFont(key, objectNumber)
    }
}
