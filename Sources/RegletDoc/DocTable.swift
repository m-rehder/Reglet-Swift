import RegletCore

/// A table row's properties (TAP), read from the grpprl of the row's end mark: the cell edges, merges, alignment,
/// borders and shading, and the row's header flag and height. `writeRtf` gives them as a Word RTF row definition.
struct Tap {
    private static let maxCells = 63

    private struct Cell {
        var horizontalMerge = 0, verticalMerge = 0, verticalAlignment = 0
        var background: Int?
        var borders: [DocBorder?] = [nil, nil, nil, nil]
    }

    private var cells: [Cell] = []
    private var table: [DocBorder?] = Array(repeating: nil, count: 6)
    private var edges: [Int] = []
    private var gap = 0, left = 0, height = 0, alignment = 0
    private var header = false, cantSplit = false

    static func read(_ grpprl: [UInt8]) -> Tap {
        var tap = Tap()
        for (sprm, at, length) in Sprms.read(grpprl) { tap.apply(grpprl, sprm, at, length) }
        return tap
    }

    private mutating func apply(_ grpprl: [UInt8], _ sprm: Int, _ at: Int, _ length: Int) {
        switch sprm {
        case 0xD608:
            defineCells(Array(grpprl[(at + 2)..<(at + length)]))
        case 0x3404: header = grpprl[at] != 0
        case 0x3403, 0x3466: cantSplit = grpprl[at] != 0
        case 0x9407: height = Sprms.short(grpprl, at)
        case 0x5400, 0x548A: alignment = Sprms.word(grpprl, at)
        case 0x9601: left = Sprms.short(grpprl, at)
        case 0x9602: gap = Sprms.short(grpprl, at)
        case 0xD613:
            let borders = Sprms.variable(grpprl, at, length)
            var side = 0
            while side < 6, (side + 1) * 8 <= borders.count {
                table[side] = DocBorder.from(Array(borders[(side * 8)..<(side * 8 + 8)]))
                side += 1
            }
        case 0xD605:
            let borders = Sprms.variable(grpprl, at, length)
            var side = 0
            while side < 6, (side + 1) * 4 <= borders.count {
                if table[side] == nil { table[side] = DocBorder.from80(Array(borders[(side * 4)..<(side * 4 + 4)])) }
                side += 1
            }
        case 0xD612, 0xD670: shade(Sprms.variable(grpprl, at, length), 0, 10)
        case 0xD616, 0xD671: shade(Sprms.variable(grpprl, at, length), 22, 10)
        case 0xD60C, 0xD672: shade(Sprms.variable(grpprl, at, length), 44, 10)
        case 0xD609: shade(Sprms.variable(grpprl, at, length), 0, 2)
        case 0xD62B:
            let merge = Sprms.variable(grpprl, at, length)
            if merge.count >= 2, Int(merge[0]) < cells.count { cells[Int(merge[0])].verticalMerge = Int(merge[1]) }
        case 0xD62F, 0xD620:
            setBorders(Sprms.variable(grpprl, at, length), wide: sprm == 0xD62F)
        case 0x5624:
            let (first, limit) = (Int(grpprl[at]), Int(grpprl[at + 1]))
            var cell = first
            while cell < limit, cell < cells.count {
                cells[cell].horizontalMerge = cell == first ? 1 : 2
                cell += 1
            }
        default:
            break
        }
    }

    /// sprmTDefTable: the cell count, the edges and a TC80 per cell (flags, width, four BRC80).
    private mutating func defineCells(_ operand: [UInt8]) {
        guard !operand.isEmpty else { return }
        let count = min(Int(operand[0]), Self.maxCells)
        guard operand.count >= 1 + (count + 1) * 2 else { return }
        edges = (0...count).map { Sprms.short(operand, 1 + $0 * 2) }
        cells.removeAll()
        var at = 1 + (count + 1) * 2
        for _ in 0..<count {
            var cell = Cell()
            if at + 20 <= operand.count {
                let flags = Sprms.word(operand, at)
                cell.horizontalMerge = flags & 0x03
                cell.verticalMerge = (flags >> 5) & 0x03
                cell.verticalAlignment = (flags >> 7) & 0x03
                for side in 0..<4 { cell.borders[side] = DocBorder.from80(Array(operand[(at + 4 + side * 4)..<(at + 8 + side * 4)])) }
            }
            cells.append(cell)
            at += 20
        }
    }

    private mutating func shade(_ operand: [UInt8], _ first: Int, _ size: Int) {
        var index = 0
        while (index + 1) * size <= operand.count, first + index < cells.count {
            let shd = Array(operand[(index * size)..<((index + 1) * size)])
            cells[first + index].background = size == 10 ? DocColors.fromShd(shd) : DocColors.fromShd80(Sprms.word(shd, 0))
            index += 1
        }
    }

    /// sprmTSetBrc(80): a border for some sides of a range of cells.
    private mutating func setBorders(_ operand: [UInt8], wide: Bool) {
        guard operand.count >= (wide ? 11 : 7) else { return }
        let border = wide ? DocBorder.from(Array(operand[3..<11])) : DocBorder.from80(Array(operand[3..<7]))
        var cell = Int(operand[0])
        while cell < Int(operand[1]), cell < cells.count {
            for side in 0..<4 where Int(operand[2]) & (1 << side) != 0 { cells[cell].borders[side] = border }
            cell += 1
        }
    }

    /// The row definition in Word's RTF: \trowd and its properties, then each cell's and its right edge.
    func writeRtf(firstRow: Bool, lastRow: Bool, color: (Int?) -> Int) -> String {
        var rtf = "\\trowd\\trgaph\(gap)\\trleft\(edges.first ?? left)"
        if header { rtf += "\\trhdr" }
        if cantSplit { rtf += "\\trkeep" }
        if height != 0 { rtf += "\\trrh\(height)" }
        rtf += alignment == 1 ? "\\trqc" : alignment == 2 ? "\\trqr" : ""
        let sides = ["\\clbrdrt", "\\clbrdrl", "\\clbrdrb", "\\clbrdrr"]
        for (index, cell) in cells.enumerated() {
            rtf += cell.verticalMerge == 3 ? "\\clvmgf" : cell.verticalMerge == 1 || cell.verticalMerge == 2 ? "\\clvmrg" : ""
            rtf += cell.horizontalMerge == 1 ? "\\clmgf" : cell.horizontalMerge == 2 ? "\\clmrg" : ""
            rtf += cell.verticalAlignment == 1 ? "\\clvertalc" : cell.verticalAlignment == 2 ? "\\clvertalb" : "\\clvertalt"

            // A cell without a border of its own takes the table's: the outer edge, or the inside one between cells.
            let fallback = [firstRow ? table[0] : table[4], index == 0 ? table[1] : table[5], lastRow ? table[2] : table[4] ?? table[2], index == cells.count - 1 ? table[3] : table[5]]
            for side in 0..<4 {
                let own = cell.borders[side].flatMap { $0.type != 0 ? $0 : nil }
                if let border = own ?? fallback[side], border.isVisible {
                    rtf += sides[side] + DocRtf.border(border, color)
                }
            }
            if let background = cell.background { rtf += "\\clcbpat\(color(background))" }
            rtf += "\\cellx\(index + 1 < edges.count ? edges[index + 1] : (index + 1) * 1440)"
        }
        return rtf
    }
}
