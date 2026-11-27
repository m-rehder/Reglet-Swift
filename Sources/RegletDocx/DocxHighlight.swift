import RegletCore

/// The 16 named marker colours of Word's `w:highlight` (ST_HighlightColor).
enum DocxHighlight {
    private static let colors: [(name: String, color: Color)] = [
        ("black", Color(r: 0x00, g: 0x00, b: 0x00)), ("blue", Color(r: 0x00, g: 0x00, b: 0xFF)),
        ("cyan", Color(r: 0x00, g: 0xFF, b: 0xFF)), ("green", Color(r: 0x00, g: 0xFF, b: 0x00)),
        ("magenta", Color(r: 0xFF, g: 0x00, b: 0xFF)), ("red", Color(r: 0xFF, g: 0x00, b: 0x00)),
        ("yellow", Color(r: 0xFF, g: 0xFF, b: 0x00)), ("white", Color(r: 0xFF, g: 0xFF, b: 0xFF)),
        ("darkBlue", Color(r: 0x00, g: 0x00, b: 0x80)), ("darkCyan", Color(r: 0x00, g: 0x80, b: 0x80)),
        ("darkGreen", Color(r: 0x00, g: 0x80, b: 0x00)), ("darkMagenta", Color(r: 0x80, g: 0x00, b: 0x80)),
        ("darkRed", Color(r: 0x80, g: 0x00, b: 0x00)), ("darkYellow", Color(r: 0x80, g: 0x80, b: 0x00)),
        ("darkGray", Color(r: 0x80, g: 0x80, b: 0x80)), ("lightGray", Color(r: 0xC0, g: 0xC0, b: 0xC0)),
    ]

    /// The marker name of exactly this colour, or nil when Word has none for it.
    static func name(of color: Color) -> String? { colors.first { $0.color == color }?.name }

    /// The colour of a marker name; nil for `none` or an unknown name.
    static func color(named name: String?) -> Color? { colors.first { $0.name == name }?.color }
}
