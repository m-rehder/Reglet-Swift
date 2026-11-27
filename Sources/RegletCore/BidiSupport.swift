import Foundation

/// Unicode bidi class (UAX #9). The numeric values correspond to the generated table.
package enum BidiClass: UInt8 {
    case l = 0
    case r = 1
    case al = 2
    case en = 3
    case es = 4
    case et = 5
    case an = 6
    case cs = 7
    case nsm = 8
    case bn = 9
    case b = 10
    case s = 11
    case ws = 12
    case on = 13
    case lre = 14
    case rle = 15
    case lro = 16
    case rlo = 17
    case pdf = 18
    case lri = 19
    case rli = 20
    case fsi = 21
    case pdi = 22
}

/// Access to the generated Unicode bidi data (classes and bracket pairs).
package enum BidiData {
    /// Bidi class of a code point (default L).
    package static func bidiClass(_ codePoint: Int) -> BidiClass {
        guard codePoint >= 0 else { return .l }
        var low = 0
        var high = ranges.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let range = ranges[mid]
            if codePoint < range.start {
                high = mid - 1
            } else if codePoint > range.end {
                low = mid + 1
            } else {
                return BidiClass(rawValue: range.value) ?? .l
            }
        }
        return .l
    }

    /// Bracket pair (UAX #9 N0).
    package static func bracket(_ codePoint: Int) -> (paired: Int, isOpen: Bool)? {
        var low = 0
        var high = brackets.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let bracket = brackets[mid]
            if codePoint < bracket.code {
                high = mid - 1
            } else if codePoint > bracket.code {
                low = mid + 1
            } else {
                return (bracket.paired, bracket.isOpen)
            }
        }
        return nil
    }

    struct Range { let start: Int; let end: Int; let value: UInt8 }
    struct Bracket { let code: Int; let paired: Int; let isOpen: Bool }
}
