import Foundation

/// The error correction level of a QR code: the share of damaged codewords it survives.
public enum QrErrorCorrection: Int, Sendable {
    /// About 7 %.
    case low
    /// About 15 %.
    case medium
    /// About 25 %.
    case quartile
    /// About 30 %.
    case high
}

/// QR code encoder (ISO/IEC 18004, model 2): versions 1-40, numeric, alphanumeric and byte (UTF-8)
/// mode in one segment, the mask with the lowest penalty.
enum QrEncoder {
    private static let alphanumericSet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:")

    // Index: level (low, medium, quartile, high), then version 1...40 (index 0 unused).
    private static let eccPerBlock: [[Int]] = [
        [-1, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28, 28, 28, 30, 30, 26, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
        [-1, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26, 26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28],
        [-1, 13, 22, 18, 26, 18, 24, 18, 22, 20, 24, 28, 26, 24, 20, 30, 24, 28, 28, 26, 30, 28, 30, 30, 30, 30, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
        [-1, 17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24, 30, 28, 28, 26, 28, 30, 24, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
    ]

    private static let blockCount: [[Int]] = [
        [-1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8, 8, 9, 9, 10, 12, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19, 20, 21, 22, 24, 25],
        [-1, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16, 17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49],
        [-1, 1, 1, 2, 2, 4, 4, 6, 6, 8, 8, 8, 10, 12, 16, 12, 17, 16, 18, 21, 20, 23, 23, 25, 27, 29, 34, 34, 35, 38, 40, 43, 45, 48, 51, 53, 56, 59, 62, 65, 68],
        [-1, 1, 1, 2, 4, 4, 4, 5, 6, 8, 8, 11, 11, 16, 16, 18, 16, 19, 21, 25, 25, 25, 34, 30, 32, 35, 37, 40, 42, 45, 48, 51, 54, 57, 60, 63, 66, 70, 74, 77, 81],
    ]

    /// The data codewords a version holds at a level.
    static func dataCodewords(_ version: Int, _ level: QrErrorCorrection) -> Int {
        rawModules(version) / 8 - eccPerBlock[level.rawValue][version] * blockCount[level.rawValue][version]
    }

    /// Encodes the text and returns the module grid [row][column], true = dark.
    static func encode(_ text: String, _ level: QrErrorCorrection) throws -> [[Bool]] {
        let (mode, data) = segment(text)
        let chars = text.utf16.count
        var version = 1
        while true {
            let countBits = self.countBits(mode, version)
            let count = mode == 4 ? data.count : chars
            let bits = 4 + countBits + dataBits(mode, chars, data.count)
            if count < 1 << countBits && bits <= dataCodewords(version, level) * 8 { break }
            version += 1
            if version > 40 {
                throw RegletError.invalidArgument("The content does not fit into a QR code at this error correction level.")
            }
        }

        var buffer: [Bool] = []
        append(&buffer, mode, 4)
        append(&buffer, mode == 4 ? data.count : chars, countBits(mode, version))
        appendData(&buffer, mode, text, data)
        let capacity = dataCodewords(version, level) * 8
        append(&buffer, 0, min(4, capacity - buffer.count))
        append(&buffer, 0, (8 - buffer.count % 8) % 8)
        var pad = 0xEC
        while buffer.count < capacity {
            append(&buffer, pad, 8)
            pad ^= 0xEC ^ 0x11
        }

        var dataBytes = [UInt8](repeating: 0, count: capacity / 8)
        for i in 0..<buffer.count where buffer[i] {
            dataBytes[i >> 3] |= UInt8(1 << (7 - (i & 7)))
        }

        let codewords = addEccAndInterleave(dataBytes, version, level.rawValue)
        let size = version * 4 + 17
        var function = [[Bool]](repeating: [Bool](repeating: false, count: size), count: size)
        var grid = function
        drawFunctionPatterns(&grid, &function, version)
        drawCodewords(&grid, function, codewords)

        var best = -1
        var bestPenalty = Int.max
        for mask in 0..<8 {
            applyMask(&grid, function, mask)
            drawFormat(&grid, &function, level.rawValue, mask)
            let penalty = self.penalty(grid)
            if penalty < bestPenalty {
                best = mask
                bestPenalty = penalty
            }
            applyMask(&grid, function, mask)  // XOR again: undo
        }

        applyMask(&grid, function, best)
        drawFormat(&grid, &function, level.rawValue, best)
        return grid
    }

    private static func segment(_ text: String) -> (Int, [UInt8]) {
        let scalars = Array(text.unicodeScalars)
        if !scalars.isEmpty && scalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) { return (1, []) }
        if !scalars.isEmpty && text.allSatisfy({ alphanumericSet.contains($0) }) { return (2, []) }
        return (4, Array(text.utf8))
    }

    private static func countBits(_ mode: Int, _ version: Int) -> Int {
        let band = version <= 9 ? 0 : version <= 26 ? 1 : 2
        switch mode {
        case 1: return [10, 12, 14][band]
        case 2: return [9, 11, 13][band]
        default: return [8, 16, 16][band]
        }
    }

    private static func dataBits(_ mode: Int, _ chars: Int, _ bytes: Int) -> Int {
        switch mode {
        case 1: return chars / 3 * 10 + (chars % 3 == 0 ? 0 : chars % 3 == 1 ? 4 : 7)
        case 2: return chars / 2 * 11 + chars % 2 * 6
        default: return bytes * 8
        }
    }

    private static func append(_ bits: inout [Bool], _ value: Int, _ count: Int) {
        var i = count - 1
        while i >= 0 {
            bits.append(((value >> i) & 1) != 0)
            i -= 1
        }
    }

    private static func appendData(_ bits: inout [Bool], _ mode: Int, _ text: String, _ bytes: [UInt8]) {
        switch mode {
        case 1:
            let digits = Array(text.utf8)
            var i = 0
            while i < digits.count {
                let n = min(3, digits.count - i)
                var value = 0
                for k in 0..<n { value = value * 10 + Int(digits[i + k]) - 48 }
                append(&bits, value, n * 3 + 1)
                i += 3
            }
        case 2:
            let chars = Array(text)
            let index = { (c: Character) in alphanumericSet.firstIndex(of: c)! }
            var i = 0
            while i < chars.count {
                if i + 1 < chars.count {
                    append(&bits, index(chars[i]) * 45 + index(chars[i + 1]), 11)
                } else {
                    append(&bits, index(chars[i]), 6)
                }
                i += 2
            }
        default:
            for b in bytes { append(&bits, Int(b), 8) }
        }
    }

    private static func rawModules(_ version: Int) -> Int {
        var result = (16 * version + 128) * version + 64
        if version >= 2 {
            let align = version / 7 + 2
            result -= (25 * align - 10) * align - 55
            if version >= 7 { result -= 36 }
        }
        return result
    }

    private static func addEccAndInterleave(_ data: [UInt8], _ version: Int, _ level: Int) -> [UInt8] {
        let blocks = blockCount[level][version]
        let eccLength = eccPerBlock[level][version]
        let raw = rawModules(version) / 8
        let shortBlocks = blocks - raw % blocks
        let shortLength = raw / blocks
        let divisor = reedSolomonDivisor(eccLength)
        var dataBlocks: [[UInt8]] = []
        var eccBlocks: [[UInt8]] = []
        var k = 0
        for i in 0..<blocks {
            let length = shortLength - eccLength + (i < shortBlocks ? 0 : 1)
            let block = Array(data[k..<(k + length)])
            k += length
            dataBlocks.append(block)
            eccBlocks.append(reedSolomonRemainder(block, divisor))
        }

        var result: [UInt8] = []
        for i in 0..<(shortLength - eccLength + 1) {
            for j in 0..<blocks where i != shortLength - eccLength || j >= shortBlocks {
                // Short blocks lack the last data byte.
                result.append(dataBlocks[j][i])
            }
        }
        for i in 0..<eccLength {
            for j in 0..<blocks { result.append(eccBlocks[j][i]) }
        }
        return result
    }

    private static func multiply(_ x: Int, _ y: Int) -> UInt8 {
        var z = 0
        var i = 7
        while i >= 0 {
            z = (z << 1) ^ ((z >> 7) * 0x11D)
            z ^= ((y >> i) & 1) * x
            i -= 1
        }
        return UInt8(truncatingIfNeeded: z)
    }

    private static func reedSolomonDivisor(_ degree: Int) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: degree)
        result[degree - 1] = 1
        var root = 1
        for _ in 0..<degree {
            for j in 0..<degree {
                result[j] = multiply(Int(result[j]), root)
                if j + 1 < degree { result[j] ^= result[j + 1] }
            }
            root = Int(multiply(root, 0x02))
        }
        return result
    }

    private static func reedSolomonRemainder(_ data: [UInt8], _ divisor: [UInt8]) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: divisor.count)
        for b in data {
            let factor = Int(b ^ result[0])
            result.removeFirst()
            result.append(0)
            for i in 0..<result.count { result[i] ^= multiply(Int(divisor[i]), factor) }
        }
        return result
    }

    private static func setFunction(_ grid: inout [[Bool]], _ function: inout [[Bool]], _ x: Int, _ y: Int, _ dark: Bool) {
        grid[y][x] = dark
        function[y][x] = true
    }

    private static func drawFunctionPatterns(_ grid: inout [[Bool]], _ function: inout [[Bool]], _ version: Int) {
        let size = grid.count
        for i in 0..<size {
            setFunction(&grid, &function, 6, i, i % 2 == 0)
            setFunction(&grid, &function, i, 6, i % 2 == 0)
        }
        drawFinder(&grid, &function, 3, 3)
        drawFinder(&grid, &function, size - 4, 3)
        drawFinder(&grid, &function, 3, size - 4)
        let positions = alignmentPositions(version)
        for i in 0..<positions.count {
            for j in 0..<positions.count {
                if !(i == 0 && j == 0 || i == 0 && j == positions.count - 1 || i == positions.count - 1 && j == 0) {
                    for dy in -2...2 {
                        for dx in -2...2 {
                            setFunction(&grid, &function, positions[i] + dx, positions[j] + dy, max(abs(dx), abs(dy)) != 1)
                        }
                    }
                }
            }
        }

        drawFormat(&grid, &function, 0, 0)  // reserves the areas; drawn again after the mask
        if version >= 7 {
            var rem = version
            for _ in 0..<12 { rem = (rem << 1) ^ ((rem >> 11) * 0x1F25) }
            let bits = version << 12 | rem
            for i in 0..<18 {
                let dark = ((bits >> i) & 1) != 0
                let a = size - 11 + i % 3
                let b = i / 3
                setFunction(&grid, &function, a, b, dark)
                setFunction(&grid, &function, b, a, dark)
            }
        }
    }

    private static func drawFinder(_ grid: inout [[Bool]], _ function: inout [[Bool]], _ cx: Int, _ cy: Int) {
        let size = grid.count
        for dy in -4...4 {
            for dx in -4...4 {
                let x = cx + dx
                let y = cy + dy
                if x >= 0 && x < size && y >= 0 && y < size {
                    let distance = max(abs(dx), abs(dy))
                    setFunction(&grid, &function, x, y, distance != 2 && distance != 4)
                }
            }
        }
    }

    static func alignmentPositions(_ version: Int) -> [Int] {
        if version == 1 { return [] }
        var result = [6]
        let count = version / 7 + 2
        let size = version * 4 + 17
        let step = version == 32 ? 26 : (version * 8 + count * 3 + 5) / (count * 4 - 4) * 2
        var pos = size - 7
        for _ in 0..<(count - 1) {
            result.insert(pos, at: 1)
            pos -= step
        }
        return result
    }

    private static func drawFormat(_ grid: inout [[Bool]], _ function: inout [[Bool]], _ level: Int, _ mask: Int) {
        let size = grid.count
        let data = [1, 0, 3, 2][level] << 3 | mask
        var rem = data
        for _ in 0..<10 { rem = (rem << 1) ^ ((rem >> 9) * 0x537) }
        let bits = (data << 10 | rem) ^ 0x5412
        func bit(_ i: Int) -> Bool { ((bits >> i) & 1) != 0 }
        for i in 0...5 { setFunction(&grid, &function, 8, i, bit(i)) }
        setFunction(&grid, &function, 8, 7, bit(6))
        setFunction(&grid, &function, 8, 8, bit(7))
        setFunction(&grid, &function, 7, 8, bit(8))
        for i in 9..<15 { setFunction(&grid, &function, 14 - i, 8, bit(i)) }
        for i in 0..<8 { setFunction(&grid, &function, size - 1 - i, 8, bit(i)) }
        for i in 8..<15 { setFunction(&grid, &function, 8, size - 15 + i, bit(i)) }
        setFunction(&grid, &function, 8, size - 8, true)
    }

    private static func drawCodewords(_ grid: inout [[Bool]], _ function: [[Bool]], _ codewords: [UInt8]) {
        let size = grid.count
        var i = 0
        var right = size - 1
        while right >= 1 {
            if right == 6 { right = 5 }
            for vertical in 0..<size {
                for j in 0..<2 {
                    let x = right - j
                    let upward = ((right + 1) & 2) == 0
                    let y = upward ? size - 1 - vertical : vertical
                    if !function[y][x] && i < codewords.count * 8 {
                        grid[y][x] = ((codewords[i >> 3] >> UInt8(7 - (i & 7))) & 1) != 0
                        i += 1
                    }
                }
            }
            right -= 2
        }
    }

    private static func applyMask(_ grid: inout [[Bool]], _ function: [[Bool]], _ mask: Int) {
        let size = grid.count
        for y in 0..<size {
            for x in 0..<size {
                let invert: Bool
                switch mask {
                case 0: invert = (x + y) % 2 == 0
                case 1: invert = y % 2 == 0
                case 2: invert = x % 3 == 0
                case 3: invert = (x + y) % 3 == 0
                case 4: invert = (x / 3 + y / 2) % 2 == 0
                case 5: invert = x * y % 2 + x * y % 3 == 0
                case 6: invert = (x * y % 2 + x * y % 3) % 2 == 0
                default: invert = ((x + y) % 2 + x * y % 3) % 2 == 0
                }
                if invert && !function[y][x] { grid[y][x].toggle() }
            }
        }
    }

    // The four penalty rules of the standard (3, 3, 40, 10).
    private static func penalty(_ grid: [[Bool]]) -> Int {
        let size = grid.count
        var penalty = 0
        var dark = 0
        for a in 0..<size {
            for rows in [true, false] {
                let line = (0..<size).map { rows ? grid[a][$0] : grid[$0][a] }
                var b = 0
                while b < size {
                    var end = b
                    while end < size && line[end] == line[b] { end += 1 }
                    if end - b >= 5 { penalty += 3 + end - b - 5 }
                    b = end
                }
                penalty += 40 * countFinderLike(line)
            }
        }

        for y in 0..<size {
            for x in 0..<size {
                if grid[y][x] { dark += 1 }
                if x + 1 < size && y + 1 < size && grid[y][x] == grid[y][x + 1] && grid[y][x] == grid[y + 1][x] && grid[y][x] == grid[y + 1][x + 1] {
                    penalty += 3
                }
            }
        }

        let total = size * size
        let k = (abs(dark * 20 - total * 10) + total - 1) / total - 1
        return penalty + k * 10
    }

    // 1:1:3:1:1 dark-light-dark-light-dark with four light modules on one side (the finder look-alike).
    private static func countFinderLike(_ line: [Bool]) -> Int {
        var count = 0
        var i = 0
        while i + 7 <= line.count {
            if line[i] && !line[i + 1] && line[i + 2] && line[i + 3] && line[i + 4] && !line[i + 5] && line[i + 6] {
                let before = i >= 4 && !line[i - 4] && !line[i - 3] && !line[i - 2] && !line[i - 1]
                let after = i + 11 <= line.count && !line[i + 7] && !line[i + 8] && !line[i + 9] && !line[i + 10]
                count += (before ? 1 : 0) + (after ? 1 : 0)
            }
            i += 1
        }
        return count
    }
}
