/// Chooses one of the 14 PDF standard fonts (Helvetica, Times, Courier).
package enum PdfStandardFonts {
    package static func resolve(_ fontFamily: String?, _ bold: Bool, _ italic: Bool) -> String {
        let family = (fontFamily ?? "").lowercased()

        if family.contains("courier") || family.contains("mono") {
            return courier(bold, italic)
        }
        // "sans-serif", "Microsoft Sans Serif" etc. contain "serif" but are
        // sans-serif.
        if family.contains("sans") {
            return helvetica(bold, italic)
        }
        if family.contains("times") || family.contains("serif") {
            return times(bold, italic)
        }
        return helvetica(bold, italic)
    }

    private static func helvetica(_ bold: Bool, _ italic: Bool) -> String {
        switch (bold, italic) {
        case (true, true): return "Helvetica-BoldOblique"
        case (true, false): return "Helvetica-Bold"
        case (false, true): return "Helvetica-Oblique"
        default: return "Helvetica"
        }
    }

    private static func times(_ bold: Bool, _ italic: Bool) -> String {
        switch (bold, italic) {
        case (true, true): return "Times-BoldItalic"
        case (true, false): return "Times-Bold"
        case (false, true): return "Times-Italic"
        default: return "Times-Roman"
        }
    }

    private static func courier(_ bold: Bool, _ italic: Bool) -> String {
        switch (bold, italic) {
        case (true, true): return "Courier-BoldOblique"
        case (true, false): return "Courier-Bold"
        case (false, true): return "Courier-Oblique"
        default: return "Courier"
        }
    }
}
