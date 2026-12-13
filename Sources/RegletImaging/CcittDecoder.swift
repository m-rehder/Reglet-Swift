import Foundation

/// The CCITTFaxDecode filter (ADR-0053 phase 7c), port of the .NET `CcittDecoder`: Group 3 one-dimensional (with or
/// without EOLs, byte-aligned or not), Group 3 two-dimensional and Group 4 (ITU-T T.4 and T.6). The output is one bit a
/// pixel, rows of whole bytes, 0 for black unless `/BlackIs1`. Damaged data ends the image there; the rows not decoded
/// stay white.
enum CcittDecoder {
    // The 2D modes other than vertical (whose values are their offsets, −3 to 3).
    private static let pass = 100
    private static let horizontal = 101
    private static let extension_ = 102

    // ITU-T T.4, tables 1 to 3 and T.6, table 1: run lengths by colour (terminating and make-up codes) and the 2D modes.
    private static let whiteTerminating: [String] = [
        "00110101", "000111", "0111", "1000", "1011", "1100", "1110", "1111", "10011", "10100", "00111", "01000",
        "001000", "000011", "110100", "110101", "101010", "101011", "0100111", "0001100", "0001000", "0010111",
        "0000011", "0000100", "0101000", "0101011", "0010011", "0100100", "0011000", "00000010", "00000011",
        "00011010", "00011011", "00010010", "00010011", "00010100", "00010101", "00010110", "00010111", "00101000",
        "00101001", "00101010", "00101011", "00101100", "00101101", "00000100", "00000101", "00001010", "00001011",
        "01010010", "01010011", "01010100", "01010101", "00100100", "00100101", "01011000", "01011001", "01011010",
        "01011011", "01001010", "01001011", "00110010", "00110011", "00110100",
    ]

    private static let whiteMakeUp: [String] = [
        "11011", "10010", "010111", "0110111", "00110110", "00110111", "01100100", "01100101", "01101000",
        "01100111", "011001100", "011001101", "011010010", "011010011", "011010100", "011010101", "011010110",
        "011010111", "011011000", "011011001", "011011010", "011011011", "010011000", "010011001", "010011010",
        "011000", "010011011",
    ]

    private static let blackTerminating: [String] = [
        "0000110111", "010", "11", "10", "011", "0011", "0010", "00011", "000101", "000100", "0000100", "0000101",
        "0000111", "00000100", "00000111", "000011000", "0000010111", "0000011000", "0000001000", "00001100111",
        "00001101000", "00001101100", "00000110111", "00000101000", "00000010111", "00000011000", "000011001010",
        "000011001011", "000011001100", "000011001101", "000001101000", "000001101001", "000001101010",
        "000001101011", "000011010010", "000011010011", "000011010100", "000011010101", "000011010110",
        "000011010111", "000001101100", "000001101101", "000011011010", "000011011011", "000001010100",
        "000001010101", "000001010110", "000001010111", "000001100100", "000001100101", "000001010010",
        "000001010011", "000000100100", "000000110111", "000000111000", "000000100111", "000000101000",
        "000001011000", "000001011001", "000000101011", "000000101100", "000001011010", "000001100110",
        "000001100111",
    ]

    private static let blackMakeUp: [String] = [
        "0000001111", "000011001000", "000011001001", "000001011011", "000000110011", "000000110100", "000000110101",
        "0000001101100", "0000001101101", "0000001001010", "0000001001011", "0000001001100", "0000001001101",
        "0000001110010", "0000001110011", "0000001110100", "0000001110101", "0000001110110", "0000001110111",
        "0000001010010", "0000001010011", "0000001010100", "0000001010101", "0000001011010", "0000001011011",
        "0000001100100", "0000001100101",
    ]

    private static let extendedMakeUp: [String] = [
        "00000001000", "00000001100", "00000001101", "000000010010", "000000010011", "000000010100", "000000010101",
        "000000010110", "000000010111", "000000011100", "000000011101", "000000011110", "000000011111",
    ]

    private static let white = CodeTable(runs(whiteTerminating, whiteMakeUp))
    private static let black = CodeTable(runs(blackTerminating, blackMakeUp))

    /// The 2D modes: the vertical ones by their offset (−3 to 3), pass, horizontal and extension.
    private static let modes = CodeTable([
        ("1", 0), ("011", 1), ("000011", 2), ("0000011", 3), ("010", -1), ("000010", -2), ("0000010", -3),
        ("0001", pass), ("001", horizontal), ("0000001", extension_),
    ])

    /// Codes by length: for each length up to 13 bits, the value of each code or `Int.min`.
    private struct CodeTable {
        var byLength: [[Int]]

        init(_ codes: [(String, Int)]) {
            byLength = (0...13).map { [Int](repeating: Int.min, count: 1 << $0) }
            for (code, value) in codes { byLength[code.count][Int(code, radix: 2)!] = value }
        }
    }

    private static func runs(_ terminating: [String], _ makeUp: [String]) -> [(String, Int)] {
        terminating.enumerated().map { ($1, $0) } + makeUp.enumerated().map { ($1, ($0 + 1) * 64) }
            + extendedMakeUp.enumerated().map { ($1, 1792 + $0 * 64) }
    }

    /// - Parameters:
    ///   - k: < 0: Group 4; 0: Group 3 one-dimensional; > 0: Group 3 mixed one- and two-dimensional.
    ///   - columns: the pixels a row; rows: the rows to decode.
    ///   - endOfLine: whether rows begin with an EOL (one is skipped where it is anyway).
    ///   - byteAlign: whether each row begins on a byte boundary.
    ///   - blackIs1: whether black is 1.
    /// - Returns: the rows, `columns` bits each padded to whole bytes.
    static func decode(_ data: [UInt8], k: Int, columns: Int, rows: Int, endOfLine: Bool, byteAlign: Bool, blackIs1: Bool) -> [UInt8] {
        decode(BitReader(data, 0, data.count), k: k, columns: columns, rows: rows, endOfLine: endOfLine, byteAlign: byteAlign, blackIs1: blackIs1)
    }

    /// A JBIG2 MMR bitmap (Group 4 without EOLs, 1 for black) from byte `position`; an EOFB after it is skipped, and
    /// `position` moves to the byte after it.
    static func decodeMmr(_ data: [UInt8], position: inout Int, end: Int, columns: Int, rows: Int) -> [UInt8] {
        let reader = BitReader(data, position, min(end, data.count))
        let output = decode(reader, k: -1, columns: columns, rows: rows, endOfLine: false, byteAlign: false, blackIs1: true)
        reader.skipEndOfBlock()
        reader.align()
        position = reader.byte
        return output
    }

    private static func decode(_ reader: BitReader, k: Int, columns: Int, rows: Int, endOfLine: Bool, byteAlign: Bool, blackIs1: Bool) -> [UInt8] {
        let rowBytes = (columns + 7) / 8
        var output = [UInt8](repeating: 0, count: rowBytes * rows)
        var reference = [columns, columns]
        var coding: [Int] = []
        for row in 0..<rows {
            var twoDimensional = k < 0
            if k >= 0 {
                // Rows may begin with an EOL (zeros before it are fill, which byte-aligned data puts there so that the
                // EOL ends on a byte boundary); without one, aligned rows begin on the next byte. K > 0 then tags the row.
                if !reader.skipEndOfLine(endOfLine) && byteAlign { reader.align() }
                if k > 0 { twoDimensional = reader.read(1) == 0 }
            } else if byteAlign {
                reader.align()
            }

            coding.removeAll(keepingCapacity: true)
            let complete = twoDimensional
                ? decodeTwoDimensional(reader, reference, &coding, columns)
                : decodeOneDimensional(reader, &coding, columns)
            if !complete {
                // Damaged data or the end of block: the rest of the image stays white.
                for rest in row..<rows { fill(&output, rest * rowBytes, [], columns, blackIs1) }
                break
            }

            fill(&output, row * rowBytes, coding, columns, blackIs1)
            reference = coding + [columns, columns]
        }
        return output
    }

    /// A row from its changing elements (white first): white bits 1 and black 0, or the other way with BlackIs1.
    private static func fill(_ output: inout [UInt8], _ at: Int, _ changes: [Int], _ columns: Int, _ blackIs1: Bool) {
        let white = blackIs1 ? 0 : 1
        var position = 0
        var isBlack = false
        for change in changes + [columns] {
            let end = min(change, columns)
            if (isBlack ? 1 - white : white) == 1 && position < end {
                for x in position..<end { output[at + x / 8] |= UInt8(0x80 >> (x % 8)) }
            }
            position = max(position, end)
            isBlack.toggle()
        }
    }

    private static func decodeOneDimensional(_ reader: BitReader, _ coding: inout [Int], _ columns: Int) -> Bool {
        var position = 0
        var isBlack = false
        while position < columns {
            let run = readRun(reader, isBlack ? black : white)
            if run < 0 { return false }
            position = min(position + run, columns)
            coding.append(position)
            isBlack.toggle()
        }
        return true
    }

    private static func decodeTwoDimensional(_ reader: BitReader, _ reference: [Int], _ coding: inout [Int], _ columns: Int) -> Bool {
        // a0 starts before the row; the reference line's changes alternate black, white, … from its first.
        var a0 = -1
        var isBlack = false
        var steps = 0
        var index = 0
        while a0 < columns {
            // A row has at most a change a pixel; more is damage (and would make the next row slow).
            steps += 1
            if steps > 4 * columns + 16 || coding.count > columns + 2 { return false }

            let mode = reader.decode(modes)
            if mode == Int.min || mode == extension_ { return false }

            // b1: the first change on the reference line right of a0 to the colour opposite a0's; b2 the next one.
            // a0 only moves right, and the changes alternate in colour, so the search goes on from one before the last.
            index = max(index - 1, 0)
            while index < reference.count && (reference[index] <= a0 || (index % 2 == 0) == isBlack) { index += 1 }
            let b1 = index < reference.count ? reference[index] : columns
            let b2 = index + 1 < reference.count ? reference[index + 1] : columns
            switch mode {
            case pass:
                a0 = b2
            case horizontal:
                let first = readRun(reader, isBlack ? black : white)
                let second = readRun(reader, isBlack ? white : black)
                if first < 0 || second < 0 { return false }
                let a1 = min(max(a0, 0) + first, columns)
                let a2 = min(a1 + second, columns)
                coding.append(a1)
                coding.append(a2)
                a0 = a2
            default:
                // Vertical: a1 lies the mode's offset from b1 (never left of a0).
                let vertical = min(max(b1 + mode, max(a0, 0)), columns)
                coding.append(vertical)
                a0 = vertical
                isBlack.toggle()
            }
        }
        return true
    }

    /// A run: make-up codes and a terminating code; -1 when no code matches.
    private static func readRun(_ reader: BitReader, _ table: CodeTable) -> Int {
        var total = 0
        while true {
            let run = reader.decode(table)
            if run == Int.min { return -1 }
            total += run
            if run < 64 { return total }
        }
    }

    private final class BitReader {
        private let data: [UInt8]
        private let endByte: Int
        private var position: Int

        init(_ data: [UInt8], _ start: Int, _ end: Int) {
            self.data = data
            self.endByte = end
            position = start * 8
        }

        private var end: Int { endByte * 8 }

        var byte: Int { position / 8 }

        /// Skips an EOFB (two EOLs) if one is next.
        func skipEndOfBlock() {
            if peek(24) == 0x001001 { position += 24 }
        }

        private func peek(_ count: Int) -> Int {
            var value = 0
            for bit in 0..<count {
                let at = position + bit
                let set = at / 8 < endByte && data[at / 8] & UInt8(0x80 >> (at % 8)) != 0
                value = value << 1 | (set ? 1 : 0)
            }
            return value
        }

        func read(_ count: Int) -> Int {
            let value = peek(count)
            position += count
            return value
        }

        func align() { position = (position + 7) / 8 * 8 }

        /// Skips fill bits and an EOL (000000000001) if there is one; whether there was.
        func skipEndOfLine(_ required: Bool) -> Bool {
            let start = position
            while position < end && peek(12) == 0 { position += 1 }
            if peek(12) == 1 {
                position += 12
                return true
            }
            if !required || position >= end { position = start }
            return false
        }

        func decode(_ table: CodeTable) -> Int {
            if position >= end { return Int.min }
            for length in 1...13 {
                let value = table.byLength[length][peek(length)]
                if value != Int.min {
                    position += length
                    return value
                }
            }
            return Int.min
        }
    }
}
