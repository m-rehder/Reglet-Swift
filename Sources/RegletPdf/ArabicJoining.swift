import Foundation
import RegletCore

/// Unicode joining types and Arabic script for the contextual forms (phase P, P03).
/// Covered is the Arabic basic block (U+0600–U+06FF) as well as ZWJ/ZWNJ and the
/// combining marks; extended Arabic blocks are treated as non-joining.
enum ArabicJoining {
    /// Joining type of a character (U non-joining, R right, L left, D dual, C causing, T transparent).
    enum JoiningType {
        case u, r, l, d, c, t
    }

    /// Contextual form of an Arabic letter.
    enum ContextForm {
        /// No Arabic letter (no substitution).
        case none
        case isolated
        case initial
        case medial
        case final
    }

    static let zeroWidthJoiner = 0x200D
    static let zeroWidthNonJoiner = 0x200C

    /// True if the code point belongs to the Arabic script (basic block).
    static func isArabicScript(_ codePoint: Int) -> Bool {
        (0x0600...0x06FF).contains(codePoint) || (0x0750...0x077F).contains(codePoint)
    }

    /// Joining type of a code point.
    static func joiningType(_ codePoint: Int) -> JoiningType {
        if codePoint == zeroWidthJoiner || codePoint == 0x0640 {
            return .c
        }
        if codePoint == zeroWidthNonJoiner {
            return .u
        }

        // Combining marks are transparent (skipped during joining).
        if let scalar = UnicodeScalar(codePoint), isMark(scalar) {
            return .t
        }

        if codePoint < 0x0600 || codePoint > 0x06FF {
            return .u
        }

        return arabicJoiningType(codePoint)
    }

    /// The Arabic-block joining table (U+0600–U+06FF).
    private static func arabicJoiningType(_ codePoint: Int) -> JoiningType {
        switch codePoint {
        case 0x0620: return .d
        case 0x0621: return .u // HAMZA does not connect
        case 0x0622, 0x0623, 0x0624, 0x0625: return .r
        case 0x0626: return .d
        case 0x0627: return .r // ALEF
        case 0x0628: return .d
        case 0x0629: return .r // TEH MARBUTA
        case 0x062A...0x062E: return .d
        case 0x062F...0x0632: return .r // DAL, THAL, REH, ZAIN
        case 0x0633...0x063A: return .d
        case 0x0641...0x0647: return .d
        case 0x0648: return .r // WAW
        case 0x0649, 0x064A: return .d
        case 0x066E...0x066F: return .d
        case 0x0671, 0x0672, 0x0673: return .r
        case 0x0674: return .u
        case 0x0675...0x0677: return .r
        case 0x0678...0x0687: return .d
        case 0x0688...0x0699: return .r
        case 0x069A...0x06BF: return .d
        case 0x06C0: return .r
        case 0x06C1, 0x06C2: return .d
        case 0x06C3: return .r
        case 0x06C4...0x06CB: return .r
        case 0x06CC: return .d
        case 0x06CD: return .r
        case 0x06CE: return .d
        case 0x06CF: return .r
        case 0x06D0, 0x06D1: return .d
        case 0x06D2, 0x06D3: return .r
        case 0x06D5: return .r
        case 0x06D6...0x06DC: return .t
        case 0x06DF...0x06E4: return .t
        case 0x06E7, 0x06E8: return .t
        case 0x06EA...0x06ED: return .t
        case 0x06EE, 0x06EF: return .r
        case 0x06FA...0x06FC: return .d
        case 0x06FF: return .d
        default: return .u
        }
    }

    /// Whether a scalar is a non-spacing/enclosing mark or format character
    /// (`UnicodeCategory` in .NET: NSM, EnclosingMark, Format).
    private static func isMark(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format:
            return true
        default:
            return false
        }
    }

    /// Computes the contextual form per character according to the joining
    /// algorithm. Letters without a connection get `isolated`.
    static func resolveForms(_ codePoints: [Int]) -> [ContextForm] {
        var forms = [ContextForm](repeating: .none, count: codePoints.count)
        for index in 0..<codePoints.count {
            let type = joiningType(codePoints[index])
            if type != .d && type != .r {
                forms[index] = .none
                continue
            }

            let previous = previousJoining(codePoints, index)
            let next = nextJoining(codePoints, index)

            let joinsPrevious = (type == .d || type == .r)
                && (previous == .d || previous == .l || previous == .c)
            let joinsNext = (type == .d || type == .l)
                && (next == .d || next == .r || next == .c)

            switch (joinsPrevious, joinsNext) {
            case (true, true): forms[index] = .medial
            case (true, false): forms[index] = .final
            case (false, true): forms[index] = .initial
            default: forms[index] = .isolated
            }
        }
        return forms
    }

    private static func previousJoining(_ codePoints: [Int], _ index: Int) -> JoiningType {
        var i = index - 1
        while i >= 0 {
            let type = joiningType(codePoints[i])
            if type != .t { return type }
            i -= 1
        }
        return .u
    }

    private static func nextJoining(_ codePoints: [Int], _ index: Int) -> JoiningType {
        var i = index + 1
        while i < codePoints.count {
            let type = joiningType(codePoints[i])
            if type != .t { return type }
            i += 1
        }
        return .u
    }
}
