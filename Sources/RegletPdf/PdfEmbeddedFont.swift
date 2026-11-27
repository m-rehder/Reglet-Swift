import RegletCore
import RegletFonts

/// An embedded TrueType style. The PDF objects are reserved when the font is
/// first used and written at the end of the document
/// (`PdfTrueTypeFontManager.finish`): only then is known which glyphs were
/// actually drawn, so the subset can never miss a glyph.
final class PdfEmbeddedFont {
    private var usedGlyphs: Set<UInt16> = []
    private var glyphText: [UInt16: String] = [:]

    let face: FontFace
    let font: TrueTypeFont
    let layout: OpenTypeLayout?
    let shaper: TextShaper?

    let fontFileObject: Int
    let descriptorObject: Int
    let cidFontObject: Int
    let type0Object: Int
    let toUnicodeObject: Int
    let resourceName: String

    init(
        face: FontFace, font: TrueTypeFont, layout: OpenTypeLayout?, shaper: TextShaper?,
        fontFileObject: Int, descriptorObject: Int, cidFontObject: Int, type0Object: Int,
        toUnicodeObject: Int, resourceName: String
    ) {
        self.face = face
        self.font = font
        self.layout = layout
        self.shaper = shaper
        self.fontFileObject = fontFileObject
        self.descriptorObject = descriptorObject
        self.cidFontObject = cidFontObject
        self.type0Object = type0Object
        self.toUnicodeObject = toUnicodeObject
        self.resourceName = resourceName
    }

    /// The glyphs written into content streams.
    var glyphs: Set<UInt16> { usedGlyphs }

    /// The text each used glyph stands for (ToUnicode); ligatures map to several characters.
    var texts: [UInt16: String] { glyphText }

    /// Records a drawn glyph and the text it represents (the first mapping wins).
    func record(_ glyph: UInt16, _ text: String) {
        usedGlyphs.insert(glyph)
        if glyph != 0, !text.isEmpty {
            if glyphText[glyph] == nil { glyphText[glyph] = text }
        }
    }

    /// Records shaped glyphs. Glyphs of one cluster share their source text: the
    /// first glyph of a cluster maps to the cluster's characters (a ligature maps
    /// to all of them).
    func recordShaped(_ text: String, _ glyphs: [ShapedGlyph]) {
        let codePoints = text.unicodeScalars.map { String($0) }
        let clusterStarts = Array(Set(glyphs.map(\.cluster))).sorted()
        var mapped: Set<Int> = []
        for glyph in glyphs {
            var clusterText = ""
            if mapped.insert(glyph.cluster).inserted, glyph.cluster >= 0, glyph.cluster < codePoints.count {
                let next = clusterStarts.first { $0 > glyph.cluster } ?? codePoints.count
                let count = max(1, next - glyph.cluster)
                clusterText = codePoints[glyph.cluster..<min(codePoints.count, glyph.cluster + count)]
                    .joined()
                if count == 1, let source = clusterText.unicodeScalars.first.map({ Int($0.value) }),
                   let mirror = BidiData.mirror(source),
                   font.glyphId(source) != glyph.glyphId,
                   font.glyphId(mirror) == glyph.glyphId,
                   let mirrored = Unicode.Scalar(mirror) {
                    clusterText = String(mirrored)
                }
            }

            record(glyph.glyphId, clusterText)
        }
    }
}
