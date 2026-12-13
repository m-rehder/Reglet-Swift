import Foundation
import RegletCore
import RegletFonts
import RegletPdf

/// A font of the layout: the canvas font it draws with and its vertical metrics.
struct CssFont {
    let canvasFont: PdfCanvasFont
    let metrics: PdfCanvasFontMetrics
    private let canvas: PdfCanvas

    init(_ canvas: PdfCanvas, _ canvasFont: PdfCanvasFont) {
        self.canvas = canvas
        self.canvasFont = canvasFont
        metrics = canvas.fontMetrics(canvasFont)
    }

    func measure(_ text: String, _ size: Double) -> Double { canvas.measureText(text, font: canvasFont, size: size) }
}

/// The fonts of the layout (as .NET `CssFonts`): a CSS family list resolved to the first family of the font collection,
/// else to a standard font (a generic family of the list preferred), measured as the PDF writer draws them.
final class CssFonts {
    private struct Key: Hashable {
        let family: String
        let bold: Bool
        let italic: Bool
    }

    private let canvas: PdfCanvas
    private let collection: FontCollection?
    private var fonts: [Key: CssFont] = [:]
    private var families: [String: String] = [:]

    init(_ canvas: PdfCanvas, _ collection: FontCollection?) {
        self.canvas = canvas
        self.collection = collection
    }

    func font(_ style: CssStyle) -> CssFont {
        let key = Key(family: family(style.fontFamily), bold: style.bold, italic: style.italic)
        if let known = fonts[key] { return known }
        let font = CssFont(canvas, PdfCanvasFont(key.family, bold: key.bold, italic: key.italic))
        fonts[key] = font
        return font
    }

    /// The family a CSS `font-family` list stands for.
    func family(_ list: String) -> String {
        if let known = families[list] { return known }
        let quotes = CharacterSet(charactersIn: "\"'")
        let names = list.split(separator: ",").map {
            CssValues.trim(CssValues.trim(String($0)).trimmingCharacters(in: quotes))
        }.filter { !$0.isEmpty }
        var found = names.map { FontFamilies.resolve($0).name }.first { collection?.contains($0) == true }

        // Without a font of the collection: the generic family of the list decides the standard font, else its first name.
        if found == nil {
            found = names.map(FontFamilies.resolve).first { $0.generic != nil }?.name ?? names.first ?? "Times New Roman"
        }
        families[list] = found!
        return found!
    }
}
