import Foundation
import RegletCore
import RegletPdf

/// PDF functions (ISO 32000-1, 7.10) for shadings and tint transforms (ADR-0053 phase 7c), port of the .NET
/// `PdfFunction`: sampled (type 0, multilinear as poppler interpolates), exponential (type 2), stitching (type 3) and
/// PostScript calculator (type 4). Inputs are clipped to the domain and outputs to the range. Each evaluation charges its
/// work to the page.
class PdfFunction {
    static let maxDepth = 8
    static let maxInputs = 8
    static let maxOutputs = 32
    static let maxSamples: Int64 = 4_000_000
    static let maxProgram = 10_000
    static let maxStack = 100
    static let maxNodes = 256

    var domain: [Double] = []
    var range: [Double]?

    /// Charges work to the page.
    var spend: (Int64) -> Void = { _ in }

    var inputs: Int { domain.count / 2 }

    var outputs: Int { 0 }

    /// Functions already read, by their dictionary (kept alive with it): a function is read once a page.
    final class Cache {
        var entries: [ObjectIdentifier: (key: PdfDictionary, function: PdfFunction?)] = [:]

        init() {}
    }

    /// Evaluates the function into `output` (at least `outputs` values).
    func evaluate(_ input: [Double], _ output: inout [Double]) {
        var clipped = [Double](repeating: 0, count: inputs)
        for index in 0..<clipped.count {
            let value = index < input.count && input[index].isFinite ? input[index] : domain[2 * index]
            clipped[index] = min(max(value, domain[2 * index]), domain[2 * index + 1])
        }

        spend(Int64(1 + outputs))
        compute(clipped, &output)
        for index in 0..<outputs {
            let value = output[index].isFinite ? output[index] : 0
            if let range, 2 * index + 1 < range.count {
                output[index] = min(max(value, range[2 * index]), range[2 * index + 1])
            } else {
                output[index] = value
            }
        }
    }

    func compute(_ input: [Double], _ output: inout [Double]) {}

    /// Reads a function, or nil when it is missing, damaged or beyond the limits.
    static func read(_ file: PdfFile, _ value: PdfValue?, spend: @escaping (Int64) -> Void, cache: Cache? = nil) -> PdfFunction? {
        var nodes = 0
        return read(file, value, spend, 0, cache ?? Cache(), &nodes)
    }

    fileprivate static func read(_ file: PdfFile, _ value: PdfValue?, _ spend: @escaping (Int64) -> Void, _ depth: Int, _ cache: Cache, _ nodes: inout Int) -> PdfFunction? {
        guard depth <= maxDepth else { return nil }
        do {
            let stream = try file.getStream(value)
            let dictionary = try stream?.dictionary ?? file.dictionary(value)
            if let dictionary, let known = cache.entries[ObjectIdentifier(dictionary)] { return known.function }

            // Functions read anew count; one named again is the same function.
            nodes += 1
            guard nodes <= maxNodes else { return nil }
            let function = try readNew(file, stream, dictionary, spend, depth, cache, &nodes)
            if let dictionary { cache.entries[ObjectIdentifier(dictionary)] = (dictionary, function) }
            return function
        } catch {
            return nil
        }
    }

    private static func readNew(
        _ file: PdfFile, _ stream: PdfStreamValue?, _ dictionary: PdfDictionary?, _ spend: @escaping (Int64) -> Void, _ depth: Int,
        _ cache: Cache, _ nodes: inout Int
    ) throws -> PdfFunction? {
        spend(100)
        guard let dictionary, let domain = try numbers(file, dictionary["Domain"]), domain.count >= 2, domain.count % 2 == 0,
              domain.count / 2 <= maxInputs else { return nil }
        for index in stride(from: 0, to: domain.count, by: 2) where domain[index] > domain[index + 1] { return nil }

        let range = try numbers(file, dictionary["Range"])
        if let range, range.count % 2 != 0 || range.count / 2 > maxOutputs { return nil }
        if let range { for index in stride(from: 0, to: range.count, by: 2) where range[index] > range[index + 1] { return nil } }

        let function: PdfFunction?
        switch try file.integer(dictionary["FunctionType"]) {
        case 0?:
            guard let stream, let range else { return nil }
            function = try Sampled.create(file, stream, domain, range, spend)
        case 2?:
            function = try Exponential.create(file, dictionary, domain)
        case 3?:
            function = try Stitching.create(file, dictionary, domain, spend, depth, cache, &nodes)
        case 4?:
            guard let stream, let range else { return nil }
            function = Calculator.create(try decoded(file, stream, spend), range.count / 2)
        default:
            function = nil
        }

        guard let function, (1...maxOutputs).contains(function.outputs) else { return nil }
        function.domain = domain
        function.range = range
        function.spend = spend
        return function
    }

    fileprivate static func decoded(_ file: PdfFile, _ stream: PdfStreamValue, _ spend: (Int64) -> Void) throws -> [UInt8] {
        let data = try file.decodeStream(stream)
        spend(Int64(data.count))
        return data
    }

    /// One function, or an array of single-output functions combined (as shadings allow).
    static func readAny(_ file: PdfFile, _ value: PdfValue?, spend: @escaping (Int64) -> Void, cache: Cache? = nil) -> PdfFunction? {
        guard let array = try? file.array(value) else { return read(file, value, spend: spend, cache: cache) }
        guard (1...maxOutputs).contains(array.count) else { return nil }
        var parts: [PdfFunction] = []
        for item in array {
            guard let part = read(file, item, spend: spend, cache: cache), part.outputs == 1 else { return nil }
            parts.append(part)
        }

        let combined = Combined(parts)
        combined.domain = parts[0].domain
        combined.spend = spend
        return combined
    }

    fileprivate static func numbers(_ file: PdfFile, _ value: PdfValue?) throws -> [Double]? {
        guard let array = try file.array(value), array.count <= 4 * maxOutputs else { return nil }
        var numbers: [Double] = []
        for item in array {
            guard let number = try file.number(item), number.isFinite else { return nil }
            numbers.append(number)
        }
        return numbers
    }
}

private final class Combined: PdfFunction {
    let parts: [PdfFunction]

    init(_ parts: [PdfFunction]) { self.parts = parts }

    override var outputs: Int { parts.count }

    override func compute(_ input: [Double], _ output: inout [Double]) {
        var one = [0.0]
        for index in parts.indices {
            parts[index].evaluate(input, &one)
            output[index] = one[0]
        }
    }
}

/// Type 0: samples on a grid, multilinear between them.
private final class Sampled: PdfFunction {
    var size: [Int] = []
    var encode: [Double] = []
    var samples: [Double] = []
    var outputCount = 0

    override var outputs: Int { outputCount }

    static func create(_ file: PdfFile, _ stream: PdfStreamValue, _ domain: [Double], _ range: [Double], _ spend: (Int64) -> Void) throws -> Sampled? {
        let dictionary = stream.dictionary
        let inputs = domain.count / 2
        let outputs = range.count / 2
        let bits = try file.integer(dictionary["BitsPerSample"]) ?? 0
        guard let size = try PdfFunction.numbers(file, dictionary["Size"]), size.count == inputs, [1, 2, 4, 8, 12, 16, 24, 32].contains(bits) else { return nil }

        var count = Int64(outputs)
        var sizes: [Int] = []
        for index in 0..<inputs {
            guard size[index] >= 1, size[index] <= Double(maxSamples) else { return nil }
            sizes.append(Int(size[index]))
            count *= Int64(sizes[index])
            guard count <= maxSamples else { return nil }
        }

        let encode: [Double]
        if let given = try PdfFunction.numbers(file, dictionary["Encode"]), given.count == 2 * inputs {
            encode = given
        } else {
            encode = sizes.flatMap { [0, Double($0 - 1)] }
        }

        let decode: [Double]
        if let given = try PdfFunction.numbers(file, dictionary["Decode"]), given.count == 2 * outputs {
            decode = given
        } else {
            decode = range
        }

        let data = try PdfFunction.decoded(file, stream, spend)
        spend(count * 64) // a sample is kept as a double for the whole page: the work limit bounds the memory too
        var samples = [Double](repeating: 0, count: Int(count))
        let maximum = Double(bits == 32 ? UInt64(UInt32.max) : (UInt64(1) << UInt64(bits)) - 1)
        var bit = 0
        for index in 0..<Int(count) {
            // Data cut short reads as 0.
            var raw: UInt64 = 0
            for _ in 0..<Int(bits) {
                let at = bit >> 3
                raw = raw << 1 | (at < data.count ? UInt64((data[at] >> UInt8(7 - (bit & 7))) & 1) : 0)
                bit += 1
            }

            let output = index % outputs
            samples[index] = decode[2 * output] + Double(raw) * (decode[2 * output + 1] - decode[2 * output]) / maximum
        }

        let function = Sampled()
        (function.size, function.encode, function.samples, function.outputCount) = (sizes, encode, samples, outputs)
        return function
    }

    override func compute(_ input: [Double], _ output: inout [Double]) {
        let inputs = size.count
        var low = [Int](repeating: 0, count: inputs)
        var fraction = [Double](repeating: 0, count: inputs)
        for index in 0..<inputs {
            let (d0, d1) = (domain[2 * index], domain[2 * index + 1])
            var e = d1 == d0 ? encode[2 * index] : encode[2 * index] + (input[index] - d0) * (encode[2 * index + 1] - encode[2 * index]) / (d1 - d0)
            e = min(max(e, 0), Double(size[index] - 1))
            var whole = Int(e.rounded(.down))
            if whole >= size[index] - 1 && size[index] > 1 { whole = size[index] - 2 }
            low[index] = max(whole, 0)
            fraction[index] = size[index] > 1 ? e - Double(low[index]) : 0
        }

        // Each corner of the cell around the point, weighted by the fractions.
        let corners = 1 << inputs
        spend(Int64(corners) * Int64(outputCount))
        for component in 0..<outputCount {
            var sum = 0.0
            for corner in 0..<corners {
                var weight = 1.0
                var offset = 0
                var stride = 1
                for index in 0..<inputs {
                    let up = (corner >> index) & 1 == 1
                    weight *= up ? fraction[index] : 1 - fraction[index]
                    let at = min(low[index] + (up ? 1 : 0), size[index] - 1)
                    offset += at * stride
                    stride *= size[index]
                }
                if weight != 0 { sum += weight * samples[offset * outputCount + component] }
            }
            output[component] = sum
        }
    }
}

/// Type 2: C0 + x^N · (C1 − C0).
private final class Exponential: PdfFunction {
    var c0: [Double] = []
    var c1: [Double] = []
    var n = 1.0

    override var outputs: Int { c0.count }

    static func create(_ file: PdfFile, _ dictionary: PdfDictionary, _ domain: [Double]) throws -> Exponential? {
        let c0 = try PdfFunction.numbers(file, dictionary["C0"]) ?? [0]
        let c1 = try PdfFunction.numbers(file, dictionary["C1"]) ?? [1]
        guard let n = try file.number(dictionary["N"]), n.isFinite, c0.count == c1.count, !c0.isEmpty, domain.count == 2 else { return nil }
        let function = Exponential()
        (function.c0, function.c1, function.n) = (c0, c1, n)
        return function
    }

    override func compute(_ input: [Double], _ output: inout [Double]) {
        let power = n == 1 ? input[0] : pow(input[0], n)
        for index in c0.indices { output[index] = c0[index] + power * (c1[index] - c0[index]) }
    }
}

/// Type 3: one function for each part of the domain, the input mapped into its own.
private final class Stitching: PdfFunction {
    var functions: [PdfFunction] = []
    var bounds: [Double] = []
    var encode: [Double] = []

    override var outputs: Int { functions[0].outputs }

    static func create(
        _ file: PdfFile, _ dictionary: PdfDictionary, _ domain: [Double], _ spend: @escaping (Int64) -> Void, _ depth: Int,
        _ cache: PdfFunction.Cache, _ nodes: inout Int
    ) throws -> Stitching? {
        guard domain.count == 2, let items = try file.array(dictionary["Functions"]), (1...64).contains(items.count) else { return nil }

        // The bounds and encoding first: the parts are read only for a stitching that can be used.
        let bounds = try PdfFunction.numbers(file, dictionary["Bounds"]) ?? []
        guard bounds.count == items.count - 1, let encode = try PdfFunction.numbers(file, dictionary["Encode"]), encode.count == 2 * items.count else { return nil }

        var functions: [PdfFunction] = []
        for item in items {
            guard let function = PdfFunction.read(file, item, spend, depth + 1, cache, &nodes), function.inputs == 1,
                  functions.isEmpty || function.outputs == functions[0].outputs else { return nil }
            functions.append(function)
        }

        let stitching = Stitching()
        (stitching.functions, stitching.bounds, stitching.encode) = (functions, bounds, encode)
        return stitching
    }

    override func compute(_ input: [Double], _ output: inout [Double]) {
        let x = input[0]
        var part = 0
        while part < bounds.count && x >= bounds[part] { part += 1 }
        spend(Int64(part))

        let low = part == 0 ? domain[0] : bounds[part - 1]
        let high = part == bounds.count ? domain[1] : bounds[part]
        let (e0, e1) = (encode[2 * part], encode[2 * part + 1])
        let mapped = high == low ? e0 : e0 + (x - low) * (e1 - e0) / (high - low)
        functions[part].evaluate([mapped], &output)
    }
}

/// Type 4: a program of the PostScript calculator language, compiled to steps with jumps.
private final class Calculator: PdfFunction {
    enum Operation: String {
        case number, jumpFalse, jump
        case abs, add, atan, ceiling, cos, cvi, cvr, div, exp, floor, idiv, ln, log, mod, mul, neg
        case round, sin, sqrt, sub, truncate, and, bitshift, eq, ge, gt, le, lt, ne, not, or, xor
        case copy, dup, exch, index, pop, roll
    }

    var steps: [(operation: Operation, value: Double, jump: Int)] = []
    var outputCount = 0
    var stack = [Double](repeating: 0, count: PdfFunction.maxStack)
    var rollBuffer = [Double](repeating: 0, count: PdfFunction.maxStack)

    override var outputs: Int { outputCount }

    static func create(_ program: [UInt8], _ outputs: Int) -> Calculator? {
        // As .NET's char.IsWhiteSpace over Latin-1.
        func isWhite(_ c: UInt8) -> Bool { c == 32 || (9...13).contains(c) || (28...31).contains(c) || c == 0x85 || c == 0xA0 }
        var tokens: [String] = []
        var at = 0
        while at < program.count && tokens.count <= maxProgram {
            let c = program[at]
            if isWhite(c) {
                at += 1
            } else if c == UInt8(ascii: "{") || c == UInt8(ascii: "}") {
                tokens.append(String(UnicodeScalar(c)))
                at += 1
            } else if c == UInt8(ascii: "%") {
                while at < program.count && program[at] != 10 && program[at] != 13 { at += 1 }
            } else {
                let start = at
                while at < program.count && !isWhite(program[at]) && ![UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: "%")].contains(program[at]) { at += 1 }
                tokens.append(String(decoding: program[start..<at].map { $0 }, as: Unicode.ASCII.self))
            }
        }

        guard tokens.count <= maxProgram, tokens.count >= 2, tokens[0] == "{" else { return nil }
        let calculator = Calculator()
        calculator.outputCount = outputs
        var position = 1
        guard calculator.compile(tokens, &position, 0), position == tokens.count else { return nil }
        return calculator
    }

    /// A number as .NET's `double.TryParse` with `NumberStyles.Float` reads one (decimal, with an exponent).
    private static func number(_ token: String) -> Double? {
        switch token {
        case "NaN": return .nan
        case "Infinity", "+Infinity": return .infinity
        case "-Infinity": return -.infinity
        default:
            guard token.allSatisfy({ "0123456789+-.eE".contains($0) }) else { return nil }
            return Double(token)
        }
    }

    /// Compiles a procedure body up to its closing brace; if and ifelse become conditional jumps.
    private func compile(_ tokens: [String], _ position: inout Int, _ depth: Int) -> Bool {
        guard depth <= 32 else { return false }
        while position < tokens.count {
            let token = tokens[position]
            position += 1
            if token == "}" { return true }
            if token == "{" {
                // { a } if   or   { a } { b } ifelse
                let jumpIfFalse = steps.count
                steps.append((.jumpFalse, 0, 0))
                guard compile(tokens, &position, depth + 1) else { return false }
                if position < tokens.count && tokens[position] == "{" {
                    position += 1
                    let jumpOver = steps.count
                    steps.append((.jump, 0, 0))
                    steps[jumpIfFalse] = (.jumpFalse, 0, steps.count)
                    guard compile(tokens, &position, depth + 1), position < tokens.count else { return false }
                    position += 1
                    guard tokens[position - 1] == "ifelse" else { return false }
                    steps[jumpOver] = (.jump, 0, steps.count)
                } else if position < tokens.count {
                    position += 1
                    guard tokens[position - 1] == "if" else { return false }
                    steps[jumpIfFalse] = (.jumpFalse, 0, steps.count)
                } else {
                    return false
                }
                continue
            }

            if let number = Self.number(token) {
                steps.append((.number, number, 0))
            } else if token == "true" || token == "false" {
                steps.append((.number, token == "true" ? 1 : 0, 0))
            } else if let operation = Operation(rawValue: token), ![.number, .jumpFalse, .jump].contains(operation) {
                steps.append((operation, 0, 0))
            } else {
                return false
            }
        }
        return false
    }

    override func compute(_ input: [Double], _ output: inout [Double]) {
        var top = 0
        for value in input {
            stack[top] = value
            top += 1
        }

        func pop() -> Double {
            guard top > 0 else { return 0 }
            top -= 1
            return stack[top]
        }
        func push(_ value: Double) {
            guard top < PdfFunction.maxStack else { return }
            stack[top] = value
            top += 1
        }
        func int(_ value: Double) -> Int64 { value.isFinite ? Int64(min(max(value.rounded(.towardZero), Double(Int32.min)), Double(Int32.max))) : 0 }

        var count: Int64 = 0
        var at = 0
        while at < steps.count {
            count += 1
            let (operation, number, jump) = steps[at]
            switch operation {
            case .number: push(number)
            case .jumpFalse: if pop() == 0 { at = jump - 1 }
            case .jump: at = jump - 1
            case .abs: push(Swift.abs(pop()))
            case .add: let b = pop(); push(pop() + b)
            case .sub: let b = pop(); push(pop() - b)
            case .mul: let b = pop(); push(pop() * b)
            case .div: let b = pop(); let a = pop(); push(b == 0 ? 0 : a / b)
            case .idiv: let b = int(pop()); let a = int(pop()); push(b == 0 ? 0 : Double(a / b))
            case .mod: let b = int(pop()); let a = int(pop()); push(b == 0 ? 0 : Double(a % b))
            case .atan:
                let den = pop()
                let angle = Foundation.atan2(pop(), den) * 180 / .pi
                push(angle < 0 ? angle + 360 : angle)
            case .ceiling: push(pop().rounded(.up))
            case .floor: push(pop().rounded(.down))
            case .round: push((pop() + 0.5).rounded(.down))
            case .truncate: push(pop().rounded(.towardZero))
            case .cvi: push(Double(int(pop())))
            case .cvr: break
            case .cos: push(Foundation.cos(pop() * .pi / 180))
            case .sin: push(Foundation.sin(pop() * .pi / 180))
            case .exp: let e = pop(); push(Foundation.pow(pop(), e))
            case .ln: push(Foundation.log(pop()))
            case .log: push(Foundation.log10(pop()))
            case .sqrt: push(Foundation.sqrt(pop()))
            case .neg: push(-pop())
            case .and: let b = int(pop()); push(Double(int(pop()) & b))
            case .or: let b = int(pop()); push(Double(int(pop()) | b))
            case .xor: let b = int(pop()); push(Double(int(pop()) ^ b))
            case .not: let a = pop(); push(a == 0 ? 1 : a == 1 ? 0 : Double(~int(a)))
            case .bitshift:
                let s = Int(min(max(int(pop()), -63), 63))
                let a = int(pop())
                push(Double(s >= 0 ? a << s : a >> -s))
            case .eq: let b = pop(); push(pop() == b ? 1 : 0)
            case .ne: let b = pop(); push(pop() != b ? 1 : 0)
            case .ge: let b = pop(); push(pop() >= b ? 1 : 0)
            case .gt: let b = pop(); push(pop() > b ? 1 : 0)
            case .le: let b = pop(); push(pop() <= b ? 1 : 0)
            case .lt: let b = pop(); push(pop() < b ? 1 : 0)
            case .dup: let a = pop(); push(a); push(a)
            case .pop: _ = pop()
            case .exch: let b = pop(); let a = pop(); push(b); push(a)
            case .copy:
                let n = Int(min(max(int(pop()), 0), Int64(top)))
                count += Int64(n)
                for _ in 0..<n { push(stack[top - n]) }
            case .index:
                let n = int(pop())
                count += 1
                push(n >= 0 && n < Int64(top) ? stack[top - 1 - Int(n)] : 0)
            case .roll:
                let j = int(pop())
                let n = Int(min(max(int(pop()), 0), Int64(top)))
                if n > 0 {
                    count += 2 * Int64(n)
                    let shift = Int(((j % Int64(n)) + Int64(n)) % Int64(n))
                    for index in 0..<n { rollBuffer[index] = stack[top - n + index] }
                    for index in 0..<n { stack[top - n + (index + shift) % n] = rollBuffer[index] }
                }
            }
            at += 1
        }

        spend(count)
        for index in 0..<outputCount {
            let from = top - outputCount + index
            output[index] = from >= 0 ? stack[from] : 0
        }
    }
}
