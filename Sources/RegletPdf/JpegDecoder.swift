import Foundation
import RegletCore

/// A decoded JPEG: 8-bit samples, interleaved, in its own colour model (grey, RGB, or CMYK as stored).
package struct JpegImage {
    package let width: Int
    package let height: Int
    package let components: Int
    package let samples: [UInt8]
}

/// A JPEG decoder for PDF images (DCTDecode, ADR-0053 phase 7c), port of the .NET `JpegDecoder`: baseline and
/// progressive Huffman-coded JPEG with 8-bit samples, any sampling factors, restart intervals, the Adobe and JFIF colour
/// conventions. It decodes as libjpeg-turbo does by default (the integer inverse DCT, triangle upsampling of 2:1
/// components, the integer YCbCr conversion). Every read past the data throws where .NET's index check would, and the
/// inverse DCT wraps in 32 bits as C# does, so that damaged files give the same pixels in both ports.
package enum JpegDecoder {
    private static let zigZag: [Int] = [
        0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21,
        28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61,
        54, 47, 55, 62, 63,
    ]

    fileprivate final class Component {
        var id = 0
        var h = 1
        var v = 1
        var quantTable = 0
        var blocksPerLine = 0
        var blocksPerColumn = 0
        var coefficients: [Int16] = []
        var dcTable = 0
        var acTable = 0
        var predictor: Int32 = 0
    }

    fileprivate final class Huffman {
        // Codes of up to eight bits are found in one step: the value and length by the next eight bits.
        var fastLength = [UInt8](repeating: 0, count: 256)
        var fastValue = [UInt8](repeating: 0, count: 256)
        var maxCode = [Int](repeating: 0, count: 18)
        var offset = [Int](repeating: 0, count: 17)
        var values: [UInt8] = []
    }

    /// - Parameters:
    ///   - colorTransform: the PDF's `/ColorTransform` (0 or 1), or nil to follow the file's markers.
    ///   - maxSamples: the most samples (pixels times components) the image may have.
    ///   - maxPixels: the most pixels it may have.
    /// - Throws: `RegletError.image` when the JPEG cannot be decoded.
    package static func decode(_ data: [UInt8], colorTransform: Int?, maxSamples: Int64, maxPixels: Int64 = .max) throws -> JpegImage {
        try Reader(data, maxSamples, maxPixels).read(colorTransform)
    }

    private static func damaged() -> RegletError { .image("JPEG: the image is damaged.") }

    fileprivate final class Reader {
        private let data: [UInt8]
        private let maxSamples: Int64
        private let maxPixels: Int64

        /// The blocks all scans may decode: a progressive JPEG has about ten scans; thousands are an attack.
        private var blockBudget: Int64 = 0
        private var quant: [[Int32]?] = [nil, nil, nil, nil]
        private var dc: [Huffman?] = [nil, nil, nil, nil]
        private var ac: [Huffman?] = [nil, nil, nil, nil]
        private var components: [Component] = []
        private var width = 0
        private var height = 0
        private var maxH = 1
        private var maxV = 1
        private var mcusPerLine = 0
        private var mcusPerColumn = 0
        private var progressive = false
        private var jfif = false
        private var adobe = -1
        private var restartInterval = 0
        private var at = 2

        // The entropy-coded data.
        private var bits: UInt32 = 0
        private var bitCount = 0
        private var hitMarker = false
        private var eobRun = 0

        init(_ data: [UInt8], _ maxSamples: Int64, _ maxPixels: Int64) {
            self.data = data
            self.maxSamples = maxSamples
            self.maxPixels = maxPixels
        }

        /// A byte of the file; past its end the image is damaged (as .NET's index check reports it).
        private func byte(_ index: Int) throws -> Int {
            guard index >= 0 && index < data.count else { throw damaged() }
            return Int(data[index])
        }

        private func u16(_ index: Int) throws -> Int { try byte(index) << 8 | byte(index + 1) }

        func read(_ colorTransform: Int?) throws -> JpegImage {
            guard data.count >= 4, data[0] == 0xFF, data[1] == 0xD8 else {
                throw RegletError.image("JPEG: the data does not start with a JPEG marker.")
            }

            var frame = false
            while true {
                let marker = nextMarker()
                if marker < 0 || marker == 0xD9 { break }
                if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) { continue }

                // A marker in the last bytes, its length cut off: what came before is all there is.
                let length = try at + 2 <= data.count ? u16(at) : 0
                let start = at + 2
                let end = at + length
                if length < 2 || end > data.count {
                    // A segment past the end: what came before is all there is.
                    break
                }

                switch marker {
                case 0xE0:
                    jfif = jfif || (length >= 7 && Array(data[start..<start + 5]) == Array("JFIF\0".utf8))
                case 0xEE where length >= 14 && Array(data[start..<start + 5]) == Array("Adobe".utf8):
                    adobe = Int(data[start + 11])
                case 0xDB:
                    try readQuantTables(start, end)
                case 0xC4:
                    try readHuffmanTables(start, end)
                case 0xDD:
                    restartInterval = try u16(start)
                case 0xC0, 0xC1, 0xC2:
                    if frame { throw RegletError.image("JPEG: the image has more than one frame.") }
                    try readFrame(start, progressive: marker == 0xC2)
                    frame = true
                case 0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF:
                    throw RegletError.image("JPEG: lossless, hierarchical and arithmetic-coded JPEG are not decoded.")
                case 0xDA:
                    if !frame { throw RegletError.image("JPEG: a scan comes before the frame.") }
                    at = end
                    try readScan(start)
                    continue
                default:
                    break
                }

                at = end
            }

            if !frame { throw RegletError.image("JPEG: the image has no frame.") }
            return try output(colorTransform)
        }

        /// The next marker from `at` on (fill bytes skipped), or -1 at the end.
        private func nextMarker() -> Int {
            while at + 1 < data.count {
                if data[at] == 0xFF && data[at + 1] != 0x00 && data[at + 1] != 0xFF {
                    let marker = Int(data[at + 1])
                    at += 2
                    return marker
                }
                at += 1
            }
            return -1
        }

        private func readQuantTables(_ start: Int, _ end: Int) throws {
            var position = start
            while position < end {
                let precision = try byte(position) >> 4
                let id = try byte(position) & 3
                position += 1
                var table = [Int32](repeating: 0, count: 64)
                for k in 0..<64 {
                    table[zigZag[k]] = Int32(try precision == 0 ? byte(position + k) : u16(position + 2 * k))
                }
                position += precision == 0 ? 64 : 128
                quant[id] = table
            }
        }

        private func readHuffmanTables(_ start: Int, _ end: Int) throws {
            var position = start
            while position + 17 <= end {
                let kind = try byte(position) >> 4
                let id = try byte(position) & 3
                var counts = [Int](repeating: 0, count: 17)
                var total = 0
                for length in 1...16 {
                    counts[length] = try byte(position + length)
                    total += counts[length]
                }

                position += 17
                guard total <= 256, position + total <= end else { throw RegletError.image("JPEG: a Huffman table is damaged.") }
                let table = Huffman()
                table.values = Array(data[position..<position + total])
                position += total

                // Canonical codes: each length's codes follow the last of the shorter ones.
                var code = 0
                var index = 0
                for length in 1...16 {
                    table.offset[length] = index - code
                    for _ in 0..<counts[length] {
                        if length <= 8 {
                            let shift = 8 - length
                            for fill in 0..<(1 << shift) {
                                let slot = (code << shift) | fill
                                // An overfull table: .NET's index check reports it.
                                guard slot < 256 else { throw damaged() }
                                table.fastLength[slot] = UInt8(length)
                                table.fastValue[slot] = table.values[index]
                            }
                        }
                        code += 1
                        index += 1
                    }
                    table.maxCode[length] = counts[length] > 0 ? code - 1 : -1
                    code <<= 1
                }

                table.maxCode[17] = Int.max
                if kind == 0 { dc[id] = table } else { ac[id] = table }
            }
        }

        private func readFrame(_ start: Int, progressive: Bool) throws {
            guard try byte(start) == 8 else { throw RegletError.image("JPEG: only 8-bit JPEG is decoded.") }
            self.progressive = progressive
            height = try u16(start + 1)
            width = try u16(start + 3)
            let count = try byte(start + 5)
            if width == 0 || height == 0 || count == 0 || count == 2 || count > 4 {
                throw RegletError.image("JPEG: the frame's size or component count is not supported.")
            }

            if Int64(width) * Int64(height) * Int64(count) > maxSamples || Int64(width) * Int64(height) > maxPixels {
                throw RegletError.image("JPEG: the image has more pixels than the limit allows.")
            }

            components = []
            for index in 0..<count {
                let spec = start + 6 + index * 3
                let component = Component()
                component.id = try byte(spec)
                component.h = try byte(spec + 1) >> 4
                component.v = try byte(spec + 1) & 15
                component.quantTable = try byte(spec + 2) & 3
                guard (1...4).contains(component.h), (1...4).contains(component.v) else {
                    throw RegletError.image("JPEG: a sampling factor is out of range.")
                }
                components.append(component)
            }

            maxH = components.map(\.h).max() ?? 1
            maxV = components.map(\.v).max() ?? 1
            mcusPerLine = (width + 8 * maxH - 1) / (8 * maxH)
            mcusPerColumn = (height + 8 * maxV - 1) / (8 * maxV)
            for component in components {
                component.blocksPerLine = mcusPerLine * component.h
                component.blocksPerColumn = mcusPerColumn * component.v
                component.coefficients = [Int16](repeating: 0, count: component.blocksPerLine * component.blocksPerColumn * 64)
                blockBudget += 16 * Int64(component.blocksPerLine * component.blocksPerColumn)
            }

            blockBudget += 1_000_000
        }

        private func ceilDiv(_ value: Int, _ factor: Int, _ maximum: Int) -> Int {
            Int((Double(value * factor) / Double(maximum)).rounded(.up))
        }

        private func readScan(_ start: Int) throws {
            let count = try byte(start)
            guard count >= 1, count <= 4, count <= components.count else {
                throw RegletError.image("JPEG: a scan has no components or more than the frame.")
            }

            var scan: [Component] = []
            for index in 0..<count {
                let id = try byte(start + 1 + index * 2)
                let tables = try byte(start + 2 + index * 2)
                guard let component = components.first(where: { $0.id == id }) else {
                    throw RegletError.image("JPEG: a scan names a component the frame does not have.")
                }
                component.dcTable = tables >> 4 & 3
                component.acTable = tables & 3
                scan.append(component)
            }

            let parameters = start + 1 + count * 2
            var spectralStart = try byte(parameters)
            var spectralEnd = min(try byte(parameters + 1), 63)
            var high = try byte(parameters + 2) >> 4
            var low = try byte(parameters + 2) & 15
            if !progressive { (spectralStart, spectralEnd, high, low) = (0, 63, 0, 0) }

            for component in scan { component.predictor = 0 }
            bits = 0
            bitCount = 0
            hitMarker = false
            eobRun = 0

            // One component alone is coded block by block over its own extent; several are interleaved in MCUs.
            let units: Int
            let unitsPerLine: Int
            if count == 1 {
                let component = scan[0]
                unitsPerLine = Int((Double(ceilDiv(width, component.h, maxH)) / 8).rounded(.up))
                units = unitsPerLine * Int((Double(ceilDiv(height, component.v, maxV)) / 8).rounded(.up))
            } else {
                unitsPerLine = mcusPerLine
                units = mcusPerLine * mcusPerColumn
            }

            blockBudget -= Int64(units) * Int64(scan.reduce(0) { $0 + (count == 1 ? 1 : $1.h * $1.v) })
            if blockBudget < 0 { throw RegletError.image("JPEG: the scans take more work than the limit allows.") }

            for unit in 0..<units {
                if restartInterval > 0 && unit > 0 && unit % restartInterval == 0 { restart(scan) }

                if count == 1 {
                    try decodeBlock(scan[0], unit / unitsPerLine, unit % unitsPerLine, spectralStart, spectralEnd, high, low)
                    continue
                }

                let row = unit / unitsPerLine
                let column = unit % unitsPerLine
                for component in scan {
                    for v in 0..<component.v {
                        for h in 0..<component.h {
                            try decodeBlock(component, row * component.v + v, column * component.h + h, spectralStart, spectralEnd, high, low)
                        }
                    }
                }
            }

            // The scan ends at the next marker.
            while at + 1 < data.count && !(data[at] == 0xFF && data[at + 1] != 0x00 && data[at + 1] != 0xFF && !(0xD0...0xD7).contains(data[at + 1])) {
                at += 1
            }
        }

        /// At a restart marker the bits, predictions and end-of-band runs start over.
        private func restart(_ scan: [Component]) {
            bits = 0
            bitCount = 0
            eobRun = 0
            for component in scan { component.predictor = 0 }

            // Find the RSTn marker; data cut short or damaged goes on without it, as libjpeg resynchronizes.
            hitMarker = false
            while at + 1 < data.count {
                if data[at] == 0xFF && (0xD0...0xD7).contains(data[at + 1]) {
                    at += 2
                    return
                }
                if data[at] == 0xFF && data[at + 1] != 0x00 && data[at + 1] != 0xFF {
                    hitMarker = true
                    return
                }
                at += 1
            }
        }

        private func decodeBlock(_ component: Component, _ blockRow: Int, _ blockColumn: Int, _ start: Int, _ end: Int, _ high: Int, _ low: Int) throws {
            guard blockRow < component.blocksPerColumn, blockColumn < component.blocksPerLine else { return }
            let offset = (blockRow * component.blocksPerLine + blockColumn) * 64
            if !progressive {
                try decodeBaseline(component, offset)
            } else if start == 0 {
                // A DC scan (progressive DC scans have no AC part).
                if high == 0 {
                    let size = try dcSize(component)
                    component.predictor = component.predictor &+ (size == 0 ? 0 : Int32(truncatingIfNeeded: extend(receive(size), size)))
                    component.coefficients[offset] = Int16(truncatingIfNeeded: component.predictor << Int32(low))
                } else if bit() == 1 {
                    component.coefficients[offset] |= Int16(truncatingIfNeeded: 1 << low)
                }
            } else if high == 0 {
                try decodeAcFirst(component, offset, start, end, low)
            } else {
                try decodeAcRefine(component, offset, start, end, low)
            }
        }

        /// A DC difference's size; beyond 16 bits it is damage and read as no difference.
        private func dcSize(_ component: Component) throws -> Int {
            let size = try decode(dc[component.dcTable])
            return size <= 16 ? size : 0
        }

        private func decodeBaseline(_ component: Component, _ offset: Int) throws {
            let size = try dcSize(component)
            component.predictor = component.predictor &+ (size == 0 ? 0 : Int32(truncatingIfNeeded: extend(receive(size), size)))
            component.coefficients[offset] = Int16(truncatingIfNeeded: component.predictor)
            let table = ac[component.acTable]
            var k = 1
            while k < 64 {
                let symbol = try decode(table)
                let run = symbol >> 4
                let size = symbol & 15
                if size == 0 {
                    if run < 15 { break }
                    k += 16
                    continue
                }

                k += run
                if k > 63 { break }
                component.coefficients[offset + zigZag[k]] = Int16(truncatingIfNeeded: extend(receive(size), size))
                k += 1
            }
        }

        private func decodeAcFirst(_ component: Component, _ offset: Int, _ start: Int, _ end: Int, _ low: Int) throws {
            if eobRun > 0 {
                eobRun -= 1
                return
            }

            let table = ac[component.acTable]
            var k = start
            while k <= end {
                let symbol = try decode(table)
                let run = symbol >> 4
                let size = symbol & 15
                if size == 0 {
                    if run < 15 {
                        eobRun = (1 << run) - 1
                        if run > 0 { eobRun += receive(run) }
                        break
                    }
                    k += 16
                    continue
                }

                k += run
                if k > 63 { break }
                component.coefficients[offset + zigZag[k]] = Int16(truncatingIfNeeded: extend(receive(size), size) * (1 << low))
                k += 1
            }
        }

        /// A refinement scan of AC coefficients (ISO 10918-1, G.1.2.3), as libjpeg's decode_mcu_AC_refine.
        private func decodeAcRefine(_ component: Component, _ offset: Int, _ start: Int, _ end: Int, _ low: Int) throws {
            let plus = 1 << low
            let minus = -1 << low
            var k = start
            if eobRun == 0 {
                let table = ac[component.acTable]
                while k <= end {
                    let symbol = try decode(table)
                    var run = symbol >> 4
                    var value = symbol & 15
                    if value != 0 {
                        value = bit() == 1 ? plus : minus
                    } else if run != 15 {
                        eobRun = 1 << run
                        if run > 0 { eobRun += receive(run) }
                        break
                    }

                    repeat {
                        let position = offset + zigZag[k]
                        if component.coefficients[position] != 0 {
                            refine(component, position, plus, minus)
                        } else {
                            run -= 1
                            if run < 0 { break }
                        }
                        k += 1
                    } while k <= end

                    if value != 0 && k <= 63 {
                        component.coefficients[offset + zigZag[k]] = Int16(truncatingIfNeeded: value)
                    }
                    k += 1
                }
            }

            if eobRun > 0 {
                while k <= end {
                    let position = offset + zigZag[k]
                    if component.coefficients[position] != 0 { refine(component, position, plus, minus) }
                    k += 1
                }
                eobRun -= 1
            }
        }

        private func refine(_ component: Component, _ position: Int, _ plus: Int, _ minus: Int) {
            let current = Int(component.coefficients[position])
            if bit() == 1 && current & plus == 0 {
                component.coefficients[position] = Int16(truncatingIfNeeded: current + (current >= 0 ? plus : minus))
            }
        }

        /// Fills the bit buffer to at least 25 bits; past a marker it reads zeros, as libjpeg does.
        private func fill() {
            while bitCount <= 24 {
                var next: UInt32 = 0
                if !hitMarker && at < data.count {
                    if data[at] == 0xFF {
                        let following = at + 1 < data.count ? data[at + 1] : 0xD9
                        if following == 0x00 {
                            next = 0xFF
                            at += 2
                        } else if following == 0xFF {
                            // Fill bytes before a marker.
                            at += 1
                            continue
                        } else {
                            hitMarker = true
                        }
                    } else {
                        next = UInt32(data[at])
                        at += 1
                    }
                } else {
                    hitMarker = true
                }

                bits |= next << UInt32(24 - bitCount)
                bitCount += 8
            }
        }

        private func bit() -> Int {
            if bitCount < 1 { fill() }
            let value = Int(bits >> 31)
            bits <<= 1
            bitCount -= 1
            return value
        }

        private func receive(_ count: Int) -> Int {
            if count == 0 { return 0 }
            if bitCount < count { fill() }
            let value = Int(bits >> UInt32(32 - count))
            bits = count >= 32 ? 0 : bits << UInt32(count)
            bitCount -= count
            return value
        }

        private func extend(_ value: Int, _ size: Int) -> Int { value < 1 << (size - 1) ? value - (1 << size) + 1 : value }

        private func decode(_ table: Huffman?) throws -> Int {
            guard let table else { throw RegletError.image("JPEG: a scan uses a Huffman table that is not defined.") }
            if bitCount < 16 { fill() }

            let peek = Int(bits >> 24)
            var length = Int(table.fastLength[peek])
            if length > 0 {
                bits <<= UInt32(length)
                bitCount -= length
                return Int(table.fastValue[peek])
            }

            // Longer codes bit by bit; a code no table holds (damage) decodes as 0.
            var code = Int(bits >> 23)
            length = 9
            while length <= 16 && code > table.maxCode[length] {
                length += 1
                code = Int(bits >> UInt32(32 - length))
            }

            let used = min(length, 16)
            bits <<= UInt32(used)
            bitCount -= used
            if length > 16 { return 0 }
            let index = table.offset[length] + code
            return index >= 0 && index < table.values.count ? Int(table.values[index]) : 0
        }

        private func output(_ colorTransform: Int?) throws -> JpegImage {
            // The planes of each component, cut to its sampled size, then brought to the image size.
            var planes: [[UInt8]] = []
            for component in components {
                guard let table = quant[component.quantTable] else { throw RegletError.image("JPEG: a quantization table is not defined.") }
                let planeWidth = ceilDiv(width, component.h, maxH)
                let planeHeight = ceilDiv(height, component.v, maxV)
                let plane = samples(component, table, planeWidth, planeHeight)
                planes.append(upsample(plane, planeWidth, planeHeight, maxH / component.h, maxV / component.v,
                                       maxH % component.h == 0 && maxV % component.v == 0, component))
            }

            let count = components.count
            let pixels = width * height
            var result = [UInt8](repeating: 0, count: pixels * count)
            let transform = transforms(colorTransform)
            result.withUnsafeMutableBufferPointer { out in
                for pixel in 0..<pixels {
                    let at = pixel * count
                    if count == 1 {
                        out[at] = planes[0][pixel]
                        continue
                    }
                    if !transform {
                        for component in 0..<count { out[at + component] = planes[component][pixel] }
                        continue
                    }

                    // YCbCr to RGB as libjpeg computes it; YCCK to CMYK takes the complement of that RGB and keeps K.
                    let y = Int(planes[0][pixel]), cb = Int(planes[1][pixel]), cr = Int(planes[2][pixel])
                    let red = clamp(y + redFromCr[cr])
                    let green = clamp(y + ((blueToGreen[cb] + redToGreen[cr]) >> 16))
                    let blue = clamp(y + blueFromCb[cb])
                    if count == 3 {
                        (out[at], out[at + 1], out[at + 2]) = (red, green, blue)
                    } else {
                        (out[at], out[at + 1], out[at + 2], out[at + 3]) = (255 - red, 255 - green, 255 - blue, planes[3][pixel])
                    }
                }
            }

            return JpegImage(width: width, height: height, components: count, samples: result)
        }

        /// Whether the components are YCbCr (or YCCK): the Adobe marker, then the PDF's parameter, then libjpeg's guess.
        private func transforms(_ colorTransform: Int?) -> Bool {
            if components.count < 3 { return false }
            if adobe >= 0 { return adobe != 0 }
            if let colorTransform { return colorTransform != 0 }
            if components.count == 4 { return false }
            if jfif { return true }
            return !(components[0].id == 82 && components[1].id == 71 && components[2].id == 66)
        }

        /// The inverse DCT of each block, the component's samples cut to their sampled size.
        private func samples(_ component: Component, _ quant: [Int32], _ planeWidth: Int, _ planeHeight: Int) -> [UInt8] {
            let stride = component.blocksPerLine * 8
            var plane = [UInt8](repeating: 0, count: stride * component.blocksPerColumn * 8)
            var work = [Int32](repeating: 0, count: 64)
            component.coefficients.withUnsafeBufferPointer { coefficients in
                plane.withUnsafeMutableBufferPointer { output in
                    for row in 0..<component.blocksPerColumn where row * 8 < planeHeight {
                        for column in 0..<component.blocksPerLine where column * 8 < planeWidth {
                            inverseDct(coefficients, (row * component.blocksPerLine + column) * 64, quant, &work, output, row * 8 * stride + column * 8, stride)
                        }
                    }
                }
            }

            var cut = [UInt8](repeating: 0, count: planeWidth * planeHeight)
            for y in 0..<planeHeight {
                cut.replaceSubrange(y * planeWidth..<(y + 1) * planeWidth, with: plane[(y * stride)..<(y * stride + planeWidth)])
            }
            return cut
        }

        /// A sampled component brought to the image size: libjpeg's triangle filter for 2:1, replication otherwise.
        private func upsample(_ plane: [UInt8], _ planeWidth: Int, _ planeHeight: Int, _ factorX: Int, _ factorY: Int, _ integral: Bool, _ component: Component) -> [UInt8] {
            if factorX == 1 && factorY == 1 && integral { return plane }

            // libjpeg smooths only planes more than two samples wide; narrower ones are replicated below.
            var output = [UInt8](repeating: 0, count: width * height)
            if integral && factorX == 2 && factorY == 1 && planeWidth > 2 {
                var row = [UInt8](repeating: 0, count: planeWidth * 2)
                for y in 0..<height {
                    horizontal(plane[(y * planeWidth)..<((y + 1) * planeWidth)], &row)
                    output.replaceSubrange(y * width..<(y + 1) * width, with: row[0..<width])
                }
                return output
            }

            if integral && factorX == 2 && factorY == 2 && planeWidth > 2 {
                var row = [UInt8](repeating: 0, count: planeWidth * 2)
                for y in 0..<height {
                    let source = y / 2
                    let neighbour = min(max(y % 2 == 0 ? source - 1 : source + 1, 0), planeHeight - 1)
                    both(plane[(source * planeWidth)..<((source + 1) * planeWidth)], plane[(neighbour * planeWidth)..<((neighbour + 1) * planeWidth)], &row)
                    output.replaceSubrange(y * width..<(y + 1) * width, with: row[0..<width])
                }
                return output
            }

            if integral && factorX == 1 && factorY == 2 {
                for y in 0..<height {
                    let source = y / 2
                    let neighbour = min(max(y % 2 == 0 ? source - 1 : source + 1, 0), planeHeight - 1)
                    let bias = y % 2 == 0 ? 1 : 2
                    for x in 0..<width {
                        output[y * width + x] = UInt8((Int(plane[source * planeWidth + x]) * 3 + Int(plane[neighbour * planeWidth + x]) + bias) >> 2)
                    }
                }
                return output
            }

            // Other factors: each sample repeated (libjpeg's int_upsample); uneven ones by the nearest sample.
            for y in 0..<height {
                let source = min(y * component.v / maxV, planeHeight - 1)
                for x in 0..<width {
                    output[y * width + x] = plane[source * planeWidth + min(x * component.h / maxH, planeWidth - 1)]
                }
            }
            return output
        }

        /// libjpeg's h2v1_fancy_upsample: each sample makes two, weighted 3:1 toward its neighbours.
        private func horizontal(_ input: ArraySlice<UInt8>, _ output: inout [UInt8]) {
            let values = Array(input).map(Int.init)
            let count = values.count
            if count == 1 {
                output[0] = UInt8(values[0])
                output[1] = UInt8(values[0])
                return
            }

            output[0] = UInt8(values[0])
            output[1] = UInt8((values[0] * 3 + values[1] + 2) >> 2)
            for x in 1..<max(count - 1, 1) {
                let value = values[x] * 3
                output[2 * x] = UInt8((value + values[x - 1] + 1) >> 2)
                output[2 * x + 1] = UInt8((value + values[x + 1] + 2) >> 2)
            }

            let last = count - 1
            output[2 * last] = UInt8((values[last] * 3 + values[last - 1] + 1) >> 2)
            output[2 * last + 1] = UInt8(values[last])
        }

        /// libjpeg's h2v2_fancy_upsample for one output row: 3:1 down the column, then 3:1 across.
        private func both(_ nearSlice: ArraySlice<UInt8>, _ farSlice: ArraySlice<UInt8>, _ output: inout [UInt8]) {
            let near = Array(nearSlice).map(Int.init), far = Array(farSlice).map(Int.init)
            let count = near.count
            var sum = near[0] * 3 + far[0]
            if count == 1 {
                output[0] = UInt8((sum * 4 + 8) >> 4)
                output[1] = UInt8((sum * 4 + 7) >> 4)
                return
            }

            var next = near[1] * 3 + far[1]
            output[0] = UInt8((sum * 4 + 8) >> 4)
            output[1] = UInt8((sum * 3 + next + 7) >> 4)
            var last = sum
            sum = next
            for x in 1..<max(count - 1, 1) {
                next = near[x + 1] * 3 + far[x + 1]
                output[2 * x] = UInt8((sum * 3 + last + 8) >> 4)
                output[2 * x + 1] = UInt8((sum * 3 + next + 7) >> 4)
                last = sum
                sum = next
            }

            output[2 * (count - 1)] = UInt8((sum * 3 + last + 8) >> 4)
            output[2 * (count - 1) + 1] = UInt8((sum * 4 + 7) >> 4)
        }
    }

    private static func clamp(_ value: Int) -> UInt8 { UInt8(min(max(value, 0), 255)) }

    // libjpeg's YCbCr tables (jdcolor.c): 16 fraction bits, rounded once.
    private static func fix(_ value: Double) -> Int { Int(value * 65536 + 0.5) }
    private static let redFromCr: [Int] = (0..<256).map { (fix(1.40200) * ($0 - 128) + (1 << 15)) >> 16 }
    private static let blueFromCb: [Int] = (0..<256).map { (fix(1.77200) * ($0 - 128) + (1 << 15)) >> 16 }
    private static let redToGreen: [Int] = (0..<256).map { -fix(0.71414) * ($0 - 128) }
    private static let blueToGreen: [Int] = (0..<256).map { -fix(0.34414) * ($0 - 128) + (1 << 15) }

    private static let constBits: Int32 = 13
    private static let pass1Bits: Int32 = 2

    /// libjpeg's jpeg_idct_islow (jidctint.c), in 32-bit arithmetic that wraps as C#'s does.
    fileprivate static func inverseDct(
        _ block: UnsafeBufferPointer<Int16>, _ start: Int, _ quant: [Int32], _ work: inout [Int32],
        _ output: UnsafeMutableBufferPointer<UInt8>, _ at: Int, _ stride: Int
    ) {
        for column in 0..<8 {
            func q(_ row: Int) -> Int32 { Int32(block[start + row * 8 + column]) &* quant[row * 8 + column] }

            if block[start + 8 + column] == 0 && block[start + 16 + column] == 0 && block[start + 24 + column] == 0 && block[start + 32 + column] == 0
                && block[start + 40 + column] == 0 && block[start + 48 + column] == 0 && block[start + 56 + column] == 0 {
                let dc = q(0) &<< pass1Bits
                for row in 0..<8 { work[row * 8 + column] = dc }
                continue
            }

            let t = butterfly(q(0), q(1), q(2), q(3), q(4), q(5), q(6), q(7))
            let shift = constBits - pass1Bits
            work[column] = descale(t.10 &+ t.3, shift)
            work[56 + column] = descale(t.10 &- t.3, shift)
            work[8 + column] = descale(t.11 &+ t.2, shift)
            work[48 + column] = descale(t.11 &- t.2, shift)
            work[16 + column] = descale(t.12 &+ t.1, shift)
            work[40 + column] = descale(t.12 &- t.1, shift)
            work[24 + column] = descale(t.13 &+ t.0, shift)
            work[32 + column] = descale(t.13 &- t.0, shift)
        }

        for row in 0..<8 {
            let w = row * 8
            let t = butterfly(work[w], work[w + 1], work[w + 2], work[w + 3], work[w + 4], work[w + 5], work[w + 6], work[w + 7])
            let shift = constBits + pass1Bits + 3
            let o = at + row * stride
            output[o] = sample(descale(t.10 &+ t.3, shift))
            output[o + 7] = sample(descale(t.10 &- t.3, shift))
            output[o + 1] = sample(descale(t.11 &+ t.2, shift))
            output[o + 6] = sample(descale(t.11 &- t.2, shift))
            output[o + 2] = sample(descale(t.12 &+ t.1, shift))
            output[o + 5] = sample(descale(t.12 &- t.1, shift))
            output[o + 3] = sample(descale(t.13 &+ t.0, shift))
            output[o + 4] = sample(descale(t.13 &- t.0, shift))
        }
    }

    /// The even and odd parts of one row or column: tmp0 … tmp3 at 0 … 3, tmp10 … tmp13 at 10 … 13.
    private static func butterfly(_ in0: Int32, _ in1: Int32, _ in2: Int32, _ in3: Int32, _ in4: Int32, _ in5: Int32, _ in6: Int32, _ in7: Int32)
        -> (Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32) {
        // Even part.
        var z1 = (in2 &+ in6) &* 4433
        var tmp2 = z1 &+ in6 &* -15137
        var tmp3 = z1 &+ in2 &* 6270
        var tmp0 = (in0 &+ in4) &<< constBits
        var tmp1 = (in0 &- in4) &<< constBits
        let tmp10 = tmp0 &+ tmp3
        let tmp13 = tmp0 &- tmp3
        let tmp11 = tmp1 &+ tmp2
        let tmp12 = tmp1 &- tmp2

        // Odd part.
        tmp0 = in7
        tmp1 = in5
        tmp2 = in3
        tmp3 = in1
        z1 = tmp0 &+ tmp3
        var z2 = tmp1 &+ tmp2
        var z3 = tmp0 &+ tmp2
        var z4 = tmp1 &+ tmp3
        let z5 = (z3 &+ z4) &* 9633
        tmp0 = tmp0 &* 2446
        tmp1 = tmp1 &* 16819
        tmp2 = tmp2 &* 25172
        tmp3 = tmp3 &* 12299
        z1 = z1 &* -7373
        z2 = z2 &* -20995
        z3 = z3 &* -16069 &+ z5
        z4 = z4 &* -3196 &+ z5
        tmp0 = tmp0 &+ z1 &+ z3
        tmp1 = tmp1 &+ z2 &+ z4
        tmp2 = tmp2 &+ z2 &+ z3
        tmp3 = tmp3 &+ z1 &+ z4
        // Indexed as the C#: 0 … 3 the odd part, 10 … 13 the even part (the unused slots stay 0).
        return (tmp0, tmp1, tmp2, tmp3, 0, 0, 0, 0, 0, 0, tmp10, tmp11, tmp12, tmp13)
    }

    private static func descale(_ value: Int32, _ shift: Int32) -> Int32 { (value &+ (1 &<< (shift - 1))) &>> shift }

    private static func sample(_ value: Int32) -> UInt8 { UInt8(min(max(Int(value) + 128, 0), 255)) }
}
