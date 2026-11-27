/// An RGB color value without a dependency on platform types. Channels are on
/// 0–255; hex values are validated.
public struct Color: Hashable, Sendable, CustomStringConvertible {
    /// Red channel (0–255).
    public let red: UInt8
    /// Green channel (0–255).
    public let green: UInt8
    /// Blue channel (0–255).
    public let blue: UInt8

    /// Creates a color from the three color channels.
    public init(r: UInt8, g: UInt8, b: UInt8) {
        red = r; green = g; blue = b
    }

    /// Creates a color from a hex value of the form `RRGGBB` or `#RRGGBB`.
    /// - Throws: `RegletError.invalidArgument` for values that are not a
    ///   valid six-digit hex value.
    public init(hex: String) throws {
        var value = hex
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6,
              value.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let rgb = Int(value, radix: 16) else {
            throw RegletError.invalidArgument(
                "Invalid color value '\(hex)'. Expected e.g. '#1A2B3C'.")
        }
        red = UInt8((rgb >> 16) & 0xFF)
        green = UInt8((rgb >> 8) & 0xFF)
        blue = UInt8(rgb & 0xFF)
    }

    /// Parses a six-digit hexadecimal color, returning nil for invalid input.
    public static func parseHex(_ value: String?) -> Color? {
        guard let value else { return nil }
        return try? Color(hex: value)
    }

    /// Black (0, 0, 0).
    public static let black = Color(r: 0, g: 0, b: 0)
    /// White (255, 255, 255).
    public static let white = Color(r: 255, g: 255, b: 255)

    public var description: String {
        String(format: "#%02X%02X%02X", red, green, blue)
    }
}
