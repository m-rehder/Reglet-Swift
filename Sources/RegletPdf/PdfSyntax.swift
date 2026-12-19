import Foundation
import RegletCore

/// Values of the PDF object model (subset): Null, booleans, numbers, strings,
/// names, arrays, dictionaries, indirect references and streams.
package indirect enum PdfValue {
    case null
    case boolean(Bool)
    case integer(Int64)
    case real(Double)
    case string([UInt8])
    case name(String)
    case array([PdfValue])
    case dictionary(PdfDictionary)
    case reference(Int)
    case stream(PdfStreamValue)

    package var asDictionary: PdfDictionary? {
        if case let .dictionary(dictionary) = self { return dictionary }
        return nil
    }
}

/// A PDF dictionary. A reference type (like the .NET `PdfDictionary`) so that
/// the loaded reader can cache a font decoder per font dictionary and detect
/// cycles in the page tree by object identity.
package final class PdfDictionary {
    package private(set) var entries: [String: PdfValue]

    package init() { self.entries = [:] }
    package init(_ entries: [String: PdfValue]) { self.entries = entries }

    package subscript(key: String) -> PdfValue? {
        get { entries[key] }
        set { entries[key] = newValue }
    }
}

package struct PdfStreamValue {
    package let dictionary: PdfDictionary
    package let raw: [UInt8]
}

package enum PdfTokenKind {
    case integer
    case real
    case string
    case name
    case arrayOpen
    case arrayClose
    case dictionaryOpen
    case dictionaryClose
    case keyword
    case endOfFile
}

package struct PdfToken {
    package let kind: PdfTokenKind
    package var integer: Int64 = 0
    package var real: Double = 0
    package var bytes: [UInt8]?
    package var text: String?
    package var end: Int = 0
}

/// Splits PDF syntax into tokens. Arithmetic and object construction are handled
/// by the parser.
package final class PdfLexer {
    private let data: [UInt8]
    private var position: Int

    package init(_ data: [UInt8], position: Int = 0) {
        self.data = data
        self.position = position
    }

    var pos: Int { position }

    package func reset(_ position: Int) { self.position = position }

    package func next() -> PdfToken {
        skipWhitespace()
        if position >= data.count {
            return PdfToken(kind: .endOfFile, end: position)
        }

        let value = data[position]
        switch value {
        case UInt8(ascii: "["):
            position += 1
            return simple(.arrayOpen)
        case UInt8(ascii: "]"):
            position += 1
            return simple(.arrayClose)
        case UInt8(ascii: "<"):
            if position + 1 < data.count, data[position + 1] == UInt8(ascii: "<") {
                position += 2
                return simple(.dictionaryOpen)
            }
            return readHexString()
        case UInt8(ascii: ">"):
            if position + 1 < data.count, data[position + 1] == UInt8(ascii: ">") {
                position += 2
                return simple(.dictionaryClose)
            }
            // .NET's lexer rejects a lone '>'. The Swift lexer is non-throwing,
            // so the byte is consumed as a keyword token: the parser then
            // rejects it, and the advanced position prevents any loop.
            position += 1
            return PdfToken(kind: .keyword, text: ">", end: position)
        case UInt8(ascii: "/"):
            return readName()
        case UInt8(ascii: "("):
            return readLiteralString()
        default:
            if value == UInt8(ascii: "+") || value == UInt8(ascii: "-") || value == UInt8(ascii: ".")
                || (value >= UInt8(ascii: "0") && value <= UInt8(ascii: "9")) {
                return readNumber()
            }
            return readKeyword()
        }
    }

    private func simple(_ kind: PdfTokenKind) -> PdfToken {
        PdfToken(kind: kind, end: position)
    }

    private func skipWhitespace() {
        while position < data.count {
            let value = data[position]
            if Self.isWhitespace(value) {
                position += 1
            } else if value == UInt8(ascii: "%") {
                while position < data.count, data[position] != 13, data[position] != 10 {
                    position += 1
                }
            } else {
                break
            }
        }
    }

    private func readNumber() -> PdfToken {
        let start = position
        var isReal = false
        while position < data.count {
            let value = data[position]
            if (value >= UInt8(ascii: "0") && value <= UInt8(ascii: "9"))
                || value == UInt8(ascii: "+") || value == UInt8(ascii: "-") {
                position += 1
            } else if value == UInt8(ascii: ".") {
                isReal = true
                position += 1
            } else {
                break
            }
        }

        let text = String(decoding: data[start..<position], as: UTF8.self)
        if !isReal, let integer = Int64(text) {
            return PdfToken(kind: .integer, integer: integer, end: position)
        }
        if let real = Double(text) {
            return PdfToken(kind: .real, real: real, end: position)
        }
        return PdfToken(kind: .keyword, text: text, end: position)
    }

    private func readKeyword() -> PdfToken {
        let start = position
        while position < data.count, !Self.isWhitespace(data[position]), !Self.isDelimiter(data[position]) {
            position += 1
        }
        if position == start { position += 1 }
        let text = String(decoding: data[start..<position], as: UTF8.self)
        return PdfToken(kind: .keyword, text: text, end: position)
    }

    private func readName() -> PdfToken {
        position += 1
        var builder: [UInt8] = []
        while position < data.count, !Self.isWhitespace(data[position]), !Self.isDelimiter(data[position]) {
            let value = data[position]
            if value == UInt8(ascii: "#"),
               position + 2 < data.count,
               let high = Self.hexValue(data[position + 1]),
               let low = Self.hexValue(data[position + 2]) {
                builder.append(UInt8((high << 4) | low))
                position += 3
            } else {
                builder.append(value)
                position += 1
            }
        }
        return PdfToken(kind: .name, text: String(decoding: builder, as: UTF8.self), end: position)
    }

    private func readHexString() -> PdfToken {
        position += 1
        var bytes: [UInt8] = []
        var high: Int? = nil
        while position < data.count {
            let value = data[position]
            position += 1
            if value == UInt8(ascii: ">") { break }
            if Self.isWhitespace(value) { continue }
            guard let nibble = Self.hexValue(value) else { break }
            if let existing = high {
                bytes.append(UInt8((existing << 4) | nibble))
                high = nil
            } else {
                high = nibble
            }
        }
        if let existing = high { bytes.append(UInt8(existing << 4)) }
        return PdfToken(kind: .string, bytes: bytes, end: position)
    }

    private func readLiteralString() -> PdfToken {
        position += 1
        var bytes: [UInt8] = []
        var depth = 1
        while position < data.count {
            let value = data[position]
            position += 1

            if value == UInt8(ascii: "\\") {
                if position >= data.count { break }
                let escaped = data[position]
                position += 1
                switch escaped {
                case UInt8(ascii: "n"): bytes.append(10)
                case UInt8(ascii: "r"): bytes.append(13)
                case UInt8(ascii: "t"): bytes.append(9)
                case UInt8(ascii: "b"): bytes.append(8)
                case UInt8(ascii: "f"): bytes.append(12)
                case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "\\"):
                    bytes.append(escaped)
                case UInt8(ascii: "0")...UInt8(ascii: "7"):
                    var octal = Int(escaped - UInt8(ascii: "0"))
                    var count = 0
                    while count < 2, position < data.count,
                          data[position] >= UInt8(ascii: "0"), data[position] <= UInt8(ascii: "7") {
                        octal = octal * 8 + Int(data[position] - UInt8(ascii: "0"))
                        position += 1
                        count += 1
                    }
                    bytes.append(UInt8(octal & 0xFF))
                case 13:
                    if position < data.count, data[position] == 10 { position += 1 }
                case 10:
                    break
                default:
                    bytes.append(escaped)
                }
            } else if value == UInt8(ascii: "(") {
                depth += 1
                bytes.append(value)
            } else if value == UInt8(ascii: ")") {
                depth -= 1
                if depth == 0 { break }
                bytes.append(value)
            } else {
                bytes.append(value)
            }
        }
        return PdfToken(kind: .string, bytes: bytes, end: position)
    }

    static func hexValue(_ value: UInt8) -> Int? {
        switch value {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return Int(value - UInt8(ascii: "0"))
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return Int(value - UInt8(ascii: "a")) + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return Int(value - UInt8(ascii: "A")) + 10
        default: return nil
        }
    }

    static func isWhitespace(_ value: UInt8) -> Bool {
        value == 0 || value == 9 || value == 10 || value == 12 || value == 13 || value == 32
    }

    static func isDelimiter(_ value: UInt8) -> Bool {
        switch value {
        case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "<"), UInt8(ascii: ">"),
             UInt8(ascii: "["), UInt8(ascii: "]"), UInt8(ascii: "{"), UInt8(ascii: "}"),
             UInt8(ascii: "/"), UInt8(ascii: "%"):
            return true
        default:
            return false
        }
    }
}

/// Recursive PDF object parser with lookahead for `N G R` references.
package final class PdfObjectParser {
    /// Maximum nesting of arrays and dictionaries; a hostile file with millions
    /// of `[` would otherwise overflow the stack.
    static let maxNestingDepth = 256

    private let lexer: PdfLexer
    private var lookahead: [PdfToken] = []
    private var depth = 0

    package init(_ lexer: PdfLexer) { self.lexer = lexer }

    package var pos: Int { lexer.pos }

    package func resetTo(_ position: Int) {
        lookahead.removeAll()
        lexer.reset(position)
    }

    package func parseValue() throws -> PdfValue {
        if depth >= Self.maxNestingDepth {
            throw RegletError.unsupported(
                "PDF arrays or dictionaries are nested deeper than \(Self.maxNestingDepth) levels.")
        }
        depth += 1
        defer { depth -= 1 }
        return try parseValueCore()
    }

    private func parseValueCore() throws -> PdfValue {
        let token = peek(0)
        switch token.kind {
        case .integer:
            if peek(1).kind == .integer, peek(2).kind == .keyword, peek(2).text == "R" {
                if token.integer < 0 || token.integer > Int64(Int32.max) {
                    throw RegletError.validation("Invalid PDF object number \(token.integer).")
                }
                _ = advance(); _ = advance(); _ = advance()
                return .reference(Int(token.integer))
            }
            _ = advance()
            return .integer(token.integer)
        case .real:
            _ = advance()
            return .real(token.real)
        case .string:
            _ = advance()
            return .string(token.bytes ?? [])
        case .name:
            _ = advance()
            return .name(token.text ?? "")
        case .arrayOpen:
            _ = advance()
            var items: [PdfValue] = []
            while peek(0).kind != .arrayClose {
                if peek(0).kind == .endOfFile {
                    throw RegletError.validation("PDF array is not closed.")
                }
                items.append(try parseValue())
            }
            _ = advance()
            return .array(items)
        case .dictionaryOpen:
            _ = advance()
            var entries: [String: PdfValue] = [:]
            while peek(0).kind != .dictionaryClose {
                if peek(0).kind == .endOfFile {
                    throw RegletError.validation("PDF dictionary is not closed.")
                }
                guard case let .name(key) = try parseValue() else {
                    throw RegletError.validation("PDF dictionary key must be a name.")
                }
                entries[key] = try parseValue()
            }
            _ = advance()
            return .dictionary(PdfDictionary(entries))
        case .keyword where token.text == "true":
            _ = advance()
            return .boolean(true)
        case .keyword where token.text == "false":
            _ = advance()
            return .boolean(false)
        case .keyword where token.text == "null":
            _ = advance()
            return .null
        default:
            throw RegletError.validation(
                "Unexpected PDF token '\(token.text ?? "\(token.kind)")'.")
        }
    }

    package func peek(_ index: Int) -> PdfToken {
        while lookahead.count <= index {
            lookahead.append(lexer.next())
        }
        return lookahead[index]
    }

    @discardableResult package func advance() -> PdfToken {
        let token = peek(0)
        lookahead.removeFirst()
        return token
    }
}

/// Decodes PDF text strings (ISO 32000-1, 7.9.2.2): UTF-16BE with byte order
/// mark, UTF-8 with byte order mark, otherwise PDFDocEncoding.
package enum PdfTextString {
    private static let highTable: [Character] = Array(
        "•†‡…—–ƒ⁄‹›−‰„“”‘" + "’‚™ﬁﬂŁŒŠŸŽıłœšž�€")
    private static let lowTable: [Character] = Array("˘ˇˆ˙˝˛˚˜")

    /// The bytes `PdfTokenWriter.writeLiteralString(_:)` writes for a text string.
    static func encode(_ text: String) -> [UInt8] {
        if text.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value <= 0x7E }) {
            return Array(text.utf8)
        }
        var bytes: [UInt8] = [0xFE, 0xFF]
        bytes.append(contentsOf: utf16BE(text))
        return bytes
    }

    package static func decode(_ bytes: [UInt8]) -> String {
        if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
            let length = (bytes.count - 2) & ~1
            return decodeUTF16BE(Array(bytes[2..<(2 + length)]))
        }
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            return String(decoding: bytes[3...], as: UTF8.self)
        }
        var scalars = String.UnicodeScalarView()
        for value in bytes {
            if value >= 0x18, value <= 0x1F {
                scalars.append(contentsOf: String(lowTable[Int(value) - 0x18]).unicodeScalars)
            } else if value >= 0x80, value <= 0xA0 {
                scalars.append(contentsOf: String(highTable[Int(value) - 0x80]).unicodeScalars)
            } else {
                scalars.append(UnicodeScalar(value))
            }
        }
        return String(scalars)
    }

    /// A URI as 7-bit ASCII (ISO 32000-1, 12.6.4.7): non-ASCII characters are
    /// percent-encoded as UTF-8.
    static func toAsciiUri(_ target: String) -> String {
        let target = canonicalUri(target)
        var result = ""
        for value in Array(target.utf8) {
            // .NET's Uri.AbsoluteUri escapes these too (as Reglet for Java).
            if value > 32, value < 127, !"\"<>^`{|}".utf8.contains(value) {
                result.append(Character(UnicodeScalar(value)))
            } else {
                result += "%" + String(format: "%02X", value)
            }
        }
        return result
    }

    /// What .NET's Uri.AbsoluteUri makes of a hierarchical URI: scheme and host in lower case, an IDN host as punycode,
    /// and "/" for an empty path; a mailto address gets its host in lower case.
    static func canonicalUri(_ target: String) -> String {
        if let separator = target.range(of: "://"),
           let first = target.first, first.isASCII, first.isLetter,
           target[..<separator.lowerBound].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) }) {
            let scheme = target[..<separator.lowerBound].lowercased()
            let afterScheme = target[separator.upperBound...]
            let authorityEnd = afterScheme.firstIndex { "/?#".contains($0) } ?? afterScheme.endIndex
            let authority = afterScheme[..<authorityEnd]
            guard !authority.isEmpty else { return target }
            var rest = String(afterScheme[authorityEnd...])
            let at = authority.lastIndex(of: "@")
            let user = at.map { String(authority[...$0]) } ?? ""
            let hostPort = at.map { authority[authority.index(after: $0)...] } ?? authority
            var hostEnd = hostPort.endIndex
            if hostPort.hasPrefix("[") {
                hostEnd = hostPort.firstIndex(of: "]").map { hostPort.index(after: $0) } ?? hostPort.endIndex
            } else if let colon = hostPort.lastIndex(of: ":") {
                hostEnd = colon
            }
            let host = hostPort[..<hostEnd].split(separator: ".", omittingEmptySubsequences: false)
                .map { idnLabel(String($0)) }.joined(separator: ".")
            if rest.isEmpty || rest.hasPrefix("?") || rest.hasPrefix("#") { rest = "/" + rest }
            return scheme + "://" + user + host + hostPort[hostEnd...] + rest
        }
        if target.lowercased().hasPrefix("mailto:"), let at = target.firstIndex(of: "@"), target.lastIndex(of: "@") == at {
            let query = target.firstIndex(of: "?") ?? target.endIndex
            if at < query {
                let start = target.index(target.startIndex, offsetBy: 7)
                return "mailto:" + target[start..<at] + target[at..<query].lowercased() + target[query...]
            }
        }
        return target
    }

    /// A host label in lower case, as punycode (RFC 3492) when it is not ASCII.
    /// shortcut: lower case only, not the whole IDNA mapping; enough for the names documents link to.
    static func idnLabel(_ label: String) -> String {
        let lower = label.lowercased()
        guard !lower.unicodeScalars.allSatisfy(\.isASCII) else { return lower }
        let input = lower.unicodeScalars.map { Int($0.value) }
        var output = input.filter { $0 < 0x80 }.map { Character(UnicodeScalar(UInt8($0))) }
        let basic = output.count
        var handled = basic
        if basic > 0 { output.append("-") }
        let (base, tMin, tMax, skew, damp) = (36, 1, 26, 38, 700)
        func digit(_ value: Int) -> Character {
            Character(UnicodeScalar(UInt8(value < 26 ? value + 97 : value + 22)))
        }
        func adapt(_ delta: Int, _ count: Int, _ first: Bool) -> Int {
            var delta = first ? delta / damp : delta / 2
            delta += delta / count
            var k = 0
            while delta > ((base - tMin) * tMax) / 2 {
                delta /= base - tMin
                k += base
            }
            return k + (base - tMin + 1) * delta / (delta + skew)
        }
        var (n, delta, bias) = (0x80, 0, 72)
        while handled < input.count {
            let m = input.filter { $0 >= n }.min()!
            delta += (m - n) * (handled + 1)
            n = m
            for code in input {
                if code < n { delta += 1 }
                if code == n {
                    var q = delta
                    var k = base
                    while true {
                        let t = k <= bias ? tMin : k >= bias + tMax ? tMax : k - bias
                        if q < t { break }
                        output.append(digit(t + (q - t) % (base - t)))
                        q = (q - t) / (base - t)
                        k += base
                    }
                    output.append(digit(q))
                    bias = adapt(delta, handled + 1, handled == basic)
                    delta = 0
                    handled += 1
                }
            }
            delta += 1
            n += 1
        }
        return "xn--" + String(output)
    }

    static func utf16BE(_ text: String) -> [UInt8] {
        var bytes: [UInt8] = []
        for unit in text.utf16 {
            bytes.append(UInt8(unit >> 8))
            bytes.append(UInt8(unit & 0xFF))
        }
        return bytes
    }

    static func decodeUTF16BE(_ bytes: [UInt8]) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var index = 0
        while index + 1 < bytes.count {
            units.append(UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1]))
            index += 2
        }
        return String(decoding: units, as: UTF16.self)
    }
}
