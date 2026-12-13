import RegletCore

/// The style sheet (STSH): each style's name, kind, base style and property groups, resolved along its bases into the
/// paragraph and character properties a paragraph of the style starts from.
final class DocStyles {
    private static let maxDepth = 32

    private struct Style {
        let sti: Int
        let kind: Int
        let base: Int
        let name: String
        let papx: [UInt8]
        let chpx: [UInt8]
    }

    private var styles: [Style?] = []
    private var paragraphs: [Int: (pap: Pap, chp: Chp)] = [:]
    private var font = 0

    init(_ file: DocFile) throws {
        let stsh = try file.tableSlice(DocFile.stshf)
        guard stsh.count >= 2 else { return }
        let header = try DocFile.u16(stsh, 0)
        guard header >= 4, 2 + header <= stsh.count else { return }
        let count = try DocFile.u16(stsh, 2)
        let baseSize = try DocFile.u16(stsh, 4)
        if header >= 18 {
            font = try DocFile.u16(stsh, 2 + 12)
        }
        var at = 2 + header
        var index = 0
        while index < count, at + 2 <= stsh.count {
            let size = try DocFile.u16(stsh, at)
            at += 2
            if size == 0 || at + size > stsh.count {
                styles.append(nil)
                at += min(size, stsh.count - at)
            } else {
                styles.append(try Self.readStyle(Array(stsh[at..<(at + size)]), baseSize))
                at += size
            }
            index += 1
        }
    }

    /// The number of style slots (istd values).
    var count: Int { styles.count }

    private func style(_ istd: Int) -> Style? { istd >= 0 && istd < styles.count ? styles[istd] : nil }

    /// A style's name; the built-in headings by their English names, which the RTF reader knows.
    func name(_ istd: Int) -> String? {
        guard let style = style(istd) else { return nil }
        return style.sti >= 1 && style.sti <= 9 ? "heading \(style.sti)" : style.name
    }

    /// Whether a style is a paragraph style.
    func isParagraph(_ istd: Int) -> Bool { style(istd)?.kind == 1 }

    /// The paragraph and character properties a paragraph of a style starts from.
    func paragraph(_ istd: Int) -> (pap: Pap, chp: Chp) { resolve(isParagraph(istd) ? istd : 0, 0) }

    /// A character style applied to the character properties of a paragraph.
    func character(_ istd: Int, _ paragraph: Chp) -> Chp? {
        var chain: [Style] = []
        var current = istd
        while chain.count < Self.maxDepth, let style = style(current), style.kind == 2 {
            chain.append(style)
            current = style.base
        }
        guard !chain.isEmpty else { return nil }
        var chp = paragraph
        for style in chain.reversed() {
            let reference = chp
            chp.apply(style.chpx, reference) { _ in nil }
        }
        return chp
    }

    private func resolve(_ istd: Int, _ depth: Int) -> (pap: Pap, chp: Chp) {
        if let known = paragraphs[istd] { return known }
        let result: (pap: Pap, chp: Chp)
        if let style = style(istd), depth <= Self.maxDepth {
            let (basePap, baseChp) = style.base >= 0 && style.base < 0xFFF && style.base != istd
                ? resolve(style.base, depth + 1) : resolve(-1, depth + 1)
            var pap = basePap
            pap.apply(style.papx)
            pap.style = istd
            var chp = baseChp
            chp.apply(style.chpx, baseChp) { _ in nil }
            result = (pap, chp)
        } else {
            var chp = Chp()
            chp.font = font
            result = (Pap(), chp)
        }
        paragraphs[istd] = result
        return result
    }

    private static func readStyle(_ std: [UInt8], _ baseSize: Int) throws -> Style {
        let sti = try DocFile.u16(std, 0) & 0x0FFF
        let kind = try DocFile.u16(std, 2) & 0x000F
        let parent = try DocFile.u16(std, 2) >> 4
        let groups = try DocFile.u16(std, 4) & 0x000F

        // The name (an Xstz: a count, the characters and a terminating zero), then the property groups, each padded to even.
        var at = baseSize
        var name = ""
        if at + 2 <= std.count {
            let length = try DocFile.u16(std, at)
            if at + 2 + length * 2 <= std.count { name = DocFile.utf16(std, at + 2, length) }
            at += 2 + (length + 1) * 2
        }
        var upx: [[UInt8]] = []
        var index = 0
        while index < groups, at + 2 <= std.count {
            let size = try DocFile.u16(std, at)
            at += 2
            if at + size > std.count { break }
            upx.append(Array(std[at..<(at + size)]))
            at += size + size % 2
            index += 1
        }

        // Paragraph styles: PAPX (with its istd) and CHPX; character styles: CHPX; table styles: TAPX, PAPX, CHPX.
        func group(_ index: Int) -> [UInt8] { index < upx.count ? upx[index] : [] }
        func papx(_ group: [UInt8]) -> [UInt8] { group.count >= 2 ? Array(group[2...]) : [] }
        let (papxBytes, chpxBytes): ([UInt8], [UInt8])
        switch kind {
        case 1: (papxBytes, chpxBytes) = (papx(group(0)), group(1))
        case 2: (papxBytes, chpxBytes) = ([], group(0))
        case 3: (papxBytes, chpxBytes) = (papx(group(1)), group(2))
        default: (papxBytes, chpxBytes) = (papx(group(0)), [])
        }
        return Style(sti: sti, kind: kind, base: parent, name: name, papx: papxBytes, chpx: chpxBytes)
    }
}
