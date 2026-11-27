import Foundation

/// A malformed signature structure (DER/BER, CMS, certificate).
package struct SignatureFormatError: Error, CustomStringConvertible {
    package let message: String
    package init(_ message: String) { self.message = message }
    package var description: String { message }
}

/// A minimal BER/DER reader for CMS and X.509 structures. Definite lengths and the indefinite length
/// of BER are read; tags above 30 are not.
package struct DerNode {
    private static let maxDepth = 32
    package let buffer: [UInt8]
    package let start: Int
    package let contentStart: Int
    package let contentEnd: Int
    package let end: Int

    package var tag: UInt8 { buffer[start] }
    package var isConstructed: Bool { tag & 0x20 != 0 }
    package var content: ArraySlice<UInt8> { buffer[contentStart..<contentEnd] }
    /// The whole encoding (tag, length, content).
    package var raw: [UInt8] { Array(buffer[start..<end]) }

    package static func parse(_ buffer: [UInt8], _ offset: Int = 0, _ limit: Int? = nil) throws -> DerNode {
        try parse(buffer, offset, limit ?? buffer.count, 0)
    }

    package func children() throws -> [DerNode] {
        var result: [DerNode] = []
        var position = contentStart
        while position < contentEnd {
            let child = try Self.parse(buffer, position, contentEnd, 1)
            result.append(child)
            position = child.end
        }
        return result
    }

    package func octetValue() throws -> [UInt8] { try octetValue(depth: 0) }

    private func octetValue(depth: Int) throws -> [UInt8] {
        if !isConstructed { return Array(content) }
        // Each level recurses; without a limit a deeply nested signature overflows the stack and ends the process.
        guard depth <= Self.maxDepth else { throw SignatureFormatError("the structure is nested too deeply.") }
        return try children().flatMap { try $0.octetValue(depth: depth + 1) }
    }

    package var oid: String {
        let c = Array(content)
        guard tag == 0x06, !c.isEmpty else { return "" }
        var parts = ["\(c[0] / 40)", "\(c[0] % 40)"]
        var value: UInt64 = 0
        for byte in c.dropFirst() {
            if value > UInt64.max >> 8 { return "" }
            value = value << 7 | UInt64(byte & 0x7F)
            if byte & 0x80 == 0 { parts.append(String(value)); value = 0 }
        }
        return parts.joined(separator: ".")
    }

    /// A small INTEGER (version, salt length).
    package var integerValue: Int64 {
        var value: Int64 = 0
        for byte in content.prefix(8) { value = value << 8 | Int64(byte) }
        return value
    }

    /// The bytes of an INTEGER without sign padding.
    package var unsignedInteger: [UInt8] {
        var c = Array(content)
        while c.count > 1, c[0] == 0 { c.removeFirst() }
        return c
    }

    /// The time of a UTCTime or GeneralizedTime, nil for anything else.
    package var timeValue: Date? {
        guard let text = String(bytes: content, encoding: .ascii), text.hasSuffix("Z") else { return nil }
        var digits = Array(text.dropLast())
        var year: Int
        if tag == 0x17 {
            guard digits.count == 10 || digits.count == 12, let yy = Int(String(digits[0..<2])) else { return nil }
            year = yy < 50 ? 2000 + yy : 1900 + yy
            digits.removeFirst(2)
        } else if tag == 0x18 {
            guard digits.count >= 14, let yyyy = Int(String(digits[0..<4])) else { return nil }
            year = yyyy
            digits.removeFirst(4)
        } else { return nil }
        func part(_ i: Int) -> Int? { i + 2 <= digits.count ? Int(String(digits[i..<i + 2])) : nil }
        guard let month = part(0), let day = part(2), let hour = part(4), let minute = part(6) else { return nil }
        let second = part(8) ?? 0
        var components = DateComponents()
        components.year = year; components.month = month; components.day = day
        components.hour = hour; components.minute = minute; components.second = second
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 61 else { return nil }
        return calendar.date(from: components)
    }

    private static func parse(_ buffer: [UInt8], _ offset: Int, _ limit: Int, _ depth: Int) throws -> DerNode {
        guard depth <= maxDepth else { throw SignatureFormatError("the structure is nested too deeply.") }
        guard offset + 2 <= limit else { throw SignatureFormatError("the structure ends unexpectedly.") }
        guard buffer[offset] & 0x1F != 0x1F else { throw SignatureFormatError("a long tag form is not supported.") }
        var position = offset + 1
        let first = Int(buffer[position]); position += 1
        if first == 0x80 {
            guard buffer[offset] & 0x20 != 0 else {
                throw SignatureFormatError("an indefinite length on a primitive element.")
            }
            let contentStart = position
            while true {
                guard position + 2 <= limit else { throw SignatureFormatError("an indefinite length is not closed.") }
                if buffer[position] == 0 && buffer[position + 1] == 0 {
                    return DerNode(buffer: buffer, start: offset, contentStart: contentStart,
                                   contentEnd: position, end: position + 2)
                }
                position = try parse(buffer, position, limit, depth + 1).end
            }
        }
        var length = first
        if first & 0x80 != 0 {
            let count = first & 0x7F
            guard count >= 1, count <= 4, position + count <= limit else {
                throw SignatureFormatError("an invalid length.")
            }
            length = 0
            for _ in 0..<count { length = length << 8 | Int(buffer[position]); position += 1 }
        }
        guard length <= limit - position else { throw SignatureFormatError("an element is longer than its container.") }
        return DerNode(buffer: buffer, start: offset, contentStart: position,
                       contentEnd: position + length, end: position + length)
    }
}
