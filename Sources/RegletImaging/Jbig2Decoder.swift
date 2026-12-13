import Foundation
import RegletCore

/// The JBIG2Decode filter (ITU-T T.88, ADR-0053 phase 7d), port of the .NET `Jbig2Decoder`: generic regions
/// (arithmetic with typical prediction and adaptive template pixels, or MMR), refinement regions, symbol dictionaries and
/// text regions (arithmetic or Huffman, with refinement and aggregation, standard and custom tables), pattern
/// dictionaries and halftone regions, striped pages of unknown height and global segments (`/JBIG2Globals`). The output
/// is one bit a pixel, rows of whole bytes, 0 for black as PDF wants it. Damaged data ends decoding there: the page as
/// decoded so far is kept. Every read past the data throws where .NET's index check would, so damaged files give the same
/// pixels in both ports.
enum Jbig2Decoder {
    /// Decodes an embedded JBIG2 stream (and its global segments) into an image of the given size.
    /// - Parameters:
    ///   - data: the segments of the image's stream.
    ///   - globals: the segments of its `/JBIG2Globals` stream, if it has one.
    ///   - width: the image's width: the page is cut or widened to it.
    ///   - height: the image's height.
    ///   - maxPixels: the most pixels a bitmap (page, region, symbol) may have.
    ///   - maxWork: the most pixel operations decoding may take.
    /// - Returns: the image, or nil when a limit was exceeded, and the pixel operations it took.
    static func decode(_ data: [UInt8], globals: [UInt8]?, width: Int, height: Int, maxPixels: Int64, maxWork: Int64) -> (bits: [UInt8]?, work: Int64) {
        let decoder = Decoding(maxPixels, maxWork)
        do {
            if let globals { try decoder.read(globals) }
            try decoder.read(data)
        } catch {
            // Data cut short or damaged: what was decoded stays. A limit exceeded leaves the image out.
        }
        return (decoder.exceeded ? nil : decoder.output(width, height), decoder.work)
    }

    private static func damaged(_ message: String) -> RegletError { RegletError.image("JBIG2: " + message) }

    /// A byte of the data; past it throws (as .NET's index check does).
    private static func at(_ data: [UInt8], _ index: Int) throws -> Int {
        guard index >= 0 && index < data.count else { throw damaged("the data ends early.") }
        return Int(data[index])
    }

    private static func u32(_ data: [UInt8], _ index: Int) throws -> Int64 {
        try Int64(at(data, index)) << 24 | Int64(at(data, index + 1)) << 16 | Int64(at(data, index + 2)) << 8 | Int64(at(data, index + 3))
    }

    private static func s32(_ data: [UInt8], _ index: Int) throws -> Int { Int(Int32(truncatingIfNeeded: try u32(data, index))) }

    /// A bilevel bitmap, a byte a pixel (1 for black); pixels outside read as 0.
    fileprivate final class Bitmap {
        let width: Int
        var height: Int
        var pixels: [UInt8]

        init(_ width: Int, _ height: Int, _ owner: Decoding, fill: UInt8 = 0) throws {
            // A bitmap of no width still costs its rows (they are walked).
            if width < 0 || height < 0 || Int64(Swift.max(width, 1)) * Int64(Swift.max(height, 1)) > owner.maxPixels { throw owner.tooLarge() }
            // 256 for the bitmap itself: millions of bitmaps of one pixel take memory their pixels do not pay for.
            try owner.spend(256 + Int64(Swift.max(width, 1)) * Int64(Swift.max(height, 1)))
            self.width = width
            self.height = height
            pixels = [UInt8](repeating: fill, count: width * height)
        }

        @inline(__always) func get(_ x: Int, _ y: Int) -> Int {
            x >= 0 && x < width && y >= 0 && y < height ? Int(pixels[y * width + x]) : 0
        }

        /// Draws `source` with its top left at (x, y): 0 OR, 1 AND, 2 XOR, 3 XNOR, 4 REPLACE.
        func combine(_ source: Bitmap, _ x: Int, _ y: Int, _ op: Int) {
            let left = Swift.max(0, -x)
            let right = Swift.min(source.width, width - x)
            guard left < right else { return }
            var row = Swift.max(0, -y)
            while row < source.height && row + y < height {
                let from = row * source.width
                let to = (row + y) * width + x
                for column in left..<right {
                    let value = source.pixels[from + column]
                    let pixel = pixels[to + column]
                    switch op {
                    case 0: pixels[to + column] = pixel | value
                    case 1: pixels[to + column] = pixel & value
                    case 2: pixels[to + column] = pixel ^ value
                    case 3: pixels[to + column] = 1 - (pixel ^ value)
                    default: pixels[to + column] = value
                    }
                }
                row += 1
            }
        }

        /// Grows the bitmap to `height` rows (a striped page of unknown height).
        func grow(_ newHeight: Int, _ fill: UInt8, _ owner: Decoding) throws {
            if newHeight <= height { return }
            if Int64(width) * Int64(newHeight) > owner.maxPixels { throw owner.tooLarge() }
            try owner.spend(Int64(width) * Int64(newHeight - height))
            pixels += [UInt8](repeating: fill, count: width * (newHeight - height))
            height = newHeight
        }

        func part(_ x: Int, _ y: Int, _ partWidth: Int, _ partHeight: Int, _ owner: Decoding) throws -> Bitmap {
            let part = try Bitmap(partWidth, partHeight, owner)
            for row in 0..<partHeight {
                for column in 0..<partWidth { part.pixels[row * partWidth + column] = UInt8(get(x + column, y + row)) }
            }
            return part
        }
    }

    /// The MQ arithmetic decoder (T.88 annex E, also JPEG 2000's in T.800 annex C); a context is a byte: its state index
    /// times 2 plus its MPS.
    final class Arithmetic {
        private static let qe: [UInt32] = [
            0x5601, 0x3401, 0x1801, 0x0AC1, 0x0521, 0x0221, 0x5601, 0x5401, 0x4801, 0x3801, 0x3001, 0x2401, 0x1C01, 0x1601,
            0x5601, 0x5401, 0x5101, 0x4801, 0x3801, 0x3401, 0x3001, 0x2801, 0x2401, 0x2201, 0x1C01, 0x1801, 0x1601, 0x1401,
            0x1201, 0x1101, 0x0AC1, 0x09C1, 0x08A1, 0x0521, 0x0441, 0x02A1, 0x0221, 0x0141, 0x0111, 0x0085, 0x0049, 0x0025,
            0x0015, 0x0009, 0x0005, 0x0001, 0x5601,
        ]
        private static let nextMps: [UInt8] = [
            1, 2, 3, 4, 5, 38, 7, 8, 9, 10, 11, 12, 13, 29, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31,
            32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 45, 46,
        ]
        private static let nextLps: [UInt8] = [
            1, 6, 9, 12, 29, 33, 6, 14, 14, 14, 17, 18, 20, 21, 14, 14, 15, 16, 17, 18, 19, 19, 20, 21, 22, 23, 24, 25, 26, 27,
            28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 46,
        ]

        private let data: [UInt8]
        private let end: Int
        private var position: Int
        private var c: UInt32
        private var a: UInt32 = 0x8000
        private var ct = 0

        init(_ data: [UInt8], _ start: Int, _ end: Int) {
            self.data = data
            self.end = end
            position = start
            c = 0
            c = UInt32(byte(position) ^ 0xFF) << 16
            byteIn()
            c = c &<< 7
            ct -= 7
            a = 0x8000
        }

        // Past the end of the data the decoder reads 0xFF, as T.88 asks.
        @inline(__always) private func byte(_ at: Int) -> UInt32 { at < end ? UInt32(data[at]) : 0xFF }

        private func byteIn() {
            if byte(position) == 0xFF {
                if byte(position + 1) > 0x8F {
                    ct = 8
                } else {
                    position += 1
                    c = c &+ 0xFE00 &- (byte(position) << 9)
                    ct = 7
                }
            } else {
                position += 1
                c = c &+ 0xFF00 &- (byte(position) << 8)
                ct = 8
            }
        }

        func decode(_ contexts: inout [UInt8], _ cx: Int) -> Int {
            let state = Int(contexts[cx])
            let index = state >> 1
            let mps = state & 1
            let q = Self.qe[index]
            let bit: Int
            a = a &- q
            if c >> 16 < a {
                if a & 0x8000 != 0 { return mps }
                // MPS exchange.
                if a < q {
                    bit = 1 - mps
                    contexts[cx] = UInt8(Int(Self.nextLps[index]) << 1 | (index == 0 || index == 6 || index == 14 ? 1 - mps : mps))
                } else {
                    bit = mps
                    contexts[cx] = UInt8(Int(Self.nextMps[index]) << 1 | mps)
                }
            } else {
                // LPS exchange.
                c = c &- (a << 16)
                if a < q {
                    bit = mps
                    contexts[cx] = UInt8(Int(Self.nextMps[index]) << 1 | mps)
                } else {
                    bit = 1 - mps
                    contexts[cx] = UInt8(Int(Self.nextLps[index]) << 1 | (index == 0 || index == 6 || index == 14 ? 1 - mps : mps))
                }
                a = q
            }
            repeat {
                if ct == 0 { byteIn() }
                a = a &<< 1
                c = c &<< 1
                ct -= 1
            } while a & 0x8000 == 0
            return bit
        }

        /// The integer decoding procedure (annex A.2); `Int64.min` for OOB.
        func integer(_ contexts: inout [UInt8]) -> Int64 {
            var previous = 1
            func bit() -> Int {
                let value = decode(&contexts, previous)
                previous = previous < 256 ? previous << 1 | value : ((previous << 1 | value) & 511) | 256
                return value
            }
            func bits(_ count: Int) -> Int64 {
                var value: Int64 = 0
                for _ in 0..<count { value = value << 1 | Int64(bit()) }
                return value
            }

            let sign = bit()
            let value: Int64
            if bit() == 0 {
                value = bits(2)
            } else if bit() == 0 {
                value = bits(4) + 4
            } else if bit() == 0 {
                value = bits(6) + 20
            } else if bit() == 0 {
                value = bits(8) + 84
            } else if bit() == 0 {
                value = bits(12) + 340
            } else {
                value = bits(32) + 4436
            }
            return sign == 0 ? value : value == 0 ? Int64.min : -value
        }

        /// The symbol ID decoding procedure (annex A.3).
        func id(_ contexts: inout [UInt8], _ length: Int) -> Int {
            var previous = 1
            for _ in 0..<length { previous = previous << 1 | decode(&contexts, previous) }
            return previous - (1 << length)
        }
    }

    /// Reads bits, most significant first; past the end it throws.
    fileprivate final class BitReader {
        private let data: [UInt8]
        private let end: Int
        private var bitPosition: Int

        init(_ data: [UInt8], _ start: Int, _ end: Int) {
            self.data = data
            self.end = end
            bitPosition = start * 8
        }

        var position: Int { (bitPosition + 7) / 8 }

        func bit() throws -> Int {
            let at = bitPosition
            bitPosition += 1
            if at / 8 >= end { throw Jbig2Decoder.damaged("the data ends early.") }
            return Int(data[at / 8] >> (7 - UInt8(at % 8))) & 1
        }

        func bits(_ count: Int) throws -> Int64 {
            var value: Int64 = 0
            for _ in 0..<count { value = value << 1 | Int64(try bit()) }
            return value
        }

        func align() { bitPosition = (bitPosition + 7) / 8 * 8 }

        func skip(_ bytes: Int) { bitPosition = (position + bytes) * 8 }
    }

    /// A Huffman table (T.88 annex B): lines of prefix length, range length and range low.
    fileprivate final class Huffman {
        static let normal = 0
        static let lower = 1
        static let outOfBand = 2

        private struct Key: Hashable {
            let length: Int
            let code: UInt32
        }

        // By prefix length and code: the line's range length, low value and kind.
        private var codes: [Key: (rangeLength: Int, low: Int64, kind: Int)] = [:]
        private let longest: Int

        /// A table from its lines in table order: prefix length, range length, low, kind.
        init(_ lines: [(prefixLength: Int, rangeLength: Int, low: Int64, kind: Int)]) throws {
            // Codes by prefix length, in table order within a length (B.3).
            guard let longest = lines.map({ $0.prefixLength }).max() else { throw Jbig2Decoder.damaged("a Huffman table is empty.") }
            if longest > 32 { throw Jbig2Decoder.damaged("a Huffman table has codes longer than 32 bits.") }
            var counts = [Int](repeating: 0, count: longest + 1)
            for line in lines { counts[line.prefixLength] += 1 }
            var first: UInt32 = 0
            if longest >= 1 {
                for length in 1...longest {
                    first = (first &+ UInt32(truncatingIfNeeded: length > 1 ? counts[length - 1] : 0)) &<< 1
                    var code = first
                    for line in lines where line.prefixLength == length {
                        codes[Key(length: length, code: code)] = (line.rangeLength, line.low, line.kind)
                        code = code &+ 1
                    }
                }
            }
            self.longest = longest
        }

        /// A value; `Int64.min` for OOB.
        func decode(_ reader: BitReader) throws -> Int64 {
            var code: UInt32 = 0
            var length = 1
            while length <= longest {
                code = code &<< 1 | UInt32(try reader.bit())
                if let line = codes[Key(length: length, code: code)] {
                    switch line.kind {
                    case Self.outOfBand: return Int64.min
                    case Self.lower: return try line.low - reader.bits(32)
                    default: return try line.low + reader.bits(line.rangeLength)
                    }
                }
                length += 1
            }
            throw Jbig2Decoder.damaged("a Huffman code is not in its table.")
        }

        // The standard tables B.1 to B.15 (T.88 annex B), in table order; the lower range line comes before the upper
        // one (the last line given), the upper range lines are ordinary lines with 32 range bits.
        private static func standard(_ lines: [(Int, Int, Int64)], lower: (Int, Int64)? = nil, outOfBand: Int = 0) -> Huffman {
            var all = lines.map { (prefixLength: $0.0, rangeLength: $0.1, low: $0.2, kind: normal) }
            if let lower { all.insert((lower.0, 32, lower.1, Self.lower), at: all.count - 1) }
            if outOfBand > 0 { all.append((outOfBand, 0, 0, Self.outOfBand)) }
            return try! Huffman(all)
        }

        static let b1 = standard([(1, 4, 0), (2, 8, 16), (3, 16, 272), (3, 32, 65808)])
        static let b2 = standard([(1, 0, 0), (2, 0, 1), (3, 0, 2), (4, 3, 3), (5, 6, 11), (6, 32, 75)], outOfBand: 6)
        static let b3 = standard([(8, 8, -256), (1, 0, 0), (2, 0, 1), (3, 0, 2), (4, 3, 3), (5, 6, 11), (7, 32, 75)], lower: (8, -257), outOfBand: 6)
        static let b4 = standard([(1, 0, 1), (2, 0, 2), (3, 0, 3), (4, 3, 4), (5, 6, 12), (5, 32, 76)])
        static let b5 = standard([(7, 8, -255), (1, 0, 1), (2, 0, 2), (3, 0, 3), (4, 3, 4), (5, 6, 12), (6, 32, 76)], lower: (7, -256))
        static let b6 = standard(
            [(5, 10, -2048), (4, 9, -1024), (4, 8, -512), (4, 7, -256), (5, 6, -128), (5, 5, -64), (4, 5, -32), (2, 7, 0), (3, 7, 128), (3, 8, 256), (4, 9, 512), (4, 10, 1024), (6, 32, 2048)],
            lower: (6, -2049))
        static let b7 = standard(
            [(4, 9, -1024), (3, 8, -512), (4, 7, -256), (5, 6, -128), (5, 5, -64), (4, 5, -32), (4, 5, 0), (5, 5, 32), (5, 6, 64), (4, 7, 128), (3, 8, 256), (3, 9, 512), (3, 10, 1024), (5, 32, 2048)],
            lower: (5, -1025))
        static let b8 = standard(
            [(8, 3, -15), (9, 1, -7), (8, 1, -5), (9, 0, -3), (7, 0, -2), (4, 0, -1), (2, 1, 0), (5, 0, 2), (6, 0, 3), (3, 4, 4), (6, 1, 20), (4, 4, 22), (4, 5, 38), (5, 6, 70), (5, 7, 134), (6, 7, 262), (7, 8, 390), (6, 10, 646), (9, 32, 1670)],
            lower: (9, -16), outOfBand: 2)
        static let b9 = standard(
            [(8, 4, -31), (9, 2, -15), (8, 2, -11), (9, 1, -7), (7, 1, -5), (4, 1, -3), (3, 1, -1), (3, 1, 1), (5, 1, 3), (6, 1, 5), (3, 5, 7), (6, 2, 39), (4, 5, 43), (4, 6, 75), (5, 7, 139), (5, 8, 267), (6, 8, 523), (7, 9, 779), (6, 11, 1291), (9, 32, 3339)],
            lower: (9, -32), outOfBand: 2)
        static let b10 = standard(
            [(7, 4, -21), (8, 0, -5), (7, 0, -4), (5, 0, -3), (2, 2, -2), (5, 0, 2), (6, 0, 3), (7, 0, 4), (8, 0, 5), (2, 6, 6), (5, 5, 70), (6, 5, 102), (6, 6, 134), (6, 7, 198), (6, 8, 326), (6, 9, 582), (6, 10, 1094), (7, 11, 2118), (8, 32, 4166)],
            lower: (8, -22), outOfBand: 2)
        static let b11 = standard([(1, 0, 1), (2, 1, 2), (4, 0, 4), (4, 1, 5), (5, 1, 7), (5, 2, 9), (6, 2, 13), (7, 2, 17), (7, 3, 21), (7, 4, 29), (7, 5, 45), (7, 6, 77), (7, 32, 141)])
        static let b12 = standard([(1, 0, 1), (2, 0, 2), (3, 1, 3), (5, 0, 5), (5, 1, 6), (6, 1, 8), (7, 0, 10), (7, 1, 11), (7, 2, 13), (7, 3, 17), (7, 4, 25), (8, 5, 41), (8, 32, 73)])
        static let b13 = standard([(1, 0, 1), (3, 0, 2), (4, 0, 3), (5, 0, 4), (4, 1, 5), (3, 3, 7), (6, 1, 15), (6, 2, 17), (6, 3, 21), (6, 4, 29), (6, 5, 45), (7, 6, 77), (7, 32, 141)])
        static let b14 = standard([(3, 0, -2), (3, 0, -1), (1, 0, 0), (3, 0, 1), (3, 0, 2)])
        static let b15 = standard(
            [(7, 4, -24), (6, 2, -8), (5, 1, -4), (4, 0, -2), (3, 0, -1), (1, 0, 0), (3, 0, 1), (4, 0, 2), (5, 1, 3), (6, 2, 5), (7, 4, 9), (7, 32, 25)],
            lower: (7, -25))

        /// A table from a code table segment (B.2).
        static func custom(_ data: [UInt8], _ start: Int, _ end: Int) throws -> Huffman {
            let reader = BitReader(data, start, end)
            let flags = try reader.bits(8)
            let hasOutOfBand = flags & 1 != 0
            let prefixBits = Int((flags >> 1) & 7) + 1
            let rangeBits = Int((flags >> 4) & 7) + 1
            let low = Int64(Int32(truncatingIfNeeded: try reader.bits(32)))
            let high = Int64(Int32(truncatingIfNeeded: try reader.bits(32)))
            var lines: [(prefixLength: Int, rangeLength: Int, low: Int64, kind: Int)] = []
            var current = low
            while current < high {
                let prefix = Int(try reader.bits(prefixBits))
                let range = Int(try reader.bits(rangeBits))
                if range > 32 || lines.count > 65536 { throw Jbig2Decoder.damaged("a Huffman table is damaged.") }
                lines.append((prefix, range, current, normal))
                current += Int64(1) << range
            }
            lines.append((Int(try reader.bits(prefixBits)), 32, low - 1, Self.lower))
            lines.append((Int(try reader.bits(prefixBits)), 32, high, normal))
            if hasOutOfBand { lines.append((Int(try reader.bits(prefixBits)), 0, 0, Self.outOfBand)) }
            return try Huffman(lines.filter { $0.prefixLength > 0 })
        }

        /// A table of symbol ID codes from their lengths (7.4.3.1.7), each line one ID.
        static func ids(_ lengths: [Int]) throws -> Huffman {
            try Huffman(lengths.enumerated().filter { $0.element > 0 }.map { (prefixLength: $0.element, rangeLength: 0, low: Int64($0.offset), kind: normal) })
        }
    }

    /// The arithmetic integer contexts a text region uses (shared with a symbol dictionary's refinement).
    fileprivate final class IntegerContexts {
        var dh = [UInt8](repeating: 0, count: 512)
        var dw = [UInt8](repeating: 0, count: 512)
        var ex = [UInt8](repeating: 0, count: 512)
        var ai = [UInt8](repeating: 0, count: 512)
        var dt = [UInt8](repeating: 0, count: 512)
        var fs = [UInt8](repeating: 0, count: 512)
        var ds = [UInt8](repeating: 0, count: 512)
        var it = [UInt8](repeating: 0, count: 512)
        var ri = [UInt8](repeating: 0, count: 512)
        var rdw = [UInt8](repeating: 0, count: 512)
        var rdh = [UInt8](repeating: 0, count: 512)
        var rdx = [UInt8](repeating: 0, count: 512)
        var rdy = [UInt8](repeating: 0, count: 512)
        var id: [UInt8] = []
    }

    /// Arithmetic contexts shared by reference (a dictionary's retained contexts, a text region's refinements).
    fileprivate final class Contexts {
        var values: [UInt8]
        init(_ count: Int) { values = [UInt8](repeating: 0, count: count) }
        init(copying other: Contexts) { values = other.values }
    }

    fileprivate final class SymbolDictionary {
        let symbols: [Bitmap]
        let generic: Contexts?
        let refinement: Contexts?
        init(_ symbols: [Bitmap], _ generic: Contexts?, _ refinement: Contexts?) {
            self.symbols = symbols
            self.generic = generic
            self.refinement = refinement
        }
    }

    fileprivate enum Segment {
        case bitmap(Bitmap)
        case symbols(SymbolDictionary)
        case patterns([Bitmap])
        case table(Huffman)
    }

    /// The parameters of the text region decoding procedure (6.4).
    fileprivate struct TextRegion {
        var usesHuffman = false
        var refine = false
        var width = 0
        var height = 0
        var instances: Int64 = 0
        var strips = 1
        var logStrips = 0
        var symbols: [Bitmap] = []
        var symbolCodeLength = 0
        var symbolCodes: Huffman?
        var defaultPixel = 0
        var combinationOperator = 0
        var transposed = false
        var referenceCorner = 0
        var dsOffset = 0
        var fs = Huffman.b6
        var ds = Huffman.b8
        var dt = Huffman.b11
        var rdw = Huffman.b15
        var rdh = Huffman.b15
        var rdx = Huffman.b15
        var rdy = Huffman.b15
        var rSize = Huffman.b1
        var refinementTemplate = 0
        var refinementAt = [-1, -1, -1, -1]
    }

    fileprivate final class Decoding {
        let maxPixels: Int64
        let maxWork: Int64
        var work: Int64 = 0
        var exceeded = false
        private var segments: [Int64: Segment] = [:]
        private var page: Bitmap?
        private var pageDefault: UInt8 = 0
        private var unknownHeight = false
        private var ended = false

        init(_ maxPixels: Int64, _ maxWork: Int64) {
            self.maxPixels = maxPixels
            self.maxWork = maxWork
        }

        func tooLarge() -> RegletError {
            exceeded = true
            return RegletError.image("JBIG2: a bitmap is larger than the limit allows.")
        }

        func spend(_ units: Int64) throws {
            work += units
            if work > maxWork {
                exceeded = true
                throw RegletError.image("JBIG2: the image takes more work than the limit allows.")
            }
        }

        /// The page cut or widened to the image's size: 1 bit a pixel, 0 for black.
        func output(_ width: Int, _ height: Int) -> [UInt8] {
            let rowBytes = (width + 7) / 8
            var output = [UInt8](repeating: 0xFF, count: rowBytes * height)
            guard let page else { return output }
            for y in 0..<Swift.min(height, page.height) {
                for x in 0..<Swift.min(width, page.width) where page.pixels[y * page.width + x] != 0 {
                    output[y * rowBytes + x / 8] &= ~UInt8(0x80 >> (x % 8))
                }
            }
            return output
        }

        /// Reads the segments of an embedded stream (7.2), headers and data in turn.
        func read(_ data: [UInt8]) throws {
            var position = 0
            while position + 11 <= data.count && !ended {
                let number = try u32(data, position)
                let flags = try at(data, position + 4)
                let type = flags & 63
                position += 5
                let countByte = try at(data, position)
                var count: Int64
                if countByte >> 5 == 7 {
                    count = try u32(data, position) & 0x1FFFFFFF
                    position += 4 + Int((count + 8) / 8)
                } else {
                    count = Int64(countByte >> 5)
                    position += 1
                }

                let size = number <= 256 ? 1 : number <= 65536 ? 2 : 4
                if count > Int64(data.count) { return }
                var referred: [Int64] = []
                for _ in 0..<Int(count) {
                    referred.append(try size == 1 ? Int64(at(data, position)) : size == 2 ? Int64(at(data, position) << 8 | at(data, position + 1)) : u32(data, position))
                    position += size
                }

                position += flags & 64 != 0 ? 4 : 1
                var length = try u32(data, position)
                position += 4
                let unknownLength = length == 0xFFFFFFFF
                if unknownLength {
                    // An immediate generic region of unknown length: up to its end marker and the row count (7.2.7).
                    if type != 38 || position + 18 > data.count { return }
                    let mmr = data[position + 17] & 1 != 0
                    var end = position + 18
                    while end + 1 < data.count && !(mmr ? data[end] == 0 && data[end + 1] == 0 : data[end] == 0xFF && data[end + 1] == 0xAC) {
                        end += 1
                    }
                    length = Int64(end + 6 - position)
                }

                let stop = Int(Swift.min(Int64(position) + length, Int64(data.count)))
                try segment(number, type, referred, data, position, stop, unknownLength)
                position = stop
            }
        }

        private func segment(_ number: Int64, _ type: Int, _ referred: [Int64], _ data: [UInt8], _ start: Int, _ end: Int, _ unknownLength: Bool) throws {
            switch type {
            case 0:
                segments[number] = .symbols(try symbolDictionarySegment(referred, data, start, end))
            case 4, 6, 7:
                try region(number, type == 4, try textRegionSegment(referred, data, start, end), data, start)
            case 16:
                segments[number] = .patterns(try patternDictionarySegment(data, start, end))
            case 20, 22, 23:
                try region(number, type == 20, try halftoneRegionSegment(referred, data, start, end), data, start)
            case 36, 38, 39:
                try region(number, type == 36, try genericRegionSegment(data, start, end, unknownLength), data, start)
            case 40, 42, 43:
                try region(number, type == 40, try refinementRegionSegment(referred, data, start, end), data, start)
            case 48:
                try pageInformation(data, start)
            case 49, 51:
                ended = true
            case 50:
                // The end of a stripe: a page of unknown height reaches at least that far.
                if unknownHeight, let page {
                    try page.grow(Int(Swift.min(try u32(data, start) + 1, Int64(Int32.max))), pageDefault, self)
                }
            case 53:
                segments[number] = .table(try Huffman.custom(data, start, end))
            default:
                break
            }
        }

        private func pageInformation(_ data: [UInt8], _ start: Int) throws {
            let width = try u32(data, start)
            var height = try u32(data, start + 4)
            let flags = try at(data, start + 16)
            pageDefault = UInt8((flags >> 2) & 1)
            unknownHeight = height == 0xFFFFFFFF
            if unknownHeight { height = 0 }
            if width > Int64(Int32.max) || height > Int64(Int32.max) { throw tooLarge() }
            page = try Bitmap(Int(width), Int(height), self, fill: pageDefault)
        }

        /// An intermediate region is kept for refinement; an immediate one is drawn on the page.
        private func region(_ number: Int64, _ intermediate: Bool, _ bitmap: Bitmap, _ data: [UInt8], _ start: Int) throws {
            if intermediate {
                segments[number] = .bitmap(bitmap)
                return
            }
            guard let page else { return }

            // Far outside the page is as good as outside (and keeps the arithmetic of combining in range).
            let x = Swift.min(Swift.max(try s32(data, start + 8), Int(Int32.min / 2)), Int(Int32.max / 2))
            let y = Swift.min(Swift.max(try s32(data, start + 12), Int(Int32.min / 2)), Int(Int32.max / 2))
            let op = try at(data, start + 16) & 7
            if unknownHeight && y + bitmap.height > page.height {
                try page.grow(Swift.min(y + bitmap.height, Int(Int32.max)), pageDefault, self)
            }
            try spend(Int64(bitmap.width) * Int64(bitmap.height))
            page.combine(bitmap, x, y, op)
        }

        private func regionSize(_ data: [UInt8], _ start: Int) throws -> (Int, Int) {
            let width = try u32(data, start)
            let height = try u32(data, start + 4)
            // Each side on its own first: the product of two 32-bit lengths can overflow.
            if width > maxPixels || height > maxPixels || Swift.max(width, 1) * Swift.max(height, 1) > maxPixels { throw tooLarge() }
            return (Int(width), Int(height))
        }

        private func atPixels(_ data: [UInt8], _ index: Int, _ count: Int) throws -> [Int] {
            try (0..<(2 * count)).map { Int(Int8(truncatingIfNeeded: try at(data, index + $0))) }
        }

        private func genericRegionSegment(_ data: [UInt8], _ start: Int, _ end: Int, _ unknownLength: Bool) throws -> Bitmap {
            let (width, height) = try regionSize(data, start)
            let flags = try at(data, start + 17)
            let mmr = flags & 1 != 0
            let template = (flags >> 1) & 3
            let typical = flags & 8 != 0
            var position = start + 18
            let pixels = try mmr ? [] : atPixels(data, position, template == 0 ? 4 : 1)
            position += pixels.count

            // A region of unknown length gives its rows at the end (7.4.6.4).
            let rows = try unknownLength && end - position >= 4 ? u32(data, end - 4) : Int64(height)
            let bitmap: Bitmap
            if mmr {
                var next = position
                bitmap = try self.mmr(data, &next, end, width, height)
            } else {
                let contexts = Contexts(65536)
                bitmap = try generic(Arithmetic(data, position, end), contexts, width, height, template, typical, pixels, nil)
            }
            if rows < Int64(height) { bitmap.height = Int(rows) }
            return bitmap
        }

        private func refinementRegionSegment(_ referred: [Int64], _ data: [UInt8], _ start: Int, _ end: Int) throws -> Bitmap {
            let (width, height) = try regionSize(data, start)
            let x = try s32(data, start + 8)
            let y = try s32(data, start + 12)
            let flags = try at(data, start + 17)
            let template = flags & 1
            let typical = flags & 2 != 0
            var position = start + 18
            let pixels = try template == 0 ? atPixels(data, position, 2) : []
            position += pixels.count

            // The reference: the region referred to, or else the page where this region lies.
            var reference: Bitmap?
            for segment in referred {
                if case let .bitmap(bitmap) = segments[segment] {
                    reference = bitmap
                    break
                }
            }
            if reference == nil, let page { reference = try page.part(x, y, width, height, self) }
            guard let reference else { throw damaged("a refinement region has no reference.") }
            return try refinement(Arithmetic(data, position, end), Contexts(8192), width, height, template, reference, 0, 0, typical, pixels)
        }

        /// The generic region decoding procedure (6.2), arithmetic: contexts numbered as in T.88 figures 3 to 6.
        private func generic(_ decoder: Arithmetic, _ contexts: Contexts, _ width: Int, _ height: Int, _ template: Int, _ typical: Bool, _ at: [Int], _ skip: Bitmap?) throws -> Bitmap {
            let bitmap = try Bitmap(width, height, self)
            try spend(Int64(Swift.max(width, 1)) * Int64(height) * 4)

            // The pixels of the context, most significant first; the adaptive ones at their fixed places.
            let offsets: [Int]
            switch template {
            case 0: offsets = [at[6], at[7], -1, -2, 0, -2, 1, -2, at[4], at[5], at[2], at[3], -2, -1, -1, -1, 0, -1, 1, -1, 2, -1, at[0], at[1], -4, 0, -3, 0, -2, 0, -1, 0]
            case 1: offsets = [-1, -2, 0, -2, 1, -2, 2, -2, -2, -1, -1, -1, 0, -1, 1, -1, 2, -1, at[0], at[1], -3, 0, -2, 0, -1, 0]
            case 2: offsets = [-1, -2, 0, -2, 1, -2, -2, -1, -1, -1, 0, -1, 1, -1, at[0], at[1], -2, 0, -1, 0]
            default: offsets = [-3, -1, -2, -1, -1, -1, 0, -1, 1, -1, at[0], at[1], -4, 0, -3, 0, -2, 0, -1, 0]
            }
            let typicalContext = template == 0 ? 0x9B25 : template == 1 ? 0x0795 : template == 2 ? 0x00E5 : 0x0195
            var typicalRow = false
            var pixels = bitmap.pixels
            bitmap.pixels = []
            defer { bitmap.pixels = pixels }
            @inline(__always) func get(_ x: Int, _ y: Int) -> Int {
                x >= 0 && x < width && y >= 0 && y < height ? Int(pixels[y * width + x]) : 0
            }
            for y in 0..<height {
                if typical {
                    if decoder.decode(&contexts.values, typicalContext) != 0 { typicalRow.toggle() }
                    if typicalRow {
                        if y > 0 && width > 0 {
                            for x in 0..<width { pixels[y * width + x] = pixels[(y - 1) * width + x] }
                        }
                        continue
                    }
                }
                for x in 0..<width {
                    if let skip, skip.get(x, y) != 0 { continue }
                    var context = 0
                    var index = 0
                    while index < offsets.count {
                        context = context << 1 | get(x + offsets[index], y + offsets[index + 1])
                        index += 2
                    }
                    pixels[y * width + x] = UInt8(decoder.decode(&contexts.values, context))
                }
            }
            return bitmap
        }

        /// The generic refinement region decoding procedure (6.3), with the reference offset by (dx, dy).
        private func refinement(
            _ decoder: Arithmetic, _ contexts: Contexts, _ width: Int, _ height: Int, _ template: Int, _ reference: Bitmap, _ dx: Int, _ dy: Int,
            _ typical: Bool, _ at: [Int]
        ) throws -> Bitmap {
            let bitmap = try Bitmap(width, height, self)
            try spend(Int64(Swift.max(width, 1)) * Int64(height) * 4)

            // Pixels of the region being decoded, then of the reference, most significant first.
            let coding = template == 0 ? [0, -1, 1, -1, -1, 0, at[0], at[1]] : [-1, -1, 0, -1, 1, -1, -1, 0]
            let referencing = template == 0
                ? [0, -1, 1, -1, -1, 0, 0, 0, 1, 0, -1, 1, 0, 1, 1, 1, at[2], at[3]]
                : [0, -1, -1, 0, 0, 0, 1, 0, 0, 1, 1, 1]

            // The typical prediction context: only the reference pixel at the one being decoded is 1.
            let typicalContext = template == 0 ? 0x0020 : 0x0008
            var typicalRow = false
            for y in 0..<height {
                if typical && decoder.decode(&contexts.values, typicalContext) != 0 { typicalRow.toggle() }
                for x in 0..<width {
                    let rx = x - dx
                    let ry = y - dy
                    if typicalRow {
                        // Where the reference's 3 × 3 neighbourhood is all one colour, the pixel is that colour.
                        let value = reference.get(rx, ry)
                        var same = true
                        var j = -1
                        while j <= 1 && same {
                            var i = -1
                            while i <= 1 && same {
                                same = reference.get(rx + i, ry + j) == value
                                i += 1
                            }
                            j += 1
                        }
                        if same {
                            bitmap.pixels[y * width + x] = UInt8(value)
                            continue
                        }
                    }

                    var context = 0
                    var index = 0
                    while index < coding.count {
                        context = context << 1 | bitmap.get(x + coding[index], y + coding[index + 1])
                        index += 2
                    }
                    index = 0
                    while index < referencing.count {
                        context = context << 1 | reference.get(rx + referencing[index], ry + referencing[index + 1])
                        index += 2
                    }
                    bitmap.pixels[y * width + x] = UInt8(decoder.decode(&contexts.values, context))
                }
            }
            return bitmap
        }

        /// An MMR-coded bitmap (T.6 without EOLs); an EOFB after it is skipped, and the next data starts on a byte.
        private func mmr(_ data: [UInt8], _ position: inout Int, _ end: Int, _ width: Int, _ height: Int) throws -> Bitmap {
            let bitmap = try Bitmap(width, height, self)
            try spend(Int64(Swift.max(width, 1)) * Int64(height) * 4)
            let rows = CcittDecoder.decodeMmr(data, position: &position, end: end, columns: width, rows: height)
            let rowBytes = (width + 7) / 8
            for y in 0..<height {
                for x in 0..<width {
                    bitmap.pixels[y * width + x] = (rows[y * rowBytes + x / 8] >> (7 - UInt8(x % 8))) & 1
                }
            }
            return bitmap
        }

        private func referredTables(_ referred: [Int64]) -> [Huffman] {
            referred.compactMap { if case let .table(table) = segments[$0] { return table } else { return nil } }
        }

        /// The most symbols one segment may refer to (a reference is eight bytes).
        private static let maxSymbols: Int64 = 4_000_000

        /// The symbols of the dictionaries a segment refers to, counted and paid for before the list is built: a segment
        /// may name one dictionary a million times.
        private func referredSymbols(_ dictionaries: [SymbolDictionary]) throws -> [Bitmap] {
            var total: Int64 = 0
            for dictionary in dictionaries {
                total += Int64(dictionary.symbols.count)
                if total > Self.maxSymbols { throw damaged("a segment refers to too many symbols.") }
            }
            try spend(1 + 8 * total)
            var all: [Bitmap] = []
            all.reserveCapacity(Int(total))
            for dictionary in dictionaries { all += dictionary.symbols }
            return all
        }

        private func referredDictionaries(_ referred: [Int64]) -> [SymbolDictionary] {
            referred.compactMap { if case let .symbols(dictionary) = segments[$0] { return dictionary } else { return nil } }
        }

        private static func custom(_ tables: [Huffman], _ next: inout Int) throws -> Huffman {
            guard next < tables.count else { throw damaged("a custom Huffman table is missing.") }
            next += 1
            return tables[next - 1]
        }

        private static func codeLength(_ symbols: Int64) -> Int {
            var length = 0
            while Int64(1) << length < symbols { length += 1 }
            return length
        }

        /// A symbol dictionary segment (7.4.2) and its decoding procedure (6.5).
        private func symbolDictionarySegment(_ referred: [Int64], _ data: [UInt8], _ start: Int, _ end: Int) throws -> SymbolDictionary {
            let flags = try at(data, start) << 8 | at(data, start + 1)
            let huffman = flags & 1 != 0
            let refineAggregate = flags & 2 != 0
            let template = (flags >> 10) & 3
            let refinementTemplate = (flags >> 12) & 1
            var position = start + 2
            let pixels = try huffman ? [] : atPixels(data, position, template == 0 ? 4 : 1)
            position += pixels.count
            let refinementAt = try refineAggregate && refinementTemplate == 0 ? atPixels(data, position, 2) : []
            position += refinementAt.count
            _ = try u32(data, position)
            let newSymbols = try u32(data, position + 4)
            position += 8

            let dictionaries = referredDictionaries(referred)
            let input = try referredSymbols(dictionaries)
            let tables = referredTables(referred)
            var nextTable = 0
            let heights = try (flags >> 2) & 3 == 0 ? Huffman.b4 : (flags >> 2) & 3 == 1 ? Huffman.b5 : Self.custom(tables, &nextTable)
            let widths = try (flags >> 4) & 3 == 0 ? Huffman.b2 : (flags >> 4) & 3 == 1 ? Huffman.b3 : Self.custom(tables, &nextTable)
            let sizes = try flags & 64 == 0 ? Huffman.b1 : Self.custom(tables, &nextTable)
            let instances = try flags & 128 == 0 ? Huffman.b1 : Self.custom(tables, &nextTable)

            // Bitmap coding contexts carried over from the last dictionary referred to (7.4.2.2).
            let last = dictionaries.last
            let reuse = flags & 256 != 0 && last != nil
            let generic = reuse && last!.generic != nil ? Contexts(copying: last!.generic!) : Contexts(65536)
            let refinement = reuse && last!.refinement != nil ? Contexts(copying: last!.refinement!) : Contexts(8192)
            let integers = IntegerContexts()
            let arithmetic = huffman ? nil : Arithmetic(data, position, end)
            let reader = BitReader(data, position, end)
            if Int64(input.count) + newSymbols > maxPixels { throw damaged("a symbol dictionary has too many symbols.") }
            try spend(Int64(input.count) + newSymbols)
            let symbolCodeLength = Self.codeLength(Int64(input.count) + newSymbols)
            if !huffman { integers.id = [UInt8](repeating: 0, count: 1 << symbolCodeLength) }

            func decode(_ table: Huffman, _ contexts: inout [UInt8]) throws -> Int64 {
                if huffman { return try table.decode(reader) }
                return arithmetic!.integer(&contexts)
            }

            var symbols: [Bitmap?] = []
            var all = input
            var height: Int64 = 0
            while Int64(symbols.count) < newSymbols {
                try spend(1)
                let deltaHeight = try decode(heights, &integers.dh)
                height = height &+ deltaHeight
                if deltaHeight == Int64.min || height < 0 || height > Int64(Int32.max) { throw damaged("a symbol height is out of range.") }

                var width: Int64 = 0
                var totalWidth: Int64 = 0
                let first = symbols.count
                var classWidths: [Int] = []
                while true {
                    let deltaWidth = try decode(widths, &integers.dw)
                    if deltaWidth == Int64.min { break }
                    width += deltaWidth
                    totalWidth += width
                    if Int64(symbols.count) >= newSymbols || width < 0 || width > Int64(Int32.max) || width * height > maxPixels {
                        throw damaged("a symbol is out of range.")
                    }
                    try spend(1)
                    if !refineAggregate && huffman {
                        // Its bitmap comes with the class's collective bitmap.
                        classWidths.append(Int(width))
                        symbols.append(nil)
                        continue
                    }

                    let symbol: Bitmap
                    if !refineAggregate {
                        symbol = try self.generic(arithmetic!, generic, Int(width), Int(height), template, false, pixels, nil)
                    } else {
                        let count = try decode(instances, &integers.ai)
                        if count == Int64.min || count < 1 { throw damaged("a symbol's aggregation is damaged.") }
                        if count > 1 {
                            var text = TextRegion()
                            text.usesHuffman = huffman
                            text.refine = true
                            text.width = Int(width)
                            text.height = Int(height)
                            text.instances = count
                            text.symbols = all
                            text.symbolCodeLength = huffman ? Swift.max(symbolCodeLength, 1) : symbolCodeLength
                            text.referenceCorner = 1
                            text.refinementTemplate = refinementTemplate
                            text.refinementAt = refinementAt.isEmpty ? [-1, -1, -1, -1] : refinementAt
                            symbol = try self.text(text, arithmetic, reader, integers, refinement, data, end)
                        } else {
                            // One refinement of a symbol (6.5.8.2.2).
                            if huffman {
                                let id = Int(Int32(truncatingIfNeeded: try reader.bits(Swift.max(symbolCodeLength, 1))))
                                let dx = try Huffman.b15.decode(reader)
                                let dy = try Huffman.b15.decode(reader)
                                let size = try Huffman.b1.decode(reader)
                                reader.align()
                                let from = reader.position
                                if id < 0 || id >= all.count || size > Int64(end - from) { throw damaged("a symbol refers to one that does not exist.") }
                                symbol = try self.refinement(
                                    Arithmetic(data, from, end), refinement, Int(width), Int(height), refinementTemplate, all[id],
                                    Int(Int32(truncatingIfNeeded: dx)), Int(Int32(truncatingIfNeeded: dy)), false, refinementAt)
                                reader.skip(Int(Int32(truncatingIfNeeded: size)))
                            } else {
                                let id = arithmetic!.id(&integers.id, symbolCodeLength)
                                let dx = arithmetic!.integer(&integers.rdx)
                                let dy = arithmetic!.integer(&integers.rdy)
                                if id >= all.count || dx == Int64.min || dy == Int64.min { throw damaged("a symbol refers to one that does not exist.") }
                                symbol = try self.refinement(
                                    arithmetic!, refinement, Int(width), Int(height), refinementTemplate, all[id],
                                    Int(Int32(truncatingIfNeeded: dx)), Int(Int32(truncatingIfNeeded: dy)), false, refinementAt)
                            }
                        }
                    }
                    symbols.append(symbol)
                    all.append(symbol)
                }

                if !refineAggregate && huffman {
                    // The class's collective bitmap: uncompressed or MMR, then cut into its symbols.
                    let size = try sizes.decode(reader)
                    reader.align()
                    let from = reader.position
                    if size < 0 || size > Int64(end - from) { throw damaged("a collective bitmap is damaged.") }
                    if totalWidth > Int64(Int32.max) || Swift.max(totalWidth, 1) * Swift.max(height, 1) > maxPixels { throw tooLarge() }
                    let collective: Bitmap
                    let (columns, rows) = (Int(totalWidth), Int(height))
                    if size == 0 {
                        collective = try Bitmap(columns, rows, self)
                        let rowBytes = (columns + 7) / 8
                        for y in 0..<rows {
                            for x in 0..<columns {
                                let index = from + y * rowBytes + x / 8
                                collective.pixels[y * columns + x] = index < end ? (data[index] >> (7 - UInt8(x % 8))) & 1 : 0
                            }
                        }
                        reader.skip(rowBytes * rows)
                    } else {
                        var next = from
                        collective = try mmr(data, &next, Int(Swift.min(Int64(from) + size, Int64(end))), columns, rows)
                        reader.skip(Int(size))
                    }

                    var x0 = 0
                    for (index, classWidth) in classWidths.enumerated() {
                        let symbol = try collective.part(x0, 0, classWidth, rows, self)
                        symbols[first + index] = symbol
                        all.append(symbol)
                        x0 += classWidth
                    }
                }
            }

            // Which of the input and new symbols are exported: runs alternately not exported and exported (6.5.10).
            var result: [Bitmap] = []
            var exporting = false
            var index = 0
            var runs = 0
            while index < all.count {
                // Runs alternate, so more than two a symbol (and one to start) is damage.
                if runs > 2 * all.count + 2 { throw damaged("a symbol dictionary's exports are damaged.") }
                runs += 1
                try spend(1)
                let run = try huffman ? Huffman.b1.decode(reader) : arithmetic!.integer(&integers.ex)
                if run < 0 || run > Int64(all.count - index) { throw damaged("a symbol dictionary's exports are damaged.") }
                if exporting { result += all[index..<(index + Int(run))] }
                index += Int(run)
                exporting.toggle()
            }

            let retain = flags & 512 != 0
            return SymbolDictionary(result, retain ? generic : nil, retain ? refinement : nil)
        }

        /// A text region segment (7.4.3).
        private func textRegionSegment(_ referred: [Int64], _ data: [UInt8], _ start: Int, _ end: Int) throws -> Bitmap {
            let (width, height) = try regionSize(data, start)
            let flags = try at(data, start + 17) << 8 | at(data, start + 18)
            var position = start + 19
            var text = TextRegion()
            text.usesHuffman = flags & 1 != 0
            text.refine = flags & 2 != 0
            text.width = width
            text.height = height
            text.logStrips = (flags >> 2) & 3
            text.referenceCorner = (flags >> 4) & 3
            text.transposed = flags & 64 != 0
            text.combinationOperator = (flags >> 7) & 3
            text.defaultPixel = (flags >> 9) & 1
            let offset = (flags >> 10) & 31
            text.dsOffset = offset > 15 ? offset - 32 : offset
            text.refinementTemplate = (flags >> 15) & 1
            text.strips = 1 << text.logStrips
            var huffmanFlags = 0
            if text.usesHuffman {
                huffmanFlags = try at(data, position) << 8 | at(data, position + 1)
                position += 2
            }
            if text.refine && text.refinementTemplate == 0 {
                text.refinementAt = try atPixels(data, position, 2)
                position += 4
            }
            text.instances = try u32(data, position)
            position += 4
            text.symbols = try referredSymbols(referredDictionaries(referred))
            let tables = referredTables(referred)
            var nextTable = 0
            let reader = BitReader(data, position, end)
            var arithmetic: Arithmetic?
            let integers = IntegerContexts()
            if text.usesHuffman {
                func pick(_ bits: Int, _ choices: [Huffman]) throws -> Huffman { try bits < choices.count ? choices[bits] : Self.custom(tables, &nextTable) }
                text.fs = try pick(huffmanFlags & 3, [Huffman.b6, Huffman.b7])
                text.ds = try pick((huffmanFlags >> 2) & 3, [Huffman.b8, Huffman.b9, Huffman.b10])
                text.dt = try pick((huffmanFlags >> 4) & 3, [Huffman.b11, Huffman.b12, Huffman.b13])
                text.rdw = try pick((huffmanFlags >> 6) & 3, [Huffman.b14, Huffman.b15])
                text.rdh = try pick((huffmanFlags >> 8) & 3, [Huffman.b14, Huffman.b15])
                text.rdx = try pick((huffmanFlags >> 10) & 3, [Huffman.b14, Huffman.b15])
                text.rdy = try pick((huffmanFlags >> 12) & 3, [Huffman.b14, Huffman.b15])
                text.rSize = try huffmanFlags & 0x4000 == 0 ? Huffman.b1 : Self.custom(tables, &nextTable)
                text.symbolCodes = try symbolCodeTable(reader, text.symbols.count)
            } else {
                text.symbolCodeLength = Self.codeLength(Int64(text.symbols.count))
                integers.id = [UInt8](repeating: 0, count: 1 << text.symbolCodeLength)
                arithmetic = Arithmetic(data, position, end)
            }
            return try self.text(text, arithmetic, reader, integers, Contexts(8192), data, end)
        }

        /// The symbol ID Huffman table of a text region (7.4.3.1.7), then aligned to a byte.
        private func symbolCodeTable(_ reader: BitReader, _ symbols: Int) throws -> Huffman {
            var runLengths = [Int](repeating: 0, count: 35)
            for index in 0..<35 { runLengths[index] = Int(try reader.bits(4)) }
            let runCodes = try Huffman.ids(runLengths)
            var lengths = [Int](repeating: 0, count: symbols)
            var filled = 0
            while filled < symbols {
                let code = try runCodes.decode(reader)
                let repeatCount: Int
                let value: Int
                switch code {
                case ..<32:
                    (repeatCount, value) = (1, Int(code))
                case 32 where filled > 0:
                    (repeatCount, value) = (Int(try reader.bits(2)) + 3, lengths[filled - 1])
                case 33:
                    (repeatCount, value) = (Int(try reader.bits(3)) + 3, 0)
                case 34:
                    (repeatCount, value) = (Int(try reader.bits(7)) + 11, 0)
                default:
                    throw damaged("a symbol code table is damaged.")
                }
                if repeatCount > symbols - filled { throw damaged("a symbol code table is damaged.") }
                for _ in 0..<repeatCount {
                    lengths[filled] = value
                    filled += 1
                }
            }
            reader.align()
            try spend(Int64(symbols))
            return try Huffman.ids(lengths)
        }

        /// The text region decoding procedure (6.4).
        private func text(
            _ text: TextRegion, _ arithmetic: Arithmetic?, _ reader: BitReader, _ integers: IntegerContexts, _ refinementContexts: Contexts,
            _ data: [UInt8], _ end: Int
        ) throws -> Bitmap {
            let region = try Bitmap(text.width, text.height, self, fill: UInt8(text.defaultPixel))
            let huffman = text.usesHuffman
            func decode(_ table: Huffman, _ contexts: inout [UInt8]) throws -> Int64 {
                if huffman { return try table.decode(reader) }
                return arithmetic!.integer(&contexts)
            }
            func checked(_ value: Int64) throws -> Int64 {
                if value == Int64.min || abs(value) > Int64(Int32.max / 4) { throw damaged("a text region is damaged.") }
                return value
            }

            var stripT = try -checked(decode(text.dt, &integers.dt)) * Int64(text.strips)
            var firstS: Int64 = 0
            var instances: Int64 = 0
            while instances < text.instances {
                stripT += try checked(try decode(text.dt, &integers.dt)) * Int64(text.strips)
                var firstInStrip = true
                var s: Int64 = 0
                while true {
                    if firstInStrip {
                        firstS += try checked(try decode(text.fs, &integers.fs))
                        s = firstS
                        firstInStrip = false
                    } else {
                        // A strip ends with OOB, after its last instance too (in a symbol dictionary more data follows).
                        let ds = try decode(text.ds, &integers.ds)
                        if ds == Int64.min || instances >= text.instances { break }
                        s += try checked(ds) + Int64(text.dsOffset)
                    }

                    let t: Int64
                    if text.strips == 1 {
                        t = 0
                    } else if huffman {
                        t = try reader.bits(text.logStrips)
                    } else {
                        t = try checked(arithmetic!.integer(&integers.it))
                    }
                    let tt = stripT + t
                    // With Huffman a dictionary's aggregation reads IDs of a fixed length, a text region by its table.
                    let id: Int
                    if !huffman {
                        id = arithmetic!.id(&integers.id, text.symbolCodeLength)
                    } else if let codes = text.symbolCodes {
                        id = Int(Int32(truncatingIfNeeded: try codes.decode(reader)))
                    } else {
                        id = Int(Int32(truncatingIfNeeded: try reader.bits(text.symbolCodeLength)))
                    }
                    if id < 0 || id >= text.symbols.count { throw damaged("a text region refers to a symbol that does not exist.") }

                    var symbol = text.symbols[id]
                    var refine = false
                    if text.refine {
                        refine = try (huffman ? Int64(reader.bit()) : checked(arithmetic!.integer(&integers.ri))) != 0
                    }
                    if refine {
                        let dw = try checked(try decode(text.rdw, &integers.rdw))
                        let dh = try checked(try decode(text.rdh, &integers.rdh))
                        let dx = try checked(try decode(text.rdx, &integers.rdx))
                        let dy = try checked(try decode(text.rdy, &integers.rdy))
                        let width = Int64(symbol.width) + dw
                        let height = Int64(symbol.height) + dh
                        if width < 0 || height < 0 || width * height > maxPixels { throw damaged("a refined symbol is out of range.") }
                        let referenceX = Int(Int32(truncatingIfNeeded: Int64((Double(dw) / 2).rounded(.down)) + dx))
                        let referenceY = Int(Int32(truncatingIfNeeded: Int64((Double(dh) / 2).rounded(.down)) + dy))
                        if huffman {
                            let size = try text.rSize.decode(reader)
                            reader.align()
                            let from = reader.position
                            if size < 0 || size > Int64(end - from) { throw damaged("a refinement's size is damaged.") }
                            symbol = try refinement(
                                Arithmetic(data, from, end), refinementContexts, Int(width), Int(height), text.refinementTemplate, symbol, referenceX,
                                referenceY, false, text.refinementAt)
                            reader.skip(Int(size))
                        } else {
                            symbol = try refinement(
                                arithmetic!, refinementContexts, Int(width), Int(height), text.refinementTemplate, symbol, referenceX, referenceY, false,
                                text.refinementAt)
                        }
                    }

                    // Placing the symbol by its reference corner (0 bottom left, 1 top left, 2 bottom right, 3 top right).
                    let corner = text.referenceCorner
                    let (wi, hi) = (Int64(symbol.width), Int64(symbol.height))
                    if !text.transposed && (corner == 2 || corner == 3) {
                        s += wi - 1
                    } else if text.transposed && (corner == 0 || corner == 2) {
                        s += hi - 1
                    }

                    let x: Int64
                    let y: Int64
                    if !text.transposed {
                        x = corner == 2 || corner == 3 ? s - wi + 1 : s
                        y = corner == 0 || corner == 2 ? tt - hi + 1 : tt
                    } else {
                        x = corner == 2 || corner == 3 ? tt - wi + 1 : tt
                        y = corner == 0 || corner == 2 ? s - hi + 1 : s
                    }

                    try spend(1 + wi * hi)
                    let limit = Int64(Int32.max / 2)
                    region.combine(symbol, Int(Swift.min(Swift.max(x, -limit - 1), limit)), Int(Swift.min(Swift.max(y, -limit - 1), limit)), text.combinationOperator)
                    if !text.transposed && (corner == 0 || corner == 1) {
                        s += wi - 1
                    } else if text.transposed && (corner == 1 || corner == 3) {
                        s += hi - 1
                    }
                    instances += 1
                }
            }
            return region
        }

        /// A pattern dictionary segment (7.4.4, 6.7): the patterns cut from one collective bitmap.
        private func patternDictionarySegment(_ data: [UInt8], _ start: Int, _ end: Int) throws -> [Bitmap] {
            let flags = try at(data, start)
            let mmr = flags & 1 != 0
            let template = (flags >> 1) & 3
            let width = try at(data, start + 1)
            let height = try at(data, start + 2)
            let grayMax = try u32(data, start + 3)
            if width == 0 || height == 0 || (grayMax + 1) * Int64(width) > Int64(Int32.max) || (grayMax + 1) * Int64(width) * Int64(height) > maxPixels {
                throw damaged("a pattern dictionary is out of range.")
            }
            let totalWidth = Int((grayMax + 1) * Int64(width))
            var position = start + 7
            let collective: Bitmap
            if mmr {
                collective = try self.mmr(data, &position, end, totalWidth, height)
            } else {
                let at = template == 0 ? [-width, 0, -3, -1, 2, -2, -2, -2] : [-width, 0]
                collective = try generic(Arithmetic(data, position, end), Contexts(65536), totalWidth, height, template, false, at, nil)
            }
            var patterns: [Bitmap] = []
            for index in 0...Int(grayMax) { patterns.append(try collective.part(index * width, 0, width, height, self)) }
            return patterns
        }

        /// A halftone region segment (7.4.5, 6.6).
        private func halftoneRegionSegment(_ referred: [Int64], _ data: [UInt8], _ start: Int, _ end: Int) throws -> Bitmap {
            let (width, height) = try regionSize(data, start)
            let flags = try at(data, start + 17)
            let mmr = flags & 1 != 0
            let template = (flags >> 1) & 3
            let enableSkip = flags & 8 != 0
            let op = (flags >> 4) & 7
            let defaultPixel = UInt8(flags >> 7)
            let gridWidth = try u32(data, start + 18)
            let gridHeight = try u32(data, start + 22)
            let gridX = Int64(try s32(data, start + 26))
            let gridY = Int64(try s32(data, start + 30))
            let vectorX = Int64(try at(data, start + 34) << 8 | at(data, start + 35))
            let vectorY = Int64(try at(data, start + 36) << 8 | at(data, start + 37))
            var position = start + 38
            var found: [Bitmap]?
            for segment in referred {
                if case let .patterns(patterns) = segments[segment] {
                    found = patterns
                    break
                }
            }
            guard let patterns = found else { throw damaged("a halftone region has no patterns.") }
            if patterns.isEmpty { throw damaged("a halftone region has no patterns.") }
            if gridWidth > maxPixels || gridHeight > maxPixels || Swift.max(gridWidth, 1) * Swift.max(gridHeight, 1) > maxPixels { throw tooLarge() }

            // Each cell is visited, whether it is drawn or not.
            try spend(gridWidth * gridHeight)
            let region = try Bitmap(width, height, self, fill: defaultPixel)
            let (gw, gh) = (Int(gridWidth), Int(gridHeight))
            let (patternWidth, patternHeight) = (Int64(patterns[0].width), Int64(patterns[0].height))
            let bits = Self.codeLength(Int64(patterns.count))

            // Grid cells whose pattern would lie wholly outside the region are skipped (6.6.5.1).
            func cell(_ m: Int, _ n: Int) -> (Int64, Int64) {
                ((gridX + Int64(m) * vectorY + Int64(n) * vectorX) >> 8, (gridY + Int64(m) * vectorX - Int64(n) * vectorY) >> 8)
            }
            func outside(_ x: Int64, _ y: Int64) -> Bool {
                x + patternWidth <= 0 || x >= Int64(width) || y + patternHeight <= 0 || y >= Int64(height)
            }
            var skip: Bitmap?
            if enableSkip {
                let map = try Bitmap(gw, gh, self)
                for m in 0..<gh {
                    for n in 0..<gw {
                        let (x, y) = cell(m, n)
                        if outside(x, y) { map.pixels[m * gw + n] = 1 }
                    }
                }
                skip = map
            }

            // The grey-scale image (annex C.5): its bit planes from the most significant, each Gray-coded on the one above.
            var values = [Int](repeating: 0, count: gw * gh)
            var above: Bitmap?
            let arithmetic = mmr ? nil : Arithmetic(data, position, end)
            let contexts = Contexts(65536)
            let offsets = template == 0 ? [3, -1, -3, -1, 2, -2, -2, -2] : template == 1 ? [3, -1] : [2, -1]
            var plane = bits - 1
            while plane >= 0 {
                let bitmap = try mmr ? self.mmr(data, &position, end, gw, gh) : generic(arithmetic!, contexts, gw, gh, template, false, offsets, skip)
                if let above {
                    for index in 0..<bitmap.pixels.count { bitmap.pixels[index] ^= above.pixels[index] }
                }
                for index in 0..<values.count { values[index] |= Int(bitmap.pixels[index]) << plane }
                above = bitmap
                plane -= 1
            }

            for m in 0..<gh {
                for n in 0..<gw {
                    let (x, y) = cell(m, n)
                    if outside(x, y) { continue }
                    try spend(1 + patternWidth * patternHeight)
                    region.combine(patterns[Swift.min(values[m * gw + n], patterns.count - 1)], Int(x), Int(y), op)
                }
            }
            return region
        }
    }
}
