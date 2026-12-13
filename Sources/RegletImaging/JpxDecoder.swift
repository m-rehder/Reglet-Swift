import Foundation
import RegletCore

/// A component of a decoded JPEG 2000 image: its samples on its own grid, as OpenJPEG gives them.
final class JpxComponent {
    let width: Int
    let height: Int
    /// The horizontal subsampling on the reference grid.
    let dx: Int
    /// The vertical subsampling on the reference grid.
    let dy: Int
    var precision: Int
    var signed: Bool
    /// The samples, rows from the top, clamped to the precision's range.
    var data: [Int32]

    init(_ width: Int, _ height: Int, _ dx: Int, _ dy: Int, _ precision: Int, _ signed: Bool, _ data: [Int32]) {
        (self.width, self.height, self.dx, self.dy, self.precision, self.signed, self.data) = (width, height, dx, dy, precision, signed, data)
    }
}

/// A decoded JPEG 2000 image: its components and the JP2 file's colour space.
struct JpxImage {
    let components: [JpxComponent]
    let colorSpace: Int
}

/// A JPEG 2000 decoder for PDF images (JPXDecode, ISO/IEC 15444-1, ADR-0053 phase 7d), port of the .NET `JpxDecoder`: JP2
/// files and bare codestreams, tiles, any number of components with subsampling, the reversible 5/3 and irreversible 9/7
/// wavelets, every progression order and progression changes, precincts, layers, all code-block styles, SOP and EPH
/// markers, packed packet headers, regions of interest, the component transforms, palettes and channel definitions. The
/// numbers follow OpenJPEG 2.5.4, which poppler decodes with (single-precision 9/7 lifting with fused multiply-adds).
/// Integer coefficients are 32-bit with wrapping arithmetic, as .NET's `int`; every byte read past the data throws where
/// .NET's index check would.
enum JpxDecoder {
    /// Decodes a JPXDecode stream.
    /// - Parameters:
    ///   - data: the stream: a JP2 file or a codestream.
    ///   - palette: whether to apply a JP2 palette and channel definitions (not for an Indexed colour space).
    ///   - maxSamples: the most samples all components together may have.
    ///   - maxWork: the most work decoding may take.
    /// - Returns: the image (nil when it is damaged or exceeds a limit), the work it took and whether a limit was exceeded.
    static func decode(_ data: [UInt8], palette: Bool, maxSamples: Int64, maxWork: Int64) -> (image: JpxImage?, work: Int64, exceeded: Bool) {
        let decoding = Decoding(maxSamples, maxWork)
        var image: JpxImage?
        do {
            image = try decoding.run(data, palette)
        } catch {
        }
        return (decoding.exceeded ? nil : image, decoding.work, decoding.exceeded)
    }

    fileprivate static let lazy = 1
    fileprivate static let reset = 2
    fileprivate static let termAll = 4
    fileprivate static let verticallyCausal = 8
    fileprivate static let segmentationSymbols = 32

    fileprivate static func damaged(_ what: String) -> RegletError { RegletError.image("JPEG 2000: " + what) }

    fileprivate static func ceilDiv(_ value: Int, _ divisor: Int) -> Int { (value + divisor - 1) / divisor }

    fileprivate static func ceilDivPow2(_ value: Int, _ exponent: Int) -> Int { (value + (1 << exponent) - 1) >> exponent }

    /// Coding style of a component (SPcod or SPcoc).
    fileprivate final class Coding {
        var levels = 0
        var blockWidth = 0
        var blockHeight = 0
        var blockStyle = 0
        var reversible = false
        var precinctWidth: [Int] = []
        var precinctHeight: [Int] = []
    }

    /// The tile-wide part of a COD segment and its default component coding.
    fileprivate final class Defaults {
        var order = 0
        var layers = 0
        var mct = 0
        var sop = false
        var eph = false
        var coding = Coding()
    }

    fileprivate final class Quantization {
        var style = 0
        var guardBits = 0
        var exponent: [Int] = []
        var mantissa: [Int] = []
    }

    fileprivate struct Progression {
        let resolutionStart: Int
        let componentStart: Int
        let layerEnd: Int
        let resolutionEnd: Int
        let componentEnd: Int
        let order: Int
    }

    /// Settings from a main or tile-part header; those of single components by component, as many as given.
    fileprivate final class Header {
        var cod: Defaults?
        var qcd: Quantization?
        var progressions: [Progression] = []
        private var cocs: [Int: Coding] = [:]
        private var qccs: [Int: Quantization] = [:]
        private var rois: [Int: Int] = [:]

        func coc(_ component: Int) -> Coding? { cocs[component] }
        func qcc(_ component: Int) -> Quantization? { qccs[component] }
        func roi(_ component: Int) -> Int? { rois[component] }
        func setCoc(_ component: Int, _ coding: Coding) { cocs[component] = coding }
        func setQcc(_ component: Int, _ quantization: Quantization) { qccs[component] = quantization }
        func setRoi(_ component: Int, _ shift: Int) { rois[component] = shift }
    }

    fileprivate final class Tile {
        let index: Int
        let header: Header
        var body: [UInt8] = []
        var packetHeaders: [UInt8]?

        init(_ index: Int) {
            self.index = index
            header = Header()
        }
    }

    fileprivate final class Segment {
        var maxPasses = 0
        var passes = 0
        var length = 0
        var newPasses = 0
        var newLength = 0
    }

    fileprivate final class CodeBlock {
        var x0 = 0, y0 = 0, x1 = 0, y1 = 0
        var style = 0
        var bitplanes = 0
        var lengthBits = 3
        var segments: [Segment] = []
        var data: [UInt8] = []
    }

    fileprivate final class Precinct {
        var wide = 0
        var high = 0
        var blocks: [CodeBlock] = []
        var inclusion: TagTree?
        var zeroPlanes: TagTree?
    }

    fileprivate final class Band {
        var orientation = 0
        var x0 = 0, y0 = 0, x1 = 0, y1 = 0
        var bitplanes = 0
        var stepSize: Float = 0
        var precincts: [Precinct] = []

        var empty: Bool { x0 >= x1 || y0 >= y1 }
    }

    fileprivate final class Resolution {
        var x0 = 0, y0 = 0, x1 = 0, y1 = 0
        var precinctWidth = 0
        var precinctHeight = 0
        var wide = 0
        var high = 0
        var bands: [Band] = []
    }

    fileprivate final class TileComponent {
        var x0 = 0, y0 = 0, x1 = 0, y1 = 0
        var dx = 1
        var dy = 1
        var coding = Coding()
        var quantization = Quantization()
        var roiShift = 0
        var resolutions: [Resolution] = []
        var integers: [Int32] = []
        var floats: [Float] = []

        var width: Int { x1 - x0 }
        var height: Int { y1 - y0 }
    }

    /// A tag tree (B.10.2): the leaves' values coded as the minimum over ever smaller grids.
    fileprivate final class TagTree {
        private var parent: [Int]
        private var value: [Int]
        private var low: [Int]

        init(_ width: Int, _ height: Int) {
            var count = 0
            var sizes: [(width: Int, height: Int)] = []
            var (w, h) = (width, height)
            while true {
                sizes.append((w, h))
                count += w * h
                if w * h <= 1 { break }
                (w, h) = ((w + 1) / 2, (h + 1) / 2)
            }
            parent = [Int](repeating: -1, count: count)
            value = [Int](repeating: Int(Int32.max), count: count)
            low = [Int](repeating: 0, count: count)
            var start = 0
            for level in 0..<sizes.count {
                let (levelWidth, levelHeight) = sizes[level]
                let next = start + levelWidth * levelHeight
                for y in 0..<levelHeight {
                    for x in 0..<levelWidth {
                        parent[start + y * levelWidth + x] = level + 1 < sizes.count ? next + y / 2 * sizes[level + 1].width + x / 2 : -1
                    }
                }
                start = next
            }
        }

        /// Whether the leaf's value is below the threshold, reading the bits that tell (as OpenJPEG's opj_tgt_decode).
        func decode(_ bits: HeaderBits, _ leaf: Int, _ threshold: Int, _ path: inout [Int]) -> Bool {
            var depth = 0
            var node = leaf
            while parent[node] >= 0 {
                path[depth] = node
                depth += 1
                node = parent[node]
            }
            var current = 0
            while true {
                if current > low[node] { low[node] = current } else { current = low[node] }
                while current < threshold && current < value[node] {
                    if bits.bit() != 0 { value[node] = current } else { current += 1 }
                }
                low[node] = current
                if depth == 0 { break }
                depth -= 1
                node = path[depth]
            }
            return value[node] < threshold
        }
    }

    /// Packet header bits (B.10.1): after a byte 0xFF the next byte gives only seven bits.
    fileprivate final class HeaderBits {
        private let data: [UInt8]
        var position = 0
        var end = 0
        private var buffer: UInt32 = 0
        private var count = 0

        init(_ data: [UInt8]) { self.data = data }

        func start(_ position: Int, _ end: Int) {
            self.position = position
            self.end = end
            buffer = 0
            count = 0
        }

        private func byteIn() {
            buffer = (buffer << 8) & 0xFFFF
            count = buffer == 0xFF00 ? 7 : 8
            if position < end {
                buffer |= UInt32(data[position])
                position += 1
            }
        }

        func bit() -> Int {
            if count == 0 { byteIn() }
            count -= 1
            return Int(buffer >> UInt32(count)) & 1
        }

        func bits(_ count: Int) -> Int {
            var value = 0
            for _ in 0..<count { value = value << 1 | bit() }
            return value
        }

        func align() {
            if buffer & 0xFF == 0xFF { byteIn() }
            count = 0
        }
    }

    /// Raw (bypass) coding passes: bits as they are, with a stuffed bit after 0xFF.
    fileprivate final class RawBits {
        private let data: [UInt8]
        private let end: Int
        private var position: Int
        private var c = 0
        private var count = 0

        init(_ data: [UInt8], _ start: Int, _ end: Int) { (self.data, self.position, self.end) = (data, start, end) }

        // Past the end the decoder reads 0xFF, as OpenJPEG's synthetic end marker gives it.
        private func byte(_ at: Int) -> Int { at < end ? Int(data[at]) : 0xFF }

        func bit() -> Int {
            if count == 0 {
                if c == 0xFF {
                    if byte(position) > 0x8F {
                        (c, count) = (0xFF, 8)
                    } else {
                        c = byte(position)
                        position += 1
                        count = 7
                    }
                } else {
                    c = byte(position)
                    position += 1
                    count = 8
                }
            }
            count -= 1
            return (c >> count) & 1
        }
    }

    fileprivate final class Decoding {
        var work: Int64 = 0
        var exceeded = false
        private let maxSamples: Int
        private let maxWork: Int64

        private var data: [UInt8] = []
        private var components = 0
        private var x0 = 0, y0 = 0, x1 = 0, y1 = 0, tileX0 = 0, tileY0 = 0, tileWidth = 0, tileHeight = 0
        private var tilesWide = 0, tilesHigh = 0
        private var precision: [Int] = []
        private var signed: [Bool] = []
        private var dx: [Int] = []
        private var dy: [Int] = []
        private var main = Header()
        private var ppm: [UInt8] = []
        private var ppmPosition = 0
        private var hasPpm = false

        init(_ maxSamples: Int64, _ maxWork: Int64) {
            self.maxSamples = Int(maxSamples)
            self.maxWork = maxWork
        }

        func spend(_ units: Int) throws {
            work += Int64(units)
            if work > maxWork {
                exceeded = true
                throw RegletError.image("JPEG 2000: the image takes more work than the limit allows.")
            }
        }

        private func tooLarge() -> RegletError {
            exceeded = true
            return RegletError.image("JPEG 2000: the image is larger than the limit allows.")
        }

        /// A byte of the data; past it throws (as .NET's index check does).
        private func b(_ at: Int) throws -> Int {
            guard at >= 0 && at < data.count else { throw damaged("the data ends early.") }
            return Int(data[at])
        }

        private func u16(_ at: Int) throws -> Int { try b(at) << 8 | b(at + 1) }

        private func u32(_ at: Int) throws -> Int { try u16(at) << 16 | u16(at + 2) }

        func run(_ data: [UInt8], _ palette: Bool) throws -> JpxImage {
            self.data = data
            if data.count >= 12, try u32(0) == 12, try u32(4) == 0x6A50_2020 {
                return try file(palette)
            }
            return JpxImage(components: try codestream(0, data.count), colorSpace: 0)
        }

        /// The boxes between two offsets: type, start of the contents and end.
        private func boxes(_ start: Int, _ end: Int) throws -> [(type: Int, start: Int, end: Int)] {
            var result: [(Int, Int, Int)] = []
            var position = start
            while position + 8 <= end {
                var length = try u32(position)
                let type = try u32(position + 4)
                var header = 8
                if length == 1 {
                    if position + 16 > end { break }
                    // Only lengths that fit 63 bits matter: longer ones run past the end anyway.
                    let high = try u32(position + 8)
                    length = try high >= 0x8000_0000 ? Int.max : high << 32 | u32(position + 12)
                    header = 16
                } else if length == 0 {
                    length = end - position
                }
                if length < header || length > end - position {
                    // A box running past the end (a codestream cut short) is read to the end.
                    length = end - position
                    if length < header { break }
                }
                result.append((type, position + header, position + length))
                position += length
            }
            return result
        }

        /// A JP2 file: the header box (colour, palette, component mapping, channel definitions) and the codestream.
        private func file(_ palette: Bool) throws -> JpxImage {
            var colorSpace = 0
            var hasColor = false
            var entries: [Int32]?
            var channelPrecision: [Int] = []
            var channelSigned: [Bool] = []
            var mapping: [(component: Int, type: Int, column: Int)]?
            var definitions: [(channel: Int, type: Int, association: Int)]?
            var components: [JpxComponent]?
            for (type, start, end) in try boxes(0, data.count) {
                if type == 0x6A70_3268 {
                    for (inner, from, to) in try boxes(start, end) {
                        switch inner {
                        case 0x636F_6C72 where !hasColor && to - from >= 3:
                            // Only the first colour specification counts; an ICC profile (method 2) gives no enumerated space.
                            hasColor = true
                            if try b(from) == 1 && to - from >= 7 { colorSpace = try Swift.min(u32(from + 3), Int(Int32.max)) }
                        case 0x7063_6C72 where to - from >= 3:
                            let count = try u16(from)
                            let channels = try b(from + 2)
                            if count < 1 || count > 1024 || channels < 1 || to - from < 3 + channels { throw damaged("a palette is damaged.") }
                            for channel in 0..<channels where try (b(from + 3 + channel) & 0x7F) + 1 > 31 { throw damaged("a palette is damaged.") }
                            channelPrecision = []
                            channelSigned = []
                            for channel in 0..<channels {
                                channelPrecision.append(try (b(from + 3 + channel) & 0x7F) + 1)
                                channelSigned.append(try b(from + 3 + channel) >> 7 != 0)
                            }
                            var values = [Int32](repeating: 0, count: count * channels)
                            var at = from + 3 + channels
                            for entry in 0..<count {
                                for channel in 0..<channels {
                                    let bytes = Swift.min((channelPrecision[channel] + 7) >> 3, 4)
                                    var value: UInt32 = 0
                                    for _ in 0..<bytes {
                                        value = try value << 8 | (at < to ? UInt32(b(at)) : 0)
                                        at += 1
                                    }
                                    values[entry * channels + channel] = Int32(truncatingIfNeeded: value)
                                }
                            }
                            entries = values
                        case 0x636D_6170:
                            var list: [(Int, Int, Int)] = []
                            for index in 0..<((to - from) / 4) {
                                let at4 = from + 4 * index
                                list.append((try u16(at4), try b(at4 + 2), try b(at4 + 3)))
                            }
                            mapping = list
                        case 0x6364_6566 where to - from >= 2:
                            let number = try Swift.min(u16(from), (to - from - 2) / 6)
                            var list: [(Int, Int, Int)] = []
                            for index in 0..<number {
                                let at6 = from + 2 + 6 * index
                                list.append((try u16(at6), try u16(at6 + 2), try u16(at6 + 4)))
                            }
                            definitions = list
                        default:
                            break
                        }
                    }
                } else if type == 0x6A70_3263 {
                    components = try codestream(start, end)
                    break
                }
            }
            guard var result = components else { throw damaged("the file has no codestream.") }
            if palette, let entries {
                result = try self.palette(result, entries, channelPrecision, channelSigned, mapping)
            }
            if palette, let definitions { try define(&result, definitions) }
            return JpxImage(components: result, colorSpace: colorSpace)
        }

        /// Components mapped through the palette (as OpenJPEG's opj_jp2_apply_pclr).
        private func palette(_ components: [JpxComponent], _ entries: [Int32], _ precision: [Int], _ signed: [Bool],
                             _ mapping: [(component: Int, type: Int, column: Int)]?) throws -> [JpxComponent] {
            let channels = precision.count
            guard let mapping, mapping.count >= channels else { throw damaged("a palette has no component mapping.") }
            let count = entries.count / channels
            var total = 0
            var result: [JpxComponent] = []
            for channel in 0..<channels {
                let (component, type, column) = mapping[channel]
                if component >= components.count || (type != 0 && column != channel) || column >= channels {
                    throw damaged("a component mapping is damaged.")
                }
                let source = components[component]
                // The component the channel maps to counts, not the first: they may differ in size.
                total += source.data.count
                if total > maxSamples { throw tooLarge() }
                try spend(source.data.count)
                let samples = source.data.map { type == 0 ? $0 : entries[Swift.min(Swift.max(Int($0), 0), count - 1) * channels + column] }
                result.append(JpxComponent(source.width, source.height, source.dx, source.dy, precision[channel], signed[channel], samples))
            }
            return result
        }

        /// Colour channels put in the order the channel definitions give (as OpenJPEG's opj_jp2_apply_cdef).
        private func define(_ components: inout [JpxComponent], _ given: [(channel: Int, type: Int, association: Int)]) throws {
            var definitions = given
            for index in 0..<definitions.count {
                let (channel, type, association) = definitions[index]
                if channel >= components.count || association == 0 || association == 65535 { continue }
                let target = association - 1
                if target >= components.count || channel == target || type != 0 { continue }
                components.swapAt(channel, target)
                try spend(definitions.count - index)
                for later in (index + 1)..<definitions.count {
                    if definitions[later].channel == channel {
                        definitions[later].channel = target
                    } else if definitions[later].channel == target {
                        definitions[later].channel = channel
                    }
                }
            }
        }

        /// A codestream: the main header, the tile-parts, then each tile decoded into the components.
        private func codestream(_ start: Int, _ end: Int) throws -> [JpxComponent] {
            if end - start < 4 { throw damaged("the codestream does not start with SOC.") }
            if try u16(start) != 0xFF4F { throw damaged("the codestream does not start with SOC.") }
            var position = start + 2
            var sawSize = false
            while true {
                if position + 4 > end { throw damaged("the main header ends early.") }
                let marker = try u16(position)
                if marker == 0xFF90 { break }
                let length = try u16(position + 2)
                let from = position + 4
                let to = position + 2 + length
                if length < 2 || to > end || marker >> 8 != 0xFF { throw damaged("a marker segment of the main header is damaged.") }
                if marker == 0xFF51 {
                    try size(from, to)
                    sawSize = true
                } else if !sawSize {
                    throw damaged("the main header does not start with SIZ.")
                } else if marker == 0xFF60 {
                    // Packed packet headers of the tile-parts, in the order of their Zppm (read in the order given).
                    hasPpm = true
                    for at in stride(from: from + 1, to: to, by: 1) { ppm.append(UInt8(try b(at))) }
                } else {
                    try markerSegment(main, marker, from, to)
                }
                position = to
            }
            if main.cod == nil || main.qcd == nil { throw damaged("the main header has no COD or QCD.") }

            // The tile-parts, in order: each tile's bodies (and packed headers) joined.
            var tiles: [Int: Tile] = [:]
            var order: [Tile] = []
            while position + 12 <= end, try u16(position) == 0xFF90 {
                let index = try u16(position + 4)
                let partLength = try u32(position + 6)
                if try u16(position + 2) != 10 || index >= tilesWide * tilesHigh || (partLength > 0 && partLength < 14) {
                    throw damaged("a tile-part header is damaged.")
                }
                var partEnd = Swift.min(position + partLength, end)
                if partLength == 0 {
                    let closed = try end >= position + 2 && u16(end - 2) == 0xFFD9
                    partEnd = closed ? end - 2 : end
                }
                let tile: Tile
                if let known = tiles[index] {
                    tile = known
                } else {
                    tile = Tile(index)
                    tiles[index] = tile
                    order.append(tile)
                }
                try spend(1)
                position += 12
                while position + 2 <= partEnd, try u16(position) != 0xFF93 {
                    if position + 4 > partEnd { throw damaged("a tile-part header ends early.") }
                    let marker = try u16(position)
                    let length = try u16(position + 2)
                    let to = position + 2 + length
                    if length < 2 || to > partEnd || marker >> 8 != 0xFF { throw damaged("a marker segment of a tile-part header is damaged.") }
                    if marker == 0xFF61 {
                        if tile.packetHeaders == nil { tile.packetHeaders = [] }
                        for at in stride(from: position + 5, to: to, by: 1) { tile.packetHeaders!.append(UInt8(try b(at))) }
                    } else {
                        try markerSegment(tile.header, marker, position + 4, to)
                    }
                    position = to
                }
                position = Swift.min(position + 2, partEnd)
                if position < partEnd { tile.body.append(contentsOf: data[position..<partEnd]) }
                if hasPpm {
                    // Each tile-part's packet headers, prefixed by their length.
                    if ppmPosition + 4 > ppm.count { throw damaged("the packed packet headers end early.") }
                    var count = Int(ppm[ppmPosition]) << 24 | Int(ppm[ppmPosition + 1]) << 16 | Int(ppm[ppmPosition + 2]) << 8 | Int(ppm[ppmPosition + 3])
                    ppmPosition += 4
                    count = Swift.min(count, ppm.count - ppmPosition)
                    if tile.packetHeaders == nil { tile.packetHeaders = [] }
                    tile.packetHeaders!.append(contentsOf: ppm[ppmPosition..<(ppmPosition + count)])
                    ppmPosition += count
                }
                position = partEnd
            }

            // The image's components; tiles without data stay 0, as OpenJPEG leaves them.
            var result: [JpxComponent] = []
            for component in 0..<components {
                let width = ceilDiv(x1, dx[component]) - ceilDiv(x0, dx[component])
                let height = ceilDiv(y1, dy[component]) - ceilDiv(y0, dy[component])
                result.append(JpxComponent(width, height, dx[component], dy[component], precision[component], signed[component],
                                           [Int32](repeating: 0, count: width * height)))
            }
            for tile in order { try decodeTile(tile, result) }
            return result
        }

        /// The image and tile size (SIZ).
        private func size(_ from: Int, _ to: Int) throws {
            if to - from < 38 { throw damaged("SIZ is damaged.") }
            let capabilities = try u16(from)
            if capabilities & 0x4000 != 0 { throw damaged("high-throughput codestreams (Part 15) are not supported.") }
            x1 = try u32(from + 2)
            y1 = try u32(from + 6)
            x0 = try u32(from + 10)
            y0 = try u32(from + 14)
            tileWidth = try u32(from + 18)
            tileHeight = try u32(from + 22)
            tileX0 = try u32(from + 26)
            tileY0 = try u32(from + 30)
            components = try u16(from + 34)
            if x0 >= x1 || y0 >= y1 || tileWidth == 0 || tileHeight == 0 || tileX0 > x0 || tileY0 > y0
                || tileX0 + tileWidth <= x0 || tileY0 + tileHeight <= y0 || components < 1 || to - from < 36 + 3 * components {
                throw damaged("SIZ is damaged.")
            }
            let wide = ceilDiv(x1 - tileX0, tileWidth)
            let high = ceilDiv(y1 - tileY0, tileHeight)
            if wide > 65535 || high > 65535 || wide * high > 65535 { throw damaged("the image has more than 65,535 tiles.") }
            (tilesWide, tilesHigh) = (wide, high)
            precision = []
            signed = []
            dx = []
            dy = []
            var samples = 0
            for component in 0..<components {
                let at = from + 36 + 3 * component
                precision.append((try b(at) & 0x7F) + 1)
                signed.append(try b(at) >> 7 != 0)
                dx.append(try b(at + 1))
                dy.append(try b(at + 2))
                if precision[component] > 31 || dx[component] == 0 || dy[component] == 0 { throw damaged("SIZ is damaged.") }
                // Each side on its own first: their product could overflow.
                let width = ceilDiv(x1, dx[component]) - ceilDiv(x0, dx[component])
                let height = ceilDiv(y1, dy[component]) - ceilDiv(y0, dy[component])
                if width > maxSamples || height > maxSamples || width * height > maxSamples - samples { throw tooLarge() }
                if width == 0 || height == 0 { throw damaged("a component has no samples.") }
                samples += width * height
            }
            try spend(samples)
            main = Header()
        }

        private func componentIndex(_ at: inout Int) throws -> Int {
            if components < 257 {
                at += 1
                return try b(at - 1)
            }
            at += 2
            return try u16(at - 2)
        }

        /// A marker segment of a main or tile-part header; others (TLM, PLM, PLT, CRG, COM) are skipped.
        private func markerSegment(_ header: Header, _ marker: Int, _ from: Int, _ to: Int) throws {
            var at = from
            switch marker {
            case 0xFF50:
                throw damaged("high-throughput codestreams (Part 15) are not supported.")
            case 0xFF52:
                if to - from < 10 { throw damaged("COD is damaged.") }
                let style = try b(at)
                let defaults = Defaults()
                defaults.order = try b(at + 1)
                defaults.layers = try u16(at + 2)
                defaults.mct = try b(at + 4)
                defaults.sop = style & 2 != 0
                defaults.eph = style & 4 != 0
                defaults.coding = try readCoding(at + 5, to, style & 1 != 0)
                if defaults.layers == 0 || defaults.order > 4 { throw damaged("COD is damaged.") }
                header.cod = defaults
            case 0xFF53:
                if at + (components < 257 ? 1 : 2) > to { throw damaged("COC is damaged.") }
                let coded = try componentIndex(&at)
                if coded >= components || at >= to { throw damaged("COC is damaged.") }
                header.setCoc(coded, try readCoding(at + 1, to, try b(at) & 1 != 0))
            case 0xFF5C:
                header.qcd = try readQuantization(at, to)
            case 0xFF5D:
                if at + (components < 257 ? 1 : 2) > to { throw damaged("QCC is damaged.") }
                let quantized = try componentIndex(&at)
                if quantized >= components { throw damaged("QCC is damaged.") }
                header.setQcc(quantized, try readQuantization(at, to))
            case 0xFF5E:
                if at + (components < 257 ? 1 : 2) > to { throw damaged("RGN is damaged.") }
                let shifted = try componentIndex(&at)
                if shifted >= components || at + 2 > to { throw damaged("RGN is damaged.") }
                header.setRoi(shifted, try b(at + 1))
            case 0xFF5F:
                let size = components < 257 ? 7 : 9
                while at + size <= to {
                    var entry = at
                    let resolutionStart = try b(entry)
                    entry += 1
                    let componentStart = try componentIndex(&entry)
                    let layerEnd = try u16(entry)
                    entry += 2
                    let resolutionEnd = try b(entry)
                    entry += 1
                    var componentEnd = try componentIndex(&entry)
                    if componentEnd == 0 { componentEnd = components < 257 ? 256 : 16384 }
                    // At most 32 changes, main and tile together, as OpenJPEG takes.
                    if (header === main ? 0 : main.progressions.count) + header.progressions.count >= 32 {
                        throw damaged("more than 32 progression order changes.")
                    }
                    header.progressions.append(Progression(resolutionStart: resolutionStart, componentStart: componentStart, layerEnd: layerEnd,
                                                           resolutionEnd: resolutionEnd, componentEnd: componentEnd, order: try b(entry)))
                    try spend(1)
                    at += size
                }
            default:
                break
            }
        }

        private func readCoding(_ at: Int, _ to: Int, _ precincts: Bool) throws -> Coding {
            if to - at < 5 { throw damaged("a coding style is damaged.") }
            let coding = Coding()
            coding.levels = try b(at)
            coding.blockWidth = (try b(at + 1) & 0xF) + 2
            coding.blockHeight = (try b(at + 2) & 0xF) + 2
            coding.blockStyle = try b(at + 3)
            coding.reversible = try b(at + 4) == 1
            let transform = try b(at + 4)
            if coding.levels > 32 || coding.blockWidth > 10 || coding.blockHeight > 10 || coding.blockWidth + coding.blockHeight > 12 || transform > 1 {
                throw damaged("a coding style is damaged.")
            }
            if coding.blockStyle & 0x40 != 0 { throw damaged("high-throughput code-blocks (Part 15) are not supported.") }
            coding.precinctWidth = [Int](repeating: 15, count: coding.levels + 1)
            coding.precinctHeight = [Int](repeating: 15, count: coding.levels + 1)
            if precincts {
                for resolution in 0...coding.levels {
                    if at + 5 + resolution >= to { throw damaged("a coding style is damaged.") }
                    let size = try b(at + 5 + resolution)
                    (coding.precinctWidth[resolution], coding.precinctHeight[resolution]) = (size & 0xF, size >> 4)
                    if resolution > 0 && (coding.precinctWidth[resolution] == 0 || coding.precinctHeight[resolution] == 0) {
                        throw damaged("a coding style is damaged.")
                    }
                }
            }
            return coding
        }

        private func readQuantization(_ at: Int, _ to: Int) throws -> Quantization {
            if at >= to { throw damaged("a quantization is damaged.") }
            let quantization = Quantization()
            quantization.style = try b(at) & 0x1F
            quantization.guardBits = try b(at) >> 5
            var count: Int
            switch quantization.style {
            case 0: count = to - at - 1
            case 1: count = to - at >= 3 ? 1 : 0
            case 2: count = (to - at - 1) / 2
            default: throw damaged("a quantization is damaged.")
            }
            count = Swift.min(count, 97)
            if count == 0 { throw damaged("a quantization is damaged.") }
            quantization.exponent = [Int](repeating: 0, count: count)
            quantization.mantissa = [Int](repeating: 0, count: count)
            for band in 0..<count {
                if quantization.style == 0 {
                    quantization.exponent[band] = try b(at + 1 + band) >> 3
                } else {
                    let value = try u16(at + 1 + 2 * band)
                    (quantization.exponent[band], quantization.mantissa[band]) = (value >> 11, value & 0x7FF)
                }
            }
            return quantization
        }

        /// A band's step exponent and mantissa (derived ones as OpenJPEG computes them).
        private static func step(_ quantization: Quantization, _ band: Int) throws -> (exponent: Int, mantissa: Int) {
            if quantization.style == 1 {
                let exponent = band == 0 ? quantization.exponent[0] : Swift.max(quantization.exponent[0] - (band - 1) / 3, 0)
                return (exponent, quantization.mantissa[0])
            }
            if band >= quantization.exponent.count { throw damaged("a quantization has too few step sizes.") }
            return (quantization.exponent[band], quantization.mantissa[band])
        }

        private func decodeTile(_ tile: Tile, _ result: [JpxComponent]) throws {
            let column = tile.index % tilesWide
            let row = tile.index / tilesWide
            let tx0 = Swift.max(tileX0 + column * tileWidth, x0)
            let ty0 = Swift.max(tileY0 + row * tileHeight, y0)
            let tx1 = Swift.min(tileX0 + (column + 1) * tileWidth, x1)
            let ty1 = Swift.min(tileY0 + (row + 1) * tileHeight, y1)
            let defaults = tile.header.cod ?? main.cod!
            var parts: [TileComponent] = []
            for component in 0..<components {
                let part = TileComponent()
                part.x0 = ceilDiv(tx0, dx[component])
                part.y0 = ceilDiv(ty0, dy[component])
                part.x1 = ceilDiv(tx1, dx[component])
                part.y1 = ceilDiv(ty1, dy[component])
                part.dx = dx[component]
                part.dy = dy[component]
                part.coding = tile.header.coc(component) ?? tile.header.cod?.coding ?? main.coc(component) ?? main.cod!.coding
                part.quantization = tile.header.qcc(component) ?? tile.header.qcd ?? main.qcc(component) ?? main.qcd!
                part.roiShift = tile.header.roi(component) ?? main.roi(component) ?? 0
                // A tile-component costs its structures even when it is tiny (many tiles of many components).
                try spend(1000)
                try layout(part, precision[component])
                parts.append(part)
            }

            try readPackets(tile, parts, defaults, tx0, ty0, tx1, ty1)

            let tier1 = Tier1(self)
            for part in parts {
                if part.coding.reversible {
                    part.integers = [Int32](repeating: 0, count: part.width * part.height)
                } else {
                    part.floats = [Float](repeating: 0, count: part.width * part.height)
                }
                for resolution in 0..<part.resolutions.count {
                    for band in part.resolutions[resolution].bands {
                        // Where the band starts in the tile-component (as OpenJPEG lays the sub-bands out).
                        var offsetX = 0
                        var offsetY = 0
                        if resolution > 0 {
                            let previous = part.resolutions[resolution - 1]
                            offsetX = band.orientation & 1 != 0 ? previous.x1 - previous.x0 : 0
                            offsetY = band.orientation & 2 != 0 ? previous.y1 - previous.y0 : 0
                        }
                        for precinct in band.precincts {
                            for block in precinct.blocks {
                                try tier1.decode(block, band, part, offsetX + block.x0 - band.x0, offsetY + block.y0 - band.y0)
                            }
                        }
                    }
                }
                // Each level transforms its own resolution only: two passes over its rows and columns.
                try spend(part.resolutions.dropFirst().reduce(0) { $0 + 2 * ($1.x1 - $1.x0 + 1) * ($1.y1 - $1.y0 + 1) })
                if part.coding.reversible { Wavelet.inverse53(part) } else { Wavelet.inverse97(part) }
            }

            // The component transform of the first three components, when they have the same size and transform.
            if defaults.mct == 1 && components >= 3 && parts[0].width == parts[1].width && parts[0].width == parts[2].width
                && parts[0].height == parts[1].height && parts[0].height == parts[2].height
                && parts[0].coding.reversible == parts[1].coding.reversible && parts[0].coding.reversible == parts[2].coding.reversible {
                try spend(parts[0].width * parts[0].height)
                if parts[0].coding.reversible {
                    for index in 0..<parts[0].integers.count {
                        let (y, u, v) = (parts[0].integers[index], parts[1].integers[index], parts[2].integers[index])
                        let g = y &- ((u &+ v) >> 2)
                        (parts[0].integers[index], parts[1].integers[index], parts[2].integers[index]) = (v &+ g, g, u &+ g)
                    }
                } else {
                    for index in 0..<parts[0].floats.count {
                        let (luma, cb, cr) = (parts[0].floats[index], parts[1].floats[index], parts[2].floats[index])
                        parts[0].floats[index] = luma.addingProduct(cr, 1.402)
                        parts[1].floats[index] = luma.addingProduct(-cb, 0.34413).addingProduct(-cr, 0.71414)
                        parts[2].floats[index] = luma.addingProduct(cb, 1.772)
                    }
                }
            }

            // Level shift and clamp (rounding to even, as lrintf), into the image.
            for component in 0..<components {
                let part = parts[component]
                let target = result[component]
                let bits = precision[component]
                let (low, high) = signed[component] ? (-(1 << (bits - 1)), (1 << (bits - 1)) - 1) : (0, (1 << bits) - 1)
                let shift = signed[component] ? 0 : 1 << (bits - 1)
                let left = part.x0 - ceilDiv(x0, dx[component])
                let top = part.y0 - ceilDiv(y0, dy[component])
                for y in 0..<part.height {
                    for x in 0..<part.width {
                        let index = y * part.width + x
                        var value: Int
                        if part.coding.reversible {
                            value = Int(part.integers[index])
                        } else {
                            let real = part.floats[index]
                            value = real > Float(Int32.max) ? high - shift : real < Float(Int32.min) ? low - shift
                                : real.isNaN ? 0 : Int(real.rounded(.toNearestOrEven))
                        }
                        target.data[(top + y) * target.width + left + x] = Int32(Swift.min(Swift.max(value + shift, low), high))
                    }
                }
            }
        }

        /// The resolutions, sub-bands, precincts and code-blocks of a tile-component (as OpenJPEG's opj_tcd_init_tile).
        private func layout(_ part: TileComponent, _ precision: Int) throws {
            let coding = part.coding
            part.resolutions = []
            for r in 0...coding.levels {
                let level = coding.levels - r
                let resolution = Resolution()
                resolution.x0 = ceilDivPow2(part.x0, level)
                resolution.y0 = ceilDivPow2(part.y0, level)
                resolution.x1 = ceilDivPow2(part.x1, level)
                resolution.y1 = ceilDivPow2(part.y1, level)
                resolution.precinctWidth = coding.precinctWidth[r]
                resolution.precinctHeight = coding.precinctHeight[r]
                part.resolutions.append(resolution)
                let (pdx, pdy) = (resolution.precinctWidth, resolution.precinctHeight)
                let startX = (resolution.x0 >> pdx) << pdx
                let startY = (resolution.y0 >> pdy) << pdy
                let endX = ceilDivPow2(resolution.x1, pdx) << pdx
                let endY = ceilDivPow2(resolution.y1, pdy) << pdy
                let wide = resolution.x0 == resolution.x1 ? 0 : (endX - startX) >> pdx
                let high = resolution.y0 == resolution.y1 ? 0 : (endY - startY) >> pdy
                if wide > maxSamples || high > maxSamples || wide * high > maxSamples { throw tooLarge() }
                (resolution.wide, resolution.high) = (wide, high)
                try spend(128 * wide * high)

                let (groupX, groupY, groupWidth, groupHeight) = r == 0
                    ? (startX, startY, pdx, pdy)
                    : (ceilDivPow2(startX, 1), ceilDivPow2(startY, 1), pdx - 1, pdy - 1)
                let blockWidth = Swift.min(coding.blockWidth, groupWidth)
                let blockHeight = Swift.min(coding.blockHeight, groupHeight)
                for b in 0..<(r == 0 ? 1 : 3) {
                    let orientation = r == 0 ? 0 : b + 1
                    let band = Band()
                    band.orientation = orientation
                    if r == 0 {
                        (band.x0, band.y0, band.x1, band.y1) = (resolution.x0, resolution.y0, resolution.x1, resolution.y1)
                    } else {
                        let (bx, by) = (orientation & 1, orientation >> 1)
                        band.x0 = ceilDivPow2(part.x0 - (bx << level), level + 1)
                        band.y0 = ceilDivPow2(part.y0 - (by << level), level + 1)
                        band.x1 = ceilDivPow2(part.x1 - (bx << level), level + 1)
                        band.y1 = ceilDivPow2(part.y1 - (by << level), level + 1)
                    }

                    // Steps: the decoder's gain is 0 for the 9/7 wavelet (OpenJPEG's BUG_WEIRD_TWO_INVK compensation).
                    let (exponent, mantissa) = try Self.step(part.quantization, r == 0 ? 0 : 3 * (r - 1) + orientation)
                    let gain = coding.reversible ? (orientation == 0 ? 0 : orientation == 3 ? 2 : 1) : 0
                    band.stepSize = Float((1.0 + Double(mantissa) / 2048.0) * pow(2.0, Double(precision + gain - exponent)))
                    band.bitplanes = exponent + part.quantization.guardBits - 1
                    resolution.bands.append(band)
                    band.precincts = []
                    band.precincts.reserveCapacity(wide * high)
                    for p in 0..<(wide * high) {
                        let precinct = Precinct()
                        band.precincts.append(precinct)
                        if band.empty { continue }
                        let cellX = groupX + ((p % wide) << groupWidth)
                        let cellY = groupY + ((p / wide) << groupHeight)
                        let px0 = Swift.max(cellX, band.x0)
                        let py0 = Swift.max(cellY, band.y0)
                        let px1 = Swift.min(cellX + (1 << groupWidth), band.x1)
                        let py1 = Swift.min(cellY + (1 << groupHeight), band.y1)
                        if px0 >= px1 || py0 >= py1 { continue }
                        let blockX = (px0 >> blockWidth) << blockWidth
                        let blockY = (py0 >> blockHeight) << blockHeight
                        precinct.wide = ((ceilDivPow2(px1, blockWidth) << blockWidth) - blockX) >> blockWidth
                        precinct.high = ((ceilDivPow2(py1, blockHeight) << blockHeight) - blockY) >> blockHeight
                        try spend(128 * precinct.wide * precinct.high)
                        precinct.blocks = []
                        precinct.blocks.reserveCapacity(precinct.wide * precinct.high)
                        for k in 0..<(precinct.wide * precinct.high) {
                            let startBlockX = blockX + ((k % precinct.wide) << blockWidth)
                            let startBlockY = blockY + ((k / precinct.wide) << blockHeight)
                            let block = CodeBlock()
                            block.x0 = Swift.max(startBlockX, px0)
                            block.y0 = Swift.max(startBlockY, py0)
                            block.x1 = Swift.min(startBlockX + (1 << blockWidth), px1)
                            block.y1 = Swift.min(startBlockY + (1 << blockHeight), py1)
                            block.style = coding.blockStyle
                            precinct.blocks.append(block)
                        }
                    }
                }
            }
        }

        /// The packets of a tile in its progression order or orders (B.12), each read once.
        private func readPackets(_ tile: Tile, _ parts: [TileComponent], _ defaults: Defaults, _ tx0: Int, _ ty0: Int, _ tx1: Int, _ ty1: Int) throws {
            let reader = PacketReader(self, tile.body, tile.packetHeaders, defaults.sop, defaults.eph)
            let resolutions = parts.map(\.resolutions.count).max() ?? 0
            // A tile's progression changes come after the main header's (as OpenJPEG reads them).
            var progressions = main.progressions + tile.header.progressions
            var read: Set<[Int]>?
            if progressions.isEmpty {
                progressions = [Progression(resolutionStart: 0, componentStart: 0, layerEnd: defaults.layers, resolutionEnd: resolutions,
                                            componentEnd: components, order: defaults.order)]
            } else {
                read = []
            }

            // The smallest steps between precinct corners over all components and resolutions.
            var stepX = Int.max, stepY = Int.max
            for part in parts {
                for r in 0..<part.resolutions.count {
                    let level = part.resolutions.count - 1 - r
                    stepX = Swift.min(stepX, part.dx << Swift.min(part.resolutions[r].precinctWidth + level, 40))
                    stepY = Swift.min(stepY, part.dy << Swift.min(part.resolutions[r].precinctHeight + level, 40))
                }
            }

            for progression in progressions {
                let layers = Swift.min(progression.layerEnd, defaults.layers)
                let resolutionEnd = Swift.min(progression.resolutionEnd, resolutions)
                let componentEnd = Swift.min(progression.componentEnd, components)
                if layers <= 0 || progression.resolutionStart >= resolutionEnd || progression.componentStart >= componentEnd { continue }
                func packet(_ layer: Int, _ resolution: Int, _ component: Int, _ precinct: Int) throws {
                    // A packet remembered for a progression change costs its entry in the set.
                    try spend(read == nil ? 1 : 32)
                    if read == nil || read!.insert([layer, resolution, component, precinct]).inserted {
                        try reader.read(parts[component].resolutions[resolution], layer, precinct)
                    }
                }

                func at(_ component: Int, _ resolution: Int, _ x: Int, _ y: Int) -> Int? {
                    let part = parts[component]
                    if resolution >= part.resolutions.count { return nil }
                    let res = part.resolutions[resolution]
                    let level = part.resolutions.count - 1 - resolution
                    let (scaleX, scaleY) = (part.dx << level, part.dy << level)
                    let (rx0, ry0) = (ceilDiv(tx0, scaleX), ceilDiv(ty0, scaleY))
                    let (rx1, ry1) = (ceilDiv(tx1, scaleX), ceilDiv(ty1, scaleY))
                    let (px, py) = (res.precinctWidth + level, res.precinctHeight + level)
                    if px > 40 || py > 40 { return nil }
                    if !(y % (part.dy << py) == 0 || (y == ty0 && ((ry0 << level) % (1 << py)) != 0)) { return nil }
                    if !(x % (part.dx << px) == 0 || (x == tx0 && ((rx0 << level) % (1 << px)) != 0)) { return nil }
                    if res.wide == 0 || res.high == 0 || rx0 == rx1 || ry0 == ry1 { return nil }
                    let i = (ceilDiv(x, scaleX) >> res.precinctWidth) - (rx0 >> res.precinctWidth)
                    let j = (ceilDiv(y, scaleY) >> res.precinctHeight) - (ry0 >> res.precinctHeight)
                    if i < 0 || j < 0 || i >= res.wide || j >= res.high { return nil }
                    return i + j * res.wide
                }

                func positions(_ body: (Int, Int) throws -> Void) throws {
                    var y = ty0
                    while y < ty1 {
                        var x = tx0
                        while x < tx1 {
                            try spend(1)
                            try body(x, y)
                            x += stepX - x % stepX
                        }
                        y += stepY - y % stepY
                    }
                }

                switch progression.order {
                case 0:
                    for l in 0..<Swift.max(layers, 0) {
                        for r in stride(from: progression.resolutionStart, to: resolutionEnd, by: 1) {
                            for c in stride(from: progression.componentStart, to: componentEnd, by: 1) {
                                try spend(1)
                                if r >= parts[c].resolutions.count { continue }
                                let res = parts[c].resolutions[r]
                                for p in 0..<(res.wide * res.high) { try packet(l, r, c, p) }
                            }
                        }
                    }
                case 1:
                    for r in stride(from: progression.resolutionStart, to: resolutionEnd, by: 1) {
                        for l in 0..<Swift.max(layers, 0) {
                            for c in stride(from: progression.componentStart, to: componentEnd, by: 1) {
                                try spend(1)
                                if r >= parts[c].resolutions.count { continue }
                                let res = parts[c].resolutions[r]
                                for p in 0..<(res.wide * res.high) { try packet(l, r, c, p) }
                            }
                        }
                    }
                case 2:
                    for r in stride(from: progression.resolutionStart, to: resolutionEnd, by: 1) {
                        try positions { x, y in
                            for c in stride(from: progression.componentStart, to: componentEnd, by: 1) {
                                try spend(1)
                                if let p = at(c, r, x, y) {
                                    for l in 0..<Swift.max(layers, 0) { try packet(l, r, c, p) }
                                }
                            }
                        }
                    }
                case 3:
                    try positions { x, y in
                        for c in stride(from: progression.componentStart, to: componentEnd, by: 1) {
                            for r in stride(from: progression.resolutionStart, to: resolutionEnd, by: 1) {
                                try spend(1)
                                if let p = at(c, r, x, y) {
                                    for l in 0..<Swift.max(layers, 0) { try packet(l, r, c, p) }
                                }
                            }
                        }
                    }
                case 4:
                    for c in stride(from: progression.componentStart, to: componentEnd, by: 1) {
                        try positions { x, y in
                            for r in stride(from: progression.resolutionStart, to: resolutionEnd, by: 1) {
                                try spend(1)
                                if let p = at(c, r, x, y) {
                                    for l in 0..<Swift.max(layers, 0) { try packet(l, r, c, p) }
                                }
                            }
                        }
                    }
                default:
                    break
                }
            }
        }
    }

    /// Packet headers and bodies (B.9, B.10): inclusion, zero bit-planes, passes and lengths, then the data.
    fileprivate final class PacketReader {
        private let decoding: Decoding
        private let body: [UInt8]
        private let headers: [UInt8]?
        private let sop: Bool
        private let eph: Bool
        private var bodyPosition = 0
        private var headerPosition = 0
        private let bits: HeaderBits
        private var fresh: [(block: CodeBlock, segment: Segment)] = []
        private var path = [Int](repeating: 0, count: 64)

        init(_ decoding: Decoding, _ body: [UInt8], _ headers: [UInt8]?, _ sop: Bool, _ eph: Bool) {
            (self.decoding, self.body, self.headers, self.sop, self.eph) = (decoding, body, headers, sop, eph)
            bits = HeaderBits(headers ?? body)
        }

        func read(_ resolution: Resolution, _ layer: Int, _ precinctIndex: Int) throws {
            if sop && bodyPosition + 6 <= body.count && body[bodyPosition] == 0xFF && body[bodyPosition + 1] == 0x91 {
                bodyPosition += 6
            }
            let source = headers ?? body
            bits.start(headers == nil ? bodyPosition : headerPosition, source.count)
            fresh.removeAll(keepingCapacity: true)
            if bits.bit() != 0 {
                for band in resolution.bands where !band.empty {
                    // The tag trees, made when the precinct's first packet comes.
                    let precinct = band.precincts[precinctIndex]
                    if !precinct.blocks.isEmpty && precinct.inclusion == nil {
                        precinct.inclusion = TagTree(precinct.wide, precinct.high)
                        precinct.zeroPlanes = TagTree(precinct.wide, precinct.high)
                    }
                    for index in 0..<precinct.blocks.count {
                        let block = precinct.blocks[index]
                        try decoding.spend(1)
                        let first = block.segments.isEmpty
                        let included = first ? precinct.inclusion!.decode(bits, index, layer + 1, &path) : bits.bit() != 0
                        if !included { continue }
                        if first {
                            var zero = 0
                            while !precinct.zeroPlanes!.decode(bits, index, zero, &path) {
                                zero += 1
                                if zero > 74 { throw damaged("a code-block has too many zero bit-planes.") }
                            }
                            block.bitplanes = band.bitplanes + 1 - zero
                            block.lengthBits = 3
                        }
                        var passes = self.passes()
                        while bits.bit() != 0 { block.lengthBits += 1 }
                        var segment: Segment
                        if first {
                            segment = try newSegment(block)
                        } else {
                            segment = block.segments[block.segments.count - 1]
                            if segment.passes + segment.newPasses == segment.maxPasses { segment = try newSegment(block) }
                        }
                        while true {
                            let take = Swift.min(segment.maxPasses - segment.passes, passes)
                            let count = block.lengthBits + Self.log2(take)
                            if count > 32 { throw damaged("a code-block length takes more than 32 bits.") }
                            segment.newPasses = take
                            segment.newLength = bits.bits(count)
                            if segment.newLength < 0 || segment.newLength > Int(Int32.max) { throw damaged("a code-block length is out of range.") }
                            fresh.append((block, segment))
                            passes -= take
                            if passes <= 0 { break }
                            segment = try newSegment(block)
                        }
                    }
                }
            }
            bits.align()
            var position = bits.position
            if eph && position + 2 <= source.count && source[position] == 0xFF && source[position + 1] == 0x92 { position += 2 }
            if headers == nil { bodyPosition = position } else { headerPosition = position }

            // The bodies: data cut short is taken as far as it goes.
            for (block, segment) in fresh {
                let length = Swift.min(segment.newLength, body.count - bodyPosition)
                if length > 0 { block.data.append(contentsOf: body[bodyPosition..<(bodyPosition + length)]) }
                try decoding.spend(Swift.max(length, 0))
                bodyPosition += Swift.max(length, 0)
                segment.length += Swift.max(length, 0)
                segment.passes += segment.newPasses
                segment.newPasses = 0
            }
        }

        private static func log2(_ value: Int) -> Int { value <= 1 ? 0 : Int.bitWidth - 1 - value.leadingZeroBitCount }

        /// The number of new passes (Table B.4).
        private func passes() -> Int {
            if bits.bit() == 0 { return 1 }
            if bits.bit() == 0 { return 2 }
            let two = bits.bits(2)
            if two != 3 { return 3 + two }
            let five = bits.bits(5)
            return five != 31 ? 6 + five : 37 + bits.bits(7)
        }

        /// A code-block's next codeword segment, as long as its style allows (as OpenJPEG's opj_t2_init_seg).
        private func newSegment(_ block: CodeBlock) throws -> Segment {
            if block.segments.count > 255 { throw damaged("a code-block has too many segments.") }
            try decoding.spend(1)
            let style = block.style
            let segment = Segment()
            if style & termAll != 0 {
                segment.maxPasses = 1
            } else if style & lazy != 0 {
                segment.maxPasses = block.segments.isEmpty ? 10 : block.segments[block.segments.count - 1].maxPasses == 1 || block.segments[block.segments.count - 1].maxPasses == 10 ? 2 : 1
            } else {
                segment.maxPasses = 109
            }
            block.segments.append(segment)
            return segment
        }
    }

    /// Tier-1 decoding of a code-block (annex D) as OpenJPEG's opj_t1_decode_cblk: values twice as large as the
    /// coefficients, a coded bit-plane reconstructed at half its next step; then the region of interest shifted down and
    /// the values dequantized into the tile-component.
    fileprivate final class Tier1 {
        private static let significant: UInt8 = 1
        private static let negative: UInt8 = 2
        private static let visited: UInt8 = 4
        private static let refined: UInt8 = 8
        private static let aggregation = 17
        private static let uniform = 18

        private let decoding: Decoding
        private var values = [Int](repeating: 0, count: 4096)
        private var flags = [UInt8](repeating: 0, count: 66 * 66)
        private var contexts = [UInt8](repeating: 0, count: 19)
        private var width = 0
        private var height = 0
        private var stride = 0

        init(_ decoding: Decoding) { self.decoding = decoding }

        func decode(_ block: CodeBlock, _ band: Band, _ part: TileComponent, _ x: Int, _ y: Int) throws {
            let width = block.x1 - block.x0
            let height = block.y1 - block.y0
            if width <= 0 || height <= 0 || block.segments.isEmpty { return }
            (self.width, self.height, stride) = (width, height, width + 2)
            if values.count < width * height { values = [Int](repeating: 0, count: width * height) }
            if flags.count < stride * (height + 2) { flags = [UInt8](repeating: 0, count: stride * (height + 2)) }
            for index in 0..<(width * height) { values[index] = 0 }
            for index in 0..<(stride * (height + 2)) { flags[index] = 0 }
            resetContexts()
            let style = block.style
            var plane = part.roiShift + block.bitplanes
            if plane >= 31 { throw damaged("a code-block has more than 30 bit-planes.") }
            let data = block.data
            var passType = 2
            var offset = 0
            for segment in block.segments {
                let raw = plane <= block.bitplanes - 4 && passType < 2 && style & lazy != 0
                let arithmetic = Jbig2Decoder.Arithmetic(data, offset, offset + segment.length)
                let bits = RawBits(data, offset, offset + segment.length)
                offset += segment.length
                var pass = 0
                while pass < segment.passes && plane >= 1 {
                    try decoding.spend(width * height)
                    switch passType {
                    case 0: significance(arithmetic, raw ? bits : nil, plane, band.orientation, style)
                    case 1: refinement(arithmetic, raw ? bits : nil, plane, style)
                    default: cleanup(arithmetic, plane, band.orientation, style)
                    }
                    if style & reset != 0 && !raw { resetContexts() }
                    passType += 1
                    if passType == 3 {
                        passType = 0
                        plane -= 1
                    }
                    pass += 1
                }
            }

            let roi = part.roiShift
            let half = 0.5 * band.stepSize
            for row in 0..<height {
                for column in 0..<width {
                    var value = values[row * width + column]
                    if roi > 0 {
                        var magnitude = abs(value)
                        if roi >= 31 {
                            value = 0
                        } else if magnitude >= 1 << roi {
                            magnitude >>= roi
                            value = value < 0 ? -magnitude : magnitude
                        }
                    }
                    let target = (y + row) * part.width + x + column
                    if part.coding.reversible {
                        part.integers[target] = Int32(truncatingIfNeeded: value / 2)
                    } else {
                        part.floats[target] = Float(value) * half
                    }
                }
            }
        }

        private func resetContexts() {
            for index in 0..<19 { contexts[index] = 0 }
            contexts[Self.uniform] = 46 << 1
            contexts[Self.aggregation] = 3 << 1
            contexts[0] = 4 << 1
        }

        @inline(__always) private func flag(_ at: Int) -> Int { Int(flags[at] & Self.significant) }

        /// The zero coding context (Table D.1); vertically causal coding ignores the stripe below.
        private func zeroContext(_ at: Int, _ orientation: Int, _ causal: Bool) -> Int {
            var h = flag(at - 1) + flag(at + 1)
            var v = flag(at - stride) + (causal ? 0 : flag(at + stride))
            let d = flag(at - stride - 1) + flag(at - stride + 1) + (causal ? 0 : flag(at + stride - 1) + flag(at + stride + 1))
            if orientation == 3 {
                let hv = h + v
                return d >= 3 ? 8 : d == 2 ? (hv >= 1 ? 7 : 6) : d == 1 ? (hv >= 2 ? 5 : hv == 1 ? 4 : 3) : (hv >= 2 ? 2 : hv)
            }
            if orientation == 1 { (h, v) = (v, h) }
            return h == 2 ? 8 : h == 1 ? (v >= 1 ? 7 : d >= 1 ? 6 : 5) : v == 2 ? 4 : v == 1 ? 3 : d >= 2 ? 2 : d
        }

        private func contribution(_ at: Int) -> Int {
            flags[at] & Self.significant == 0 ? 0 : flags[at] & Self.negative != 0 ? -1 : 1
        }

        /// A sign (Table D.3): 1 for negative.
        private func sign(_ arithmetic: Jbig2Decoder.Arithmetic, _ at: Int, _ causal: Bool) -> Int {
            let h = Swift.min(Swift.max(contribution(at - 1) + contribution(at + 1), -1), 1)
            let v = Swift.min(Swift.max(contribution(at - stride) + (causal ? 0 : contribution(at + stride)), -1), 1)
            let (context, flip): (Int, Int)
            switch (h, v) {
            case (1, 1): (context, flip) = (13, 0)
            case (1, 0): (context, flip) = (12, 0)
            case (1, -1): (context, flip) = (11, 0)
            case (0, 1): (context, flip) = (10, 0)
            case (0, 0): (context, flip) = (9, 0)
            case (0, -1): (context, flip) = (10, 1)
            case (-1, 1): (context, flip) = (11, 1)
            case (-1, 0): (context, flip) = (12, 1)
            default: (context, flip) = (13, 1)
            }
            return arithmetic.decode(&contexts, context) ^ flip
        }

        private func set(_ at: Int, _ index: Int, _ negative: Int, _ value: Int) {
            flags[at] |= Self.significant | (negative != 0 ? Self.negative : 0)
            values[index] = negative != 0 ? -value : value
        }

        private func significance(_ arithmetic: Jbig2Decoder.Arithmetic, _ raw: RawBits?, _ plane: Int, _ orientation: Int, _ style: Int) {
            let one = 1 << plane
            let value = one | one >> 1
            let causalStyle = style & verticallyCausal != 0
            for top in Swift.stride(from: 0, to: height, by: 4) {
                for x in 0..<width {
                    for y in top..<Swift.min(top + 4, height) {
                        let at = (y + 1) * stride + x + 1
                        if flags[at] & Self.significant != 0 { continue }
                        let causal = causalStyle && y & 3 == 3
                        let context = zeroContext(at, orientation, causal)
                        if context == 0 { continue }
                        flags[at] |= Self.visited
                        let bit = raw == nil ? arithmetic.decode(&contexts, context) : raw!.bit()
                        if bit != 0 { set(at, y * width + x, raw == nil ? sign(arithmetic, at, causal) : raw!.bit(), value) }
                    }
                }
            }
        }

        private func refinement(_ arithmetic: Jbig2Decoder.Arithmetic, _ raw: RawBits?, _ plane: Int, _ style: Int) {
            let half = (1 << plane) >> 1
            let causalStyle = style & verticallyCausal != 0
            for top in Swift.stride(from: 0, to: height, by: 4) {
                for x in 0..<width {
                    for y in top..<Swift.min(top + 4, height) {
                        let at = (y + 1) * stride + x + 1
                        if flags[at] & (Self.significant | Self.visited) != Self.significant { continue }
                        let bit: Int
                        if let raw {
                            bit = raw.bit()
                        } else {
                            let causal = causalStyle && y & 3 == 3
                            let neighbours = flag(at - 1) | flag(at + 1) | flag(at - stride - 1) | flag(at - stride) | flag(at - stride + 1)
                                | (causal ? 0 : flag(at + stride - 1) | flag(at + stride) | flag(at + stride + 1))
                            let context = flags[at] & Self.refined != 0 ? 16 : neighbours != 0 ? 15 : 14
                            bit = arithmetic.decode(&contexts, context)
                        }
                        let index = y * width + x
                        values[index] += (bit ^ (values[index] < 0 ? 1 : 0)) != 0 ? half : -half
                        flags[at] |= Self.refined
                    }
                }
            }
        }

        private func cleanup(_ arithmetic: Jbig2Decoder.Arithmetic, _ plane: Int, _ orientation: Int, _ style: Int) {
            let one = 1 << plane
            let value = one | one >> 1
            let causalStyle = style & verticallyCausal != 0
            for top in Swift.stride(from: 0, to: height, by: 4) {
                for x in 0..<width {
                    var y = top
                    if top + 4 <= height {
                        // Run mode: four samples not yet coded, insignificant, with insignificant neighbours.
                        var run = true
                        var k = 0
                        while k < 4 && run {
                            let at = (top + k + 1) * stride + x + 1
                            run = flags[at] & (Self.significant | Self.visited) == 0 && zeroContext(at, orientation, causalStyle && k == 3) == 0
                            k += 1
                        }
                        if run {
                            if arithmetic.decode(&contexts, Self.aggregation) == 0 { continue }
                            var first = arithmetic.decode(&contexts, Self.uniform) << 1
                            first |= arithmetic.decode(&contexts, Self.uniform)
                            y = top + first
                            let at = (y + 1) * stride + x + 1
                            set(at, y * width + x, sign(arithmetic, at, causalStyle && y & 3 == 3), value)
                            y += 1
                        }
                    }
                    while y < Swift.min(top + 4, height) {
                        let at = (y + 1) * stride + x + 1
                        if flags[at] & (Self.significant | Self.visited) == 0 {
                            let causal = causalStyle && y & 3 == 3
                            if arithmetic.decode(&contexts, zeroContext(at, orientation, causal)) != 0 {
                                set(at, y * width + x, sign(arithmetic, at, causal), value)
                            }
                        }
                        y += 1
                    }
                }
            }
            for index in 0..<(stride * (height + 2)) { flags[index] &= ~Self.visited }
            if style & segmentationSymbols != 0 {
                for _ in 0..<4 { _ = arithmetic.decode(&contexts, Self.uniform) }
            }
        }
    }

    /// The inverse wavelets (annex F), each resolution's rows then its columns: the 5/3 in 32-bit integers (wrapping, as
    /// .NET's `int`), the 9/7 in single precision with OpenJPEG's steps (its scaling by K and 2/K, and fused multiply-adds as
    /// clang contracts them).
    fileprivate enum Wavelet {
        private static let alpha: Float = -1.586134342
        private static let beta: Float = -0.052980118
        private static let gamma: Float = 0.882911075
        private static let delta: Float = 0.443506852
        private static let k: Float = 1.230174105
        private static let twoInvK: Float = 1.625732422

        static func inverse53(_ part: TileComponent) {
            var buffer = [Int32](repeating: 0, count: 2 * Swift.max(part.width, part.height) + 2)
            inverse(part) { start, step, n, low, parity in lift53(&part.integers, start, step, n, low, parity, &buffer) }
        }

        static func inverse97(_ part: TileComponent) {
            var buffer = [Float](repeating: 0, count: 2 * Swift.max(part.width, part.height) + 2)
            inverse(part) { start, step, n, low, parity in lift97(&part.floats, start, step, n, low, parity, &buffer) }
        }

        private static func inverse(_ part: TileComponent, _ line: (Int, Int, Int, Int, Int) -> Void) {
            let resolutions = part.resolutions
            var width = resolutions[0].x1 - resolutions[0].x0
            var height = resolutions[0].y1 - resolutions[0].y0
            for r in Swift.stride(from: 1, to: resolutions.count, by: 1) {
                let (lowWidth, lowHeight) = (width, height)
                width = resolutions[r].x1 - resolutions[r].x0
                height = resolutions[r].y1 - resolutions[r].y0
                let parityX = resolutions[r].x0 & 1
                let parityY = resolutions[r].y0 & 1
                for row in 0..<height { line(row * part.width, 1, width, lowWidth, parityX) }
                for column in 0..<width { line(column, part.width, height, lowHeight, parityY) }
            }
        }

        private static func lift53(_ data: inout [Int32], _ start: Int, _ step: Int, _ n: Int, _ low: Int, _ parity: Int, _ x: inout [Int32]) {
            if n <= 1 {
                // A lone sample on an odd coordinate is halved (as OpenJPEG does it, towards 0).
                if n == 1 && parity == 1 { data[start] /= 2 }
                return
            }
            let high = n - low
            for i in 0..<Swift.max(low, 0) { x[parity + 2 * i] = data[start + i * step] }
            for i in 0..<Swift.max(high, 0) { x[1 - parity + 2 * i] = data[start + (low + i) * step] }
            for k in Swift.stride(from: parity, to: n, by: 2) {
                let left = k == 0 ? 1 : k - 1
                let right = k + 1 >= n ? k - 1 : k + 1
                x[k] = x[k] &- ((x[left] &+ x[right] &+ 2) >> 2)
            }
            for k in Swift.stride(from: 1 - parity, to: n, by: 2) {
                let left = k == 0 ? 1 : k - 1
                let right = k + 1 >= n ? k - 1 : k + 1
                x[k] = x[k] &+ ((x[left] &+ x[right]) >> 1)
            }
            for k in 0..<n { data[start + k * step] = x[k] }
        }

        private static func lift97(_ data: inout [Float], _ start: Int, _ step: Int, _ n: Int, _ low: Int, _ parity: Int, _ x: inout [Float]) {
            if n <= 1 { return }
            let high = n - low
            let (a, b) = (parity, 1 - parity)
            for i in 0..<Swift.max(low, 0) { x[a + 2 * i] = data[start + i * step] * k }
            for i in 0..<Swift.max(high, 0) { x[b + 2 * i] = data[start + (low + i) * step] * twoInvK }
            lift(&x, a, b, low, Swift.min(low, high - a), -delta)
            lift(&x, b, a, high, Swift.min(high, low - b), -gamma)
            lift(&x, a, b, low, Swift.min(low, high - a), -beta)
            lift(&x, b, a, high, Swift.min(high, low - b), -alpha)
            for k in 0..<n { data[start + k * step] = x[k] }
        }

        /// A lifting step on the samples of one parity from their neighbours (OpenJPEG's opj_v8dwt_decode_step2).
        private static func lift(_ x: inout [Float], _ target: Int, _ other: Int, _ count: Int, _ paired: Int, _ c: Float) {
            let end = Swift.min(count, paired)
            if end > 0 {
                for i in 0..<end {
                    let at = target + 2 * i
                    x[at] = x[at].addingProduct(x[i == 0 ? other : at - 1] + x[at + 1], c)
                }
            }
            if paired < count {
                let at = target + 2 * paired
                x[at] = x[at].addingProduct(x[at - 1], c + c)
            }
        }
    }
}
