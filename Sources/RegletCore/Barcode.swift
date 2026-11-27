import Foundation

/// The symbology of a barcode created with `Barcode` (ADR-0023).
public enum BarcodeSymbology: Int, Sendable {
    /// Code 128 (ISO/IEC 15417), character codes 0-127.
    case code128
    /// EAN-13: 12 digits plus check digit (the check digit may be omitted).
    case ean13
    /// EAN-8: 7 digits plus check digit (the check digit may be omitted).
    case ean8
    /// QR code (ISO/IEC 18004): any text, versions 1-40, square.
    case qrCode
}

/// Creates barcodes as vector shapes (ADR-0023): a `DrawingShape` of kind freeform whose path is the
/// dark modules. The shape is transparent around the code; put it on a light surface.
public enum Barcode {
    static let code128Patterns: [String] = [
        "212222", "222122", "222221", "121223", "121322", "131222", "122213", "122312", "132212", "221213",
        "221312", "231212", "112232", "122132", "122231", "113222", "123122", "123221", "223211", "221132",
        "221231", "213212", "223112", "312131", "311222", "321122", "321221", "312212", "322112", "322211",
        "212123", "212321", "232121", "111323", "131123", "131321", "112313", "132113", "132311", "211313",
        "231113", "231311", "112133", "112331", "132131", "113123", "113321", "133121", "313121", "211331",
        "231131", "213113", "213311", "213131", "311123", "311321", "331121", "312113", "312311", "332111",
        "314111", "221411", "431111", "111224", "111422", "121124", "121421", "141122", "141221", "112214",
        "112412", "122114", "122411", "142112", "142211", "241211", "221114", "413111", "241112", "134111",
        "111242", "121142", "121241", "114212", "124112", "124211", "411212", "421112", "421211", "212141",
        "214121", "412121", "111143", "111341", "131141", "114113", "114311", "411113", "411311", "113141",
        "114131", "311141", "411131", "211412", "211214", "211232", "2331112",
    ]

    static let eanL: [String] = [
        "0001101", "0011001", "0010011", "0111101", "0100011", "0110001", "0101111", "0111011", "0110111", "0001011",
    ]

    static let eanG: [String] = [
        "0100111", "0110011", "0011011", "0100001", "0011101", "0111001", "0000101", "0010001", "0001001", "0010111",
    ]

    static let eanParity: [String] = [
        "LLLLLL", "LLGLGG", "LLGGLG", "LLGGGL", "LGLLGG", "LGGLLG", "LGGGLL", "LGLGLG", "LGLGGL", "LGGLGL",
    ]

    /// Creates a barcode shape.
    /// - Parameters:
    ///   - content: The content (EAN: digits only).
    ///   - moduleWidth: The width of the narrowest bar; 0.33 mm when nil.
    ///   - height: The height of the bars; 15 mm when nil; ignored by a QR code, which is square.
    ///   - color: The color of the bars; black when nil.
    ///   - quietZoneModules: The empty width around the code in modules; 10 left and right for a 1D
    ///     code (no margin above and below), 4 on all sides for a QR code, when nil.
    ///   - errorCorrection: The error correction level of a QR code; ignored by the other symbologies.
    /// - Returns: A shape whose alt text is the content.
    /// - Throws: `RegletError.invalidArgument` if the content cannot be encoded in the
    ///   symbology or a size is not positive.
    public static func create(
        _ symbology: BarcodeSymbology, _ content: String, moduleWidth: Length? = nil, height: Length? = nil,
        color: Color? = nil, quietZoneModules: Int? = nil, errorCorrection: QrErrorCorrection = .medium
    ) throws -> DrawingShape {
        let module = try moduleWidth ?? Length(millimeters: 0.33)
        let barHeight = try height ?? Length(millimeters: 15)
        let quiet = quietZoneModules ?? (symbology == .qrCode ? 4 : 10)
        guard module.points > 0, barHeight.points > 0, quiet >= 0 else {
            throw RegletError.invalidArgument("Sizes must be positive.")
        }

        if symbology == .qrCode {
            guard !content.isEmpty else {
                throw RegletError.invalidArgument("A QR code needs content and a known error correction level.")
            }
            return try shape(try QrEncoder.encode(content, errorCorrection), module, module, quiet, color, content, quietVertical: true)
        }

        let modules: [Bool]
        switch symbology {
        case .code128: modules = try encodeCode128(content)
        case .ean13: modules = try encodeEan(content, 13)
        case .ean8: modules = try encodeEan(content, 8)
        case .qrCode: fatalError("handled above")
        }

        // A 1D code is one row; its quiet zone is only on the sides.
        return try shape([modules], module, barHeight, quiet, color, content, quietVertical: false)
    }

    // Dark runs of every row become rectangles of one path (one fill, so no seams between rows).
    private static func shape(
        _ rows: [[Bool]], _ module: Length, _ rowHeight: Length, _ quiet: Int, _ color: Color?, _ content: String,
        quietVertical: Bool
    ) throws -> DrawingShape {
        let width = rows[0].count
        var path: [ShapePathStep] = []
        let top = quietVertical ? Double(quiet) * module.points : 0
        for r in 0..<rows.count {
            let y0 = try Length(points: top + Double(r) * rowHeight.points)
            let y1 = try Length(points: top + Double(r + 1) * rowHeight.points)
            var i = 0
            while i < width {
                if !rows[r][i] {
                    i += 1
                    continue
                }
                let start = i
                while i < width && rows[r][i] { i += 1 }
                let x0 = try Length(points: Double(quiet + start) * module.points)
                let x1 = try Length(points: Double(quiet + i) * module.points)
                path.append(ShapePathStep(.moveTo, x: x0, y: y0))
                path.append(ShapePathStep(.lineTo, x: x1, y: y0))
                path.append(ShapePathStep(.lineTo, x: x1, y: y1))
                path.append(ShapePathStep(.lineTo, x: x0, y: y1))
                path.append(ShapePathStep(.close, x: .zero, y: .zero))
            }
        }

        let height = try Length(points: 2 * top + Double(rows.count) * rowHeight.points)
        return try DrawingShape(
            .freeform, width: try Length(points: Double(width + 2 * quiet) * module.points), height: height,
            path: path, fill: color ?? .black, altText: content)
    }

    /// The check digit of an EAN-13 or EAN-8 number without its check digit.
    /// - Parameter digits: The digits (7 or 12).
    /// - Throws: `RegletError.invalidArgument` if the text is not 7 or 12 digits.
    public static func eanCheckDigit(_ digits: String) throws -> Int {
        let values = Array(digits.utf8)
        guard values.count == 7 || values.count == 12, values.allSatisfy({ $0 >= 48 && $0 <= 57 }) else {
            throw RegletError.invalidArgument("Expected 7 or 12 digits.")
        }
        var sum = 0
        for i in 0..<values.count {
            // The digit next to the check digit weighs 3, then 1, 3, 1 ...
            sum += Int(values[values.count - 1 - i] - 48) * (i % 2 == 0 ? 3 : 1)
        }
        return (10 - sum % 10) % 10
    }

    /// The Code 128 symbol values of the content, including start, check and stop (for tests).
    static func code128Values(_ content: String) throws -> [Int] {
        let chars = content.unicodeScalars.map { Int($0.value) }
        guard !chars.isEmpty, chars.allSatisfy({ $0 <= 127 }) else {
            throw RegletError.invalidArgument("Code 128 needs at least one character with code 0-127.")
        }

        var values: [Int] = []
        var set: Character = "\0"
        var i = 0
        while i < chars.count {
            var run = 0
            while i + run < chars.count && chars[i + run] >= 48 && chars[i + run] <= 57 { run += 1 }

            if run >= 4 || (i == 0 && run == chars.count && run >= 2) {
                if run % 2 == 1 {
                    // An odd run: its first digit goes into the current set so the rest pairs up.
                    if set == "\0" {
                        set = "B"
                        values.append(104)
                    }
                    values.append(chars[i] - 32)
                    i += 1
                    run -= 1
                }

                values.append(set == "\0" ? 105 : 99)
                set = "C"
                let end = i + run
                while i < end {
                    values.append((chars[i] - 48) * 10 + chars[i + 1] - 48)
                    i += 2
                }
                continue
            }

            let c = chars[i]
            i += 1
            if set == "\0" || set == "C" {
                let start = set == "\0"
                set = c < 32 ? "A" : "B"
                values.append(start ? (set == "A" ? 103 : 104) : (set == "A" ? 101 : 100))
            }

            if set == "A" ? c >= 96 : c < 32 {
                values.append(98)  // SHIFT: one character from the other set
                values.append(set == "A" ? c - 32 : c + 64)
            } else {
                values.append(set == "A" && c < 32 ? c + 64 : c - 32)
            }
        }

        var sum = values[0]
        for k in 1..<values.count { sum += k * values[k] }
        values.append(sum % 103)
        values.append(106)
        return values
    }

    private static func encodeCode128(_ content: String) throws -> [Bool] {
        var modules: [Bool] = []
        for value in try code128Values(content) {
            var dark = true
            for width in code128Patterns[value].utf8 {
                for _ in 0..<Int(width - 48) { modules.append(dark) }
                dark.toggle()
            }
        }
        return modules
    }

    private static func encodeEan(_ content: String, _ length: Int) throws -> [Bool] {
        let chars = Array(content.utf8)
        guard chars.allSatisfy({ $0 >= 48 && $0 <= 57 }), chars.count == length || chars.count == length - 1 else {
            throw RegletError.invalidArgument("EAN-\(length) needs \(length - 1) or \(length) digits.")
        }

        let body = String(content.prefix(length - 1))
        let check = try eanCheckDigit(body)
        if chars.count == length && Int(chars[length - 1]) - 48 != check {
            throw RegletError.invalidArgument("The check digit is wrong; expected \(check).")
        }

        let digits = Array(body.utf8).map { Int($0) - 48 } + [check]
        var bits = "101"
        let half = length / 2
        let skip = length == 13 ? 1 : 0
        let parity = Array(length == 13 ? eanParity[digits[0]] : "LLLL")
        for i in 0..<half {
            let d = digits[skip + i]
            bits += parity[i] == "L" ? eanL[d] : eanG[d]
        }
        bits += "01010"
        for i in 0..<half {
            let d = digits[skip + half + i]
            bits += String(eanL[d].map { $0 == "0" ? Character("1") : Character("0") })
        }
        bits += "101"
        return bits.map { $0 == "1" }
    }
}
