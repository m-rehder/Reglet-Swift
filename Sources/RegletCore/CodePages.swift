import Foundation

/// Windows character sets (LOGFONT, RTF `\fcharset`) to code pages; 0 for none (symbol and default).
package enum Charsets {
    package static func codePage(_ charset: Int) -> Int {
        switch charset {
        case 0: return 1252
        case 77: return 10000
        case 128: return 932
        case 129: return 949
        case 130: return 1361
        case 134: return 936
        case 136: return 950
        case 161: return 1253
        case 162: return 1254
        case 163: return 1258
        case 177: return 1255
        case 178: return 1256
        case 186: return 1257
        case 204: return 1251
        case 222: return 874
        case 238: return 1250
        case 254: return 437
        case 255: return 850
        default: return 0
        }
    }
}

/// Decodes the bytes of a Windows code page into UTF-16 units, as .NET's `CodePagesEncodingProvider` does (shared by
/// the RTF reader and the metafile translation).
package enum CodePageDecoder {
    case utf8
    case unicode
    case windows1252
    case table([UInt16])
    case system(String.Encoding)

    /// The decoder of a code page; nil when the platform does not know it.
    package static func make(_ codePage: Int) -> CodePageDecoder? {
        switch codePage {
        case 65001: return .utf8
        case 1200: return .unicode
        case 1252: return .windows1252
        default:
            #if !canImport(Darwin)
            if let table = LinuxCodePages.table(codePage) { return .table(table) }
            #endif
            return systemEncoding(codePage).map { .system($0) }
        }
    }

    package func decode(_ bytes: [UInt8]) -> [UInt16] {
        switch self {
        case .utf8:
            return Array(String(decoding: bytes, as: UTF8.self).utf16)
        case .unicode:
            var units: [UInt16] = []
            units.reserveCapacity(bytes.count / 2)
            var i = 0
            while i + 1 < bytes.count {
                units.append(UInt16(bytes[i + 1]) << 8 | UInt16(bytes[i]))
                i += 2
            }
            if i < bytes.count { units.append(0xFFFD) }
            return units
        case .windows1252:
            return Windows1252.decode(bytes)
        case let .table(high):
            return bytes.map { $0 < 0x80 ? UInt16($0) : high[Int($0) - 0x80] }
        case let .system(encoding):
            if let text = String(bytes: bytes, encoding: encoding) { return Array(text.utf16) }
            // A byte the code page does not define: decode what it can, one or two bytes at a time.
            var units: [UInt16] = []
            var i = 0
            while i < bytes.count {
                if let one = String(bytes: bytes[i...i], encoding: encoding) {
                    units.append(contentsOf: one.utf16)
                    i += 1
                } else if i + 1 < bytes.count, let two = String(bytes: bytes[i...i + 1], encoding: encoding) {
                    units.append(contentsOf: two.utf16)
                    i += 2
                } else {
                    units.append(0xFFFD)
                    i += 1
                }
            }
            return units
        }
    }

    private static func systemEncoding(_ codePage: Int) -> String.Encoding? {
        guard (1...0xFFFF).contains(codePage) else { return nil }
        #if canImport(Darwin)
        // Apple's table of Windows code pages (as .NET's CodePagesEncodingProvider).
        let encoding = CFStringConvertWindowsCodepageToEncoding(UInt32(codePage))
        guard encoding != kCFStringEncodingInvalidId, CFStringIsEncodingAvailable(encoding) else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
        #else
        // shortcut: on Linux the single-byte pages 1250, 1251, 1253, 1254 and Mac Roman come from LinuxCodePages,
        // Shift-JIS from Foundation where it decodes it (not Swift 6.0); other code pages are unknown (RTF reads them
        // as Windows-1252 with a warning). Add tables (or ICU) when text in other code pages is read on Linux.
        guard codePage == 932, String(bytes: [0x82, 0xA0], encoding: .shiftJIS) == "\u{3042}" else { return nil }
        return .shiftJIS
        #endif
    }
}
