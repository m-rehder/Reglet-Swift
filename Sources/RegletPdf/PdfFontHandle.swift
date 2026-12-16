import RegletCore
import RegletFonts

/// A resolved font: resource name, metrics and encoding.
final class PdfFontHandle {
    // The resource is registered on first use, so a font that is only measured is not written.
    private let makeResourceName: () -> String
    private(set) lazy var resourceName: String = makeResourceName()
    let metrics: PdfFontMetrics
    let isEmbedded: Bool
    let syntheticBold: Bool
    let syntheticItalic: Bool
    private let encode: (String) throws -> [UInt8]
    private let canEncode: (String) -> Bool
    private let shaper: TextShaper?
    private let recordShaped: ((String, [ShapedGlyph]) -> Void)?
    // PDF/A and PDF/UA forbid the replacement glyph: called for text the embedded font cannot draw (nil: no check).
    private let missingGlyph: (() -> Void)?

    init(
        resourceName: @escaping () -> String, metrics: PdfFontMetrics, isEmbedded: Bool,
        encode: @escaping (String) throws -> [UInt8], canEncode: @escaping (String) -> Bool,
        syntheticBold: Bool = false, syntheticItalic: Bool = false,
        shaper: TextShaper? = nil, recordShaped: ((String, [ShapedGlyph]) -> Void)? = nil,
        missingGlyph: (() -> Void)? = nil
    ) {
        self.missingGlyph = missingGlyph
        makeResourceName = resourceName
        self.metrics = metrics
        self.isEmbedded = isEmbedded
        self.syntheticBold = syntheticBold
        self.syntheticItalic = syntheticItalic
        self.encode = encode
        self.canEncode = canEncode
        self.shaper = shaper
        self.recordShaped = recordShaped
    }

    private var unkerned: PdfFontHandle?

    /// The same font drawn and measured without kerning (a run below its kerning threshold); itself
    /// when it does not kern.
    func withoutKerning() -> PdfFontHandle {
        if let unkerned { return unkerned }
        guard let shaper else { return self }
        let plain = shaper.withoutKerning()
        if plain === shaper { return self }
        let handle = PdfFontHandle(
            // Shares the original's resource; weak so the cached copy forms no cycle.
            resourceName: { [weak self, makeResourceName] in self?.resourceName ?? makeResourceName() },
            metrics: metrics, isEmbedded: isEmbedded,
            encode: encode, canEncode: canEncode, syntheticBold: syntheticBold, syntheticItalic: syntheticItalic,
            shaper: plain, recordShaped: recordShaped, missingGlyph: missingGlyph)
        unkerned = handle
        return handle
    }

    func encode(_ text: String) throws -> [UInt8] {
        let visible = visible(text)
        if let missingGlyph, !canEncode(visible) { missingGlyph() }
        return try encode(visible)
    }

    func canEncode(_ text: String) -> Bool { canEncode(visible(text)) }

    /// Characters that show nothing: a font without a glyph for them would draw its replacement box.
    private static func isInvisible(_ value: UInt32) -> Bool {
        switch value {
        case 0..<0x20, 0x7F...0x9F, 0xAD, 0x34F, 0x61C, 0x180E, 0x200B...0x200F, 0x2028...0x202E, 0x2060...0x206F,
             0xFE00...0xFE0F, 0xFEFF, 0xE0000...0xE0FFF:
            return true
        default:
            return false
        }
    }

    private func isDropped(_ scalar: Unicode.Scalar) -> Bool { Self.isInvisible(scalar.value) && !canEncode(String(scalar)) }

    /// The text without invisible characters the font cannot draw; a font's own glyphs (joiners) stay.
    private func visible(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isDropped) else { return text }
        var result = String.UnicodeScalarView()
        result.append(contentsOf: text.unicodeScalars.filter { !isDropped($0) })
        return String(result)
    }

    /// True if the font can shape text (GSUB/GPOS present, phase P).
    var hasShaping: Bool { shaper != nil }

    /// Shapes text into a glyph sequence in visual order (UAX #9).
    func shape(_ text: String, _ levels: [UInt8]? = nil) -> [ShapedGlyph]? {
        guard let shaper else { return nil }
        let kept = levels.map { levels in zip(text.unicodeScalars, levels).filter { !isDropped($0.0) }.map(\.1) }
        return shaper.shape(visible(text), levels: kept)
    }

    /// Records shaped glyphs that are written into a content stream (subset, ToUnicode).
    func recordShapedGlyphs(_ text: String, _ glyphs: [ShapedGlyph]) {
        if let missingGlyph, glyphs.contains(where: { $0.glyphId == 0 }) { missingGlyph() }
        recordShaped?(visible(text), glyphs)
    }

    /// Measures text in points. If a shaper is present, ligatures and kerning are
    /// taken into account so that wrap and output agree.
    func measure(_ text: String, _ fontSize: Double) -> Double {
        let text = visible(text)
        guard let shaper else {
            return PdfTextMeasurer.measure(metrics, text, fontSize)
        }
        guard let glyphs = shaper.shape(text) else {
            return PdfTextMeasurer.measure(metrics, text, fontSize)
        }
        return shaper.measure(glyphs) * fontSize / 1000.0
    }
}
