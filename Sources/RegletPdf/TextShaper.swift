import Foundation
import RegletCore
import RegletFonts

/// Shapes text for embedded TrueType fonts (phase P): splits the text per UAX #9
/// into runs, applies GSUB ligatures and Arabic contextual forms as well as GPOS
/// kerning and returns a glyph sequence in visual order.
///
/// The shaper replaces the pure `cmap` mapping only if the font has matching
/// layout features or the text must be reordered; otherwise the fast path is active.
final class TextShaper {
    private let font: TrueTypeFont
    private let layout: OpenTypeLayout?
    private let scale: Double
    private let kerning: Bool
    private let ligatures: Bool

    /// Without `kerning` no GPOS kerning, without `ligatures` no standard ligatures (the required Arabic
    /// forms stay).
    init(_ font: TrueTypeFont, _ layout: OpenTypeLayout?, kerning: Bool = true, ligatures: Bool = true) {
        self.font = font
        self.layout = layout
        scale = 1000.0 / Double(font.unitsPerEm)
        self.kerning = kerning
        self.ligatures = ligatures
    }

    /// The same shaper without kerning; itself when it does not kern.
    func withoutKerning() -> TextShaper {
        kerning ? TextShaper(font, layout, kerning: false, ligatures: ligatures) : self
    }

    /// Script of a text (Arabic, Hebrew or Latin).
    static func detectScript(_ codePoints: [Int]) -> UInt32 {
        for codePoint in codePoints {
            if ArabicJoining.isArabicScript(codePoint) {
                return OpenTypeLayout.scriptArabic
            }
            if (0x0590...0x05FF).contains(codePoint) || (0xFB1D...0xFB4F).contains(codePoint) {
                return OpenTypeLayout.scriptHebrew
            }
        }
        return OpenTypeLayout.scriptLatin
    }

    /// Shapes a text and arranges it according to UAX #9.
    func shape(_ text: String, levels: [UInt8]? = nil) -> [ShapedGlyph]? {
        if text.isEmpty { return nil }
        let codePoints = text.unicodeScalars.map { Int($0.value) }
        if let levels, levels.count == codePoints.count {
            return shape(codePoints, levels, rightToLeftBase: false)
        }
        return shape(codePoints, BidiAlgorithm.paragraphLevel(codePoints))
    }

    /// Shapes code points with the given paragraph direction (0 = LTR, 1 = RTL).
    func shape(_ codePoints: [Int], _ baseLevel: Int) -> [ShapedGlyph]? {
        let resolved = BidiAlgorithm.resolve(codePoints, paragraphLevel: baseLevel)
        return shape(codePoints, resolved.levels, rightToLeftBase: (baseLevel & 1) == 1)
    }

    private func shape(_ codePoints: [Int], _ levels: [UInt8], rightToLeftBase: Bool) -> [ShapedGlyph]? {
        let runs = Self.buildRuns(levels)

        var hasWork = rightToLeftBase
        for run in runs {
            hasWork = hasWork || (run.level & 1) == 1
                || hasFeatures(Self.detectScript(Array(codePoints[run.start...run.end])))
        }

        if !hasWork { return nil }

        var shaped: [[ShapedGlyph]] = []
        shaped.reserveCapacity(runs.count)
        for run in runs {
            let slice = Array(codePoints[run.start...run.end])
            shaped.append(shapeRun(slice, Self.detectScript(slice), (run.level & 1) == 1, run.start))
        }

        let runLevels = runs.map { UInt8($0.level) }
        let order = BidiAlgorithm.reorderVisual(runLevels)
        var result: [ShapedGlyph] = []
        for runIndex in order {
            result.append(contentsOf: shaped[runIndex])
        }
        return result
    }

    /// Total width of a shaped sequence in 1000ths of an em.
    func measure(_ glyphs: [ShapedGlyph]) -> Double {
        glyphs.reduce(0) { $0 + $1.advance + $1.kern }
    }

    private static func buildRuns(_ levels: [UInt8]) -> [(start: Int, end: Int, level: Int)] {
        var runs: [(start: Int, end: Int, level: Int)] = []
        var start = 0
        var index = 1
        while index <= levels.count {
            if index == levels.count || levels[index] != levels[start] {
                runs.append((start, index - 1, Int(levels[start])))
                start = index
            }
            index += 1
        }
        return runs
    }

    private func hasFeatures(_ script: UInt32) -> Bool {
        guard let layout else { return false }
        if kerning, !layout.featureLookups(gpos: true, script, OpenTypeLayout.featureKern).isEmpty {
            return true
        }
        if ligatures, !layout.featureLookups(gpos: false, script, OpenTypeLayout.featureLiga).isEmpty {
            return true
        }
        if script != OpenTypeLayout.scriptArabic {
            return false
        }
        for feature in [
            OpenTypeLayout.featureIsol, OpenTypeLayout.featureInit, OpenTypeLayout.featureMedi,
            OpenTypeLayout.featureFina, OpenTypeLayout.featureRlig,
        ] where !layout.featureLookups(gpos: false, script, feature).isEmpty {
            return true
        }
        return false
    }

    private func shapeRun(
        _ codePoints: [Int], _ script: UInt32, _ rightToLeft: Bool, _ runStart: Int
    ) -> [ShapedGlyph] {
        var glyphs: [UInt16] = []
        var sources: [Int] = []
        glyphs.reserveCapacity(codePoints.count)
        sources.reserveCapacity(codePoints.count)

        // The source code point of every glyph (index into the whole text); a
        // ligature keeps the index of its first component.
        for index in 0..<codePoints.count {
            let codePoint = codePoints[index]
            let mirror = rightToLeft ? BidiData.mirror(codePoint).map(font.glyphId) ?? 0 : 0
            glyphs.append(mirror != 0 ? mirror : font.glyphId(codePoint))
            sources.append(runStart + index)
        }

        let formLookups = script == OpenTypeLayout.scriptArabic ? resolveFormLookups() : [:]
        if !formLookups.isEmpty {
            applyForms(codePoints, &glyphs, formLookups)
        }

        for lookup in resolveLigatureLookups(script) {
            applyLigature(&glyphs, &sources, lookup)
        }

        let kern = computeKerning(glyphs, kerning ? layout?.featureLookups(
            gpos: true, script, OpenTypeLayout.featureKern) ?? [] : [])
        return buildResult(glyphs, sources, kern, rightToLeft)
    }

    private func resolveFormLookups() -> [ArabicJoining.ContextForm: [Int]] {
        guard let layout else { return [:] }
        let features: [(ArabicJoining.ContextForm, UInt32)] = [
            (.isolated, OpenTypeLayout.featureIsol),
            (.initial, OpenTypeLayout.featureInit),
            (.medial, OpenTypeLayout.featureMedi),
            (.final, OpenTypeLayout.featureFina),
        ]

        var result: [ArabicJoining.ContextForm: [Int]] = [:]
        for (form, feature) in features {
            let lookups = layout.featureLookups(
                gpos: false, OpenTypeLayout.scriptArabic, feature)
            if !lookups.isEmpty {
                result[form] = lookups
            }
        }
        return result
    }

    private func resolveLigatureLookups(_ script: UInt32) -> [Int] {
        guard let layout else { return [] }
        var result: [Int] = []
        if script == OpenTypeLayout.scriptArabic {
            result.append(contentsOf: layout.featureLookups(
                gpos: false, script, OpenTypeLayout.featureRlig))
        }
        if ligatures {
            result.append(contentsOf: layout.featureLookups(gpos: false, script, OpenTypeLayout.featureLiga))
        }
        return result
    }

    private func applyForms(
        _ codePoints: [Int], _ glyphs: inout [UInt16],
        _ formLookups: [ArabicJoining.ContextForm: [Int]]
    ) {
        guard let layout else { return }
        let forms = ArabicJoining.resolveForms(codePoints)
        for index in 0..<glyphs.count {
            guard forms[index] != .none, let lookups = formLookups[forms[index]] else { continue }
            for lookup in lookups {
                if let substitute = layout.trySingleSubstitute(lookup, glyphs[index]) {
                    glyphs[index] = substitute
                }
            }
        }
    }

    private func applyLigature(_ glyphs: inout [UInt16], _ sources: inout [Int], _ lookup: Int) {
        guard let layout else { return }
        var index = 0
        while index < glyphs.count {
            if let (ligature, components) = layout.tryLigature(glyphs, index, lookup), components >= 2 {
                glyphs[index] = ligature
                glyphs.removeSubrange((index + 1)..<(index + components))
                sources.removeSubrange((index + 1)..<(index + components))
            }
            index += 1
        }
    }

    private func computeKerning(_ glyphs: [UInt16], _ kernLookups: [Int]) -> [Double] {
        var kern = [Double](repeating: 0, count: glyphs.count)
        guard let layout, !kernLookups.isEmpty else { return kern }

        for index in 0..<(glyphs.count - 1) {
            for lookup in kernLookups {
                if let value = layout.tryKern(lookup, glyphs[index], glyphs[index + 1]) {
                    kern[index] += value.xAdvance
                }
            }
        }
        return kern
    }

    private func buildResult(
        _ glyphs: [UInt16], _ sources: [Int], _ kern: [Double], _ rightToLeft: Bool
    ) -> [ShapedGlyph] {
        var result: [ShapedGlyph] = []
        result.reserveCapacity(glyphs.count)
        for index in 0..<glyphs.count {
            let advance = Double(font.advanceWidth(glyphs[index])) * scale
            let kernAfter = index < kern.count ? kern[index] * scale : 0
            result.append(ShapedGlyph(
                glyphId: glyphs[index], advance: advance, kern: kernAfter,
                offsetX: 0, offsetY: 0, cluster: sources[index]))
        }

        if rightToLeft {
            result.reverse()
        }
        return result
    }
}
