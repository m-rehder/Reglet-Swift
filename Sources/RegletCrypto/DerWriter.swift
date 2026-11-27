import Foundation

/// Builds DER for the CMS and time-stamp structures of a signature (the counterpart of `DerNode`).
package enum DerWriter {
    package static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + length(content.count) + content
    }

    package static func sequence(_ elements: [[UInt8]]) -> [UInt8] { tlv(0x30, elements.flatMap { $0 }) }

    /// A SET OF with its elements in DER order (sorted by their encoding).
    package static func setOf(_ elements: [[UInt8]]) -> [UInt8] {
        tlv(0x31, elements.sorted { $0.lexicographicallyPrecedes($1) }.flatMap { $0 })
    }

    package static func integer(_ value: Int64) -> [UInt8] {
        var bytes: [UInt8] = []
        var remaining = value
        bytes.append(UInt8(truncatingIfNeeded: remaining))
        remaining >>= 8
        while remaining != 0 && remaining != -1 {
            bytes.append(UInt8(truncatingIfNeeded: remaining))
            remaining >>= 8
        }
        bytes.reverse()
        if bytes[0] & 0x80 != 0 { bytes.insert(value >= 0 ? 0x00 : 0xFF, at: 0) }
        return tlv(0x02, bytes)
    }

    /// A non-negative INTEGER from big-endian bytes.
    package static func unsignedInteger(_ bytes: [UInt8]) -> [UInt8] {
        var value = bytes
        while value.count > 1, value[0] == 0 { value.removeFirst() }
        if value.isEmpty { value = [0] }
        if value[0] & 0x80 != 0 { value.insert(0, at: 0) }
        return tlv(0x02, value)
    }

    package static func oid(_ dotted: String) -> [UInt8] {
        let parts = dotted.split(separator: ".").compactMap { UInt64($0) }
        precondition(parts.count >= 2, "an object identifier needs at least two parts")
        var content: [UInt8] = [UInt8(parts[0] * 40 + parts[1])]
        for var value in parts.dropFirst(2) {
            var group: [UInt8] = [UInt8(value & 0x7F)]
            value >>= 7
            while value > 0 { group.insert(UInt8(value & 0x7F) | 0x80, at: 0); value >>= 7 }
            content += group
        }
        return tlv(0x06, content)
    }

    package static func octetString(_ data: [UInt8]) -> [UInt8] { tlv(0x04, data) }
    package static let null: [UInt8] = [0x05, 0x00]

    package static func utcTime(_ date: Date) -> [UInt8] {
        tlv(0x17, Array(format(date, "yyMMddHHmmss").utf8) + [UInt8(ascii: "Z")])
    }

    package static func generalizedTime(_ date: Date) -> [UInt8] {
        tlv(0x18, Array(format(date, "yyyyMMddHHmmss").utf8) + [UInt8(ascii: "Z")])
    }

    package static func context(_ number: Int, constructed: Bool, _ content: [UInt8]) -> [UInt8] {
        tlv(UInt8(0x80 | (constructed ? 0x20 : 0) | number), content)
    }

    /// The content octets of an encoded element (without tag and length).
    package static func contentOf(_ encoded: [UInt8]) -> [UInt8] {
        guard encoded.count >= 2 else { return [] }
        let first = encoded[1]
        if first < 0x80 { return Array(encoded[2...]) }
        return Array(encoded[(2 + Int(first & 0x7F))...])
    }

    private static func length(_ length: Int) -> [UInt8] {
        if length < 0x80 { return [UInt8(length)] }
        var bytes: [UInt8] = []
        var remaining = length
        while remaining > 0 { bytes.insert(UInt8(remaining & 0xFF), at: 0); remaining >>= 8 }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    private static func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
