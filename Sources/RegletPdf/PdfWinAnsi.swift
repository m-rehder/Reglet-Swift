/// Encodes text for the PDF default fonts in the WinAnsi character set (CP1252).
/// Characters outside WinAnsi are replaced with `?`.
enum PdfWinAnsi {
    private static let specials: [Character: UInt8] = [
        "\u{20AC}": 0x80, "\u{201A}": 0x82, "\u{0192}": 0x83, "\u{201E}": 0x84,
        "\u{2026}": 0x85, "\u{2020}": 0x86, "\u{2021}": 0x87, "\u{02C6}": 0x88,
        "\u{2030}": 0x89, "\u{0160}": 0x8A, "\u{2039}": 0x8B, "\u{0152}": 0x8C,
        "\u{017D}": 0x8E, "\u{2018}": 0x91, "\u{2019}": 0x92, "\u{201C}": 0x93,
        "\u{201D}": 0x94, "\u{2022}": 0x95, "\u{2013}": 0x96, "\u{2014}": 0x97,
        "\u{02DC}": 0x98, "\u{2122}": 0x99, "\u{0161}": 0x9A, "\u{203A}": 0x9B,
        "\u{0153}": 0x9C, "\u{017E}": 0x9E, "\u{0178}": 0x9F,
    ]

    static func encode(_ text: String) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf16.count)
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value <= 0x7F {
                bytes.append(UInt8(value))
            } else if value >= 0xA0, value <= 0xFF {
                bytes.append(UInt8(value))
            } else if let mapped = specials[Character(scalar)] {
                bytes.append(mapped)
            } else {
                // One "?" per UTF-16 unit, as .NET: a character outside the BMP gives two.
                bytes.append(contentsOf: repeatElement(UInt8(ascii: "?"), count: scalar.utf16.count))
            }
        }
        return bytes
    }

    static func canEncode(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            let value = scalar.value
            return value <= 0x7F
                || (value >= 0xA0 && value <= 0xFF)
                || specials[Character(scalar)] != nil
        }
    }

    /// Decodes WinAnsi bytes back to characters (for the PDF reader).
    static func decode(_ bytes: [UInt8]) -> String {
        var scalars = String.UnicodeScalarView()
        for value in bytes {
            scalars.append(UnicodeScalar(Self.decodeTable[Int(value)])!)
        }
        return String(scalars)
    }

    private static let decodeTable: [UInt32] = buildDecodeTable()

    private static func buildDecodeTable() -> [UInt32] {
        var table = (0..<256).map { UInt32($0) }
        for index in 0x80...0x9F { table[index] = 0xFFFD }
        for (character, value) in specials {
            table[Int(value)] = character.unicodeScalars.first!.value
        }
        return table
    }
}
