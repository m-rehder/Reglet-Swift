import RegletCore

/// The list definitions (PlfLst, each LSTF followed by its levels) and the list overrides (PlfLfo) as Word RTF's list
/// table and list override table; paragraphs refer to an override by its 1-based index, as `\ls` does.
enum DocLists {
    private static let maxLists = 4096

    static func writeRtf(_ file: DocFile) throws -> String {
        var rtf = ""
        let plf = try file.tableSlice(DocFile.plfLst)
        if plf.count >= 2 {
            let count = min(Int(Int16(truncatingIfNeeded: try DocFile.u16(plf, 0))), maxLists, (plf.count - 2) / 28)
            var at = file.tableOffset(DocFile.plfLst) + plf.count
            rtf += "{\\*\\listtable"
            for index in 0..<max(count, 0) {
                let lstf = Array(plf[(2 + index * 28)..<(2 + index * 28 + 28)])
                let simple = lstf[26] & 0x01 != 0
                rtf += "{\\list\\listtemplateid\(try DocFile.i32(lstf, 4))"
                if simple { rtf += "\\listsimple" }
                for _ in 0..<(simple ? 1 : 9) { at = try level(file.table, at, &rtf) }
                rtf += "\\listid\(try DocFile.i32(lstf, 0))}"
            }
            rtf += "}"
        }

        let lfo = try file.tableSlice(DocFile.plfLfo)
        if lfo.count >= 4 {
            let count = min(try DocFile.i32(lfo, 0), maxLists, (lfo.count - 4) / 16)
            rtf += "{\\*\\listoverridetable"
            // shortcut: the LFO's level overrides are not read (the RTF reader ignores \lfolevel); add both together.
            for index in 0..<max(count, 0) {
                rtf += "{\\listoverride\\listid\(try DocFile.i32(lfo, 4 + index * 16))\\listoverridecount0\\ls\(index + 1)}"
            }
            rtf += "}"
        }
        return rtf
    }

    /// A LVL: its LVLF, the paragraph and character sprms and the number text, as an RTF list level.
    private static func level(_ table: [UInt8], _ start: Int, _ rtf: inout String) throws -> Int {
        guard start >= 0, start + 28 <= table.count else { return table.count }
        var at = start
        let lvlf = Array(table[at..<(at + 28)])
        let startAt = try DocFile.i32(lvlf, 0)
        let (format, alignment, follow) = (Int(lvlf[4]), Int(lvlf[5]) & 0x03, Int(lvlf[15]))
        let (characterSize, paragraphSize) = (Int(lvlf[24]), Int(lvlf[25]))
        let papxStart = min(at + 28, table.count)
        let papx = Array(table[papxStart..<(papxStart + min(paragraphSize, table.count - papxStart))])
        at += 28 + paragraphSize + characterSize
        var text: [UInt16] = []
        if at + 2 <= table.count {
            let length = try DocFile.u16(table, at)
            if at + 2 + length * 2 <= table.count {
                text = (0..<length).map { UInt16(table[at + 2 + $0 * 2]) | UInt16(table[at + 3 + $0 * 2]) << 8 }
            }
            at += 2 + length * 2
        }

        var pap = Pap()
        pap.apply(papx)
        rtf += "{\\listlevel\\levelnfc\(format)\\levelnfcn\(format)\\leveljc\(alignment)\\levelfollow\(follow)\\levelstartat\(startAt)"
        let size = min(text.count, 255)
        rtf += "{\\leveltext\\'" + (size < 16 ? "0" : "") + String(size, radix: 16)
        for character in text {
            // The placeholders 0–8 stand for the levels' numbers.
            if character < 9 { rtf += "\\'0\(character)" } else { DocRtf.escape(character, &rtf) }
        }
        rtf += ";}\\fi\(pap.firstLine)\\li\(pap.left)}"
        return at
    }
}
