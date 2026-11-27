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

    init(
        resourceName: @escaping () -> String, metrics: PdfFontMetrics, isEmbedded: Bool,
        encode: @escaping (String) throws -> [UInt8], canEncode: @escaping (String) -> Bool,
        syntheticBold: Bool = false, syntheticItalic: Bool = false,
        shaper: TextShaper? = nil, recordShaped: ((String, [ShapedGlyph]) -> Void)? = nil
    ) {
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
            shaper: plain, recordShaped: recordShaped)
        unkerned = handle
        return handle
    }

    func encode(_ text: String) throws -> [UInt8] { try encode(text) }

    func canEncode(_ text: String) -> Bool { canEncode(text) }

    /// True if the font can shape text (GSUB/GPOS present, phase P).
    var hasShaping: Bool { shaper != nil }

    /// Shapes text into a glyph sequence in visual order (UAX #9).
    func shape(_ text: String, _ levels: [UInt8]? = nil) -> [ShapedGlyph]? {
        shaper?.shape(text, levels: levels)
    }

    /// Records shaped glyphs that are written into a content stream (subset, ToUnicode).
    func recordShapedGlyphs(_ text: String, _ glyphs: [ShapedGlyph]) {
        recordShaped?(text, glyphs)
    }

    /// Measures text in points. If a shaper is present, ligatures and kerning are
    /// taken into account so that wrap and output agree.
    func measure(_ text: String, _ fontSize: Double) -> Double {
        guard let shaper else {
            return PdfTextMeasurer.measure(metrics, text, fontSize)
        }
        guard let glyphs = shaper.shape(text) else {
            return PdfTextMeasurer.measure(metrics, text, fontSize)
        }
        return shaper.measure(glyphs) * fontSize / 1000.0
    }
}
