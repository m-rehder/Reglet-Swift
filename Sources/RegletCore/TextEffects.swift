/// Visual effects of the glyphs; combine them in a set.
public struct TextEffects: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Only the outline of the glyphs is drawn.
    public static let outline = TextEffects(rawValue: 1)
    /// A shadow behind the text.
    public static let shadow = TextEffects(rawValue: 2)
    /// Raised letters (relief).
    public static let emboss = TextEffects(rawValue: 4)
    /// Pressed-in letters (engraved).
    public static let engrave = TextEffects(rawValue: 8)
}
