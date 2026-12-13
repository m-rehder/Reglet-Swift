import RegletCore

/// The parts of a Word 97–2003 binary file (MS-DOC) the reader uses: the streams, the FIB's counts and table positions,
/// the piece table with the document's text, and the character and paragraph property pages (FKPs).
/// Every offset and count comes from the file and is checked against the stream it points into. Port of the .NET
/// `DocFile`; the text is kept as UTF-16 units, one a CP.
final class DocFile {
    /// The FIB's table entries the reader uses (indices into FibRgFcLcb97).
    static let stshf = 1, plcffndRef = 2, plcffndTxt = 3, plcfandRef = 4, plcfandTxt = 5, plcfSed = 6, plcfHdd = 11,
        plcfBteChpx = 12, plcfBtePapx = 13, sttbfFfn = 15, sttbfBkmk = 21, plcfBkf = 22, plcfBkl = 23, dop = 31, clx = 33,
        grpXstAtnOwners = 36, sttbfAtnBkmk = 37, plcSpaMom = 40, plcSpaHdr = 41, plcfAtnBkf = 42, plcfAtnBkl = 43,
        plcfendRef = 46, plcfendTxt = 47, dggInfo = 50, sttbfRMark = 51, plfLst = 73, plfLfo = 74

    /// The isprm of a Prm0 (a piece's single property) to its sprm; 0 where none (MS-DOC 2.2.5.1).
    private static let prmSprms: [UInt16] = [
        0x0000, 0x0000, 0x0000, 0x0000, 0x2402, 0x2403, 0x0000, 0x2405, 0x2406, 0x2407, 0x0000, 0x0000, 0x260A, 0x0000, 0x240C, 0x0000,
        0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x2416, 0x2417, 0x0000, 0x0000, 0x0000, 0x261B, 0x0000, 0x0000,
        0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x2423, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x242A, 0x0000, 0x0000, 0x0000,
        0x0000, 0x0000, 0x2430, 0x2431, 0x0000, 0x2433, 0x2434, 0x2435, 0x2436, 0x2437, 0x2438, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000,
        0x0000, 0x0800, 0x0801, 0x0802, 0x0000, 0x0000, 0x0000, 0x0806, 0x0000, 0x0000, 0x0000, 0x080A, 0x0000, 0x2A0C, 0x0858, 0x2859,
        0x0000, 0x0000, 0x0000, 0x2A33, 0x0000, 0x0835, 0x0836, 0x0837, 0x0838, 0x0839, 0x083A, 0x083B, 0x083C, 0x0000, 0x2A3E, 0x0000,
        0x0000, 0x0000, 0x2A42, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x2A48, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000,
        0x0000, 0x0000, 0x0000, 0x2A53, 0x0854, 0x0855, 0x0856, 0x0000, 0x2640, 0x2441, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000,
    ]

    private struct Piece {
        let fc: Int
        let compressed: Bool
        let prm: Int
    }

    /// The WordDocument stream: the FIB, the text and the property pages.
    let word: [UInt8]
    /// The table stream (0Table or 1Table): styles, fonts, PLCs and the piece table.
    let table: [UInt8]
    /// The Data stream: pictures and large paragraph properties; nil when the file has none.
    let data: [UInt8]?
    /// The summary information property set (title, author and the like); nil when the file has none.
    let summary: [UInt8]?
    /// The character counts of the stories: main text, footnotes, headers, macros, comments, endnotes, text boxes, header text boxes.
    let ccp: [Int]
    private let fcLcb: [Int]
    private var pieceCps: [Int] = []
    private var pieces: [Piece] = []
    private var prcs: [[UInt8]] = []
    private var pages: [Int: [UInt8]] = [:]
    private var slices: [Int: [UInt8]] = [:]
    /// The text of every story, one UTF-16 unit a CP.
    private(set) var text: [UInt16] = []

    private init(word: [UInt8], table: [UInt8], data: [UInt8]?, summary: [UInt8]?, ccp: [Int], fcLcb: [Int]) throws {
        self.word = word
        self.table = table
        self.data = data
        self.summary = summary
        self.ccp = ccp
        self.fcLcb = fcLcb
        try readPieceTable()
        text = try readText()
    }

    /// Whether odd and even pages have their own headers (the DOP's fFacingPages).
    var facingPages: Bool {
        guard let dop = try? tableSlice(DocFile.dop), !dop.isEmpty else { return false }
        return dop[0] & 0x01 != 0
    }

    /// The first CP of a story: 0 main text, 1 footnotes, 2 headers, 4 comments, 5 endnotes.
    func storyStart(_ story: Int) -> Int { ccp.prefix(story).reduce(0, +) }

    /// Reads the streams of a DOC file and refuses what is not a Word 97–2003 document the reader can read.
    static func load(_ bytes: [UInt8]) throws -> DocFile {
        guard let word = try CompoundFile.read(bytes, "WordDocument") else {
            throw RegletError.validation("DOC: the file has no WordDocument stream.")
        }
        guard word.count >= 154, try u16(word, 0) == 0xA5EC else {
            throw RegletError.validation("DOC: the file is not a Word 97–2003 document.")
        }
        if try u16(word, 2) < 0x00C0 {
            throw RegletError.validation("DOC: Word 6.0 and Word 95 documents are not read; save them as a newer format.")
        }
        let flags = try u16(word, 10)
        if flags & 0x0100 != 0 {
            throw RegletError.validation("DOC: the document is encrypted; encrypted DOC files are not read.")
        }
        guard let table = try CompoundFile.read(bytes, flags & 0x0200 != 0 ? "1Table" : "0Table") else {
            throw RegletError.validation("DOC: the file has no table stream.")
        }

        // FibBase, then the counted arrays: FibRgW97, FibRgLw97 (the CP counts) and FibRgFcLcb (the table positions).
        var at = 32
        let csw = try u16(word, at)
        at += 2 + csw * 2
        let cslw = try u16(word, at)
        guard cslw >= 11, at + 2 + cslw * 4 + 2 <= word.count else {
            throw RegletError.validation("DOC: the file information block is truncated.")
        }
        var ccp: [Int] = []
        for index in 0..<8 { ccp.append(max(0, try i32(word, at + 2 + (3 + index) * 4))) }
        at += 2 + cslw * 4
        let pairs = try u16(word, at)
        at += 2
        var fcLcb: [Int] = []
        for index in 0..<(min(pairs, (word.count - at) / 8) * 2) { fcLcb.append(try i32(word, at + index * 4)) }

        return try DocFile(
            word: word, table: table, data: try CompoundFile.read(bytes, "Data"),
            summary: try CompoundFile.read(bytes, "\u{0005}SummaryInformation"), ccp: ccp, fcLcb: fcLcb)
    }

    /// The bytes of a FIB table entry in the table stream; empty when the file has none.
    func tableSlice(_ entry: Int) throws -> [UInt8] {
        if let known = slices[entry] { return known }
        guard entry * 2 + 1 < fcLcb.count else { return [] }
        let (fc, lcb) = (fcLcb[entry * 2], fcLcb[entry * 2 + 1])
        guard lcb > 0 else { return [] }
        guard fc >= 0, fc + lcb <= table.count else {
            throw RegletError.validation("DOC: a table of the file lies outside its table stream.")
        }
        let slice = Array(table[fc..<(fc + lcb)])
        slices[entry] = slice
        return slice
    }

    /// The offset of a FIB table entry in the table stream, for tables whose length the FIB does not give.
    func tableOffset(_ entry: Int) -> Int { entry * 2 + 1 < fcLcb.count ? fcLcb[entry * 2] : 0 }

    /// The grpprl of a piece's properties (its Prm): a Prc's sprms, or the single sprm of a Prm0.
    func pieceSprms(_ cp: Int) -> [UInt8] {
        let index = pieceAt(cp)
        guard index >= 0 else { return [] }
        let prm = pieces[index].prm
        if prm & 1 != 0 {
            let igrpprl = prm >> 1
            return igrpprl < prcs.count ? prcs[igrpprl] : []
        }
        let sprm = DocFile.prmSprms[(prm >> 1) & 0x7F]
        return sprm == 0 ? [] : [UInt8(sprm & 0xFF), UInt8(sprm >> 8), UInt8((prm >> 8) & 0xFF)]
    }

    /// The stream offset of the character at a CP.
    func fcOf(_ cp: Int) -> Int {
        let index = pieceAt(cp)
        guard index >= 0 else { return -1 }
        let piece = pieces[index]
        return piece.fc + (cp - pieceCps[index]) * (piece.compressed ? 1 : 2)
    }

    /// The character runs of a CP range, each with the grpprl of its CHPX and of its piece.
    func characterRuns(_ start: Int, _ end: Int) throws -> [(start: Int, end: Int, chpx: [UInt8], piece: [UInt8])] {
        var runs: [(start: Int, end: Int, chpx: [UInt8], piece: [UInt8])] = []
        var cp = start
        while cp < end {
            let index = pieceAt(cp)
            if index < 0 { break }
            let piece = pieces[index]
            let pieceEnd = min(end, pieceCps[index + 1])
            let width = piece.compressed ? 1 : 2
            let prm = pieceSprms(cp)
            while cp < pieceEnd {
                let fc = piece.fc + (cp - pieceCps[index]) * width
                let (chpx, runEnd) = try chpxAt(fc)
                var next = runEnd > fc ? min(pieceEnd, pieceCps[index] + min((runEnd - piece.fc + width - 1) / width, Int(Int32.max))) : pieceEnd
                next = max(next, cp + 1)
                runs.append((cp, next, chpx, prm))
                cp = next
            }
        }
        return runs
    }

    /// The style and grpprl of the paragraph whose mark is at a CP, its piece's sprms added.
    func paragraph(_ markCp: Int) throws -> (istd: Int, grpprl: [UInt8]) {
        let fc = fcOf(markCp)
        var (istd, papx) = fc < 0 ? (0, []) : try papxAt(fc)
        papx = try huge(papx)
        let prm = pieceSprms(markCp)
        return (istd, prm.isEmpty ? papx : papx + prm)
    }

    /// sprmPHugePapx, alone in a PAPX that did not fit its page: the real grpprl is in the Data stream at its offset.
    private func huge(_ papx: [UInt8]) throws -> [UInt8] {
        guard papx.count >= 6, try DocFile.u16(papx, 0) == 0x6646 else { return papx }
        let fc = try DocFile.i32(papx, 2)
        guard let data, fc >= 0, fc + 2 <= data.count else { return [] }
        let size = try DocFile.u16(data, fc)
        return fc + 2 + size <= data.count ? Array(data[(fc + 2)..<(fc + 2 + size)]) : []
    }

    private func chpxAt(_ fc: Int) throws -> ([UInt8], Int) {
        guard let page = try fkpPage(DocFile.plcfBteChpx, fc) else { return ([], -1) }
        let count = Int(page[511])
        for run in 0..<count {
            let (from, to) = (try DocFile.i32(page, run * 4), try DocFile.i32(page, (run + 1) * 4))
            if fc < from || fc >= to { continue }
            guard (count + 1) * 4 + run < 511 else { return ([], -1) }
            let offset = Int(page[(count + 1) * 4 + run]) * 2
            if offset == 0 || offset >= 511 { return ([], to) }
            let length = min(Int(page[offset]), 511 - offset - 1)
            return (Array(page[(offset + 1)..<(offset + 1 + length)]), to)
        }
        return ([], -1)
    }

    private func papxAt(_ fc: Int) throws -> (Int, [UInt8]) {
        guard let page = try fkpPage(DocFile.plcfBtePapx, fc) else { return (0, []) }
        let count = Int(page[511])
        for run in 0..<count {
            let (from, to) = (try DocFile.i32(page, run * 4), try DocFile.i32(page, (run + 1) * 4))
            if fc < from || fc >= to { continue }
            // A page has room for at most 29 paragraphs; a larger count points past it.
            guard (count + 1) * 4 + run * 13 < 511 else { return (0, []) }
            let offset = Int(page[(count + 1) * 4 + run * 13]) * 2
            if offset == 0 || offset >= 510 { return (0, []) }

            // PapxInFkp: a count of words, or 0 and the count in the next byte (MS-DOC 2.9.175).
            let cb = Int(page[offset])
            var (start, length) = cb != 0 ? (offset + 1, cb * 2 - 1) : (offset + 2, Int(page[offset + 1]) * 2)
            length = min(length, 511 - start)
            if length < 2 { return (0, []) }
            return (try DocFile.u16(page, start), Array(page[(start + 2)..<(start + length)]))
        }
        return (0, [])
    }

    /// The FKP page a bin table (PlcBteChpx or PlcBtePapx) gives for a stream offset.
    private func fkpPage(_ entry: Int, _ fc: Int) throws -> [UInt8]? {
        let plc = try tableSlice(entry)
        let count = (plc.count - 4) / 8
        guard count > 0, fc >= (try DocFile.i32(plc, 0)) else { return nil }
        var (low, high) = (0, count - 1)
        while low < high {
            let middle = (low + high + 1) / 2
            if try DocFile.i32(plc, middle * 4) <= fc { low = middle } else { high = middle - 1 }
        }
        let pn = try DocFile.i32(plc, (count + 1) * 4 + low * 4) & 0x3FFFFF
        if let page = pages[pn] { return page }
        guard (pn + 1) * 512 <= word.count else {
            throw RegletError.validation("DOC: a property page lies outside the document stream.")
        }
        let page = Array(word[(pn * 512)..<(pn * 512 + 512)])
        guard page[511] <= 101 else {
            throw RegletError.validation("DOC: a property page holds more runs than fit.")
        }
        pages[pn] = page
        return page
    }

    private func pieceAt(_ cp: Int) -> Int {
        // The last piece whose first CP is at or before cp.
        var (low, high) = (0, pieceCps.count)
        while low < high {
            let middle = (low + high) / 2
            if pieceCps[middle] <= cp { low = middle + 1 } else { high = middle }
        }
        let index = low - 1
        return index >= 0 && index < pieces.count ? index : -1
    }

    private func readPieceTable() throws {
        // The Clx: property groups (Prc, 0x01) and then the piece table (Pcdt, 0x02).
        let clx = try tableSlice(DocFile.clx)
        var at = 0
        while at < clx.count, clx[at] == 0x01 {
            let size = Int(Int16(bitPattern: UInt16(try DocFile.u16(clx, at + 1))))
            guard size >= 0, at + 3 + size <= clx.count else {
                throw RegletError.validation("DOC: the piece table's properties are truncated.")
            }
            prcs.append(Array(clx[(at + 3)..<(at + 3 + size)]))
            at += 3 + size
        }
        guard at + 5 <= clx.count, clx[at] == 0x02 else {
            throw RegletError.validation("DOC: the file has no piece table.")
        }
        let length = try DocFile.i32(clx, at + 1)
        guard length >= 4, at + 5 + length <= clx.count, (length - 4) % 12 == 0 else {
            throw RegletError.validation("DOC: the piece table is truncated.")
        }
        let plc = Array(clx[(at + 5)..<(at + 5 + length)])
        let count = (length - 4) / 12
        var cps: [Int] = []
        for index in 0...count {
            let cp = try DocFile.i32(plc, index * 4)
            guard cp >= 0, index == 0 || cp >= cps[index - 1] else {
                throw RegletError.validation("DOC: the piece table's positions are out of order.")
            }
            cps.append(cp)
        }
        guard cps[count] <= ReaderGuard.maxTextLength else {
            throw RegletError.validation("DOC: the document has more than \(ReaderGuard.maxTextLength) characters.")
        }
        for index in 0..<count {
            let descriptor = (count + 1) * 4 + index * 8
            let fc = UInt32(bitPattern: Int32(truncatingIfNeeded: try DocFile.i32(plc, descriptor + 2)))
            let compressed = fc & 0x4000_0000 != 0
            let offset = Int(fc & 0x3FFF_FFFF)
            pieces.append(Piece(fc: compressed ? offset / 2 : offset, compressed: compressed, prm: try DocFile.u16(plc, descriptor + 6)))
        }
        pieceCps = cps
    }

    private func readText() throws -> [UInt16] {
        var text: [UInt16] = []
        text.reserveCapacity(pieceCps.last ?? 0)
        for (index, piece) in pieces.enumerated() {
            let count = pieceCps[index + 1] - pieceCps[index]
            let bytes = count * (piece.compressed ? 1 : 2)
            guard piece.fc >= 0, piece.fc + bytes <= word.count else {
                throw RegletError.validation("DOC: a piece of text lies outside the document stream.")
            }
            if piece.compressed {
                text += Windows1252.decode(word[piece.fc..<(piece.fc + count)])
            } else {
                for unit in 0..<count { text.append(UInt16(word[piece.fc + unit * 2]) | UInt16(word[piece.fc + unit * 2 + 1]) << 8) }
            }
        }
        return text
    }

    static func u16(_ data: [UInt8], _ offset: Int) throws -> Int {
        guard offset >= 0, offset + 2 <= data.count else { throw RegletError.validation("DOC: a structure is truncated.") }
        return Int(data[offset]) | Int(data[offset + 1]) << 8
    }

    static func i32(_ data: [UInt8], _ offset: Int) throws -> Int {
        guard offset >= 0, offset + 4 <= data.count else { throw RegletError.validation("DOC: a structure is truncated.") }
        let value = UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24
        return Int(Int32(bitPattern: value))
    }

    /// UTF-16LE bytes as text.
    static func utf16(_ data: [UInt8], _ offset: Int, _ count: Int) -> String {
        guard count > 0, offset >= 0, offset + count * 2 <= data.count else { return "" }
        var units: [UInt16] = []
        units.reserveCapacity(count)
        for index in 0..<count { units.append(UInt16(data[offset + index * 2]) | UInt16(data[offset + index * 2 + 1]) << 8) }
        return String(decoding: units, as: UTF16.self)
    }
}
